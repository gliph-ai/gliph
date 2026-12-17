extends Node3D
## The quiet office: builds the room, puts people in it and gives you one of them.
## Run with `-- --shots DIR` for pictures, `-- --test` for the self-check, `-- --bench N` for N people.

const W := 12.0
const D := 9.0
const H := 3.1
const CAST := ["Male_Adult_08", "Female_Adult_05", "Male_Adult_04", "Female_Adult_06", "Male_Adult_13", "Business_Female_01", "Male_Adult_15", "Female_Adult_09"]
const NAMES := ["You", "Ada", "Bram", "Cleo", "Dario", "Esi", "Farid", "Gwen"]

const PLACES := {"office": "the office", "garden": "the garden", "beach": "the beach", "camp": "the campfire"}
var here := ""                   # the place we are in
var doors: Array[Node3D] = []
var _came := ""                  # the place we came from
var _going := false
var world: Node3D               # everything that belongs to it
var me: Person
var people: Array[Person] = []
var chairs: Array[Node3D] = []
var loose: Array[RigidBody3D] = []
var ball: RigidBody3D
var yaw := 0.0
var pitch := -0.18
var arm: SpringArm3D
var cam: Camera3D
var hint: Label
var dot: Label                   # where a throw is aimed
var eye := 1.55                  # camera height, follows sitting and standing
var nav: NavigationRegion3D
var walkers := {}
var _mats := {}
var scripted := false            # true while a check moves the player instead of the keyboard
var net: Net                     # null when playing alone
var _said := ""                  # a line that stays in view for a moment
var _said_until := 0
var args := OS.get_cmdline_user_args()

func _ready() -> void:
	if net == null and Net.wanted(): net = Net.new()
	var place: String = args[args.find("--place") + 1] if "--place" in args else "office"
	_enter(place if place in PLACES else "office")
	if net: return
	if "--shots" in args: _shots(args[args.find("--shots") + 1])
	elif "--test" in args: _test()
	elif "--bench" in args: _bench()

func _enter(place: String) -> void:
	build(place)
	if net: return _go_online()
	_people(int(args[args.find("--bench") + 1]) if "--bench" in args else 8 if here == "office" else 5 if "--shots" in args else 1)
	_player()

## Through a door: the place we are in comes down, the other one goes up, and we walk in at its door.
func go(to: String) -> void:
	if _going: return
	_going = true
	var veil := CanvasLayer.new()
	veil.layer = 10
	var dark := ColorRect.new()
	dark.color = Color.BLACK
	dark.set_anchors_preset(Control.PRESET_FULL_RECT)
	veil.add_child(dark)
	var l := Label.new()
	l.text = "To " + PLACES[to]
	l.add_theme_font_size_override("font_size", 24)
	l.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	l.grow_horizontal = Control.GROW_DIRECTION_BOTH
	dark.add_child(l)
	add_child(veil)
	if me.held: me.drop()
	for i in 3: await get_tree().process_frame   # the line above is on the screen before the work starts
	set_process(false)
	set_physics_process(false)
	set_process_unhandled_input(false)
	var old := net
	if old:      # a new one starts clean; the server puts us out of the old place when its line closes
		net = Net.new()
		net.login = old.login
		net.lag = old.lag
		old.free()
	for c in get_children(): if c != veil: c.free()
	for list in [people, loose, chairs, doors]: list.clear()
	walkers.clear()
	me = null
	_came = here
	_enter(to)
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
	if not net:
		set_process(true)
		set_physics_process(true)
		set_process_unhandled_input(true)
	for i in 2: await get_tree().process_frame
	veil.queue_free()
	_going = false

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
		_bake_paths()
	else:
		world = Outdoors.make(place, self)
		add_child(world)
		world.build()

## A door in a wall, or on its own outside. You come out of it on its +z side.
func door(to: String, at: Vector3, turn: float, alone := false) -> void:
	var d := Node3D.new()
	d.position = at
	d.rotation_degrees.y = turn
	d.set_meta("to", to)
	world.add_child(d)
	doors.append(d)
	var oak := mat("oak_veneer_01", 1.2, Color(0.75, 0.62, 0.5))
	var dark := flat(Color(0.06, 0.06, 0.065), 0.4, 0.6)
	for b in [[Vector3(0.94, 2.1, 0.05), Vector3(0, 1.05, 0.025), oak], [Vector3(0.07, 2.17, 0.1), Vector3(-0.505, 1.085, 0.04), dark], [Vector3(0.07, 2.17, 0.1), Vector3(0.505, 1.085, 0.04), dark],
			[Vector3(1.08, 0.07, 0.1), Vector3(0, 2.135, 0.04), dark], [Vector3(0.025, 0.3, 0.025), Vector3(0.38, 1.05, 0.1), dark], [Vector3(0.02, 0.02, 0.06), Vector3(0.38, 1.15, 0.07), dark], [Vector3(0.02, 0.02, 0.06), Vector3(0.38, 0.95, 0.07), dark]]:
		var m := MeshInstance3D.new()
		m.mesh = BoxMesh.new()
		m.mesh.size = b[0]
		m.position = b[1]
		m.material_override = b[2]
		d.add_child(m)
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
	if here == "office" and _came == "": return Transform3D(Basis(Vector3.UP, PI), Vector3(0.2 - 0.9 * (k % 5), 0, 2.6))
	var d := doors[0]
	for x in doors: if x.get_meta("to") == _came: d = x
	var t := d.global_transform.translated_local(Vector3([0.0, 0.8][k % 2], 0, 1.2 + 0.7 * (k / 2 % 4)))
	if world is Outdoors: t.origin.y = world.ground(t.origin.x, t.origin.z) + 0.05
	return t

## Alone until someone else comes in. What you touch and where you go, they see.
func _go_online() -> void:
	set_process(false)
	set_physics_process(false)
	set_process_unhandled_input(false)
	net.room = self
	var ui := CanvasLayer.new()
	var l := Label.new()
	l.text = "Connecting to the room"
	l.add_theme_font_size_override("font_size", 24)
	l.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	l.grow_horizontal = Control.GROW_DIRECTION_BOTH
	ui.add_child(l)
	add_child(ui)
	net.add("ball", ball)
	for i in range(1, loose.size()): net.add("vase_%d" % i, loose[i])
	for i in chairs.size(): net.add("chair_%d" % i, chairs[i])
	net.entered.connect(func():
		ui.queue_free()
		var at := _start(net.crowd)
		me = person(CAST[net._look], "", at.origin, rad_to_deg(at.basis.get_euler().y))
		me.took.connect(net.claim.bind(true))
		me.let_go.connect(net.claim.bind(false))
		me.sat.connect(net.claim.bind(true))
		me.stood.connect(net.claim.bind(false))
		_player()
		set_process(true)
		set_physics_process(true)
		set_process_unhandled_input(true))
	add_child(net)

func say_hint(t: String) -> void:
	_said = t
	_said_until = Time.get_ticks_msec() + 2000

# ---------------------------------------------------------------- the room

func _light() -> void:
	var env := Environment.new()
	env.background_energy_multiplier = 1.6
	env.background_mode = Environment.BG_SKY
	env.sky = Sky.new()
	var view := ShaderMaterial.new()
	view.shader = Shader.new()
	# the photo was taken at street level; looking a little higher in it puts the office some floors up
	view.shader.code = """shader_type sky;
uniform sampler2D photo : source_color, filter_linear, repeat_enable;
void sky() {
	vec3 d = normalize(EYEDIR + vec3(0.0, 0.2, 0.0));
	COLOR = texture(photo, vec2(atan(d.x, -d.z) / TAU, acos(d.y) / PI)).rgb;
}"""
	view.set_shader_parameter("photo", load("res://mat/view.hdr"))
	env.sky.sky_material = view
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
	var probe := ReflectionProbe.new()
	probe.size = Vector3(W, H, D)
	probe.position = Vector3(0, H / 2, 0)
	probe.origin_offset = Vector3(0, 0.1, 0)
	probe.intensity = 0.6
	probe.interior = true
	probe.box_projection = true
	probe.ambient_mode = ReflectionProbe.AMBIENT_ENVIRONMENT
	world.add_child(probe)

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
	prop("potted_plant_01", Vector3(5.4, 0, -3.8))
	prop("potted_plant_02", Vector3(0.9, 0, 4.0))
	prop("potted_plant_04", Vector3(-3.4, bounds_top("modern_wooden_cabinet"), 4.15), 0, 1.0, false)
	prop("wall_clock", Vector3(0.9, 2.2, D / 2 - 0.02), 180, 1.0, false)
	prop("hanging_picture_frame_01", Vector3(3.3, 1.75, D / 2 - 0.02), 180, 1.0, false)
	_board()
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
	b.set_meta("home", at)
	b.contact_monitor = true
	b.max_contacts_reported = 2
	b.body_entered.connect(func(o):
		var v := b.linear_velocity
		if v.length() > 0.5: Sound.play(b, "bounce", minf(0.0, -22.0 + v.length() * 3.0))
		# what our ball knocks over is ours too; it was frozen until now, so it gets its push here
		if net and o is RigidBody3D and net.mine(b) and v.length() > 0.5: net.touch(o, (o.global_position - b.global_position).normalized() * v.length() * b.mass / (b.mass + o.mass)))
	b.position = at
	world.add_child(b)
	loose.append(b)
	return b

func _board() -> void:
	var v := SubViewport.new()
	v.size = Vector2i(1500, 750)
	v.render_target_update_mode = SubViewport.UPDATE_ONCE
	world.add_child(v)
	var bg := ColorRect.new()
	bg.color = Color(0.97, 0.97, 0.95)
	bg.size = v.size
	v.add_child(bg)
	var cols := {"To do": ["Plan the launch", "Order new chairs"], "Doing": ["Fix the sign-in page", "Write the guide"], "Done": ["New logo", "Friday demo"]}
	var x := 50
	for c in cols:
		var t := Label.new()
		t.text = c
		t.position = Vector2(x, 30)
		t.add_theme_font_size_override("font_size", 54)
		t.add_theme_color_override("font_color", Color(0.12, 0.14, 0.16))
		v.add_child(t)
		var y := 130
		for i in cols[c]:
			var card := ColorRect.new()
			card.color = {"To do": Color(1, 0.86, 0.42), "Doing": Color(0.56, 0.82, 0.95), "Done": Color(0.66, 0.88, 0.6)}[c]
			card.position = Vector2(x, y)
			card.size = Vector2(430, 220)
			v.add_child(card)
			var l := Label.new()
			l.text = i
			l.autowrap_mode = TextServer.AUTOWRAP_WORD
			l.position = Vector2(26, 26)
			l.size = Vector2(380, 180)
			l.add_theme_font_size_override("font_size", 44)
			l.add_theme_color_override("font_color", Color(0.12, 0.12, 0.12))
			card.add_child(l)
			y += 260
		x += 485
	var m := StandardMaterial3D.new()
	m.albedo_texture = v.get_texture()
	m.roughness = 0.25
	var q := MeshInstance3D.new()
	q.mesh = QuadMesh.new()
	q.mesh.size = Vector2(2.8, 1.4)
	q.material_override = m
	q.position = Vector3(W / 2 - 0.045, 1.6, -0.9)
	q.rotation_degrees.y = -90
	world.add_child(q)
	box(Vector3(0.04, 1.48, 2.88), Vector3(W / 2 - 0.022, 1.6, -0.9), flat(Color(0.7, 0.71, 0.72), 0.3, 0.8), false)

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
		for i in range(1, n):
			var seat: int = order[i - 1] if i <= 8 and chairs.size() > 4 else i - 1
			var a := i * 2.4
			var p := person(CAST[i % CAST.size()], NAMES[i % 8], world.at(sin(a) * 5.0, 3.0 + cos(a) * 3.0, 0.05), rad_to_deg(a))
			if seat < chairs.size(): p.sit_now(chairs[seat])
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
	var ui := CanvasLayer.new()
	add_child(ui)
	hint = Label.new()
	hint.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM)
	hint.grow_horizontal = Control.GROW_DIRECTION_BOTH
	hint.position.y -= 60
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.add_theme_font_size_override("font_size", 20)
	hint.add_theme_constant_override("outline_size", 8)
	hint.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.55))
	ui.add_child(hint)
	dot = Label.new()
	dot.text = "•"
	dot.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	dot.grow_horizontal = Control.GROW_DIRECTION_BOTH
	dot.grow_vertical = Control.GROW_DIRECTION_BOTH
	dot.add_theme_font_size_override("font_size", 28)
	dot.add_theme_constant_override("outline_size", 6)
	dot.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.5))
	ui.add_child(dot)

func _unhandled_input(e: InputEvent) -> void:
	if e is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		yaw -= e.relative.x * 0.0028
		pitch = clampf(pitch - e.relative.y * 0.0028, -1.1, 0.7)
	elif e is InputEventMouseButton and e.pressed:
		if e.button_index == MOUSE_BUTTON_LEFT:
			if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED: Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
			elif me.held: me.throw_held(aim())
		elif e.button_index == MOUSE_BUTTON_WHEEL_UP: arm.spring_length = maxf(0.9, arm.spring_length - 0.25)
		elif e.button_index == MOUSE_BUTTON_WHEEL_DOWN: arm.spring_length = minf(4.5, arm.spring_length + 0.25)
	elif e is InputEventKey and e.pressed and not e.echo:
		if e.physical_keycode == KEY_ESCAPE:
			if me.state == "seated": me.stand()
			else: Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		elif me.state == "seated" and me.seat.has_meta("desk"): me.typing_until = Time.get_ticks_msec() / 1000.0 + 0.8
		else:
			match e.physical_keycode:
				KEY_E: use()
				KEY_Q: me.drop()
				KEY_1: me.gesture("wave_01")
				KEY_2: me.gesture("cheer_01")
				KEY_3: me.gesture("dancing_cool")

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
	for n in loose: if not n.has_meta("holder"): free.append(n)
	for n in chairs: if not n.has_meta("user"): free.append(n)
	free.append_array(doors)
	return nearest(free, 1.7)

func use() -> void:
	if me.state == "seated": me.stand()
	elif me.held and nearest(doors, 1.7): go(nearest(doors, 1.7).get_meta("to"))
	elif me.held: me.drop()
	else:
		var t := target()
		if t is RigidBody3D: me.grab(t)
		elif t in doors: go(t.get_meta("to"))
		elif t: me.sit(t)

func _physics_process(delta: float) -> void:
	if not scripted:
		var v := Vector3.ZERO
		if me.state in ["stand", "gesture"]:
			v = Vector3(float(Input.is_physical_key_pressed(KEY_D)) - float(Input.is_physical_key_pressed(KEY_A)), 0, float(Input.is_physical_key_pressed(KEY_S)) - float(Input.is_physical_key_pressed(KEY_W)))
		me.wish = Basis(Vector3.UP, yaw) * v
		me.running = Input.is_physical_key_pressed(KEY_SHIFT)
	# a ball on a floor slows down and stops; the engine would let it roll for ever
	if not ball.freeze and not ball.sleeping and ball.get_contact_count() > 0 and ball.linear_velocity.length() < 0.5:
		ball.linear_velocity *= 1.0 - 1.5 * delta
		ball.angular_velocity *= 1.0 - 1.5 * delta
		if ball.linear_velocity.length() < 0.08: ball.sleeping = true
	for b in loose:   # anything that still gets out of the room comes back
		if not b.has_meta("holder") and (b.global_position.y < -8.0 or world is Outdoors and world.lost(b.global_position)):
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
	dot.visible = me.held != null
	arm.global_position = at + Vector3.UP * eye + Basis(Vector3.UP, yaw) * Vector3(0.35, 0, 0)
	arm.global_rotation = Vector3(pitch, yaw, 0)
	# people look at whoever is near, and at a ball in the air
	for p in people:
		var target := Vector3.INF
		if p.always_typing: pass
		elif ball.linear_velocity.length() > 2.5 and not ball.has_meta("holder"): target = ball.global_position
		elif p != me and p.global_position.distance_to(me.global_position) < 2.5: target = me.global_position + Vector3.UP * 1.6
		if target != Vector3.INF and (p.global_basis.z).dot((target - p.global_position).normalized()) < -0.1: target = Vector3.INF
		p.hands.look = target
	if net and net.you == "": hint.text = "Connection lost. Trying again."
	elif Time.get_ticks_msec() < _said_until: hint.text = _said
	elif me.state == "seated" and me.seat.has_meta("desk"): hint.text = "Type on your keyboard    Esc  stand up"
	elif me.state == "seated": hint.text = "E  stand up"
	elif me.held and nearest(doors, 1.7): hint.text = "Click  throw    E  go to " + PLACES[nearest(doors, 1.7).get_meta("to")]
	elif me.held: hint.text = "Click  throw    E  put down"
	elif me.state == "stand" and target() in doors: hint.text = "E  go to " + PLACES[target().get_meta("to")]
	elif me.state == "stand" and target(): hint.text = "E  pick up" if target() is RigidBody3D else "E  sit down"
	elif Input.mouse_mode != Input.MOUSE_MODE_CAPTURED: hint.text = "Click to play    WASD  walk    Shift  run    1 2 3  wave, cheer, dance"
	else: hint.text = ""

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
	hint.visible = false
	dot.visible = false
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
	"camp": [[Vector3(-3.5, 1.9, 7.5), Vector3(0.8, 1.0, -1.5), 62.0], [Vector3(1.8, 1.25, 3.4), Vector3(-0.6, 0.7, -1), 50.0], [Vector3(2.6, 1.6, 13.5), Vector3(-0.2, 1.4, 2), 60.0], [Vector3(-1.5, 1.5, 3.8), Vector3(5.5, 5.0, -10), 70.0]]}

func _shots_outside(dir: String) -> void:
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
		c.look_at_from_position(v[0] + Vector3.UP * world.ground(v[0].x, v[0].z), v[1] + Vector3.UP * world.ground(v[1].x, v[1].z))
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
	if not world is Outdoors: return
	await wait(1.0)
	var a := me.global_position
	_check(absf(a.y - world.ground(a.x, a.z)) < 0.15, "we stand on the ground (%.2f m off)" % (a.y - world.ground(a.x, a.z)))
	me.wish = me.global_basis.z
	await wait(2.0)
	me.wish = Vector3.ZERO
	_check(a.distance_to(me.global_position) > 2.0 and absf(me.global_position.y - world.ground(me.global_position.x, me.global_position.z)) < 0.2, "and walk over it (%.1f m)" % a.distance_to(me.global_position))
	var bad := []
	for c in chairs:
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
	_check(bad.is_empty(), "all %d seats are for sitting in %s" % [chairs.size(), bad])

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
	for to in ["garden", "camp", "garden", "office", "beach"]: await _test_door(to)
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
	else: c.look_at_from_position(VIEWS[here][0][0] + Vector3.UP * world.ground(VIEWS[here][0][0].x, VIEWS[here][0][0].z), VIEWS[here][0][1])
	c.fov = 72
	c.make_current()
	await wait(5.0)
	var t := PackedFloat64Array()
	var gpu := 0.0
	for i in 400:
		var s := Time.get_ticks_usec()
		await get_tree().process_frame
		t.append((Time.get_ticks_usec() - s) / 1000.0)
		gpu += RenderingServer.viewport_get_measured_render_time_gpu(vp)
	t.sort()
	print("people %d  %s  frame median %.1f ms  slowest 1%% %.1f ms  gpu %.1f ms  memory %d MB  video %d MB" % [people.size(), DisplayServer.window_get_size(), t[200], t[396], gpu / 400.0, OS.get_static_memory_usage() / 1048576, RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_VIDEO_MEM_USED) / 1048576])
	get_tree().quit()
