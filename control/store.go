package main

import (
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	_ "embed"
	"encoding/hex"
	"errors"
	"fmt"
	"strings"

	"golang.org/x/crypto/bcrypt"
)

//go:embed schema.sql
var schemaSQL string

// The control plane's database.
//
// The control plane's own PostgreSQL database. It knows accounts, which teams
// they belong to, which shard each team lives on and whether it is paid up. It
// does not know a single message, channel or nick: those are in the team's own
// schema on its shard, and nothing here reads them.
//
// Keeping it off the chat path is deliberate. A team's server answers every
// request from its own schema; putting session lookup here would add a hop per
// request and a shared point of failure in front of every team.

type Store struct{ db *sql.DB }

func OpenStore(dsn string) (*Store, error) {
	db, err := sql.Open("pgx", dsn)
	if err != nil {
		return nil, err
	}
	if err := db.Ping(); err != nil {
		return nil, fmt.Errorf("postgres: %w", err)
	}
	if _, err := db.Exec(schemaSQL); err != nil {
		return nil, fmt.Errorf("schema: %w", err)
	}
	return &Store{db: db}, nil
}

func (s *Store) Close() error { return s.db.Close() }

func id(prefix string) string {
	b := make([]byte, 8)
	rand.Read(b)
	return prefix + "_" + hex.EncodeToString(b)
}

func token() string {
	b := make([]byte, 24)
	rand.Read(b)
	return hex.EncodeToString(b)
}

var (
	ErrNotFound = errors.New("not found")
	ErrTaken    = errors.New("already taken")
)

// ---- accounts ----

type Account struct {
	ID       string `json:"id"`
	Email    string `json:"email"`
	Verified bool   `json:"verified"`
}

func normaliseEmail(e string) string { return strings.ToLower(strings.TrimSpace(e)) }

// Signup makes an account, or takes over an UNCONFIRMED one with the same
// address: nobody has proved that mailbox yet, so the earlier registration
// holds nothing, and the code mailed next decides who keeps it. A confirmed
// account is never touched (ErrTaken).
//
// One bcrypt on every path, and the takeover (password, pending code, every
// session) is one transaction on the locked row, so an old session cannot
// confirm the address halfway through it.
func (s *Store) Signup(email, password string) (*Account, error) {
	email = normaliseEmail(email)
	if !strings.Contains(email, "@") {
		return nil, errors.New("that is not an email address")
	}
	if len(password) < 8 {
		return nil, errors.New("password must be at least 8 characters")
	}
	h, err := bcrypt.GenerateFromPassword([]byte(password), bcrypt.DefaultCost)
	if err != nil {
		return nil, err
	}
	tx, err := s.db.Begin()
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	a := &Account{ID: id("a"), Email: email}
	res, err := tx.Exec(`INSERT INTO accounts(id,email,pass_hash) VALUES($1,$2,$3) ON CONFLICT(email) DO NOTHING`,
		a.ID, a.Email, string(h))
	if err != nil {
		return nil, err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		var verified bool
		if err := tx.QueryRow(`SELECT id,verified FROM accounts WHERE email=$1 FOR UPDATE`, email).
			Scan(&a.ID, &verified); err != nil {
			return nil, err
		}
		if verified {
			return nil, ErrTaken
		}
		if _, err := tx.Exec(`UPDATE accounts SET pass_hash=$1, verify_digest='', session_gen=session_gen+1
		  WHERE id=$2`, string(h), a.ID); err != nil {
			return nil, err
		}
		if _, err := tx.Exec(`DELETE FROM account_sessions WHERE account_id=$1`, a.ID); err != nil {
			return nil, err
		}
	}
	return a, tx.Commit()
}

// dummyHash is compared against when there is no account, so a login for a
// missing address costs what a wrong password does.
var dummyHash, _ = bcrypt.GenerateFromPassword([]byte("no account has this password"), bcrypt.DefaultCost)

func (s *Store) Login(email, password string) (string, *Account, error) {
	email = normaliseEmail(email)
	var aid, hash string
	var verified bool
	var gen int64
	err := s.db.QueryRow(`SELECT id,pass_hash,verified,session_gen FROM accounts WHERE email=$1`, email).
		Scan(&aid, &hash, &verified, &gen)
	if err != nil {
		// Same bcrypt work as a real account, so the answer's timing does not
		// say which addresses have signed up either.
		bcrypt.CompareHashAndPassword(dummyHash, []byte(password))
	}
	// One answer for "no such account" and "wrong password": telling them apart
	// turns this into a free check for which addresses have signed up.
	if err != nil || bcrypt.CompareHashAndPassword([]byte(hash), []byte(password)) != nil {
		return "", nil, errors.New("wrong email or password")
	}
	t := token()
	// The generation read WITH the password: if the account is taken over
	// before this lands, the session is already stale (AccountByToken).
	if _, err := s.db.Exec(`INSERT INTO account_sessions(token,account_id,gen) VALUES($1,$2,$3)`, t, aid, gen); err != nil {
		return "", nil, err
	}
	return t, &Account{ID: aid, Email: email, Verified: verified}, nil
}

func (s *Store) AccountByToken(t string) (*Account, error) {
	if t == "" {
		return nil, ErrNotFound
	}
	a := &Account{}
	err := s.db.QueryRow(`
		SELECT a.id, a.email, a.verified FROM account_sessions s
		JOIN accounts a ON a.id = s.account_id
		WHERE s.token=$1 AND s.gen = a.session_gen
		  AND s.created_at > now() - interval '90 days'`, t).Scan(&a.ID, &a.Email, &a.Verified)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	return a, err
}

// NewVerifyCode replaces the account's code with a fresh one, good for a day,
// and returns it. Only its digest is stored: for that day it is a credential.
func (s *Store) NewVerifyCode(accountID string) (string, error) {
	code := token()[:12]
	_, err := s.db.Exec(`UPDATE accounts SET verify_digest=$1, verify_expires=now() + interval '1 day'
	  WHERE id=$2`, digest(code), accountID)
	return code, err
}

// Verify proves the address when the code matches and has not expired.
func (s *Store) Verify(accountID, code string) error {
	res, err := s.db.Exec(`UPDATE accounts SET verified=true, verify_digest=''
	  WHERE id=$1 AND verify_digest=$2 AND verify_digest<>'' AND verify_expires > now()`,
		accountID, digest(strings.TrimSpace(code)))
	if err != nil {
		return err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return errors.New("that code is wrong or has expired")
	}
	return nil
}

func digest(code string) string {
	sum := sha256.Sum256([]byte(code))
	return hex.EncodeToString(sum[:])
}

func (s *Store) Logout(t string) { s.db.Exec(`DELETE FROM account_sessions WHERE token=$1`, t) }

// ---- shards ----

type Shard struct {
	Name      string `json:"name"`
	Pool      string `json:"pool"`
	BaseURL   string `json:"base_url"`
	Secret    string `json:"-"`
	Capacity  int    `json:"capacity"`
	Accepting bool   `json:"accepting"`
	Teams     int    `json:"teams"`
}

func (s *Store) AddShard(sh Shard) error {
	_, err := s.db.Exec(`
		INSERT INTO shards(name,pool,base_url,secret,capacity,accepting)
		VALUES($1,$2,$3,$4,$5,$6)
		ON CONFLICT(name) DO UPDATE SET
		  pool=EXCLUDED.pool, base_url=EXCLUDED.base_url, secret=EXCLUDED.secret,
		  capacity=EXCLUDED.capacity, accepting=EXCLUDED.accepting`,
		sh.Name, sh.Pool, sh.BaseURL, sh.Secret, sh.Capacity, sh.Accepting)
	return err
}

func (s *Store) Shards() ([]Shard, error) {
	rows, err := s.db.Query(`
		SELECT s.name, s.pool, s.base_url, s.capacity, s.accepting, COUNT(v.slug)
		FROM shards s LEFT JOIN servers v ON v.shard = s.name
		GROUP BY s.name, s.pool, s.base_url, s.capacity, s.accepting
		ORDER BY s.name`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []Shard
	for rows.Next() {
		var sh Shard
		if err := rows.Scan(&sh.Name, &sh.Pool, &sh.BaseURL, &sh.Capacity, &sh.Accepting, &sh.Teams); err != nil {
			return nil, err
		}
		out = append(out, sh)
	}
	return out, rows.Err()
}

// Place picks the shard a new team goes on: the emptiest one in the pool that
// still has room. That is the whole scheduler — a row and an ORDER BY, not a
// service. A dedicated customer is a pool of their own with capacity 1, which
// needs no special case anywhere.
func (s *Store) Place(pool string) (*Shard, error) { return place(s.db, pool) }

type querier interface {
	QueryRow(string, ...any) *sql.Row
}

func place(q querier, pool string) (*Shard, error) {
	sh := &Shard{}
	err := q.QueryRow(`
		SELECT s.name, s.base_url, s.secret
		FROM shards s LEFT JOIN servers v ON v.shard = s.name
		WHERE s.accepting AND s.pool = $1
		GROUP BY s.name, s.base_url, s.secret, s.capacity
		HAVING COUNT(v.slug) < s.capacity
		ORDER BY COUNT(v.slug), s.name
		LIMIT 1`, pool).Scan(&sh.Name, &sh.BaseURL, &sh.Secret)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, fmt.Errorf("no shard in pool %q has room", pool)
	}
	return sh, err
}

func (s *Store) ShardFor(slug string) (*Shard, error) {
	sh := &Shard{}
	err := s.db.QueryRow(`
		SELECT s.name, s.base_url, s.secret FROM servers v
		JOIN shards s ON s.name = v.shard WHERE v.slug=$1`, slug).
		Scan(&sh.Name, &sh.BaseURL, &sh.Secret)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	return sh, err
}

// ---- servers (teams) ----

type Server struct {
	Slug   string `json:"slug"`
	Name   string `json:"name"`
	Host   string `json:"host"`
	Shard  string `json:"-"`
	Plan   string `json:"plan"`
	Status string `json:"status"`
	// Org and Team are set for a team inside an org: it lives at
	// <org>.<domain>/<team>. A team on its own host has neither.
	Org  string `json:"org,omitempty"`
	Team string `json:"team,omitempty"`
	// Nick and Role describe the CALLER's relationship to this team, so they
	// are only set by the queries that ask on behalf of an account.
	Nick string `json:"nick,omitempty"`
	Role string `json:"role,omitempty"`
}

// A team whose subscription lapsed is read-only, and a suspended one is not
// reachable at all. The shard stays dumb about money: this is the only place
// that knows, and it decides by refusing to mint an assertion.
const (
	StatusActive    = "active"
	StatusPastDue   = "past_due"
	StatusSuspended = "suspended"
)

// PlaceAndCreate picks a shard with room and records the team on it as one
// step. The pool's advisory lock serialises it: two creates cannot both see
// the last free slot and overfill the shard.
var ErrTooManyTeams = errors.New("this account has started as many teams as it may")

func (s *Store) PlaceAndCreate(pool, slug, name, host, createdBy string, maxTeams int) (*Server, *Shard, error) {
	tx, err := s.db.Begin()
	if err != nil {
		return nil, nil, err
	}
	defer tx.Rollback()
	if _, err := tx.Exec(`SELECT pg_advisory_xact_lock(hashtext('place:' || $1))`, pool); err != nil {
		return nil, nil, err
	}
	// A taken address is the caller's problem (409) before a full pool is
	// ours (503). A team on its own host may not take an org's name either,
	// checked under the same name lock CreateOrg takes, so the two cannot
	// race each other to one address.
	label, _, _ := strings.Cut(host, ".")
	if err := lockName(tx, label); err != nil {
		return nil, nil, err
	}
	var taken bool
	if err := tx.QueryRow(`SELECT EXISTS(SELECT 1 FROM servers WHERE slug=$1 OR host=$2)
		OR ($3 AND EXISTS(SELECT 1 FROM orgs WHERE slug=$4))`, slug, host, !strings.Contains(host, "/"), label).Scan(&taken); err != nil {
		return nil, nil, err
	}
	if taken {
		return nil, nil, ErrTaken
	}
	// Counted under the lock too, so a burst of creates cannot all pass it.
	var started int
	if err := tx.QueryRow(`SELECT COUNT(*) FROM servers WHERE created_by=$1`, createdBy).Scan(&started); err != nil {
		return nil, nil, err
	}
	if started >= maxTeams {
		return nil, nil, ErrTooManyTeams
	}
	// An org's teams share one host, and the edge routes a host to one shard:
	// a team joins its org's shard, whichever has the most room.
	var sh *Shard
	var err2 error
	if org := orgOfHost(host); org != "" {
		var name string
		switch err := tx.QueryRow(`SELECT shard FROM servers WHERE org=$1 LIMIT 1`, org).Scan(&name); {
		case err == nil:
			sh, err2 = shardByName(tx, name)
			var full bool
			if err2 == nil {
				err2 = tx.QueryRow(`SELECT (SELECT COUNT(*) FROM servers WHERE shard=$1) >= capacity
					FROM shards WHERE name=$1`, name).Scan(&full)
			}
			if err2 == nil && full {
				err2 = fmt.Errorf("the shard of org %q is full", org)
			}
		case errors.Is(err, sql.ErrNoRows):
			sh, err2 = place(tx, pool)
		default:
			err2 = err
		}
	} else {
		sh, err2 = place(tx, pool)
	}
	if err2 != nil {
		return nil, nil, err2
	}
	v, err := createServer(tx, slug, name, host, sh.Name, pool, createdBy)
	if err != nil {
		return nil, nil, err
	}
	return v, sh, tx.Commit()
}

type execer interface {
	Exec(string, ...any) (sql.Result, error)
}

func (s *Store) CreateServer(slug, name, host, shard, plan, createdBy string) (*Server, error) {
	return createServer(s.db, slug, name, host, shard, plan, createdBy)
}

func createServer(db execer, slug, name, host, shard, plan, createdBy string) (*Server, error) {
	v := &Server{Slug: slug, Name: name, Host: host, Shard: shard, Plan: plan, Status: StatusActive}
	// A team's org and its name in it are part of its address, recorded with
	// the row so the next team of the org finds this one's shard at once.
	if _, team, ok := strings.Cut(host, "/"); ok {
		v.Org, v.Team = orgOfHost(host), team
	}
	_, err := db.Exec(`
		INSERT INTO servers(slug,name,host,shard,plan,status,created_by,org,team) VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9)`,
		v.Slug, v.Name, v.Host, v.Shard, v.Plan, v.Status, createdBy, v.Org, v.Team)
	if err != nil {
		if strings.Contains(strings.ToLower(err.Error()), "unique") {
			return nil, ErrTaken
		}
		return nil, err
	}
	return v, nil
}

// StartedBy returns a team this account created, so its creator's retry of
// the same create finishes or repeats it (provisioning and membership are both
// idempotent) instead of answering "taken": a creation that failed halfway,
// or one that finished and lost its answer. Anyone else is ErrTaken.
func (s *Store) StartedBy(slug, accountID string) (*Server, error) {
	v := &Server{}
	err := s.db.QueryRow(`
		SELECT slug,name,host,shard,plan,status FROM servers v
		WHERE slug=$1 AND created_by=$2 AND created_by<>''`, slug, accountID).
		Scan(&v.Slug, &v.Name, &v.Host, &v.Shard, &v.Plan, &v.Status)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrTaken
	}
	return v, err
}

func (s *Store) ServersFor(accountID string) ([]Server, error) {
	rows, err := s.db.Query(`
		SELECT v.slug, v.name, v.host, v.plan, v.status, m.nick,
		       -- In an org the org's current role decides, as at sign-on.
		       CASE WHEN v.org = '' THEN m.role
		            WHEN EXISTS(SELECT 1 FROM org_members o WHERE o.account_id = $1 AND o.org = v.org
		                        AND o.role IN ('owner','admin')) THEN 'owner'
		            ELSE 'member' END,
		       v.org, v.team
		FROM memberships m JOIN servers v ON v.slug = m.slug
		WHERE m.account_id = $1
		UNION
		-- An org's owners and admins are in every one of its teams.
		SELECT v.slug, v.name, v.host, v.plan, v.status, '', 'owner', v.org, v.team
		FROM org_members o JOIN servers v ON v.org = o.org
		WHERE o.account_id = $1 AND o.role IN ('owner','admin')
		  AND NOT EXISTS(SELECT 1 FROM memberships m WHERE m.account_id = $1 AND m.slug = v.slug)
		ORDER BY 2`, accountID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Server{}
	for rows.Next() {
		var v Server
		if err := rows.Scan(&v.Slug, &v.Name, &v.Host, &v.Plan, &v.Status, &v.Nick, &v.Role, &v.Org, &v.Team); err != nil {
			return nil, err
		}
		out = append(out, v)
	}
	return out, rows.Err()
}

// Membership is the authority for single sign-on: an assertion is only ever
// minted for a team this account is actually in.
func (s *Store) Membership(accountID, slug string) (*Server, error) {
	v := &Server{}
	err := s.db.QueryRow(`
		SELECT v.slug, v.name, v.host, v.plan, v.status, m.nick, m.role, v.org, v.team
		FROM memberships m JOIN servers v ON v.slug = m.slug
		WHERE m.account_id=$1 AND m.slug=$2`, accountID, slug).
		Scan(&v.Slug, &v.Name, &v.Host, &v.Plan, &v.Status, &v.Nick, &v.Role, &v.Org, &v.Team)
	if errors.Is(err, sql.ErrNoRows) {
		// An org's owners and admins are in every one of its teams.
		err = s.db.QueryRow(`
			SELECT v.slug, v.name, v.host, v.plan, v.status, v.org, v.team
			FROM org_members o JOIN servers v ON v.org = o.org
			WHERE o.account_id=$1 AND v.slug=$2 AND o.role IN ('owner','admin')`, accountID, slug).
			Scan(&v.Slug, &v.Name, &v.Host, &v.Plan, &v.Status, &v.Org, &v.Team)
		v.Role = "owner"
	}
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	return v, err
}

func (s *Store) AddMember(accountID, slug, nick, role string) error {
	_, err := s.db.Exec(`
		INSERT INTO memberships(account_id,slug,nick,role) VALUES($1,$2,$3,$4)
		ON CONFLICT(account_id,slug) DO UPDATE SET nick=EXCLUDED.nick`,
		accountID, slug, nick, role)
	return err
}

func (s *Store) AccountByEmail(email string) (*Account, error) {
	a := &Account{}
	err := s.db.QueryRow(`SELECT id,email,verified FROM accounts WHERE email=$1`, normaliseEmail(email)).
		Scan(&a.ID, &a.Email, &a.Verified)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	return a, err
}

// SetStatus is where billing touches the product. Whatever ends up driving it —
// a payment provider's webhook, an invoice run, an admin — writes here and
// nothing else in Gliph has to know how it was decided.
func (s *Store) SetStatus(slug, status, billingRef string) (int64, error) {
	var v int64
	err := s.db.QueryRow(`UPDATE servers SET status=$1, billing_ref=$2, shard_synced=false,
	  status_version=status_version+1 WHERE slug=$3 RETURNING status_version`,
		status, billingRef, slug).Scan(&v)
	if errors.Is(err, sql.ErrNoRows) {
		return 0, ErrNotFound
	}
	return v, err
}

// MarkSynced records that the shard has this version of the status. A change
// that landed in between has a newer version, stays unsynced and goes next.
func (s *Store) MarkSynced(slug string, version int64) {
	s.db.Exec(`UPDATE servers SET shard_synced=true WHERE slug=$1 AND status_version=$2`, slug, version)
}

type pendingStatus struct {
	Status  string
	Version int64
}

// Unsynced lists the teams whose shard has not confirmed their status.
func (s *Store) Unsynced() (map[string]pendingStatus, error) {
	rows, err := s.db.Query(`SELECT slug,status,status_version FROM servers WHERE NOT shard_synced`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[string]pendingStatus{}
	for rows.Next() {
		var slug string
		var p pendingStatus
		if err := rows.Scan(&slug, &p.Status, &p.Version); err != nil {
			return nil, err
		}
		out[slug] = p
	}
	return out, rows.Err()
}

// ---- orgs ----

type Org struct {
	Slug string `json:"slug"`
	Name string `json:"name"`
	// Role is the caller's in this org: owner | admin | member.
	Role string `json:"role,omitempty"`
}

const (
	OrgOwner  = "owner"
	OrgAdmin  = "admin"
	OrgMember = "member"
)

// CreateOrg records an org and makes its creator the owner, in one step. An
// org's host is <slug>.<domain>, so a team that already owns that host takes
// the name too.
func (s *Store) CreateOrg(slug, name, host, accountID string) (*Org, error) {
	tx, err := s.db.Begin()
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	if err := lockName(tx, slug); err != nil {
		return nil, err
	}
	var taken bool
	if err := tx.QueryRow(`SELECT EXISTS(SELECT 1 FROM servers WHERE host=$1 OR slug=$2)`, host, slug).Scan(&taken); err != nil {
		return nil, err
	}
	if taken {
		return nil, ErrTaken
	}
	if _, err := tx.Exec(`INSERT INTO orgs(slug,name,created_by) VALUES($1,$2,$3)`, slug, name, accountID); err != nil {
		if strings.Contains(strings.ToLower(err.Error()), "unique") || strings.Contains(err.Error(), "duplicate") {
			return nil, ErrTaken
		}
		return nil, err
	}
	if _, err := tx.Exec(`INSERT INTO org_members(account_id,org,role) VALUES($1,$2,$3)`, accountID, slug, OrgOwner); err != nil {
		return nil, err
	}
	return &Org{Slug: slug, Name: name, Role: OrgOwner}, tx.Commit()
}

func (s *Store) OrgsFor(accountID string) ([]Org, error) {
	rows, err := s.db.Query(`
		SELECT o.slug, o.name, m.role FROM org_members m JOIN orgs o ON o.slug = m.org
		WHERE m.account_id=$1 ORDER BY o.name`, accountID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Org{}
	for rows.Next() {
		var o Org
		if err := rows.Scan(&o.Slug, &o.Name, &o.Role); err != nil {
			return nil, err
		}
		out = append(out, o)
	}
	return out, rows.Err()
}

// OrgRole is the account's role in the org, or ErrNotFound.
func (s *Store) OrgRole(accountID, org string) (string, error) {
	var role string
	err := s.db.QueryRow(`SELECT role FROM org_members WHERE account_id=$1 AND org=$2`, accountID, org).Scan(&role)
	if errors.Is(err, sql.ErrNoRows) {
		return "", ErrNotFound
	}
	return role, err
}

// JoinOrg adds an account as a member, leaving an existing role alone.
func (s *Store) JoinOrg(accountID, org string) error {
	_, err := s.db.Exec(`
		INSERT INTO org_members(account_id,org,role) VALUES($1,$2,$3)
		ON CONFLICT(account_id,org) DO NOTHING`, accountID, org, OrgMember)
	return err
}

// TeamOrg is the org a team belongs to, "" for a team on its own host.
func (s *Store) TeamOrg(slug string) string {
	var org string
	s.db.QueryRow(`SELECT org FROM servers WHERE slug=$1`, slug).Scan(&org)
	return org
}

// lockName serialises everything that claims the name <name>.<domain>: an
// org, or a team on its own host. Held to the end of the transaction.
func lockName(tx *sql.Tx, name string) error {
	_, err := tx.Exec(`SELECT pg_advisory_xact_lock(hashtext('name:' || $1))`, name)
	return err
}

// OrgTeams is every team of an org, with the shard each lives on.
func (s *Store) OrgTeams(org string) ([]Server, error) {
	rows, err := s.db.Query(`SELECT slug, name, host, shard FROM servers WHERE org=$1 ORDER BY slug`, org)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Server{}
	for rows.Next() {
		var v Server
		if err := rows.Scan(&v.Slug, &v.Name, &v.Host, &v.Shard); err != nil {
			return nil, err
		}
		out = append(out, v)
	}
	return out, rows.Err()
}

// DemoteInOrg makes the account a member of the org and records a demotion
// for every team of it, in one transaction: from the commit on, every
// assertion says member, and Reconcile will reach every team.
func (s *Store) DemoteInOrg(accountID, email, org string) error {
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err := tx.Exec(`
		INSERT INTO org_members(account_id,org,role) VALUES($1,$2,$3)
		ON CONFLICT(account_id,org) DO UPDATE SET role=EXCLUDED.role`, accountID, org, OrgMember); err != nil {
		return err
	}
	if _, err := tx.Exec(`
		INSERT INTO pending_demotions(slug,email,org) SELECT slug,$2,$1 FROM servers WHERE org=$1
		ON CONFLICT DO NOTHING`, org, email); err != nil {
		return err
	}
	return tx.Commit()
}

type pendingDemotion struct{ Slug, Email, Org string }

func (s *Store) PendingDemotions() ([]pendingDemotion, error) {
	rows, err := s.db.Query(`SELECT slug,email,org FROM pending_demotions ORDER BY slug`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []pendingDemotion
	for rows.Next() {
		var d pendingDemotion
		if err := rows.Scan(&d.Slug, &d.Email, &d.Org); err != nil {
			return nil, err
		}
		out = append(out, d)
	}
	return out, rows.Err()
}

func (s *Store) DemotionDone(slug, email string) {
	s.db.Exec(`DELETE FROM pending_demotions WHERE slug=$1 AND email=$2`, slug, email)
}

// OrgRoleByEmail is OrgRole for an address; "" when not in the org.
func (s *Store) OrgRoleByEmail(email, org string) string {
	var role string
	s.db.QueryRow(`SELECT m.role FROM org_members m JOIN accounts a ON a.id = m.account_id
		WHERE a.email=$1 AND m.org=$2`, email, org).Scan(&role)
	return role
}

// orgOfHost is the org a team address belongs to: "acme" for
// "acme.gliph.chat/ops", "" for a team on its own host.
func orgOfHost(host string) string {
	h, _, ok := strings.Cut(host, "/")
	if !ok {
		return ""
	}
	label, _, _ := strings.Cut(h, ".")
	return label
}

// PromoteInOrg sets an owner or admin role and drops any demotion of the same
// account in that org that has not reached its shard yet, in one step.
func (s *Store) PromoteInOrg(accountID, email, org, role string) error {
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err := tx.Exec(`
		INSERT INTO org_members(account_id,org,role) VALUES($1,$2,$3)
		ON CONFLICT(account_id,org) DO UPDATE SET role=EXCLUDED.role`, accountID, org, role); err != nil {
		return err
	}
	if _, err := tx.Exec(`DELETE FROM pending_demotions WHERE org=$1 AND email=$2`, org, email); err != nil {
		return err
	}
	return tx.Commit()
}

func (s *Store) OrgOwners(org string) int {
	var n int
	s.db.QueryRow(`SELECT COUNT(*) FROM org_members WHERE org=$1 AND role=$2`, org, OrgOwner).Scan(&n)
	return n
}
