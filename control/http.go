package main

import (
	"crypto/ed25519"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net/http"
	"strings"
	"sync"
	"time"
)

type API struct {
	St *Store
	// Priv signs single sign-on assertions. Its public half goes to every
	// shard as -control-key.
	Priv ed25519.PrivateKey
	// Domain is what a team's address is built under: acme + gliph.chat.
	Domain string
	// Closed: only operations makes orgs and teams on their own host (the
	// admin API), while the platform routes their names one by one. A name a
	// customer picked would answer nobody, and an address operations set up
	// (root.gliph.sh) must not go to whoever asks first.
	Closed bool
	// AdminSecret guards the shard registry. Operations, not customers.
	AdminSecret string
	// Mail sends the address-verification code.
	Mail mailer
	// TurnstileSite is the widget's public key, handed to the sign-up page.
	// Human checks the token that widget made, with the visitor's address.
	// Nil is a control plane with no widget set up (a self-host, a test):
	// sign-up is open there.
	TurnstileSite string
	Human         func(token, ip string) bool

	limitOnce sync.Once
	lim       *limiter

	// roles serialises org role changes with the delivery of demotions, so a
	// demotion checked against the role cannot reach a shard after a
	// promotion that overtook it. ponytail: one control process; an advisory
	// lock on a held connection if it ever runs as several.
	roles   sync.Mutex
	pushing sync.Mutex
}

// tooMany counts a hit on every key and answers 429 when any is over its
// budget. Each rule is {key, n, per}.
func (a *API) tooMany(w http.ResponseWriter, rules ...rule) bool {
	a.limitOnce.Do(func() { a.lim = newLimiter() })
	for _, r := range rules {
		if !a.lim.allow(r.key, r.n, r.per) {
			fail(w, 429, "too many attempts; try again later")
			return true
		}
	}
	return false
}

// maxTeamsPerAccount is how many teams one account may start on shared shards.
const maxTeamsPerAccount = 3

// maxTeamsPerOrg is how many teams one org may have on shared shards.
const maxTeamsPerOrg = 10

type rule struct {
	key string
	n   int
	per time.Duration
}

// pushStatus tells the team's shard its status and marks it synced.
func (a *API) pushStatus(slug, status string, version int64) error {
	sh, err := a.St.ShardFor(slug)
	if err == nil {
		err = setShardStatus(sh, slug, status == StatusSuspended, version)
	}
	if err == nil {
		a.St.MarkSynced(slug, version)
	}
	return err
}

// Reconcile pushes every status a shard has not confirmed. One pass; main runs
// it on a timer.
func (a *API) Reconcile() {
	pending, err := a.St.Unsynced()
	if err != nil {
		return
	}
	for slug, p := range pending {
		if err := a.pushStatus(slug, p.Status, p.Version); err != nil {
			log.Printf("status for %s still not on its shard: %v", slug, err)
		}
	}
	a.pushRoles()
}

// sendCode mails a fresh verification code to the account's address.
func (a *API) sendCode(acc *Account) error {
	code, err := a.St.NewVerifyCode(acc.ID)
	if err != nil {
		return err
	}
	return a.Mail(acc.Email, "Your Gliph code",
		"Your code is "+code+"\n\nEnter it in Gliph to confirm this is your address. It works for a day.\n")
}

// verified is an account that has proved its address. Everything that trusts
// the email (a team, a membership, an assertion) asks for one.
func (a *API) verified(w http.ResponseWriter, r *http.Request) *Account {
	acc, err := a.account(r)
	if err != nil {
		fail(w, 401, "unauthorized")
		return nil
	}
	if !acc.Verified {
		fail(w, 403, "confirm your email address first")
		return nil
	}
	return acc
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	json.NewEncoder(w).Encode(v)
}

func fail(w http.ResponseWriter, code int, msg string) {
	writeJSON(w, code, map[string]string{"error": msg})
}

func bearer(r *http.Request) string {
	return strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
}

func (a *API) account(r *http.Request) (*Account, error) { return a.St.AccountByToken(bearer(r)) }

// Routes is the API. Any origin may call it: every call is authorised by a
// bearer token, never a cookie, so a page elsewhere gains nothing it did not
// already hold. The apps are served from each team's own address.
func (a *API) Routes() http.Handler {
	mux := http.NewServeMux()

	// ---- the account ----

	// One answer whether or not the address already has an account, so signup
	// is no way to find out who uses Gliph. The mail is what differs: a new
	// account gets its code, an existing one is told to sign in. Either way
	// the next step is POST /api/login, then /api/verify with the code.
	mux.HandleFunc("POST /api/signup", func(w http.ResponseWriter, r *http.Request) {
		var d struct{ Email, Password, Turnstile string }
		json.NewDecoder(r.Body).Decode(&d)
		if a.tooMany(w, rule{"signup:" + clientIP(r), 10, time.Hour}) {
			return
		}
		// Before anything is created or mailed. An app from before the check
		// sends no token: the answer says where an account is made now.
		if a.Human != nil && (d.Turnstile == "" || !a.Human(d.Turnstile, clientIP(r))) {
			fail(w, 403, "create your account on the sign-up page of your Gliph server, /signup.html")
			return
		}
		// An unconfirmed account with this address is taken over by Signup;
		// ErrTaken means a confirmed one.
		acc, err := a.St.Signup(d.Email, d.Password)
		switch {
		case errors.Is(err, ErrTaken):
			err = a.Mail(normaliseEmail(d.Email), "Your Gliph account",
				"Someone, probably you, tried to make a Gliph account with this address.\n\n"+
					"There already is one. Sign in with it. If that was not you, nothing has changed.\n")
		case err != nil:
			fail(w, 400, err.Error()) // a bad address or a short password, not who exists
			return
		default:
			err = a.sendCode(acc)
		}
		if err != nil {
			fail(w, 502, "the mail did not go: "+err.Error())
			return
		}
		writeJSON(w, 202, map[string]any{"ok": true, "next": "check your mail, then sign in"})
	})

	// What the sign-up page needs before it shows its form: the key of the
	// Turnstile widget, empty where sign-up has none.
	mux.HandleFunc("GET /api/signup", func(w http.ResponseWriter, r *http.Request) {
		site := ""
		if a.Human != nil {
			site = a.TurnstileSite
		}
		writeJSON(w, 200, map[string]string{"turnstile": site})
	})

	// The code from the mail proves the address.
	mux.HandleFunc("POST /api/verify", func(w http.ResponseWriter, r *http.Request) {
		acc, err := a.account(r)
		if err != nil {
			fail(w, 401, "unauthorized")
			return
		}
		var d struct{ Code string }
		json.NewDecoder(r.Body).Decode(&d)
		if a.tooMany(w, rule{"verify:" + acc.ID, 10, 10 * time.Minute}) {
			return
		}
		if err := a.St.Verify(acc.ID, d.Code); err != nil {
			fail(w, 400, err.Error())
			return
		}
		writeJSON(w, 200, map[string]bool{"ok": true})
	})

	mux.HandleFunc("POST /api/verify/resend", func(w http.ResponseWriter, r *http.Request) {
		acc, err := a.account(r)
		if err != nil {
			fail(w, 401, "unauthorized")
			return
		}
		// A minute between mails, and a day's ceiling.
		if a.tooMany(w, rule{"resend:" + acc.ID, 1, time.Minute}, rule{"resend-day:" + acc.ID, 10, 24 * time.Hour}) {
			return
		}
		if err := a.sendCode(acc); err != nil {
			fail(w, 502, err.Error())
			return
		}
		writeJSON(w, 200, map[string]bool{"ok": true})
	})

	mux.HandleFunc("POST /api/login", func(w http.ResponseWriter, r *http.Request) {
		var d struct{ Email, Password string }
		json.NewDecoder(r.Body).Decode(&d)
		if a.tooMany(w, rule{"login-ip:" + clientIP(r), 30, 10 * time.Minute},
			rule{"login:" + normaliseEmail(d.Email), 10, 10 * time.Minute}) {
			return
		}
		tok, acc, err := a.St.Login(d.Email, d.Password)
		if err != nil {
			fail(w, 401, err.Error())
			return
		}
		writeJSON(w, 200, map[string]any{"token": tok, "account": acc})
	})

	mux.HandleFunc("POST /api/logout", func(w http.ResponseWriter, r *http.Request) {
		a.St.Logout(bearer(r))
		writeJSON(w, 200, map[string]bool{"ok": true})
	})

	// ---- the directory ----

	// What a fresh device asks for: every team this account is in, with the
	// address to reach it. This is what makes "one account, every server" more
	// than a slogan — the client no longer needs anyone to retype an address.
	mux.HandleFunc("GET /api/servers", func(w http.ResponseWriter, r *http.Request) {
		acc, err := a.account(r)
		if err != nil {
			fail(w, 401, "unauthorized")
			return
		}
		servers, err := a.St.ServersFor(acc.ID)
		if err != nil {
			fail(w, 500, err.Error())
			return
		}
		writeJSON(w, 200, map[string]any{"servers": servers})
	})

	mux.HandleFunc("POST /api/servers", func(w http.ResponseWriter, r *http.Request) {
		acc := a.verified(w, r)
		if acc == nil {
			return
		}
		var d struct{ Slug, Name, Nick string }
		json.NewDecoder(r.Body).Decode(&d)
		if !validName(d.Slug) {
			fail(w, 400, "the address must be 1-40 characters of a-z, 0-9 and -")
			return
		}
		// A customer never picks a pool: a dedicated pool is somebody's paid-for
		// capacity, and letting a request name it would let anyone spend it.
		// Operations place a dedicated team; this route always uses shared.
		const pool = "shared"
		host := d.Slug + "." + a.Domain
		if a.Closed {
			fail(w, 403, "new addresses open on request; ask us")
			return
		}
		name := d.Name
		if name == "" {
			name = d.Slug
		}
		// The row lands first. A crash between here and the shard leaves a team
		// that exists and is not yet provisioned; the same caller retrying
		// finishes it (StartedBy), and provisioning is idempotent on the
		// shard. The other order leaves a live team nothing knows about.
		var sh *Shard
		v, err := a.St.StartedBy(d.Slug, acc.ID)
		if err == nil {
			sh, err = a.St.ShardFor(v.Slug)
		} else {
			// Shared capacity is everyone's: an account starts at most
			// maxTeamsPerAccount teams (counted under the placement lock),
			// and not in a burst.
			// ponytail: a flat ceiling until billing sets real entitlements.
			if a.tooMany(w, rule{"create:" + acc.ID, 5, 24 * time.Hour}) {
				return
			}
			v, sh, err = a.St.PlaceAndCreate(pool, d.Slug, name, host, acc.ID, maxTeamsPerAccount)
			if errors.Is(err, ErrTooManyTeams) {
				fail(w, 403, fmt.Sprintf("an account can start %d teams", maxTeamsPerAccount))
				return
			}
			if err != nil && !errors.Is(err, ErrTaken) {
				// Out of room is an operations problem, not the customer's.
				// Say so plainly rather than pretending the name was bad.
				fail(w, 503, err.Error())
				return
			}
		}
		if err != nil {
			if errors.Is(err, ErrTaken) {
				fail(w, 409, "that address is taken")
				return
			}
			fail(w, 500, err.Error())
			return
		}
		// The shard's owner invite stays with the shard (an operations-only way
		// back in, behind its secret). The owner comes in the one way every
		// member of a hosted team does: single sign-on, where the "owner" role
		// makes them the team's admin. A password account made from the invite
		// would be one single sign-on then refuses to touch.
		_, err = provision(sh, v.Slug, v.Name, v.Host)
		if err != nil {
			fail(w, 502, err.Error())
			return
		}
		if err := a.St.AddMember(acc.ID, v.Slug, d.Nick, "owner"); err != nil {
			fail(w, 500, err.Error())
			return
		}
		writeJSON(w, 200, map[string]any{"server": v})
	})

	// Adding somebody to a team, which is how a hosted team grows: the owner
	// names an account, and that account sees the team in its own list from
	// then on. Their user row on the shard is created the first time they
	// actually sign in, not here. In an org, its owners and admins add people
	// to any of its teams, and the person joins the org as a member too.
	mux.HandleFunc("POST /api/servers/{slug}/members", func(w http.ResponseWriter, r *http.Request) {
		acc, err := a.account(r)
		if err != nil {
			fail(w, 401, "unauthorized")
			return
		}
		slug := r.PathValue("slug")
		// In an org, the org's CURRENT roles decide, not who once made the
		// team: an admin who is demoted stops adding people that moment. The
		// check and the writes hold the lock every role change takes.
		a.roles.Lock()
		defer a.roles.Unlock()
		org := a.St.TeamOrg(slug)
		var owner bool
		if org != "" {
			role, _ := a.St.OrgRole(acc.ID, org)
			owner = role == OrgOwner || role == OrgAdmin
		} else {
			mine, err := a.St.Membership(acc.ID, slug)
			owner = err == nil && mine.Role == "owner"
		}
		if !owner {
			// Same answer for "not yours" and "not an owner": otherwise this
			// reports which teams exist.
			fail(w, 403, "only an owner can add people to this team")
			return
		}
		var d struct{ Email, Nick string }
		json.NewDecoder(r.Body).Decode(&d)
		target, err := a.St.AccountByEmail(d.Email)
		if err != nil || !target.Verified {
			// Unverified is "no account": whoever signed up with that address
			// has not shown it is theirs, and this grants the team to it.
			fail(w, 404, "no confirmed gliph account with that email")
			return
		}
		if org != "" {
			if err := a.St.JoinOrg(target.ID, org); err != nil {
				fail(w, 500, err.Error())
				return
			}
		}
		if err := a.St.AddMember(target.ID, slug, d.Nick, "member"); err != nil {
			fail(w, 500, err.Error())
			return
		}
		writeJSON(w, 200, map[string]bool{"ok": true})
	})

	// ---- orgs ----

	// An org is the admin unit above teams: <org>.<domain>, with each team at
	// <org>.<domain>/<team> in its own database. Whoever creates it owns it.
	mux.HandleFunc("POST /api/orgs", func(w http.ResponseWriter, r *http.Request) {
		acc := a.verified(w, r)
		if acc == nil {
			return
		}
		var d struct{ Slug, Name string }
		json.NewDecoder(r.Body).Decode(&d)
		if !validName(d.Slug) {
			fail(w, 400, "the address must be 1-40 characters of a-z, 0-9 and -")
			return
		}
		if a.tooMany(w, rule{"org:" + acc.ID, 3, 24 * time.Hour}) {
			return
		}
		if a.Closed {
			fail(w, 403, "new addresses open on request; ask us")
			return
		}
		name := d.Name
		if name == "" {
			name = d.Slug
		}
		o, err := a.St.CreateOrg(d.Slug, name, d.Slug+"."+a.Domain, acc.ID)
		if errors.Is(err, ErrTaken) {
			fail(w, 409, "that address is taken")
			return
		}
		if err != nil {
			fail(w, 500, err.Error())
			return
		}
		writeJSON(w, 200, map[string]any{"org": o, "host": "https://" + d.Slug + "." + a.Domain})
	})

	mux.HandleFunc("GET /api/orgs", func(w http.ResponseWriter, r *http.Request) {
		acc, err := a.account(r)
		if err != nil {
			fail(w, 401, "unauthorized")
			return
		}
		orgs, err := a.St.OrgsFor(acc.ID)
		if err != nil {
			fail(w, 500, err.Error())
			return
		}
		writeJSON(w, 200, map[string]any{"orgs": orgs})
	})

	// orgAdmin answers for the routes only an org's owners and admins use. The
	// same 403 for "not in it" and "not an admin", so nobody learns which
	// orgs exist.
	orgAdmin := func(w http.ResponseWriter, r *http.Request) (*Account, string) {
		acc := a.verified(w, r)
		if acc == nil {
			return nil, ""
		}
		role, err := a.St.OrgRole(acc.ID, r.PathValue("org"))
		if err != nil || (role != OrgOwner && role != OrgAdmin) {
			fail(w, 403, "only an owner or admin of this org can do that")
			return nil, ""
		}
		return acc, role
	}

	// Adding somebody to the org, or changing their role. An admin adds
	// members; only an owner makes admins and owners. Nobody changes their own.
	mux.HandleFunc("POST /api/orgs/{org}/members", func(w http.ResponseWriter, r *http.Request) {
		acc, _ := orgAdmin(w, r)
		if acc == nil {
			return
		}
		org := r.PathValue("org")
		var d struct{ Email, Role string }
		json.NewDecoder(r.Body).Decode(&d)
		if d.Role == "" {
			d.Role = OrgMember
		}
		if d.Role != OrgOwner && d.Role != OrgAdmin && d.Role != OrgMember {
			fail(w, 400, "role is owner, admin or member")
			return
		}
		target, err := a.St.AccountByEmail(d.Email)
		if err != nil || !target.Verified {
			fail(w, 404, "no confirmed gliph account with that email")
			return
		}
		if target.ID == acc.ID {
			fail(w, 403, "you cannot change your own role")
			return
		}
		// Every rule is checked again under the lock that every role change
		// takes, against roles as they are now: two owners demoting each
		// other at once cannot both pass, and the org always keeps an owner.
		a.roles.Lock()
		code, msg := a.changeOrgRole(acc.ID, target, org, d.Role)
		a.roles.Unlock()
		if code != 200 {
			fail(w, code, msg)
			return
		}
		// Delivered in the background: the role has changed already, and
		// every assertion says so. Reconcile retries what does not arrive.
		go a.pushRoles()
		writeJSON(w, 200, map[string]bool{"ok": true})
	})

	// A team inside the org: its own database at <org>.<domain>/<team>. The
	// admin who makes it is its owner, and so its admin on the team server.
	mux.HandleFunc("POST /api/orgs/{org}/teams", func(w http.ResponseWriter, r *http.Request) {
		// Held to the end, provisioning included: a demotion cannot land
		// between the role check and the team it lets this request make.
		// ponytail: role changes wait on a slow shard; fine at this scale.
		a.roles.Lock()
		defer a.roles.Unlock()
		acc, _ := orgAdmin(w, r)
		if acc == nil {
			return
		}
		org := r.PathValue("org")
		var d struct{ Team, Name, Nick string }
		json.NewDecoder(r.Body).Decode(&d)
		if !validName(d.Team) {
			fail(w, 400, "the team's address must be 1-40 characters of a-z, 0-9 and -")
			return
		}
		if reservedTeam[d.Team] {
			fail(w, 400, "that name is used by the app itself; pick another")
			return
		}
		// The team's own database is named after both, joined by "--", which
		// no org or team name may contain: org "a" team "b-c" and org "a-b"
		// team "c" can never meet.
		slug, host := org+"--"+d.Team, org+"."+a.Domain+"/"+d.Team
		if !validSlug(slug) {
			// The shard takes 40 characters; refused here, before a row exists.
			fail(w, 400, "the org and team names together are too long: keep them under 39 characters")
			return
		}
		name := d.Name
		if name == "" {
			name = d.Team
		}
		const pool = "shared"
		var sh *Shard
		v, err := a.St.StartedBy(slug, "org:"+org)
		if err == nil {
			sh, err = a.St.ShardFor(v.Slug)
		} else {
			// ponytail: a flat ceiling per org until billing sets entitlements.
			v, sh, err = a.St.PlaceAndCreate(pool, slug, name, host, "org:"+org, maxTeamsPerOrg)
			if errors.Is(err, ErrTooManyTeams) {
				fail(w, 403, fmt.Sprintf("an org can have %d teams", maxTeamsPerOrg))
				return
			}
		}
		if errors.Is(err, ErrTaken) {
			fail(w, 409, "that team exists")
			return
		}
		if err != nil {
			fail(w, 503, err.Error())
			return
		}
		if _, err := provision(sh, v.Slug, v.Name, v.Host); err != nil {
			fail(w, 502, err.Error())
			return
		}
		if err := a.St.AddMember(acc.ID, v.Slug, d.Nick, "owner"); err != nil {
			fail(w, 500, err.Error())
			return
		}
		writeJSON(w, 200, map[string]any{"server": v})
	})

	// ---- the way in ----

	// Trade an account session for a short-lived assertion the team's own
	// server will accept. The membership row is the authority: no row, no
	// assertion, whatever the caller claims.
	mux.HandleFunc("POST /api/servers/{slug}/sso", func(w http.ResponseWriter, r *http.Request) {
		acc := a.verified(w, r)
		if acc == nil {
			return
		}
		// Membership, role and version all under the lock role changes take:
		// a change is either before all three or after all three.
		a.roles.Lock()
		defer a.roles.Unlock()
		v, err := a.St.Membership(acc.ID, r.PathValue("slug"))
		if err != nil {
			fail(w, 403, "you are not in that team")
			return
		}
		// Billing lives here and only here. A suspended team is not reachable;
		// past_due still lets people in, because locking a team out of its own
		// history over a failed card is a thing to threaten, not to do.
		if v.Status == StatusSuspended {
			fail(w, 402, "this team is suspended — sort the subscription out to get back in")
			return
		}
		if len(a.Priv) == 0 {
			fail(w, 500, "this control plane has no signing key")
			return
		}
		role := v.Role
		if v.Org != "" {
			// An org's owners and admins run its teams; everyone else is a
			// member, whoever made the team.
			role = "member"
			if r, _ := a.St.OrgRole(acc.ID, v.Org); r == OrgOwner || r == OrgAdmin {
				role = "owner"
			}
		}
		var ver int64
		if v.Org != "" {
			if ver, err = a.St.NextRoleVersion(); err != nil {
				fail(w, 500, err.Error())
				return
			}
		}
		assertion, err := mintAssertion(a.Priv, v.Slug, acc.Email, v.Nick, role, token(), time.Now(), ver)
		if err != nil {
			fail(w, 500, err.Error())
			return
		}
		writeJSON(w, 200, map[string]any{
			"assertion": assertion, "host": "https://" + v.Host, "status": v.Status,
		})
	})

	// ---- operations ----

	admin := func(h http.HandlerFunc) http.HandlerFunc {
		return func(w http.ResponseWriter, r *http.Request) {
			got := bearer(r)
			if a.AdminSecret == "" || got == "" ||
				subtle.ConstantTimeCompare([]byte(got), []byte(a.AdminSecret)) != 1 {
				fail(w, 403, "admin only")
				return
			}
			h(w, r)
		}
	}

	mux.HandleFunc("GET /api/shards", admin(func(w http.ResponseWriter, r *http.Request) {
		shards, err := a.St.Shards()
		if err != nil {
			fail(w, 500, err.Error())
			return
		}
		writeJSON(w, 200, map[string]any{"shards": shards})
	}))

	// Operations makes an org for an account (API.Closed): the owner is the
	// verified account with that address.
	mux.HandleFunc("POST /api/admin/orgs", admin(func(w http.ResponseWriter, r *http.Request) {
		var d struct{ Slug, Name, Owner string }
		json.NewDecoder(r.Body).Decode(&d)
		if !validName(d.Slug) {
			fail(w, 400, "the address must be 1-40 characters of a-z, 0-9 and -")
			return
		}
		owner, err := a.St.AccountByEmail(d.Owner)
		if err != nil || !owner.Verified {
			fail(w, 404, "no confirmed account with that address")
			return
		}
		name := d.Name
		if name == "" {
			name = d.Slug
		}
		o, err := a.St.CreateOrg(d.Slug, name, d.Slug+"."+a.Domain, owner.ID)
		if errors.Is(err, ErrTaken) {
			fail(w, 409, "that address is taken")
			return
		}
		if err != nil {
			fail(w, 500, err.Error())
			return
		}
		writeJSON(w, 200, map[string]any{"org": o})
	}))

	mux.HandleFunc("POST /api/shards", admin(func(w http.ResponseWriter, r *http.Request) {
		// Its own shape rather than Shard: the secret is `json:"-"` there so it
		// can never appear in a listing, which also means it never decodes.
		var d struct {
			Name      string `json:"name"`
			Pool      string `json:"pool"`
			BaseURL   string `json:"base_url"`
			Secret    string `json:"secret"`
			Capacity  int    `json:"capacity"`
			Accepting bool   `json:"accepting"`
		}
		json.NewDecoder(r.Body).Decode(&d)
		sh := Shard{Name: d.Name, Pool: d.Pool, BaseURL: d.BaseURL, Secret: d.Secret,
			Capacity: d.Capacity, Accepting: d.Accepting}
		if sh.Name == "" || sh.BaseURL == "" || sh.Secret == "" {
			fail(w, 400, "a shard needs a name, a base_url and a secret")
			return
		}
		if sh.Pool == "" {
			sh.Pool = "shared"
		}
		if sh.Capacity <= 0 {
			sh.Capacity = 50
		}
		if err := a.St.AddShard(sh); err != nil {
			fail(w, 500, err.Error())
			return
		}
		writeJSON(w, 200, map[string]bool{"ok": true})
	}))

	// Whatever ends up deciding it — a provider's webhook, an invoice run, a
	// person — writes the answer here, and nothing else in Gliph learns how it
	// was decided.
	mux.HandleFunc("POST /api/servers/{slug}/status", admin(func(w http.ResponseWriter, r *http.Request) {
		var d struct{ Status, BillingRef string }
		json.NewDecoder(r.Body).Decode(&d)
		switch d.Status {
		case StatusActive, StatusPastDue, StatusSuspended:
		default:
			fail(w, 400, fmt.Sprintf("status must be %s, %s or %s",
				StatusActive, StatusPastDue, StatusSuspended))
			return
		}
		slug := r.PathValue("slug")
		version, err := a.St.SetStatus(slug, d.Status, d.BillingRef)
		if err != nil {
			fail(w, 500, err.Error())
			return
		}
		// Refusing new assertions is not enough: a session minted before the
		// suspension would keep working. The shard is told, and refuses every
		// request for the team while it lasts. A failed push is not lost: the
		// row stays unsynced and Reconcile keeps trying.
		if err := a.pushStatus(slug, d.Status, version); err != nil {
			writeJSON(w, 202, map[string]any{"ok": true, "pending": "the shard was not reached; retrying"})
			return
		}
		writeJSON(w, 200, map[string]bool{"ok": true})
	}))

	// Drain, move, repoint, resume (move.go).
	mux.HandleFunc("POST /api/servers/{slug}/move", admin(func(w http.ResponseWriter, r *http.Request) {
		var d struct{ Shard string }
		json.NewDecoder(r.Body).Decode(&d)
		if err := a.Move(r.PathValue("slug"), d.Shard); err != nil {
			fail(w, 502, err.Error())
			return
		}
		writeJSON(w, 200, map[string]any{"slug": r.PathValue("slug"), "shard": d.Shard})
	}))

	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, 200, map[string]bool{"ok": true})
	})

	return cors(mux)
}

func cors(h http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Access-Control-Allow-Origin", "*")
		if r.Method == http.MethodOptions {
			w.Header().Set("Access-Control-Allow-Methods", "GET, POST")
			w.Header().Set("Access-Control-Allow-Headers", "Authorization, Content-Type")
			w.Header().Set("Access-Control-Max-Age", "600")
			w.WriteHeader(204)
			return
		}
		h.ServeHTTP(w, r)
	})
}

// validSlug is deliberately identical to the shard's: an address the control
// plane accepts and the shard refuses is a team that half exists.
// validSlug is a DNS label: a-z, 0-9 and "-", 1-40 long, never starting or
// ending with "-" (-.gliph.chat is not a hostname).
// changeOrgRole is every rule for changing a role in an org, against the
// roles as they are now. The caller holds a.roles. The change is queued for
// every team under the next role version (SetOrgRole): a demoted admin stops
// running the org's teams now, not at their next sign-on.
func (a *API) changeOrgRole(actorID string, target *Account, org, want string) (int, string) {
	mine, _ := a.St.OrgRole(actorID, org)
	if mine != OrgOwner && mine != OrgAdmin {
		return 403, "only an owner or admin of this org can do that"
	}
	if want != OrgMember && mine != OrgOwner {
		return 403, "only an owner can make admins and owners"
	}
	had, _ := a.St.OrgRole(target.ID, org)
	// An admin may not touch an admin's or an owner's role: "add as member"
	// on the owner would demote them.
	if (had == OrgOwner || had == OrgAdmin) && mine != OrgOwner {
		return 403, "only an owner can change an admin's or owner's role"
	}
	if had == OrgOwner && want != OrgOwner && a.St.OrgOwners(org) < 2 {
		return 409, "an org keeps at least one owner"
	}
	var err error
	if had == "" && want == OrgMember {
		err = a.St.JoinOrg(target.ID, org) // a new member: no team runs them yet
	} else if had != want {
		err = a.St.SetOrgRole(target.ID, target.Email, org, want)
	}
	if err != nil {
		return 500, err.Error()
	}
	return 200, ""
}

// pushRoles sends every role change a team has not confirmed. Each carries
// its version and the team keeps the newest, so delivery needs no lock and
// may be late or out of order.
func (a *API) pushRoles() {
	a.pushing.Lock() // one delivery pass at a time; never a.roles
	defer a.pushing.Unlock()
	pending, err := a.St.PendingRoles()
	if err != nil {
		return
	}
	for _, d := range pending {
		sh, err := a.St.ShardFor(d.Slug)
		if err == nil {
			err = roleOnShard(sh, d.Slug, d.Email, d.Ver, d.Admin)
		}
		if err != nil {
			log.Printf("role change on %s still not on its shard: %v", d.Slug, err)
			continue
		}
		a.St.RoleDelivered(d.Slug, d.Email, d.Ver)
	}
}

// reservedTeam: paths at an org's root that the app itself serves (the web
// bundle's folders and the server's own routes). A team there would hide them.
var reservedTeam = map[string]bool{
	"assets": true, "fonts": true, "landing": true, "room0": true, "downloads": true,
	"admin": true, "api": true, "ws": true, "shard": true, "healthz": true, "signin": true,
}

// validName is a slug a customer may pick for an org, a team or a team on its
// own host: no "--", which joins an org to its team in the database name.
func validName(s string) bool { return validSlug(s) && !strings.Contains(s, "--") }

func validSlug(s string) bool {
	if s == "" || len(s) > 40 || s[0] == '-' || s[len(s)-1] == '-' {
		return false
	}
	for _, r := range s {
		if !(r >= 'a' && r <= 'z' || r >= '0' && r <= '9' || r == '-') {
			return false
		}
	}
	return true
}
