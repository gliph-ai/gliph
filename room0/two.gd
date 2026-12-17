extends SceneTree
## Two and then three whole rooms in one program, on one real server, over a slow line.
## Started by `bin/room0 --test-two`, which makes the server and the accounts.

var failed := false
var url := OS.get_environment("TEST_URL")
var tokens := OS.get_environment("TEST_TOKENS").split(",")

func _initialize() -> void:
	_run()

func wait(s: float) -> void:
	await create_timer(s).timeout

func check(ok: bool, what: String) -> void:
	print("ok    " if ok else "FAIL  ", what)
	if not ok: failed = true

func enter(token: String) -> Node3D:
	var v := SubViewport.new()
	v.own_world_3d = true
	root.add_child(v)
	var room: Node3D = load("res://main.tscn").instantiate()
	room.scripted = true
	room.net = Net.new()
	room.net.login = {"url": url, "ticket": "", "channel": OS.get_environment("TEST_CHANNEL")}
	room.net.renew = func(): _ticket(token, room.net)
	await _ticket(token, room.net)
	room.net.lag = 0.1
	v.add_child(room)
	for i in 100:
		if room.me: break
		await wait(0.1)
	if not room.me:
		print("FAIL  no answer from the server")
		quit(1)
	return room

## What the Gliph app does for a game.
func _ticket(token: String, net: Net) -> void:
	var h := HTTPRequest.new()
	root.add_child(h)
	h.request(url + "/api/game/ticket?channel=" + net.login.channel, ["Authorization: Bearer " + token], HTTPClient.METHOD_POST)
	var got: Array = await h.request_completed
	if got[1] == 200: net.login.ticket = JSON.parse_string(got[3].get_string_from_utf8()).ticket
	h.queue_free()

## The person in `there` that is the player of `who`.
func seen(there, who) -> Person:
	return there.net.others.get(who.net.you)

func apart(a, b) -> float:
	return a.ball.global_position.distance_to(b.ball.global_position)

func owner(r) -> String:
	return r.ball.get_meta("owner")

func put(r, at: Vector3) -> void:
	r.me.global_position = at

## Until `f` holds. Returns how long that took, or -1.
func until(f: Callable, most: float) -> float:
	var t := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t < most * 1000.0:
		if f.call(): return (Time.get_ticks_msec() - t) / 1000.0
		await process_frame
	return -1.0

func settled(rooms: Array) -> bool:
	for r in rooms:
		if r.net.mine(r.ball) and not r.ball.sleeping: return false
		if apart(r, rooms[0]) > 0.01 or owner(r) != owner(rooms[0]): return false
	return rooms.any(func(r): return owner(r) == r.net.you)   # someone here ran it to its end

func _run() -> void:
	await process_frame
	var a = await enter(tokens[0])
	var b = await enter(tokens[1])
	await wait(0.6)
	check(seen(a, b) != null and seen(b, a) != null, "two people see each other")
	check(seen(a, b).who == b.me.who and seen(b, a).who == a.me.who and a.me.who != b.me.who, "as who they are, and do not look alike")
	for id in a.net.things: if id != "ball": a.net.claim(a.net.things[id], false)
	await wait(1.0)
	check(a.net.things.keys().all(func(id): return id == "ball" or b.net.things[id].get_meta("owner") == a.net.you), "the server knows everything in the room")

	put(a, Vector3(-2.2, 0, 1.2))
	put(b, Vector3(1.2, 0, 1.2))
	a.me.wish = Vector3(0, 0, -1)
	await wait(1.0)
	var behind := seen(b, a).global_position.distance_to(a.me.global_position)
	var pace := Vector2(seen(b, a).velocity.x, seen(b, a).velocity.z).length()
	check(behind < 0.6 and pace > 1.2 and pace < 1.9, "walking looks like walking over there (%.2f m behind, %.2f m/s)" % [behind, pace])
	a.me.wish = Vector3.ZERO
	await wait(0.8)
	check(seen(b, a).global_position.distance_to(a.me.global_position) < 0.02, "and stops in the same spot")

	var t := 0.0
	a.me.jump = true
	t = await until(func(): return seen(b, a).global_position.y > 0.5, 2.0)
	check(t >= 0.0, "a jump is seen")
	await wait(0.8)
	a.me.gesture("wave")
	t = await until(func(): return seen(b, a).state == "gesture" and seen(b, a)._ap.current_animation == "wave_01", 2.0)
	check(t >= 0.0, "and so is a wave")
	a.hud.talk()
	t = await until(func(): return seen(b, a).writing, 2.0)
	a.hud.hush()
	check(t >= 0.0, "and that someone is writing a line")
	var was: String = a.me.who
	a.dress(true)
	a.be(a.CAST.find(was) + 3)
	a.dress(false)
	t = await until(func(): return seen(b, a).who == a.me.who, 2.0)
	check(t >= 0.0 and a.me.who != was, "someone who changes looks different on both screens")
	await wait(0.4)
	a.me.grab(a.ball)
	await wait(0.7)
	check(seen(b, a).held == b.ball and b.ball.global_position.distance_to(seen(b, a).global_position + Vector3.UP) < 0.6, "a ball picked up is in those hands over there")
	put(b, Vector3(1.6, 0, 1.6))
	await wait(0.4)
	b.me.grab(b.ball, true)
	await wait(0.8)
	check(a.me.held == a.ball and b.me.held == null, "nobody takes it from across the room")
	put(b, a.me.global_position + Vector3(0.9, 0, 0))
	await wait(0.5)
	b.me.grab(b.ball, true)
	t = await until(func(): return a.me.held == null and b.me.held == b.ball and seen(a, b).held == a.ball, 3.0)
	check(t >= 0.0 and a.me.saying == "you have lost the lead", "but up close you can steal it")
	await wait(0.6)
	a.me.grab(a.ball, true)
	t = await until(func(): return b.me.held == null and a.me.held == a.ball and seen(b, a).held == b.ball, 3.0)
	check(t >= 0.0, "and it can be stolen back")
	put(b, Vector3(1.2, 0, 1.2))
	await wait(0.6)
	a.me.throw_held(Vector3(2, 3, 5))
	await wait(0.35)
	check(seen(b, a).throwing(), "the arm goes back over there too")
	await wait(0.6)
	check(b.ball.global_position.distance_to(a.ball.global_position) < 2.5 and not b.ball.has_meta("holder"), "the throw is seen")
	t = await until(func(): return settled([a, b]), 25.0)
	check(t >= 0.0, "and comes to rest in the same place (%.3f m apart)" % apart(a, b))

	# both catch it at the same moment
	a.me.grab(a.ball)
	b.me.grab(b.ball)
	t = await until(func(): return (a.me.held == null) != (b.me.held == null) and a.ball.get_meta("by") == b.ball.get_meta("by") and a.ball.get_meta("by") != "", 2.0)
	check(t >= 0.0 and t < 0.5, "two grab it at once: one has it, agreed after %.2f s" % t)
	for r in [a, b]: r.me.drop()
	t = await until(func(): return settled([a, b]), 25.0)
	check(t >= 0.0, "dropped, at rest in the same place")

	# both kick it at the same moment, opposite ways
	a.net.touch(a.ball, Vector3(4, 2, 0)) if not a.net.mine(a.ball) else a.net.claim(a.ball, false)
	a.ball.linear_velocity = Vector3(4, 2, 0)
	b.net.touch(b.ball, Vector3(-4, 2, 0)) if not b.net.mine(b.ball) else b.net.claim(b.ball, false)
	b.ball.linear_velocity = Vector3(-4, 2, 0)
	t = await until(func(): return owner(a) == owner(b) and a.net._pending.is_empty() and b.net._pending.is_empty(), 2.0)
	check(t >= 0.0 and t < 0.5, "two kick it at once: one owner, agreed after %.2f s" % t)
	await wait(0.4)
	check(apart(a, b) < 1.2, "and it flies one way on both screens (%.2f m apart)" % apart(a, b))
	t = await until(func(): return settled([a, b]), 25.0)
	check(t >= 0.0, "and rests in the same place")

	# walking into it
	var r0 = b if owner(a) == a.net.you else a
	r0.ball.linear_velocity = Vector3.ZERO
	var from: Vector3 = r0.ball.global_position
	var side := Vector3(-signf(from.x) if absf(from.x) > 0.1 else 1.0, 0, 0)
	put(r0, Vector3(from.x, 0, from.z) + side * 0.9)
	r0.me.wish = -side
	t = await until(func(): return owner(a) == r0.net.you and owner(b) == r0.net.you, 3.0)
	r0.me.wish = Vector3.ZERO
	check(t >= 0.0, "walking into it makes it yours")
	await until(func(): return settled([a, b]), 25.0)

	# an answer from before a pickup must not undo it
	r0.net._ask()
	await wait(0.05)
	put(r0, r0.ball.global_position * Vector3(1, 0, 1))
	r0.me.grab(r0.ball)
	await wait(1.0)
	check(r0.me.held == r0.ball and r0.ball.get_meta("by") == r0.net.you, "picking up while catching up keeps the ball in hand")
	r0.me.drop()
	await until(func(): return settled([a, b]), 25.0)

	# one chair, two people
	put(a, Vector3(-0.6, 0, -0.6))
	put(b, Vector3(0.6, 0, -0.6))
	a.me.sit(a.chairs[1])
	b.me.sit(b.chairs[1])
	await wait(7.0)
	var on = a if a.me.seat else b
	var off = b if a.me.seat else a
	await until(func(): return on.me.state == "seated" and seen(off, on).state == "seated" and seen(off, on).global_position.distance_to(on.me.global_position) < 0.02, 6.0)
	check(on.me.state == "seated" and off.me.seat == null and off.me.state == "stand", "two want one chair: one sits, the other stands")
	check(seen(off, on).state == "seated" and seen(off, on).global_position.distance_to(on.me.global_position) < 0.06, "and is seen sitting in it")
	on.me.typing_until = INF
	await wait(1.5)
	check(seen(off, on).hands.typing > 0.5, "typing is seen")

	# someone comes in late
	var c = await enter(tokens[2])
	await wait(1.0)
	check(c.net.others.size() == 2 and seen(c, on) != null and seen(c, on).state == "seated", "a third finds one of them in the chair")
	check(apart(c, a) < 0.01, "and the ball where it lies (%.3f m apart)" % apart(c, a))

	# a bad line: three in ten messages never arrive
	for r in [a, b, c]: r.net.loss = 0.3
	put(off, Vector3(-2.0, 0, 1.4))
	for i in 3:
		off.ball.global_position = off.me.global_position + Vector3(0, 1, 0.3) if off.net.mine(off.ball) else off.ball.global_position
		off.me.grab(off.ball)
		await wait(0.8)
		off.me.throw_held(Vector3(3 - 3 * i, 2, 4))
		await wait(1.5)
	for r in [a, b, c]: r.net.loss = 0.0
	t = await until(func(): return settled([a, b, c]), 25.0)
	check(t >= 0.0, "after losing a third of all messages all three agree again (%.3f and %.3f m apart)" % [apart(a, b), apart(a, c)])

	# the thrower's game dies with the ball in the air
	off.me.grab(off.ball)
	await wait(0.8)
	check(seen(c, off).held == c.ball, "the ball is in hand again")
	off.me.throw_held(Vector3(0, 5, 2))
	await wait(0.8)
	var gone: String = off.net.you
	off.get_parent().queue_free()
	await wait(0.6)
	check(not c.net.others.has(gone) and not on.net.others.has(gone), "someone whose game dies is gone")
	check(owner(c) == owner(on) and owner(c) in [on.net.you, c.net.you] and c.ball.global_position.y > 0.2, "the ball in the air has someone to finish it")
	t = await until(func(): return settled([on, c]), 25.0)
	check(t >= 0.0, "and lands in the same place for those who stayed")

	# the server restarts
	var dir := OS.get_environment("TEST_DIR")
	FileAccess.open(dir + "/restart", FileAccess.WRITE).close()
	t = await until(func(): return on.net.you == "" and c.net.you == "", 10.0)
	check(t >= 0.0, "the server goes away")
	t = await until(func(): return on.net.others.size() == 1 and c.net.others.size() == 1 and seen(c, on) and seen(c, on).state == "seated", 20.0)
	check(t >= 0.0, "and comes back: both are in again, one still in the chair")
	var home: Vector3 = c.ball.get_meta("home")
	t = await until(func(): return on.ball.global_position.distance_to(home) < 0.01 and c.ball.global_position.distance_to(home) < 0.01, 5.0)
	check(t >= 0.0, "with the ball back in its usual place")
	on.me.stand()
	await wait(5.0)
	check(not c.chairs[1].has_meta("user") and seen(c, on).state == "stand", "getting up is seen")

	# through a door, one after the other
	on.me.grab(on.ball)
	await wait(0.6)
	put(on, on.doors[0].global_transform.translated_local(Vector3(0, 0, 0.8)).origin)
	on.yaw = on.doors[0].global_rotation.y
	on.use()
	await until(func(): return on.here == "garden" and not on._going, 20.0)
	t = await until(func(): return c.net.others.is_empty() and c.ball.has_meta("away"), 3.0)
	check(t >= 0.0 and not c.ball.visible and on.here == "garden" and on.net.others.is_empty(), "someone who goes to the garden is gone from the office, and took the ball")
	check(on.me.held != null and on.me.held != on.ball and on.me.held.get_meta("id") == "office.ball", "and has it in the garden")
	await c.go("garden")
	t = await until(func(): return seen(c, on) != null and seen(on, c) != null, 3.0)
	check(t >= 0.0, "whoever follows finds them there")
	await wait(0.5)
	check(seen(c, on).global_position.distance_to(on.me.global_position) < 0.05, "standing in the same spot on the grass")
	t = await until(func(): return seen(c, on).held != null and seen(c, on).held.get_meta("id") == "office.ball", 3.0)
	check(t >= 0.0, "with the ball from the office in hand")
	on.me.drop()
	var guest: RigidBody3D = on.net.things["office.ball"]
	t = await until(func(): return guest.sleeping and c.net.things["office.ball"].global_position.distance_to(guest.global_position) < 0.01, 25.0)
	check(t >= 0.0, "put down, it lies in the same place for both")
	put(on, on.world.at(9.0, 0.0, 0.05))
	on.ball.global_position = on.world.at(9.0, -1.0, 1.0)
	on.net.claim(on.ball, false)
	on.ball.linear_velocity = Vector3(1, 3, -6)
	await wait(0.6)
	check(apart(on, c) < 2.5 and c.ball.global_position.z < -1.5, "a kick on the pitch is seen")
	t = await until(func(): return settled([on, c]), 40.0)
	check(t >= 0.0, "and the ball rests in the same place (%.3f m apart)" % apart(on, c))
	put(on, on.world.at(2.0, -4.5, 0.05))
	await wait(0.5)
	on.me.sit(on.chairs[6])
	t = await until(func(): return on.me.state == "seated" and seen(c, on).state == "seated" and seen(c, on).global_position.distance_to(on.me.global_position) < 0.06, 10.0)
	check(t >= 0.0, "sitting down on the bench is seen")

	# a door, just when the server is away
	FileAccess.open(dir + "/restart", FileAccess.WRITE).close()
	await until(func(): return c.net.you == "", 10.0)
	c.go("office")
	t = await until(func(): return c.here == "office" and not c._going and c.net.you != "" and c.is_processing_unhandled_input(), 25.0)
	check(t >= 0.0, "going through a door while the server is away works once it is back (%.1f s)" % t)
	t = await until(func(): return not c.ball.has_meta("away") and c.ball.visible, 5.0)
	check(t >= 0.0, "and the ball is back in the office")
	t = await until(func(): return not on.net.things.has("office.ball"), 5.0)
	check(t >= 0.0, "and gone from the garden")
	# the boat: one rows, the other rides along
	for r in [c, on]:
		for to in (["beach", "sea"] if r.here == "office" else ["office", "beach", "sea"]): await r.go(to)
	t = await until(func(): return c.net.others.size() == 1 and on.net.others.size() == 1, 10.0)
	check(t >= 0.0, "two people at sea")
	var boat: Vehicle = c.rides()
	var theirs: Vehicle = on.rides()
	var quay := boat.global_position
	for pair in [[c, boat.seats[0]], [on, theirs.seats[1]]]:
		pair[0].me.sit_now(pair[1])
		pair[0].me.sat.emit(pair[1])
	t = await until(func(): return boat.get_meta("owner") == c.net.you and seen(c, on) and seen(c, on).seat == boat.seats[1], 5.0)
	check(t >= 0.0, "the rower has the boat, and sees the other in it")
	for i in 240:
		boat.drive(Vector2(0, 1), 0.016)
		await physics_frame
	await wait(1.0)
	check(quay.distance_to(boat.global_position) > 3.0 and boat.global_position.distance_to(theirs.global_position) < 1.0,
		"the boat is in the same place for both (%.1f m rowed, %.2f m apart)" % [quay.distance_to(boat.global_position), boat.global_position.distance_to(theirs.global_position)])
	check(on.me.global_position.distance_to(theirs.seats[1].global_position) < 0.4, "and the passenger rides along")
	on.me.sit_now(theirs.seats[0])
	on.me.sat.emit(theirs.seats[0])
	await wait(1.5)
	check(boat.get_meta("owner") == c.net.you and on.me.seat != theirs.seats[0], "nobody takes the oars from the rower")
	quit(1 if failed else 0)
