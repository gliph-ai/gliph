class_name Person extends CharacterBody3D
## One person in the room: body, face, hands, and what they are doing.

const LOOPS := ["idle_breathe_01", "idle_look_around_01", "walk_neutral_01", "run_neutral_01", "sit_chair_idle_neutral_01",
	"sit_table_idle_neutral_01", "gestic_talk_neutral_01", "gestic_talk_relaxed_01", "dancing_cool"]
# what goes over the line -> the movement, and what floats up with it
const GESTURES := {"wave": ["wave_01", "👋"], "dance": ["dancing_cool", "🕺"], "heart": ["", "❤️"], "laugh": ["gestic_laugh_loud", "😂"],
	"thumbs": ["gestic_listen_accept_01", "👍"], "cheer": ["cheer_01", "🎉"], "ouch": ["", ""]}
const ONCE := ["sit_down_chair_01", "sit_stand_up_chair_01", "wave_01", "cheer_01", "gestic_laugh_loud", "gestic_listen_accept_01"]
const LEAP := 3.95              # m/s, over a table
static var _libs := {}
static var _curves := {}
static var _speeds := {}

signal took(body: RigidBody3D)
signal let_go(body: RigidBody3D)
signal sat(chair: Node3D)
signal stood(chair: Node3D)

var who := "Male_Adult_08"
var label := ""
var user := ""                  # whose account this is
var wish := Vector3.ZERO        # where the person wants to go, world space, length 0..1
var running := false
var jump := false               # asked for; happens on landing when asked a moment too early
var saying := ""                # in the bubble over their head
var said_until := INF
var writing := false            # a chat line, so others see three dots
var away := false
var in_voice := false
var seat: Node3D                # the chair in use
var state := "stand"            # stand, to_chair, sitting_down, climbing, seated, rolling_out, standing_up, gesture
var held: RigidBody3D
var talking := false
var typing_until := 0.0
var always_typing := false
var last_gesture := ""
var gestures := 0               # how many so far, so the same one twice still shows
var remote := false             # moved by someone else's game: follows seen_at instead of wish
var seen_at := Vector3.ZERO
var seen_turn := 0.0
var hands: Hands
var skeleton: Skeleton3D
var _body: Node3D
var _flat := 0.0                # 1 is on your back
var _hops := 0
var _landed := 0.0
var _asked := 0.0
var _ap: AnimationPlayer
var _mesh: MeshInstance3D
var _g := "m"
var _from := Vector3.ZERO
var _throw := -1.0
var _throw_dir := Vector3.ZERO
var _blink := randf_range(1.0, 4.0)
var _t := randf() * 20.0
var _shape := {}
var _foot := 0
var _key := 0.0

func _ready() -> void:
	_g = "f" if who.contains("Female") else "m"
	collision_layer = 2
	collision_mask = 1 | 2 | 8     # 8: where a place ends for people, though not for a ball
	var shape := CollisionShape3D.new()
	shape.shape = CapsuleShape3D.new()
	shape.shape.radius = 0.26
	shape.shape.height = 1.75
	shape.position.y = 0.875
	add_child(shape)
	var body: Node3D = load("res://people/%s/%s_facial.fbx" % [who, who]).instantiate()
	_body = body
	add_child(body)
	skeleton = body.get_node("Skeleton3D")
	for c in skeleton.get_children(): if c is MeshInstance3D: _mesh = c
	_dress()
	_ap = body.get_node("AnimationPlayer")
	for l in _ap.get_animation_library_list(): _ap.remove_animation_library(l)
	_ap.add_animation_library("", library(_g))
	_ap.animation_finished.connect(_finished)
	hands = Hands.new()
	skeleton.add_child(hands)
	for i in _mesh.mesh.get_blend_shape_count():
		_shape[str(_mesh.mesh.get_blend_shape_name(i)).get_slice(".", 1)] = i
	if label != "":
		var tag := Label3D.new()
		tag.text = label
		tag.font_size = 40
		tag.pixel_size = 0.0022
		tag.outline_size = 10
		tag.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		tag.position.y = 1.98
		tag.modulate = Color(0.8, 0.8, 0.8)
		tag.name = "Tag"
		add_child(tag)
	play("idle_breathe_01", 0.0)
	_ap.seek(randf() * 2.0)

## The movements, shared by everyone of the same build. Walking is turned into walking on the spot.
static func library(g: String) -> AnimationLibrary:
	if _libs.has(g): return _libs[g]
	var lib := AnimationLibrary.new()
	for n in LOOPS + ONCE:
		var src: Node = load("res://anim/%s_%s.fbx" % [g, n]).instantiate()
		var ap: AnimationPlayer = src.get_node("AnimationPlayer")
		var a: Animation = ap.get_animation(ap.get_animation_list()[0]).duplicate(true)
		var travel := a.find_track("MotionExtractionHelper", Animation.TYPE_POSITION_3D)
		var root := a.find_track("Skeleton3D:Bip01", Animation.TYPE_POSITION_3D)
		if travel >= 0:
			var c := Curve3D.new()
			for k in 33: c.add_point(a.position_track_interpolate(travel, a.length * k / 32.0))
			_curves[g + n] = c
			_speeds[g + n] = a.position_track_interpolate(travel, a.length).length() / a.length
			for k in a.track_get_key_count(root):
				var p: Vector3 = a.track_get_key_value(root, k)
				a.track_set_key_value(root, k, p - a.position_track_interpolate(travel, a.track_get_key_time(root, k)))
		for i in range(a.get_track_count() - 1, -1, -1):
			var path := str(a.track_get_path(i))
			# the face is driven by shapes, and bone lengths stay each person's own
			if not path.begins_with("Skeleton3D:") or (a.track_get_type(i) != Animation.TYPE_ROTATION_3D and i != root): a.remove_track(i)
		a.loop_mode = Animation.LOOP_LINEAR if n in LOOPS else Animation.LOOP_NONE
		lib.add_animation(n, a)
		src.free()
	_libs[g] = lib
	return lib

func _dress() -> void:
	var dir := "res://people/%s/" % who
	for i in _mesh.mesh.get_surface_count():
		var n: String = _mesh.mesh.surface_get_material(i).resource_name   # m014_head
		var m := StandardMaterial3D.new()
		if n.ends_with("opacity"):   # hair and lashes
			m.albedo_texture = load(dir + n + "_color.png")
			m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_HASH
			m.alpha_antialiasing_mode = BaseMaterial3D.ALPHA_ANTIALIASING_ALPHA_TO_COVERAGE
			m.cull_mode = BaseMaterial3D.CULL_DISABLED
			m.roughness = 0.6
		else:
			m.albedo_texture = load(dir + n + "_color.jpg")
			m.normal_enabled = true
			m.normal_texture = load(dir + n + "_normal.jpg")
			m.roughness = 0.55 if n.ends_with("head") else 0.85
			m.metallic_specular = 0.4
			if n.ends_with("head"):
				m.subsurf_scatter_enabled = true
				m.subsurf_scatter_strength = 0.08
				m.albedo_color = Color(0.93, 0.98, 1.0)   # the photos were taken in warm light
		_mesh.set_surface_override_material(i, m)

func play(n: String, blend := 0.3) -> void:
	if _ap.current_animation != n: _ap.play(n, blend)

func gesture(n: String) -> void:
	last_gesture = n
	gestures += 1
	if n == "ouch": return say("ouch ^$&*!", 4.0)
	_float(GESTURES[n][1])
	if state == "stand" and GESTURES[n][0] != "":
		state = "gesture"
		play(GESTURES[n][0])

func say(t: String, secs := 20.0) -> void:
	saying = t
	said_until = Time.get_ticks_msec() / 1000.0 + secs

func _float(t: String) -> void:
	if not is_inside_tree(): return
	var l := Label3D.new()
	l.text = t
	l.font_size = 96
	l.pixel_size = 0.0025
	l.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	l.no_depth_test = true
	l.position = head() - global_position + Vector3(randf_range(-0.2, 0.2), 0.35, 0)
	l.top_level = false
	add_child(l)
	var w := l.create_tween()
	w.tween_property(l, "position:y", l.position.y + 0.8, 1.6)
	w.parallel().tween_property(l, "modulate:a", 0.0, 0.6).set_delay(1.0)
	w.tween_callback(l.queue_free)

## Where the head is, whatever the person is doing.
func head() -> Vector3:
	return skeleton.global_transform * skeleton.get_bone_global_pose(skeleton.find_bone("Bip01 Head")).origin

func sit(chair: Node3D) -> void:
	if state not in ["stand", "gesture"] or chair.has_meta("user"): return
	chair.set_meta("user", self)
	seat = chair
	state = "to_chair"
	velocity = Vector3.ZERO
	wish = Vector3.ZERO
	var out := _roll(true)
	# the movement ends half a metre behind where it starts: begin in front of the chair
	_from = out - chair.global_basis * Vector3(0, 0, _curve("sit_down_chair_01", 1.0).z)
	_from.y = chair.global_position.y
	if pose(): _from = _beside(global_position)
	elif chair.has_meta("vehicle"): _from = global_position
	sat.emit(chair)

## "" for a chair, "lie" for a lounger, "perch" for a branch.
func pose() -> String:
	return seat.get_meta("pose", "") if seat else ""

## The spot on the ground next to a lounger or under a branch, on the side of `near`.
func _beside(near: Vector3) -> Vector3:
	var at := seat.global_position
	if pose() == "lie":
		var side := signf(seat.to_local(near).x)
		at += seat.global_basis * Vector3(0.75 * (side if side != 0.0 else 1.0), 0, 0.3)
	else: at += seat.global_basis.z * 0.5
	var hit := get_world_3d().direct_space_state.intersect_ray(PhysicsRayQueryParameters3D.create(at, at + Vector3.DOWN * 8.0, 1))
	return hit.position if hit else Vector3(at.x, global_position.y, at.z)

## Up into the tree or onto the lounger, hands first.
func _climb() -> void:
	state = "climbing"
	_ap.speed_scale = 1.0
	var up := pose() == "perch"
	var chair := seat
	play("walk_neutral_01" if up else "idle_breathe_01", 0.3)
	var t := create_tween().set_process_mode(Tween.TWEEN_PROCESS_PHYSICS).set_trans(Tween.TRANS_SINE)
	var to := seat.global_position
	if up:
		t.tween_property(self, "global_position", to + Vector3(0, -0.3, 0) + seat.global_basis.z * 0.35, maxf(0.8, (to.y - global_position.y) / 1.3))
		t.tween_property(self, "global_position", to, 0.5)
	else:         # the seat may be on the water, and never quite still
		var from := global_position
		t.tween_method(func(f): if seat == chair: global_position = from.lerp(seat.global_position, f) + Vector3.UP * 0.35 * sin(f * PI), 0.0, 1.0, 0.9)
		if pose(): t.parallel().tween_property(self, "_flat", 1.0, 0.9)
	t.tween_callback(func(): if state == "climbing" and seat == chair: _seated())

## Desk chairs roll back to let you in, and up to the desk once you sit. Returns where the chair ends up.
func _roll(out: bool) -> Vector3:
	if seat.has_meta("vehicle"): return seat.global_position
	var to: Vector3 = seat.get_meta("home")
	if out and seat.has_meta("desk"): to -= seat.global_basis.z * 0.55
	var t := seat.create_tween().set_trans(Tween.TRANS_SINE).set_process_mode(Tween.TWEEN_PROCESS_PHYSICS)
	t.tween_property(seat, "global_position", to, 0.5 if to.distance_to(seat.global_position) > 0.01 else 0.01)
	return to

func _go_to_chair(delta: float) -> void:
	var left := _from - global_position
	left.y = 0.0
	var turn: float = seat.global_rotation.y if left.length() < 0.35 else atan2(left.x, left.z)
	rotation.y = lerp_angle(rotation.y, turn, 1.0 - exp(-12.0 * delta))
	global_position = global_position.move_toward(_from, delta * 1.5)
	play("walk_neutral_01", 0.2)
	_ap.speed_scale = 1.5 / _speeds[_g + "walk_neutral_01"]
	if left.length() < 0.01 and absf(angle_difference(rotation.y, seat.global_rotation.y)) < 0.08:
		rotation.y = seat.global_rotation.y
		_ap.speed_scale = 1.0
		if pose() or seat.has_meta("vehicle"): return _climb()
		state = "sitting_down"
		play("sit_down_chair_01", 0.25)

## Straight into the chair, for people who are already at work when the room opens.
func sit_now(chair: Node3D) -> void:
	chair.set_meta("user", self)
	seat = chair
	global_position = chair.global_position
	global_rotation.y = chair.global_rotation.y
	_from = global_position
	if pose() == "lie": _flat = 1.0
	_seated()

func _seated() -> void:
	state = "seated"
	_ap.speed_scale = 1.0
	_roll(false)
	play("idle_breathe_01" if pose() == "lie" else "sit_table_idle_neutral_01" if seat.has_meta("desk") else "sit_chair_idle_neutral_01", 0.4)
	if pose() == "perch": say("digging this view dude", 6.0)
	_ap.seek(randf() * 20.0)

func stand() -> void:
	if state != "seated": return
	if seat.has_meta("vehicle") and seat.get_meta("vehicle").exit(seat) == Vector3.INF: return say("no ground to stand on here", 3.0)
	if pose() or seat.has_meta("vehicle"):
		stood.emit(seat)
		return _get_off()
	state = "rolling_out"
	stood.emit(seat)
	_roll(true)
	await get_tree().create_timer(0.5 if seat.has_meta("desk") else 0.02, false, true).timeout
	if state != "rolling_out": return
	state = "standing_up"
	_from = global_position
	play("sit_stand_up_chair_01", 0.3)

## Off a lounger, out of a boat, or a jump down from a branch.
func _get_off() -> void:
	var to := global_position
	if seat.has_meta("vehicle"): to = seat.get_meta("vehicle").exit(seat)
	elif pose() == "lie": to = _beside(global_position + global_basis.x)
	else: to += seat.global_basis.z * 0.5
	var chair := seat
	var high := pose() == "perch"
	state = "standing_up"
	play("idle_breathe_01", 0.4)
	var t := create_tween().set_process_mode(Tween.TWEEN_PROCESS_PHYSICS).set_trans(Tween.TRANS_SINE)
	t.tween_property(self, "global_position", to, 0.15 if high else 0.8)
	t.parallel().tween_property(self, "_flat", 0.0, 0.15 if high else 0.8)
	t.tween_callback(func():
		if seat != chair: return
		seat.remove_meta("user")
		seat = null
		global_rotation = Vector3(0, global_rotation.y, 0)
		velocity = Vector3.ZERO
		state = "stand")

## Out of the chair at once: someone else had it first, or this person is gone.
func leave_seat() -> void:
	if not seat: return
	seat.remove_meta("user")
	if not seat.has_meta("vehicle"): _roll(false)
	if seat.has_meta("vehicle") and state != "to_chair":
		var out: Vector3 = seat.get_meta("vehicle").exit(seat)
		global_position = out if out != Vector3.INF else _from
	elif state != "to_chair": global_position = _from
	seat = null
	_flat = 0.0
	global_rotation = Vector3(0, global_rotation.y, 0)
	state = "stand"
	_ap.speed_scale = 1.0

func _finished(n: StringName) -> void:
	if n == &"sit_down_chair_01" and state == "sitting_down": _seated()
	elif n == &"sit_stand_up_chair_01" and state == "standing_up" and seat:
		seat.remove_meta("user")
		_roll(false)
		seat = null
		state = "stand"
	elif state == "gesture": state = "stand"

func _curve(n: String, f: float) -> Vector3:
	var c: Curve3D = _curves[_g + n]
	return c.samplef(clampf(f, 0.0, 1.0) * 32.0)

func grab(body: RigidBody3D, steal := false) -> void:
	if held: return
	if steal and body.has_meta("holder"): body.get_meta("holder").lose()
	if body.has_meta("holder"): return
	take(body)
	took.emit(body)

func take(body: RigidBody3D) -> void:
	held = body
	body.set_meta("holder", self)
	body.freeze = true
	body.collision_layer = 0

## Someone else has it, or it was let go in their game: no throw of our own.
func lose() -> void:
	_throw = -1.0
	if not held: return
	held.remove_meta("holder")
	held.collision_layer = 4
	held = null

## Through a door with it: out of these hands without a word to the others.
func hand_over() -> RigidBody3D:
	var b := held
	lose()
	return b

func throwing() -> bool:
	return _throw >= 0.0

## The arm goes back; the ball leaves when their game says so.
func wind_up() -> void:
	if held and _throw < 0.0: _throw = 0.0

func throw_held(dir: Vector3) -> void:
	if held and _throw < 0.0:
		_throw = 0.0
		_throw_dir = dir

func drop() -> void:
	_release(global_basis.z * 0.8 + velocity)

func _release(v: Vector3) -> void:
	if not held: return
	_throw = -1.0
	# arms reach through a wall, the ball must not: bring it back to this side
	var eye := global_position + Vector3.UP * 1.4
	var grip: float = held.get_meta("grip", 0.11)
	var way := held.global_position - eye
	var hit := get_world_3d().direct_space_state.intersect_ray(PhysicsRayQueryParameters3D.create(eye, held.global_position + way.normalized() * grip, 1))
	if hit: held.global_position = hit.position - way.normalized() * (grip + 0.03)
	held.freeze = false
	held.collision_layer = 4
	held.remove_meta("holder")
	held.linear_velocity = v
	held.angular_velocity = global_basis.x * -v.length() * 1.2
	held.set_meta("last", self)
	var body := held
	held = null
	let_go.emit(body)

func _physics_process(delta: float) -> void:
	match state:
		"to_chair": _go_to_chair(delta)
		"seated", "rolling_out":
			if seat.has_meta("vehicle"): global_transform = seat.global_transform.orthonormalized()
			else: global_position = seat.global_position
		"sitting_down": global_position = _from + global_basis * _curve("sit_down_chair_01", _ap.current_animation_position / _ap.current_animation_length)
		"standing_up": global_position = _from + global_basis * _curve("sit_stand_up_chair_01", _ap.current_animation_position / _ap.current_animation_length)
		"stand", "gesture":
			if remote: _be_moved(delta)
			else: _walk(delta)
	if _flat > 0.0 or _body.position != Vector3.ZERO:    # on your back: hips on the seat, feet along it, the back against the rest
		_body.transform = Transform3D(Basis(Vector3.RIGHT, -PI / 2 * _flat), Vector3(0, 0.12, 1.15) * _flat)
		hands.bend = 0.55 * _flat
	_use_hands(delta)

func _walk(delta: float) -> void:
	var top := 3.6 if running else 1.55
	_asked = 0.18 if jump else _asked - delta
	jump = false
	_landed = _landed + delta if is_on_floor() else 0.0
	if _landed > 0.2: _hops = 0
	if is_on_floor() and _asked > 0.0:      # one jump right after the other makes you faster
		_asked = 0.0
		velocity.y = LEAP
		_hops = mini(_hops + 1, 5)
		if state == "gesture": state = "stand"
	top *= 1.0 + 0.09 * maxi(0, _hops - 1)
	var want := wish.limit_length(1.0) * top
	if want.length() > 0.1 and state == "gesture": state = "stand"
	var flat := Vector3(velocity.x, 0, velocity.z).move_toward(want, delta * (9.0 if want.length() > 0.1 else 12.0))
	velocity = Vector3(flat.x, velocity.y - 9.8 * delta, flat.z)
	var fell := velocity.y
	if flat.length() > 0.15 and _throw < 0.0:
		rotation.y = lerp_angle(rotation.y, atan2(flat.x, flat.z), 1.0 - exp(-10.0 * delta))
	move_and_slide()
	if fell < -2.0 and is_on_floor(): Sound.play(self, "step", -10.0)
	if not is_on_floor() and absf(velocity.y) > 1.0: return _leap()
	_stride(Vector3(get_real_velocity().x, 0, get_real_velocity().z).length())

func _be_moved(delta: float) -> void:
	var to := global_position.lerp(seen_at, 1.0 - exp(-25.0 * delta))
	velocity = velocity.lerp((to - global_position) / delta, 1.0 - exp(-15.0 * delta))
	global_position = to
	rotation.y = lerp_angle(rotation.y, seen_turn, 1.0 - exp(-25.0 * delta))
	var real := Vector2(velocity.x, velocity.z).length()
	if real > 0.4 and state == "gesture": state = "stand"
	if absf(velocity.y) > 1.6: return _leap()
	_stride(real)

## In the air: the widest moment of a running step, held.
func _leap() -> void:
	play("run_neutral_01", 0.15)
	_ap.speed_scale = 0.12

func _stride(real: float) -> void:
	if state == "gesture":
		_ap.speed_scale = 1.0
		return
	_ap.speed_scale = 1.0
	if real > 2.2:
		play("run_neutral_01", 0.25)
		_ap.speed_scale = real / _speeds[_g + "run_neutral_01"]
	elif real > 0.2:
		play("walk_neutral_01", 0.25)
		_ap.speed_scale = real / _speeds[_g + "walk_neutral_01"]
	if real > 0.2:   # a foot lands twice in every round of the movement
		var foot := int(_ap.current_animation_position / _ap.current_animation_length * 2.0)
		if foot != _foot: Sound.play(self, "step", -20.0 + minf(real, 4.0) * 2.0)
		_foot = foot
	else: play("gestic_talk_neutral_01" if talking else "idle_breathe_01", 0.35)

func _use_hands(delta: float) -> void:
	_t += delta
	var at_desk: bool = state == "seated" and seat.has_meta("desk") and seat.global_position.distance_to(seat.get_meta("home")) < 0.15
	var busy := at_desk and (always_typing or Time.get_ticks_msec() / 1000.0 < typing_until)
	hands.typing = move_toward(hands.typing, 1.0 if busy else 0.0, delta * 4.0)
	hands.goal = {"L": 0.0, "R": 0.0}
	_key -= delta
	if busy and _key <= 0.0:
		_key = randf_range(0.07, 0.22)
		Sound.play(self, "key", -26.0)
	if at_desk:
		var keys: Node3D = seat.get_meta("desk")
		for s in ["L", "R"]:
			var side := -1.0 if s == "L" else 1.0
			var sway := Vector3(sin(_t * 1.7 + side) * 0.012, absf(sin(_t * 5.0 + side)) * 0.006, sin(_t * 1.1 - side) * 0.008) * hands.typing
			# wrists just in front of the keys, fingers pointing at the screen and slightly down
			var x := Vector3(-side * 0.22, -0.16, -1.0).normalized()
			var y := (Vector3.DOWN - x * Vector3.DOWN.dot(x)).normalized()
			hands.target[s] = keys.global_transform * Transform3D(Basis(x, y, x.cross(y)), Vector3(side * 0.085, 0.062, 0.105) + sway)
			hands.goal[s] = 1.0
			hands.curl[s] = 0.18
	if state == "climbing" and pose() == "perch":      # one hand after the other
		for s in ["L", "R"]:
			var side := 1.0 if s == "L" else -1.0
			hands.target[s] = global_transform * Transform3D(Basis(Vector3.UP, Vector3.BACK, Vector3.RIGHT), Vector3(side * 0.18, 1.85 + 0.22 * sin(_t * 5.0 + side * PI / 2), 0.35))
			hands.goal[s] = 1.0
			hands.curl[s] = 0.9
	elif state == "seated" and seat.has_meta("vehicle") and seat.get_meta("vehicle").seats[0] == seat:  # oars, a wheel
		var on: Dictionary = seat.get_meta("vehicle").grips
		for s in on:
			hands.target[s] = on[s].global_transform
			hands.goal[s] = 1.0
			hands.curl[s] = 0.9
	if held: _hold(delta)

func _hold(delta: float) -> void:
	var r: float = held.get_meta("grip", 0.11)
	var chest := Vector3(0, 1.08, 0.36) if state != "seated" else Vector3(0, 0.95, 0.38)
	if _flat > 0.5: chest = Vector3(0, 0.85, -0.1)
	var at := chest
	if _throw >= 0.0:   # back over the shoulder, then through
		_throw += delta / 0.42
		if remote: _throw = minf(_throw, 0.84)
		elif state in ["stand", "gesture"]: rotation.y = lerp_angle(rotation.y, atan2(_throw_dir.x, _throw_dir.z), 1.0 - exp(-18.0 * delta))
		at = chest.lerp(Vector3(-0.22, 1.72, -0.06), smoothstep(0.0, 0.5, _throw)).lerp(Vector3(-0.12, 1.62, 0.55), smoothstep(0.55, 0.9, _throw))
	for s in ["L", "R"]:
		var side := 1.0 if s == "L" else -1.0
		var y := Vector3(-side, 0.25, 0.1).normalized()       # palms face each other
		var x := (Vector3(0, 0.15, 1.0) - y * Vector3(0, 0.15, 1.0).dot(y)).normalized()
		hands.target[s] = global_transform * Transform3D(Basis(x, y, x.cross(y)), at + Vector3(side * (r + 0.025), -0.02, -0.075))
		hands.goal[s] = 1.0
		hands.curl[s] = 0.3
	if _throw >= 0.0: hands.goal["L"] = 0.0
	held.global_transform = Transform3D(held.global_basis, held.global_position.lerp(global_transform * at, 1.0 - exp(-(40.0 if _throw >= 0.0 else 16.0) * delta)))
	if _throw >= 0.85:
		_release(_throw_dir + velocity * 0.6)

func _process(delta: float) -> void:
	# face: blinking, small smile, and a mouth that moves while talking
	_blink -= delta
	var lid := 0.0
	if _blink < 0.12: lid = 1.0 - absf(_blink - 0.04) / 0.08
	if _blink < -0.04: _blink = randf_range(1.8, 5.5)
	face("AK_09_EyeBlinkLeft", lid)
	face("AK_10_EyeBlinkRight", lid)
	face("AK_44_MouthSmileLeft", 0.18)
	face("AK_45_MouthSmileRight", 0.18)
	if talking:
		var loud := maxf(0.0, sin(_t * 1.3) + 0.5)
		face("AA_VI_10_aa", loud * maxf(0.0, sin(_t * 11.0)) * 0.45)
		face("AA_VI_13_O", loud * maxf(0.0, sin(_t * 7.3 + 1.0)) * 0.35)
		face("AA_VI_01_PP", loud * maxf(0.0, sin(_t * 5.1 + 2.0)) * 0.4)

func face(n: String, v: float) -> void:
	if _shape.has(n): _mesh.set_blend_shape_value(_shape[n], clampf(v, 0.0, 1.0))
