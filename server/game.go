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
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"strings"
	"time"
)

const (
	gameSilence   = 45 * time.Second // a client sends something every 2 s
	gameMaxFrame  = 16 << 10
	gameMaxThings = 32 // in one frame
)

// gameMap is one place: what can be touched in it, and how far a thing can be
// from the middle of the floor. In the office those are the walls: nobody parks
// the ball where the others cannot reach it.
type gameMap struct {
	things []string
	half   [3]float64
}

// gameMaps is every place that exists in the game, with its things as room0
// names them. A new one goes here first.
var gameMaps = map[string]gameMap{
	"office": {gameChairs(6, "ball", "vase_1", "vase_2", "vase_3"), [3]float64{6, 3.1, 4.5}},
	"garden": {gameChairs(8, "ball"), [3]float64{40, 20, 40}},
	"beach":  {gameChairs(4, "ball"), [3]float64{40, 20, 40}},
	"camp":   {gameChairs(6, "ball"), [3]float64{40, 20, 40}},
}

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
type gameThing struct {
	ID     string   `json:"id"`
	Owner  string   `json:"owner"`
	Holder string   `json:"holder"`
	Claim  int64    `json:"claim"`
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
	if len(p.seats) == 0 {
		delete(s.gamePlaces, gameKey(cid, place))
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
	ID   string   `json:"id"`
	Hold bool     `json:"hold"`
	Ref  int64    `json:"ref"`
	Body gameBody `json:"body"`
}

// handleGameFrame answers game.*. Returns false if the frame is not one of ours.
func (s *Server) handleGameFrame(c *Conn, typ string, raw json.RawMessage) bool {
	switch typ {
	case "game.join", "game.send", "game.claim", "game.sync", "game.leave":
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
		s.gameDisconnect(c) // from where it was before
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
		s.gamePlaces[key] = p
	}
	g := &gameSeat{conn: c, session: id("g"), name: c.user.Nick, channel: d.Channel, place: d.Place, heard: time.Now(),
		pose: gamePose{Look: -1}}
	if d.S != nil {
		g.pose = *d.S
		g.pose.clean()
	}
	s.gameSeats[c] = g
	p.event(d.Channel, "join", map[string]any{"person": g.view()}) // before the seat exists: the state below is the newcomer's copy
	p.seats = append(p.seats, g)
	c.Send(p.state(g, 0))
}

// gameClaim settles who a thing belongs to. Touching wins, except that nobody
// takes what another person holds.
func (s *Server) gameClaim(g *gameSeat, p *gamePlace, d *gameMsg) {
	if !slices.Contains(gameMaps[g.place].things, d.ID) {
		s.errTo(g.conn, d.Channel, errors.New("no such thing"))
		return
	}
	t := p.things[d.ID]
	no := t != nil && t.Holder != "" && t.Holder != g.session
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
}

func gameChair(id string) bool { return strings.HasPrefix(id, "chair") }

// gameSend relays where a person and the things they run are. Positions along
// the way may be lost on a slow line. Where something rests, and that it moves
// again, are events.
func (s *Server) gameSend(g *gameSeat, p *gamePlace, d *gameMsg) {
	if d.S != nil {
		d.S.clean()
		g.pose = *d.S
	}
	moving := []gameThing{}
	var settled []gameThing
	seen := map[string]bool{} // once each: every settled one is an event for everybody
	for _, u := range d.Things {
		t := p.things[u.ID]
		if seen[u.ID] || t == nil || t.Owner != g.session || t.Claim != u.Claim { // lost it while this was on its way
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
