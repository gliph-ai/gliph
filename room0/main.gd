extends Node3D
## room0: builds a place, puts people in it and gives you one of them.
## The Gliph app starts it for a channel (link.gd). Without the app you play alone.
## Run with `-- --shots DIR` for pictures, `-- --test` for the self-check, `-- --bench N` for N people.

const W := 12.0
const D := 9.0
const H := 3.1
const CAST := ["Male_Adult_08", "Female_Adult_05", "Male_Adult_04", "Female_Adult_06", "Male_Adult_13", "Business_Female_01", "Male_Adult_15", "Female_Adult_09"]
const NAMES := ["You", "Ada", "Bram", "Cleo", "Dario", "Esi", "Farid", "Gwen"]

const PLACES := {"office": "the office", "garden": "the garden", "beach": "the beach", "camp": "the campfire",
	"kitchen": "the kitchen", "lounge": "the lounge", "sea": "the open sea", "dunes": "the dunes", "space": "the space deck", "terminal": "the terminal"}
var here := ""                   # the place we are in
var doors: Array[Node3D] = []
var _came := ""                  # the place we came from
var _going := false
var world: Node3D               # everything that belongs to it
var me: Person
var people: Array[Person] = []
var chairs: Array[Node3D] = []
var loose: Array[RigidBody3D] = []
var ball: RigidBody3D            # not every place has one
var landmarks: Array[Node3D] = []  # what E does something else with: meta "kind" is tv, fountain, tasks or drawing
var screens := {}                 # kind -> MeshInstance3D, a surface that can show a live picture
var yaw := 0.0
var pitch := -0.18
var arm: SpringArm3D
var cam: Camera3D
var hud: Hud
var eye := 1.55                  # camera height, follows sitting and standing
var nav: NavigationRegion3D
var walkers := {}
var _mats := {}
var scripted := false            # true while a check moves the player instead of the keyboard
var net: Net                     # null when playing alone
var link: Link                   # null without the Gliph app
var channel := ""                # its name
var members := []                # of the channel: {id, name, place}, place "" when not in the room
var quiet := false               # our lines stay out of the channel's stream
var voice := {"active": false, "muted": false, "connected": 0}
var notes := []                  # voice notes left in this place
var playing := ""
var recording := -1.0
var boards := {}                 # "tasks" -> {rev, data}, as the server has it
var wall: Board                  # the picture of the board on the office wall
var look := -1                   # who you chose to be
var hour := -1.0                 # of the day, for the light; -1 is now
var _was := -1                   # who you were before choosing
var _idle := 0.0
var _day := []                   # sky, environment, sun, probe of the office
var _minute := 60.0
var _tick := 0.0
var _ouch := 0
var _encrypted := false
var _warned := false
var _id := ""                    # the channel's
var _file := ConfigFile.new()
var _said := ""                  # a line that stays in view for a moment
var _said_until := 0
var args := OS.get_cmdline_user_args()

## The 3D picture is drawn at most 1440 lines high and scaled up to the window. A window that
## fills a 5K screen has four times the points of 1440p, and drawing them all halves the frame rate.
func _sharp() -> void:
	var v := get_viewport()
	v.scaling_3d_mode = Viewport.SCALING_3D_MODE_METALFX_TEMPORAL if OS.get_name() == "macOS" else Viewport.SCALING_3D_MODE_FSR
	v.scaling_3d_scale = clampf(1440.0 / maxf(1.0, DisplayServer.window_get_size().y), 0.5, 1.0)

func _ready() -> void:
	get_tree().auto_accept_quit = false
	_sharp()
	get_window().size_changed.connect(_sharp)
	hud = Hud.new()
	hud.room = self
	add_child(hud)
	if not net: _file.load("user://room0.cfg")
	look = _file.get_value("me", "look", -1)
	AudioServer.set_bus_mute(0, _file.get_value("me", "mute", false))
	var place: String = args[args.find("--place") + 1] if "--place" in args else "office"
	if "--hour" in args: hour = float(args[args.find("--hour") + 1])
	elif args: hour = 11.0
	if Link.wanted():
		_run(false)
		link = Link.new()
		link.heard.connect(_from_app)
		add_child(link)
		return link.say("ready")
	if OS.has_environment("ROOM0_TICKET"):      # bin/room0 --two: no app, but a server
		net = Net.new()
		net.login = {"url": OS.get_environment("ROOM0_URL"), "ticket": OS.get_environment("ROOM0_TICKET"), "channel": OS.get_environment("ROOM0_CHANNEL")}
	_enter(place if place in PLACES else "office")
	if net: return
	if "--shots" in args: _shots(args[args.find("--shots") + 1])
	elif "--test" in args: _test()
	elif "--bench" in args: _bench()

func _run(on: bool) -> void:
	set_process(on)
	set_physics_process(on)
	set_process_input(on)
	set_process_unhandled_input(on)

func _enter(place: String, carry := "") -> void:
	build(place)
	_name_things()
	if link: link.say("place", {"place": place, "wall": place in NOTES})
	if net: return _go_online(carry)
	_people(int(args[args.find("--bench") + 1]) if "--bench" in args else 8 if here == "office" else 5 if "--shots" in args else 1)
	_player()
	if carry == "": return
	carry = name_in(here, _came, carry)
	var mine := loose.filter(func(b): return b.get_meta("id") == carry)
	me.take(mine[0] if mine else guest(carry))

func _name_things() -> void:
	if ball: ball.set_meta("id", "ball")
	var k := 0
	for b in loose: if b != ball:
		k += 1
		b.set_meta("id", "vase_%d" % k)
	for i in chairs.size(): chairs[i].set_meta("id", "chair_%d" % i)
	if rides(): rides().set_meta("id", rides().id)

## The boat or the buggy of this place.
func rides() -> Vehicle:
	return world.vehicle if world is Worlds else null

## What a thing from this place is called in another one, and at home again by its own name.
static func name_in(to: String, from: String, id: String) -> String:
	var full := id if "." in id else from + "." + id
	return full.trim_prefix(to + ".")

## A ball or a vase that someone brought from another place.
func guest(id: String) -> RigidBody3D:
	if id.get_slice(".", 0) not in PLACES: return null
	var n := id.get_slice(".", 1)
	var d := doors[0].global_transform.translated_local(Vector3(0, 0.1, 1.2)).origin
	var b: RigidBody3D
	if n == "ball": b = thing("football", "football_inflated", d, 0.111, 0.43)
	elif n.begins_with("vase_"): b = thing("ceramic_vase_01", "", d, 0.1, 0.6)
	else: return null
	b.set_meta("id", id)
	return b

## Through a door: the place we are in comes down, the other one goes up, and we walk in at its door
## with what we have in our hands.
func go(to: String) -> void:
	if _going or not hud.close(): return
	_going = true
	for d in doors: if d.get_meta("to") == to: await _swing(d, 1.45, 0.45)
	var veil := CanvasLayer.new()
	veil.layer = 10
	var dark := ColorRect.new()
	dark.color = Color.BLACK
	dark.modulate.a = 0.0
	dark.set_anchors_preset(Control.PRESET_FULL_RECT)
	veil.add_child(dark)
	var l := Label.new()
	l.text = "Loading " + PLACES[to]
	l.add_theme_font_size_override("font_size", 24)
	l.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	l.grow_horizontal = Control.GROW_DIRECTION_BOTH
	dark.add_child(l)
	add_child(veil)
	await _fade(dark, 1.0)
	_remember()
	if link and to in QUIET: link.say("voice", {"on": false})       # also when it is still asking for the microphone
	var carry := ""
	if me.held:
		var b := me.hand_over()
		if net == null or net.mine(b): carry = b.get_meta("id")
	for i in 3: await get_tree().process_frame   # the line above is on the screen before the work starts
	_run(false)
	var kept := {"in_voice": me.in_voice and to not in QUIET, "away": me.away, "gestures": me.gestures, "last_gesture": me.last_gesture}
	if net: net.leave()
	for c in get_children(): if c not in [veil, hud, net, link]: c.free()
	for list in [people, loose, chairs, doors, landmarks]: list.clear()
	walkers.clear()
	screens.clear()
	wall = null
	notes = []
	ball = null
	me = null
	_came = here
	_enter(to, carry)
	if net:
		var since := Time.get_ticks_msec()
		while net.you == "":     # it keeps trying by itself; say so, and give the mouse back
			if Time.get_ticks_msec() - since > 6000:
				# there is no old place to go back to either: it is on the same server
				l.text = "No answer from the server. Trying again.\nEsc  leave the game"
				l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
				Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
				if Input.is_physical_key_pressed(KEY_ESCAPE): return get_tree().quit()
			await get_tree().process_frame
	for k in kept: me.set(k, kept[k])
	_run(true)
	for i in 2: await get_tree().process_frame
	# the door we came through stands open behind us, and falls shut
	var behind: Node3D = null
	for d in doors: if d.get_meta("to") == _came: behind = d
	if behind: behind.get_meta("hinge").rotation.y = 1.45
	await _fade(dark, 0.0)
	veil.queue_free()
	_going = false
	if behind: _swing(behind, 0.0, 0.6)

## A door leaf turns to `open` radians. It opens away from the side you stand on.
func _swing(d: Node3D, open: float, time: float) -> void:
	Sound.play(d, "door", -6.0)
	var t := create_tween().set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	t.tween_property(d.get_meta("hinge"), "rotation:y", open, time)
	await t.finished

func _fade(dark: ColorRect, to: float) -> void:
	var t := create_tween()
	t.tween_property(dark, "modulate:a", to, 0.25)
	await t.finished

func build(place: String) -> void:
	here = place
	if place == "office":
		world = Node3D.new()
		add_child(world)
		_light()
		_shell()
		_furnish()
		door("garden", Vector3(-W / 2, 0, 3.35), 90.0)
		door("beach", Vector3(-1.15, 0, D / 2), 180.0)
		door("kitchen", Vector3(1.0, 0, D / 2), 180.0)
		door("terminal", Vector3(-W / 2, 0, -3.3), 90.0)
		door("lounge", Vector3(W / 2, 0, -3.3), -90.0)
		doors[-1].set_meta("side", -1.0)     # a desk stands on the other side
		_bake_paths()
	else:
		world = Indoors.new() if place in ["kitchen", "lounge"] else Worlds.new() if place in ["sea", "dunes", "space", "terminal"] else Outdoors.new()
		world.kind = place
		world.room = self
		add_child(world)
		world.build()
	_hang_board()

## A door in a wall, or on its own outside. You come out of it on its +z side.
func door(to: String, at: Vector3, turn: float, alone := false) -> void:
	var d := Node3D.new()
	d.position = at
	d.rotation_degrees.y = turn
	d.set_meta("to", to)
	world.add_child(d)
	doors.append(d)
	var hinge := Node3D.new()
	hinge.position.x = -0.47
	d.add_child(hinge)
	d.set_meta("hinge", hinge)
	var oak := mat("oak_veneer_01", 1.2, Color(0.75, 0.62, 0.5))
	var dark := flat(Color(0.06, 0.06, 0.065), 0.4, 0.6)
	for b in [[Vector3(0.94, 2.1, 0.05), Vector3(0, 1.05, 0.025), oak], [Vector3(0.07, 2.17, 0.1), Vector3(-0.505, 1.085, 0.04), dark], [Vector3(0.07, 2.17, 0.1), Vector3(0.505, 1.085, 0.04), dark],
			[Vector3(1.08, 0.07, 0.1), Vector3(0, 2.135, 0.04), dark], [Vector3(0.025, 0.3, 0.025), Vector3(0.38, 1.05, 0.1), dark], [Vector3(0.02, 0.02, 0.06), Vector3(0.38, 1.15, 0.07), dark], [Vector3(0.02, 0.02, 0.06), Vector3(0.38, 0.95, 0.07), dark]]:
		var m := MeshInstance3D.new()
		m.mesh = BoxMesh.new()
		m.mesh.size = b[0]
		m.position = b[1]
		m.material_override = b[2]
		if b[1].x == 0.0 and b[0].x < 1.0 or b[1].x == 0.38:      # the leaf and its handle turn on the hinge
			m.position.x += 0.47
			hinge.add_child(m)
		else: d.add_child(m)
	var dim := MeshInstance3D.new()      # what you see when it is open, hidden inside the leaf until then
	dim.mesh = QuadMesh.new()
	dim.mesh.size = Vector2(0.94, 2.1)
	dim.position = Vector3(0, 1.05, 0.004)
	dim.material_override = flat(Color(0.012, 0.012, 0.014), 1.0)
	d.add_child(dim)
	if alone: _solid(d, Vector3(1.08, 2.4, 0.12), Vector3(0, 1.0, 0.03))
	var l := Label3D.new()
	l.text = PLACES[to].trim_prefix("the ").capitalize()
	l.font_size = 48
	l.pixel_size = 0.0022
	l.outline_size = 8
	l.position = Vector3(0, 2.3, 0.06)
	d.add_child(l)
	if alone:
		var back := l.duplicate()
		back.position.z = 0.0
		back.rotation.y = PI
		d.add_child(back)

## Where the k-th person comes in: at the door they came through, a step into the place.
func _start(k: int) -> Transform3D:
	if _came == "":          # where you were last time
		var at: Array = _file.get_value(_id, "at", []) if _id != "" else []
		if at.size() == 4 and at[0] == here and not (here == "sea" and world.ground(at[1], at[2]) < 0.0):      # not where the boat was
			return Transform3D(Basis(Vector3.UP, at[3]), Vector3(at[1], 0.05 + (world.ground(at[1], at[2]) if world is Outdoors else 0.0), at[2]))
	if here == "office" and _came == "": return Transform3D(Basis(Vector3.UP, PI), Vector3(0.2 - 0.9 * (k % 5), 0, 2.6))
	var d := doors[0]
	for x in doors: if x.get_meta("to") == _came: d = x
	var deep := 2 if world is Indoors or here in ["sea", "space"] else 4      # how many rows fit inside the door
	var t := d.global_transform.translated_local(Vector3([0.0, 0.8 * d.get_meta("side", 1.0)][k % 2], 0, 1.2 + 0.7 * (k / 2 % deep)))
	if world is Outdoors: t.origin.y = maxf(world.ground(t.origin.x, t.origin.z), d.position.y - 0.6) + 0.05     # a door can stand on a jetty
	return t

## Alone until someone else comes in. What you touch and where you go, they see.
func _go_online(carry: String) -> void:
	_run(false)
	net.room = self
	hud.hint.text = "Connecting to the room"
	for n in loose + chairs + ([rides()] if rides() else []): net.add(n.get_meta("id"), n)
	net.entered.connect(func():
		var at := _start(net.crowd)
		_wear(CAST[net._look], at)
		_player()
		_run(true), CONNECT_ONE_SHOT)
	if net.is_inside_tree(): net.join(carry)
	else:
		net.rtc.connect(func(from, kind, payload): if link: link.say("rtc", {"from": from, "kind": kind, "payload": payload}))
		net.changed.connect(func():
			hud.team(true)
			_voices())
		add_child(net)

func _wear(who: String, at: Transform3D) -> void:
	me = person(who, "", at.origin, rad_to_deg(at.basis.get_euler().y))
	me.user = _file.get_meta("user", "")
	if not net: return
	me.took.connect(net.claim.bind(true))
	me.let_go.connect(net.claim.bind(false))
	me.sat.connect(func(chair):
		net.claim(chair, true)
		if chair.has_meta("vehicle") and chair.get_meta("vehicle").seats[0] == chair: net.claim(chair.get_meta("vehicle"), false))
	me.stood.connect(net.claim.bind(false))

func say_hint(t: String) -> void:
	_said = t
	_said_until = Time.get_ticks_msec() + 2000

# ---------------------------------------------------------------- the Gliph app

const QUIET := ["office", "garden", "terminal"]        # people work here: notes, no live voice
const NOTES := ["office", "garden", "kitchen", "lounge", "beach"]

func _from_app(t: String, d: Dictionary) -> void:
	if t.begins_with("board") and t != "board_changed" and d.kind != "tasks": return       # the sketch board opens in the app
	match t:
		"start":
			if net: return
			_id = d.channel.id
			channel = d.channel.name
			_encrypted = d.channel.encrypted
			quiet = d.quiet
			members = d.members
			_file.set_meta("user", d.user)
			_file.set_meta("name", d.name)
			get_window().title = "room0  #" + channel
			net = Net.new()
			net.login = {"url": d.url, "ticket": d.ticket, "channel": _id}
			net.renew = func(): link.say("ticket")
			for k in ["tasks"]: link.say("board_load", {"kind": k})
			var at: Array = _file.get_value(_id, "at", [])
			var place: String = d.get("place", "")
			_enter(place if place in PLACES else at[0] if at.size() == 4 and at[0] in PLACES else "office")
			hud.lines(d.lines)
			_feed(d.lines)
		"ticket": if net: net.login.ticket = d.ticket
		"lines":
			hud.lines(d.lines)
			_feed(d.lines)
		"members":
			members = d.members
			hud.team(true)
		"quiet": quiet = d.on
		"board":
			if int(d.rev) < boards.get(d.kind, {}).get("rev", -1): return       # asked for before a save that is done by now
			boards[d.kind] = d
			if wall: _hang_board()
			if hud.panel is Board: hud.panel.loaded(int(d.rev), d.data)
		"board_changed": if d.kind == "tasks" and d.rev != boards.get(d.kind, {}).get("rev", -1): link.say("board_load", {"kind": d.kind})
		"board_failed": if hud.panel is Board: hud.panel.failed()
		"board_saved":
			if d.rev > boards.get("tasks", {}).get("rev", -1):
				boards.tasks = {"rev": d.rev, "data": _board_sent}
				_hang_board()
			if hud.panel is Board: hud.panel.saved(int(d.rev))
		"board_not_saved": if hud.panel is Board: hud.panel.not_saved()
		"board_conflict":
			boards.tasks = {"rev": d.rev, "data": d.data}
			_hang_board()
			if hud.panel is Board: hud.panel.conflict(int(d.rev), d.data)
		"notes": if d.place == here:
			notes = d.notes
			hud.notes(true)
		"playing":
			playing = d.id
			hud.notes(true)
		"recording": recording = d.secs
		"voice":
			voice = d
			if me: me.in_voice = d.active and here not in QUIET
			_voices()
			for p in people: p.talking = p != me and net.others.find_key(p) in d.get("speaking", [])
		"rtc": net.signal_to(d.to, d.kind, d.payload)
		"notice": say_hint(d.text)
		"close": _notification(NOTIFICATION_WM_CLOSE_REQUEST)
		"front": DisplayServer.window_request_attention()

## What people say in the channel is what runs over the screens in the terminal.
func _feed(list: Array) -> void:
	if world and world.has_method("lines") and list: world.lines(list.map(func(r): return "<%s> %s" % [r.who, r.text]))

func speak(t: String) -> void:
	me.say(t)
	if link: link.say("say", {"text": t, "place": here})
	else: hud.line("you", t)

func heard_here(who: String, t: String) -> void:
	for p in people: if p != me and p.label == who: p.say(t)

func quiet_please() -> void:
	if link: link.say("quiet")

## Everyone in the channel, the people in this place first.
func everyone() -> Array:
	var out := [{"id": me.user, "name": "you" if not link else _file.get_meta("name", "you"), "place": here, "me": true, "away": me.away}]
	var had := {me.user: true}
	for p in people: if p != me and p.label != "":
		out.append({"id": p.user, "name": p.label, "place": here, "me": false, "away": p.away})
		had[p.user] = true
	for m in members: if not had.has(m.id): out.append({"id": m.id, "name": m.name, "place": m.place if m.place in PLACES else "", "me": false, "away": false})
	out.sort_custom(func(a, b): return [not a.me, a.place == "", a.place != here, a.name] < [not b.me, b.place == "", b.place != here, b.name])
	return out

func ask_in(r: Dictionary) -> void:
	link.say("invite", {"who": r.get("id", "")})
	say_hint("Asked %s in" % r.get("name", "#" + channel))

## Over to a colleague, wherever they are, and a wave.
func visit(r: Dictionary) -> void:
	if not hud.close(): return
	if me.state == "seated":
		me.stand()
		while me.state != "stand": await get_tree().physics_frame
	if r.place != here: await go(r.place)
	var they: Person = null
	var until := Time.get_ticks_msec() + 2000
	while they == null and Time.get_ticks_msec() < until:
		for p in people: if p != me and (p.user == r.id if r.id != "" else p.label == r.name): they = p
		await get_tree().physics_frame
	if they == null: return say_hint(r.name + " just left")
	var shape := PhysicsShapeQueryParameters3D.new()
	shape.shape = CapsuleShape3D.new()
	shape.shape.radius = 0.28
	shape.shape.height = 1.5
	shape.collision_mask = 1 | 2 | 8
	for i in 16:       # the first free spot around them, in front of them if it can be
		var a: float = they.global_rotation.y + [0, 1, -1, 2, -2, 3, -3, 4][i % 8] * PI / 4
		var at := they.global_position + Vector3(sin(a), 0, cos(a)) * (1.1 if i < 8 else 1.8)
		at.y = world.ground(at.x, at.z) if world is Outdoors else 0.0
		shape.transform.origin = at + Vector3.UP * 0.95
		if get_world_3d().direct_space_state.intersect_shape(shape, 1): continue
		me.global_position = at + Vector3.UP * 0.02
		me.global_rotation.y = a + PI
		me.velocity = Vector3.ZERO
		me.reset_physics_interpolation()
		yaw = me.global_rotation.y - PI
		return me.gesture("wave")

# ---------------------------------------------------------------- boards and voice

## The board on the wall shows the real one.
func _hang_board() -> void:
	if not screens.has("tasks"): return
	if wall == null:
		var v := SubViewport.new()
		v.size = Vector2i(1500, 750)
		v.disable_3d = true
		world.add_child(v)
		wall = Board.new()
		wall.edit = false
		wall.size = v.size
		v.add_child(wall)
		var m := StandardMaterial3D.new()
		m.albedo_texture = v.get_texture()
		m.roughness = 0.25
		screens.tasks.material_override = m
	wall.loaded(int(boards.get("tasks", {}).get("rev", 0)), boards.tasks.data if boards.has("tasks") else {} if link else SAMPLE)
	wall.get_parent().render_target_update_mode = SubViewport.UPDATE_ONCE

var _board_sent := {}

const SAMPLE := {"lanes": [{"title": "To do", "notes": [{"title": "Plan the launch", "color": 0}, {"title": "Order new chairs", "color": 0}]},
	{"title": "In progress", "notes": [{"title": "Fix the sign-in page", "color": 2}, {"title": "Write the guide", "color": 2}]},
	{"title": "Done", "notes": [{"title": "New logo", "color": 3}, {"title": "Friday demo", "color": 3}]}]}

## Boards and voice notes are stored as they are, also where the chat is encrypted. Say so once.
func _warn(then: Callable) -> void:
	if not _encrypted or _warned: return then.call()
	hud.ask("Not encrypted", "The chat of this channel is encrypted. Boards and voice notes are not: whoever runs the server can open them.",
		[["Go on", func():
			_warned = true
			then.call()], ["Never mind", func(): pass]])

func open_board() -> void:
	var b := Board.new()
	b.alone = link == null
	b.load_please.connect(func(): link.say("board_load", {"kind": "tasks"}))
	b.save_please.connect(func(rev, data):     # a copy of its own
		_board_sent = data        # on the wall once it is saved
		link.say("board_save", {"kind": "tasks", "rev": rev, "data": data}))
	b.done.connect(hud.shut)
	hud.show_panel("board", b)
	if link: link.say("board_load", {"kind": "tasks"})
	else: b.loaded(0, SAMPLE.duplicate(true))

func record() -> void:
	if not link: return say_hint("Voice notes need the Gliph app")
	if recording >= 0.0: return link.say("note_stop", {"send": true})
	if here not in NOTES: return say_hint("There is no wall for voice notes here")
	_warn(func(): link.say("note_record", {"place": here}))

func toggle_voice() -> void:
	if not link: return say_hint("Voice needs the Gliph app")
	if here in QUIET: return say_hint("People work in %s. Leave a voice note with R, or talk somewhere else" % PLACES[here])
	link.say("voice", {"on": not voice.active})

## Who we should be connected to: everyone in the voice of this place.
func _voices() -> void:
	if not link or not net or not me: return
	var peers := []
	net.voice_first()
	if me.in_voice: for s in net.others: if net.others[s] and net.others[s].in_voice: peers.append(s)
	link.say("voice_peers", {"you": net.you, "peers": peers})

func _voice_places() -> void:
	var at := {}
	for s in net.others: if net.others[s] and net.others[s].in_voice: at[s] = [net.others[s].global_position.x, net.others[s].global_position.z]
	var c := cam.global_transform
	link.say("voice_at", {"me": [me.global_position.x, me.global_position.z, atan2(-c.basis.z.x, -c.basis.z.z)], "peers": at})

# ---------------------------------------------------------------- who you are

## Turns the camera to your face, and the arrow keys change who you are.
func dress(on: bool, keep := true) -> void:
	if on:
		if me.state != "stand" or me.held: return say_hint("Stand up with empty hands first")
		_was = CAST.find(me.who)
		yaw = me.global_rotation.y
		pitch = -0.05
	else:
		if not keep: be(_was)
		else:
			look = CAST.find(me.who)
			_file.set_value("me", "look", look)
			_remember()
		_was = -1
		yaw = me.global_rotation.y - PI

func be(i: int) -> void:
	var old := me
	var view := [yaw, pitch]
	var keep := {"in_voice": old.in_voice, "gestures": old.gestures, "last_gesture": old.last_gesture, "saying": old.saying, "said_until": old.said_until}
	arm.get_parent().remove_child(arm)
	people.erase(old)
	_wear(CAST[posmod(i, CAST.size())], old.global_transform)
	for k in keep: me.set(k, keep[k])
	me.add_child(arm)
	cam.make_current()
	old.queue_free()
	if net: net._look = CAST.find(me.who)
	yaw = view[0]
	pitch = view[1]

func _remember() -> void:
	if net and link == null: return       # a check with several people in one program
	if me and _id != "": _file.set_value(_id, "at", [here, me.global_position.x, me.global_position.z, me.global_rotation.y])
	if "--test" not in args: _file.save("user://room0.cfg")

func _notification(what: int) -> void:
	match what:
		NOTIFICATION_WM_CLOSE_REQUEST:
			if hud and hud.panel is Board and not hud.panel.may_close():
				hud.panel.done.connect(_leave)
				return
			_leave()
		NOTIFICATION_APPLICATION_FOCUS_OUT: Engine.max_fps = 30        # on all day, next to other work
		NOTIFICATION_APPLICATION_FOCUS_IN: Engine.max_fps = 0

func _leave() -> void:
	_remember()
	get_tree().quit()

## A ball in the face.
func hit(p: Person, speed: float) -> void:
	if speed < 3.5 or p.remote or Time.get_ticks_msec() < _ouch: return
	_ouch = Time.get_ticks_msec() + 1500
	p.gesture("ouch")

# ---------------------------------------------------------------- the room

func _light() -> void:
	var env := Environment.new()
	env.background_energy_multiplier = 1.6
	env.background_mode = Environment.BG_SKY
	env.sky = city(Color.WHITE)
	# ponytail: even light plus one soft light per window. Bake lightmaps when the room's layout is final.
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.93, 0.95, 1.0)
	env.ambient_light_energy = 0.55
	env.tonemap_mode = Environment.TONE_MAPPER_AGX
	env.tonemap_exposure = 1.25
	env.ssao_enabled = true
	env.ssao_radius = 0.6
	env.ssao_intensity = 1.6
	env.ssil_enabled = true
	env.ssr_enabled = true
	env.glow_enabled = true
	env.glow_intensity = 0.2
	env.glow_hdr_threshold = 1.6
	env.adjustment_enabled = true
	env.adjustment_saturation = 1.0
	env.adjustment_contrast = 1.05
	var we := WorldEnvironment.new()
	we.environment = env
	world.add_child(we)
	var sun := DirectionalLight3D.new()
	sun.light_color = Color(1.0, 0.93, 0.82)
	sun.light_energy = 3.0
	sun.light_angular_distance = 0.5
	sun.light_specular = 0.25
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 30.0
	sun.rotation_degrees = Vector3(-38, 155, 0)    # in through the windows, across the desks
	world.add_child(sun)
	for i in 4:
		var w := AreaLight3D.new()
		w.area_size = Vector2(2.7, 2.1)
		w.area_range = 9.0
		w.light_energy = 1.6
		w.light_specular = 0.4
		w.light_color = Color(0.86, 0.93, 1.0)
		w.shadow_enabled = i in [1, 2]
		w.position = Vector3(-W / 2 + W / 4 * (i + 0.5), 1.65, -D / 2 + 0.05)
		w.rotation_degrees.y = 180
		world.add_child(w)
		w.add_to_group("window")
	var probe := ReflectionProbe.new()
	_day = [env.sky.sky_material, env, sun, probe]
	probe.size = Vector3(W, H, D)
	probe.position = Vector3(0, H / 2, 0)
	probe.origin_offset = Vector3(0, 0.1, 0)
	probe.intensity = 0.6
	probe.interior = true
	probe.box_projection = true
	probe.ambient_mode = ReflectionProbe.AMBIENT_ENVIRONMENT
	world.add_child(probe)
	_daylight()

## The light outside the office windows follows the clock. Outdoors every place has its own fixed hour.
func _daylight() -> void:
	if here != "office": return
	var now := Time.get_time_dict_from_system()
	var h: float = hour if hour >= 0.0 else now.hour + now.minute / 60.0
	var day := smoothstep(6.0, 9.0, h) * (1.0 - smoothstep(17.0, 20.5, h))
	var warm := minf(1.0, exp(-pow((h - 7.5) / 1.2, 2.0)) + exp(-pow((h - 18.75) / 1.4, 2.0)))
	var tint := Color(0.2, 0.23, 0.31).darkened(0.45).lerp(Color.WHITE, day).lerp(Color(1.0, 0.62, 0.38), warm * 0.55)
	_day[0].set_shader_parameter("light", tint)
	_day[0].set_shader_parameter("night", 1.0 - smoothstep(0.0, 0.5, day))
	_day[1].ambient_light_color = Color(0.93, 0.95, 1.0).lerp(Color(1.0, 0.9, 0.78), 1.0 - day)
	_day[1].ambient_light_energy = lerpf(0.26, 0.55, day)
	_day[2].light_energy = 3.0 * day
	_day[2].visible = day > 0.01
	_day[2].light_color = Color(1.0, 0.93, 0.82).lerp(Color(1.0, 0.6, 0.35), warm)
	for w in get_tree().get_nodes_in_group("window"):
		w.light_energy = lerpf(0.12, 1.6, day)
		w.light_color = Color(0.86, 0.93, 1.0).lerp(Color(1.0, 0.72, 0.5), warm * 0.7)
	_day[3].position.y = H / 2 + (0.001 if _day[3].position.y == H / 2 else 0.0)     # a probe looks again when it moves

## The view from the windows, for every room in the building.
func city(tint: Color) -> Sky:
	var sky := Sky.new()
	var view := ShaderMaterial.new()
	view.shader = Shader.new()
	# the photo was taken at street level; looking a little higher in it puts the office some floors up
	view.shader.code = """shader_type sky;
uniform sampler2D photo : source_color, filter_linear, repeat_enable;
uniform vec3 light : source_color = vec3(1.0);
uniform float night = 0.0;
void sky() {
	vec3 d = normalize(EYEDIR + vec3(0.0, 0.2, 0.0));
	COLOR = texture(photo, vec2(atan(d.x, -d.z) / TAU, acos(d.y) / PI)).rgb;
	float bright = max(COLOR.r, max(COLOR.g, COLOR.b));
	COLOR *= light;
	// after dark: lamps behind some of the windows across the street
	vec2 at = vec2(atan(EYEDIR.x, -EYEDIR.z) * 70.0, EYEDIR.y * 95.0);
	vec2 cell = floor(at), in_cell = fract(at);
	float lot = fract(sin(dot(cell, vec2(12.99, 78.23))) * 43758.5);
	float pane = step(0.3, in_cell.x) * step(in_cell.x, 0.75) * step(0.3, in_cell.y) * step(in_cell.y, 0.8);
	COLOR += night * pane * step(0.9, lot) * step(EYEDIR.y, 0.16) * (1.0 - smoothstep(0.5, 1.2, bright)) * vec3(0.5, 0.32, 0.16) * fract(lot * 91.7);
}"""
	view.set_shader_parameter("photo", load("res://mat/view.hdr"))
	view.set_shader_parameter("light", tint.linear_to_srgb())
	sky.sky_material = view
	return sky

func mat(n: String, size := 2.0, tint := Color.WHITE, rough := 1.0) -> StandardMaterial3D:
	var key := "%s%s%s%s" % [n, size, tint, rough]
	if _mats.has(key): return _mats[key]
	var m := StandardMaterial3D.new()
	if ResourceLoader.exists("res://mat/%s_diffuse.jpg" % n): m.albedo_texture = load("res://mat/%s_diffuse.jpg" % n)
	m.albedo_color = tint
	m.normal_enabled = true
	m.normal_texture = load("res://mat/%s_nor_gl.jpg" % n)
	var arm_tex := load("res://mat/%s_arm.jpg" % n)
	m.ao_enabled = true
	m.ao_texture = arm_tex
	m.ao_texture_channel = BaseMaterial3D.TEXTURE_CHANNEL_RED
	m.roughness_texture = arm_tex
	m.roughness_texture_channel = BaseMaterial3D.TEXTURE_CHANNEL_GREEN
	m.roughness = rough
	m.uv1_triplanar = true
	m.uv1_world_triplanar = true
	m.uv1_scale = Vector3.ONE / size
	_mats[key] = m
	return m

func flat(c: Color, rough := 0.5, metal := 0.0, glow := 0.0) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = c
	m.roughness = rough
	m.metallic = metal
	if glow > 0.0:
		m.emission_enabled = true
		m.emission = c
		m.emission_energy_multiplier = glow
	return m

func box(size: Vector3, at: Vector3, m: Material, solid := true) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = BoxMesh.new()
	mi.mesh.size = size
	mi.position = at
	mi.material_override = m
	mi.gi_mode = GeometryInstance3D.GI_MODE_STATIC
	world.add_child(mi)
	if solid: _solid(mi, size, Vector3.ZERO)
	return mi

func _solid(parent: Node3D, size: Vector3, at: Vector3) -> void:
	var b := StaticBody3D.new()
	var c := CollisionShape3D.new()
	c.shape = BoxShape3D.new()
	c.shape.size = size
	c.position = at
	b.add_child(c)
	b.add_to_group("walls")
	parent.add_child(b)

func _shell() -> void:
	var wall := mat("white_plaster_02", 2.5, Color(0.93, 0.91, 0.87))
	var accent := mat("grey_plaster", 2.5, Color(0.42, 0.52, 0.5))
	var frame := flat(Color(0.06, 0.065, 0.07), 0.4, 0.6)
	var wood := mat("herringbone_parquet", 2.0, Color(0.95, 0.9, 0.85))
	wood.metallic_specular = 0.2
	box(Vector3(W, 0.2, D), Vector3(0, -0.1, 0), wood)
	box(Vector3(W + 0.6, 0.2, D + 0.6), Vector3(0, H + 0.1, 0), wall)
	box(Vector3(0.3, H, D), Vector3(-W / 2 - 0.15, H / 2, 0), wall)
	box(Vector3(0.3, H, D), Vector3(W / 2 + 0.15, H / 2, 0), accent)
	box(Vector3(W + 0.6, H, 0.3), Vector3(0, H / 2, D / 2 + 0.15), wall)
	# the window wall: a sill, a header, posts, and dark steel frames
	var z := -D / 2 - 0.15
	box(Vector3(W + 0.6, 0.55, 0.3), Vector3(0, 0.275, z), wall)
	box(Vector3(W + 0.6, 0.35, 0.3), Vector3(0, H - 0.175, z), wall)
	for i in 5: box(Vector3(0.45 if i in [0, 4] else 0.3, H, 0.3), Vector3(-W / 2 + W / 4 * i, H / 2, z), wall)
	for i in 4:
		var cx := -W / 2 + W / 4 * (i + 0.5)
		for x in [-1.32, 0.0, 1.32]: box(Vector3(0.05, 2.2, 0.07), Vector3(cx + x, 1.65, z), frame, false)
		for y in [0.58, 1.95, 2.72]: box(Vector3(2.7, 0.05, 0.07), Vector3(cx, y, z), frame, false)
	_solid(world, Vector3(W, H, 0.1), Vector3(0, H / 2, z))    # the glass stops people and balls
	for s in [[Vector3(W, 0.1, 0.02), Vector3(0, 0.05, D / 2 - 0.01)], [Vector3(0.02, 0.1, D), Vector3(-W / 2 + 0.01, 0.05, 0)], [Vector3(0.02, 0.1, D), Vector3(W / 2 - 0.01, 0.05, 0)]]:
		box(s[0], s[1], flat(Color(0.9, 0.89, 0.86)), false)
	# ceiling: three long lamps over the desks, one over the sofa
	for p in [Vector3(-3.6, 2.62, -2.2), Vector3(0, 2.62, -2.2), Vector3(3.6, 2.62, -2.2), Vector3(-3.4, 2.62, 2.2), Vector3(3.2, 2.62, 1.8)]:
		box(Vector3(1.6, 0.05, 0.09), p, flat(Color(0.05, 0.05, 0.055), 0.4, 0.5), false)
		box(Vector3(1.56, 0.012, 0.07), p - Vector3(0, 0.03, 0), flat(Color(1.0, 0.86, 0.68), 0.5, 0.0, 5.0), false)
		for x in [-0.7, 0.7]: box(Vector3(0.006, H - p.y, 0.006), Vector3(p.x + x, (H + p.y) / 2, p.z), frame, false)
		var l := SpotLight3D.new()
		l.position = p - Vector3(0, 0.05, 0)
		l.rotation_degrees.x = -90
		l.spot_angle = 68
		l.spot_range = 5.0
		l.light_energy = 1.1
		l.light_size = 0.25
		l.light_color = Color(1.0, 0.85, 0.68)
		l.light_specular = 0.1
		l.shadow_enabled = true
		world.add_child(l)

func prop(n: String, at: Vector3, turn := 0.0, scl := 1.0, solid := true) -> Node3D:
	var p: Node3D = load("res://props/%s/%s.gltf" % [n, n]).instantiate()
	p.position = at
	p.rotation_degrees.y = turn
	p.scale = Vector3.ONE * scl
	world.add_child(p)
	for m in p.find_children("*", "MeshInstance3D", true, false): m.gi_mode = GeometryInstance3D.GI_MODE_STATIC
	if solid:
		var b := bounds(p)
		_solid(p, b.size, b.get_center())
	return p

func bounds(p: Node3D) -> AABB:
	var out := AABB()
	for m: MeshInstance3D in p.find_children("*", "MeshInstance3D", true, false):
		var b: AABB = p.global_transform.affine_inverse() * m.global_transform * m.get_aabb()
		out = b if out.size == Vector3.ZERO else out.merge(b)
	return out

## A place to sit. `at` is where the hips go; the person faces `turn`.
func _seat(at: Vector3, turn: float) -> Node3D:
	var s := Node3D.new()
	s.position = at
	s.rotation_degrees.y = turn
	world.add_child(s)
	s.set_meta("home", s.global_position)
	chairs.append(s)
	return s

func _furnish() -> void:
	for i in 3:
		var x := -3.6 + 3.6 * i
		desk(Vector3(x, 0, -2.4))
		var keys := computer(Vector3(x, 0.74, -2.4), i)
		prop("desk_lamp_arm_01", Vector3(x + 0.68, 0.83, -2.55), -35, 0.8, false)
		var s := _seat(Vector3(x, 0, -1.64), 180)
		s.set_meta("desk", keys)
		var chair := prop("mid_century_lounge_chair", Vector3.ZERO, 0, 1.0, false)
		chair.reparent(s, false)
		chair.position.z = 0.04
	prop("sofa_02", Vector3(3.3, 0, 3.7), 180)
	prop("modern_coffee_table_01", Vector3(3.3, 0, 2.2))
	prop("modern_arm_chair_01", Vector3(5.1, 0, 2.0), -90)
	_seat(Vector3(2.7, 0, 3.45), 180)
	_seat(Vector3(3.9, 0, 3.45), 180)
	_seat(Vector3(4.95, 0, 2.0), -90)
	prop("steel_frame_shelves_03", Vector3(-5.65, 0, 1.2), 90)
	prop("book_encyclopedia_set_01", Vector3(-3.0, bounds_top("modern_wooden_cabinet"), 4.2), 180, 1.0, false)
	prop("modern_wooden_cabinet", Vector3(-3.4, 0, 4.15), 180)
	prop("potted_plant_01", Vector3(5.45, 0, 4.0))
	prop("potted_plant_02", Vector3(-0.08, 0, 4.15))
	prop("potted_plant_04", Vector3(-3.4, bounds_top("modern_wooden_cabinet"), 4.15), 0, 1.0, false)
	prop("wall_clock", Vector3(-0.08, 2.2, D / 2 - 0.02), 180, 1.0, false)
	prop("hanging_picture_frame_01", Vector3(3.3, 1.75, D / 2 - 0.02), 180, 1.0, false)
	_board()
	_whiteboard()
	ball = thing("football", "football_inflated", Vector3(-0.8, 0.0, 1.2), 0.111, 0.43)
	for i in 3: thing("ceramic_vase_01", "", Vector3(-4.3 + i * 0.28, bounds_top("modern_wooden_cabinet"), 4.15), 0.1, 0.6)

func desk(at: Vector3) -> void:
	var steel := flat(Color(0.04, 0.042, 0.045), 0.45, 0.5)
	box(Vector3(1.8, 0.035, 0.85), at + Vector3(0, 0.7225, 0), mat("oak_veneer_01", 1.2, Color.WHITE, 0.7), false)
	for x in [-0.82, 0.82]:
		for z in [-0.36, 0.36]: box(Vector3(0.04, 0.705, 0.04), at + Vector3(x, 0.3525, z), steel, false)
		box(Vector3(0.04, 0.04, 0.72), at + Vector3(x, 0.685, 0), steel, false)
	box(Vector3(1.64, 0.04, 0.04), at + Vector3(0, 0.685, -0.36), steel, false)
	var n := Node3D.new()
	n.position = at
	world.add_child(n)
	_solid(n, Vector3(1.8, 0.74, 0.85), Vector3(0, 0.37, 0))

## A screen, a keyboard and a mouse. Returns the keyboard, which is where hands go.
func computer(at: Vector3, i: int) -> Node3D:
	var dark := flat(Color(0.03, 0.031, 0.034), 0.35, 0.3)
	var alu := flat(Color(0.75, 0.76, 0.78), 0.35, 0.85)
	box(Vector3(0.24, 0.012, 0.18), at + Vector3(0, 0.006, -0.2), alu, false)
	box(Vector3(0.05, 0.32, 0.02), at + Vector3(0, 0.16, -0.25), alu, false)
	box(Vector3(0.7, 0.41, 0.022), at + Vector3(0, 0.37, -0.22), dark, false)
	var v := SubViewport.new()
	v.size = Vector2i(1024, 576)
	v.render_target_update_mode = SubViewport.UPDATE_ONCE
	world.add_child(v)
	var bg := ColorRect.new()
	bg.color = Color(0.07, 0.085, 0.11)
	bg.size = v.size
	v.add_child(bg)
	var rng := RandomNumberGenerator.new()
	rng.seed = 11 + i
	for y in 20:   # something that reads as code from across a desk
		var x := 50.0 + 34.0 * rng.randi_range(0, 3)
		for w in rng.randi_range(1, 5):
			var r := ColorRect.new()
			r.color = [Color(0.55, 0.75, 0.95), Color(0.95, 0.7, 0.45), Color(0.6, 0.85, 0.6), Color(0.75, 0.78, 0.82), Color(0.8, 0.6, 0.9)][rng.randi() % 5]
			r.size = Vector2(rng.randf_range(30, 150), 11)
			r.position = Vector2(x, 30 + y * 26)
			x += r.size.x + 14
			v.add_child(r)
	var m := StandardMaterial3D.new()
	m.albedo_color = Color.BLACK
	m.roughness = 0.25
	m.emission_enabled = true
	m.emission_texture = v.get_texture()
	m.emission_energy_multiplier = 1.6
	var q := MeshInstance3D.new()
	q.mesh = QuadMesh.new()
	q.mesh.size = Vector2(0.685, 0.385)
	q.material_override = m
	q.position = at + Vector3(0, 0.372, -0.208)
	world.add_child(q)
	var keys := box(Vector3(0.42, 0.012, 0.125), at + Vector3(0, 0.008, 0.27), alu, false)
	var caps := MultiMeshInstance3D.new()
	caps.multimesh = MultiMesh.new()
	caps.multimesh.transform_format = MultiMesh.TRANSFORM_3D
	caps.multimesh.mesh = BoxMesh.new()
	caps.multimesh.mesh.size = Vector3(0.0235, 0.005, 0.0195)
	caps.multimesh.instance_count = 15 * 5
	for k in 75: caps.multimesh.set_instance_transform(k, Transform3D(Basis(), Vector3(-0.189 + 0.027 * (k % 15), 0.008, -0.047 + 0.0235 * int(k / 15.0))))
	caps.material_override = flat(Color(0.93, 0.93, 0.94), 0.6)
	keys.add_child(caps)
	var mouse := MeshInstance3D.new()
	mouse.mesh = SphereMesh.new()
	mouse.mesh.radius = 0.032
	mouse.mesh.height = 0.064
	mouse.scale = Vector3(0.95, 0.5, 1.6)
	mouse.material_override = flat(Color(0.93, 0.93, 0.94), 0.4)
	mouse.position = at + Vector3(0.32, 0.006, 0.27)
	world.add_child(mouse)
	return keys

func bounds_top(n: String) -> float:
	var p: Node3D = load("res://props/%s/%s.gltf" % [n, n]).instantiate()
	world.add_child(p)
	var y := bounds(p).end.y
	p.free()
	return y

## Something you can pick up and throw, standing at `at`.
func thing(n: String, only: String, at: Vector3, grip: float, mass: float) -> RigidBody3D:
	var src: Node3D = load("res://props/%s/%s.gltf" % [n, n]).instantiate()
	world.add_child(src)
	var b := RigidBody3D.new()
	b.mass = mass
	b.collision_layer = 4
	b.collision_mask = 1 | 2 | 4
	b.continuous_cd = true
	b.physics_material_override = PhysicsMaterial.new()
	var round_one := only != ""
	b.physics_material_override.bounce = 0.68 if round_one else 0.15
	b.physics_material_override.friction = 0.6
	b.angular_damp = 0.8
	b.linear_damp = 0.12
	var box_of := AABB()
	for m: MeshInstance3D in src.find_children("*", "MeshInstance3D", true, false):
		if only != "" and m.name != only: continue
		var copy := MeshInstance3D.new()
		copy.mesh = m.mesh
		b.add_child(copy)
		box_of = m.mesh.get_aabb() if box_of.size == Vector3.ZERO else box_of.merge(m.mesh.get_aabb())
	for c in b.get_children(): c.position = -box_of.get_center()
	src.free()
	var cs := CollisionShape3D.new()
	if round_one:
		cs.shape = SphereShape3D.new()
		cs.shape.radius = grip
	else:
		cs.shape = CylinderShape3D.new()
		cs.shape.radius = box_of.size.x / 2
		cs.shape.height = box_of.size.y
	b.add_child(cs)
	at.y += grip if round_one else box_of.size.y / 2
	b.set_meta("grip", grip)
	b.set_meta("round", round_one)
	b.set_meta("home", at)
	b.contact_monitor = true
	b.max_contacts_reported = 2
	b.body_entered.connect(func(o):
		var v := b.linear_velocity
		if v.length() > 0.5: Sound.play(b, "bounce", minf(0.0, -22.0 + v.length() * 3.0))
		if o is Person and not (b.has_meta("last") and b.get_meta("last") == o): hit(o, v.length())
		# what our ball knocks over is ours too; it was frozen until now, so it gets its push here
		if net and o is RigidBody3D and net.mine(b) and v.length() > 0.5: net.touch(o, (o.global_position - b.global_position).normalized() * v.length() * b.mass / (b.mass + o.mass)))
	b.position = at
	world.add_child(b)
	loose.append(b)
	return b

func _board() -> void:
	var q := MeshInstance3D.new()
	q.mesh = QuadMesh.new()
	q.mesh.size = Vector2(2.8, 1.4)
	q.position = Vector3(W / 2 - 0.045, 1.6, -0.9)
	q.rotation_degrees.y = -90
	world.add_child(q)
	screens["tasks"] = q
	landmark("tasks", Vector3(W / 2 - 0.5, 0, -0.9))
	box(Vector3(0.04, 1.48, 2.88), Vector3(W / 2 - 0.022, 1.6, -0.9), flat(Color(0.7, 0.71, 0.72), 0.3, 0.8), false)

## The sketch board, still empty: across the room from the one for this week.
func _whiteboard() -> void:
	var q := MeshInstance3D.new()
	q.mesh = QuadMesh.new()
	q.mesh.size = Vector2(2.0, 1.25)
	q.material_override = flat(Color(0.93, 0.94, 0.94), 0.12)
	q.position = Vector3(-W / 2 + 0.045, 1.6, -1.25)
	q.rotation_degrees.y = 90
	world.add_child(q)
	screens["drawing"] = q
	landmark("drawing", Vector3(-W / 2 + 0.5, 0, -1.25))
	var alu := flat(Color(0.7, 0.71, 0.72), 0.3, 0.8)
	box(Vector3(0.04, 1.33, 2.08), Vector3(-W / 2 + 0.022, 1.6, -1.25), alu, false)
	box(Vector3(0.09, 0.02, 1.2), Vector3(-W / 2 + 0.07, 0.94, -1.25), alu, false)
	for i in 4: box(Vector3(0.018, 0.018, 0.13), Vector3(-W / 2 + 0.08, 0.96, -1.6 + i * 0.17), flat([Color(0.05, 0.05, 0.06), Color(0.75, 0.1, 0.08), Color(0.1, 0.25, 0.7), Color(0.1, 0.5, 0.25)][i], 0.4), false)

## Something to use with E that is not a thing or a chair: "tv", "fountain", "tasks", "drawing", "lighthouse".
func landmark(kind: String, at: Vector3) -> void:
	var n := Node3D.new()
	n.position = at
	n.set_meta("kind", kind)
	world.add_child(n)
	landmarks.append(n)

func _bake_paths() -> void:
	nav = NavigationRegion3D.new()
	var nm := NavigationMesh.new()
	nm.geometry_parsed_geometry_type = NavigationMesh.PARSED_GEOMETRY_STATIC_COLLIDERS
	nm.geometry_source_geometry_mode = NavigationMesh.SOURCE_GEOMETRY_GROUPS_WITH_CHILDREN
	nm.geometry_source_group_name = "walls"
	nm.agent_radius = 0.4
	nm.agent_height = 1.8
	nm.cell_size = 0.1
	nm.cell_height = 0.1
	nm.agent_max_climb = 0.1
	nav.navigation_mesh = nm
	world.add_child(nav)
	NavigationServer3D.map_set_cell_size(get_world_3d().navigation_map, 0.1)
	NavigationServer3D.map_set_cell_height(get_world_3d().navigation_map, 0.1)
	nav.bake_navigation_mesh(false)

# ---------------------------------------------------------------- the people

func person(who: String, label: String, at: Vector3, turn := 0.0) -> Person:
	var p := Person.new()
	p.who = who
	p.label = label
	p.position = at
	p.rotation_degrees.y = turn
	add_child(p)
	people.append(p)
	return p

func _people(n: int) -> void:
	var at := _start(0)
	me = person(CAST[0], "", at.origin, rad_to_deg(at.basis.get_euler().y))
	if world is Outdoors:      # in the seats, two by two, and then standing around
		var order := [0, 1, 4, 5, 2, 3, 6, 7]
		var plain := chairs.filter(func(c): return not c.has_meta("pose") and not c.has_meta("vehicle"))
		for i in range(1, n):
			var seat: int = order[i - 1] if i <= 8 and plain.size() > 7 else i - 1
			var a := i * 2.4
			var p := person(CAST[i % CAST.size()], NAMES[i % 8], world.at(sin(a) * 5.0, 3.0 + cos(a) * 3.0, 0.05), rad_to_deg(a))
			if seat < plain.size(): p.sit_now(plain[seat])
			elif world is Indoors or world is Worlds: p.global_transform = _start(i)
		return
	# The others are stand-ins, to judge a busy room by. Colleagues and agents take their place.
	var spots := [["desk", 0], ["desk", 2], ["talk", Vector3(-3.4, 0, 1.9), 60.0], ["talk", Vector3(-2.35, 0, 2.5), 240.0], ["sofa", 4], ["walk", Vector3(-1.5, 0, 0.2)], ["sofa", 5]]
	for i in range(1, n):
		var label: String = NAMES[i % 8] if i < 8 else ""
		var s: Array = spots[i - 1] if i <= spots.size() else ["walk", Vector3(-4.5 + (i % 9), 0, 0.2 + (i % 4) * 0.4)]
		var p := person(CAST[i % CAST.size()], label, s[1] if s[1] is Vector3 else Vector3.ZERO, s[2] if s.size() > 2 else 0.0)
		match s[0]:
			"desk":
				p.sit_now(chairs[s[1]])
				p.always_typing = true
			"sofa": p.sit_now(chairs[s[1]])
			"talk": p.talking = i == 3
			"walk":
				var a := NavigationAgent3D.new()
				a.path_desired_distance = 0.3
				a.target_desired_distance = 0.4
				p.add_child(a)
				walkers[p] = {"agent": a, "wait": randf_range(0.5, 2.0), "stuck": 0.0}

func _player() -> void:
	arm = SpringArm3D.new()
	arm.spring_length = 2.6
	arm.margin = 0.15
	arm.collision_mask = 1
	var s := SphereShape3D.new()
	s.radius = 0.15
	arm.shape = s
	arm.top_level = true
	arm.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	me.add_child(arm)
	cam = Camera3D.new()
	cam.fov = 62
	cam.near = 0.05
	var ca := CameraAttributesPractical.new()
	ca.auto_exposure_enabled = true
	ca.auto_exposure_min_sensitivity = 60.0
	ca.auto_exposure_max_sensitivity = 400.0
	ca.auto_exposure_scale = 0.42
	if here == "office": cam.attributes = ca
	arm.add_child(cam)
	cam.make_current()
	yaw = me.global_rotation.y - PI
	pitch = -0.1

## Esc undoes the last thing that was opened; everything else waits for the panels.
func _input(e: InputEvent) -> void:
	if e is InputEventMouse or e is InputEventKey:
		_idle = 0.0
		if me.away: me.away = false
	if not (e is InputEventKey and e.pressed and not e.echo and e.physical_keycode == KEY_ESCAPE): return
	get_viewport().set_input_as_handled()
	if recording >= 0.0: link.say("note_stop", {"send": false})
	elif hud.input.visible: hud.hush()
	elif hud.panel: hud.close()
	elif _was >= 0: dress(false, false)
	elif me.state == "seated": me.stand()
	else:
		me.saying = ""
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE

func _unhandled_input(e: InputEvent) -> void:
	if e is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		yaw -= e.relative.x * 0.0028
		pitch = clampf(pitch - e.relative.y * 0.0028, -1.1, 0.7)
	elif e is InputEventMouseButton and e.pressed:
		if e.button_index == MOUSE_BUTTON_LEFT:
			if hud.busy(): hud.hush() if hud.input.visible else hud.close()
			elif Input.mouse_mode != Input.MOUSE_MODE_CAPTURED: Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
			elif me.held: me.throw_held(aim())
		elif e.button_index == MOUSE_BUTTON_WHEEL_UP: arm.spring_length = maxf(0.9, arm.spring_length - 0.25)
		elif e.button_index == MOUSE_BUTTON_WHEEL_DOWN: arm.spring_length = minf(4.5, arm.spring_length + 0.25)
	elif e is InputEventKey and e.pressed and not e.echo and not e.is_command_or_control_pressed():
		var k: int = e.physical_keycode
		if _was >= 0:
			if k in [KEY_LEFT, KEY_A]: be(CAST.find(me.who) - 1)
			elif k in [KEY_RIGHT, KEY_D]: be(CAST.find(me.who) + 1)
			elif k in [KEY_ENTER, KEY_C, KEY_E]: dress(false)
			return
		if k in [KEY_ENTER, KEY_KP_ENTER]: return _talk()
		if me.state == "seated" and me.seat.has_meta("desk") and not hud.busy():
			me.typing_until = Time.get_ticks_msec() / 1000.0 + 0.8
			return
		var i := [KEY_1, KEY_2, KEY_3, KEY_4, KEY_5, KEY_6].find(k)
		if i >= 0: return me.gesture(Person.GESTURES.keys()[i])
		if hud.panel and k not in [KEY_P, KEY_L, KEY_H, KEY_F1]: return
		match k:
			KEY_E: use()
			KEY_Q: me.drop()
			KEY_SPACE: me.jump = true
			KEY_T: _talk()
			KEY_P: hud.team()
			KEY_L: hud.notes()
			KEY_H, KEY_F1: hud.help()
			KEY_C: dress(true)
			KEY_R: record()
			KEY_V: toggle_voice()
			KEY_X: if link and voice.active: link.say("mic")
			KEY_M:
				AudioServer.set_bus_mute(0, not AudioServer.is_bus_mute(0))
				_file.set_value("me", "mute", AudioServer.is_bus_mute(0))
				_remember()

func _talk() -> void:
	get_viewport().set_input_as_handled()      # or the T ends up in the line
	hud.talk()

## Where a throw goes: the way the camera looks, with a little lift.
func aim() -> Vector3:
	return (-cam.global_basis.z + Vector3.UP * 0.22).normalized() * 9.0

## The thing or chair the player means: close by, and where they look rather than behind them.
func nearest(list: Array[Node3D], reach: float) -> Node3D:
	var best: Node3D = null
	var low := reach
	var front := Basis(Vector3.UP, yaw) * Vector3.FORWARD
	for n: Node3D in list:
		var to := n.global_position - me.global_position
		to.y = 0.0
		var away := to.length() + (0.0 if to.length() < 0.3 else 0.6 * (1.0 - front.dot(to.normalized())))
		if to.length() < reach and away < low:
			low = away
			best = n
	return best

func target() -> Node3D:
	var free: Array[Node3D] = []
	for n in loose: if not n.has_meta("away") and me.held != n: free.append(n)
	free.append_array(landmarks)
	for n in chairs: if not n.has_meta("user"): free.append(n)
	free.append_array(doors)
	return nearest(free, 1.7)

func use() -> void:
	if me.state == "seated" and me.seat.has_meta("vehicle"): get_out()
	elif me.state == "seated": me.stand()
	elif me.held and nearest(doors, 1.7): go(nearest(doors, 1.7).get_meta("to"))
	elif me.held: me.drop()
	else:
		var t := target()
		if t is RigidBody3D: me.grab(t, true)
		elif t in landmarks: look_at_it(t.get_meta("kind"))
		elif t in doors: go(t.get_meta("to"))
		elif t and t.has_meta("vehicle"):
			me.sit_now(t)
			me.sat.emit(t)
			yaw = t.get_meta("vehicle").global_rotation.y
			pitch = -0.18
		elif t: me.sit(t)

func look_at_it(kind: String) -> void:
	match kind:
		"fountain": me.say("ah that was refreshing, water is good for you", 4.0)
		"tasks": _warn(open_board)
		"drawing": _warn(link.say.bind("sketch")) if link else say_hint("The sketch board needs the Gliph app")
		"lighthouse": world.stairs(me)
		"tv": OS.shell_open("https://www.youtube.com/watch?v=pcJZrBDH40s")

## Out of the boat or the buggy, when there is something to stand on.
func get_out() -> void:
	var v: Vehicle = me.seat.get_meta("vehicle")
	var at := v.exit(me.seat)
	if at == Vector3.INF: return say_hint("Row to a landing to get out" if v.id == "boat" else "No room to get out here")
	var chair := me.seat
	me.leave_seat()
	me.stood.emit(chair)
	me.global_transform = Transform3D(Basis(Vector3.UP, v.global_rotation.y + PI), at)
	me.velocity = Vector3.ZERO
	me.reset_physics_interpolation()

func _physics_process(delta: float) -> void:
	if not scripted:
		var v := Vector3.ZERO
		if me.state in ["stand", "gesture"] and not hud.busy() and _was < 0:
			v = Vector3(float(Input.is_physical_key_pressed(KEY_D)) - float(Input.is_physical_key_pressed(KEY_A)), 0, float(Input.is_physical_key_pressed(KEY_S)) - float(Input.is_physical_key_pressed(KEY_W)))
		me.wish = Basis(Vector3.UP, yaw) * v
		me.running = Input.is_physical_key_pressed(KEY_SHIFT)
	if me.state == "seated" and me.seat.has_meta("vehicle"):
		var car: Vehicle = me.seat.get_meta("vehicle")
		if me.seat == car.seats[0] and not scripted and not hud.busy():
			car.drive(Vector2(float(Input.is_physical_key_pressed(KEY_D)) - float(Input.is_physical_key_pressed(KEY_A)), float(Input.is_physical_key_pressed(KEY_W)) - float(Input.is_physical_key_pressed(KEY_S))), delta)
		yaw += car.turning * delta      # the view turns along
	# a ball on a floor slows down and stops; the engine would let it roll for ever
	for b in loose: if b.get_meta("round") and not b.freeze and not b.sleeping and b.get_contact_count() > 0 and b.linear_velocity.length() < 0.5:
		b.linear_velocity *= 1.0 - 1.5 * delta
		b.angular_velocity *= 1.0 - 1.5 * delta
		if b.linear_velocity.length() < 0.08: b.sleeping = true
	for b in loose:   # anything that still gets out of the room comes back
		if not b.has_meta("holder") and not b.has_meta("away") and (b.global_position.y < -8.0 or world is Outdoors and world.lost(b.global_position)):
			if net and b.get_meta("owner") == "": net.touch(b)     # left there by someone who is gone
			if net and not net.mine(b): continue
			b.linear_velocity = Vector3.ZERO
			b.global_position = b.get_meta("home")
	for p: Person in walkers:
		var w: Dictionary = walkers[p]
		var a: NavigationAgent3D = w.agent
		var to := a.get_next_path_position() - p.global_position
		to.y = 0.0
		w.stuck = w.stuck + delta if p.wish != Vector3.ZERO and p.get_real_velocity().length() < 0.1 else 0.0
		if w.stuck > 1.0: a.target_position = p.global_position   # someone is in the way: go somewhere else
		if a.is_navigation_finished() or to.length() < 0.05:   # there, or as near as it gets: a random spot can be on a desk
			p.wish = Vector3.ZERO
			w.wait -= delta
			if w.wait <= 0.0:
				a.target_position = NavigationServer3D.map_get_random_point(get_world_3d().navigation_map, 1, true)
				w.wait = randf_range(2.0, 6.0)
		else:
			p.wish = to.normalized() * 0.8

func _process(delta: float) -> void:
	var at := me.get_global_transform_interpolated().origin
	eye = lerpf(eye, 1.2 if me.state in ["sitting_down", "seated", "rolling_out"] else 1.55, 1.0 - exp(-4.0 * delta))
	hud.dot.visible = me.held != null and not hud.busy()
	me.writing = hud.input.visible
	_idle += delta
	_minute -= delta
	if _minute < 0.0:
		_minute = 60.0
		_daylight()
	if _idle > 600.0 or DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_MINIMIZED: me.away = true
	_tick -= delta
	if voice.active and me.in_voice and _tick < 0.0:
		_tick = 0.15
		_voice_places()
	arm.global_position = at + Vector3.UP * eye + Basis(Vector3.UP, yaw) * Vector3(0.35, 0, 0)
	arm.global_rotation = Vector3(pitch, yaw, 0)
	# people look at whoever is near, and at a ball in the air
	for p in people:
		var target := Vector3.INF
		if p.always_typing: pass
		elif ball and ball.linear_velocity.length() > 2.5 and not ball.has_meta("holder"): target = ball.global_position
		elif p != me and p.global_position.distance_to(me.global_position) < 2.5: target = me.global_position + Vector3.UP * 1.6
		if target != Vector3.INF and (p.global_basis.z).dot((target - p.global_position).normalized()) < -0.1: target = Vector3.INF
		p.hands.look = target
	hud.hint.text = _hint()

func _hint() -> String:
	if net and net.you == "": return "Connection lost. Trying again."
	if Time.get_ticks_msec() < _said_until: return _said
	if hud.busy(): return ""
	if _was >= 0: return "A  D  someone else    Enter  this is me    Esc  as I was"
	if me.state == "seated":
		if me.seat.has_meta("desk"): return "Type on your keyboard    Enter  talk    Esc  stand up"
		if me.seat.has_meta("vehicle"): return ("WASD  %s    " % ("row" if here == "sea" else "drive") if me.seat.get_meta("vehicle").seats[0] == me.seat else "") + "E  get out"
		return "E  " + {"": "stand up", "lie": "get up", "perch": "climb down"}[me.pose()]
	if me.held: return "Click  throw    E  " + ("go to " + PLACES[nearest(doors, 1.7).get_meta("to")] if nearest(doors, 1.7) else "put down")
	var t := target() if me.state == "stand" else null
	if t in doors: return "E  go to " + PLACES[t.get_meta("to")]
	if t in landmarks: return "E  " + {"tv": "watch TV", "fountain": "drink from the fountain", "tasks": "open the This week board", "lighthouse": "take the stairs", "drawing": "open the sketch board"}[t.get_meta("kind")]
	if t is RigidBody3D: return "E  steal it" if t.has_meta("holder") else "E  pick up"
	if t: return "E  " + ("row" if here == "sea" else "drive" if here == "dunes" else "get in") if t.has_meta("vehicle") else "E  " + {"": "sit down", "lie": "lie down", "perch": "climb the tree"}[t.get_meta("pose", "")]
	if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED: return "Click to play    WASD  walk    T  talk    H  all keys"
	return ""

# ---------------------------------------------------------------- checks

func wait(s: float) -> void:
	await get_tree().create_timer(s).timeout

func key(code: Key, down: bool) -> void:
	var e := InputEventKey.new()
	e.physical_keycode = code
	e.keycode = code
	e.pressed = down
	Input.parse_input_event(e)

func _shots(dir: String) -> void:
	scripted = true
	hud.visible = false
	if here != "office":
		await _shots_outside(dir)
		return
	var c := Camera3D.new()
	c.attributes = cam.attributes
	add_child(c)
	var go := func(from: Vector3, to: Vector3, fov := 60.0):
		c.make_current()
		c.fov = fov
		c.look_at_from_position(from, to)
	var snap := func(n: String):
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_jpg("%s/%s.jpg" % [dir, n], 0.92)
	go.call(Vector3(-5.4, 2.1, 4.0), Vector3(1.2, 0.8, -1.6), 72.0)
	await wait(4.0)
	await snap.call("1_room")
	go.call(Vector3(5.5, 1.9, 0.3), Vector3(-2.5, 0.8, 0.2), 72.0)
	await wait(1.5)
	await snap.call("2_room")
	go.call(Vector3(-2.2, 1.35, -2.0), Vector3(-3.6, 0.95, -1.8), 50.0)
	await wait(1.5)
	await snap.call("3_typing")
	var f := people[4]
	go.call(f.global_position + Vector3(0, 1.62, 0) + f.global_basis.z * 0.75 + f.global_basis.x * 0.25, f.global_position + Vector3(0, 1.58, 0), 35.0)
	await wait(1.5)
	await snap.call("4_face")
	me.global_position = Vector3(-0.6, 0, 1.9)
	me.rotation.y = PI
	me.reset_physics_interpolation()
	me.grab(ball)
	go.call(me.global_position + Vector3(1.3, 1.45, -1.9), me.global_position + Vector3(0, 1.05, 0), 45.0)
	await wait(1.5)
	await snap.call("5_hold")
	me.throw_held(Vector3(0.5, 2.6, -7.0))
	await wait(0.24)
	await snap.call("6_throw")
	await wait(1.0)
	me.sit(chairs[1])
	go.call(Vector3(1.9, 1.5, -0.4), Vector3(0, 0.8, -1.7), 50.0)
	await wait(2.6)
	await snap.call("7_sitting_down")
	await wait(4.0)
	me.typing_until = INF
	await wait(0.8)
	await snap.call("8_seated")
	me.stand()
	await wait(5.0)
	me.global_position = Vector3(1.6, 0, 2.9)
	me.rotation.y = PI
	me.reset_physics_interpolation()
	scripted = false
	yaw = 0.35
	cam.make_current()
	key(KEY_W, true)
	await wait(0.8)
	await snap.call("9_play")
	get_tree().quit()

const VIEWS := {
	"garden": [[Vector3(-2.5, 1.9, 14.5), Vector3(0.5, 1.2, -6), 66.0], [Vector3(-3.0, 1.6, 3.5), Vector3(-12, 2.2, -6), 62.0], [Vector3(16.5, 1.7, 3.0), Vector3(7, 0.9, -12), 60.0], [Vector3(-8.2, 1.0, 2.4), Vector3(-8.2, 0.6, -2), 45.0]],
	"beach": [[Vector3(7.0, 2.6, 10.5), Vector3(-3.0, 0.8, -8), 66.0], [Vector3(-9.0, 2.3, 2.5), Vector3(-9.0, 1.2, -20), 62.0], [Vector3(3.5, 1.1, -4.4), Vector3(18, 0.6, -10), 60.0], [Vector3(-5.5, 2.2, -5.0), Vector3(2.0, 1.2, 12), 62.0]],
	"kitchen": [[Vector3(3.5, 1.75, 2.9), Vector3(-1.2, 0.95, -1.6), 70.0], [Vector3(-3.4, 1.6, 0.4), Vector3(1.8, 0.95, -2.3), 62.0], [Vector3(0.4, 1.6, -2.4), Vector3(-0.4, 0.9, 2.6), 70.0], [Vector3(-1.6, 1.5, -1.5), Vector3(-3.4, 1.05, -3.1), 55.0]],
	"lounge": [[Vector3(1.9, 1.7, 0.9), Vector3(-3.0, 0.8, -0.9), 70.0], [Vector3(-3.9, 1.7, 1.6), Vector3(2.6, 0.8, -1.5), 70.0], [Vector3(0.3, 1.6, -0.6), Vector3(2.4, 1.1, 3.6), 64.0], [Vector3(0.9, 1.2, -0.7), Vector3(2.5, 0.8, -3.8), 58.0]],
	"sea": [[Vector3(-1.2, 2.2, 6.4), Vector3(-1.5, 0.6, -14), 70.0], [Vector3(9.5, 1.3, -3.0), Vector3(1.5, 1.3, 4.5), 60.0], [Vector3(-9.5, 1.6, -22.0), Vector3(-23, 7.5, -35), 66.0], [Vector3(2.3, 2.5, -0.2), Vector3(4.3, 0.2, 3.4), 60.0]],
	"dunes": [[Vector3(1.5, 2.2, 47.5), Vector3(0, 1.6, 30), 72.0], [Vector3(8.5, 1.5, 41.0), Vector3(3.5, 0.9, 45.2), 55.0], [Vector3(-2.0, 2.5, 8.0), Vector3(-28, 2.5, -8), 66.0], [Vector3(24.0, 2.0, 20.0), Vector3(-5, 2.5, 46), 60.0]],
	"space": [[Vector3(1.4, 1.9, 5.8), Vector3(-1.0, 1.0, -8), 74.0], [Vector3(-3.4, 1.6, 0.6), Vector3(-5.0, 0.9, -9), 66.0], [Vector3(-1.5, 1.7, -6.8), Vector3(1.0, 1.3, 8), 72.0], [Vector3(-2.5, 1.5, 2.2), Vector3(6, 1.2, 3.2), 60.0]],
	"terminal": [[Vector3(0.8, 1.8, 9.0), Vector3(0, 3.0, -8), 72.0], [Vector3(-5.5, 1.5, 1.0), Vector3(-7.5, 3.2, -9), 66.0], [Vector3(3.6, 1.4, -8.5), Vector3(-2.0, 2.0, 8), 70.0], [Vector3(2.4, 1.2, 0.6), Vector3(-1.5, 1.5, -5), 60.0]],
	"camp": [[Vector3(-3.5, 1.9, 7.5), Vector3(0.8, 1.0, -1.5), 62.0], [Vector3(1.8, 1.25, 3.4), Vector3(-0.6, 0.7, -1), 50.0], [Vector3(2.6, 1.6, 13.5), Vector3(-0.2, 1.4, 2), 60.0], [Vector3(-1.5, 1.5, 3.8), Vector3(5.5, 5.0, -10), 70.0]]}

func _up(v: Vector3) -> Vector3:
	return Vector3.UP * (0.0 if here == "sea" else world.ground(v.x, v.z))

func _shots_outside(dir: String) -> void:
	if here in ["garden", "beach", "camp"]:
		me.global_position = world.at(0.6, 4.2 if here != "camp" else 3.6, 0.1)
		me.rotation.y = PI * 0.9
	me.reset_physics_interpolation()
	var c := Camera3D.new()
	add_child(c)
	c.make_current()
	var i := 0
	for v in VIEWS[here]:
		i += 1
		c.fov = v[2]
		c.look_at_from_position(v[0] + _up(v[0]), v[1] + _up(v[1]))
		await wait(2.5 if i == 1 else 1.0)
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_jpg("%s/%s_%d.jpg" % [dir, here, i], 0.92)
	get_tree().quit()

func _check(ok: bool, what: String) -> void:
	print("ok    " if ok else "FAIL  ", what)
	if not ok: set_meta("failed", true)

## Through the door to `to` with the E key, a walk over the ground there, and every seat once.
func _test_door(to: String) -> void:
	scripted = true
	if me.state == "to_chair": me.leave_seat()
	for d in doors: if d.get_meta("to") == to:
		me.global_position = d.global_transform.translated_local(Vector3(0, 0.05, 0.8)).origin
		yaw = d.global_rotation.y
	me.state = "stand"
	await wait(0.3)
	var t := Time.get_ticks_msec()
	key(KEY_E, true)
	key(KEY_E, false)
	while here != to or _going:
		await get_tree().process_frame
		if Time.get_ticks_msec() - t > 60000: break
	_check(here == to, "a door leads to %s, in %.1f s" % [PLACES[to], (Time.get_ticks_msec() - t) / 1000.0])
	var ajar := 0.0
	for d in doors: ajar = maxf(ajar, absf(d.get_meta("hinge").rotation.y))
	await wait(0.9)
	var shut := 0.0
	for d in doors: shut = maxf(shut, absf(d.get_meta("hinge").rotation.y))
	_check(ajar > 0.5 and shut < 0.05, "the door stands open behind us and falls shut (%.2f, %.2f)" % [ajar, shut])
	if not world is Outdoors: return
	await wait(1.0)
	var a := me.global_position
	_check(me.is_on_floor() and a.y > world.ground(a.x, a.z) - 0.15, "we stand on the ground, or on the jetty (%.2f m up)" % (a.y - world.ground(a.x, a.z)))
	me.wish = me.global_basis.z
	await wait(2.0)
	me.wish = Vector3.ZERO
	_check(a.distance_to(me.global_position) > 1.5 and me.is_on_floor(), "and walk over it (%.1f m)" % a.distance_to(me.global_position))
	if _seen.has(to): return
	_seen[to] = true
	var bad := []
	var plain := chairs.filter(func(c): return not c.has_meta("pose") and not c.has_meta("vehicle"))
	for c: Node3D in plain:
		var front := c.global_transform.translated_local(Vector3(0, 0, 0.8)).origin
		me.global_position = world.at(front.x, front.z, 0.05)
		me.sit(c)
		for i in 100:
			await wait(0.1)
			if me.state == "seated": break
		if me.state != "seated" or me.global_position.distance_to(c.global_position) > 0.06: bad.append("%s sits at %s" % [chairs.find(c), me.global_position])
		me.stand()
		for i in 100:
			await wait(0.1)
			if me.state == "stand": break
		await wait(0.4)
		if me.state != "stand" or absf(me.global_position.y - world.ground(me.global_position.x, me.global_position.z)) > 0.25: bad.append("%s stands at %s" % [chairs.find(c), me.global_position])
	_check(bad.is_empty(), "all %d seats are for sitting in %s" % [plain.size(), bad])

var _seen := {}

## In at the first seat with the E key, off with the W key, to the edge of the place and not over it, and out again.
func _test_drive(v: Vehicle) -> void:
	var from := v.seats[0].global_position + (Vector3(-1.2, 0, 0) if v.id == "boat" else Vector3(-1.0, 0, 0))
	me.global_position = Vector3(from.x, world.ground(from.x, from.z) + 0.05, from.z)
	yaw = atan2(me.global_position.x - v.seats[0].global_position.x, me.global_position.z - v.seats[0].global_position.z)
	await wait(0.3)
	scripted = false
	key(KEY_E, true)
	key(KEY_E, false)
	await wait(0.2)
	_check(me.state == "seated" and me.seat == v.seats[0], "the E key gets into the %s" % v.id)
	var a := v.global_position
	key(KEY_W, true)
	await wait(5.0)
	key(KEY_W, false)
	_check(a.distance_to(v.global_position) > 4.0, "the W key drives it (%.1f m in 5 s)" % a.distance_to(v.global_position))
	_check(me.global_position.distance_to(v.seats[0].global_position) < 0.35 and me.global_basis.y.angle_to(v.global_basis.y) < 0.2, "we ride along")
	scripted = true
	Engine.time_scale = 3.0
	var far := 0.0
	var off := 0.0
	var stuck := 0
	for leg in 5:      # five ways, each until well past the edge
		v.speed = 0.0
		for i in 10 * 60:      # at three times the pace: half a minute each
			await get_tree().physics_frame
			v.drive(Vector2(0.6 if i < 60 * (2 + leg) else 0.0, 1.0), 0.016)
			far = maxf(far, Vector2(v.global_position.x, v.global_position.z).length())
			var floor_: float = world.water(v.global_position.x, v.global_position.z) if v.id == "boat" else world.ground(v.global_position.x, v.global_position.z)
			off = maxf(off, floor_ - v.global_position.y)
			if not v._fits(v.global_position, v._head): stuck += 1
	Engine.time_scale = 1.0
	_check(far > 30.0 and far < world._edge, "and it stays in the place (%.0f m out, edge at %.0f)" % [far, world._edge])
	_check(off < 0.6, "it never sinks in (%.2f m)" % off)
	_check(stuck == 0, "or stands in something (%d ticks)" % stuck)
	if v.id == "boat":
		v.put(Transform3D(Basis(), Vector3(15, 0, -35)))
		await wait(0.3)
		get_out()
		_check(me.state == "seated", "nobody steps out into the sea")
		v.put(v.home)
		await wait(0.3)
	v.speed = 0.0
	v.turning = 0.0
	await wait(0.3)
	get_out()
	await wait(0.5)
	_check(me.state == "stand" and absf(me.global_position.y - world.ground(me.global_position.x, me.global_position.z)) < 0.3 and me.global_basis.y.y > 0.99, "we get out on our feet")

func _test() -> void:
	scripted = true
	await wait(0.5)
	me.global_position = Vector3(0.2, 0, 2.6)
	var a := me.global_position
	me.wish = Vector3(0, 0, -1)
	await wait(1.5)
	me.wish = Vector3.ZERO
	var moved := a.distance_to(me.global_position)
	_check(moved > 1.6 and moved < 2.6, "walks %.2f m in 1.5 s" % moved)
	me.grab(ball)
	await wait(0.6)
	_check(me.held == ball and ball.global_position.distance_to(me.global_position + Vector3.UP * 1.08) < 0.5, "holds the ball in front of the chest")
	people[1].grab(ball)
	_check(people[1].held == null, "nobody else can take a held ball")
	me.throw_held(Vector3(1, 2, 8))
	await wait(0.7)
	_check(me.held == null and ball.linear_velocity.length() > 1.0, "throws it (%.1f m/s)" % ball.linear_velocity.length())
	await wait(5.0)
	var p := ball.global_position
	_check(absf(p.x) < W / 2 and absf(p.z) < D / 2 and p.y > 0.05 and p.y < H, "the ball stays in the room")
	me.global_position = Vector3(0.2, 0, -3.9)    # nose to the glass, throwing at it
	me.rotation.y = PI
	ball.global_position = me.global_position + Vector3(0, 1, 0)
	me.grab(ball)
	await wait(0.6)
	me.throw_held(Vector3(0, 1, -9))
	await wait(2.0)
	_check(ball.global_position.z > -D / 2 and ball.global_position.y > 0.0, "a throw at the window stays inside (z %.2f)" % ball.global_position.z)
	me.global_position = Vector3(0.9, 0, -0.6)
	ball.global_position = me.global_position + Vector3(0, 1, 0)
	me.grab(ball)
	me.throw_held(Vector3(0, 1, 5))
	me.drop()
	me.grab(ball)
	await wait(1.0)
	_check(me.held == ball, "a cancelled throw does not carry over")
	me.drop()
	me.sit(chairs[1])
	await wait(7.0)
	key(KEY_J, true)
	key(KEY_J, false)
	await wait(0.4)
	_check(me.hands.typing > 0.5, "a key press makes the fingers type")
	_check(me.state == "seated" and me.global_position.distance_to(chairs[1].global_position) < 0.06, "sits in the chair (%.3f m off)" % me.global_position.distance_to(chairs[1].global_position))
	_check(me.hands.miss["L"] < 0.02 and me.hands.miss["R"] < 0.02, "both hands on the keyboard (%.3f and %.3f m off)" % [me.hands.miss["L"], me.hands.miss["R"]])
	me.stand()
	await wait(5.0)
	_check(me.state == "stand" and not chairs[1].has_meta("user"), "stands up and frees the chair")
	me.global_position = Vector3(1.6, 0, 2.9)
	scripted = false
	key(KEY_W, true)
	await wait(1.0)
	key(KEY_W, false)
	_check(me.global_position.z < 2.6, "the W key walks away from the camera (to z %.2f)" % me.global_position.z)
	ball.global_position = Vector3(-5, 0.2, 3)   # out of reach, or E picks it up instead
	me.global_position = chairs[1].global_position + Vector3(0.6, 0, 0.6)
	await wait(0.3)
	key(KEY_E, true)
	key(KEY_E, false)
	await wait(0.3)
	_check(me.state == "to_chair", "the E key sits down at a chair")
	var w: Person = walkers.keys()[0]
	var from := w.global_position
	var far := 0.0
	for i in 40:
		await wait(0.25)
		far = maxf(far, from.distance_to(w.global_position))
	_check(far > 1.0, "the walker finds a way round (%.1f m)" % far)
	for to in ["garden", "camp", "garden", "office", "terminal", "office", "lounge", "space", "lounge", "office", "kitchen", "dunes"]: await _test_door(to)
	await _test_drive(world.vehicle)
	for to in ["kitchen", "office", "beach", "sea"]: await _test_door(to)
	await _test_drive(world.vehicle)
	me.global_position = Vector3(0, 1.0, 3)
	me.wish = Vector3(1, 0, -1)
	await wait(4.0)
	me.wish = Vector3.ZERO
	_check(me.global_position.y > 0.8, "nobody walks off the landing (%s)" % me.global_position)
	_check(world.ashore(Vector3(Worlds.LIGHT.x - 5.6, 0, Worlds.LIGHT.y)) != Vector3.INF, "a boat lets you off at the lighthouse")
	_check(not world.vehicle._fits(Vector3(24, 0, -20), 0.0) and world.vehicle._fits(Vector3(24, 0, -8), 0.0), "a rock stops the boat, open water does not")
	me.global_position = Vector3(Worlds.LIGHT.x, Worlds.DECK + 0.05, Worlds.LIGHT.y + 3.6)
	await wait(0.4)
	look_at_it("lighthouse")
	me.wish = Vector3(1, 0, 1)
	await wait(3.0)
	me.wish = Vector3.ZERO
	_check(me.global_position.y > 15.0 and me.is_on_floor(), "the stairs lead up the lighthouse, and the rail holds (%s)" % me.global_position)
	_check(nearest(landmarks, 3.0) != null, "and the way down is within reach")
	look_at_it("lighthouse")
	await wait(0.6)
	_check(me.global_position.y < 2.0 and me.is_on_floor(), "and back down")
	_check(ball != null and ball.global_position.y > -0.5, "the ball is on the landing, or afloat (%s)" % (ball.global_position if ball else null))
	await _test_door("beach")
	# a ball in the sea comes back; one kicked far away lies in its place again
	ball.global_position = Vector3(3, 2, -14)
	ball.linear_velocity = Vector3.ZERO
	await wait(2.0)
	_check(absf(ball.global_position.y) < 0.35, "the ball floats (%.2f m)" % ball.global_position.y)
	await wait(12.0)
	_check(ball.global_position.z > -12.0, "and drifts back to the beach (z %.1f)" % ball.global_position.z)
	me.global_position = world.at(4, -5, 0.1)
	me.wish = Vector3(0, 0, -1)
	await wait(6.0)
	me.wish = Vector3.ZERO
	_check(me.global_position.z > -9.6, "nobody walks into the deep (z %.1f)" % me.global_position.z)
	me.global_position = Vector3(-9, 1.0, 0.0)
	me.wish = Vector3(0, 0, -1)
	await wait(5.0)
	me.wish = Vector3.ZERO
	_check(me.global_position.z < -6.0 and me.global_position.y > 0.6, "the jetty carries you out over the water (y %.2f, z %.1f)" % [me.global_position.y, me.global_position.z])
	ball.global_position = Vector3(60, 3, 0)
	await wait(1.0)
	_check(ball.global_position.distance_to(ball.get_meta("home")) < 1.0, "a lost ball is put back")
	get_tree().quit(1 if has_meta("failed") else 0)

func _bench() -> void:
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	var vp := get_viewport().get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(vp, true)
	var c := Camera3D.new()
	c.attributes = cam.attributes
	add_child(c)
	if here == "office": c.look_at_from_position(Vector3(-5.4, 2.1, 4.0), Vector3(1.2, 0.8, -1.6))
	else: c.look_at_from_position(VIEWS[here][0][0] + _up(VIEWS[here][0][0]), VIEWS[here][0][1])
	c.fov = 72
	c.make_current()
	# `--off ssao,ssil,ssr,glow,fog,taa,msaa,shadows,people,half`: what a frame costs without them
	var off: PackedStringArray = args[args.find("--off") + 1].split(",") if "--off" in args else PackedStringArray()
	var env: Environment = get_viewport().find_world_3d().environment
	if env:
		if "ssao" in off: env.ssao_enabled = false
		if "ssil" in off: env.ssil_enabled = false
		if "ssr" in off: env.ssr_enabled = false
		if "glow" in off: env.glow_enabled = false
		if "fog" in off: env.volumetric_fog_enabled = false
	if "taa" in off: get_viewport().use_taa = false
	if "msaa" in off: get_viewport().msaa_3d = Viewport.MSAA_DISABLED
	if "half" in off: get_viewport().scaling_3d_scale = 0.5
	for m in ["bilinear", "fsr1", "fsr2", "mfxs", "mfxt"]: if m in off:
		get_viewport().scaling_3d_mode = ["bilinear", "fsr1", "fsr2", "mfxs", "mfxt"].find(m) as Viewport.Scaling3DMode
		get_viewport().scaling_3d_scale = clampf(1440.0 / DisplayServer.window_get_size().y, 0.5, 1.0)
	if "shadows" in off:
		for l in find_children("*", "Light3D", true, false): l.shadow_enabled = false
	if "people" in off:
		for q in people: q.visible = false
	await wait(5.0)
	var t := PackedFloat64Array()
	var gpu := 0.0
	for i in 400:
		var s := Time.get_ticks_usec()
		await get_tree().process_frame
		t.append((Time.get_ticks_usec() - s) / 1000.0)
		gpu += RenderingServer.viewport_get_measured_render_time_gpu(vp)
	t.sort()
	if "--shot" in args: get_viewport().get_texture().get_image().save_jpg(args[args.find("--shot") + 1], 0.92)
	print("people %d  %s  frame median %.1f ms  slowest 1%% %.1f ms  gpu %.1f ms  memory %d MB  video %d MB" % [people.size(), DisplayServer.window_get_size(), t[200], t[396], gpu / 400.0, OS.get_static_memory_usage() / 1048576, RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_VIDEO_MEM_USED) / 1048576])
	get_tree().quit()
