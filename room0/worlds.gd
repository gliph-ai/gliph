class_name Worlds extends Outdoors
## The places further out: the open sea, the dunes, the space deck and the terminal.

var vehicle: Vehicle
var shores: Array[Rect2] = []    # decks at the water (x, z) where a boat can let you off
var _lamp: Node3D                # what turns in the lighthouse
var _drift: Array = []           # [rock, axis, pace]
var _planet: MeshInstance3D
var _cursor: StandardMaterial3D
var _cursor_light: OmniLight3D
var _panels: Array[MeshInstance3D] = []
var _hills: MeshInstance3D

func build() -> void:
	_noise.seed = 4
	_noise.frequency = 0.02
	_rng.seed = 9
	match kind:
		"sea": _open_sea()
		"dunes": _dunes()
		"space": _space()
		"terminal": _terminal()

func ground(x: float, z: float) -> float:
	match kind:
		"sea": return DECK if _on_deck(x, z) else -6.0
		"dunes": return _sand(x, z)
	return 0.0

func inside(p: Vector3) -> bool:
	return Vector2(p.x, p.z).length() < _edge - 1.5

func lost(p: Vector3) -> bool:
	return Vector2(p.x, p.z).length() > _edge + (0.8 if kind == "dunes" else 1.5) or p.y < ground(p.x, p.z) - 0.6

# ---------------------------------------------------------------- the open sea

const DECK := 0.95
const LIGHT := Vector2(-22.0, -34.0)      # the lighthouse
const SWELL: Array[Vector4] = [Vector4(0.25, 1.0, 27.0, 0.42), Vector4(-0.4, 1.0, 15.0, 0.18), Vector4(0.9, 0.7, 7.5, 0.07), Vector4(-0.8, 0.5, 3.3, 0.025)]

func _on_deck(x: float, z: float) -> bool:
	if Vector2(x, z).distance_to(LIGHT) < 4.6: return true
	return shores.any(func(r: Rect2): return r.grow(0.05).has_point(Vector2(x, z)))

## How high the water stands here now. The same sum as in the SEA shader.
func water(x: float, z: float) -> float:
	var p := Vector2(x, z)
	var y := 0.0
	for pass_ in 2:         # waves also push water sideways: look for what ends up here
		var off := Vector2.ZERO
		y = 0.0
		for w in SWELL:
			var dir := Vector2(w.x, w.y).normalized()
			var k := TAU / w.z
			var f := k * (dir.dot(p) - sqrt(9.8 / k) * _t)
			off += dir * 0.7 * w.w * cos(f)
			y += w.w * sin(f)
		p = Vector2(x, z) - off
	return y + 0.06 * sin(_t * 0.7 + x * 0.08)

## Planks on posts. `open` says which sides have no rope: "n" is -z, "e" is +x.
func _deck(r: Rect2, open_ := "") -> void:
	shores.append(r)
	var wood: Material = room.mat("weathered_brown_planks", 1.6, Color(0.82, 0.74, 0.66))
	var mid := r.get_center()
	var z := r.position.y + 0.1
	while z < r.end.y:
		room.box(Vector3(r.size.x + rnd(-0.04, 0.04), 0.05, 0.19), Vector3(mid.x + rnd(-0.015, 0.015), DECK - 0.025, z), wood, false)
		z += 0.205
	for x in [r.position.x + 0.2, r.end.x - 0.2]: room.box(Vector3(0.12, 0.2, r.size.y - 0.1), Vector3(x, DECK - 0.16, mid.y), wood, false)
	room._solid(self, Vector3(r.size.x, 3.0, r.size.y), Vector3(mid.x, DECK - 1.5, mid.y))
	var rope: Material = room.flat(Color(0.62, 0.54, 0.4), 0.95)
	for side in [["n", r.position, Vector2(r.end.x, r.position.y)], ["s", Vector2(r.position.x, r.end.y), r.end], ["w", r.position, Vector2(r.position.x, r.end.y)], ["e", Vector2(r.end.x, r.position.y), r.end]]:
		var a: Vector2 = side[1]
		var b: Vector2 = side[2]
		var n := int(ceilf(a.distance_to(b) / 2.1))
		var last := Vector3.INF
		for i in n + 1:
			var p := a.lerp(b, float(i) / n)
			var tall := DECK + (0.95 if not side[0] in open_ or i in [0, n] else 0.0)
			_pole(Vector3(p.x, -4.0, p.y), Vector3(p.x, tall, p.y), 0.075, wood)
			var top := Vector3(p.x, DECK + 0.82, p.y)
			if last != Vector3.INF and not side[0] in open_:     # the rope hangs a little
				for k in 8: _pole(last.lerp(top, k / 8.0) + Vector3.DOWN * 0.6 * (k / 8.0) * (1 - k / 8.0), last.lerp(top, (k + 1) / 8.0) + Vector3.DOWN * 0.6 * ((k + 1) / 8.0) * (1 - (k + 1) / 8.0), 0.016, rope)
			last = top

## People stay inside this line of points.
func _keep(line: Array, floor_ := DECK) -> void:
	for i in line.size() - 1:
		var a: Vector2 = line[i]
		var b: Vector2 = line[i + 1]
		var s := StaticBody3D.new()
		var c := CollisionShape3D.new()
		c.shape = BoxShape3D.new()
		c.shape.size = Vector3(0.2, 6, a.distance_to(b) + 0.2)
		s.add_child(c)
		s.collision_layer = 8
		s.position = Vector3((a.x + b.x) / 2.0, floor_ + 2.0, (a.y + b.y) / 2.0)
		s.rotation.y = atan2(b.x - a.x, b.y - a.y)
		add_child(s)

func _open_sea() -> void:
	_sky("belfast_sunset_puresky", 16.0, Color(1.0, 0.62, 0.34), 2.8, Color(1.0, 0.84, 0.74))
	env.tonemap_exposure = 0.78
	env.background_energy_multiplier = 0.72
	env.glow_intensity = 0.25
	sun.light_specular = 0.45
	env.adjustment_saturation = 1.22
	env.ssr_enabled = true
	env.fog_enabled = true
	env.fog_density = 0.0012
	env.fog_light_color = Color(0.72, 0.58, 0.55)
	env.fog_sun_scatter = 0.3
	env.fog_sky_affect = 0.0
	_fence(58.0)
	var far := [[Vector2(280, 280), Vector3.ZERO, 330]]
	for s in [[Vector2(9000, 4400), Vector3(0, 0, -2335)], [Vector2(9000, 4400), Vector3(0, 0, 2335)], [Vector2(4400, 280), Vector3(-2335, 0, 0)], [Vector2(4400, 280), Vector3(2335, 0, 0)]]: far.append([s[0], s[1] + Vector3.DOWN * 0.1, 2])
	_sea(SWELL, far)
	_water.set_shader_parameter("open", true)
	_water.set_shader_parameter("flat_from", 135.0)
	for p in [Vector3(-3, 0, -4), Vector3(5, 0, 4), Vector3(-22, 0, -28)]:
		var surf := Node3D.new()
		surf.position = p
		add_child(surf)
		Sound.loop(surf, "sea", -12.0, 9.0)
	Sound.loop(self, "wind", -24.0, 60.0)
	# the landing, against a few rocks
	_deck(Rect2(-3, -1, 6, 9), "e")
	_keep([Vector2(-2.8, -0.8), Vector2(2.75, -0.8), Vector2(2.75, 7.6), Vector2(-2.8, 7.6), Vector2(-2.8, -0.8)])
	for r in [["coast_rocks_05", 1.0, 11.6, 20.0, 1.5, -1.0], ["namaqualand_boulder_04", -4.6, 11.0, 80.0, 2.0, -1.6], ["coast_rocks_05", 5.6, 13.0, 200.0, 1.7, -1.2], ["boulder_01", -5.4, 6.6, 40.0, 2.4, -1.1],
			["coast_rocks_05", 24.0, -20.0, 130.0, 3.2, -1.6], ["namaqualand_boulder_04", 30.0, -24.0, 30.0, 3.0, -2.2], ["boulder_01", 19.5, -16.0, 90.0, 2.6, -1.3], ["coast_rocks_05", -38.0, 8.0, 10.0, 3.0, -1.7]]: _rock(r)
	room.door("beach", Vector3(0, DECK, 7.0), 180.0, true)
	room.prop("painted_wooden_bench", Vector3(-2.25, DECK, 3.4), 90.0)
	for z in [3.13, 3.67]: room._seat(Vector3(-2.2, DECK, z), 90.0)
	var barrels := room.prop("wooden_barrels_01", Vector3.ZERO, 0.0, 1.0, false) as Node3D
	var kept := 0
	for m: MeshInstance3D in barrels.find_children("*", "MeshInstance3D", true, false):
		var b := m.get_aabb()
		if b.size.y < 0.6 or kept > 1: m.queue_free()
		else:
			m.global_transform = Transform3D(Basis(), Vector3(-2.35 + kept * 0.1, DECK, 1.3 - kept * 0.8) - b.get_center() * Vector3(1, 0, 1) - Vector3(0, b.position.y, 0))
			m.create_convex_collision()
			kept += 1
	room.prop("wooden_crate_02", Vector3(-2.1, DECK, 5.6), 12.0)
	_lantern_on(Vector3(-2.1, DECK + 0.46, 5.6))
	_lantern_on(Vector3(2.5, DECK, -0.5))
	var ring: Node3D = room.prop("lifebuoy", Vector3(1.95, DECK + 0.55, 6.9), 0.0, 1.0, false)
	ring.rotation_degrees = Vector3(0, 180, 0)
	_pole(Vector3(1.95, DECK, 7.05), Vector3(1.95, DECK + 1.35, 7.05), 0.05, room.mat("weathered_brown_planks", 1.6))
	for b in [["ocean_buoy", 14.0, -14.0], ["ocean_buoy", -34.0, -14.0]]:
		var buoy: Node3D = room.prop(b[0], Vector3(b[1], 0, b[2]), rnd(0, 360), 1.0, false)
		_drift.append(buoy)
		_stop_boat(Vector3(b[1], 0, b[2]), 1.2)
	_lighthouse()
	room.ball = room.thing("football", "football_inflated", Vector3(0.6, DECK, 2.4), 0.111, 0.43)
	vehicle = Vehicle.make("boat", self, Vector3(4.3, 0, 2.6), 0.0)

## Up the lighthouse, or down again.
func stairs(p: Person) -> void:
	var up := p.global_position.y < 8.0
	p.global_position = Vector3(LIGHT.x, DECK + (15.5 if up else 0.05), LIGHT.y + (1.85 if up else 3.6))
	p.velocity = Vector3.ZERO
	p.reset_physics_interpolation()
	Sound.play(p, "step")

## Next to a landing, or the round floor of the lighthouse: where someone from a boat at `at` steps out.
func ashore(at: Vector3) -> Vector3:
	var best := Vector3.INF
	var spots: Array = shores.map(func(r: Rect2):
		var in_ := r.grow(-0.45)
		return Vector2(clampf(at.x, in_.position.x, in_.end.x), clampf(at.z, in_.position.y, in_.end.y)))
	spots.append(LIGHT + (Vector2(at.x, at.z) - LIGHT).normalized() * 3.6)
	for s: Vector2 in spots:
		var far := s.distance_to(Vector2(at.x, at.z))
		if far < 3.2 and (best == Vector3.INF or far < Vector2(best.x - at.x, best.z - at.z).length()): best = Vector3(s.x, DECK + 0.05, s.y)
	return best

func _rock(r: Array) -> void:
	var p: Node3D = room.prop(r[0], Vector3(r[1], r[5], r[2]), r[3], r[4], false)
	# Solid only where a boat can touch it: the hull of the band at the waterline. The hull of the
	# whole rock is as wide as its foot on the seabed, and stops the boat in open water.
	for m: MeshInstance3D in p.find_children("*", "MeshInstance3D", true, false):
		var band := PackedVector3Array()
		for s in m.mesh.get_surface_count():
			var all: PackedVector3Array = m.mesh.surface_get_arrays(s)[Mesh.ARRAY_VERTEX]
			for i in range(0, all.size(), maxi(1, all.size() / 4000)):
				var w := m.global_transform * all[i]
				if w.y > -0.7 and w.y < 1.4: band.append(w)
		if band.size() < 4: continue
		var c := CollisionShape3D.new()
		c.shape = ConvexPolygonShape3D.new()
		c.shape.points = band
		var b := StaticBody3D.new()
		b.add_child(c)
		add_child(b)

func _stop_boat(p: Vector3, r: float) -> void:
	_post(p, r)

func _lantern_on(p: Vector3) -> void:
	room.prop("wooden_lantern_01", p, rnd(0, 360), 0.8, false)
	var l := OmniLight3D.new()
	l.light_color = Color(1.0, 0.62, 0.28)
	l.light_energy = 0.8
	l.omni_range = 4.5
	l.position = p + Vector3.UP * 0.26
	add_child(l)

func _round(r0: float, r1: float, h: float, at_: Vector3, m: Material, in_: Node3D = self) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = CylinderMesh.new()
	mi.mesh.bottom_radius = r0
	mi.mesh.top_radius = r1
	mi.mesh.height = h
	mi.mesh.radial_segments = 48
	mi.mesh.rings = 1
	mi.material_override = m
	mi.position = at_ + Vector3.UP * h / 2.0
	in_.add_child(mi)
	return mi

func _lighthouse() -> void:
	var l := Vector3(LIGHT.x, 0, LIGHT.y)
	var stone: Material = room.mat("grey_plaster", 2.0, Color(0.62, 0.6, 0.57))
	var white: Material = room.mat("white_plaster_02", 2.5, Color(0.95, 0.93, 0.9))
	var red: Material = room.mat("white_plaster_02", 2.5, Color(0.62, 0.09, 0.06))
	var dark: Material = room.flat(Color(0.04, 0.045, 0.05), 0.45, 0.6)
	_round(5.3, 4.6, 4.0, l + Vector3.DOWN * (4.0 - DECK), stone)
	_post(l + Vector3.UP * (DECK - 3.8), 4.6)
	_deck(Rect2(LIGHT.x + 3.6, LIGHT.y + 1.0, 4.4, 2.6), "wes")
	# the round platform and the jetty are one floor; the rail has a gap between them
	var line := [Vector2(LIGHT.x + 4.2, LIGHT.y + 1.2), Vector2(LIGHT.x + 7.8, LIGHT.y + 1.2), Vector2(LIGHT.x + 7.8, LIGHT.y + 3.4), Vector2(LIGHT.x + 3.0, LIGHT.y + 3.4)]
	for i in 21:
		var a := deg_to_rad(48.0 + i * (285.0 / 20.0))    # from +x towards +z, the long way round
		line.append(LIGHT + Vector2(cos(a), sin(a)) * 4.4)
	_keep(line)
	for i in 13:
		var a := deg_to_rad(52.0 + i * (278.0 / 12.0))
		_pole(l + Vector3(cos(a) * 4.4, DECK, sin(a) * 4.4), l + Vector3(cos(a) * 4.4, DECK + 0.9, sin(a) * 4.4), 0.03, dark)
		if i < 12:
			var b := a + deg_to_rad(278.0 / 12.0)
			for y in [0.5, 0.9]: _pole(l + Vector3(cos(a) * 4.4, DECK + y, sin(a) * 4.4), l + Vector3(cos(b) * 4.4, DECK + y, sin(b) * 4.4), 0.018, dark)
	for r in [["coast_rocks_05", -29.0, -35.0, 70.0, 2.4, -1.5], ["namaqualand_boulder_04", -22.5, -41.0, 10.0, 2.8, -2.2], ["coast_rocks_05", -27.0, -27.5, 250.0, 1.9, -1.3], ["boulder_01", -16.5, -38.5, 0.0, 2.6, -1.4]]: _rock(r)
	const H := 15.0
	for i in 5: _round(lerpf(2.7, 1.75, i / 5.0), lerpf(2.7, 1.75, (i + 1) / 5.0), H / 5.0, l + Vector3.UP * (DECK + i * H / 5.0), red if i % 2 else white)
	_post(l + Vector3.UP * DECK, 2.7)
	var top := l + Vector3.UP * (DECK + H)
	_round(1.9, 2.5, 0.35, top, dark)
	_round(2.5, 2.5, 0.08, top + Vector3.UP * 0.35, dark)
	for i in 16:
		var a := TAU * i / 16.0
		var b := TAU * (i + 1) / 16.0
		var rail := func(q: float, y: float) -> Vector3: return top + Vector3(cos(q) * 2.4, 0.43 + y, sin(q) * 2.4)
		_pole(rail.call(a, 0.0), rail.call(a, 0.95), 0.025, dark)
		for y in [0.5, 0.95]: _pole(rail.call(a, y), rail.call(b, y), 0.02, dark)
		if i % 2 == 0: _pole(top + Vector3(cos(a) * 1.25, 0.43, sin(a) * 1.25), top + Vector3(cos(a) * 1.25, 2.6, sin(a) * 1.25), 0.035, dark)
	var glass: StandardMaterial3D = room.flat(Color(0.9, 0.95, 1.0, 0.12), 0.05, 0.3)
	glass.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	glass.cull_mode = BaseMaterial3D.CULL_DISABLED
	_round(1.22, 1.22, 2.15, top + Vector3.UP * 0.43, glass)
	_round(1.5, 0.12, 1.1, top + Vector3.UP * 2.6, red)
	_round(0.12, 0.02, 0.7, top + Vector3.UP * 3.7, dark)
	# a door and windows up the tower
	_tower_part(l, 0.0, 0.0, Vector3(1.05, 2.15, 0.14), dark)
	_tower_part(l, 0.0, 0.06, Vector3(0.85, 1.95, 0.2), room.mat("oak_veneer_01", 1.2, Color(0.4, 0.28, 0.2)))
	for i in 3:
		_tower_part(l, 70.0 * i + 10.0, 4.0 + i * 3.6, Vector3(0.7, 1.15, 0.12), white)
		_tower_part(l, 70.0 * i + 10.0, 4.15 + i * 3.6, Vector3(0.46, 0.86, 0.16), room.flat(Color(1.0, 0.72, 0.36), 0.3, 0.0, 1.8))
	# the stairs are inside: E at the door takes you to the gallery, and E up there back down
	room.landmark("lighthouse", l + Vector3(0, DECK, 3.3))
	room.landmark("lighthouse", top + Vector3(0, 0.43, 1.85))
	var floor_ := StaticBody3D.new()
	var disc := CollisionShape3D.new()
	disc.shape = CylinderShape3D.new()
	disc.shape.radius = 2.5
	disc.shape.height = 0.4
	floor_.position = top + Vector3.UP * 0.23
	floor_.add_child(disc)
	add_child(floor_)
	_post(top + Vector3.UP * 0.43, 1.25)
	var rail := []
	for i in 17: rail.append(LIGHT + Vector2(cos(TAU * i / 16.0), sin(TAU * i / 16.0)) * 2.45)
	_keep(rail, top.y)
	# the light turns: two beams you can see, and two that light what they pass
	_lamp = Node3D.new()
	_lamp.position = top + Vector3.UP * 1.5
	add_child(_lamp)
	var bulb := MeshInstance3D.new()
	bulb.mesh = SphereMesh.new()
	bulb.mesh.radius = 0.42
	bulb.mesh.height = 0.95
	bulb.material_override = room.flat(Color(1.0, 0.9, 0.65), 0.3, 0.0, 12.0)
	_lamp.add_child(bulb)
	var ray := ShaderMaterial.new()
	ray.shader = Shader.new()
	ray.shader.code = """shader_type spatial;
render_mode unshaded, blend_add, cull_disabled, depth_draw_never, shadows_disabled, fog_disabled;
varying vec3 p;
void vertex() { p = VERTEX; }
void fragment() {
	float facing = abs(dot(normalize(NORMAL), normalize(VIEW)));
	ALBEDO = vec3(1.0, 0.86, 0.6) * pow(facing, 2.2) * 0.2 * pow(1.0 - UV.y, 2.5);
}"""
	for s in [0.0, PI]:
		var beam := MeshInstance3D.new()
		beam.mesh = CylinderMesh.new()
		beam.mesh.top_radius = 0.35
		beam.mesh.bottom_radius = 3.6
		beam.mesh.height = 70.0
		beam.mesh.radial_segments = 48
		beam.mesh.cap_top = false
		beam.mesh.cap_bottom = false
		beam.material_override = ray
		beam.transform = Transform3D(Basis(Vector3.UP, s) * Basis(Vector3.RIGHT, PI / 2.0), Basis(Vector3.UP, s) * Vector3(0, 0, -35.5))
		_lamp.add_child(beam)
		var spot := SpotLight3D.new()
		spot.rotation = Vector3(-0.14, s, 0)
		spot.spot_range = 75.0
		spot.spot_angle = 7.0
		spot.light_energy = 22.0
		spot.light_color = Color(1.0, 0.85, 0.6)
		_lamp.add_child(spot)

## Something flat on the wall of the tower, `up` metres above its floor.
func _tower_part(l: Vector3, turn: float, up: float, size: Vector3, m: Material) -> void:
	var a := deg_to_rad(turn)
	var r := lerpf(2.7, 1.75, (up + size.y / 2.0) / 15.0)
	var b: MeshInstance3D = room.box(size, l + Vector3(sin(a) * r, DECK + up + size.y / 2.0, cos(a) * r), m, false)
	b.rotation = Vector3(-0.063, a, 0)
	b.rotation_order = EULER_ORDER_YXZ

# ---------------------------------------------------------------- the dunes

const CAMP := Vector2(0, 44)       # where you come in; level ground

func _sand(x: float, z: float) -> float:
	var n := _noise.get_noise_2d(x, z)
	var f := fposmod(x * 0.86 + z * 0.5 + _noise.get_noise_2d(x * 0.5 + 50.0, z * 0.5) * 52.0, 44.0) / 44.0
	# the wind pushes sand up a long slope; behind the crest it slides down
	var h := pow(f / 0.72, 1.6) if f < 0.72 else pow((1.0 - f) / 0.28, 1.25)
	var tall := 1.4 + 4.6 * smoothstep(-0.35, 0.45, _noise.get_noise_2d(x * 0.8 - 90.0, z * 0.8)) + smoothstep(60.0, 180.0, Vector2(x, z).length()) * 9.0
	h = h * h * (3.0 - 2.0 * h)       # a round crest: a sharp one breaks into single peaks a hundred metres off
	h = h * tall + n * 0.9
	var level := smoothstep(6.0, 24.0, Vector2(x, z).distance_to(CAMP))
	return lerpf(0.6, h, level)

func _dunes() -> void:
	_sky("lonely_road_afternoon_puresky", 62.0, Color(1.0, 0.86, 0.66), 3.0, Color(1.0, 0.95, 0.88))
	env.tonemap_exposure = 0.95
	env.fog_enabled = true
	env.fog_density = 0.0016
	env.fog_light_color = Color(0.86, 0.72, 0.58)
	env.fog_sun_scatter = 0.2
	env.fog_sky_affect = 0.0
	sun.directional_shadow_max_distance = 130.0
	Sound.loop(self, "wind", -17.0, 80.0)
	_fence(62.0)
	var tint := Color(1.25, 0.92, 0.62)
	_ground([["aerial_beach_01", 4.0, tint], ["sand_03", 3.0, Color(1.35, 1.12, 0.86)], ["gravel_ground_01", 2.5, Color(1.5, 1.15, 0.8)]], func(x, z):
		var c := smoothstep(5.0, 10.0, Vector2(x, z).distance_to(CAMP) + _noise.get_noise_2d(x * 8.0, z * 8.0) * 4.0)
		if c < 1.0: return [1, 2, (1.0 - c) * 0.35]
		return [0, 1, clampf(0.35 + _noise.get_noise_2d(x * 2.0, z * 2.0) * 1.6, 0.0, 1.0)])
	_far_sand()
	var rocks := [[-9.0, 33.0, 20.0, 1.3], [26.0, 12.0, 110.0, 2.4], [-30.0, -6.0, 250.0, 2.8], [8.0, -34.0, 60.0, 2.2], [-14.0, -44.0, 170.0, 3.0], [44.0, -22.0, 300.0, 2.8]]
	for r in rocks:
		prop("namaqualand_boulder_02", r[0], r[1], r[2], r[3], -0.3 * r[3])
		prop("namaqualand_boulder_04", r[0] + 2.6 * r[3], r[1] + 1.2, r[2] * 2.0, r[3] * 0.7, -0.2)
	var free := func(x, z) -> bool: return rocks.all(func(r): return Vector2(x - r[0], z - r[1]).length() > 2.5) and Vector2(x, z).distance_to(CAMP) > 7.5
	plants("wild_rooibos_bush", spread(150, 4.0, 90.0, 1.4, func(x, z): return free.call(x, z) and _noise.get_noise_2d(x * 2.0, z * 2.0) > 0.12), Vector2(0.7, 1.5), 0.0, 110.0, Color(1.2, 1.1, 0.8))
	plants("quiver_tree_02", PackedVector3Array([at(-7.5, 38.0, -0.1), at(21.5, 15.0, -0.1), at(-26.5, -9.0, -0.1), at(11.0, -31.0, -0.1), at(-48.0, 14.0, -0.1), at(40.0, 30.0, -0.1)]), Vector2(2.4, 3.4), 0.1)
	grass(80.0, 1.6, Vector2(0.3, 0.75), Color(0.5, 0.4, 0.2), Color(0.86, 0.74, 0.46), func(x, z): return smoothstep(0.1, 0.3, _noise.get_noise_2d(x * 2.0, z * 2.0)) * 0.7 if free.call(x, z) else 0.0, 1.8, 80.0)
	# a little camp at the door
	room.door("kitchen", at(0.0, 49.0), 180.0, true)
	var wood: Material = room.mat("weathered_brown_planks", 1.4, Color(0.8, 0.7, 0.6))
	var c := Vector3(-5.0, _sand(-5, 45), 45.0)
	var tops := []
	for p in [Vector3(-2, 2.5, -1.6), Vector3(2, 2.35, -1.6), Vector3(2, 2.1, 1.6), Vector3(-2, 2.25, 1.6)]:
		_pole(c + Vector3(p.x, -0.4, p.z), c + p, 0.045, wood)
		tops.append(c + p)
	var canvas: StandardMaterial3D = room.mat("white_plaster_02", 1.1, Color(0.82, 0.7, 0.52)).duplicate()
	canvas.cull_mode = BaseMaterial3D.CULL_DISABLED
	canvas.backlight_enabled = true
	canvas.backlight = Color(0.5, 0.4, 0.28)
	var grid := func(i: int, j: int) -> Vector3:    # the cloth sags between its poles
		var u := i / 8.0
		var v := j / 8.0
		return (tops[0] as Vector3).lerp(tops[1], u).lerp((tops[3] as Vector3).lerp(tops[2], u), v) + Vector3.DOWN * 0.34 * sin(PI * u) * sin(PI * v) + Vector3.DOWN * 0.06 * absf(sin(u * 12.0)) * (1.0 - absf(v - 0.5) * 2.0)
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in 8: for j in 8: for o in [[0, 0], [1, 0], [1, 1], [0, 0], [1, 1], [0, 1]]: st.add_vertex(grid.call(i + o[0], j + o[1]))
	st.index()
	st.generate_normals()
	var cloth := MeshInstance3D.new()
	cloth.mesh = st.commit()
	cloth.material_override = canvas
	add_child(cloth)
	prop("painted_wooden_bench", -5.0, 45.9, 180.0)
	_pair(-5.0, 45.9, 0.45, 180.0, 0.27, 0.05)
	prop("wooden_crate_02", -6.4, 44.6, 20.0)
	prop("wooden_lantern_01", -6.4, 44.6, 0.0, 0.7, 0.46, false)
	for j in [[-3.4, 46.2, 20.0], [-3.0, 46.5, 75.0]]: prop("metal_jerrycan", j[0], j[1], j[2])
	room.ball = room.thing("football", "football_inflated", at(1.5, 41.5), 0.111, 0.43)
	vehicle = Vehicle.make("buggy", self, at(4.6, 44.5), 20.0)

## Sand beyond the ground we can walk on, out to the horizon.
func _far_sand() -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	const N := 360
	const RINGS := 72
	var v := []
	for j in RINGS:
		var r := 118.0 * pow(22.0, float(j) / (RINGS - 1))
		for i in N:
			var a := TAU * i / N
			var p := Vector2(sin(a), cos(a)) * r
			# far out the rings are wider apart than a dune is long: there the sand is a slow swell, not single crests
			var slow := 6.0 + 13.0 * _noise.get_noise_2d(p.x * 0.05, p.y * 0.05)
			v.append(Vector3(p.x, lerpf(_sand(p.x, p.y), slow, smoothstep(122.0, 210.0, r)) - (0.5 if j < 2 else 0.0) + smoothstep(300.0, 2000.0, r) * 24.0, p.y))
	for p in v: st.add_vertex(p)
	for j in RINGS - 1: for i in N:
		var k := (i + 1) % N
		for q in [j * N + i, j * N + k, (j + 1) * N + i, j * N + k, (j + 1) * N + k, (j + 1) * N + i]: st.add_index(q)
	st.generate_normals()
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(0.66, 0.46, 0.28)
	m.roughness = 1.0
	m.metallic_specular = 0.1
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	mi.material_override = m
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)

# ---------------------------------------------------------------- the space deck

const NOISE3 := """
float h3(vec3 p) { p = fract(p * 0.3183099 + 0.1); p *= 17.0; return fract(p.x * p.y * p.z * (p.x + p.y + p.z)); }
float n3(vec3 p) {
	vec3 i = floor(p); vec3 f = fract(p); f = f * f * (3.0 - 2.0 * f);
	return mix(mix(mix(h3(i), h3(i + vec3(1,0,0)), f.x), mix(h3(i + vec3(0,1,0)), h3(i + vec3(1,1,0)), f.x), f.y),
		mix(mix(h3(i + vec3(0,0,1)), h3(i + vec3(1,0,1)), f.x), mix(h3(i + vec3(0,1,1)), h3(i + vec3(1,1,1)), f.x), f.y), f.z);
}
float fbm(vec3 p, int times) { float a = 0.5; float s = 0.0; for (int i = 0; i < times; i++) { s += a * n3(p); p = p * 2.03 + 7.1; a *= 0.5; } return s; }
"""

const STARS := """shader_type sky;
uniform vec3 base;
uniform float haze;
uniform float many;
""" + NOISE3 + """
float star(vec3 d, float size, float keep) {
	vec3 q = d * size;
	vec3 c = floor(q);
	float h = h3(c);
	if (h < keep) return 0.0;
	vec3 o = vec3(h3(c + 3.1), h3(c + 7.7), h3(c + 5.3)) * 0.6 + 0.2;
	return smoothstep(0.16, 0.0, length(q - c - o)) * pow((h - keep) / (1.0 - keep), 3.0);
}
void sky() {
	vec3 d = EYEDIR;
	vec3 pole = normalize(vec3(0.5, 0.75, 0.35));
	float band = exp(-pow(dot(d, pole) * 3.2, 2.0));
	float cloud = fbm(d * 3.0, 5);
	vec3 c = base;
	c += mix(vec3(0.05, 0.07, 0.16), vec3(0.3, 0.2, 0.22), cloud) * band * smoothstep(0.35, 0.75, cloud) * haze;
	c *= 1.0 - 0.75 * band * smoothstep(0.5, 0.7, fbm(d * 6.0 + 4.0, 4)) * step(0.01, haze);
	float s = star(d, 90.0, 0.985 - many) * 2.2 + star(d, 170.0, 0.97 - many - 0.05 * band * haze) * 1.0;
	float warm = h3(floor(d * 90.0) + 1.0);
	c += s * mix(vec3(0.7, 0.82, 1.0), vec3(1.0, 0.82, 0.62), warm) * 2.0;
	COLOR = c;
}"""

func _stars(base: Color, haze: float, many: float) -> void:
	env = Environment.new()
	env.background_mode = Environment.BG_SKY
	env.sky = Sky.new()
	var m := ShaderMaterial.new()
	m.shader = Shader.new()
	m.shader.code = STARS
	m.set_shader_parameter("base", Vector3(base.r, base.g, base.b))
	m.set_shader_parameter("haze", haze)
	m.set_shader_parameter("many", many)
	env.sky.sky_material = m
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.tonemap_mode = Environment.TONE_MAPPER_AGX
	env.ssao_enabled = true
	env.ssr_enabled = true
	env.glow_enabled = true
	env.glow_intensity = 0.7
	env.glow_hdr_threshold = 1.0
	env.adjustment_enabled = true
	env.adjustment_saturation = 1.1
	env.adjustment_contrast = 1.06
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)
	sun = DirectionalLight3D.new()
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 40.0
	add_child(sun)

## A round of invisible walls that also stops a ball.
func _ring_wall(r: float, high: float) -> void:
	var b := StaticBody3D.new()
	for i in 32:
		var c := CollisionShape3D.new()
		c.shape = BoxShape3D.new()
		c.shape.size = Vector3(TAU * r / 32.0 + 0.3, high, 0.4)
		var a := TAU * i / 32.0
		c.transform = Transform3D(Basis(Vector3.UP, a), Vector3(sin(a), 0, cos(a)) * (r + 0.2) + Vector3.UP * (high / 2.0 - 0.5))
		b.add_child(c)
	add_child(b)

func _space() -> void:
	const R := 8.6
	_edge = R
	_stars(Color(0.0012, 0.0016, 0.004), 0.5, 0.0)
	env.ambient_light_color = Color(0.35, 0.5, 0.8)
	env.ambient_light_energy = 0.14
	env.tonemap_exposure = 1.25
	var to_sun := Vector3(0.72, 0.42, -0.3).normalized()
	sun.look_at_from_position(to_sun, Vector3.ZERO)
	sun.light_color = Color(1.0, 0.97, 0.92)
	sun.light_energy = 2.3
	sun.light_angular_distance = 0.3
	sun.light_specular = 0.08       # low over the floor: more than this burns the plates out
	Sound.loop(self, "hum", -30.0, 30.0)
	_make_planet(to_sun)
	for i in 34:
		var rock: Node3D = room.prop(["moon_rock_01", "moon_rock_03", "moon_rock_05"][i % 3], Vector3.ZERO, 0.0, 1.0, false)
		var a := rnd(0, TAU)
		var far := rnd(26.0, 150.0)
		rock.position = Vector3(sin(a) * far, rnd(-0.28, 0.5) * far, cos(a) * far)
		rock.scale = Vector3.ONE * rnd(12.0, 60.0) * (0.6 + far / 60.0)      # the scans are of stones as big as a fist
		rock.rotation = Vector3(rnd(0, TAU), rnd(0, TAU), 0)
		for m: MeshInstance3D in rock.find_children("*", "MeshInstance3D", true, false):
			m.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			m.visible = not "LOD" in m.name or "LOD0" in m.name
		_drift.append([rock, Vector3(rnd(-1, 1), rnd(-1, 1), rnd(-1, 1)).normalized(), rnd(0.02, 0.12)])
	var plate: Material = room.mat("metal_plate_02", 2.4, Color(0.5, 0.55, 0.62), 0.9)
	var hull: Material = room.mat("blue_metal_plate", 2.6, Color(1.6, 1.5, 1.4), 0.8)
	var dark: Material = room.flat(Color(0.035, 0.04, 0.05), 0.4, 0.7)
	var white: Material = room.flat(Color(0.75, 0.77, 0.8), 0.4, 0.1)
	var line: Material = room.flat(Color(0.12, 0.6, 1.0), 0.3, 0.0, 4.0)
	_round(R + 0.7, R + 0.7, 0.25, Vector3.DOWN * 0.25, plate)
	_round(R - 2.5, R + 0.7, 1.4, Vector3.DOWN * 1.65, hull)
	_round(1.4, R - 2.5, 1.6, Vector3.DOWN * 3.25, dark)
	room._solid(self, Vector3(20, 0.5, 20), Vector3.DOWN * 0.25)
	_torus(R + 0.35, 0.05, Vector3.UP * 0.03, line)
	_torus(3.15, 0.018, Vector3.UP * 0.006, line)
	_torus(R + 0.7, 0.14, Vector3.DOWN * 0.12, dark)
	# a dome of glass between ribs
	var glass := ShaderMaterial.new()
	glass.shader = Shader.new()
	glass.shader.code = """shader_type spatial;
render_mode unshaded, blend_add, cull_disabled, depth_draw_never, shadows_disabled;
void fragment() {
	float f = pow(1.0 - abs(dot(normalize(NORMAL), normalize(VIEW))), 4.0);
	ALBEDO = vec3(0.35, 0.55, 0.8) * (0.004 + f * 0.16);
}"""
	var dome := MeshInstance3D.new()
	dome.mesh = SphereMesh.new()
	dome.mesh.radius = R + 0.4
	dome.mesh.height = 10.4
	dome.mesh.is_hemisphere = false
	dome.mesh.radial_segments = 64
	dome.material_override = glass
	add_child(dome)
	for i in 12:
		var a := TAU * (i + 0.5) / 12.0
		var rib := func(u: float) -> Vector3: return Vector3(sin(a) * cos(u) * (R + 0.4), sin(u) * 5.2, cos(a) * cos(u) * (R + 0.4))
		for k in 12: _pole(rib.call(k / 12.0 * 1.45), rib.call((k + 1) / 12.0 * 1.45), 0.05, dark)
	for u in [0.55, 1.0]: _torus(cos(u) * (R + 0.4), 0.035, Vector3.UP * sin(u) * 5.2, dark)
	_round(0.9, 1.1, 0.18, Vector3.UP * 5.08, dark)
	_torus(0.8, 0.03, Vector3.UP * 5.06, line)
	_ring_wall(R, 6.0)
	for i in 24:     # handrail
		var a := TAU * i / 24.0
		var b := TAU * (i + 1) / 24.0
		var q := func(g: float, y: float) -> Vector3: return Vector3(sin(g) * (R - 0.1), y, cos(g) * (R - 0.1))
		if absf(angle_difference(a, 0.0)) < 0.2 or absf(angle_difference(b, 0.0)) < 0.2: continue
		_pole(q.call(a, 0.0), q.call(a, 1.0), 0.02, dark)
		_pole(q.call(a, 1.02), q.call(b, 1.02), 0.028, white)
	# what we are part of: an arm to the rest of the station, and its panels
	_pole(Vector3(0, -0.6, R), Vector3(0, -0.6, 46), 1.1, hull)
	for z in range(12, 46, 4): _torus(1.16, 0.09, Vector3(0, -0.6, z), dark, Vector3(PI / 2, 0, 0))
	_round(4.2, 4.2, 7.0, Vector3(0, -4.0, 48), hull)
	_round(4.2, 1.2, 2.0, Vector3(0, 3.0, 48), white)
	for w in 12: _pole(Vector3(sin(TAU * w / 12.0) * 4.22, -0.2, 48 + cos(TAU * w / 12.0) * 4.22), Vector3(sin(TAU * w / 12.0) * 4.22, 0.5, 48 + cos(TAU * w / 12.0) * 4.22), 0.22, room.flat(Color(1.0, 0.8, 0.5), 0.3, 0.0, 3.0))
	var cells := ShaderMaterial.new()
	cells.shader = Shader.new()
	cells.shader.code = """shader_type spatial;
render_mode cull_disabled;
void fragment() {
	vec2 g = fract(UV * vec2(24.0, 8.0));
	float l = step(0.05, g.x) * step(0.05, g.y);
	ALBEDO = mix(vec3(0.5), vec3(0.015, 0.03, 0.11), l);
	METALLIC = 0.7; ROUGHNESS = 0.25;
}"""
	for s in [-1.0, 1.0]:
		_pole(Vector3(s * 1.0, -0.6, 30), Vector3(s * 24.0, -0.6, 30), 0.14, dark)
		for k in 2:
			var p := MeshInstance3D.new()
			p.mesh = QuadMesh.new()
			p.mesh.size = Vector2(19, 5.6)
			p.material_override = cells
			p.position = Vector3(s * 14.0, -0.6, 30.0 + (k * 2 - 1) * 3.1)
			p.rotation = Vector3(-PI / 2 + 0.35, 0, 0)
			add_child(p)
	# the way in
	var port := Node3D.new()
	add_child(port)
	for x in [-1.35, 1.35]: room.box(Vector3(1.6, 2.9, 0.7), Vector3(x, 1.45, R - 0.45), hull, false)
	room.box(Vector3(1.1, 0.75, 0.7), Vector3(0, 2.53, R - 0.45), hull, false)
	room.box(Vector3(4.4, 0.12, 0.9), Vector3(0, 2.95, R - 0.45), dark, false)
	room.box(Vector3(4.1, 0.03, 0.04), Vector3(0, 2.84, R - 0.82), line, false)
	room._solid(self, Vector3(4.3, 3.0, 0.8), Vector3(0, 1.5, R - 0.4))
	room.door("lounge", Vector3(0, 0, R - 0.86), 180.0)
	for i in 4: _console([62.0, 118.0, 242.0, 298.0][i], i, dark, white)
	for s in [-1.0, 1.0]:        # two benches look out over the planet, a pair of chairs looks in
		var a: float = PI + s * 0.42
		var c := Vector3(sin(a), 0, cos(a)) * 5.9
		var bench := Node3D.new()
		bench.position = c
		bench.rotation.y = a
		add_child(bench)
		_bench(bench, white, dark, line)
		for k in [-0.5, 0.5]: room._seat(c + Basis(Vector3.UP, a) * Vector3(k, 0, 0.0), rad_to_deg(a))
	for s in [-1.0, 1.0]:
		var at_ := Vector3(s * 2.1, 0, 2.4)
		room.prop("modern_arm_chair_01", at_, 180.0 + s * 30.0, 1.0)
		room._seat(at_ + Basis(Vector3.UP, deg_to_rad(180.0 + s * 30.0)) * Vector3(0, 0, 0.15), 180.0 + s * 30.0)
	room.prop("potted_plant_02", Vector3(-2.75, 0, R - 1.2))
	room.prop("potted_plant_01", Vector3(2.8, 0, R - 1.25))
	_map_table(dark, line)
	for p in [Vector3(0, 4.2, 0), Vector3(0, 2.4, R - 1.6)]:
		var l := OmniLight3D.new()
		l.position = p
		l.light_color = Color(0.75, 0.87, 1.0)
		l.light_energy = 1.1
		l.omni_range = 10.0
		l.shadow_enabled = p.x == 0.0 and p.z == 0.0
		add_child(l)
	var probe := ReflectionProbe.new()
	probe.size = Vector3(20, 8, 20)
	probe.position.y = 2.0
	probe.intensity = 0.8
	add_child(probe)
	room.ball = room.thing("football", "football_inflated", Vector3(1.6, 0, -2.2), 0.111, 0.43)

func _torus(r: float, thick: float, p: Vector3, m: Material, turn := Vector3.ZERO) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = TorusMesh.new()
	mi.mesh.inner_radius = r - thick
	mi.mesh.outer_radius = r + thick
	mi.mesh.rings = 96
	mi.mesh.ring_segments = 10
	mi.material_override = m
	mi.position = p
	mi.rotation = turn
	add_child(mi)
	return mi

func _bench(in_: Node3D, white: Material, dark: Material, line: Material) -> void:
	for b in [[Vector3(2.1, 0.12, 0.55), Vector3(0, 0.39, 0), room.flat(Color(0.12, 0.13, 0.15), 0.7)], [Vector3(2.1, 0.5, 0.1), Vector3(0, 0.68, -0.3), room.flat(Color(0.12, 0.13, 0.15), 0.7)],
			[Vector3(2.2, 0.28, 0.5), Vector3(0, 0.19, -0.05), white], [Vector3(2.1, 0.02, 0.02), Vector3(0, 0.06, 0.21), line], [Vector3(2.24, 0.05, 0.6), Vector3(0, 0.025, -0.05), dark]]:
		var m := MeshInstance3D.new()
		m.mesh = BoxMesh.new()
		m.mesh.size = b[0]
		m.position = b[1]
		m.material_override = b[2]
		in_.add_child(m)
	room._solid(in_, Vector3(2.2, 0.9, 0.5), Vector3(0, 0.45, -0.12))

const SCREEN := """shader_type spatial;
render_mode unshaded;
uniform float seed;
void fragment() {
	vec2 p = UV * vec2(1.6, 1.0);
	float t = TIME * 0.5 + seed * 10.0;
	vec2 g = abs(fract(p * 8.0) - 0.5);
	float c = smoothstep(0.47, 0.5, max(g.x, g.y)) * 0.12;
	for (int i = 0; i < 3; i++) {
		float y = 0.35 + 0.14 * sin(p.x * (5.0 + float(i) * 3.0 + seed) + t * (1.0 + float(i))) * sin(p.x * 2.0 + t * 0.3);
		c += smoothstep(0.012, 0.0, abs(p.y - y)) * (1.0 - 0.3 * float(i));
	}
	float bar = step(p.y, 0.95) * step(0.95 - 0.28 * abs(sin(floor(p.x * 14.0) * 2.3 + floor(t * 3.0) * 0.6 + seed)), p.y) * step(0.25, fract(p.x * 14.0));
	ALBEDO = vec3(0.004, 0.02, 0.04) + vec3(0.1, 0.62, 1.0) * c * 1.6 + vec3(1.0, 0.55, 0.14) * bar * 0.7;
}"""

func _screen(size: Vector2, seed_: float) -> MeshInstance3D:
	var q := MeshInstance3D.new()
	q.mesh = QuadMesh.new()
	q.mesh.size = size
	var m := ShaderMaterial.new()
	m.shader = Shader.new()
	m.shader.code = SCREEN
	m.set_shader_parameter("seed", seed_)
	q.material_override = m
	return q

func _console(turn: float, i: int, dark: Material, white: Material) -> void:
	var a := deg_to_rad(turn)
	var n := Node3D.new()
	n.position = Vector3(sin(a), 0, cos(a)) * 7.35
	n.rotation.y = a + PI        # its screen looks to the middle
	add_child(n)
	for b in [[Vector3(1.7, 0.85, 0.5), Vector3(0, 0.425, -0.05), white, 0.0], [Vector3(1.8, 0.06, 0.8), Vector3(0, 0.9, 0.08), dark, 0.25], [Vector3(1.5, 0.75, 0.05), Vector3(0, 1.42, -0.3), dark, -0.18]]:
		var m := MeshInstance3D.new()
		m.mesh = BoxMesh.new()
		m.mesh.size = b[0]
		m.position = b[1]
		m.rotation.x = b[3]
		m.material_override = b[2]
		n.add_child(m)
	var s := _screen(Vector2(1.42, 0.67), i * 1.7)
	s.position = Vector3(0, 1.425, -0.268)
	s.rotation.x = -0.18
	n.add_child(s)
	var caps := MultiMeshInstance3D.new()
	caps.multimesh = MultiMesh.new()
	caps.multimesh.transform_format = MultiMesh.TRANSFORM_3D
	caps.multimesh.use_colors = true
	caps.multimesh.mesh = BoxMesh.new()
	caps.multimesh.mesh.size = Vector3(0.05, 0.018, 0.04)
	caps.multimesh.instance_count = 60
	for k in 60:
		caps.multimesh.set_instance_transform(k, Transform3D(Basis(Vector3.RIGHT, 0.25), Vector3(-0.72 + 0.076 * (k % 20), 0.94 - 0.02 * (k / 20), 0.1 + 0.08 * (k / 20))))
		caps.multimesh.set_instance_color(k, [Color(0.1, 0.5, 0.9), Color(0.9, 0.45, 0.08), Color(0.3, 0.33, 0.38), Color(0.3, 0.33, 0.38), Color(0.6, 0.65, 0.7)][_rng.randi() % 5])
	var km := StandardMaterial3D.new()
	km.vertex_color_use_as_albedo = true
	km.emission_enabled = true
	km.emission = Color(0.12, 0.12, 0.12)
	caps.material_override = km
	n.add_child(caps)
	var l := OmniLight3D.new()
	l.position = Vector3(0, 1.4, 0.35)
	l.light_color = Color(0.3, 0.65, 1.0)
	l.light_energy = 0.6
	l.omni_range = 3.0
	n.add_child(l)
	room._solid(n, Vector3(1.8, 1.6, 0.7), Vector3(0, 0.8, 0))

## In the middle of the deck: a small copy of the planet floats over a table.
func _map_table(dark: Material, line: Material) -> void:
	_round(0.75, 0.6, 0.8, Vector3.ZERO, dark)
	_round(0.82, 0.82, 0.06, Vector3.UP * 0.8, dark)
	_torus(0.72, 0.018, Vector3.UP * 0.87, line)
	_post(Vector3.DOWN * 1.8 + Vector3.UP * 0.86, 0.82)
	var s := MeshInstance3D.new()
	s.mesh = SphereMesh.new()
	s.mesh.radius = 0.42
	s.mesh.height = 0.84
	var m := ShaderMaterial.new()
	m.shader = Shader.new()
	m.shader.code = "shader_type spatial;\nrender_mode unshaded, blend_add, depth_draw_never, shadows_disabled;\nvarying vec3 o;\n" + NOISE3 + """
void vertex() { o = normalize(VERTEX); }
void fragment() {
	float a = TIME * 0.12;
	vec3 p = vec3(o.x * cos(a) - o.z * sin(a), o.y, o.x * sin(a) + o.z * cos(a));
	float land = smoothstep(0.48, 0.52, fbm(p * 2.2 + 11.0, 5));
	vec2 g = abs(fract(vec2(atan(p.z, p.x) / TAU * 18.0, p.y * 6.0)) - 0.5);
	float grid = smoothstep(0.46, 0.5, max(g.x, g.y));
	float rim = pow(1.0 - max(dot(NORMAL, VIEW), 0.0), 2.0);
	ALBEDO = vec3(0.1, 0.6, 1.0) * (0.05 + land * 0.5 + grid * 0.22 + rim * 0.8) * (0.85 + 0.15 * sin(FRAGCOORD.y * 1.5));
}"""
	s.material_override = m
	s.position.y = 1.45
	add_child(s)

func _make_planet(to_sun: Vector3) -> void:
	_planet = MeshInstance3D.new()
	_planet.mesh = SphereMesh.new()
	_planet.mesh.radius = 420.0
	_planet.mesh.height = 840.0
	_planet.mesh.radial_segments = 160
	_planet.mesh.rings = 80
	_planet.position = Vector3(-110, -330, -570)
	_planet.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var m := ShaderMaterial.new()
	m.shader = Shader.new()
	m.shader.code = "shader_type spatial;\nrender_mode unshaded, shadows_disabled;\nuniform vec3 to_sun;\nvarying vec3 o;\nvarying vec3 n;\n" + NOISE3 + """
void vertex() { o = normalize(VERTEX); n = normalize(mat3(MODEL_MATRIX) * NORMAL); }
void fragment() {
	vec3 view = normalize((INV_VIEW_MATRIX * vec4(VIEW, 0.0)).xyz);
	float high = fbm(o * 3.1 + 2.0, 9) + 0.18 * fbm(o * 14.0, 5) - 0.09;
	float land = smoothstep(0.5, 0.512, high);
	float dry = fbm(o * 5.0 + 20.0, 5);
	vec3 ground = mix(vec3(0.035, 0.07, 0.025), vec3(0.3, 0.2, 0.1), smoothstep(0.38, 0.6, dry));
	ground = mix(ground, vec3(0.22, 0.19, 0.16), smoothstep(0.58, 0.7, high));
	ground = mix(ground, vec3(0.8), smoothstep(0.74, 0.84, abs(o.y) + 0.1 * dry));
	vec3 sea = mix(vec3(0.006, 0.03, 0.09), vec3(0.015, 0.1, 0.15), smoothstep(0.42, 0.5, high));
	vec3 c = mix(sea, ground, land);
	vec3 w = o + 0.06 * vec3(fbm(o * 5.0, 4), fbm(o * 5.0 + 9.0, 4), fbm(o * 5.0 + 4.0, 4));
	float cloud = smoothstep(0.5, 0.74, fbm(w * vec3(4.0, 7.0, 4.0) + TIME * 0.002, 8));
	float shade = smoothstep(0.5, 0.74, fbm((w + to_sun * 0.006) * vec3(4.0, 7.0, 4.0) + TIME * 0.002, 5));
	c *= 1.0 - 0.5 * shade;
	float lit = dot(n, to_sun);
	float day = smoothstep(-0.06, 0.25, lit);
	float glint = pow(max(dot(reflect(-to_sun, n), view), 0.0), 60.0) * (1.0 - land) * (1.0 - cloud);
	c = mix(c, vec3(0.82, 0.84, 0.87), cloud);
	c = c * max(lit, 0.0) * 1.9 + vec3(1.0, 0.8, 0.5) * glint * 0.8;
	c = mix(c, c * vec3(1.6, 0.75, 0.4), exp(-pow(lit * 9.0, 2.0)) * 0.7);
	float town = smoothstep(0.62, 0.8, fbm(o * 60.0, 3)) * land * smoothstep(0.52, 0.35, dry);
	c += vec3(1.0, 0.62, 0.25) * town * (1.0 - day) * (1.0 - cloud) * 1.2;
	float rim = pow(1.0 - max(dot(n, view), 0.0), 2.6);
	c += vec3(0.16, 0.42, 1.0) * rim * day * 1.5;
	ALBEDO = c;
}"""
	m.set_shader_parameter("to_sun", to_sun)
	_planet.material_override = m
	add_child(_planet)
	var air := MeshInstance3D.new()
	air.mesh = SphereMesh.new()
	air.mesh.radius = 434.0
	air.mesh.height = 868.0
	air.mesh.radial_segments = 160
	air.mesh.rings = 80
	air.position = _planet.position
	air.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var am := ShaderMaterial.new()
	am.shader = Shader.new()
	am.shader.code = """shader_type spatial;
render_mode unshaded, blend_add, cull_front, depth_draw_never, shadows_disabled;
uniform vec3 to_sun;
varying vec3 n;
void vertex() { n = normalize(mat3(MODEL_MATRIX) * NORMAL); }
void fragment() {
	vec3 view = normalize((INV_VIEW_MATRIX * vec4(VIEW, 0.0)).xyz);
	float d = clamp(-dot(n, view), 0.0, 1.0);      // 0 at the outer edge
	ALBEDO = vec3(0.2, 0.5, 1.0) * pow(clamp(d / 0.26, 0.0, 1.0), 3.0) * smoothstep(-0.25, 0.4, dot(n, to_sun)) * 1.1;
}"""
	am.set_shader_parameter("to_sun", to_sun)
	air.material_override = am
	add_child(air)

# ---------------------------------------------------------------- the terminal

const BLUE := Color("#39c6ff")
const SAID: Array[String] = ["* now talking in #general", "<ada> the build is green", "<bram> shipping it", "* cleo joined #general", "<cleo> who left the kettle on", "<ada> not me, probably",
	"* topic: text first, forever", "<bot> 214 tests, 0 failures", "<dario> see you at the campfire", "* esi is now known as esi|lunch", "<bram> the dunes are open", "<ada> /room0", "<bot> keys rotated, 9 members",
	"<cleo> voice note on the wall", "<dario> looks good to me", "* mode +E2E #general", "<esi> back", "<bram> rebase and push"]

## What the floating panels show: lines as the channel has them, oldest first.
func lines(list: Array) -> void:
	for i in _panels.size():
		var v: SubViewport = _panels[i].get_meta("view")
		var l: RichTextLabel = v.get_child(1)
		l.clear()
		for k in 22:
			var t: String = list[posmod(list.size() - 22 + k - i * 5, list.size())] if list else ""
			l.push_color(Color(0.62, 0.48, 1.0) if t.begins_with("*") else Color(0.22, 0.78, 1.0))
			var who: String = t.get_slice("> ", 0) + "> " if t.begins_with("<") and "> " in t else ""
			l.add_text(who)
			l.pop()
			l.push_color(Color(0.5, 0.4, 0.85) if t.begins_with("*") else Color(0.72, 0.92, 1.0))
			l.add_text(t.trim_prefix(who) + "\n")
			l.pop()
		v.render_target_update_mode = SubViewport.UPDATE_ONCE

func _terminal() -> void:
	_stars(Color(0.0012, 0.002, 0.005), 0.0, -0.004)
	env.ambient_light_color = Color(0.45, 0.65, 1.0)
	env.ambient_light_energy = 0.3
	env.tonemap_exposure = 1.2
	env.ssr_max_steps = 96
	env.fog_enabled = true
	env.fog_light_color = Color(0.004, 0.018, 0.035)
	env.fog_density = 0.012
	env.fog_sky_affect = 0.0
	sun.light_color = Color(0.5, 0.75, 1.0)
	sun.light_energy = 0.7
	sun.light_specular = 0.0
	sun.rotation_degrees = Vector3(-50, 40, 0)
	_fence(26.0)
	room._solid(self, Vector3(120, 0.5, 120), Vector3.DOWN * 0.25)
	Sound.loop(self, "hum", -22.0, 40.0)
	var f := MeshInstance3D.new()
	f.mesh = PlaneMesh.new()
	f.mesh.size = Vector2(700, 700)
	var m := ShaderMaterial.new()
	m.shader = Shader.new()
	m.shader.code = """shader_type spatial;
uniform vec3 glow : source_color;
varying vec3 w;
float line(vec2 p, float wide) {
	vec2 g = abs(fract(p - 0.5) - 0.5);
	vec2 d = fwidth(p);
	vec2 a = 1.0 - smoothstep(vec2(wide), vec2(wide) + d * 1.5, g);
	a *= min(vec2(1.0), vec2(wide * 2.0) / max(d, vec2(1e-5)) + 0.15);
	return max(a.x, a.y);
}
void vertex() { w = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz; }
void fragment() {
	float r = length(w.xz);
	float pulse = pow(0.5 + 0.5 * sin(r * 0.32 - TIME * 1.7), 6.0);
	float big = line(w.xz * 0.5, 0.008);
	float small = line(w.xz * 2.0, 0.012) * smoothstep(16.0, 3.0, r);
	float near = smoothstep(170.0, 4.0, r);
	ALBEDO = vec3(0.006, 0.01, 0.016);
	ROUGHNESS = 0.16 + 0.25 * small;
	METALLIC = 0.0;
	SPECULAR = 0.6;
	EMISSION = glow * (big * (0.35 + 1.9 * pulse) + small * (0.04 + 0.25 * pulse)) * near;
}"""
	m.set_shader_parameter("glow", BLUE)
	f.material_override = m
	f.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(f)
	_wire_hills()
	# the cursor
	_cursor = room.flat(Color(0.07, 0.62, 1.0), 0.3, 0.0, 3.0)
	_cursor.albedo_color = Color(0.01, 0.04, 0.07)
	var b: MeshInstance3D = room.box(Vector3(2.3, 5.2, 0.8), Vector3(0, 2.95, -4.0), _cursor)
	b.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	var dark: Material = room.flat(Color(0.012, 0.016, 0.022), 0.22, 0.6)
	room.box(Vector3(3.4, 0.16, 1.9), Vector3(0, 0.08, -4.0), dark)
	room.box(Vector3(2.9, 0.16, 1.4), Vector3(0, 0.24, -4.0), dark)
	_cursor_light = OmniLight3D.new()
	_cursor_light.position = Vector3(0, 3.0, -2.6)
	_cursor_light.light_color = BLUE
	_cursor_light.omni_range = 26.0
	_cursor_light.omni_attenuation = 1.2
	_cursor_light.light_size = 1.0
	_cursor_light.light_specular = 0.0
	_cursor_light.shadow_enabled = true
	add_child(_cursor_light)
	for i in 4:
		var a: float = deg_to_rad([38.0, 322.0, 76.0, 284.0][i])
		var p := Vector3(sin(a) * 5.2, 0, -4.0 + cos(a) * 5.2)
		var cube: MeshInstance3D = room.box(Vector3(0.62, 0.44, 0.62), p + Vector3.UP * 0.22, dark)
		cube.rotation.y = a
		var edge: MeshInstance3D = room.box(Vector3(0.64, 0.02, 0.64), p + Vector3.UP * 0.03, room.flat(BLUE, 0.3, 0.0, 2.0), false)
		edge.rotation.y = a
		room._seat(p - Vector3(sin(a), 0, cos(a)) * 0.1, rad_to_deg(a) + 180.0)
	var glass := Shader.new()
	glass.code = """shader_type spatial;
render_mode unshaded, cull_disabled, shadows_disabled;
uniform sampler2D text : source_color, filter_linear_mipmap;
uniform float seed;
uniform float roll;
void fragment() {
	vec2 uv = UV;
	uv.y = fract(uv.y + TIME * 0.012 * roll);
	vec3 c = textureLod(text, uv, 0.0).rgb;
	vec3 soft = textureLod(text, uv, 2.5).rgb + textureLod(text, uv, 4.0).rgb;
	float scan = 0.82 + 0.18 * sin(UV.y * 900.0);
	float bar = smoothstep(0.06, 0.0, abs(fract(UV.y - TIME * 0.11 + seed) - 0.5));
	vec2 e = abs(UV - 0.5) * 2.0;
	float frame = smoothstep(0.985, 0.992, max(e.x, e.y));
	ALBEDO = (c * 1.7 + soft * 0.45) * scan * (0.9 + 0.3 * bar) + vec3(0.02, 0.5, 0.9) * frame * 0.8 + vec3(0.0, 0.012, 0.022);
	ALPHA = clamp(0.5 + max(c.r, c.b) + frame, 0.0, 0.96);
}"""
	var mono := SystemFont.new()
	mono.font_names = PackedStringArray(["Menlo", "Consolas", "DejaVu Sans Mono", "monospace"])
	for i in 6:
		var v := SubViewport.new()
		v.size = Vector2i(768, 960)
		v.render_target_update_mode = SubViewport.UPDATE_ONCE
		add_child(v)
		var back := ColorRect.new()
		back.color = Color(0.0, 0.004, 0.01)
		back.size = v.size
		v.add_child(back)
		var l := RichTextLabel.new()
		l.position = Vector2(34, 24)
		l.size = Vector2(720, 920)
		l.scroll_active = false
		l.autowrap_mode = TextServer.AUTOWRAP_OFF
		l.add_theme_font_override("normal_font", mono)
		l.add_theme_font_size_override("normal_font_size", 30)
		v.add_child(l)
		var q := MeshInstance3D.new()
		q.mesh = QuadMesh.new()
		q.mesh.size = Vector2(4.0, 5.0)
		var pm := ShaderMaterial.new()
		pm.shader = glass
		pm.set_shader_parameter("text", v.get_texture())
		pm.set_shader_parameter("seed", i * 0.31)
		pm.set_shader_parameter("roll", float(i % 2))
		q.material_override = pm
		var a: float = deg_to_rad([-38.0, 36.0, -74.0, 72.0, -13.0, 14.0][i])
		q.position = Vector3(sin(a), 0, -cos(a)) * [11.5, 12.5, 15.0, 16.0, 21.0, 24.0][i] + Vector3(0, [3.4, 3.9, 4.6, 4.2, 6.4, 5.4][i], 0)
		q.set_meta("view", v)
		q.set_meta("at", q.position)
		add_child(q)
		_panels.append(q)
	lines(SAID)
	room.door("office", Vector3(0, 0, 13.0), 180.0, true)
	room.ball = room.thing("football", "football_inflated", Vector3(2.4, 0, 3.0), 0.111, 0.43)

func _wire_hills() -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_LINES)
	const N := 150
	const RINGS := 9
	var hill := func(i: int, j: int) -> Vector3:
		var a := TAU * i / N
		var r := 72.0 + j * 9.0
		var x := sin(a) * r
		var z := cos(a) * r
		return Vector3(x, (0.15 + absf(_noise.get_noise_2d(x * 1.6, z * 1.6)) * 2.4) * 15.0 * sin(PI * j / (RINGS - 0.0)), z)
	for j in RINGS + 1: for i in N:
		if j > 0: for k in [[i, j], [i + 1, j]]: st.add_vertex(hill.call(k[0] % N, k[1]))
		if j < RINGS: for k in [[i, j], [i, j + 1]]: st.add_vertex(hill.call(k[0], k[1]))
	_hills = MeshInstance3D.new()
	_hills.mesh = st.commit()
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.albedo_color = BLUE * 0.5
	m.disable_fog = true
	_hills.material_override = m
	add_child(_hills)
	# the same shape in black, so nearer hills hide the ones behind
	var fill := SurfaceTool.new()
	fill.begin(Mesh.PRIMITIVE_TRIANGLES)
	for j in RINGS: for i in N:
		for k in [[0, 0], [1, 0], [1, 1], [0, 0], [1, 1], [0, 1]]: fill.add_vertex(hill.call((i + k[0]) % N, j + k[1]) * Vector3(1.004, 0.99, 1.004) - Vector3(0, 0.12, 0))
	var mi := MeshInstance3D.new()
	mi.mesh = fill.commit()
	var dark := StandardMaterial3D.new()
	dark.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	dark.albedo_color = Color(0.002, 0.005, 0.01)
	dark.cull_mode = BaseMaterial3D.CULL_DISABLED
	dark.disable_fog = true
	mi.material_override = dark
	add_child(mi)

# ---------------------------------------------------------------- what moves

func _physics_process(delta: float) -> void:
	super(delta)
	if kind != "sea": return
	var i := 0
	for b: Node3D in _drift:
		i += 1
		b.position.y = water(b.position.x, b.position.z) - 0.1
		b.rotation.x = sin(_t * 0.9 + i) * 0.07
		b.rotation.z = cos(_t * 0.7 + i) * 0.07
	var v := vehicle.global_transform
	_water.set_shader_parameter("hull", Vector4(v.origin.x, v.origin.z, -v.basis.x.z, v.basis.z.z))

func _process(delta: float) -> void:
	super(delta)
	if _lamp: _lamp.rotation.y = _t * 0.45
	if kind == "space":
		for d in _drift: d[0].rotate(d[1], d[2] * delta)
		_planet.rotation.y = _t * 0.003
	if _cursor:
		var on := fmod(_t, 1.2) < 0.7
		_cursor.emission_energy_multiplier = lerpf(_cursor.emission_energy_multiplier, 2.3 if on else 0.08, 1.0 - exp(-30.0 * delta))
		_cursor_light.light_energy = _cursor.emission_energy_multiplier * 4.0
		var c := get_viewport().get_camera_3d()
		for i in _panels.size():
			var p := _panels[i]
			p.position.y = p.get_meta("at").y + sin(_t * 0.6 + i * 1.7) * 0.16
			if c: p.rotation.y = atan2(c.global_position.x - p.position.x, c.global_position.z - p.position.z)
