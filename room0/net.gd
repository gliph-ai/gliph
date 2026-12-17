class_name Net extends Node
## The other people. Talks game.* to a Gliph server (docs/protocol.md, "Room in the game").
##
## You simulate only what you touched last. Everything else is frozen here and follows what its
## owner sends, a moment behind. A touch counts at once on your own screen; if the server says
## someone else was first, the thing goes back to them.
##
## It signs in with a ticket for one channel's game, which the Gliph app gets for it: the account's
## token never comes here. `renew` asks for a new one, after a server restart for instance.

signal entered                       # the place answers and has nobody of ours in it yet
signal rtc(from: String, kind: String, payload)
signal changed                       # who is here

const BEHIND := 0.1                  # seconds others are shown late, so movement between two messages is smooth
const EVERY := 1.0 / 15.0
const PATIENCE := 1.5                # how long an answer may take before asking for everything again

var room                             # main.gd
var login := {"url": "", "ticket": "", "channel": ""}
var renew := Callable()
var lag := float(OS.get_environment("ROOM0_LAG")) / 1000.0   # extra delay one way, to feel a bad line
var loss := 0.0                      # share of incoming messages thrown away, for the test
var you := ""                        # this session; empty while not in the room
var others := {}                     # session -> Person
var crowd := 0                       # how many were here when we came in
var things := {}                     # id -> RigidBody3D or chair

var _ws: WebSocketPeer
var _busy := false                   # between two places
var _opened := false
var _rev := 0
var _look := -1
var _asked := -1.0                   # when we asked for the whole state
var _since := 0.0                    # when we last tried to get in
var _pending := {}                   # id -> [ref, when], a claim waiting for its answer
var _lost := {}                      # id -> when someone took it over
var _ref := 1
var _tracks := {}                    # node -> [[time, position, rotation], ...]
var _poses := {}                     # session -> last pose
var _sent := {}
var _said := {}                      # id -> the last we said about it
var _next := 0.0
var _beat := 0.0
var _retry := 0.0
var _late: Array = []                # messages held back by `lag`

func now() -> float:
	return Time.get_ticks_usec() / 1e6

func add(id: String, n: Node3D) -> void:
	things[id] = n
	n.set_meta("id", id)
	n.set_meta("owner", "")
	n.set_meta("by", "")             # the session holding it, as the server has it
	n.set_meta("claim", 0)
	if n is RigidBody3D: n.freeze = true
	if n.has_meta("away"): _away(n, false)

## What is called `id`. Something from elsewhere is made the first time we hear of it.
func _named(id: String) -> Node3D:
	if not things.has(id) and "." in id:
		var n: Node3D = room.guest(id)
		if n: add(id, n)
	return things.get(id)

## A thing that is in another place now, or is back.
func _away(n: Node3D, gone: bool) -> void:
	if gone: n.set_meta("away", true)
	else: n.remove_meta("away")
	n.visible = not gone
	n.collision_layer = 0 if gone else 4
	if gone:
		n.freeze = true
		_tracks.erase(n)
	else: n.global_position = n.get_meta("home")

func mine(n: Node3D) -> bool:
	return _pending.has(n.get_meta("id")) or (you != "" and n.get_meta("owner") == you)

# ---------------------------------------------------------------- the line

func _process(_d: float) -> void:
	if _ws == null:
		if now() >= _retry: _open()
		return
	_ws.poll()
	match _ws.get_ready_state():
		WebSocketPeer.STATE_OPEN:
			if not _opened:
				_opened = true
				if not _busy: join()
			while _ws.get_available_packet_count() > 0:
				var f = JSON.parse_string(_ws.get_packet().get_string_from_utf8())
				if f is Dictionary: _late.append([now() + lag / 2.0, f, false])
			while _late and _late[0][0] <= now():
				var l: Array = _late.pop_front()
				if l[2]: _ws.send_text(l[1])
				else: _hear(l[1].get("t", ""), l[1].get("d"))
			if you != "": _ask_again()
			elif not _busy and now() - _since > 6.0: _ws.close()   # no answer, or it got lost: start over
		WebSocketPeer.STATE_CLOSED:
			_gone()
			_ws = null
			_retry = now() + 2.0
			if not _opened and renew.is_valid(): renew.call()

func _open() -> void:
	_ws = WebSocketPeer.new()
	_ws.inbound_buffer_size = 1 << 22
	_ws.handshake_headers = ["Authorization: Bearer " + login.ticket]
	_late.clear()
	_opened = false
	_since = now()
	if _ws.connect_to_url("ws" + login.url.trim_prefix("http") + "/api/game/socket") != OK:
		_ws = null
		_retry = now() + 2.0

func _say(t: String, d: Dictionary) -> void:
	if _ws == null or _ws.get_ready_state() != WebSocketPeer.STATE_OPEN: return
	d.channel = login.channel
	_late.append([now() + lag / 2.0, JSON.stringify({"t": t, "d": d}), true])

func _hear(t: String, d) -> void:
	if not t.begins_with("game."): return
	if loss > 0.0 and randf() < loss: return
	match t:
		"game.state": _state(d)
		"game.out":
			if you == "": return         # already on our way back in
			_gone()
			join()
		"game.rtc": if you != "": rtc.emit(d.from, d.kind, d.payload)
		"game.event":
			if you == "" or _asked >= 0.0: return
			if int(d.rev) != _rev + 1: return _ask()
			_rev += 1
			match d.type:
				"join": _person(d.person)
				"leave": _leave(d.session)
				"thing": _thing(d.thing, int(d.get("ref", 0)))
				"home": if things.has(d.id): _home(things[d.id])
		"game.move":
			if you == "" or _asked >= 0.0: return
			if int(d.rev) != _rev: return _ask()
			if d.session == you: return
			_pose(d.session, d.s)
			for r in d.things: if things.has(r.id) and not mine(things[r.id]): _follow(things[r.id], r.s)
		"game.refused":
			var id: String = d.thing.id
			if _pending.has(id) and _pending[id][0] == int(d.ref):
				_pending.erase(id)
				_take_over(d.thing)

## Into the place the room has just become, with `carry` in hand.
## Not kept for a new connection: when ours drops, the server has already put what we held back
## where it belongs (gameDisconnect), and it takes no `carry` from someone who was nowhere before.
func join(carry := "") -> void:
	_busy = false
	_since = now()
	_say("game.join", {"place": room.here, "s": pose(), "carry": carry} if room.me else {"place": room.here, "carry": carry})

## Out of this place on the same line: everything we knew about it goes.
func leave() -> void:
	_busy = true
	you = ""
	_asked = -1.0
	for d in [others, things, _pending, _tracks, _poses, _said, _lost, _sent]: d.clear()
	for m in get_meta_list(): remove_meta(m)

## Our voice flag is on its way before any call that needs it.
func voice_first() -> void:
	if you != "" and _sent.get("voice") != room.me.in_voice: _send()

func signal_to(to: String, kind: String, payload) -> void:
	if you != "": _say("game.rtc", {"to": to, "kind": kind, "payload": payload})

func _ask() -> void:
	_asked = now()
	_say("game.sync", {"ref": _ref})

func _ask_again() -> void:
	if _asked >= 0.0:
		if now() - _asked > PATIENCE: _ask()
		return
	for id in _pending:
		if now() - _pending[id][1] > PATIENCE: return _ask()

## Off the line: the room stays as it is, without the others.
func _gone() -> void:
	you = ""
	_asked = -1.0
	_pending.clear()
	for s in others.keys(): _leave(s)
	for id in things: _set_owner(things[id], "", "")

# ---------------------------------------------------------------- what we hear

func _state(d: Dictionary) -> void:
	if d.place != room.here or (you == "" and int(d.ref) != 0): return     # about the place we were in before
	var first := you == ""
	you = d.you
	_rev = int(d.rev)
	_asked = -1.0
	# `ref` is our last claim when we asked. Claims and the question travel in order on one socket,
	# so up to there the server has had them, or refused them unheard (too many at once) and they
	# are lost: the answer is the truth. Later ones have a higher ref and stay pending.
	for id in _pending.keys(): if _pending[id][0] <= int(d.ref): _pending.erase(id)
	var here := {}
	for p in d.people: here[p.session] = p
	for s in others.keys(): if not here.has(s): _leave(s)
	if _look < 0 and room.look >= 0: _look = room.look
	if _look < 0:   # everyone looks like themselves, unless someone here already does
		var taken := here.values().map(func(p): return int(p.s.look) if p.session != you else -1)
		_look = absi(hash(here[you].user_id)) % room.CAST.size()
		while _look in taken and taken.size() <= room.CAST.size(): _look = (_look + 1) % room.CAST.size()
	if room.me == null:
		crowd = here.size() - 1
		entered.emit()
	for s in here: if s != you: _person(here[s])
	var known := {}
	for r in d.things:
		known[r.id] = r
		_named(r.id)
	for id in things.keys():
		if _pending.has(id): continue    # touched after we asked: the answer to that is on its way
		if known.has(id): _take_over(known[id], first)
		elif room.me.held != things[id] or "." in id: _home(things[id])
		if things.get(id) is RigidBody3D and things[id].get_meta("by") == you and room.me.held == null: room.me.take(things[id])     # came through the door with us
	for id in things:   # what we have in hand or sit on, said again if it got lost
		var n: Node3D = things[id]
		if _pending.has(id): continue
		var have: bool = room.me.held == n or (room.me.seat == n and room.me.state not in ["rolling_out", "standing_up"])
		if have != (n.get_meta("by") == you): claim(n, have)

func _person(p: Dictionary) -> void:
	if p.session == you: return
	if not others.has(p.session): others[p.session] = null
	_poses.erase(p.session)
	set_meta("name_" + p.session, p.name)
	set_meta("user_" + p.session, p.user_id)
	_pose(p.session, p.s)

func _leave(s: String) -> void:
	var p: Person = others.get(s)
	others.erase(s)
	_poses.erase(s)
	remove_meta("name_" + s)
	remove_meta("user_" + s)
	changed.emit()
	if p: _drop(p)

func _drop(p: Person) -> void:
	_tracks.erase(p)
	p.lose()
	p.leave_seat()
	room.people.erase(p)
	p.queue_free()

func _pose(s: String, v: Dictionary) -> void:
	if not others.has(s): return
	if int(v.look) < 0: return   # still choosing who to be
	var who: String = room.CAST[int(v.look) % room.CAST.size()]
	if others[s] and others[s].who != who:      # changed clothes
		_drop(others[s])
		others[s] = null
	if others[s] == null:
		others[s] = room.person(who, get_meta("name_" + s), _v3(v.p), rad_to_deg(v.h))
		others[s].remote = true
		others[s].user = get_meta("user_" + s)
		changed.emit()
	var p: Person = others[s]
	_track(p, _v3(v.p), Quaternion(Vector3.UP, v.h))
	p.always_typing = v.typing
	p.writing = v.writes
	if p.away != v.away or p.in_voice != v.voice:
		p.away = v.away
		p.in_voice = v.voice
		changed.emit()
	if v.throw: p.wind_up()
	if _poses.has(s) and _poses[s].n != v.n and v.do in Person.GESTURES: p.gesture(v.do)
	_poses[s] = v

## News about a thing: who owns it and who holds it.
func _thing(r: Dictionary, ref: int) -> void:
	if not _named(r.id): return
	if _pending.has(r.id):
		# everything before the answer to our own claim is older than that claim
		if r.owner == you and _pending[r.id][0] == ref:
			_pending.erase(r.id)
			_set_owner(things[r.id], you, r.holder, int(r.claim))
		return
	_take_over(r)

func _take_over(r: Dictionary, at_once := false) -> void:
	if not _named(r.id): return
	var n: Node3D = things[r.id]
	if r.get("place", "") != "":         # it went through a door
		if room.me.held == n: room.me.lose()
		for p in others.values(): if p and p.held == n: p.lose()
		_set_owner(n, "", "")
		return _away(n, true)
	if n.has_meta("away"): _away(n, false)
	var had: bool = r.owner == you and n.get_meta("owner") == you and n.get_meta("claim") == int(r.claim)
	if n.get_meta("owner") == you and r.owner != you: _lost[r.id] = now()
	n.set_meta("robbed", n.get_meta("by") == you)
	_set_owner(n, r.owner, r.holder, int(r.claim))
	if r.holder != you:
		if room.me.held == n:
			room.me.lose()
			if n.get_meta("robbed", false): room.me.say("you have lost the lead", 4.0)
			else: _first(r.holder)
		if room.me.seat == n and r.holder != "":
			room.me.leave_seat()
			_first(r.holder)
	if not n is RigidBody3D:
		if at_once and others.get(r.holder): others[r.holder].sit_now(n)
		return
	if r.owner == you:
		if had: return               # our own news coming back
		if n is Vehicle: return n.put(Transform3D(Basis(_q(r.s.q)), _v3(r.s.p)))
		n.global_transform = Transform3D(Basis(_q(r.s.q)), _v3(r.s.p))   # left to us in mid-air
		n.linear_velocity = _v3(r.s.v)
		n.angular_velocity = _v3(r.s.w)
		_said.erase(r.id)
	elif r.holder == "": _follow(n, r.s)
	else: _tracks.erase(n)

func _first(s: String) -> void:
	if others.get(s): room.say_hint("%s got there first" % others[s].label)

func _set_owner(n: Node3D, owner_: String, holder: String, claim_ := 0) -> void:
	n.set_meta("claim", claim_)
	n.set_meta("owner", owner_)
	n.set_meta("by", holder)
	if n is RigidBody3D and not n is Vehicle: n.freeze = holder != "" or owner_ != you or you == ""

func _home(n: Node3D) -> void:
	_set_owner(n, "", "")
	var id: String = n.get_meta("id")
	if "." in id:                        # its home is elsewhere
		things.erase(id)
		_tracks.erase(n)
		_pending.erase(id)
		if room.me and room.me.held == n: room.me.lose()
		for p in others.values(): if p and p.held == n: p.lose()
		room.loose.erase(n)
		return n.queue_free()
	if n.has_meta("away"): return _away(n, false)
	if n is Vehicle: return n.put(n.home)      # nobody has driven it yet
	if n is RigidBody3D: _track(n, n.get_meta("home"), Quaternion())

func _follow(n: Node3D, s: Dictionary) -> void:
	_track(n, _v3(s.p), _q(s.q))

func _track(n: Node3D, p: Vector3, q: Quaternion) -> void:
	var t := now()
	if not _tracks.has(n): _tracks[n] = [[t - EVERY, n.global_position, n.global_basis.get_rotation_quaternion()]]
	var l: Array = _tracks[n]
	if t - l[-1][0] > 0.25: l.append([t - EVERY, l[-1][1], l[-1][2]])   # it stood still until just now
	l.append([t, p, q])
	while l.size() > 2 and l[1][0] < t - BEHIND - 0.5: l.pop_front()

## Where something was, `BEHIND` seconds ago.
func seen(n: Node3D) -> Array:
	var l: Array = _tracks.get(n, [])
	if l.is_empty(): return [n.global_position, n.global_basis.get_rotation_quaternion()]
	var t := now() - BEHIND
	for i in range(l.size() - 1, 0, -1):
		if l[i - 1][0] <= t:
			var f := clampf((t - l[i - 1][0]) / maxf(l[i][0] - l[i - 1][0], 0.001), 0.0, 1.0)
			return [l[i - 1][1].lerp(l[i][1], f), l[i - 1][2].slerp(l[i][2], f)]
	return [l[0][1], l[0][2]]

# ---------------------------------------------------------------- what we say

## Ours from now on: picked up or sat on (`hold`), or let go, kicked or bumped.
func claim(n: Node3D, hold: bool) -> void:
	if you == "": return
	var id: String = n.get_meta("id")
	_ref += 1
	_pending[id] = [_ref, now()]
	_tracks.erase(n)
	_said.erase(id)
	if n is RigidBody3D and not n is Vehicle:
		n.freeze = hold
		n.sleeping = false
	_say("game.claim", {"id": id, "hold": hold, "ref": _ref, "body": _body(n), "steal": hold and n.get_meta("by") not in ["", you]})

## A thing nobody holds was touched by us or by something of ours.
func touch(n: RigidBody3D, push := Vector3.ZERO) -> void:
	if you == "" or n is Vehicle or mine(n) or n.has_meta("away") or n.has_meta("holder") or now() - _lost.get(n.get_meta("id"), -1.0) < 0.4: return
	var l: Array = _tracks.get(n, [])
	var v := Vector3.ZERO
	if l.size() > 1 and now() - l[-1][0] < 0.25: v = (l[-1][1] - l[-2][1]) / maxf(l[-1][0] - l[-2][0], 0.02)
	n.freeze = false
	n.linear_velocity = v.limit_length(15.0) + push
	claim(n, false)

func pose() -> Dictionary:
	var m: Person = room.me
	return {"p": _a(m.global_position), "h": snappedf(m.global_rotation.y, 0.001), "look": _look,
		"typing": Time.get_ticks_msec() / 1000.0 < m.typing_until, "throw": m.throwing(), "do": m.last_gesture, "n": m.gestures,
		"voice": m.in_voice, "writes": m.writing, "away": m.away}

func _physics_process(_delta: float) -> void:
	if you == "" or room.me == null: return
	for s in others:
		var p: Person = others[s]
		if p == null: continue
		var at := seen(p)
		p.seen_at = at[0]
		p.seen_turn = at[1].get_euler().y
		_same_hands(s, p)
	for id in things:
		var n: Node3D = things[id]
		if not n is RigidBody3D or n.has_meta("holder") or n.has_meta("away") or mine(n): continue
		if _tracks.has(n):
			var at := seen(n)
			if n is Vehicle: n.put(Transform3D(Basis(at[1]), at[0]))
			else: n.global_transform = Transform3D(Basis(at[1]), at[0])
		if n is Vehicle: continue
		# walked into it, or it hit us
		var me: Person = room.me
		var d: Vector3 = n.global_position - me.global_position
		var moves: bool = me.velocity.length() > 0.3 or (_tracks.has(n) and now() - _tracks[n][-1][0] < 0.25)
		if moves and d.y > -0.1 and d.y < 1.8 and Vector2(d.x, d.z).length() < 0.29 + n.get_meta("grip"):
			var l: Array = _tracks.get(n, [])
			if l.size() > 1 and d.y > 0.35: room.hit(me, (l[-1][1] - l[-2][1]).length() / maxf(l[-1][0] - l[-2][0], 0.02))
			touch(n)
	if now() >= _next:
		_next = now() + EVERY
		_send()

## The chair and the ball someone else has follow the server's word, whatever was missed on the way.
func _same_hands(s: String, p: Person) -> void:
	var chair: Node3D = null
	var ball: RigidBody3D = null
	for id in things:
		if things[id].get_meta("by") != s: continue
		if things[id] is RigidBody3D:
			if room.me.held != things[id]: ball = things[id]     # unless we are just taking it from them
		else: chair = things[id]
	if p.held != ball:
		p.lose()
		if ball: p.grab(ball)
	if p.seat != chair:
		if p.state == "seated": p.stand()
		elif p.state == "to_chair": p.leave_seat()
		elif chair: p.sit(chair)

func _send() -> void:
	var beat := now() >= _beat      # every 2 s everything once more: it keeps us in, and repairs what got lost
	var out := []
	for id in things:
		var n: Node3D = things[id]
		if not n is RigidBody3D or _pending.has(id) or n.get_meta("owner") != you: continue
		var b := _body(n)                # also while we carry it: if we drop out, it falls from where it was
		if _said.get(id) == b and not beat: continue
		_said[id] = b
		out.append({"id": id, "claim": n.get_meta("claim"), "s": b})
	var p := pose()
	if p == _sent and out.is_empty() and not beat: return
	_sent = p
	if beat: _beat = now() + 2.0
	_say("game.send", {"s": p, "things": out})

func _body(n: Node3D) -> Dictionary:
	var q := n.global_basis.get_rotation_quaternion()
	if n is Vehicle: return {"p": _a(n.global_position), "q": [q.x, q.y, q.z, q.w].map(func(x): return snappedf(x, 1e-4)), "v": [0, 0, 0], "w": [0, 0, 0], "rest": n.still()}
	var moves: bool = n is RigidBody3D and not n.sleeping
	return {"p": _a(n.global_position), "q": [snappedf(q.x, 1e-4), snappedf(q.y, 1e-4), snappedf(q.z, 1e-4), snappedf(q.w, 1e-4)],
		"v": _a(n.linear_velocity) if moves else [0, 0, 0], "w": _a(n.angular_velocity) if moves else [0, 0, 0], "rest": not moves}

func _a(v: Vector3) -> Array: return [snappedf(v.x, 0.001), snappedf(v.y, 0.001), snappedf(v.z, 0.001)]
func _v3(a: Array) -> Vector3: return Vector3(a[0], a[1], a[2])
func _q(a: Array) -> Quaternion:
	var q := Quaternion(a[0], a[1], a[2], a[3])
	return q.normalized() if q.length() > 0.01 else Quaternion()
