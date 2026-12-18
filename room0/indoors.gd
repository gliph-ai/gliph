class_name Indoors extends Outdoors
## The kitchen and the lounge. Flat floors, walls with openings, and the same city outside as the office.

const TALL := 2.9
var half := Vector2()            # of the floor

func build() -> void:
	_rng.seed = 6
	match kind:
		"kitchen": _kitchen()
		"lounge": _lounge()

func ground(_x: float, _z: float) -> float:
	return 0.0

func lost(p: Vector3) -> bool:
	return absf(p.x) > half.x + 0.3 or absf(p.z) > half.y + 0.3 or p.y < -0.5

# ---------------------------------------------------------------- walls and light

## A wall from `a` to `b`, seen from its left side. `holes` are [from, to, bottom, top] along it.
func _wall(a: Vector2, b: Vector2, m: Material, holes := []) -> void:
	var long := a.distance_to(b)
	var turn := atan2(-(b.y - a.y), b.x - a.x)
	var part := func(from: float, to: float, low: float, high: float):
		if to - from < 0.01 or high - low < 0.01: return
		var along := (b - a).normalized()
		var mid := a + along * (from + to) / 2.0 + Vector2(along.y, -along.x) * 0.1
		var w: MeshInstance3D = room.box(Vector3(to - from, high - low, 0.2), Vector3(mid.x, (low + high) / 2.0, mid.y), m)
		w.rotation.y = turn
	var x := -0.2
	for h in holes:
		part.call(x, h[0], 0.0, TALL)
		part.call(h[0], h[1], 0.0, h[2])
		part.call(h[0], h[1], h[3], TALL)
		x = h[1]
	part.call(x, long + 0.2, 0.0, TALL)

## Window frame, glass that stops a ball, and the light that comes in. In a wall at -z.
func _window(x0: float, x1: float, y0: float, y1: float, light: Color, power: float) -> void:
	var frame: Material = room.flat(Color(0.06, 0.065, 0.07), 0.4, 0.6)
	var z := -half.y - 0.1
	var n := int(roundf((x1 - x0) / 1.2))
	for i in n + 1: room.box(Vector3(0.05, y1 - y0, 0.07), Vector3(lerpf(x0 + 0.025, x1 - 0.025, float(i) / n), (y0 + y1) / 2.0, z), frame, false)
	for y in [y0 + 0.025, y1 - 0.025]: room.box(Vector3(x1 - x0, 0.05, 0.07), Vector3((x0 + x1) / 2.0, y, z), frame, false)
	room.box(Vector3(x1 - x0 + 0.1, 0.03, 0.24), Vector3((x0 + x1) / 2.0, y0 - 0.01, -half.y - 0.06), room.flat(Color(0.88, 0.87, 0.84), 0.4), false)
	room._solid(self, Vector3(x1 - x0, y1 - y0, 0.1), Vector3((x0 + x1) / 2.0, (y0 + y1) / 2.0, z))
	var w := AreaLight3D.new()
	w.area_size = Vector2(x1 - x0, y1 - y0)
	w.area_range = 9.0
	w.light_energy = power
	w.light_specular = 0.4
	w.light_color = light
	w.shadow_enabled = true
	w.position = Vector3((x0 + x1) / 2.0, (y0 + y1) / 2.0, -half.y + 0.04)
	w.rotation_degrees.y = 180
	add_child(w)

func _air(outside: float, tint: Color, ambient: Color, much: float) -> void:
	env = Environment.new()
	env.background_mode = Environment.BG_SKY
	env.background_energy_multiplier = outside
	env.sky = room.city(tint)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = ambient
	env.ambient_light_energy = much
	env.tonemap_mode = Environment.TONE_MAPPER_AGX
	env.ssao_enabled = true
	env.ssao_radius = 0.6
	env.ssao_intensity = 1.6
	env.ssil_enabled = true
	env.ssr_enabled = true
	env.glow_enabled = true
	env.glow_intensity = 0.3
	env.glow_hdr_threshold = 1.4
	env.adjustment_enabled = true
	env.adjustment_contrast = 1.06
	env.adjustment_saturation = 1.05
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)
	var probe := ReflectionProbe.new()
	probe.size = Vector3(half.x * 2.0, TALL, half.y * 2.0)
	probe.position = Vector3(0, TALL / 2.0, 0)
	probe.intensity = 0.7
	probe.interior = true
	probe.box_projection = true
	add_child(probe)

func _lamp(p: Vector3, c: Color, power: float, far: float, angle := 68.0, shadow := true) -> SpotLight3D:
	var l := SpotLight3D.new()
	l.position = p
	l.rotation_degrees.x = -90
	l.spot_angle = angle
	l.spot_range = far
	l.light_energy = power
	l.light_size = 0.2
	l.light_color = c
	l.light_specular = 0.3
	l.shadow_enabled = shadow
	add_child(l)
	return l

func _bulb(p: Vector3, c: Color, power: float, far: float, shadow := false) -> OmniLight3D:
	var l := OmniLight3D.new()
	l.position = p
	l.light_color = c
	l.light_energy = power
	l.omni_range = far
	l.light_size = 0.1
	l.shadow_enabled = shadow
	add_child(l)
	return l

## Painted plaster: an even colour with only the grain of the wall in it.
func _paint(c: Color) -> StandardMaterial3D:
	var m: StandardMaterial3D = room.mat("white_plaster_02", 2.5, c).duplicate()
	m.albedo_texture = null
	m.roughness_texture = null
	m.ao_enabled = false
	m.roughness = 0.85
	m.normal_scale = 0.5
	return m

## Floor, ceiling and skirting.
func _shell(floor_: Material, ceiling: Material, skirting: Material) -> void:
	room.box(Vector3(half.x * 2.0 + 0.4, 0.2, half.y * 2.0 + 0.4), Vector3(0, -0.1, 0), floor_)
	room.box(Vector3(half.x * 2.0 + 0.4, 0.2, half.y * 2.0 + 0.4), Vector3(0, TALL + 0.1, 0), ceiling)
	for s in [-1.0, 1.0]:
		room.box(Vector3(half.x * 2.0, 0.1, 0.016), Vector3(0, 0.05, s * (half.y - 0.008)), skirting, false)
		room.box(Vector3(0.016, 0.1, half.y * 2.0), Vector3(s * (half.x - 0.008), 0.05, 0), skirting, false)

## Puts one part of a model with several parts where we want it, standing on `p`.
func _one(model: Node3D, part: String, p: Vector3, turn := 0.0) -> void:
	var src: MeshInstance3D = model.find_child("*" + part + "*", true, false)
	if src == null: return push_error("no %s in %s" % [part, model.name])
	var b := src.mesh.get_aabb()
	var m := MeshInstance3D.new()
	m.mesh = src.mesh
	m.transform = Transform3D(Basis(Vector3.UP, deg_to_rad(turn)), p).translated_local(-(b.get_center() - Vector3.UP * b.size.y / 2.0))
	add_child(m)

# ---------------------------------------------------------------- the kitchen

## One cupboard with a door or drawers, its front at +z. `at` is the middle of its floor.
func _cupboard(at_: Vector3, wide: float, tall: float, deep: float, drawers: int, body: Material, front: Material, steel: Material, turn := 0.0) -> void:
	var n := Node3D.new()
	n.position = at_
	n.rotation_degrees.y = turn
	add_child(n)
	var add := func(size: Vector3, p: Vector3, m: Material):
		var mi := MeshInstance3D.new()
		mi.mesh = BoxMesh.new()
		mi.mesh.size = size
		mi.position = p
		mi.material_override = m
		n.add_child(mi)
	var foot := 0.1 if at_.y < 0.5 else 0.0
	add.call(Vector3(wide, tall - foot, deep - 0.022), Vector3(0, foot + (tall - foot) / 2.0, -0.011), body)
	if foot > 0.0: add.call(Vector3(wide, foot, deep - 0.08), Vector3(0, foot / 2.0, -0.04), steel)
	var rows := maxi(1, drawers)
	var h := (tall - foot) / rows
	var cols := 2 if drawers == 0 and wide > 0.7 else 1
	for r in rows: for c in cols:
		var w := wide / cols
		var x := -wide / 2.0 + w * (c + 0.5)
		var y := foot + h * (r + 0.5)
		add.call(Vector3(w - 0.006, h - 0.006, 0.02), Vector3(x, y, deep / 2.0 - 0.01), front)
		if drawers > 0: add.call(Vector3(w * 0.45, 0.012, 0.022), Vector3(x, y + h / 2.0 - 0.045, deep / 2.0 + 0.012), steel)
		else:
			var side := 1.0 if cols == 2 and c == 0 else -1.0
			add.call(Vector3(0.012, 0.16, 0.022), Vector3(x + side * (w / 2.0 - 0.045), y + (h / 2.0 - 0.15) * (1.0 if foot > 0.0 else -1.0), deep / 2.0 + 0.012), steel)

func _kitchen() -> void:
	half = Vector2(4.2, 3.3)
	_edge = 6.0
	room.ball = room.thing("football", "football_inflated", Vector3(2.4, 0, 1.9), 0.111, 0.43)
	_air(1.5, Color.WHITE, Color(1.0, 0.95, 0.88), 0.42)
	env.tonemap_exposure = 1.15
	var wall := _paint(Color(0.86, 0.82, 0.74))
	var green := _paint(Color(0.36, 0.46, 0.38))
	var tiles: Material = room.mat("long_white_tiles", 1.1, Color(1.0, 0.99, 0.95), 0.6)
	var steel: Material = room.flat(Color(0.62, 0.63, 0.65), 0.28, 0.95)
	var dark: Material = room.flat(Color(0.045, 0.047, 0.05), 0.35, 0.5)
	var oak: Material = room.mat("oak_veneer_01", 1.3, Color(0.92, 0.76, 0.58), 0.8)
	var front: Material = room.flat(Color(0.13, 0.22, 0.2), 0.42)
	var stone: StandardMaterial3D = room.mat("grey_plaster", 3.0, Color(0.16, 0.165, 0.175)).duplicate()
	stone.roughness = 0.3
	stone.roughness_texture = null
	stone.normal_scale = 0.12
	_shell(room.mat("floor_tiles_06", 2.4, Color(0.98, 0.94, 0.86), 0.65), _paint(Color(0.9, 0.89, 0.86)), room.flat(Color(0.9, 0.88, 0.84), 0.5))
	var hx := half.x
	var hz := half.y
	_wall(Vector2(-hx, -hz), Vector2(hx, -hz), wall, [[2.3, 5.2, 1.12, 2.3]])
	_wall(Vector2(hx, -hz), Vector2(hx, hz), wall)
	_wall(Vector2(hx, hz), Vector2(-hx, hz), green)
	_wall(Vector2(-hx, hz), Vector2(-hx, -hz), wall)
	_window(-1.9, 1.0, 1.12, 2.3, Color(0.88, 0.94, 1.0), 2.6)
	sun = DirectionalLight3D.new()
	sun.light_color = Color(1.0, 0.9, 0.74)
	sun.light_energy = 2.6
	sun.light_angular_distance = 0.6
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 20.0
	sun.rotation_degrees = Vector3(-30, 152, 0)
	add_child(sun)
	# the row under the window: cupboards, stove, sink, dishwasher, and the fridge at the end
	var z := -hz + 0.31
	var x := -hx
	for c in [[0.6, 4], [0.62, -1], [0.9, 0], [1.2, 0], [0.6, 3], [0.6, 4], [0.9, 0]]:
		var mid: float = x + c[0] / 2.0
		if c[1] >= 0:
			_cupboard(Vector3(mid, 0, z), c[0], 0.87, 0.6, c[1], front, front, steel)
			room.box(Vector3(c[0], 0.035, 0.64), Vector3(mid, 0.8875, z + 0.01), stone, false)
		else: _stove(Vector3(mid, 0, z), dark, steel)
		x += c[0]
	room._solid(self, Vector3(x + hx, 0.9, 0.62), Vector3((x - hx) / 2.0, 0.45, z))
	_fridge(Vector3(x + 0.45, 0, z + 0.04), steel, dark)
	var r := x + 0.92       # and on behind the fridge, to the corner
	for c in [[0.6, 4], [hx - r - 0.6, 0]]:
		_cupboard(Vector3(r + c[0] / 2.0, 0, z), c[0], 0.87, 0.6, c[1], front, front, steel)
		r += c[0]
	r = x + 0.92
	room.box(Vector3(hx - r, 0.035, 0.64), Vector3((r + hx) / 2.0, 0.8875, z + 0.01), stone, false)
	room._solid(self, Vector3(hx - r, 0.9, 0.62), Vector3((r + hx) / 2.0, 0.45, z))
	for b in [[Vector3(2.3, 1.48, 0.012), Vector3(-hx + 1.15, 1.645, -hz + 0.006)], [Vector3(2.9, 0.22, 0.012), Vector3(-0.45, 1.0, -hz + 0.006)], [Vector3(hx - 1.0, 0.62, 0.012), Vector3((hx + 1.0) / 2.0, 1.21, -hz + 0.006)]]:
		room.box(b[0], b[1], tiles, false)
	# the sink, below the window
	var sx := -hx + 0.6 + 0.62 + 0.9 + 0.6
	room.box(Vector3(0.62, 0.012, 0.42), Vector3(sx, 0.906, z), steel, false)
	room.box(Vector3(0.54, 0.006, 0.34), Vector3(sx, 0.913, z), room.flat(Color(0.16, 0.165, 0.17), 0.35, 0.9), false)
	var tap := [Vector3(0, 0.9, -0.24), Vector3(0, 1.2, -0.24)]
	for i in range(1, 9): tap.append(Vector3(0, 1.2 + 0.09 * sin(i * PI / 8.0), -0.15 - 0.09 * cos(i * PI / 8.0)))
	tap.append(Vector3(0, 1.16, -0.06))
	for i in tap.size() - 1: _pole(tap[i] + Vector3(sx, 0, z), tap[i + 1] + Vector3(sx, 0, z), 0.013, steel)
	# above: cupboards on both sides of the window, a hood over the stove, light below
	_cupboard(Vector3(-hx + 0.3, 1.5, -hz + 0.175), 0.6, 0.9, 0.35, 0, oak, oak, steel)
	_hood(Vector3(-hx + 0.91, 0, -hz), steel)
	_cupboard(Vector3(-hx + 1.22 + 0.45, 1.5, -hz + 0.175), 0.88, 0.9, 0.35, 0, oak, oak, steel)
	for i in 2: _cupboard(Vector3(lerpf(r, hx, 0.25 + i * 0.5), 1.5, -hz + 0.175), (hx - r) / 2.0, 0.9, 0.35, 0, oak, oak, steel)
	for p in [[-hx + 0.3, 0.5], [-hx + 1.67, 0.8], [(r + hx) / 2.0, 1.9]]:
		room.box(Vector3(p[1], 0.012, 0.03), Vector3(p[0], 1.492, -hz + 0.28), room.flat(Color(1.0, 0.82, 0.58), 0.4, 0.0, 4.0), false)
		_lamp(Vector3(p[0], 1.47, -hz + 0.3), Color(1.0, 0.82, 0.6), 0.55, 1.6, 75.0, false)
	# what is on it
	var top := 0.905
	room.prop("brass_pot_01", Vector3(-hx + 0.78, 0.92, z - 0.12), 30.0, 1.0, false)
	room.prop("wooden_cutting_board", Vector3(0.75, top, z + 0.02), 12.0, 1.0, false)
	room.prop("croissant", Vector3(0.7, top + 0.03, z), 40.0, 1.0, false)
	room.prop("croissant", Vector3(0.87, top + 0.03, z + 0.05), 130.0, 0.95, false)
	room.prop("vintage_electric_kettle", Vector3(2.6, top, z - 0.04), -60.0, 1.0, false)
	room.prop("jug_01", Vector3(2.95, top, z - 0.1), 20.0, 1.0, false)
	room.prop("potted_plant_04", Vector3(-1.4, top, -hz + 0.16), 0.0, 1.0, false)
	for i in 3: _cup(Vector3(2.15 + i * 0.12, top, z - 0.1 + 0.04 * (i % 2)), Color(0.85, 0.83, 0.78) if i % 2 else Color(0.3, 0.45, 0.42))
	# the table, its chairs, and the lamp over it
	var t := Vector3(0.15, 0, 0.75)
	room.prop("round_wooden_table_01", t).scale = Vector3(0.92, 0.75, 0.92)      # it was made as a standing table
	for a in [35.0, 125.0, 215.0, 305.0]:
		var out := Basis(Vector3.UP, deg_to_rad(a)) * Vector3(0, 0, 1.02)
		room.prop("dining_chair_02", t + out, a + 180.0)
		room._seat(t + out + Basis(Vector3.UP, deg_to_rad(a)) * Vector3(0, 0, -0.06), a + 180.0)
	var up: float = room.bounds_top("round_wooden_table_01") * 0.75
	room.prop("wooden_bowl_01", t + Vector3.UP * up, 0.0, 0.8, false)
	for i in 4: room.prop("food_apple_01", t + Vector3(sin(i * 1.7) * 0.07, up + 0.05 + 0.02 * (i % 2), cos(i * 1.7) * 0.06), i * 80.0, 1.0, false)
	for i in 2: _cup(t + Vector3([-0.38, 0.35][i], up, [0.2, -0.22][i]), Color(0.85, 0.83, 0.78))
	var shade: Node3D = room.prop("modern_ceiling_lamp_01", Vector3(t.x, 0, t.z), 0.0, 1.0, false)
	shade.position.y = TALL - room.bounds(shade).end.y
	var low: float = shade.position.y + room.bounds(shade).position.y
	_lamp(Vector3(t.x, low - 0.02, t.z), Color(1.0, 0.8, 0.56), 2.6, 3.4, 72.0)
	_bulb(Vector3(t.x, low - 0.12, t.z), Color(1.0, 0.8, 0.56), 0.5, 4.5)
	# along the back wall: a shelf of stores, a low cupboard, pictures
	room.prop("steel_frame_shelves_03", Vector3(-2.6, 0, hz - 0.38), 180.0)
	_stores(Vector3(-2.6, 0, hz - 0.38))
	for i in 3: _cupboard(Vector3(1.2 + i * 0.8, 0, hz - 0.21), 0.8, 0.8, 0.4, 0, oak, oak, steel, 180.0)
	room.box(Vector3(2.46, 0.03, 0.44), Vector3(2.0, 0.815, hz - 0.22), oak)
	room._solid(self, Vector3(2.4, 0.8, 0.42), Vector3(2.0, 0.4, hz - 0.21))
	room.prop("bananas", Vector3(1.5, 0.83, hz - 0.22), 200.0, 1.0, false)
	room.prop("potted_plant_02", Vector3(3.0, 0.83, hz - 0.23), 0.0, 0.55, false)
	room.prop("wall_clock", Vector3(0.1, 1.95, hz - 0.02), 180, 1.0, false)
	room.prop("hanging_picture_frame_01", Vector3(2.1, 1.6, hz - 0.02), 180, 1.0, false)
	room.door("office", Vector3(-hx, 0, 1.15), 90.0)
	room.door("dunes", Vector3(hx, 0, 1.15), -90.0)
	Sound.loop(self, "hum", -36.0, 3.0).position = Vector3(x + 0.45, 1, z)
	_bulb(Vector3(-2.4, 2.5, 0.6), Color(1.0, 0.84, 0.62), 0.5, 5.0)
	_bulb(Vector3(2.8, 2.5, 0.9), Color(1.0, 0.84, 0.62), 0.5, 5.0)

func _cup(p: Vector3, c: Color) -> void:
	var m: StandardMaterial3D = room.flat(c, 0.25)
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	var mi := MeshInstance3D.new()
	mi.mesh = CylinderMesh.new()
	mi.mesh.top_radius = 0.041
	mi.mesh.bottom_radius = 0.034
	mi.mesh.height = 0.085
	mi.mesh.cap_top = false
	mi.material_override = m
	mi.position = p + Vector3.UP * 0.0425
	add_child(mi)
	var tea := MeshInstance3D.new()
	tea.mesh = CylinderMesh.new()
	tea.mesh.top_radius = 0.038
	tea.mesh.bottom_radius = 0.038
	tea.mesh.height = 0.004
	tea.material_override = room.flat(Color(0.1, 0.045, 0.02), 0.15)
	tea.position = p + Vector3.UP * 0.068
	add_child(tea)
	var ear := MeshInstance3D.new()
	ear.mesh = TorusMesh.new()
	ear.mesh.inner_radius = 0.018
	ear.mesh.outer_radius = 0.028
	ear.material_override = m
	ear.position = p + Vector3(0.045, 0.045, 0)
	ear.rotation.x = PI / 2
	add_child(ear)

func _stove(at_: Vector3, dark: Material, steel: Material) -> void:
	var glass: Material = room.flat(Color(0.012, 0.012, 0.014), 0.08)
	room.box(Vector3(0.6, 0.9, 0.58), at_ + Vector3(0, 0.45, -0.01), dark, false)
	room.box(Vector3(0.6, 0.012, 0.6), at_ + Vector3(0, 0.908, 0), glass, false)
	room.box(Vector3(0.58, 0.46, 0.02), at_ + Vector3(0, 0.45, 0.29), glass, false)
	room.box(Vector3(0.58, 0.12, 0.02), at_ + Vector3(0, 0.79, 0.29), steel, false)
	room.box(Vector3(0.58, 0.16, 0.02), at_ + Vector3(0, 0.13, 0.29), steel, false)
	_pole(at_ + Vector3(-0.23, 0.66, 0.335), at_ + Vector3(0.23, 0.66, 0.335), 0.011, steel)
	for i in 5: _pole(at_ + Vector3(-0.2 + i * 0.1, 0.79, 0.29), at_ + Vector3(-0.2 + i * 0.1, 0.79, 0.325), 0.018, dark)
	for p in [[-0.14, -0.12, 0.09], [0.14, -0.12, 0.075], [-0.14, 0.13, 0.075], [0.14, 0.13, 0.09]]:
		var r := MeshInstance3D.new()
		r.mesh = TorusMesh.new()
		r.mesh.inner_radius = p[2] - 0.004
		r.mesh.outer_radius = p[2]
		r.scale.y = 0.1
		r.material_override = room.flat(Color(0.3, 0.3, 0.32), 0.4)
		r.position = at_ + Vector3(p[0], 0.915, p[1])
		add_child(r)
	var warm := _bulb(at_ + Vector3(0, 0.5, 0.36), Color(1.0, 0.55, 0.2), 0.15, 0.8)
	warm.light_specular = 0.0

func _hood(at_: Vector3, steel: Material) -> void:
	room.box(Vector3(0.6, 0.07, 0.48), at_ + Vector3(0, 1.62, 0.25), steel, false)
	room.box(Vector3(0.26, TALL - 1.65, 0.26), at_ + Vector3(0, (TALL + 1.65) / 2.0, 0.14), steel, false)
	room.box(Vector3(0.4, 0.008, 0.06), at_ + Vector3(0, 1.583, 0.3), room.flat(Color(1.0, 0.85, 0.65), 0.4, 0.0, 4.0), false)
	_lamp(at_ + Vector3(0, 1.56, 0.3), Color(1.0, 0.85, 0.65), 1.2, 1.4, 60.0, false)

func _fridge(at_: Vector3, steel: Material, dark: Material) -> void:
	var skin: StandardMaterial3D = room.flat(Color(0.72, 0.73, 0.75), 0.32, 0.9)
	room.box(Vector3(0.88, 1.98, 0.62), at_ + Vector3(0, 1.0, -0.03), dark)
	for s in [-1.0, 1.0]:
		var d := MeshInstance3D.new()
		d.mesh = _round_box(Vector3(0.436, 1.22, 0.07), 0.018)
		d.material_override = skin
		d.position = at_ + Vector3(s * 0.22, 1.36, 0.315)
		add_child(d)
		_pole(at_ + Vector3(s * 0.045, 0.95, 0.395), at_ + Vector3(s * 0.045, 1.75, 0.395), 0.011, steel)
		for y in [0.97, 1.73]: _pole(at_ + Vector3(s * 0.045, y, 0.34), at_ + Vector3(s * 0.045, y, 0.395), 0.007, steel)
	for i in 2:
		var d := MeshInstance3D.new()
		d.mesh = _round_box(Vector3(0.876, 0.325, 0.07), 0.018)
		d.material_override = skin
		d.position = at_ + Vector3(0, 0.235 + i * 0.335, 0.315)
		add_child(d)
		_pole(at_ + Vector3(-0.28, 0.35 + i * 0.335, 0.395), at_ + Vector3(0.28, 0.35 + i * 0.335, 0.395), 0.011, steel)
	room.box(Vector3(0.17, 0.26, 0.012), at_ + Vector3(-0.24, 1.42, 0.346), room.flat(Color(0.02, 0.022, 0.025), 0.15), false)
	room.box(Vector3(0.1, 0.016, 0.004), at_ + Vector3(-0.24, 1.51, 0.353), room.flat(Color(0.4, 0.8, 1.0), 0.3, 0.0, 2.0), false)
	for n in [[0.14, 1.62, Color(1.0, 0.86, 0.42)], [0.25, 1.5, Color(0.56, 0.82, 0.95)], [0.16, 1.36, Color(0.95, 0.55, 0.5)]]:
		var note: MeshInstance3D = room.box(Vector3(0.076, 0.076, 0.002), at_ + Vector3(n[0], n[1], 0.352), room.flat(n[2], 0.9), false)
		note.rotation.z = n[0] - 0.18

## A box with softened edges, for things made of sheet metal or cloth.
func _round_box(size: Vector3, r: float) -> Mesh:
	var s := SphereMesh.new()
	s.radius = r
	s.height = r * 2.0
	s.radial_segments = 16
	s.rings = 7
	var a := s.get_mesh_arrays()
	var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
	var core := size / 2.0 - Vector3.ONE * r
	for i in v.size(): v[i] += v[i].snapped(Vector3.ONE * 0.0001).sign() * core
	a[Mesh.ARRAY_VERTEX] = v
	a[Mesh.ARRAY_TANGENT] = null
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
	return m

## Jars, boxes and baskets on the rack.
func _stores(at_: Vector3) -> void:
	var caps: Material = room.flat(Color(0.5, 0.36, 0.2), 0.6)
	for y in _levels("steel_frame_shelves_03"):
		var x := -1.1
		while x < 0.95:
			var r := rnd(0.04, 0.06)
			var h := rnd(0.11, 0.22)
			var p := at_ + Vector3(x, y, rnd(-0.04, 0.04))
			var c: Color = [Color(0.75, 0.55, 0.25), Color(0.86, 0.8, 0.66), Color(0.42, 0.2, 0.1), Color(0.6, 0.16, 0.08), Color(0.35, 0.42, 0.2)][_rng.randi() % 5]
			_pole(p, p + Vector3.UP * h, r, room.flat(c, 0.16))
			_pole(p + Vector3.UP * h, p + Vector3.UP * (h + 0.025), r * 0.92, caps)
			x += r * 2.0 + rnd(0.02, 0.09)

## The heights of the flat parts of a model where something can stand.
func _levels(n: String) -> Array:
	var p: Node3D = load("res://props/%s/%s.gltf" % [n, n]).instantiate()
	room.world.add_child(p)
	var area := {}
	for m: MeshInstance3D in p.find_children("*", "MeshInstance3D", true, false):
		var f := m.mesh.get_faces()
		for i in range(0, f.size(), 3):
			var a := m.global_transform * f[i]
			var c := (m.global_transform * f[i + 1] - a).cross(m.global_transform * f[i + 2] - a) / 2.0
			if absf(c.normalized().y) > 0.98:
				var y := snappedf(a.y, 0.02)
				area[y] = area.get(y, 0.0) + absf(c.y)
	p.free()
	var out := []
	for y in area: if area[y] > 0.12 and not out.any(func(o): return absf(o - y) < 0.1): out.append(y)
	return out

# ---------------------------------------------------------------- the lounge

func _lounge() -> void:
	half = Vector2(4.8, 3.9)
	_edge = 7.0
	room.ball = room.thing("football", "football_inflated", Vector3(1.6, 0, 2.4), 0.111, 0.43)
	_air(0.5, Color(0.2, 0.27, 0.5), Color(1.0, 0.84, 0.7), 0.8)
	env.tonemap_exposure = 1.3
	var hx := half.x
	var hz := half.y
	var wall := _paint(Color(0.085, 0.19, 0.16))
	var brick: Material = room.mat("mixed_brick_wall", 2.4, Color(0.85, 0.72, 0.64))
	var wood: Material = room.mat("dark_wooden_planks", 2.4, Color(0.95, 0.72, 0.52), 0.8)
	var oak: Material = room.mat("oak_veneer_01", 1.4, Color(0.5, 0.42, 0.34), 0.7)
	var dark: Material = room.flat(Color(0.035, 0.033, 0.032), 0.4, 0.4)
	var brass: Material = room.flat(Color(0.78, 0.56, 0.26), 0.28, 0.95)
	_shell(wood, _paint(Color(0.5, 0.46, 0.4)), oak)
	_wall(Vector2(-hx, -hz), Vector2(hx, -hz), wall, [[0.9, 4.5, 0.7, 2.4]])
	_wall(Vector2(hx, -hz), Vector2(hx, hz), wall)
	_wall(Vector2(hx, hz), Vector2(-hx, hz), wall)
	_wall(Vector2(-hx, hz), Vector2(-hx, -hz), room.mat("oak_veneer_01", 1.8, Color(0.6, 0.5, 0.4), 0.8))
	_window(-hx + 0.9, -hx + 4.5, 0.7, 2.4, Color(0.4, 0.55, 1.0), 0.7)
	for s in [-hx + 0.72, -hx + 4.68]: _curtain(Vector3(s, 0, -hz + 0.12), 0.5, 2.62)
	_pole(Vector3(-hx + 0.35, 2.66, -hz + 0.12), Vector3(-hx + 5.0, 2.66, -hz + 0.12), 0.014, brass)
	# sofas on both sides of a table, turned a little to the television
	var mid := Vector3(-2.0, 0, -0.35)
	_rug(mid, Vector2(3.6, 2.9))
	room.prop("modern_coffee_table_02", mid)
	for s in [-1.0, 1.0]:
		var turn: float = (0.0 if s < 0.0 else 180.0) + s * 14.0
		var c := mid + Vector3(0.25, 0, s * 1.62)
		room.prop("sofa_02", c, turn)
		var b := Basis(Vector3.UP, deg_to_rad(turn))
		for k in [-0.5, 0.5]: room._seat(c + b * Vector3(k, 0, 0.25), turn)
	_tv(Vector3(-hx, 0, mid.z), oak, dark)
	# the fire
	_fireplace(Vector3(2.35, 0, -hz), brick, oak, dark)
	room.prop("painted_wooden_bench", Vector3(2.35, 0, -1.75), 180.0)
	for k in [-0.27, 0.27]: room._seat(Vector3(2.35 + k, 0, -1.8), 180.0)
	_bar(Vector3(2.2, 0, hz), oak, brass, dark)
	room.door("office", Vector3(hx, 0, -0.25), -90.0)
	room.door("space", Vector3(-0.35, 0, hz), 180.0)
	room.prop("potted_plant_01", Vector3(-4.2, 0, 3.2))
	room.prop("potted_plant_02", Vector3(0.35, 0, -3.3))
	room.prop("hanging_picture_frame_01", Vector3(-2.3, 1.65, hz - 0.02), 180, 1.0, false)
	room.prop("modern_arm_chair_01", Vector3(0.75, 0, -1.9), -70.0)
	room._seat(Vector3(0.75, 0, -1.9) + Basis(Vector3.UP, deg_to_rad(-70.0)) * Vector3(0, 0, 0.15), -70.0)
	_floor_lamp(Vector3(-4.3, 0, -2.6), dark)
	_floor_lamp(Vector3(-3.5, 0, 2.2), dark)

func _curtain(p: Vector3, wide: float, tall: float) -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	const N := 60
	for i in N:
		for k in [[0, 0], [1, 0], [1, 1], [0, 0], [1, 1], [0, 1]]:
			var u: float = float(i + k[0]) / N
			st.add_vertex(Vector3((u - 0.5) * wide, k[1] * tall + 0.02, sin(u * TAU * 6.5) * (0.045 - 0.015 * k[1]) + 0.01 * sin(u * 31.0)))
	st.index()
	st.generate_normals()
	var m: StandardMaterial3D = room.flat(Color(0.2, 0.06, 0.05), 0.9)
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.backlight_enabled = true
	m.backlight = Color(0.06, 0.02, 0.02)
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	mi.material_override = m
	mi.position = p
	add_child(mi)

func _rug(p: Vector3, size: Vector2) -> void:
	var q := MeshInstance3D.new()
	q.mesh = BoxMesh.new()
	q.mesh.size = Vector3(size.x, 0.012, size.y)
	var m := ShaderMaterial.new()
	m.shader = Shader.new()
	m.shader.code = """shader_type spatial;
varying vec2 p;
uniform vec2 half_size;
float h(vec2 v) { return fract(sin(dot(v, vec2(12.9, 78.2))) * 43758.5); }
void vertex() { p = VERTEX.xz; }
void fragment() {
	vec2 e = half_size - abs(p);
	float edge = min(e.x, e.y);
	vec2 c = abs(fract(p * 2.2) - 0.5);
	float diamond = abs(c.x + c.y - 0.5);
	vec3 col = mix(vec3(0.17, 0.022, 0.02), vec3(0.045, 0.05, 0.085), smoothstep(0.1, 0.09, diamond));
	col = mix(col, vec3(0.4, 0.27, 0.12), smoothstep(0.035, 0.025, diamond) + smoothstep(0.09, 0.08, length(c - vec2(0.5, 0.0))) );
	col = mix(col, vec3(0.045, 0.05, 0.085), step(edge, 0.3));
	col = mix(col, vec3(0.4, 0.27, 0.12), step(abs(edge - 0.3), 0.018) + step(abs(edge - 0.06), 0.02) + step(abs(edge - 0.18), 0.05) * step(0.5, fract((p.x + p.y) * 7.0)));
	vec2 t = floor(p * 260.0);
	ALBEDO = col * (0.65 + 0.6 * h(t));
	ROUGHNESS = 1.0;
	SPECULAR = 0.05;
	vec2 g = fract(p * 260.0) - 0.5;
	NORMAL = normalize(NORMAL + (VIEW_MATRIX * vec4(g.x, 0.0, g.y, 0.0)).xyz * 0.5 * smoothstep(6.0, 1.5, length(VERTEX)));
}"""
	m.set_shader_parameter("half_size", size / 2.0)
	q.material_override = m
	q.position = p + Vector3.UP * 0.006
	add_child(q)

func _tv(at_: Vector3, oak: Material, dark: Material) -> void:
	room.box(Vector3(0.42, 0.4, 2.6), at_ + Vector3(0.21, 0.28, 0), oak)
	for s in [-0.65, 0.65]: room.box(Vector3(0.012, 0.36, 1.26), at_ + Vector3(0.422, 0.28, s), dark, false)
	for s in [-1.1, 1.1]: room.box(Vector3(0.3, 0.08, 0.04), at_ + Vector3(0.2, 0.04, s), dark, false)
	room.box(Vector3(0.035, 1.08, 1.88), at_ + Vector3(0.06, 1.35, 0), dark, false)
	room.box(Vector3(0.1, 0.07, 1.1), at_ + Vector3(0.28, 0.515, 0), dark, false)
	var s := MeshInstance3D.new()
	s.mesh = QuadMesh.new()
	s.mesh.size = Vector2(1.84, 1.035)
	var m := ShaderMaterial.new()
	m.shader = Shader.new()
	m.shader.code = """shader_type spatial;
render_mode unshaded;
void fragment() {      // a slow evening sky, until something better is on
	vec2 p = UV;
	float t = TIME * 0.05;
	vec3 c = mix(vec3(0.95, 0.42, 0.16), vec3(0.08, 0.12, 0.32), smoothstep(0.75, 0.0, p.y));
	for (int i = 0; i < 4; i++) {
		float f = float(i);
		float y = 0.52 + f * 0.12 + 0.05 * sin(p.x * (5.0 + f * 2.0) + f * 2.0 + t * (1.0 + f)) + 0.02 * sin(p.x * 17.0 + f);
		c = mix(c, mix(vec3(0.42, 0.16, 0.2), vec3(0.015, 0.02, 0.045), f / 3.0), smoothstep(y, y + 0.004, p.y));
	}
	c += vec3(1.0, 0.75, 0.4) * smoothstep(0.045, 0.04, length((p - vec2(0.68, 0.4)) * vec2(1.78, 1.0)));
	ALBEDO = c * 0.9;
}"""
	s.material_override = m
	s.position = at_ + Vector3(0.08, 1.35, 0)
	s.rotation_degrees.y = 90
	add_child(s)
	room.screens["tv"] = s
	room.landmark("tv", at_ + Vector3(0.7, 0, 0))
	var l := AreaLight3D.new()
	l.area_size = Vector2(1.8, 1.0)
	l.area_range = 5.0
	l.light_energy = 0.7
	l.light_color = Color(1.0, 0.6, 0.45)
	l.position = s.position + Vector3(0.02, 0, 0)
	l.rotation_degrees.y = -90
	add_child(l)

func _fireplace(at_: Vector3, brick: Material, oak: Material, dark: Material) -> void:
	for b in [[Vector3(0.55, 1.15, 0.5), Vector3(-0.83, 0.575, 0.25)], [Vector3(0.55, 1.15, 0.5), Vector3(0.83, 0.575, 0.25)], [Vector3(2.2, 0.35, 0.5), Vector3(0, 1.1, 0.25)], [Vector3(1.6, TALL - 1.28, 0.38), Vector3(0, (TALL + 1.28) / 2.0, 0.19)]]:
		room.box(b[0], at_ + b[1], brick)
	room.box(Vector3(1.12, 0.95, 0.03), at_ + Vector3(0, 0.47, 0.02), room.flat(Color(0.025, 0.02, 0.018), 0.95), false)
	for x in [-0.556, 0.556]: room.box(Vector3(0.012, 0.93, 0.48), at_ + Vector3(x, 0.465, 0.25), room.flat(Color(0.035, 0.028, 0.025), 0.95), false)
	room.box(Vector3(2.4, 0.09, 0.62), at_ + Vector3(0, 1.32, 0.29), oak, false)
	room.box(Vector3(2.2, 0.05, 1.0), at_ + Vector3(0, 0.025, 0.5), room.mat("grey_plaster", 1.6, Color(0.2, 0.2, 0.21)), false)
	for i in 5: _pole(at_ + Vector3(-0.28 + i * 0.14, 0.09, 0.12), at_ + Vector3(-0.28 + i * 0.14, 0.09, 0.46), 0.011, dark)
	_glow = 2.3
	_fire(at_ + Vector3(0, 0.07, 0.28), 0.62)
	_flicker.omni_range = 8.0
	_flicker.position = at_ + Vector3(0, 0.42, 0.5)
	var brass := load("res://props/brass_candleholders/brass_candleholders.gltf").instantiate() as Node3D
	_one(brass, "holder_02", at_ + Vector3(-0.7, 1.365, 0.28), 15.0)
	_one(brass, "holder_01", at_ + Vector3(0.62, 1.365, 0.28))
	_one(brass, "holder_01", at_ + Vector3(0.8, 1.365, 0.22))
	brass.free()
	for i in 9:     # firewood beside it
		var y := 0.06 + 0.105 * (i / 4) + 0.0
		var x := 1.35 + (i % 4) * 0.115 + (0.055 if i / 4 == 1 else 0.0)
		_pole(at_ + Vector3(x, y, 0.06), at_ + Vector3(x, y, 0.44), 0.054, room.mat("weathered_brown_planks", 0.5, Color(0.5, 0.36, 0.25)))

func _bar(at_: Vector3, oak: Material, brass: Material, dark: Material) -> void:
	var top: StandardMaterial3D = room.mat("grey_plaster", 2.0, Color(0.1, 0.1, 0.11)).duplicate()
	top.roughness_texture = null
	top.roughness = 0.2
	room.box(Vector3(2.9, 1.04, 0.5), at_ + Vector3(0, 0.52, -1.25), oak)
	for i in 10: room.box(Vector3(0.02, 0.9, 0.02), at_ + Vector3(-1.35 + i * 0.3, 0.55, -1.505), dark, false)
	room.box(Vector3(3.1, 0.05, 0.68), at_ + Vector3(0, 1.065, -1.3), top)
	_pole(at_ + Vector3(-1.4, 0.2, -1.62), at_ + Vector3(1.4, 0.2, -1.62), 0.022, brass)
	for x in [-1.3, 0.0, 1.3]: _pole(at_ + Vector3(x, 0.2, -1.5), at_ + Vector3(x, 0.2, -1.62), 0.012, brass)
	var bottles: Node3D = load("res://props/wine_bottles_01/wine_bottles_01.gltf").instantiate()
	var kinds := bottles.find_children("*", "MeshInstance3D", true, false)
	for m: MeshInstance3D in kinds: for i in m.mesh.get_surface_count():      # real glass costs a second look at the screen; dark gloss does not
		if "glass" in m.mesh.surface_get_material(i).resource_name:
			m.mesh.surface_set_material(i, room.flat([Color(0.02, 0.05, 0.022), Color(0.09, 0.035, 0.01), Color(0.035, 0.06, 0.02), Color(0.012, 0.018, 0.016)][kinds.find(m)], 0.06))
	room.box(Vector3(2.8, 0.85, 0.4), at_ + Vector3(0, 0.425, -0.2), oak)
	room.box(Vector3(2.8, 1.7, 0.02), at_ + Vector3(0, 1.85, -0.012), oak, false)
	for r in 3:
		var y := 0.85 + r * 0.5
		if r > 0:
			room.box(Vector3(2.8, 0.03, 0.28), at_ + Vector3(0, y - 0.015, -0.15), oak, false)
			room.box(Vector3(2.7, 0.01, 0.015), at_ + Vector3(0, y - 0.035, -0.26), room.flat(Color(1.0, 0.68, 0.36), 0.4, 0.0, 3.0), false)
		var x := -1.28
		while x < 1.3:
			if rnd(0, 1) < 0.86:
				var m: MeshInstance3D = kinds[_rng.randi() % kinds.size()]
				var b := m.mesh.get_aabb()
				var one := MeshInstance3D.new()
				one.mesh = m.mesh
				one.transform = Transform3D(Basis(Vector3.UP, rnd(0, TAU)), at_ + Vector3(x, y, -0.15)).translated_local(-(b.get_center() - Vector3.UP * b.size.y / 2.0))
				add_child(one)
			x += rnd(0.1, 0.17)
	for s in [-0.75, 0.75]: _bulb(at_ + Vector3(s, 2.2, -0.75), Color(1.0, 0.7, 0.42), 0.35, 2.6).light_specular = 0.2
	bottles.free()
	room.prop("brass_goblets", at_ + Vector3(0.55, 1.09, -1.28), 30.0, 1.0, false)
	room.prop("wooden_cutting_board", at_ + Vector3(-0.6, 1.09, -1.25), 8.0, 0.8, false)
	for i in 3:
		var x := -0.95 + i * 0.95
		room.prop("bar_chair_round_01", at_ + Vector3(x, 0, -2.05), 180.0 + i * 20.0)
		room._seat(at_ + Vector3(x, _stool - 0.45, -2.05), 0.0)
		_pole(at_ + Vector3(x, TALL, -1.35), at_ + Vector3(x, 2.05, -1.35), 0.005, dark)
		var cone := MeshInstance3D.new()
		cone.mesh = CylinderMesh.new()
		cone.mesh.top_radius = 0.035
		cone.mesh.bottom_radius = 0.16
		cone.mesh.height = 0.2
		cone.mesh.cap_bottom = false
		var bm: StandardMaterial3D = (brass as StandardMaterial3D).duplicate()
		bm.cull_mode = BaseMaterial3D.CULL_DISABLED
		cone.material_override = bm
		cone.position = at_ + Vector3(x, 1.98, -1.35)
		add_child(cone)
		var b := MeshInstance3D.new()
		b.mesh = SphereMesh.new()
		b.mesh.radius = 0.04
		b.mesh.height = 0.08
		b.material_override = room.flat(Color(1.0, 0.75, 0.45), 0.4, 0.0, 6.0)
		b.position = at_ + Vector3(x, 1.93, -1.35)
		add_child(b)
		_lamp(at_ + Vector3(x, 1.88, -1.35), Color(1.0, 0.74, 0.46), 1.6, 2.6, 58.0, i == 1)

const _stool := 0.74

func _floor_lamp(p: Vector3, dark: Material) -> void:
	_pole(p, p + Vector3.UP * 0.02, 0.14, dark)
	_pole(p, p + Vector3.UP * 1.5, 0.012, dark)
	var m: StandardMaterial3D = room.flat(Color(0.95, 0.75, 0.5), 0.9, 0.0, 1.3)
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	var s := MeshInstance3D.new()
	s.mesh = CylinderMesh.new()
	s.mesh.top_radius = 0.15
	s.mesh.bottom_radius = 0.21
	s.mesh.height = 0.28
	s.mesh.cap_top = false
	s.mesh.cap_bottom = false
	s.material_override = m
	s.position = p + Vector3.UP * 1.55
	s.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(s)
	_bulb(p + Vector3.UP * 1.55, Color(1.0, 0.72, 0.44), 1.1, 4.5, true)
