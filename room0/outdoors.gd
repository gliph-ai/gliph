class_name Outdoors extends Node3D
## The places outside: garden, beach, campfire. Ground by Terrain3D, sky and far trees from a photo,
## near trees and plants from scans (slim-plants.py), grass, water and fire from code.
## Everything stands on `ground(x, z)`, so it is the same for everyone.

const SIDE := 256                # metres, and half a metre between two points of the ground
var room                         # main.gd, for chairs, balls and furniture
var kind := ""
var sun: DirectionalLight3D
var env: Environment
var _noise := FastNoiseLite.new()
var _rng := RandomNumberGenerator.new()
var _parts := {}                 # plant -> [Mesh, ...], one for each different one in the file
var _flicker: OmniLight3D
var _edge := 0.0
var _t := 0.0
var _terrain: Terrain3D
var _seen_by: Camera3D
var _water: ShaderMaterial
var _glow := 3.4                 # how bright the fire is

func build() -> void:
	_noise.seed = 4
	_noise.frequency = 0.02
	_rng.seed = 4
	match kind:
		"garden": _garden()
		"beach": _beach()
		"camp": _camp()

func rnd(a: float, b: float) -> float:
	return _rng.randf_range(a, b)

func ground(x: float, z: float) -> float:
	var n := _noise.get_noise_2d(x, z)
	var r := Vector2(x, z).length()
	match kind:
		"garden": return n * 1.6 * smoothstep(10.0, 45.0, r) + smoothstep(40.0, 125.0, r) * 2.5
		"camp": return n * 2.6 * smoothstep(6.0, 30.0, r) + smoothstep(25.0, 110.0, r) * 7.0
	# the beach: the sea is at -z, its edge near z = -6 and not quite straight
	var d := z + 6.0 + _noise.get_noise_2d(x * 0.6, 7.0) * 5.0
	var sand := d * 0.07 if d > 0.0 else d * 0.11
	var dune := smoothstep(13.0, 32.0, d) * (2.6 + 2.4 * _noise.get_noise_2d(x * 2.0, z * 2.0))
	# a headland on the left, in front of the hotels in the photo
	dune += smoothstep(44.0, 92.0, -x + n * 14.0) * smoothstep(-75.0, -35.0, z) * 20.0
	return maxf(-6.0, sand if d < 18.0 else 1.26 + (d - 18.0) * 0.02) + dune + n * 0.25 * smoothstep(2.0, 10.0, d)

func at(x: float, z: float, up := 0.0) -> Vector3:
	return Vector3(x, ground(x, z) + up, z)

# ---------------------------------------------------------------- sky and ground

## The photo is the sky, the light and everything far away. `face` is where its sun ends up, degrees from -z.
func _sky(photo: String, face: float, sun_colour: Color, sun_power: float, tint := Color.WHITE) -> void:
	var tex: Texture2D = load("res://mat/%s.hdr" % photo)
	var small := tex.get_image()
	if small.is_compressed(): small.decompress()
	small.resize(512, 256, Image.INTERPOLATE_LANCZOS)
	var best := -1.0
	var spot := Vector2()
	for y in 128: for x in 512:
		var c := small.get_pixel(x, y)
		if c.get_luminance() > best:
			best = c.get_luminance()
			spot = Vector2(x / 512.0, y / 256.0)
	env = Environment.new()
	env.background_mode = Environment.BG_SKY
	env.sky = Sky.new()
	env.sky.radiance_size = Sky.RADIANCE_SIZE_512
	var m := ShaderMaterial.new()
	m.shader = Shader.new()
	m.shader.code = """shader_type sky;
uniform sampler2D photo : source_color, filter_linear, repeat_enable;
uniform float turn;
uniform vec3 tint;
void sky() { COLOR = textureLod(photo, vec2((atan(EYEDIR.x, -EYEDIR.z) - turn) / TAU, acos(EYEDIR.y) / PI), 0.0).rgb * tint; }"""
	m.set_shader_parameter("photo", tex)
	m.set_shader_parameter("tint", Vector3(tint.r, tint.g, tint.b))
	m.set_shader_parameter("turn", deg_to_rad(face) - spot.x * TAU)
	env.sky.sky_material = m
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.tonemap_mode = Environment.TONE_MAPPER_AGX
	env.ssao_enabled = true
	env.ssao_radius = 1.2
	env.ssil_enabled = true
	env.glow_enabled = true
	env.glow_intensity = 0.35
	env.glow_hdr_threshold = 1.3
	env.adjustment_enabled = true
	env.adjustment_saturation = 1.1
	env.adjustment_contrast = 1.06
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)
	sun = DirectionalLight3D.new()
	sun.rotation = Vector3(-maxf(PI / 2 - spot.y * PI, deg_to_rad(7.0)), PI - deg_to_rad(face), 0)
	sun.light_color = sun_colour
	sun.light_energy = sun_power
	sun.light_angular_distance = 0.5
	sun.shadow_enabled = true
	sun.shadow_blur = 1.2
	sun.directional_shadow_max_distance = 90.0
	sun.directional_shadow_blend_splits = true
	add_child(sun)

## `textures` are [name, metres per repeat]; `paint` says which two meet at a point, and how far the second covers the first.
func _ground(textures: Array, paint: Callable) -> void:
	var t := Terrain3D.new()
	t.free_editor_textures = false
	t.vertex_spacing = 0.5
	t.assets = Terrain3DAssets.new()
	t.material = Terrain3DMaterial.new()
	t.material.world_background = Terrain3DMaterial.NONE
	t.mesh_lods = 5
	t.mesh_size = 48
	t.collision_mode = Terrain3DCollision.FULL_GAME
	for i in textures.size():
		var a := Terrain3DTextureAsset.new()
		a.name = textures[i][0]
		a.albedo_texture = load("res://ground/%s_color.png" % textures[i][0])
		a.normal_texture = load("res://ground/%s_normal.png" % textures[i][0])
		a.uv_scale = 1.0 / textures[i][1]
		if textures[i][0] != "aerial_beach_01":      # its ripples all run one way
			a.detiling_rotation = 0.12
			a.detiling_shift = 0.1
		if textures[i].size() > 2: a.albedo_color = textures[i][2]
		t.assets.set_texture_asset(i, a)
	t.set_clipmap_target(self)   # until there is a camera
	add_child(t)
	var n := SIDE * 2
	var height := Image.create_empty(n, n, false, Image.FORMAT_RF)
	var control := Image.create_empty(n, n, false, Image.FORMAT_RF)
	for j in n: for i in n:
		var x := i * 0.5 - SIDE / 2.0
		var z := j * 0.5 - SIDE / 2.0
		height.set_pixel(i, j, Color(ground(x, z), 0, 0))
		var p: Array = paint.call(x, z)
		var bits: int = Terrain3DUtil.enc_base(p[0]) | Terrain3DUtil.enc_overlay(p[1]) | Terrain3DUtil.enc_blend(int(clampf(p[2], 0.0, 1.0) * 255.0))
		control.set_pixel(i, j, Color(Terrain3DUtil.as_float(bits), 0, 0))
	t.data.import_images([height, control, null], Vector3(-SIDE / 2.0, 0, -SIDE / 2.0), 0.0, 1.0)
	_terrain = t

## Where people can go: a ring of invisible walls.
func _fence(r: float) -> void:
	_edge = r
	var b := StaticBody3D.new()
	for i in 32:
		var c := CollisionShape3D.new()
		c.shape = BoxShape3D.new()
		c.shape.size = Vector3(TAU * r / 32.0 + 0.5, 30, 1)
		var a := TAU * i / 32.0
		c.position = Vector3(sin(a) * r, 0, cos(a) * r)
		c.rotation.y = a
		b.add_child(c)
	b.collision_layer = 8        # people stop here; a ball goes on, and comes back when it is lost
	add_child(b)

func _stop(size: Vector3, at_: Vector3) -> void:
	var b := StaticBody3D.new()
	var c := CollisionShape3D.new()
	c.shape = BoxShape3D.new()
	c.shape.size = size
	b.position = at_
	b.collision_layer = 8
	b.add_child(c)
	add_child(b)

func lost(p: Vector3) -> bool:
	return Vector2(p.x, p.z).length() > _edge + 0.8 or p.y < ground(p.x, p.z) - 0.6

## Somewhere to sit that is `top` above the ground, facing `turn`.
func _seat(x: float, z: float, top: float, turn: float) -> Node3D:
	return room._seat(at(x, z, top - 0.45), turn)

## Two places next to each other on a bench or a log.
func _pair(x: float, z: float, top: float, turn: float, half: float, forward := 0.0) -> void:
	var b := Basis(Vector3.UP, deg_to_rad(turn))
	for s in [-half, half]:
		var p := b * Vector3(s, 0, forward)
		room._seat(at(x, z, top - 0.45) + p, turn)

# ---------------------------------------------------------------- plants

const LEAF := """shader_type spatial;
render_mode cull_disabled, depth_prepass_alpha, diffuse_burley;
uniform sampler2D color : source_color, filter_linear_mipmap_anisotropic;
uniform sampler2D bump : hint_normal, filter_linear_mipmap;
uniform vec3 tint : source_color = vec3(1.0);
uniform float sway = 0.04;
uniform float through = 1.0;
void vertex() {
	vec3 w = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float gust = 0.6 + 0.4 * sin(TIME * 0.5 + w.x * 0.07 + w.z * 0.05);
	float high = clamp(VERTEX.y, 0.0, 6.0);
	vec3 move = vec3(sin(TIME * 1.3 + w.x * 0.6 + w.y), 0.35 * sin(TIME * 2.7 + w.x * 2.0), cos(TIME * 1.1 + w.z * 0.6 + w.y)) * sway * gust * high * 0.4;
	move += vec3(sin(TIME * 6.0 + w.x * 9.0 + w.z * 7.0)) * sway * 0.12 * gust;
	VERTEX += inverse(mat3(MODEL_MATRIX)) * move;
}
void fragment() {
	vec4 c = texture(color, UV);
	// far away the cut-out shrinks: keep leaves as full as they are up close
	vec2 px = UV * vec2(textureSize(color, 0));
	float level = max(0.0, 0.5 * log2(max(dot(dFdx(px), dFdx(px)), dot(dFdy(px), dFdy(px)))));
	ALPHA = clamp(c.a * (1.0 + level * 0.35), 0.0, 1.0);
	ALPHA_SCISSOR_THRESHOLD = 0.45;
	ALBEDO = c.rgb * tint;
	NORMAL_MAP = texture(bump, UV).rgb;
	ROUGHNESS = 0.75;
	SPECULAR = 0.12;
	BACKLIGHT = c.rgb * tint * through;
}"""
static var _leaf_shader: Shader
static var _mats := {}

func _stuff(plant: String, n: String, tint: Color, sway: float) -> Material:
	n = n.get_slice(".", 0)
	var key := plant + n + str(tint)
	if _mats.has(key): return _mats[key]
	var dir := "res://plants/%s/" % plant
	var tex := plant
	for try in [n, n.trim_suffix("_dead"), n.trim_suffix("es"), n.trim_suffix("s")]:
		if ResourceLoader.exists(dir + try + "_color.png"):
			tex = try
			break
	var picture: Texture2D = load(dir + tex + "_color.png")
	var m: Material
	if picture.has_alpha():
		if _leaf_shader == null:
			_leaf_shader = Shader.new()
			_leaf_shader.code = LEAF
		m = ShaderMaterial.new()
		m.shader = _leaf_shader
		m.set_shader_parameter("color", picture)
		m.set_shader_parameter("bump", load(dir + tex + "_normal.jpg"))
		m.set_shader_parameter("tint", tint)
		m.set_shader_parameter("sway", sway)
	else:
		m = StandardMaterial3D.new()
		m.albedo_texture = picture
		m.normal_enabled = true
		m.normal_texture = load(dir + tex + "_normal.jpg")
		m.roughness = 0.9
	m.resource_name = n      # the mesh stays loaded with this one on it, and is asked again next time
	_mats[key] = m
	return m

## The different ones in a plant's file, each as one mesh standing at the origin.
func _kinds(plant: String, tint: Color, sway: float) -> Array:
	if _parts.has(plant): return _parts[plant]
	var src: Node3D = load("res://plants/%s/%s.glb" % [plant, plant]).instantiate()
	var groups := {}
	for mi: MeshInstance3D in src.find_children("*", "MeshInstance3D", true, false):
		var k := str(mi.position.snapped(Vector3.ONE * 0.01))
		if not groups.has(k): groups[k] = []
		groups[k].append(mi.mesh)
	var out := []
	for g in groups.values():
		var all := []
		for mesh: Mesh in g:
			for i in mesh.get_surface_count(): mesh.surface_set_material(i, _stuff(plant, mesh.surface_get_material(i).resource_name, tint, sway))
			all.append(mesh)
		out.append(all)
	src.free()
	_parts[plant] = out
	return out

## Puts a plant at each place. `trunk` is the radius of something solid, 0 for none; `far` is where it stops being drawn.
func plants(plant: String, spots: PackedVector3Array, size: Vector2, trunk := 0.0, far := 0.0, tint := Color.WHITE, sway := 0.04, shadow := true) -> void:
	var kinds := _kinds(plant, tint, sway)
	var lists := []
	for k in kinds: lists.append([])
	for p in spots:
		var s := rnd(size.x, size.y)
		var b := Basis(Vector3.UP, rnd(0, TAU)).rotated(Vector3.RIGHT, rnd(-0.04, 0.04)).scaled(Vector3(s, s * rnd(0.92, 1.1), s))
		lists[_rng.randi() % kinds.size()].append(Transform3D(b, p))
		if trunk > 0.0: _post(p, trunk * s)
	for i in kinds.size():
		if lists[i].is_empty(): continue
		for mesh in kinds[i]:
			if trunk > 0.0:      # trees one by one: the engine then draws the far ones with fewer triangles
				for tf in lists[i]:
					var one := MeshInstance3D.new()
					one.mesh = mesh
					one.transform = tf
					if Vector2(tf.origin.x, tf.origin.z).length() > 32.0: one.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
					add_child(one)
				continue
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.mesh = mesh
			mm.instance_count = lists[i].size()
			for j in lists[i].size(): mm.set_instance_transform(j, lists[i][j])
			var n := MultiMeshInstance3D.new()
			n.multimesh = mm
			n.visibility_range_end = far
			if not shadow: n.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			add_child(n)

func _post(p: Vector3, r: float) -> void:
	var b := StaticBody3D.new()
	var c := CollisionShape3D.new()
	c.shape = CylinderShape3D.new()
	c.shape.radius = r
	c.shape.height = 4.0
	b.position = p + Vector3.UP * 1.8
	b.add_child(c)
	add_child(b)

## Random places in a ring, kept apart, where `ok` agrees.
func spread(n: int, from: float, to: float, apart: float, ok := func(_x, _z): return true, middle := Vector2.ZERO) -> PackedVector3Array:
	var out := PackedVector3Array()
	for i in n * 12:
		if out.size() >= n: break
		var a := rnd(0, TAU)
		var r := sqrt(rnd(from * from, to * to))
		var x := middle.x + sin(a) * r
		var z := middle.y + cos(a) * r
		if not ok.call(x, z): continue
		var free := true
		if apart > 0.0:
			for p in out:
				if Vector2(p.x - x, p.z - z).length() < apart:
					free = false
					break
		if free: out.append(at(x, z, -0.04))
	return out

const BLADE := """shader_type spatial;
render_mode cull_disabled, diffuse_burley, specular_schlick_ggx;
uniform vec3 low : source_color;
uniform vec3 top : source_color;
varying float up;
varying float kind;
void vertex() {
	vec3 w = (MODEL_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	up = UV.y;
	kind = fract(sin(dot(w.xz, vec2(12.9, 78.2))) * 437.5);
	float gust = sin(TIME * 1.4 + w.x * 0.35 + w.z * 0.22) * 0.5 + sin(TIME * 3.1 + w.x * 1.7) * 0.2 + 0.4;
	VERTEX += inverse(mat3(MODEL_MATRIX)) * vec3(gust, 0.0, gust * 0.5) * up * up * 0.05;
	NORMAL = normalize(mix(NORMAL, vec3(0.0, 1.0, 0.0), 0.7));
}
void fragment() {
	NORMAL = normalize(mix(NORMAL, (VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz, FRONT_FACING ? 0.0 : 1.0));
	vec3 c = mix(low, top, up) * (0.75 + 0.5 * kind);
	ALBEDO = mix(c, c * vec3(1.35, 1.15, 0.7), step(0.86, kind));
	AO = mix(0.45, 1.0, up);
	ROUGHNESS = 0.7;
	SPECULAR = 0.2;
	BACKLIGHT = c * 0.7 * up;
}"""

## Grass as real blades near the player's area, in squares so that those behind you cost nothing.
func grass(r: float, per_metre: float, tall: Vector2, low: Color, top: Color, ok: Callable, wide := 1.0, far := 34.0) -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for k in 9:   # one tuft
		var b := Basis(Vector3.UP, rnd(0, TAU))
		var o := Vector3(rnd(-0.09, 0.09), 0, rnd(-0.09, 0.09)) * wide
		var h := rnd(0.6, 1.0)
		var lean := rnd(0.1, 0.45)
		var pts := []
		for j in 4:
			var f := j / 3.0
			var half := 0.0055 * wide * (1.0 - f * f)
			for s in [-1.0, 1.0]: pts.append([o + b * Vector3(s * half, h * f, lean * f * f * h), Vector2(s, f)])
		for j in 3:
			for i in ([0, 1, 2, 1, 3, 2] if j < 2 else [0, 1, 2]):
				var q: Array = pts[j * 2 + i]
				st.set_uv(q[1])
				st.set_normal(b * Vector3(0, 0.3, -1).normalized())
				st.add_vertex(q[0])
	var mesh := st.commit()
	var m := ShaderMaterial.new()
	m.shader = Shader.new()
	m.shader.code = BLADE
	m.set_shader_parameter("low", low)
	m.set_shader_parameter("top", top)
	mesh.surface_set_material(0, m)
	var step := 8.0
	for gx in range(int(-r / step) - 1, int(r / step) + 1):
		for gz in range(int(-r / step) - 1, int(r / step) + 1):
			var middle := Vector3((gx + 0.5) * step, 0, (gz + 0.5) * step)
			if middle.length() > r + step: continue
			var spots: Array[Transform3D] = []
			for i in int(step * step * per_metre):
				var x := gx * step + rnd(0, step)
				var z := gz * step + rnd(0, step)
				var keep: float = ok.call(x, z)
				if Vector2(x, z).length() > r or rnd(0, 1) > keep: continue
				var h := rnd(tall.x, tall.y) * (0.5 + 0.5 * keep) * (1.0 + 0.5 * _noise.get_noise_2d(x * 5.0, z * 5.0))
				spots.append(Transform3D(Basis(Vector3.UP, rnd(0, TAU)).scaled(Vector3(1.0, h, 1.0)), at(x, z, -0.01) - middle))
			if spots.is_empty(): continue
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.mesh = mesh
			mm.instance_count = spots.size()
			for i in spots.size(): mm.set_instance_transform(i, spots[i])
			var n := MultiMeshInstance3D.new()
			n.multimesh = mm
			n.position = middle
			n.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			n.visibility_range_end = far
			n.visibility_range_end_margin = 6.0
			n.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF
			add_child(n)

# ---------------------------------------------------------------- the three places

func prop(n: String, x: float, z: float, turn := 0.0, scl := 1.0, up := 0.0, solid := true) -> Node3D:
	var p: Node3D = room.prop(n, at(x, z, up), turn, scl, false)
	if solid:      # the real shape: a box around a group of rocks is a floor in the air
		for m: MeshInstance3D in p.find_children("*", "MeshInstance3D", true, false): m.create_trimesh_collision()
	return p

func _pole(a: Vector3, b: Vector3, r: float, m: Material) -> void:
	var mi := MeshInstance3D.new()
	mi.mesh = CylinderMesh.new()
	mi.mesh.top_radius = r
	mi.mesh.bottom_radius = r
	mi.mesh.height = a.distance_to(b)
	mi.material_override = m
	mi.position = (a + b) / 2.0
	var up := (b - a).normalized()
	mi.basis = Basis(Quaternion(Vector3.UP, up)) if up.y > -0.999 else Basis()
	add_child(mi)
	var s := StaticBody3D.new()
	var c := CollisionShape3D.new()
	c.shape = CylinderShape3D.new()
	c.shape.radius = r
	c.shape.height = mi.mesh.height
	s.add_child(c)
	mi.add_child(s)

func _cloth(points: Array, uv: Vector2, m: Material) -> MeshInstance3D:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var corner := [Vector2(0, 0), Vector2(uv.x, 0), uv, Vector2(0, uv.y)]
	for i in [0, 1, 2, 0, 2, 3]:
		st.set_uv(corner[i])
		st.add_vertex(points[i])
	st.generate_normals()
	st.generate_tangents()
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	mi.material_override = m
	add_child(mi)
	return mi

func _goal(p: Vector3, turn: float) -> void:
	var b := Basis(Vector3.UP, deg_to_rad(turn))
	var white: Material = room.flat(Color(0.92, 0.92, 0.9), 0.35)
	var q := func(x, y, z) -> Vector3: return p + b * Vector3(x, y, z)
	for s in [[q.call(-1.8, 0, 0), q.call(-1.8, 2, 0)], [q.call(1.8, 0, 0), q.call(1.8, 2, 0)], [q.call(-1.8, 2, 0), q.call(1.8, 2, 0)],
			[q.call(-1.8, 2, 0), q.call(-1.8, 0, -1.3)], [q.call(1.8, 2, 0), q.call(1.8, 0, -1.3)], [q.call(-1.8, 0.03, -1.3), q.call(1.8, 0.03, -1.3)]]:
		_pole(s[0], s[1], 0.04, white)
	var net := ShaderMaterial.new()
	net.shader = Shader.new()
	net.shader.code = """shader_type spatial;
render_mode cull_disabled;
void fragment() {
	vec2 g = abs(fract(UV * 9.0) - 0.5);
	vec2 w = fwidth(UV * 9.0);
	float line = max(smoothstep(0.46 - w.x, 0.46 + w.x, g.x), smoothstep(0.46 - w.y, 0.46 + w.y, g.y));
	ALBEDO = vec3(0.9);
	ALPHA = line * 0.85;
}"""
	_cloth([q.call(-1.8, 2, 0), q.call(1.8, 2, 0), q.call(1.8, 0, -1.3), q.call(-1.8, 0, -1.3)], Vector2(3.6, 2.4), net)
	for x in [-1.8, 1.8]: _cloth([q.call(x, 2, 0), q.call(x, 2, 0), q.call(x, 0, -1.3), q.call(x, 0, 0)], Vector2(1.3, 2.0), net)
	var body := StaticBody3D.new()
	body.transform = Transform3D(b, p)
	add_child(body)
	var back := CollisionShape3D.new()
	back.shape = BoxShape3D.new()
	back.shape.size = Vector3(3.6, 2.4, 0.05)
	back.transform = Transform3D(Basis(Vector3.RIGHT, atan2(1.3, 2.0)), Vector3(0, 1.0, -0.65))
	body.add_child(back)
	for x in [-1.8, 1.8]:
		var side := CollisionShape3D.new()
		side.shape = ConvexPolygonShape3D.new()
		var pts := PackedVector3Array()
		for d in [-0.03, 0.03]: for v in [Vector3(x + d, 0, 0), Vector3(x + d, 2, 0), Vector3(x + d, 0, -1.3)]: pts.append(v)
		side.shape.points = pts
		body.add_child(side)

func _near(x: float, z: float, list: Array, d: float) -> float:
	var out := 1.0
	for p: Vector3 in list: out = minf(out, smoothstep(d * 0.6, d, Vector2(p.x - x, p.z - z).length()))
	return out

## How far a point is from a line through some places.
func _path(x: float, z: float, line: Array) -> float:
	var best := INF
	var p := Vector2(x, z)
	for i in line.size() - 1: best = minf(best, p.distance_to(Geometry2D.get_closest_point_to_segment(p, line[i], line[i + 1])))
	return best + _noise.get_noise_2d(x * 12.0, z * 12.0) * 0.35

func _garden() -> void:
	_sky("meadow_2", 35.0, Color(1.0, 0.95, 0.85), 2.6)
	env.tonemap_exposure = 1.0
	env.fog_enabled = true
	env.fog_density = 0.0012
	env.fog_light_color = Color(0.68, 0.78, 0.88)
	env.fog_sky_affect = 0.0
	var line := [Vector2(0, 15), Vector2(0.5, 9), Vector2(-5.5, 4), Vector2(-9, -2)]
	var on := [Vector2(-5.5, 4), Vector2(-3.2, -3), Vector2(-4.7, -13)]      # on to the campfire
	var path_at := func(x, z) -> float: return minf(_path(x, z, line), _path(x, z, on))
	Sound.loop(self, "wind", -22.0, 40.0)
	_ground([["leafy_grass", 2.2, Color(0.62, 0.74, 0.46)], ["gravel_ground_01", 2.2, Color(0.75, 0.7, 0.64)], ["rocky_terrain_02", 9.0], ["forest_leaves_02", 2.5]], func(x, z):
		var path: float = path_at.call(x, z)
		if path < 2.2: return [0, 1, 1.0 - smoothstep(0.75, 1.15, path)]
		var tree := 1.0 - smoothstep(1.0, 3.2, Vector2(x + 10.5, z + 4.0).length())
		if tree > 0.0: return [0, 3, tree * 0.8]
		return [0, 2, smoothstep(30.0, 42.0, Vector2(x, z).length())])
	_fence(31.0)
	var open := func(x, z) -> float: return smoothstep(0.9, 1.5, path_at.call(x, z))
	var field := func(x, z) -> bool: return x > 1.0 and x < 19.0 and z > -13.0 and z < 11.0
	grass(34.0, 46.0, Vector2(0.06, 0.15), Color(0.17, 0.25, 0.1), Color(0.41, 0.5, 0.23), func(x, z): return open.call(x, z) * (0.75 if field.call(x, z) else 1.0))
	var free := func(x, z) -> bool: return not field.call(x, z) and path_at.call(x, z) > 2.5 and Vector2(x + 8.0, z + 3.0).length() > 6.0
	plants("jacaranda_tree", PackedVector3Array([at(-11.5, -5.5, -0.1)]), Vector2(0.6, 0.6), 0.5, 0.0, Color(1.2, 1.35, 0.9))
	var fork: Vector3 = (get_child(-1) as Node3D).transform * Vector3(0.5, 3.3, -0.4)
	var green := Color(1.15, 1.3, 0.85)
	plants("tree_small_02", spread(30, 21.0, 62.0, 6.0, free), Vector2(1.2, 2.1), 0.14, 0.0, green)
	plants("island_tree_01", spread(16, 24.0, 62.0, 8.0, free), Vector2(1.1, 1.8), 0.16, 0.0, green)
	grass(66.0, 7.0, Vector2(0.35, 0.8), Color(0.24, 0.3, 0.12), Color(0.66, 0.66, 0.36), func(x, z): return smoothstep(25.0, 30.0, Vector2(x, z).length() + _noise.get_noise_2d(x * 3.0, z * 3.0) * 6.0), 2.2, 70.0)
	plants("shrub_03", spread(60, 10.0, 30.0, 1.0, free), Vector2(0.8, 1.6), 0.0, 45.0)
	plants("fern_02", spread(70, 11.0, 30.0, 0.7, free), Vector2(0.8, 1.4), 0.0, 35.0)
	plants("periwinkle_plant", spread(70, 2.0, 5.0, 0.4, free, Vector2(-11.5, -5.5)), Vector2(0.8, 1.3), 0.0, 30.0)
	plants("dandelion_01", spread(120, 3.0, 26.0, 0.8, func(x, z): return open.call(x, z) > 0.9), Vector2(0.8, 1.2), 0.0, 25.0)
	for r in [[-6.2, 9.8, 20.0, 0.8], [17.5, -15.5, 160.0, 1.1], [-17.0, 4.0, 70.0, 1.2]]: prop("rock_moss_set_01", r[0], r[1], r[2], r[3] * 0.45, -0.06, false)
	prop("wooden_picnic_table", -8.0, -1.6, 24.0)
	for s in [114.0, 294.0]: _pair(-8.0, -1.6, 0.45, s, 0.6, 0.95)
	for b in [[-2.6, 8.0, 115.0], [0.2, -4.5, 90.0]]:
		prop("painted_wooden_bench", b[0], b[1], b[2])
		_pair(b[0], b[1], 0.45, b[2], 0.27, 0.05)
	room.door("office", at(0.3, 16.6), 180.0, true)
	room.door("camp", at(-4.5, -14.0), 10.0, true)
	prop("wooden_lantern_01", -8.1, -1.5, 10.0, 0.6, 0.74, false)
	_fountain(at(2.2, 12.3), -115.0)
	_goal(at(10.0, -12.0), 0.0)
	_goal(at(10.0, 10.0), 180.0)
	room.ball = room.thing("football", "football_inflated", at(10.0, -2.0), 0.111, 0.43)
	_branch(fork)

## A low limb of the big tree, out over the path, where two can sit.
func _branch(from: Vector3) -> void:
	var m: StandardMaterial3D = room.flat(Color(0.8, 0.8, 0.8), 1.0)
	m.albedo_texture = load("res://plants/jacaranda_tree/jacaranda_tree_trunk_color.png")
	m.normal_enabled = true
	m.normal_texture = load("res://plants/jacaranda_tree/jacaranda_tree_trunk_normal.jpg")
	m.uv1_scale = Vector3(1, 1.6, 1)
	var line := [from + Vector3(0.05, 0.2, 0.35), from + Vector3(0.1, 0.36, 0.75), from + Vector3(0.22, 0.5, 1.3), from + Vector3(0.22, 0.55, 2.0), from + Vector3(0.15, 0.6, 2.8), from + Vector3(0.0, 0.72, 3.5), from + Vector3(-0.1, 1.15, 4.2), from + Vector3(0.0, 1.8, 4.7)]
	_limb(line, 0.2, 0.05, m)
	_limb([line[4], line[4] + Vector3(0.35, 0.35, 0.5), line[4] + Vector3(0.6, 0.95, 0.9), line[4] + Vector3(0.65, 1.7, 1.2)], 0.075, 0.02, m)
	for z in [2.05, 2.8]:
		var s: Node3D = room._seat(from + Vector3(0.25 - (z - 2.0) * 0.09, 0.55 + (z - 2.0) * 0.06 + 0.13, z), 90.0)
		s.set_meta("pose", "perch")

## A round limb along these points, thinner towards its end.
func _limb(line: Array, r0: float, r1: float, m: Material) -> void:
	var curve := Curve3D.new()
	for i in line.size():
		var t: Vector3 = (line[mini(i + 1, line.size() - 1)] - line[maxi(i - 1, 0)]) / 6.0
		curve.add_point(line[i], -t, t)
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	const N := 14
	var n := int(curve.get_baked_length() / 0.08)
	for i in n + 1:
		var f := float(i) / n
		var tf := curve.sample_baked_with_rotation(f * curve.get_baked_length())
		for k in N + 1:
			var a := TAU * k / N
			var out := tf.basis.x * cos(a) + tf.basis.y * sin(a)
			var r := lerpf(r0, r1, f) * (1.0 + 0.09 * sin(a * 3.0 + f * 9.0) + 0.06 * sin(f * 60.0 + a))
			st.set_uv(Vector2(float(k) / N, f * curve.get_baked_length()))
			st.add_vertex(tf.origin + out * r)
	for i in n: for k in N:
		var p := i * (N + 1) + k
		for q in [p, p + N + 1, p + 1, p + 1, p + N + 1, p + N + 2]: st.add_index(q)
	st.generate_normals()
	st.generate_tangents()
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	mi.material_override = m
	add_child(mi)

## Press and drink: a stone post with a steel bowl. Water stands in an arc over it.
func _fountain(p: Vector3, turn: float) -> void:
	var f := Node3D.new()
	f.position = p
	f.rotation_degrees.y = turn
	add_child(f)
	var stone: Material = room.mat("grey_plaster", 1.2, Color(0.55, 0.54, 0.51))
	var steel: Material = room.flat(Color(0.66, 0.67, 0.69), 0.22, 0.95)
	var part := func(mesh: PrimitiveMesh, at_: Vector3, m: Material) -> MeshInstance3D:
		var mi := MeshInstance3D.new()
		mi.mesh = mesh
		mi.position = at_
		mi.material_override = m
		f.add_child(mi)
		return mi
	var tin := func(r0: float, r1: float, h: float) -> CylinderMesh:
		var c := CylinderMesh.new()
		c.bottom_radius = r0
		c.top_radius = r1
		c.height = h
		c.radial_segments = 40
		return c
	part.call(tin.call(0.42, 0.42, 0.06), Vector3(0, 0.02, 0), stone)
	part.call(tin.call(0.19, 0.15, 0.82), Vector3(0, 0.44, 0), stone)
	var bowl := tin.call(0.1, 0.235, 0.1) as CylinderMesh
	bowl.cap_top = false
	var dish: StandardMaterial3D = steel.duplicate()
	dish.cull_mode = BaseMaterial3D.CULL_DISABLED
	part.call(bowl, Vector3(0, 0.9, 0), dish)
	var rim := TorusMesh.new()
	rim.inner_radius = 0.226
	rim.outer_radius = 0.248
	part.call(rim, Vector3(0, 0.95, 0), steel)
	var wet: StandardMaterial3D = room.flat(Color(0.75, 0.88, 0.95, 0.42), 0.02)
	wet.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	part.call(tin.call(0.125, 0.125, 0.004), Vector3(0, 0.872, 0), wet)
	part.call(tin.call(0.014, 0.012, 0.09), Vector3(-0.13, 0.95, 0), steel)
	part.call(tin.call(0.024, 0.024, 0.02), Vector3(0, 0.86, 0.195), steel).rotation.x = PI / 2
	for i in 12:
		var u := (i + 0.5) / 12.0
		var drop: MeshInstance3D = part.call(tin.call(0.0075, 0.0075, 0.034), Vector3(-0.125 + 0.2 * u, 0.995 + 0.4 * u * (1.0 - u) - 0.1 * u * u, 0), wet)
		drop.rotation.z = -PI / 2 + atan(2.0 * (1.0 - 2.0 * u) - u)
	_post(p + Vector3.DOWN * 2.9, 0.24)
	room.landmark("fountain", p)
	Sound.loop(f, "trickle", -20.0, 1.5)

const SEA := """shader_type spatial;
render_mode cull_disabled, specular_schlick_ggx, diffuse_burley;
uniform sampler2D ripple : hint_normal, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D spots : repeat_enable, filter_linear_mipmap;
uniform sampler2D screen : hint_screen_texture, filter_linear_mipmap;
uniform sampler2D depths : hint_depth_texture, filter_nearest;
uniform float flat_from = 60.0;
uniform bool open = false;        // out at sea: no beach to roll towards
uniform float clock;
uniform vec4 waves[4];            // direction, length, height
uniform vec4 hull;                // a boat keeps its inside dry: where it is, and the sine and cosine of its turn
varying vec3 w;
varying float crest;
vec3 wave(vec2 p, vec2 dir, float len, float high, float steep, inout vec3 n) {
	float k = TAU / len;
	float f = k * (dot(dir, p) - sqrt(9.8 / k) * clock);
	n.xz -= dir * k * high * cos(f);
	return vec3(dir.x * steep * high * cos(f), high * sin(f), dir.y * steep * high * cos(f));
}
void vertex() {
	w = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	// waves roll towards the sand, and get low in shallow water and far away
	float calm = 1.0 - smoothstep(flat_from * 0.6, flat_from, length(w.xz));
	if (!open) {
		calm *= 1.0 - smoothstep(-26.0, -4.0, w.z);
		calm += 0.12 * step(0.001, calm);
	}
	vec3 n = vec3(0.0, 1.0, 0.0);
	vec3 o = vec3(0.0);
	for (int i = 0; i < 4; i++) {
		o += wave(w.xz, normalize(waves[i].xy), waves[i].z, waves[i].w * calm, 0.7, n);
	}
	o.y += 0.06 * sin(clock * 0.7 + w.x * 0.08);      // the edge creeps up the sand and back
	VERTEX += o;
	w += o;
	crest = o.y;
	NORMAL = normalize(n);
}
void fragment() {
	vec2 p = w.xz;
	vec2 b0 = w.xz - hull.xy;
	float along = 0.5 - (b0.x * hull.z + b0.y * hull.w) / 4.2;      // Vehicle.beam, from stern to bow
	float beam = mix(0.5, 0.74, smoothstep(0.0, 0.42, along)) * sqrt(max(0.0, 1.0 - pow(smoothstep(0.42, 1.0, along), 2.4)));
	if (open && along > 0.0 && along < 1.0 && abs(b0.x * hull.w - b0.y * hull.z) < beam - 0.06) discard;
	vec3 a = texture(ripple, p * 0.11 + clock * vec2(0.012, 0.03)).rgb * 2.0 - 1.0;
	vec3 b = texture(ripple, p * 0.037 - clock * vec2(0.009, -0.014)).rgb * 2.0 - 1.0;
	vec3 c = texture(ripple, p * 0.43 + clock * vec2(-0.03, 0.05)).rgb * 2.0 - 1.0;
	float dist = length(VERTEX);
	float fine = 1.0 / (1.0 + dist * 0.02);
	vec2 tilt = (a.xy * 0.5 + b.xy * 0.6 + c.xy * 0.25) * mix(0.16, 0.34, fine);
	vec3 n = normalize((VIEW_MATRIX * vec4(tilt.x, 0.0, tilt.y, 0.0)).xyz + NORMAL * (FRONT_FACING ? 1.0 : -1.0));
	vec2 uv = SCREEN_UV + n.xy * 0.02 * clamp(4.0 / dist, 0.0, 1.0);
	float d = max(texture(depths, uv).r, 1e-6);
	vec4 v = INV_PROJECTION_MATRIX * vec4(uv * 2.0 - 1.0, d, 1.0);
	float deep = max(0.0, -v.z / v.w + VERTEX.z);
	if (deep <= 0.0) {
		uv = SCREEN_UV;
	}
	float d0 = max(texture(depths, SCREEN_UV).r, 1e-6);
	vec4 v0 = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, d0, 1.0);
	vec3 floor_w = (INV_VIEW_MATRIX * vec4(v0.xyz / v0.w, 1.0)).xyz;
	float below = max(0.0, w.y - floor_w.y);        // how deep it is here
	vec3 behind = textureLod(screen, uv, 0.0).rgb;
	vec3 take = exp(-vec3(1.1, 0.34, 0.26) * max(deep, below) * 0.9);
	vec3 body = vec3(0.006, 0.05, 0.062);
	float lace = texture(spots, p * 0.16 + a.xy * 0.03 + clock * vec2(0.0, 0.02)).r;
	float lace2 = texture(spots, p * 0.5 - clock * vec2(0.02, 0.0)).r;
	float edge = 1.0 - smoothstep(0.0, 0.13, below);
	float lines = smoothstep(0.75, 1.0, sin(below * 14.0 - clock * 0.9 + lace * 3.0)) * (1.0 - smoothstep(0.1, 0.8, below));
	float foam = clamp(edge * smoothstep(0.35, 0.65, lace * 0.8 + edge * 0.3) + lines * smoothstep(0.4, 0.7, lace2) * 0.8, 0.0, 1.0);
	float top = open ? 0.36 : 0.24;
	foam = max(foam, smoothstep(top, top * 1.7, crest) * smoothstep(0.6, 0.85, lace2 * 0.5 + lace * 0.5) * 0.45);
	float seen = smoothstep(0.0, 0.05, below);
	NORMAL = mix(n, normalize(NORMAL), foam * 0.6);
	ALBEDO = mix(body * 0.6, vec3(0.72, 0.74, 0.74), foam * seen);
	EMISSION = (behind * take + body * 0.22 * (1.0 - take)) * (1.0 - foam * seen) * mix(1.0, 0.85, seen);
	ROUGHNESS = mix(1.0, mix(0.07, 0.65, foam), seen);
	SPECULAR = 0.5 * seen;
	METALLIC = 0.0;
}"""

const SURF: Array[Vector4] = [Vector4(0.1, 1.0, 13.0, 0.22), Vector4(-0.35, 1.0, 7.5, 0.11), Vector4(0.6, 0.8, 4.1, 0.05), Vector4(-0.9, 0.5, 2.3, 0.025)]

## `sheets` are [size, middle, steps]: a fine one where the waves are, and wide flat ones out to the horizon.
func _sea(waves := SURF, sheets := [[Vector2(140, 100), Vector3(0, 0, -50), 280], [Vector2(9000, 4500), Vector3(0, -0.12, -2340), 2], [Vector2(4400, 400), Vector3(-2270, -0.12, 100), 2], [Vector2(4400, 400), Vector3(2270, -0.12, 100), 2]]) -> void:
	var m := ShaderMaterial.new()
	_water = m
	m.shader = Shader.new()
	m.shader.code = SEA
	for k in ["ripple", "spots"]:
		var t := NoiseTexture2D.new()
		t.width = 512
		t.height = 512
		t.seamless = true
		t.generate_mipmaps = true
		t.noise = FastNoiseLite.new()
		if k == "ripple":
			t.as_normal_map = true
			t.bump_strength = 7.0
			t.noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
			t.noise.frequency = 0.013
		else:
			t.noise.noise_type = FastNoiseLite.TYPE_CELLULAR
			t.noise.cellular_return_type = FastNoiseLite.RETURN_DISTANCE2_SUB
			t.noise.frequency = 0.03
			t.invert = true
		m.set_shader_parameter(k, t)
	m.set_shader_parameter("waves", waves)
	for s in sheets:
		var mi := MeshInstance3D.new()
		mi.mesh = PlaneMesh.new()
		mi.mesh.size = s[0]
		mi.mesh.subdivide_width = s[2]
		mi.mesh.subdivide_depth = s[2]
		mi.position = s[1]
		mi.material_override = m
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(mi)

func _parasol(x: float, z: float, c: Color) -> void:
	var p := at(x, z)
	_pole(p, p + Vector3(0.12, 2.35, 0), 0.022, room.flat(Color(0.75, 0.66, 0.5), 0.6))
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in 16:
		st.set_color(c if i % 4 < 2 else Color(0.93, 0.91, 0.86))
		var tip := Vector3(0, 0.42, 0)
		var rim := []
		for k in 2:
			var a := TAU * (i + k) / 16.0
			rim.append(Vector3(sin(a), 0, cos(a)) * 1.35 + Vector3.DOWN * (0.06 if (i + k) % 2 else 0.0))
		var mid := [rim[0] * 0.55 + Vector3(0, 0.27, 0), rim[1] * 0.55 + Vector3(0, 0.27, 0)]
		for v in [tip, mid[1], mid[0], mid[0], mid[1], rim[1], mid[0], rim[1], rim[0]]: st.add_vertex(v)
	st.generate_normals()
	var m := StandardMaterial3D.new()
	m.vertex_color_use_as_albedo = true
	m.vertex_color_is_srgb = true
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.roughness = 0.9
	m.backlight_enabled = true
	m.backlight = Color(0.5, 0.45, 0.4)
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	mi.material_override = m
	mi.position = p + Vector3(0.12, 2.0, 0)
	mi.rotation.z = -0.1
	add_child(mi)

func _jetty() -> void:
	for x in [-20.0, 0.0, 20.0]:       # along the waterline
		var surf := Node3D.new()
		surf.position = Vector3(x, 0.3, -9)
		add_child(surf)
		Sound.loop(surf, "sea", -8.0, 9.0)
	var wood: Material = room.mat("weathered_brown_planks", 1.6, Color(0.8, 0.76, 0.7))
	var z := 0.5
	while z > -21.0:
		room.box(Vector3(2.0, 0.05, 0.19), Vector3(-9.0 + rnd(-0.02, 0.02), 0.72, z), wood, false)
		z -= 0.205
	for x in [-9.85, -8.15]:
		room.box(Vector3(0.1, 0.16, 21.6), Vector3(x, 0.6, -10.2), wood, false)
		for k in 8: _pole(Vector3(x, -4.5, 0.2 - k * 2.95), Vector3(x, 1.35 if k % 2 else 0.72, 0.2 - k * 2.95), 0.075, wood)
	room._solid(self, Vector3(2.0, 0.2, 21.6), Vector3(-9.0, 0.645, -10.2))
	var ramp := StaticBody3D.new()
	var c := CollisionShape3D.new()
	c.shape = BoxShape3D.new()
	c.shape.size = Vector3(2.0, 0.1, 2.4)
	ramp.add_child(c)
	ramp.position = Vector3(-9.0, 0.55, 1.5)
	ramp.rotation.x = 0.13
	add_child(ramp)

func _beach() -> void:
	_sky("umhlanga_sunrise", 12.0, Color(1.0, 0.76, 0.54), 2.4)
	env.tonemap_exposure = 1.15
	env.ssr_enabled = true
	env.fog_enabled = true
	env.fog_density = 0.0009
	env.fog_light_color = Color(0.85, 0.7, 0.62)
	env.fog_sun_scatter = 0.25
	env.fog_sky_affect = 0.0
	_ground([["sand_03", 3.2, Color(1.5, 1.5, 1.45)], ["damp_beach_sand_02", 3.0, Color(0.95, 0.95, 0.95)], ["rocky_terrain_02", 14.0, Color(0.95, 0.95, 0.8)]], func(x, z):
		var h := ground(x, z)
		if h < 0.6: return [0, 1, 1.0 - smoothstep(0.12, 0.42, h + _noise.get_noise_2d(x * 4.0, z * 4.0) * 0.1)]
		return [0, 2, maxf(smoothstep(48.0, 62.0, -x + _noise.get_noise_2d(x * 3.0, z * 3.0) * 12.0), smoothstep(34.0, 48.0, z))])
	_fence(34.0)
	_sea()
	_jetty()
	for r in [["coast_rocks_01", 19.0, -9.0, 30.0, 1.0, -0.9], ["coast_rocks_05", 14.5, -10.5, 200.0, 1.2, -0.3], ["coast_rocks_01", 27.0, -3.0, 140.0, 1.3, -0.8],
			["boulder_01", 11.5, -7.2, 70.0, 0.9, -0.45], ["coast_rocks_01", -27.0, -8.0, 250.0, 1.3, -0.9], ["boulder_01", 15.5, -3.5, 10.0, 1.2, -0.4], ["namaqualand_boulder_04", 24.0, 6.0, 60.0, 1.0, -0.4]]:
		prop(r[0], r[1], r[2], r[3], r[4], r[5])
	prop("dead_tree_trunk_02", 10.5, 1.8, 25.0, 1.0, -0.08)
	prop("dead_tree_trunk", 4.6, 1.2, 172.0, 1.5)
	_pair(4.6, 1.2, 0.38, 172.0, 0.6, -0.14)
	room.door("office", at(3.6, 11.4), 180.0, true)
	# people wade in to the knee, and walk out over the water only on the jetty
	for s in [[Vector3(24, 6, 0.3), Vector3(-22.1, 1, -9.5)], [Vector3(42, 6, 0.3), Vector3(13.1, 1, -9.5)], [Vector3(0.2, 6, 11.8), Vector3(-10.1, 1, -15.3)], [Vector3(0.2, 6, 11.8), Vector3(-7.9, 1, -15.3)], [Vector3(2.4, 6, 0.2), Vector3(-9, 1, -21.1)]]: _stop(s[0], s[1])
	var dune := func(x, z) -> bool: return z > 11.0 and ground(x, z) > 1.5
	grass(60.0, 5.0, Vector2(0.35, 0.85), Color(0.42, 0.4, 0.24), Color(0.8, 0.74, 0.5), func(x, z): return 0.0 if not dune.call(x, z) else smoothstep(-0.15, 0.3, _noise.get_noise_2d(x * 4.0, z * 4.0)), 1.8, 70.0)
	var green := Color(1.0, 1.2, 0.8)
	plants("island_tree_01", spread(22, 34.0, 70.0, 6.0, func(x, z): return z > 30.0), Vector2(1.0, 1.7), 0.16, 0.0, green)
	plants("tree_small_02", spread(26, 50.0, 110.0, 5.0, func(x, z): return x < -50.0 and ground(x, z) > 2.5 and z < 40.0), Vector2(1.2, 2.2), 0.16, 0.0, green)
	_parasol(1.2, 5.0, Color(0.8, 0.28, 0.2))
	_parasol(-3.6, 6.2, Color(0.15, 0.4, 0.5))
	var table := prop("outdoor_table_chair_set_01", -1.2, 6.0, 180.0, 1.0, 0.0, false)
	for c in [["chair_01", 0.85, 0.0], ["chair_02", -0.85, 180.0]]:   # both look at the sea, with the table between them
		var n: MeshInstance3D = table.find_child("*" + c[0], true, false)
		var middle := n.get_aabb().get_center() * Vector3(1, 0, 1)
		n.transform = Transform3D(Basis(Vector3.UP, deg_to_rad(c[2] + 180.0)), Vector3(c[1], 0, 0)).translated_local(-middle)
		_seat(-1.2 - c[1], 6.0, 0.45, 180.0)
	prop("wooden_crate_02", 2.75, 5.8, 25.0, 1.0)
	prop("wooden_lantern_01", 2.75, 5.8, 0.0, 0.7, 0.46, false)
	room.ball = room.thing("football", "football_inflated", at(0.0, 1.5), 0.111, 0.43)
	room.door("sea", Vector3(-9.0, 0.745, -20.3), 0.0, true)
	room.doors[-1].set_meta("side", 0.6)
	_lounger(1.85, 4.9, Color(0.86, 0.84, 0.78))
	_lounger(-4.3, 6.0, Color(0.86, 0.84, 0.78))

## A wooden bed on the sand with a thin cushion, feet to the sea.
func _lounger(x: float, z: float, c: Color) -> void:
	var l := Node3D.new()
	l.position = at(x, z)
	l.rotation.y = PI
	add_child(l)
	var oak: Material = room.mat("oak_veneer_01", 0.9, Color(0.8, 0.62, 0.45), 0.9)
	var cloth: Material = room.flat(c, 0.95)
	var add := func(size: Vector3, p: Vector3, m: Material, tip := 0.0) -> void:
		var mi := MeshInstance3D.new()
		mi.mesh = BoxMesh.new()
		mi.mesh.size = size
		mi.position = p
		mi.rotation.x = tip
		mi.material_override = m
		l.add_child(mi)
	for s in [-0.31, 0.31]: add.call(Vector3(0.045, 0.07, 2.0), Vector3(s, 0.26, 0), oak)
	for s in [-0.29, 0.29]: for k in [-0.8, 0.8]: add.call(Vector3(0.05, 0.4, 0.06), Vector3(s, 0.08, k), oak)
	for i in 18: add.call(Vector3(0.6, 0.018, 0.085), Vector3(0, 0.295, -0.93 + i * 0.1095), oak)
	for i in 3: add.call(Vector3(0.56, 0.05, 0.62), Vector3(0, 0.33, -0.64 + i * 0.635), cloth)
	add.call(Vector3(0.42, 0.07, 0.24), Vector3(0, 0.385, -0.82), room.flat(Color(0.15, 0.4, 0.5), 0.95), 0.12)
	room._solid(l, Vector3(0.68, 0.34, 2.0), Vector3(0, 0.17, 0))
	var s: Node3D = room._seat(at(x, z, 0.355) + Vector3(0, 0, 0.35), 180.0)
	s.set_meta("pose", "lie")

const FLAME := """shader_type spatial;
render_mode unshaded, blend_add, cull_disabled, depth_draw_never, shadows_disabled, fog_disabled;
uniform sampler2D noise : repeat_enable, filter_linear_mipmap;
uniform float seed = 0.0;
void vertex() {   // turns to the camera, but stays upright
	vec3 c = (MODEL_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	vec3 to = normalize(vec3(CAMERA_POSITION_WORLD.x - c.x, 0.0, CAMERA_POSITION_WORLD.z - c.z));
	vec3 side = cross(vec3(0.0, 1.0, 0.0), to);
	vec3 s = vec3(length(MODEL_MATRIX[0].xyz), length(MODEL_MATRIX[1].xyz), 1.0);
	POSITION = PROJECTION_MATRIX * VIEW_MATRIX * vec4(c + side * VERTEX.x * s.x + vec3(0.0, VERTEX.y * s.y, 0.0), 1.0);
}
void fragment() {
	vec2 p = vec2(UV.x * 2.0 - 1.0, 1.0 - UV.y);
	float t = TIME + seed * 7.0;
	float big = texture(noise, vec2(p.x * 0.22 + seed, p.y * 0.32 - t * 0.42)).r - 0.5;
	float small = texture(noise, vec2(p.x * 0.55 - seed, p.y * 0.8 - t * 0.95)).r - 0.5;
	p.x += (big * 1.5 + small * 0.6) * p.y;
	float wide = mix(0.62, 0.04, pow(p.y, 0.8)) ;
	float body = 1.0 - smoothstep(wide * 0.25, wide, abs(p.x));
	body *= smoothstep(0.0, 0.1, p.y) * (1.0 - smoothstep(0.45, 0.98, p.y + small * 0.9 + big * 0.5));
	float hot = clamp(body * (1.25 - p.y) + small * 0.5 * body, 0.0, 1.0);
	vec3 c = mix(vec3(0.9, 0.12, 0.01), vec3(1.0, 0.45, 0.08), smoothstep(0.1, 0.5, hot));
	c = mix(c, vec3(1.0, 0.82, 0.42), smoothstep(0.5, 0.95, hot));
	ALBEDO = c * hot * 3.2;
}"""

# ponytail: flames from a shader and Godot's own sparks. Effekseer takes the sparks over when the effects are made.
## `s` makes it smaller than a campfire.
func _fire(p: Vector3, s := 1.0) -> void:
	var n := NoiseTexture2D.new()
	n.seamless = true
	n.width = 256
	n.height = 256
	n.noise = FastNoiseLite.new()
	n.noise.frequency = 0.02
	var sh := Shader.new()
	sh.code = FLAME
	for i in 5:
		var mi := MeshInstance3D.new()
		mi.mesh = QuadMesh.new()
		mi.mesh.size = Vector2.ONE
		mi.mesh.center_offset = Vector3(0, 0.5, 0)
		mi.extra_cull_margin = 2.0
		var m := ShaderMaterial.new()
		m.shader = sh
		m.set_shader_parameter("noise", n)
		m.set_shader_parameter("seed", i * 0.37)
		mi.material_override = m
		mi.scale = Vector3(rnd(0.5, 0.75), [1.25, 0.9, 0.8, 0.7, 1.0][i], 1) * s
		mi.position = p + Vector3([0.0, -0.14, 0.15, 0.04, -0.03][i], 0.1, [0.0, 0.1, 0.06, -0.14, 0.05][i]) * s
		add_child(mi)
	_flicker = OmniLight3D.new()
	_flicker.light_color = Color(1.0, 0.5, 0.18)
	_flicker.omni_range = 17.0
	_flicker.omni_attenuation = 1.3
	_flicker.light_size = 0.25
	_flicker.shadow_enabled = true
	_flicker.shadow_blur = 2.0
	_flicker.position = p + Vector3.UP * 0.75
	add_child(_flicker)
	Sound.loop(_flicker, "fire", -6.0, 3.0)
	var bark: Material = room.flat(Color(0.05, 0.035, 0.028), 0.95)
	for i in 6:
		var a := TAU * i / 6.0 + 0.2
		_pole(p + Vector3(sin(a) * 0.36, 0.04, cos(a) * 0.36) * s, p + Vector3(sin(a + 2.8) * 0.05, 0.42, cos(a + 2.8) * 0.05) * s, 0.045 * s, bark)
	var embers: Material = room.flat(Color(1.0, 0.25, 0.04), 0.9, 0.0, 4.0)
	for i in 26:
		var b := MeshInstance3D.new()
		b.mesh = BoxMesh.new()
		b.mesh.size = Vector3(rnd(0.03, 0.08), 0.03, rnd(0.03, 0.06))
		b.material_override = embers if i % 2 else bark
		b.position = p + Vector3(rnd(-0.28, 0.28), 0.08, rnd(-0.28, 0.28)) * s
		b.rotation = Vector3(rnd(0, 1), rnd(0, 6), 0)
		add_child(b)
	var up := GPUParticles3D.new()
	up.amount = 36
	up.lifetime = 3.2 * s * s
	up.position = p + Vector3.UP * 0.5 * s
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	pm.emission_sphere_radius = 0.22 * s
	pm.direction = Vector3.UP
	pm.spread = 14.0
	pm.initial_velocity_min = 0.8 * s
	pm.initial_velocity_max = 2.2 * s
	pm.gravity = Vector3(0.1 if s == 1.0 else 0.0, 0.35, 0)
	pm.turbulence_enabled = true
	pm.turbulence_noise_strength = 0.35
	pm.turbulence_noise_scale = 2.0
	pm.scale_min = 0.4
	pm.scale_max = 1.2
	var fade := Curve.new()
	fade.add_point(Vector2(0, 1))
	fade.add_point(Vector2(1, 0))
	pm.scale_curve = CurveTexture.new()
	pm.scale_curve.curve = fade
	up.process_material = pm
	up.draw_pass_1 = QuadMesh.new()
	up.draw_pass_1.size = Vector2(0.011, 0.011)
	var glow := StandardMaterial3D.new()
	glow.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	glow.albedo_color = Color(6.0, 2.2, 0.5)
	glow.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	up.draw_pass_1.material = glow
	add_child(up)

func _lantern(x: float, z: float, up := 0.0) -> void:
	prop("wooden_lantern_01", x, z, rnd(0, 360), 0.8, up, false)
	var l := OmniLight3D.new()
	l.light_color = Color(1.0, 0.62, 0.28)
	l.light_energy = 0.7
	l.omni_range = 4.5
	l.position = at(x, z, up + 0.24)
	add_child(l)

func _tent(x: float, z: float, turn: float) -> void:
	var p := at(x, z)
	var b := Basis(Vector3.UP, deg_to_rad(turn))
	var q := func(a, y, c) -> Vector3: return p + b * Vector3(a, y, c)
	var m: StandardMaterial3D = room.mat("white_plaster_02", 1.1, Color(0.62, 0.5, 0.32)).duplicate()
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.backlight_enabled = true
	m.backlight = Color(0.35, 0.22, 0.1)
	for s in [-1.0, 1.0]:
		# the side sags a little between ridge and ground
		_cloth([q.call(0, 1.65, -1.4), q.call(0, 1.6, 1.4), q.call(s * 0.6, 0.82, 1.42), q.call(s * 0.6, 0.82, -1.42)], Vector2(2.8, 1.0), m)
		_cloth([q.call(s * 0.6, 0.82, -1.42), q.call(s * 0.6, 0.82, 1.42), q.call(s * 1.3, -0.02, 1.4), q.call(s * 1.3, -0.02, -1.4)], Vector2(2.8, 1.1), m)
		_cloth([q.call(0, 1.65, -1.4), q.call(0, 1.65, -1.4), q.call(s * 0.6, 0.82, -1.42), q.call(0, 0, -1.4)], Vector2(0.6, 1.6), m)
		_cloth([q.call(s * 0.6, 0.82, -1.42), q.call(s * 0.6, 0.82, -1.42), q.call(s * 1.3, 0, -1.4), q.call(0, 0, -1.4)], Vector2(1.3, 0.8), m)
		# the door flap, tied back
		_cloth([q.call(0, 1.6, 1.4), q.call(0, 1.6, 1.4), q.call(s * 0.6, 0.82, 1.42), q.call(s * 0.5, 0.7, 1.6)], Vector2(0.5, 1.0), m)
	var wood: Material = room.flat(Color(0.3, 0.2, 0.12), 0.8)
	_pole(q.call(0, 0, 1.4), q.call(0, 1.72, 1.4), 0.025, wood)
	_pole(q.call(0, 0, -1.4), q.call(0, 1.72, -1.4), 0.025, wood)
	var rope: Material = room.flat(Color(0.6, 0.55, 0.45), 0.9)
	for e in [[0, 1.65, 1.4, 0, 0, 2.9], [0, 1.65, -1.4, 0, 0, -2.9]]: _pole(q.call(e[0], e[1], e[2]), q.call(e[3], e[4], e[5]), 0.006, rope)
	var inside := Node3D.new()
	inside.transform = Transform3D(b, p)
	add_child(inside)
	room._solid(inside, Vector3(2.2, 1.6, 2.6), Vector3.UP * 0.7)
	var l := OmniLight3D.new()
	l.light_color = Color(1.0, 0.6, 0.3)
	l.light_energy = 1.2
	l.omni_range = 3.2
	l.position = q.call(0, 0.7, 0)
	add_child(l)

func _camp() -> void:
	_sky("rogland_clear_night", 150.0, Color(0.55, 0.68, 1.0), 0.16, Color(0.16, 0.2, 0.3))
	sun.rotation_degrees = Vector3(-38, 215, 0)      # the moon; the photo has none
	env.tonemap_exposure = 1.75
	sun.directional_shadow_max_distance = 45.0
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.3, 0.4, 0.65)
	env.ambient_light_energy = 0.12
	env.glow_intensity = 0.6
	env.volumetric_fog_enabled = true
	env.volumetric_fog_density = 0.012
	env.volumetric_fog_albedo = Color(0.8, 0.85, 1.0)
	env.volumetric_fog_length = 50.0
	env.volumetric_fog_sky_affect = 0.0
	var line := [Vector2(0, 17), Vector2(1.5, 11), Vector2(-0.5, 5.5), Vector2(0, 2.5)]
	_ground([["forrest_ground_01", 2.4], ["forest_leaves_02", 2.4], ["park_dirt", 2.4, Color(0.62, 0.66, 0.7)]], func(x, z):
		var r := Vector2(x, z).length() + _noise.get_noise_2d(x * 8.0, z * 8.0)
		var bare := maxf(1.0 - smoothstep(2.2, 4.6, r), 1.0 - smoothstep(0.5, 1.1, _path(x, z, line)))
		if bare > 0.0: return [0, 2, bare]
		return [0, 1, clampf(_noise.get_noise_2d(x * 4.0, z * 4.0) * 2.0 + 0.2, 0.0, 1.0)])
	_fence(25.0)
	var free := func(x, z) -> bool: return _path(x, z, line) > 2.2 and Vector2(x - 5.8, z + 4.6).length() > 3.4
	plants("fir_sapling_medium", spread(190, 10.5, 70.0, 2.8, free), Vector2(0.9, 1.8), 0.13, 0.0, Color(1.5, 1.8, 1.4))
	plants("fir_sapling", spread(50, 8.0, 26.0, 1.5, free), Vector2(0.7, 1.5), 0.0, 40.0)
	plants("fern_02", spread(160, 5.5, 24.0, 0.7, free), Vector2(0.8, 1.7), 0.0, 30.0)
	plants("shrub_03", spread(60, 6.5, 24.0, 1.0, free), Vector2(0.8, 1.6), 0.0, 30.0)
	grass(22.0, 14.0, Vector2(0.08, 0.2), Color(0.2, 0.24, 0.12), Color(0.45, 0.5, 0.26), func(x, z): return smoothstep(4.0, 7.0, Vector2(x, z).length()) * smoothstep(0.8, 1.6, _path(x, z, line)))
	Sound.loop(self, "wind", -26.0, 40.0)
	prop("stone_fire_pit", 0, 0, 0, 1.0, -0.06)
	_fire(at(0, 0, 0.02))
	for a in [125.0, 235.0]:     # two logs and two stumps around the fire; the path comes in between
		var x := sin(deg_to_rad(a)) * 2.3
		var z := cos(deg_to_rad(a)) * 2.3
		prop("dead_tree_trunk", x, z, a, 1.5)
		_pair(x, z, 0.38, a + 180.0, 0.55, -0.14)
	for s in [["tree_stump_01", 58.0, 0.38], ["tree_stump_02", 302.0, 0.29]]:
		var x := sin(deg_to_rad(s[1])) * 2.6
		var z := cos(deg_to_rad(s[1])) * 2.6
		prop(s[0], x, z, s[1] * 3.0, 1.05, 0.0 if s[2] > 0.3 else 0.08)
		_seat(x * 0.93, z * 0.93, 0.41, s[1] + 180.0)    # on the edge nearest the fire
	room.door("garden", at(0.0, 18.2), 180.0, true)
	for r in [[-7.0, 4.5, 30.0, 1.0], [8.5, 2.5, 190.0, 1.2], [-6.5, -7.5, 100.0, 1.3]]: prop("rock_moss_set_02", r[0], r[1], r[2], r[3] * 0.45, -0.06, false)
	_tent(5.8, -4.6, -42.0)
	prop("wooden_crate_02", 3.9, -2.9, 30.0)
	_lantern(3.9, -2.9, 0.46)
	_lantern(-0.2, 6.3)
	_lantern(2.5, 10.2)
	_lantern(-1.2, 13.6)
	room.ball = room.thing("football", "football_inflated", at(-3.2, 3.0), 0.111, 0.43)

## The ball floats, and the waves bring it back to the sand.
func _physics_process(_delta: float) -> void:
	if kind not in ["beach", "sea"] or room.ball == null or room.ball.freeze: return
	var b: RigidBody3D = room.ball
	var level: float = call("water", b.global_position.x, b.global_position.z) if kind == "sea" else 0.0
	var under := clampf((level + 0.1 - b.global_position.y) / 0.22, 0.0, 1.0)
	if under > 0.0: b.apply_central_force(Vector3.UP * 11.0 * under + (Vector3(0, 0, 0.7) - b.linear_velocity) * 0.8 * under)

func _process(delta: float) -> void:
	_t += delta
	var c := get_viewport().get_camera_3d()
	if _water: _water.set_shader_parameter("clock", _t)
	if _terrain and c and c != _seen_by:
		_seen_by = c
		_terrain.set_camera(c)
		_terrain.set_clipmap_target(c)
	if _flicker: _flicker.light_energy = _glow * (1.0 + 0.15 * sin(_t * 9.0) * sin(_t * 3.7) + 0.1 * sin(_t * 23.0) * sin(_t * 5.1))
