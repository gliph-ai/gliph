class_name Vehicle extends RigidBody3D
## The rowing boat and the buggy. Whoever sits in the first seat drives. Never pushed by the physics
## engine: it moves by its own code, over the waves or over the sand. Its front is -z.

var id := ""                     # "boat" or "buggy"
var world                        # Worlds: ground(), water(), shores
var seats: Array[Node3D] = []    # the first one drives
var speed := 0.0                 # metres a second, forward
var turning := 0.0               # radians a second, to the left
var home: Transform3D
var grips := {}                  # "L" and "R": what the driver's hands hold
var _head := 0.0                 # the way it points, without the tilt
var _wish := Vector2.ZERO
var _pushed := false             # drive() was called since the last tick
var _put := false                # so was put()
var _fall := 0.0
var _alone := 0.0
var _hull: PhysicsShapeQueryParameters3D
var _oars: Array[Node3D] = []
var _stroke := [0.0, 0.0]
var _away := 1.28
var _wheels: Array[Node3D] = []  # front left, front right, rear left, rear right
var _wheel: Node3D               # the one you steer with
var _dust: GPUParticles3D
var _motor: AudioStreamPlayer3D
var _t := 0.0

static func make(kind: String, world_, at: Vector3, turn: float) -> Vehicle:
	var v := Vehicle.new()
	v.id = kind
	v.world = world_
	v.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
	v.freeze = true
	v.collision_layer = 2        # people and balls meet it, the camera does not
	v.collision_mask = 0
	v.position = at
	v.rotation_degrees.y = turn
	world_.add_child(v)
	v.home = v.global_transform
	v._head = v.rotation.y
	if kind == "boat": v._boat()
	else: v._buggy()
	v.seats[0].set_meta("grips", v.grips)
	return v

func still() -> bool:
	return absf(speed) < 0.03 and absf(turning) < 0.02

## x to the right, y forward, both -1 to 1. Called every tick by the one who drives.
func drive(wish: Vector2, _delta: float) -> void:
	_wish = wish.clampf(-1.0, 1.0)
	_pushed = true

## Where it is in the game of whoever drives it. Waves and ground are worked out here.
func put(t: Transform3D) -> void:
	var ahead := -t.basis.z
	var to := t.origin - global_position
	to.y = 0.0
	var dt := get_physics_process_delta_time()
	speed = lerpf(speed, to.dot(ahead) / dt, 0.2)
	turning = lerpf(turning, angle_difference(_head, atan2(-ahead.x, -ahead.z)) / dt, 0.2)
	if to.length() > 3.0:       # set down somewhere else, not driven there
		speed = 0.0
		turning = 0.0
	_wish = Vector2(clampf(-turning * 2.0, -1, 1), clampf(speed, -1, 1))
	_settle(t.origin, atan2(-ahead.x, -ahead.z), dt)
	_put = true

## Where you stand when you leave this seat; INF when there is nothing to stand on.
func exit(seat: Node3D) -> Vector3:
	var at := seat.global_position
	if id == "boat":
		var best := Vector3.INF
		for r: Rect2 in world.shores:
			var in_ := r.grow(-0.45)
			var p := Vector3(clampf(at.x, in_.position.x, in_.end.x), 0, clampf(at.z, in_.position.y, in_.end.y))
			p.y = world.ground(p.x, p.z) + 0.05
			var far := Vector2(p.x - at.x, p.z - at.z).length()
			if far < 3.2 and (best == Vector3.INF or far < Vector2(best.x - at.x, best.z - at.z).length()): best = p
		return best
	var side := signf(to_local(at).x)
	for o in [Vector3(side * 1.6, 0, 0.2), Vector3(side * -1.6, 0, 0.2), Vector3(0, 0, 2.6), Vector3(0, 0, -2.8)]:
		var p := to_global(o)
		p.y = world.ground(p.x, p.z) + 0.05
		if world.inside(p) and _free(Transform3D(Basis(), p + Vector3.UP * 0.8), Vector3(0.6, 1.2, 0.6)): return p
	return Vector3.INF

func _physics_process(delta: float) -> void:
	_t += delta
	if not _put:
		if not _pushed: _wish = Vector2.ZERO
		_go(delta)
	_put = false
	_pushed = false
	if id == "boat": _row(delta)
	else: _roll(delta)

func _go(delta: float) -> void:
	var taken := seats.any(func(s): return s.has_meta("user"))
	if id == "boat":
		speed += _wish.y * (1.5 if _wish.y > 0.0 else 0.9) * delta
		speed *= exp(-0.5 * delta)
		turning = lerpf(turning, -_wish.x * 0.6, 1.0 - exp(-1.6 * delta))
		# left where nobody can reach it, it comes back by itself
		_alone = 0.0 if taken or exit(seats[0]) != Vector3.INF else _alone + delta
		if _alone > 15.0:
			_alone = 0.0
			speed = 0.0
			return _settle(home.origin, home.basis.get_euler().y, delta)
	else:
		var slope := -global_basis.z.y if _fall == 0.0 else 0.0
		var brake := _wish.y * speed < -0.2
		if _fall == 0.0:
			speed += (_wish.y * (14.0 if brake else 7.0) - slope * 6.0 * float(taken or absf(slope) > 0.35)) * delta
			speed *= exp(-(0.5 if _wish.y != 0.0 else 1.6) * delta)
		if not taken and absf(speed) < 0.15: speed = 0.0
		speed = clampf(speed, -4.0, 13.0)
		# the faster it goes, the less the wheels turn
		turning = lerpf(turning, -_wish.x * speed * 0.42 / (1.0 + absf(speed) * 0.14), 1.0 - exp(-6.0 * delta))
	if still(): return _settle(global_position, _head, delta)
	var turn := _head + turning * delta
	var to := global_position + Basis(Vector3.UP, turn) * Vector3.FORWARD * speed * delta
	if _fits(to, turn): _settle(to, turn, delta)
	elif _fits(global_position, turn):       # nose against something: turn away from it
		speed *= -0.2
		_settle(global_position, turn, delta)
	elif not _fits(global_position, _head) and (world.inside(to) or to.length() < global_position.length()): _settle(to, turn, delta)   # it was put in here: let it out
	else:
		speed *= -0.2
		turning = 0.0
		_settle(global_position, _head, delta)

func _fits(at: Vector3, turn: float) -> bool:
	if not world.inside(at): return false
	var b := Basis(Vector3.UP, turn)
	at.y = 0.35 if id == "boat" else at.y + 1.0       # a wave does not lift it over a rock
	return _free(Transform3D(b, at), Vector3(1.5, 0.6, 4.2) if id == "boat" else Vector3(1.9, 0.7, 3.4))

func _free(t: Transform3D, size: Vector3) -> bool:
	if _hull == null:
		_hull = PhysicsShapeQueryParameters3D.new()
		_hull.shape = BoxShape3D.new()
		_hull.collision_mask = 1
	_hull.shape.size = size
	_hull.transform = t
	for hit in get_world_3d().direct_space_state.intersect_shape(_hull, 8):
		if hit.collider is StaticBody3D: return false     # the ground itself is not one
	return true

## Puts it on the water or the sand at that spot, tilted the way it lies there.
func _settle(at: Vector3, turn: float, delta: float) -> void:
	_head = turn
	var b := Basis(Vector3.UP, turn)
	var long := 1.5 if id == "boat" else 1.25
	var wide := 0.6 if id == "boat" else 0.85
	var high := func(x: float, z: float) -> float:
		var p := at + b * Vector3(x, 0, z)
		return world.water(p.x, p.z) if id == "boat" else world.ground(p.x, p.z)
	var fl: float = high.call(-wide, -long)
	var fr: float = high.call(wide, -long)
	var rl: float = high.call(-wide, long)
	var rr: float = high.call(wide, long)
	var y := (fl + fr + rl + rr) / 4.0
	var on := true
	if id == "buggy":     # over the crest of a dune it flies
		y = maxf(y, world.ground(at.x, at.z) - 0.12)      # a sharp crest lifts its belly
		_fall -= 9.8 * delta
		var up := global_position.y + _fall * delta
		on = up <= y + 0.02
		if on: _fall = 0.0
		else: y = up
		if on and speed != 0.0 and not _put: _fall = minf(0.0, (y - global_position.y) / delta) if y < global_position.y else maxf(0.0, (y - global_position.y) / delta * 0.9)
		if on and _fall < 0.0: _fall = 0.0
	var x := Vector3(wide * 2.0, (fr + rr - fl - rl) / 2.0, 0)
	var z := Vector3(0, (rl + rr - fl - fr) / 2.0, long * 2.0)
	var n := z.cross(x).normalized()
	var want := b * Basis(Quaternion(Vector3.UP, n))
	var q := global_basis.get_rotation_quaternion().slerp(want.get_rotation_quaternion(), 1.0 - exp(-(14.0 if on else 1.0) * delta))
	global_transform = Transform3D(Basis(q), Vector3(at.x, y, at.z))

# ---------------------------------------------------------------- how they are made

func _part(mesh: Mesh, m: Material, at := Vector3.ZERO, in_: Node3D = self) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = m
	mi.position = at
	in_.add_child(mi)
	return mi

func _box(size: Vector3, at: Vector3, m: Material, in_: Node3D = self) -> MeshInstance3D:
	var b := BoxMesh.new()
	b.size = size
	return _part(b, m, at, in_)

func _tube(points: Array, r: float, m: Material, in_: Node3D = self) -> void:
	for i in points.size() - 1:
		var a: Vector3 = points[i]
		var b: Vector3 = points[i + 1]
		var c := CapsuleMesh.new()
		c.radius = r
		c.height = a.distance_to(b) + r * 2.0
		c.radial_segments = 12
		c.rings = 3
		var up := (b - a).normalized()
		_part(c, m, (a + b) / 2.0, in_).basis = Basis(Quaternion(Vector3.UP, up)) if up.y > -0.999 else Basis()

## Like main's, but the pattern moves along with us.
func _stuff(n: String, size: float, tint: Color, rough := 1.0) -> StandardMaterial3D:
	var m: StandardMaterial3D = world.room.mat(n, size, tint, rough).duplicate()
	m.uv1_world_triplanar = false
	return m

func _seat(at: Vector3, turn: float) -> Node3D:
	var s: Node3D = world.room._seat(Vector3.ZERO, 0.0)
	s.reparent(self, false)
	s.position = at
	s.rotation_degrees.y = turn
	s.set_meta("vehicle", self)
	seats.append(s)
	return s

func _solid(size: Vector3, at: Vector3) -> void:
	var c := CollisionShape3D.new()
	c.shape = BoxShape3D.new()
	c.shape.size = size
	c.position = at
	add_child(c)

# ---- the boat. y = 0 is the waterline

const LONG := 4.2

## Half the width at the top, `f` from stern (0) to bow (1).
static func beam(f: float) -> float:
	return lerpf(0.5, 0.74, smoothstep(0.0, 0.42, f)) * sqrt(maxf(0.0, 1.0 - pow(smoothstep(0.42, 1.0, f), 2.4))) + 0.015

static func _side(f: float, u: float) -> Vector3:     # u from keel (0) to the top plank (1)
	var keel := -0.26 + 0.5 * pow(maxf(0.0, (f - 0.72) / 0.28), 2.0) + 0.08 * (1.0 - smoothstep(0.0, 0.2, f))
	var top := 0.4 + 0.2 * pow(absf(f - 0.4) / 0.6, 2.0)
	var a := u * PI / 2.0
	return Vector3(beam(f) * pow(sin(a), 0.75), lerpf(keel, top, pow(1.0 - cos(a), 0.8)), LONG * (0.5 - f) - 0.14 * u * smoothstep(0.85, 1.0, f))

func _shell(out: float, m: Material) -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	const N := 28
	const PLANKS := 6
	for side in [-1.0, 1.0]:
		for k in PLANKS:
			st.set_smooth_group(k + (10 if side > 0 else 0))
			for i in N:
				var q := []
				for c in [[0, 0], [1, 0], [1, 1], [0, 1]]:
					var p := _side(float(i + c[0]) / N, float(k + c[1]) / PLANKS)
					var edge := out + (0.014 if c[1] == 0 and out > 0.0 else 0.0)      # each plank overlaps the one below
					p += Vector3(edge, -edge * 0.5, 0)
					q.append(Vector3(p.x * side, p.y, p.z))
				for j in ([0, 1, 2, 0, 2, 3] if side > 0 else [0, 2, 1, 0, 3, 2]): st.add_vertex(q[j])
	st.set_smooth_group(30)      # the flat stern
	for k in PLANKS:
		var a := _side(0.0, float(k) / PLANKS)
		var b := _side(0.0, float(k + 1) / PLANKS)
		for v in [Vector3(-a.x, a.y, a.z), b, a, Vector3(-a.x, a.y, a.z), Vector3(-b.x, b.y, b.z), b]: st.add_vertex(v)
	st.generate_normals()
	_part(st.commit(), m)

func _boat() -> void:
	var paint := _stuff("weathered_brown_planks", 1.4, Color(0.62, 0.95, 1.05), 0.8)
	paint.cull_mode = BaseMaterial3D.CULL_DISABLED
	var wood := _stuff("weathered_brown_planks", 1.1, Color(1.0, 0.82, 0.62))
	wood.cull_mode = BaseMaterial3D.CULL_DISABLED
	var oak := _stuff("oak_veneer_01", 1.0, Color(0.85, 0.62, 0.42), 0.8)
	var steel: Material = world.room.flat(Color(0.35, 0.34, 0.32), 0.4, 0.9)
	_shell(0.012, paint)
	_shell(-0.012, wood)
	var rim := []
	for i in 23: rim.append(_side(i / 22.0, 1.0))
	for s in [-1.0, 1.0]: _tube(rim.map(func(p): return Vector3(p.x * s, p.y + 0.01, p.z)), 0.026, oak)
	_tube([Vector3(-_side(0, 1).x, _side(0, 1).y, _side(0, 1).z), _side(0, 1)], 0.026, oak)
	for i in 7:         # ribs, and boards to put your feet on
		var f := 0.12 + i * 0.115
		for s in [-1.0, 1.0]:
			var rib := []
			for u in 7: rib.append((_side(f, 0.12 + u * 0.145) - Vector3(0.03, -0.02, 0)) * Vector3(s, 1, 1))
			_tube(rib, 0.013, wood)
	for i in 5: _box(Vector3(0.13, 0.02, 2.7), Vector3(-0.28 + i * 0.14, -0.12, 0.2), wood)
	for b in [[0.0, 0.5], [1.55, 0.14], [-1.15, 0.72]]:      # a thwart: where along the boat, and how far forward
		var f: float = 0.5 - b[0] / LONG
		_box(Vector3(_side(f, 0.8).x * 2.0 - 0.04, 0.035, 0.3), Vector3(0, 0.27, b[0]), oak)
	_seat(Vector3(0, -0.17, 0.0), 0.0)              # rows, looking back at whoever sits in the stern
	_seat(Vector3(0, -0.17, 1.6), 180.0)
	_seat(Vector3(0, -0.17, -1.12), 180.0)
	for s in [-1.0, 1.0]:
		var lock := Node3D.new()
		lock.position = Vector3(s * 0.73, 0.5, 0.42)
		add_child(lock)
		_tube([Vector3(0, -0.09, 0), Vector3.ZERO], 0.012, steel, lock)
		var oar := Node3D.new()
		lock.add_child(oar)
		_tube([Vector3(-0.62 * s, 0, 0), Vector3(1.55 * s, 0, 0)], 0.02, oak, oar)
		_box(Vector3(0.5, 0.15, 0.014), Vector3(1.75 * s, 0, 0), oak, oar)
		var grip := Node3D.new()
		grip.transform = Transform3D(Basis(Vector3(0, 0, 1), Vector3(0, -1, 0), Vector3(1, 0, 0)), Vector3(-0.54 * s, 0.035, -0.08))      # palm down, fingers round it
		oar.add_child(grip)
		_oars.append(oar)
		grips["R" if s < 0 else "L"] = grip          # the rower looks the other way
	_tube([Vector3(0, 0.42, -1.75), Vector3(0.12, 0.2, -1.5), Vector3(-0.1, 0.0, -1.35), Vector3(0.1, -0.02, -1.2)], 0.014, world.room.flat(Color(0.66, 0.57, 0.4), 0.95))
	_solid(Vector3(1.4, 0.7, 4.0), Vector3(0, 0.1, 0))

## One stroke: blade back, in, pull, out. Each side pulls as hard as it has to.
func _row(delta: float) -> void:
	for i in 2:
		var s := [-1.0, 1.0][i] as float
		var pull := clampf(_wish.y - s * _wish.x * (1.0 if _wish.y >= 0.0 else -1.0), -1.0, 1.0)
		var before: float = _stroke[i]
		if absf(pull) > 0.1: _stroke[i] += delta * TAU * 0.55 * signf(pull)
		else: _stroke[i] = lerp_angle(_stroke[i], -PI / 2.0, 1.0 - exp(-3.0 * delta))      # blades up and at rest
		var a: float = _stroke[i]
		if absf(pull) > 0.1 and sin(before) < 0.0 and sin(a) >= 0.0: Sound.play(_oars[i].get_child(1), "splash", -14.0)
		var deep := sin(a)
		var away := 0.0 if seats[0].has_meta("user") else 1.28       # nobody rows: they lie along the boat
		_away = move_toward(_away, away, delta * 0.8)
		_oars[i].rotation = Vector3(0, s * lerpf(cos(a) * 0.5, -1.0, _away / 1.28) * (1.0 + 0.28 * _away / 1.28), s * lerpf(-0.16 - 0.13 * deep, 0.0, _away / 1.28))
		(_oars[i].get_child(1) as Node3D).rotation.x = lerpf(1.2, 0.0, smoothstep(-0.3, 0.2, deep))

# ---- the buggy. y = 0 is the sand

func _buggy() -> void:
	var paint: StandardMaterial3D = world.room.flat(Color(0.78, 0.2, 0.03), 0.48)
	paint.clearcoat_enabled = true
	paint.clearcoat = 0.25
	paint.cull_mode = BaseMaterial3D.CULL_DISABLED
	var steel: Material = world.room.flat(Color(0.05, 0.052, 0.056), 0.45, 0.6)
	var black: Material = world.room.flat(Color(0.028, 0.028, 0.03), 0.85)
	var alu: Material = world.room.flat(Color(0.6, 0.61, 0.63), 0.35, 0.9)
	var leather: Material = world.room.flat(Color(0.07, 0.06, 0.052), 0.65)
	# a tub between the wheels, deep enough for legs
	var tub: StandardMaterial3D = steel.duplicate()
	tub.cull_mode = BaseMaterial3D.CULL_DISABLED
	_box(Vector3(1.14, 0.03, 1.2), Vector3(0, 0.19, -0.1), steel)
	for s in [-1.0, 1.0]: _quad([Vector3(s * 0.62, 0.41, -0.8), Vector3(s * 0.69, 0.41, 0.7), Vector3(s * 0.57, 0.18, 0.5), Vector3(s * 0.57, 0.18, -0.7)], tub)
	_panel([[0.57, 0.18, -0.7], [0.55, 0.41, -0.95]], tub)
	_panel([[0.57, 0.18, 0.5], [0.6, 0.41, 0.8]], tub)
	# the frame, the same on both sides, and what joins them
	for s in [-1.0, 1.0]:
		_tube([Vector3(s * 0.32, 0.42, -1.72), Vector3(s * 0.6, 0.4, -0.75), Vector3(s * 0.66, 0.4, 0.75), Vector3(s * 0.42, 0.5, 1.55)], 0.026, steel)
		_tube([Vector3(s * 0.32, 0.62, -1.66), Vector3(s * 0.56, 0.86, -0.72), Vector3(s * 0.66, 0.8, 0.62), Vector3(s * 0.42, 0.78, 1.5)], 0.026, steel)
		_tube([Vector3(s * 0.56, 0.86, -0.72), Vector3(s * 0.5, 1.62, -0.12), Vector3(s * 0.52, 1.68, 0.5), Vector3(s * 0.42, 0.78, 1.5)], 0.028, steel)
		_tube([Vector3(s * 0.66, 0.4, 0.62), Vector3(s * 0.52, 1.68, 0.5)], 0.026, steel)
		_tube([Vector3(s * 0.32, 0.42, -1.72), Vector3(s * 0.32, 0.62, -1.66)], 0.026, steel)
		_tube([Vector3(s * 0.6, 0.4, -0.75), Vector3(s * 0.56, 0.86, -0.72)], 0.022, steel)
	for p in [[0.32, 0.42, -1.72], [0.32, 0.62, -1.66], [0.56, 0.86, -0.72], [0.5, 1.62, -0.12], [0.52, 1.68, 0.5], [0.42, 0.78, 1.5], [0.42, 0.5, 1.55]]:
		_tube([Vector3(-p[0], p[1], p[2]), Vector3(p[0], p[1], p[2])], 0.024, steel)
	_tube([Vector3(-0.52, 1.68, 0.5), Vector3(0.62, 0.45, 0.62)], 0.02, steel)
	# bodywork: nose, flanks, roof
	_panel([[0.3, 0.66, -1.7], [0.5, 0.9, -0.7]], paint)
	_panel([[0.3, 0.4, -1.76], [0.3, 0.66, -1.7]], paint)
	for s in [-1.0, 1.0]:
		_quad([Vector3(s * 0.3, 0.4, -1.76), Vector3(s * 0.3, 0.66, -1.7), Vector3(s * 0.55, 0.9, -0.7), Vector3(s * 0.62, 0.4, -0.76)], paint)
		_quad([Vector3(s * 0.62, 0.4, -0.76), Vector3(s * 0.6, 0.7, -0.72), Vector3(s * 0.69, 0.66, 0.62), Vector3(s * 0.69, 0.4, 0.7)], paint)
		_quad([Vector3(s * 0.69, 0.4, 0.7), Vector3(s * 0.69, 0.8, 0.62), Vector3(s * 0.45, 0.8, 1.46), Vector3(s * 0.45, 0.52, 1.5)], paint)
	_panel([[0.5, 1.655, -0.1], [0.52, 1.71, 0.5]], paint)
	var lamp: Material = world.room.flat(Color(1.0, 0.95, 0.82), 0.2, 0.0, 2.5)
	for s in [-1.0, 1.0]:
		var c := CylinderMesh.new()
		c.top_radius = 0.085
		c.bottom_radius = 0.06
		c.height = 0.09
		_part(c, steel, Vector3(s * 0.22, 0.76, -1.62)).rotation.x = -PI / 2
		_part(c, lamp, Vector3(s * 0.22, 0.76, -1.63)).transform = Transform3D(Basis(Vector3.RIGHT, -PI / 2).scaled(Vector3(0.85, 0.85, 1.0)), Vector3(s * 0.22, 0.76, -1.625))
		_part(c, world.room.flat(Color(0.9, 0.05, 0.03), 0.3, 0.0, 1.2), Vector3(s * 0.36, 0.7, 1.56)).transform = Transform3D(Basis(Vector3.RIGHT, PI / 2).scaled(Vector3(0.5, 0.5, 0.5)), Vector3(s * 0.36, 0.7, 1.55))
	# dashboard, wheel, seats
	_box(Vector3(1.04, 0.16, 0.12), Vector3(0, 0.8, -0.62), black)
	_wheel = Node3D.new()
	_wheel.position = Vector3(-0.29, 0.86, -0.36)
	_wheel.rotation.x = deg_to_rad(62)
	add_child(_wheel)
	var ring := TorusMesh.new()
	ring.inner_radius = 0.135
	ring.outer_radius = 0.165
	var turn := Node3D.new()
	_wheel.add_child(turn)
	_part(ring, black, Vector3.ZERO, turn)
	for a in 3: _tube([Vector3.ZERO, Vector3(sin(a * TAU / 3 + PI), 0, cos(a * TAU / 3 + PI)) * 0.15], 0.01, alu, turn)
	_tube([Vector3(-0.29, 0.86, -0.36), Vector3(-0.29, 0.72, -0.62)], 0.016, steel)
	for s in [-1.0, 1.0]:
		var g := Node3D.new()
		g.transform = Transform3D(Basis(Vector3(0, -1, 0), Vector3(-s, 0, 0), Vector3(0, 0, -s)), Vector3(s * 0.185, 0.085, 0))
		turn.add_child(g)
		grips["L" if s < 0 else "R"] = g
		var x: float = s * 0.29
		for e in [[Vector3(0.46, 0.12, 0.48), Vector3(x, 0.53, 0.12), 0.1], [Vector3(0.44, 0.62, 0.11), Vector3(x, 0.86, 0.42), -0.2], [Vector3(0.26, 0.17, 0.09), Vector3(x, 1.26, 0.5), -0.2],
				[Vector3(0.07, 0.16, 0.44), Vector3(x - 0.22, 0.59, 0.14), 0.1], [Vector3(0.07, 0.16, 0.44), Vector3(x + 0.22, 0.59, 0.14), 0.1]]:
			_part(_soft(e[0]), leather, e[1]).rotation.x = e[2]
		_seat(Vector3(x, 0.19, 0.16), 180.0)
	# engine behind, with its exhaust
	_box(Vector3(0.5, 0.34, 0.5), Vector3(0, 0.62, 1.12), alu)
	for i in 6: _box(Vector3(0.56, 0.012, 0.42), Vector3(0, 0.52 + i * 0.045, 1.12), steel)
	_tube([Vector3(0.28, 0.55, 1.2), Vector3(0.36, 0.5, 1.5), Vector3(0.3, 0.9, 1.72)], 0.032, alu)
	# wheels: a fat tyre with blocks, a hub, an arm and a spring
	for i in 4:
		var s := -1.0 if i % 2 == 0 else 1.0
		var front := i < 2
		var r := 0.36 if front else 0.42
		var at := Vector3(s * 0.84, r, -1.22 if front else 1.18)
		var hub := Node3D.new()
		hub.position = at
		add_child(hub)
		var spin := Node3D.new()
		hub.add_child(spin)
		var w := 0.22 if front else 0.3
		var tyre := CylinderMesh.new()
		tyre.top_radius = r - 0.03
		tyre.bottom_radius = r - 0.03
		tyre.height = w
		var round_ := TorusMesh.new()
		round_.outer_radius = r - 0.015
		round_.inner_radius = r - 0.2
		round_.ring_segments = 20
		var t1 := _part(round_, black, Vector3.ZERO, spin)
		t1.transform = Transform3D(Basis(Vector3.BACK, PI / 2).scaled(Vector3(w / 0.185, 1, 1)), Vector3.ZERO)
		var rimm := CylinderMesh.new()
		rimm.top_radius = r - 0.16
		rimm.bottom_radius = r - 0.16
		rimm.height = w * 0.72
		_part(rimm, alu, Vector3.ZERO, spin).rotation.z = PI / 2
		for a in 6: _part(_soft(Vector3(0.02, 0.05, (r - 0.16) * 2.0)), steel, Vector3(s * w * 0.37, 0, 0), spin).rotation.x = a * PI / 6
		var blocks := MultiMeshInstance3D.new()
		blocks.multimesh = MultiMesh.new()
		blocks.multimesh.transform_format = MultiMesh.TRANSFORM_3D
		blocks.multimesh.mesh = BoxMesh.new()
		blocks.multimesh.mesh.size = Vector3(w * 0.42, 0.035, 0.05)
		blocks.multimesh.instance_count = 44
		for k in 44: blocks.multimesh.set_instance_transform(k, Transform3D(Basis(Vector3.RIGHT, k * TAU / 44.0), Vector3.ZERO).translated_local(Vector3((0.24 if k % 2 else -0.24) * w, r - 0.02, 0)))
		blocks.material_override = black
		spin.add_child(blocks)
		_wheels.append(hub)
		var inner := Vector3(s * (0.4 if front else 0.45), 0.45, at.z + 0.05)
		for dz in [-0.14, 0.14]: _tube([inner + Vector3(0, 0, dz), at - Vector3(s * 0.1, 0, 0)], 0.018, steel)
		_tube([at - Vector3(s * 0.16, -0.02, 0), Vector3(s * 0.44, 0.86, at.z + 0.12)], 0.014, alu)
		_tube([(at - Vector3(s * 0.16, -0.02, 0)).lerp(Vector3(s * 0.44, 0.86, at.z + 0.12), 0.3), (at - Vector3(s * 0.16, -0.02, 0)).lerp(Vector3(s * 0.44, 0.86, at.z + 0.12), 0.8)], 0.034, world.room.flat(Color(0.95, 0.72, 0.05), 0.4))
	_solid(Vector3(1.9, 0.7, 3.5), Vector3(0, 0.6, 0))
	_dust = GPUParticles3D.new()
	_dust.amount = 70
	_dust.lifetime = 1.8
	_dust.position = Vector3(0, 0.15, 1.5)
	_dust.emitting = false
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	pm.emission_box_extents = Vector3(0.9, 0.05, 0.2)
	pm.direction = Vector3(0, 1, 0.6)
	pm.spread = 35.0
	pm.initial_velocity_min = 0.4
	pm.initial_velocity_max = 1.5
	pm.gravity = Vector3(0.4, -0.3, 0)
	pm.scale_min = 0.6
	pm.scale_max = 1.6
	var grow := Curve.new()
	grow.add_point(Vector2(0, 0.25))
	grow.add_point(Vector2(1, 1))
	pm.scale_curve = CurveTexture.new()
	pm.scale_curve.curve = grow
	var fade := Gradient.new()
	fade.set_color(0, Color(0.66, 0.46, 0.28, 0.24))
	fade.set_color(1, Color(0.66, 0.46, 0.28, 0.0))
	pm.color_ramp = GradientTexture1D.new()
	pm.color_ramp.gradient = fade
	_dust.process_material = pm
	_dust.draw_pass_1 = QuadMesh.new()
	var puff := StandardMaterial3D.new()
	puff.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	puff.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	puff.vertex_color_use_as_albedo = true
	puff.roughness = 1.0
	puff.proximity_fade_enabled = true
	var soft := GradientTexture2D.new()
	soft.fill = GradientTexture2D.FILL_RADIAL
	soft.fill_from = Vector2(0.5, 0.5)
	soft.fill_to = Vector2(0.5, 0.0)
	soft.gradient = Gradient.new()
	soft.gradient.set_color(0, Color.WHITE)
	soft.gradient.set_color(1, Color(1, 1, 1, 0))
	puff.albedo_texture = soft
	_dust.draw_pass_1.material = puff
	add_child(_dust)
	_motor = Sound.loop(self, "motor", -80.0, 5.0)

## A box with round edges.
func _soft(size: Vector3) -> Mesh:
	var r := minf(size.x, minf(size.y, size.z)) * 0.42
	var st := SurfaceTool.new()
	var s := SphereMesh.new()
	s.radius = r
	s.height = r * 2.0
	s.radial_segments = 16
	s.rings = 8
	var a := s.get_mesh_arrays()
	var core := size / 2.0 - Vector3.ONE * r
	var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
	var nrm: PackedVector3Array = a[Mesh.ARRAY_NORMAL]
	for i in v.size(): v[i] += Vector3(signf(snappedf(nrm[i].x, 0.01)), signf(snappedf(nrm[i].y, 0.01)), signf(snappedf(nrm[i].z, 0.01))) * core
	a[Mesh.ARRAY_VERTEX] = v
	a[Mesh.ARRAY_TANGENT] = null
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
	return m

## A sheet across the car between two heights: [[half width, y, z], [half width, y, z]].
func _panel(e: Array, m: Material) -> void:
	_quad([Vector3(-e[0][0], e[0][1], e[0][2]), Vector3(e[0][0], e[0][1], e[0][2]), Vector3(e[1][0], e[1][1], e[1][2]), Vector3(-e[1][0], e[1][1], e[1][2])], m)

func _quad(p: Array, m: Material) -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in [0, 1, 2, 0, 2, 3]: st.add_vertex(p[i])
	st.generate_normals()
	_part(st.commit(), m)

func _roll(delta: float) -> void:
	for i in 4:
		var r := 0.36 if i < 2 else 0.42
		_wheels[i].get_child(0).rotation.x -= speed * delta / r
		if i < 2: _wheels[i].rotation.y = lerpf(_wheels[i].rotation.y, -_wish.x * 0.45, 1.0 - exp(-8.0 * delta))
	_wheel.get_child(0).rotation.y = _wheels[0].rotation.y * 1.6
	_dust.emitting = absf(speed) > 2.0 and _fall == 0.0
	_dust.amount_ratio = clampf(absf(speed) / 10.0, 0.1, 1.0)
	var on := seats[0].has_meta("user")
	_motor.volume_db = lerpf(_motor.volume_db, -14.0 + absf(speed) * 0.5 if on else -80.0, 1.0 - exp(-(8.0 if on else 2.0) * delta))
	_motor.pitch_scale = lerpf(_motor.pitch_scale, 0.8 + absf(speed) * 0.13 + absf(_wish.y) * 0.25, 1.0 - exp(-4.0 * delta))
