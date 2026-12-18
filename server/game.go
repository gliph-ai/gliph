package main

// The relay for the Godot room0 (docs/plans/room0-godot.md, docs/protocol.md
// #Room in the game). It simulates nothing. Whoever touched a thing last runs
// its physics and streams it, and this file decides who that is.
//
// One lock covers the order: a claim is settled and queued to every socket
// under gameMu, so everyone hears the same claims in the same order, the person
// who made one included. Everything here lives in memory and is gone when the
// last person leaves.
//
// The browser's room keeps its own frames in room.go until it is removed.

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"net/http"
	"slices"
	"strings"
	"sync/atomic"
	"time"

	"github.com/coder/websocket"
)

const (
	gameSilence   = 45 * time.Second // a client sends something every 2 s
	gameMaxFrame  = 16 << 10
	gameMaxThings = 32  // in one frame
	gameReach     = 2.5 // metres, to take something out of another person's hands

	gameTicketLife  = 24 * time.Hour
	gameTicketsEach = 8 // per person; a ninth drops the oldest
	gameTicketConns = 3 // one, and the old ones a bad line has left hanging
)

// gameMap is one place: what can be touched in it, and how far a thing can be
// from the middle of the floor. In the office those are the walls: nobody parks
// the ball where the others cannot reach it.
type gameMap struct {
	things []string
	half   [3]float64
	quiet  bool // people work here: no live voice
}

// gameMaps is every place that exists in the game, with its things as room0
// names them. A new one goes here first.
var gameMaps = map[string]gameMap{
	"office": {gameChairs(6, "ball", "vase_1", "vase_2", "vase_3"), [3]float64{6, 3.1, 4.5}, true},
	"garden": {gameChairs(10, "ball"), [3]float64{40, 20, 40}, true},
	"beach":  {gameChairs(6, "ball"), [3]float64{40, 20, 40}, false},
	"camp":   {gameChairs(6, "ball"), [3]float64{40, 20, 40}, false},

	"kitchen":  {gameChairs(4, "ball"), [3]float64{7, 3.5, 7}, false},
	"lounge":   {gameChairs(10, "ball"), [3]float64{8, 3.5, 8}, false},
	"sea":      {gameChairs(5, "ball", "boat"), [3]float64{70, 20, 70}, false},
	"dunes":    {gameChairs(4, "ball", "buggy"), [3]float64{70, 30, 70}, false},
	"space":    {gameChairs(6, "ball"), [3]float64{10, 6, 10}, false},
	"terminal": {gameChairs(4, "ball"), [3]float64{30, 20, 30}, true},
}

// gameDrives is the seat that drives each vehicle: the boat and the buggy move
// for whoever sits there, and for nobody else.
var gameDrives = map[string]string{"boat": "chair_2", "buggy": "chair_2"}

func gameChairs(n int, things ...string) []string {
	for i := range n {
		things = append(things, fmt.Sprintf("chair_%d", i))
	}
	return things
}

// gamePose is how a person stands. Decoding into it and encoding it again is
// what keeps extra keys out of the relay (the room.go rule).
type gamePose struct {
	P      [3]float64 `json:"p"` // metres, y up
	H      float64    `json:"h"` // heading
	Look   int        `json:"look"`
	Typing bool       `json:"typing"`
	Throw  bool       `json:"throw"` // arm going back
	Do     string     `json:"do"`    // the last gesture, and how many there were
	N      int        `json:"n"`
	Voice  bool       `json:"voice"`  // in the live voice of this place
	Writes bool       `json:"writes"` // is writing a chat line
	Away   bool       `json:"away"`
}

// gameBody is where a thing is and how it moves.
type gameBody struct {
	P    [3]float64 `json:"p"`
	Q    [4]float64 `json:"q"`
	V    [3]float64 `json:"v"`
	W    [3]float64 `json:"w"`
	Rest bool       `json:"rest"`
}

// gameThing is the record of one object: who holds it, who runs its physics,
// and where it was last. A chair is one too: holding it is sitting in it. Claim
// is the rev at which it last changed owner; an update has to name it, so one
// from before the thing was lost and won back is not taken for a new one.
//
// A ball or a vase can be carried through a door. Where it then is, it goes by
// its home and its name ("office.ball"); at home its record stays, with Place
// saying where it went. It is back when the place it was taken to empties, or
// when someone brings it.
type gameThing struct {
	ID     string   `json:"id"`
	Owner  string   `json:"owner"`
	Holder string   `json:"holder"`
	Claim  int64    `json:"claim"`
	Place  string   `json:"place,omitempty"`
	S      gameBody `json:"s"`
}

// gameSeat is one running game. A person with two of them is two sessions.
type gameSeat struct {
	conn    *Conn
	session string
	name    string // as it was on joining: /nick changes the user under another lock
	channel string
	place   string
	pose    gamePose
	heard   time.Time
}

type gamePlace struct {
	seats  []*gameSeat // oldest first
	things map[string]*gameThing
	rev    int64 // counts everything a client may not miss
}

func clampAll(vs ...*float64) {
	for _, v := range vs {
		*v = clampCoord(*v)
	}
}

func (p *gamePose) clean() {
	clampAll(&p.P[0], &p.P[1], &p.P[2], &p.H)
	// the names of movements: lower-case letters, digits and underscores
	if len(p.Do) > roomMaxKind || strings.Trim(p.Do, "abcdefghijklmnopqrstuvwxyz0123456789_") != "" {
		p.Do = ""
	}
}

func (b *gameBody) clean(half [3]float64) {
	for i := range 3 {
		clampAll(&b.V[i], &b.W[i])
		b.P[i] = max(-half[i], min(half[i], b.P[i]))
	}
	for i := range 4 {
		clampAll(&b.Q[i])
	}
}

func (g *gameSeat) view() map[string]any {
	return map[string]any{"session": g.session, "user_id": g.conn.user.ID, "name": g.name, "s": g.pose}
}

func (p *gamePlace) all(t string, d map[string]any) {
	d["rev"] = p.rev
	for _, g := range p.seats {
		g.conn.Send(Frame{T: t, D: d})
	}
}

// event tells everyone in the place something they may not miss. A client that
// finds a gap in rev asks for the whole state with game.sync.
func (p *gamePlace) event(cid, typ string, d map[string]any) {
	p.rev++
	d["channel"], d["type"] = cid, typ
	p.all("game.event", d)
}

// state is everything. ref comes back from the sync that asked for it: the
// sender's last claim by then, so it knows which claims this already counts.
func (p *gamePlace) state(g *gameSeat, ref int64) Frame {
	people := make([]map[string]any, 0, len(p.seats))
	for _, x := range p.seats {
		people = append(people, x.view())
	}
	things := make([]gameThing, 0, len(p.things))
	for _, t := range p.things {
		things = append(things, *t)
	}
	return Frame{T: "game.state", D: map[string]any{"channel": g.channel, "place": g.place,
		"you": g.session, "ref": ref, "rev": p.rev, "people": people, "things": things}}
}

func gameKey(cid, place string) string { return cid + "/" + place }

// gameSweep puts people out of a place: `also`, anyone no longer in the channel,
// and anyone silent too long. They all go before the first word about it, so
// nobody who is out hears the rest. What they held is let go; what is still
// moving goes to the person who has been there longest, to finish the motion.
// Caller holds gameMu and read `members` just before taking it.
func (s *Server) gameSweep(cid, place string, members []string, also *gameSeat) {
	p := s.gamePlaces[gameKey(cid, place)]
	if p == nil {
		return
	}
	var out []*gameSeat
	p.seats = slices.DeleteFunc(p.seats, func(g *gameSeat) bool {
		if g != also && slices.Contains(members, g.conn.user.ID) && time.Since(g.heard) < gameSilence {
			return false
		}
		out = append(out, g)
		return true
	})
	for _, g := range out {
		delete(s.gameSeats, g.conn)
		if g != also {
			g.conn.Send(Frame{T: "game.out", D: map[string]any{"channel": cid}})
		}
	}
	if len(out) > 0 {
		s.roomChanged(cid)
	}
	if len(p.seats) == 0 {
		delete(s.gamePlaces, gameKey(cid, place))
		for id := range p.things {
			s.gameHome(cid, id, members)
		}
		return
	}
	for _, g := range out {
		p.event(cid, "leave", map[string]any{"session": g.session})
		for _, t := range p.things {
			if t.Owner != g.session {
				continue
			}
			t.Holder, t.Owner, t.Claim = "", "", p.rev+1
			if !t.S.Rest {
				t.Owner = p.seats[0].session
			}
			p.event(cid, "thing", map[string]any{"thing": *t})
		}
	}
}

// gameHome puts a thing that was carried here back where it belongs.
func (s *Server) gameHome(cid, id string, members []string) {
	home, name, away := strings.Cut(id, ".")
	if away { // nobody who is out of the channel hears of it
		s.gameSweep(cid, home, members, nil)
	}
	if p := s.gamePlaces[gameKey(cid, home)]; away && p != nil && p.things[name] != nil {
		delete(p.things, name)
		p.event(cid, "home", map[string]any{"id": name})
	}
}

func gameLoose(id string) bool {
	_, name, away := strings.Cut(id, ".")
	if !away {
		name = id
	}
	return strings.HasPrefix(name, "ball") || strings.HasPrefix(name, "vase")
}

// gameCarry takes what someone holds out of the place they leave for `to`, and
// returns the name it has there. Empty: they hold no such thing.
func (s *Server) gameCarry(g *gameSeat, id, to string) string {
	p := s.gamePlaces[gameKey(g.channel, g.place)]
	t := p.things[id]
	if t == nil || t.Holder != g.session || !gameLoose(id) || to == g.place {
		return ""
	}
	home, name, guest := strings.Cut(id, ".")
	if guest {
		delete(p.things, id)
		p.event(g.channel, "home", map[string]any{"id": id})
	} else {
		home, name = g.place, id
		*t = gameThing{ID: id, Claim: p.rev + 1, Place: to, S: gameBody{Rest: true}}
		p.event(g.channel, "thing", map[string]any{"thing": *t})
	}
	if home == to {
		return name
	}
	if h := s.gamePlaces[gameKey(g.channel, home)]; guest && h != nil && h.things[name] != nil {
		h.things[name].Place = to
	}
	return home + "." + name
}

// gameDisconnect is game.leave, and what a closed socket does.
func (s *Server) gameDisconnect(c *Conn) {
	s.gameMu.Lock()
	g := s.gameSeats[c]
	s.gameMu.Unlock()
	if g == nil {
		return
	}
	members := s.St.MemberIDs(g.channel) // not under the lock: it is a query
	s.gameMu.Lock()
	defer s.gameMu.Unlock()
	if s.gameSeats[c] == g {
		s.gameSweep(g.channel, g.place, members, g)
	}
}

type gameMsg struct {
	Channel string    `json:"channel"`
	Place   string    `json:"place"`
	S       *gamePose `json:"s"`
	Things  []struct {
		ID    string   `json:"id"`
		Claim int64    `json:"claim"`
		S     gameBody `json:"s"`
	} `json:"things"`

	// game.claim; ref in game.sync too
	ID    string   `json:"id"`
	Hold  bool     `json:"hold"`
	Steal bool     `json:"steal"` // out of someone's hands
	Ref   int64    `json:"ref"`
	Body  gameBody `json:"body"`

	Carry string `json:"carry"` // game.join: the thing in hand comes along

	// game.rtc: opaque SDP/ICE between two people in the same voice (see p2p.go)
	To      string          `json:"to"`
	Kind    string          `json:"kind"`
	Payload json.RawMessage `json:"payload"`
}

// handleGameFrame answers game.*. Returns false if the frame is not one of ours.
func (s *Server) handleGameFrame(c *Conn, typ string, raw json.RawMessage) bool {
	switch typ {
	case "game.join", "game.send", "game.claim", "game.sync", "game.leave", "game.rtc":
	default:
		return false
	}
	var d gameMsg
	if len(raw) > gameMaxFrame || json.Unmarshal(raw, &d) != nil || len(d.Things) > gameMaxThings {
		s.errTo(c, "", errors.New("malformed game frame"))
		return true
	}
	if typ == "game.leave" {
		s.gameDisconnect(c)
		return true
	}
	if s.throttled(c, "room", d.Channel) {
		return true
	}
	if typ == "game.join" {
		if _, ok := gameMaps[d.Place]; !ok {
			s.errTo(c, d.Channel, errors.New("no such place"))
			return true
		}
	}
	// Read on every frame: someone removed from the channel neither moves nor
	// hears the others from the next frame on.
	members := s.St.MemberIDs(d.Channel)

	s.gameMu.Lock()
	defer s.gameMu.Unlock()

	if typ == "game.join" {
		// Once more, now that nothing can come in between: a join that waited for
		// the lock while its sender was removed must not show them the room.
		members = s.St.MemberIDs(d.Channel)
		if g := s.gameSeats[c]; g != nil { // out of where it was before
			if g.channel == d.Channel {
				s.gameSweep(g.channel, g.place, members, nil)
			}
			if g.channel == d.Channel && slices.Contains(members, c.user.ID) && s.gameAt(c, d.Channel) != nil {
				d.Carry = s.gameCarry(g, d.Carry, d.Place)
			} else {
				d.Carry = ""
			}
			s.gameSweep(g.channel, g.place, s.St.MemberIDs(g.channel), g)
		} else {
			d.Carry = ""
		}
	}
	if g := s.gameSeats[c]; g != nil && g.channel == d.Channel {
		s.gameSweep(d.Channel, g.place, members, nil)
	} else if typ == "game.join" {
		s.gameSweep(d.Channel, d.Place, members, nil)
	}
	if !slices.Contains(members, c.user.ID) {
		s.errTo(c, d.Channel, errors.New("you are not in that channel"))
		if typ != "game.join" { // again each time: the first one may have been lost
			c.Send(Frame{T: "game.out", D: map[string]any{"channel": d.Channel}})
		}
		return true
	}

	if typ == "game.join" {
		s.gameJoin(c, &d)
		return true
	}
	g, p := s.gameSeats[c], s.gameAt(c, d.Channel)
	if p == nil { // never joined, or out after a long silence: the client joins again
		c.Send(Frame{T: "game.out", D: map[string]any{"channel": d.Channel}})
		return true
	}
	g.heard = time.Now()
	switch typ {
	case "game.sync":
		c.Send(p.state(g, d.Ref))
	case "game.claim":
		s.gameClaim(g, p, &d)
	case "game.send":
		s.gameSend(g, p, &d)
	case "game.rtc":
		s.gameRTC(g, p, &d)
	}
	return true
}

// gameAt is the place this socket is in, nil when it is not in that channel's
// game. Caller holds gameMu.
func (s *Server) gameAt(c *Conn, cid string) *gamePlace {
	g := s.gameSeats[c]
	if g == nil || g.channel != cid {
		return nil
	}
	return s.gamePlaces[gameKey(g.channel, g.place)]
}

func (s *Server) gameJoin(c *Conn, d *gameMsg) {
	key := gameKey(d.Channel, d.Place)
	p := s.gamePlaces[key]
	if p == nil {
		p = &gamePlace{things: map[string]*gameThing{}}
		for k, o := range s.gamePlaces { // what is out of here already
			cid, place, _ := strings.Cut(k, "/")
			for id := range o.things {
				if home, name, away := strings.Cut(id, "."); away && cid == d.Channel && home == d.Place {
					p.things[name] = &gameThing{ID: name, Place: place, S: gameBody{Rest: true}}
				}
			}
		}
		s.gamePlaces[key] = p
	}
	g := &gameSeat{conn: c, session: id("g"), name: c.user.Nick, channel: d.Channel, place: d.Place, heard: time.Now(),
		pose: gamePose{Look: -1}}
	if d.S != nil {
		g.pose = *d.S
		g.pose.clean()
		g.pose.Voice = g.pose.Voice && !gameMaps[d.Place].quiet
	}
	s.gameSeats[c] = g
	p.event(d.Channel, "join", map[string]any{"person": g.view()}) // before the seat exists: the state below is the newcomer's copy
	p.seats = append(p.seats, g)
	if d.Carry != "" { // in their hands from the first moment
		t := &gameThing{ID: d.Carry, Owner: g.session, Holder: g.session, Claim: p.rev + 1, S: gameBody{P: g.pose.P, Q: [4]float64{0, 0, 0, 1}}}
		p.things[d.Carry] = t
		p.event(d.Channel, "thing", map[string]any{"thing": *t})
	}
	c.Send(p.state(g, 0))
	s.roomChanged(d.Channel)
}

// gameRTC passes voice signalling to the one person it is for, and only between
// two who are both in the voice of this place.
func (s *Server) gameRTC(g *gameSeat, p *gamePlace, d *gameMsg) {
	for _, o := range p.seats {
		if o.session == d.To && o != g && o.pose.Voice && g.pose.Voice {
			o.conn.Send(Frame{T: "game.rtc", D: map[string]any{"channel": d.Channel, "from": g.session,
				"kind": capRunes(d.Kind, roomMaxKind), "payload": d.Payload}})
		}
	}
}

// gameOccupants adds the people in the game to a channel's live strip.
func (s *Server) gameOccupants(cid string) []roomOccupant {
	s.gameMu.Lock()
	defer s.gameMu.Unlock()
	var out []roomOccupant
	for _, g := range s.gameSeats {
		if g.channel == cid {
			out = append(out, roomOccupant{UserID: g.conn.user.ID, Name: g.name, Room: g.place, Voice: g.pose.Voice})
		}
	}
	return out
}

// gameClaim settles who a thing belongs to. Touching wins, except that nobody
// takes what another person holds, unless they stand next to them and mean to.
func (s *Server) gameClaim(g *gameSeat, p *gamePlace, d *gameMsg) {
	t := p.things[d.ID]
	if t == nil && !slices.Contains(gameMaps[g.place].things, d.ID) {
		s.errTo(g.conn, d.Channel, errors.New("no such thing"))
		return
	}
	no := t != nil && (t.Place != "" || t.Holder != "" && t.Holder != g.session && !(d.Steal && d.Hold && gameLoose(d.ID) && p.close(g, t.Holder)))
	no = no || !p.gameDriven(d.ID, g.session)
	if d.Hold { // two hands and one seat: one thing and one chair each
		for _, o := range p.things {
			no = no || o.Holder == g.session && o.ID != d.ID && gameChair(o.ID) == gameChair(d.ID)
		}
	}
	if no {
		if t == nil {
			t = &gameThing{ID: d.ID, S: d.Body}
		}
		g.conn.Send(Frame{T: "game.refused", D: map[string]any{"channel": d.Channel, "ref": d.Ref, "thing": *t}})
		return
	}
	if t == nil {
		t = &gameThing{ID: d.ID}
		p.things[d.ID] = t
	}
	d.Body.clean(gameMaps[g.place].half)
	t.Owner, t.Holder, t.S, t.Claim = g.session, "", d.Body, p.rev+1
	if d.Hold {
		t.Holder = g.session
	}
	p.event(d.Channel, "thing", map[string]any{"thing": *t, "ref": d.Ref})
	for id, seat := range gameDrives { // out of the driving seat: the vehicle stops where it is, and is nobody's
		if v := p.things[id]; seat == d.ID && !d.Hold && v != nil && v.Owner == g.session {
			v.Owner, v.Claim = "", p.rev+1
			v.S.V, v.S.W, v.S.Rest = [3]float64{}, [3]float64{}, true
			p.event(d.Channel, "thing", map[string]any{"thing": *v})
		}
	}
}

// gameDriven says whether a thing may be moved by this person: anything that is
// not a vehicle, and a vehicle while they sit in its first seat.
func (p *gamePlace) gameDriven(id, session string) bool {
	seat, ok := gameDrives[id]
	return !ok || p.things[seat] != nil && p.things[seat].Holder == session
}

// close says whether someone is within reach of another person.
func (p *gamePlace) close(g *gameSeat, session string) bool {
	for _, o := range p.seats {
		if o.session == session {
			a, b := g.pose.P, o.pose.P
			return math.Hypot(math.Hypot(a[0]-b[0], a[1]-b[1]), a[2]-b[2]) < gameReach
		}
	}
	return false
}

func gameChair(id string) bool { return strings.HasPrefix(id, "chair") }

// gameSend relays where a person and the things they run are. Positions along
// the way may be lost on a slow line. Where something rests, and that it moves
// again, are events.
func (s *Server) gameSend(g *gameSeat, p *gamePlace, d *gameMsg) {
	if d.S != nil {
		d.S.clean()
		d.S.Voice = d.S.Voice && !gameMaps[g.place].quiet
		if g.pose.Voice != d.S.Voice {
			s.roomChanged(d.Channel)
		}
		g.pose = *d.S
	}
	moving := []gameThing{}
	var settled []gameThing
	seen := map[string]bool{} // once each: every settled one is an event for everybody
	for _, u := range d.Things {
		t := p.things[u.ID]
		if seen[u.ID] || t == nil || t.Owner != g.session || t.Claim != u.Claim || !p.gameDriven(u.ID, g.session) { // lost it while this was on its way
			continue
		}
		seen[u.ID] = true
		u.S.clean(gameMaps[g.place].half)
		was := t.S
		t.S = u.S
		if was.Rest != t.S.Rest || (t.S.Rest && was != t.S) {
			settled = append(settled, *t)
		} else if !was.Rest {
			moving = append(moving, *t)
		}
	}
	p.all("game.move", map[string]any{"channel": d.Channel, "session": g.session, "s": g.pose, "things": moving})
	for _, t := range settled {
		p.event(d.Channel, "thing", map[string]any{"thing": t})
	}
}

// ---- tickets ----

// A gameTicket lets a running game onto the socket without the account's token:
// game.* frames, for one channel, and nothing else. The Gliph app asks for it
// and hands it over. In memory: after a restart the game asks for a new one.
type gameTicket struct {
	token   string // the session that asked: signed out means no more games
	channel string
	made    time.Time
	conns   int
}

// gameSockets lists the game connections of an account, or all of them.
func (s *Server) gameSockets(uid string) []*Conn {
	s.gameMu.Lock()
	defer s.gameMu.Unlock()
	var out []*Conn
	for c := range s.gameConns {
		if uid == "" || c.user.ID == uid {
			out = append(out, c)
		}
	}
	return out
}

func (s *Server) gameRoutes(mux *http.ServeMux) {
	mux.HandleFunc("POST /api/game/ticket", func(w http.ResponseWriter, r *http.Request) {
		u, err := s.authUser(r)
		if err != nil {
			failAuth(w, err)
			return
		}
		cid := r.URL.Query().Get("channel")
		if _, ok := s.St.MemberRole(cid, u.ID); !ok {
			fail(w, 403, "not a member of that channel")
			return
		}
		ticket := token()
		s.gameMu.Lock()
		defer s.gameMu.Unlock()
		var old []string
		for k, t := range s.gameTickets {
			if time.Since(t.made) > gameTicketLife {
				delete(s.gameTickets, k)
			} else if t.token == bearer(r) {
				old = append(old, k)
			}
		}
		if len(old) >= gameTicketsEach {
			delete(s.gameTickets, slices.MinFunc(old, func(a, b string) int { return s.gameTickets[a].made.Compare(s.gameTickets[b].made) }))
		}
		s.gameTickets[ticket] = &gameTicket{token: bearer(r), channel: cid, made: time.Now()}
		writeJSON(w, 200, map[string]any{"ticket": ticket})
	})

	mux.HandleFunc("GET /api/game/socket", func(w http.ResponseWriter, r *http.Request) {
		s.gameMu.Lock()
		t := s.gameTickets[strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")]
		if t != nil && (time.Since(t.made) > gameTicketLife || t.conns >= gameTicketConns) {
			t = nil
		}
		if t != nil {
			t.conns++
		}
		s.gameMu.Unlock()
		if t == nil {
			fail(w, 401, "ask for a new ticket")
			return
		}
		defer func() {
			s.gameMu.Lock()
			t.conns--
			s.gameMu.Unlock()
		}()
		u, err := s.St.UserByToken(t.token)
		if err != nil {
			failAuth(w, err)
			return
		}
		ws, err := websocket.Accept(w, r, nil)
		if err != nil {
			return
		}
		defer ws.CloseNow()
		ws.SetReadLimit(gameMaxFrame + 1<<10)
		ctx, cancel := context.WithCancel(r.Context())
		defer cancel()
		// Not in s.conns: nothing said in a channel, and no channel list, ever
		// goes down this socket.
		c := &Conn{srv: s, ws: ws, user: u, client: "room0", out: make(chan Frame, 64)}
		go c.write(ctx)
		defer c.close()
		defer s.gameDisconnect(c)
		s.gameMu.Lock()
		s.gameConns[c] = true
		s.gameMu.Unlock()
		defer func() {
			s.gameMu.Lock()
			delete(s.gameConns, c)
			s.gameMu.Unlock()
		}()
		var heard atomic.Int64
		heard.Store(time.Now().UnixNano())
		go func() { // signed out, suspended, expired or silent: no more game
			tick := time.NewTicker(s.gameWatch)
			defer tick.Stop()
			for {
				select {
				case <-ctx.Done():
					return
				case <-tick.C:
				}
				_, err := s.St.UserByToken(t.token)
				if err != nil || time.Since(t.made) > gameTicketLife || time.Since(time.Unix(0, heard.Load())) > gameSilence {
					ws.CloseNow()
					return
				}
			}
		}()
		for {
			_, data, err := ws.Read(ctx)
			if err != nil {
				return
			}
			heard.Store(time.Now().UnixNano())
			var f struct {
				T string          `json:"t"`
				D json.RawMessage `json:"d"`
			}
			var d struct {
				Channel string `json:"channel"`
			}
			if json.Unmarshal(data, &f) != nil || json.Unmarshal(f.D, &d) != nil || d.Channel != t.channel || !s.handleGameFrame(c, f.T, f.D) {
				s.errTo(c, t.channel, errors.New("not a frame for this game"))
			}
		}
	})
}
