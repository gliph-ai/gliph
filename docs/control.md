# The control plane, shards and tenancy

Gliph's unit of tenancy is a **server**. A server IS a team: its own tables,
its own accounts, its own `#general`. Self-hosting never touches anything on
this page: a self-hosted server is one team on one SQLite file, and it has no
shard, no control plane and no single sign-on.

Three pieces, in the order a request meets them. All three are hosted-only.

## 1. The shard (`server/`, `-shard`)

One process, many teams. `server/shard.go` resolves the `Host` header to a
tenant and hands the request to code that has never heard of tenancy. Every
query in `store.go` and every frame in `server.go` is the same single-tenant
code, holding a `*Server` that belongs to one team.

That is the whole security model, and it is why a shard is safe to share: there
is exactly **one** place to get tenancy right, instead of a `WHERE tenant_id` on
each of ~120 queries, each its own chance to leak one team's messages into
another's. `TestATokenFromOneTeamIsWorthlessOnAnother` asserts it.

Where a team's data lives (since 2026-11-17, when gliph.sh left its volume):

```
PostgreSQL schema t_<slug>          the team's tables; its Store connects with
                                    search_path=t_<slug>, so no query names it
bucket prefix tenants/<slug>/       its uploads/ and roomnotes/
public.gliph_tenants                slug, name, hosts: what a restart reloads
```

`TestTeamsAreSeparateSchemas` asserts that an account made on one team is not a
row the other can see. A restart reads `gliph_tenants` and serves what it was
serving, with no control plane in the loop.

`-shard` refuses to start without `DATABASE_URL` and the `S3_*` bucket: on
Pushleft an instance's disk does not outlive a deploy, so a team kept there
would vanish with the next one. Without `-shard` the binary is one team (the
solo team) answering whatever `Host` arrives: PostgreSQL's public schema and
the bucket's root on gliph.sh, SQLite and files in `-data` on a self-host.

```
gliph -shard -shard-secret $SECRET -control-key $PUBKEY   # DATABASE_URL, S3_* in the env
```

- `POST /shard/tenants` provisions a team and returns its owner invite, which
  stays with operations: a hosted team's people, its owner included, come in
  through single sign-on, where the control plane's "owner" role makes the
  creator admin. A hosted team's first *password* account needs an invite (no
  "first to register is admin"); single sign-on creates accounts without one. Idempotent for the same slug and addresses, so the
  control plane can retry.
- `GET /shard/tenants` lists what this shard serves.
- Both need `Authorization: Bearer $SHARD_SECRET`. No secret configured means
  the shard accepts no provisioning at all.
- An unknown `Host` is a **404**, never a team created on the spot: wildcard DNS
  points every name on the domain here.

## 2. The control plane (`control/`)

Its own PostgreSQL database, separate from the teams'. Accounts, which teams they are in,
which shard each team lives on, and whether it is paid up. It knows no message,
channel or nick: those are in the team's own schema, which nothing here reads.

It is deliberately **off the chat path**. A team's server answers every request
from its own schema; putting session lookup in the control plane would add a
hop per request and a shared point of failure in front of every team.

```
control -dsn postgres://... -domain gliph.chat -key $PRIVKEY -admin-secret $OPS
control -genkey     # prints the keypair: -key here, -control-key on every shard
```

**Placement** is a row and an `ORDER BY`, not a service:

```sql
SELECT s.name FROM shards s LEFT JOIN servers v ON v.shard = s.name
WHERE s.accepting AND s.pool = $1
GROUP BY s.name, s.capacity HAVING COUNT(v.slug) < s.capacity
ORDER BY COUNT(v.slug), s.name LIMIT 1
```

A dedicated customer is a pool of their own with capacity 1. Same table, no
special case.

**Billing** lives here and only here. `servers.status` is `active`, `past_due`
or `suspended`; whatever decides it — a provider's webhook, an invoice run, a
person — writes `POST /api/servers/{slug}/status` and nothing else in Gliph
learns how it was decided. A suspended team cannot be signed in to; `past_due`
still can, because locking a team out of its own history over a failed card is a
thing to threaten, not to do. **No payment provider is integrated yet** — the
column and the endpoint are the seam it will attach to.

## Moving a team between shards

```
control -move acme:chuckles-2                       # from a shell, with -dsn
POST /api/servers/acme/move {"shard":"chuckles-2"}  # Authorization: Bearer $GLIPH_ADMIN_SECRET
```

One operation, four steps (`control/move.go`, `server/shardmove.go`):

1. **Drain.** The source shard's `POST /shard/tenants/{slug}/release` closes
   the team's sockets, answers its address with 503 (clients retry), waits
   for queries in flight and closes its connections.
2. **Move.** The same call sets the team's `gliph_tenants.shard` to empty.
   No data moves: the schema and the bucket prefix are where every shard
   finds them.
3. **Resume.** The target's `POST /shard/tenants/{slug}/adopt` claims the row
   (only if no shard holds it) and opens the team, suspension included.
4. **Repoint.** The control plane's `servers.shard` names the target.

A failed adopt is followed by an adopt on the source, so the team stays where
it was. Each step is idempotent, so a move that died halfway finishes when run
again. Sessions are rows in the team's schema, so nobody signs in again.
`TestMovingATeamBetweenShards` (server) and `TestMovingATeamIsOneCommand`
(control) cover both halves.

## 3. Single sign-on

One account, every hosted team, without the control plane being a hop on the
chat path:

1. The client asks `POST /api/servers/{slug}/sso` on the control plane.
2. It answers with a signed assertion — "this email may be `<nick>` on acme" —
   good for one minute.
3. The client posts it to the team's own server at `POST /api/sso`.
4. The shard verifies the Ed25519 signature, the expiry, and that the
   **audience** names *this* team, then finds or creates the local user and
   mints an ordinary session. Downstream, it is indistinguishable from a
   password login, because it is one.

The audience check is what makes a shared shard safe: without it, an assertion
for one team would be a session on its neighbour
(`TestAnAssertionForOneTeamIsWorthlessOnAnother`).

A shard with no `-control-key` refuses every assertion. **Self-hosted servers
keep passwords and invites and never grow a second front door.**

The assertion format is defined in two modules that cannot import each other, so
it is pinned from both sides by the same literal: `control`'s
`TestTheWireFormatIsStable` mints it, `server`'s
`TestTheControlPlaneWireFormatIsStable` verifies it. Change one and the other
fails.

## Orgs and their teams

An **org** is the admin unit above teams: `orgs` and `org_members` (owner,
admin, member) in the control plane. It lives at `<org>.<domain>`, and each of
its teams at `<org>.<domain>/<team>`, a team like any other with its own
schema. Its slug, and so its schema, is `<org>--<team>`; no org or team name
may contain `--`, so two pairs can never meet. An org and a team on its own
host claim the same kind of name, so both take one advisory lock on it.

The shard resolves a team at a path before a team that owns the whole host
(`Shard.route`), and strips the path, so the team's routes still see
`/api/...`. A team's address in `gliph_hosts` and the directory carries that
path: `acme.gliph.chat/ops`. The org's own root serves only the web bundle,
which every team's page loads from `/assets` and `/fonts`, and sends a visitor
at `/` to its first team. A team's page gets a
`gliph_base=/ops` cookie with `Path=/ops`, and `web/src/base.ts` adds it to the
page's origin to find its server.

In an org the org's current role decides: its owners and admins are in every
one of its teams, add people to them and sign on to them as owners, everyone
else as members, whoever made the team. Role changes are ordered by one
version, the `role_versions` sequence: every change in an org and every
managed sign-on takes the next number. A change commits with a
`pending_roles` row per team, delivered in the background to each team's
`POST /shard/tenants/{slug}/role` and retried by `Reconcile`. A team keeps
the newest version per email in `sso_roles` (also for someone who has not
signed in there yet) and applies a change or a sign-on's role only if it is
newer, so delivery may be late or out of order. Losing the role there ends
the account's sessions on that team. Sign-on reads the role and takes its
version under the lock role changes take. Org and team names
together stay within the shard's 40 characters.

An org's teams share a host, and the edge sends a host to one shard, so a new
team joins its org's shard and one team of an org cannot be moved alone
(moving a whole org is not built). Names the app serves at an org's root
(`assets`, `fonts`, `admin`, `api` and the rest of `reservedTeam`) are not
team names, and the shard serves the bundle's folders before any team path. The assertion says `managed`, so the team server demotes as
well as promotes, and demoting an admin calls `POST
/shard/tenants/{slug}/demote` on every team of the org first, which drops the
role and ends their sessions there. Org and team names together stay within
the shard's 40 characters.

```
POST /api/orgs                      {slug, name}           creates it; you own it
GET  /api/orgs                                             yours, with your role
POST /api/orgs/{org}/members        {email, role}          owner/admin; admins add members only
POST /api/orgs/{org}/teams          {team, name, nick}     owner/admin
POST /api/servers/{slug}/members    {email, nick}          a team's owner, or its org's owner/admin
```

## Naming, and the one rule that matters

A customer's address names the **team**, never the shard: `acme.gliph.chat`, not
`chuckles-1-acme`. Name it after the machine and the team can never move. Shard
hostnames exist for operations only.

Routing is the shard's route on Pushleft with every team host as a domain, under
a wildcard record. With every team in the one managed PostgreSQL and the one
bucket, moving a team between shards moves no data: it is a registry change
and a route change.

## What is not done

- No payment provider.
- gliph.sh runs as one shard (`.pl.yaml` web role, `-shard-name fsn1-a`) with
  the control plane beside it at accounts.gliph.sh (`control` role, its own
  database). gliph.sh itself is a team with nobody in it: it serves the front
  page, the desktop downloads and the app's account sign-in. The single team
  gliph.sh used to be is `root--tuli` at root.gliph.sh/tuli, moved by
  `-adopt-solo` (its uploads copied to `tenants/root--tuli/`).
- A move repoints the registry and the directory, not the platform's route.
  While every shard is behind one route (one wildcard domain) that is the
  whole move; with shards on separate Pushleft roles, the team's host has to
  be on the target role's `route.domains` too.
- **A connection pooler before real shards.** Every team holds up to one
  writer and four reader connections while busy (idle teams release theirs
  after a minute), against ~100 `max_connections` on the dev plan. Pushleft is
  building a managed PgBouncer (requested 2026-11-17). It has to run
  transaction mode with `max_prepared_statements` (pgx prepares statements)
  and `track_extra_parameters = search_path, default_transaction_read_only`:
  without the second, a pooled connection runs one team's queries in another
  team's schema. Run `TestTeamsAreSeparateSchemas` through it before enabling.

## Signing in with a gliph account

A shard started with `-control-url` reports it at `GET /api/control` (on any
team's path). The apps then sign in with email and password against the
control plane (`POST /api/login`; any origin may call its API, which takes
bearer tokens only), list the account's teams (`GET /api/servers`) and enter
each by single sign-on: an assertion from `POST /api/servers/{slug}/sso`,
redeemed at the team's `POST /api/sso`. Each team becomes a tab with its own
nick. A new account is made on the server's sign-up page, `/signup.html`:
every app opens that page in the browser. It carries a Cloudflare Turnstile
widget, and with `-turnstile-secret` set (`TURNSTILE_SECRET_KEY`) the control
plane checks the widget's token with Cloudflare before `POST /api/signup`
creates or mails anything: `{"email","password","turnstile"}`, 403 without a
good token. `GET /api/signup` gives the page the widget's key, `{"turnstile"}`,
empty on a control plane with no secret, where sign-up is open. The emailed
code is then entered in the app after the first sign-in (`/api/verify`). A team session that
ends is entered again on the next load; signing out of a team signs the
account out too.

A team with a password account for the same email is linked once: the app
sends its session on that team along with the assertion and `"link": true`.
The team links only when the session's account has the assertion's email
(409 otherwise, 401 when the session has ended, and nothing is spent), so a
tab never moves to another account. Without the session, sign-on refuses a
password account.
