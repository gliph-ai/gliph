package main

import (
	"encoding/json"
	"reflect"
	"slices"
	"testing"
	"time"
)

// gameFrames pulls out the game frames, as the plain JSON a client would see.
func gameFrames(t *testing.T, c *Conn, typ string) []map[string]any {
	t.Helper()
	var out []map[string]any
	for _, f := range drain(c) {
		if f.T == typ {
			var d map[string]any
			if err := json.Unmarshal(raw(t, f.D), &d); err != nil {
				t.Fatal(err)
			}
			out = append(out, d)
		}
	}
	return out
}

func gamePair(t *testing.T) (*Server, string, *Conn, *Conn, string, string) {
	t.Helper()
	s := testServer(t)
	dana, _ := s.St.CreateUser("dana", "d@x.io", "hunter2hunter2", "member")
	robin, _ := s.St.CreateUser("robin", "r@x.io", "hunter2hunter2", "member")
	ch, _ := s.St.ChannelByName("general")
	s.St.Join(ch.ID, dana.ID, "op")
	s.St.Join(ch.ID, robin.ID, "member")
	dc, rc := fakeConn(s, dana), fakeConn(s, robin)
	ds := gameEnter(t, s, dc, ch.ID)["you"].(string)
	rs := gameEnter(t, s, rc, ch.ID)["you"].(string)
	drain(dc)
	return s, ch.ID, dc, rc, ds, rs
}

func gameEnter(t *testing.T, s *Server, c *Conn, cid string) map[string]any {
	t.Helper()
	drain(c)
	s.handleGameFrame(c, "game.join", raw(t, map[string]any{"channel": cid, "place": "office"}))
	st := gameFrames(t, c, "game.state")
	if len(st) != 1 {
		t.Fatalf("joining answered %d states, want 1", len(st))
	}
	return st[0]
}

func gameDo(t *testing.T, s *Server, c *Conn, typ, cid string, d map[string]any) {
	t.Helper()
	d["channel"] = cid
	s.handleGameFrame(c, typ, raw(t, d))
}

func gameThingOf(d map[string]any) (owner, holder string, x float64) {
	th := d["thing"].(map[string]any)
	return th["owner"].(string), th["holder"].(string), th["s"].(map[string]any)["p"].([]any)[0].(float64)
}

// sent is an update about the thing in an event, made by someone who knows that event.
func sent(event, s map[string]any) map[string]any {
	th := event["thing"].(map[string]any)
	return map[string]any{"id": th["id"], "claim": th["claim"], "s": s}
}

func body(x float64, rest bool) map[string]any {
	return map[string]any{"p": []float64{x, 1, 0}, "q": []float64{0, 0, 0, 1}, "rest": rest}
}

func TestGameTwoKickAtOnceAndBothHearTheSameOwner(t *testing.T) {
	s, cid, dc, rc, _, rs := gamePair(t)
	gameDo(t, s, dc, "game.claim", cid, map[string]any{"id": "ball", "ref": 1, "body": body(1, false)})
	gameDo(t, s, rc, "game.claim", cid, map[string]any{"id": "ball", "ref": 1, "body": body(2, false)})
	a, b := gameFrames(t, dc, "game.event"), gameFrames(t, rc, "game.event")
	if len(a) != 2 || !reflect.DeepEqual(a, b) {
		t.Fatalf("the two heard different claims:\n%v\n%v", a, b)
	}
	if owner, _, x := gameThingOf(a[1]); owner != rs || x != 2 {
		t.Fatalf("the last to touch it does not own it: %s at %v", owner, x)
	}
	if a[1]["rev"].(float64) != a[0]["rev"].(float64)+1 {
		t.Fatal("events are not numbered in a row")
	}
	// Dana's update is late: the ball is Robin's now.
	gameDo(t, s, dc, "game.send", cid, map[string]any{"things": []any{sent(a[0], body(9, false))}})
	for _, m := range gameFrames(t, rc, "game.move") {
		if len(m["things"].([]any)) != 0 {
			t.Fatal("an update from someone who lost the ball was passed on")
		}
	}
}

func TestGameNobodyTakesWhatIsHeld(t *testing.T) {
	s, cid, dc, rc, ds, rs := gamePair(t)
	gameDo(t, s, dc, "game.claim", cid, map[string]any{"id": "ball", "hold": true, "ref": 1, "body": body(1, false)})
	drain(rc)
	gameDo(t, s, rc, "game.claim", cid, map[string]any{"id": "ball", "hold": true, "ref": 7, "body": body(2, false)})
	no := gameFrames(t, rc, "game.refused")
	if len(no) != 1 || no[0]["ref"].(float64) != 7 {
		t.Fatalf("refusal = %v", no)
	}
	if _, holder, x := gameThingOf(no[0]); holder != ds || x != 1 {
		t.Fatalf("the refusal does not say how it is: held by %q at %v", holder, x)
	}
	// Thrown: nobody holds it, the thrower still runs it, and now it can be caught.
	gameDo(t, s, dc, "game.claim", cid, map[string]any{"id": "ball", "ref": 2, "body": body(3, false)})
	ev := gameFrames(t, rc, "game.event")
	if owner, holder, _ := gameThingOf(ev[len(ev)-1]); owner != ds || holder != "" {
		t.Fatalf("after a throw: owner %q holder %q", owner, holder)
	}
	gameDo(t, s, rc, "game.claim", cid, map[string]any{"id": "ball", "hold": true, "ref": 8, "body": body(4, false)})
	ev = gameFrames(t, rc, "game.event")
	if len(ev) != 1 || ev[0]["ref"].(float64) != 8 {
		t.Fatal("a ball in the air could not be caught")
	}
	if owner, holder, _ := gameThingOf(ev[0]); owner != rs || holder != rs {
		t.Fatalf("caught by robin: owner %q holder %q", owner, holder)
	}
	// One pair of hands: a vase as well is too much, a chair is not.
	gameDo(t, s, rc, "game.claim", cid, map[string]any{"id": "vase_1", "hold": true, "ref": 9, "body": body(4, false)})
	if len(gameFrames(t, rc, "game.refused")) != 1 {
		t.Fatal("one person holds two things")
	}
	gameDo(t, s, rc, "game.claim", cid, map[string]any{"id": "chair_2", "hold": true, "ref": 10, "body": body(4, true)})
	if len(gameFrames(t, rc, "game.event")) != 1 {
		t.Fatal("could not sit down with a ball")
	}
}

func TestGameLateArrivalGetsEverything(t *testing.T) {
	s, cid, dc, rc, ds, _ := gamePair(t)
	gameDo(t, s, dc, "game.claim", cid, map[string]any{"id": "ball", "ref": 1, "body": body(1, false)})
	gameDo(t, s, dc, "game.send", cid, map[string]any{"s": map[string]any{"p": []float64{4, 0, 2}, "look": 3, "do": "wave_01", "n": 1},
		"things": []any{sent(gameFrames(t, dc, "game.event")[0], body(5, true))}})
	st := gameEnter(t, s, rc, cid)
	things, people := st["things"].([]any), st["people"].([]any)
	if len(things) != 1 || len(people) != 2 {
		t.Fatalf("state = %v", st)
	}
	if x := things[0].(map[string]any)["s"].(map[string]any)["p"].([]any)[0].(float64); x != 5 {
		t.Fatalf("the ball's resting place is %v, want 5", x)
	}
	p := people[0].(map[string]any)
	if p["session"] != ds || p["name"] != "dana" || p["s"].(map[string]any)["look"].(float64) != 3 {
		t.Fatalf("dana = %v", p)
	}
}

func TestGameRestIsNeverJustAMove(t *testing.T) {
	s, cid, dc, rc, _, _ := gamePair(t)
	gameDo(t, s, dc, "game.claim", cid, map[string]any{"id": "ball", "ref": 1, "body": body(1, false)})
	claim := gameFrames(t, rc, "game.event")[0]
	rest := map[string]any{"things": []any{sent(claim, body(5, true))}}
	gameDo(t, s, dc, "game.send", cid, rest)
	if ev := gameFrames(t, rc, "game.event"); len(ev) != 1 {
		t.Fatalf("coming to rest gave %d events, want 1", len(ev))
	}
	gameDo(t, s, dc, "game.send", cid, rest) // said again every two seconds: no news
	if ev := gameFrames(t, rc, "game.event"); len(ev) != 0 {
		t.Fatalf("resting still gave %d events", len(ev))
	}
	// It moved and stopped again, and everything in between got lost.
	gameDo(t, s, dc, "game.send", cid, map[string]any{"things": []any{sent(claim, body(6, true))}})
	if ev := gameFrames(t, rc, "game.event"); len(ev) != 1 {
		t.Fatalf("a new resting place gave %d events, want 1", len(ev))
	}
}

// The answer to a sync carries the asker's own ref, not one the server has seen:
// a claim dropped by the flood limit must not stay pending in the game.
func TestGameSyncSettlesALostClaim(t *testing.T) {
	s, cid, dc, _, _, _ := gamePair(t)
	s.Limits.Rooms = NewLimiter(0, 0)
	gameDo(t, s, dc, "game.claim", cid, map[string]any{"id": "ball", "ref": 5, "body": body(1, false)})
	s.Limits = NewLimits()
	drain(dc)
	gameDo(t, s, dc, "game.sync", cid, map[string]any{"ref": 5})
	gameDo(t, s, dc, "game.claim", cid, map[string]any{"id": "ball", "ref": 6, "body": body(2, false)})
	var got []string
	for _, f := range drain(dc) {
		got = append(got, f.T)
		if f.T == "game.state" && f.D.(map[string]any)["ref"] != int64(5) {
			t.Fatalf("ref = %v, want 5", f.D.(map[string]any)["ref"])
		}
	}
	if !slices.Equal(got, []string{"game.state", "game.event"}) {
		t.Fatalf("a claim made after the question is answered after it: %v", got)
	}
}

func TestGameOldUpdatesStayOld(t *testing.T) {
	s, cid, dc, rc, ds, _ := gamePair(t)
	gameDo(t, s, dc, "game.claim", cid, map[string]any{"id": "ball", "ref": 1, "body": body(1, false)})
	first := gameFrames(t, dc, "game.event")[0]
	gameDo(t, s, rc, "game.claim", cid, map[string]any{"id": "ball", "ref": 1, "body": body(2, false)})
	s.removeConn(rc) // robin's throw is dana's to finish
	gameDo(t, s, dc, "game.send", cid, map[string]any{"things": []any{sent(first, body(9, false))}})
	if th := s.gamePlaces[gameKey(cid, "office")].things["ball"]; th.Owner != ds || th.S.P[0] != 2 {
		t.Fatalf("an update from before robin had it counted: %+v", th)
	}
}

func TestGameLeaving(t *testing.T) {
	s, cid, dc, rc, _, rs := gamePair(t)
	gameDo(t, s, dc, "game.claim", cid, map[string]any{"id": "ball", "hold": true, "ref": 1, "body": body(1, false)})
	gameDo(t, s, dc, "game.claim", cid, map[string]any{"id": "chair_1", "hold": true, "ref": 2, "body": body(0, true)})
	drain(rc)
	s.removeConn(dc)
	got := map[string][2]string{}
	for _, e := range gameFrames(t, rc, "game.event") {
		if e["type"] == "thing" {
			o, h, _ := gameThingOf(e)
			got[e["thing"].(map[string]any)["id"].(string)] = [2]string{o, h}
		}
	}
	if got["ball"] != [2]string{rs, ""} {
		t.Fatalf("the ball falls from dana's hands, so robin runs it: %v", got["ball"])
	}
	if v, ok := got["chair_1"]; !ok || v != [2]string{"", ""} {
		t.Fatalf("the chair is free again: %v", got)
	}
	s.removeConn(rc)
	if len(s.gamePlaces) != 0 || len(s.gameSeats) != 0 {
		t.Fatal("an empty room is still remembered")
	}
}

func TestGameOutsidersAndTheSilent(t *testing.T) {
	s, cid, dc, rc, _, _ := gamePair(t)
	mallory, _ := s.St.CreateUser("mallory", "m@x.io", "hunter2hunter2", "member")
	mc := fakeConn(s, mallory)
	drain(mc)
	gameDo(t, s, mc, "game.join", cid, map[string]any{"place": "office"})
	if len(gameFrames(t, mc, "game.state")) != 0 {
		t.Fatal("someone outside the channel got in")
	}
	// Removed from the channel: the next frame from anyone ends it, also for someone who says nothing.
	s.St.Leave(cid, rc.user.ID)
	drain(rc)
	gameDo(t, s, dc, "game.send", cid, map[string]any{"s": map[string]any{"p": []float64{1, 0, 1}}})
	if f := drain(rc); len(f) != 1 || f[0].T != "game.out" {
		t.Fatalf("after being removed robin heard %v", f)
	}
	gameDo(t, s, rc, "game.send", cid, map[string]any{})
	if len(gameFrames(t, rc, "game.out")) != 1 {
		t.Fatal("robin is not told again")
	}
	// A laptop that went to sleep.
	s.St.Join(cid, rc.user.ID, "member")
	gameEnter(t, s, rc, cid)
	if st := s.gameSeats[rc].pose.Look; st != -1 {
		t.Fatalf("someone who has not chosen a look has look %d", st)
	}
	s.gameSeats[rc].heard = time.Now().Add(-time.Minute)
	gameDo(t, s, dc, "game.send", cid, map[string]any{})
	if s.gameSeats[rc] != nil {
		t.Fatal("a session silent for a minute is still in the room")
	}
	drain(rc)
	gameDo(t, s, rc, "game.send", cid, map[string]any{})
	if len(gameFrames(t, rc, "game.out")) != 1 {
		t.Fatal("it was not told to join again")
	}
	// Removed, and now somebody else comes in or goes: none of the removed may hear it.
	gameEnter(t, s, rc, cid)
	s.St.Leave(cid, rc.user.ID)
	s.St.Join(cid, mallory.ID, "member")
	drain(rc)
	if st := gameEnter(t, s, mc, cid); len(st["people"].([]any)) != 2 {
		t.Fatalf("a newcomer is shown someone who was removed: %v", st["people"])
	}
	if f := drain(rc); len(f) != 1 || f[0].T != "game.out" {
		t.Fatalf("robin, removed, heard a newcomer: %v", f)
	}
	s.St.Leave(cid, mallory.ID)
	drain(mc)
	s.removeConn(dc)
	if f := drain(mc); len(f) != 1 || f[0].T != "game.out" {
		t.Fatalf("mallory, removed, heard someone leave: %v", f)
	}
}

func TestGameTakesNothingOnTrust(t *testing.T) {
	s, cid, dc, rc, _, _ := gamePair(t)
	gameDo(t, s, dc, "game.send", cid, map[string]any{"s": map[string]any{"p": []float64{1e9, 0, 0}, "do": "<b>", "secret": "x"}})
	p := gameFrames(t, rc, "game.move")[0]["s"].(map[string]any)
	if _, leaked := p["secret"]; leaked || p["do"] != "" || p["p"].([]any)[0].(float64) != roomCoordCap {
		t.Fatalf("pose = %v", p)
	}
	for _, bad := range []string{"", "Ball", "../x", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"} {
		gameDo(t, s, dc, "game.claim", cid, map[string]any{"id": bad, "body": body(0, true)})
	}
	gameDo(t, s, dc, "game.claim", cid, map[string]any{"id": "piano", "body": body(0, true)})
	if n := len(s.gamePlaces[gameKey(cid, "office")].things); n != 0 {
		t.Fatalf("%d things that do not exist", n)
	}
	gameDo(t, s, dc, "game.claim", cid, map[string]any{"id": "ball", "body": body(0, false)})
	claim := gameFrames(t, rc, "game.event")[0]
	gameDo(t, s, dc, "game.send", cid, map[string]any{"things": []any{sent(claim, body(500, true))}})
	if _, _, x := gameThingOf(gameFrames(t, rc, "game.event")[0]); x != gameMaps["office"].half[0] {
		t.Fatalf("the ball was put %v m away", x)
	}
	many := make([]any, 5000)
	for i := range many {
		many[i] = sent(claim, body(0, i%2 == 0))
	}
	gameDo(t, s, dc, "game.send", cid, map[string]any{"things": many})
	if f := drain(rc); len(f) != 0 {
		t.Fatalf("one huge frame became %d", len(f))
	}
}

// Two places in one channel are two rooms: whoever goes through a door is gone
// from the first, and the garden's ball is not the office's.
func TestGamePlacesAreApart(t *testing.T) {
	s, cid, dc, rc, ds, _ := gamePair(t)
	gameDo(t, s, dc, "game.claim", cid, map[string]any{"id": "ball", "body": body(1, true), "hold": true})
	gameFrames(t, rc, "game.event")
	gameDo(t, s, dc, "game.join", cid, map[string]any{"place": "garden"})
	left := false
	for _, e := range gameFrames(t, rc, "game.event") {
		left = left || e["type"] == "leave" && e["session"] == ds
	}
	if !left {
		t.Fatal("the office was not told that someone went out")
	}
	if b := s.gamePlaces[gameKey(cid, "office")].things["ball"]; b.Holder != "" {
		t.Fatalf("the ball went through the door with %q", b.Holder)
	}
	if n := len(s.gamePlaces[gameKey(cid, "garden")].things); n != 0 {
		t.Fatalf("%d things in a garden nobody touched", n)
	}
	gameDo(t, s, dc, "game.claim", cid, map[string]any{"id": "ball", "body": body(25, true)})
	gameDo(t, s, dc, "game.claim", cid, map[string]any{"id": "vase_1", "body": body(0, true)})
	g := s.gamePlaces[gameKey(cid, "garden")].things
	if len(g) != 1 || g["ball"].S.P[0] != 25 {
		t.Fatalf("garden = %v", g)
	}
	if e := gameFrames(t, rc, "game.event"); len(e) != 0 {
		t.Fatalf("the office hears the garden: %v", e)
	}
	same := []any{}
	for i := range 20 {
		same = append(same, map[string]any{"id": "ball", "claim": g["ball"].Claim, "s": body(float64(i), true)})
	}
	rev := s.gamePlaces[gameKey(cid, "garden")].rev
	gameDo(t, s, dc, "game.send", cid, map[string]any{"things": same})
	if n := s.gamePlaces[gameKey(cid, "garden")].rev - rev; n != 1 {
		t.Fatalf("one ball named twenty times made %d events", n)
	}
	gameDo(t, s, dc, "game.join", cid, map[string]any{"place": "moon"})
	if s.gamePlaces[gameKey(cid, "garden")] == nil {
		t.Fatal("asking for a place that does not exist put them out")
	}
}
