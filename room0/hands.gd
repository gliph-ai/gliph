class_name Hands extends SkeletonModifier3D
## Puts the hands where the game wants them, on top of whatever the body is playing.
## Targets are in world space; x of a target points along the fingers, y out of the palm.

var target := {"L": Transform3D(), "R": Transform3D()}
var weight := {"L": 0.0, "R": 0.0}
var goal := {"L": 0.0, "R": 0.0}
var curl := {"L": 0.0, "R": 0.0}      # how far the fingers close, radians
var miss := {"L": INF, "R": INF}      # how far each hand ended up from its target
var bend := 0.0                        # how far the upper body comes up when lying down, radians
var typing := 0.0                      # 0..1, fingers tapping
var look := Vector3.INF                # world point the head turns to
var _look_w := 0.0
var _look_dir := Vector3.BACK
var _t := randf() * 10.0

func _process_modification_with_delta(delta: float) -> void:
	var sk := get_skeleton()
	_t += delta
	if bend > 0.0:
		for n in ["Spine", "Spine1", "Spine2"]:
			var i := sk.find_bone("Bip01 " + n)
			if i < 0: continue
			var g := sk.get_bone_global_pose(i)
			sk.set_bone_global_pose(i, Transform3D(Basis(Vector3.RIGHT, bend / 2.0) * g.basis, g.origin))
	_turn_head(sk, delta)
	for s in ["L", "R"]:
		weight[s] = move_toward(weight[s], goal[s], delta * 5.0)
		if weight[s] > 0.001:
			_reach(sk, s, sk.global_transform.affine_inverse() * target[s], smoothstep(0.0, 1.0, weight[s]))
			_fingers(sk, s, weight[s])

func _turn_head(sk: Skeleton3D, delta: float) -> void:
	_look_w = move_toward(_look_w, 0.0 if look == Vector3.INF else 1.0, delta * 2.0)
	if _look_w <= 0.0: return
	var head := sk.find_bone("Bip01 Head")
	var g := sk.get_bone_global_pose(head)
	if look != Vector3.INF:
		var d := (sk.global_transform.affine_inverse() * look - g.origin).normalized()
		_look_dir = _look_dir.slerp(d, clampf(delta * 5.0, 0.0, 1.0)).normalized()
	var front := g.basis.y.normalized()
	var axis := front.cross(_look_dir)
	if axis.length() < 0.001: return
	var angle := clampf(front.angle_to(_look_dir), 0.0, 0.9) * _look_w
	# the neck takes part of the turn, so the head does not swivel on its own
	var neck := sk.find_bone("Bip01 Neck")
	var n := sk.get_bone_global_pose(neck)
	sk.set_bone_global_pose(neck, Transform3D(Basis(axis.normalized(), angle * 0.4) * n.basis, n.origin))
	g = sk.get_bone_global_pose(head)
	sk.set_bone_global_pose(head, Transform3D(Basis(axis.normalized(), angle * 0.5) * g.basis, g.origin))

func _reach(sk: Skeleton3D, s: String, t: Transform3D, w: float) -> void:
	var ia := sk.find_bone("Bip01 %s UpperArm" % s)
	var ib := sk.find_bone("Bip01 %s Forearm" % s)
	var ic := sk.find_bone("Bip01 %s Hand" % s)
	var a := sk.get_bone_global_pose(ia)
	var b := sk.get_bone_global_pose(ib)
	var c := sk.get_bone_global_pose(ic)
	var l1 := a.origin.distance_to(b.origin)
	var l2 := b.origin.distance_to(c.origin)
	var want := c.origin.lerp(t.origin, w)
	var to := want - a.origin
	var d := clampf(to.length(), absf(l1 - l2) + 0.01, l1 + l2 - 0.005)
	var dir := to.normalized()
	# elbows hang down, a little out and back
	var pole := Vector3(0.45 if s == "L" else -0.45, -1.0, -0.35)
	pole = (pole - dir * pole.dot(dir)).normalized()
	var cos_a := (l1 * l1 + d * d - l2 * l2) / (2.0 * l1 * d)
	var elbow_ik := a.origin + dir * l1 * cos_a + pole * l1 * sqrt(maxf(0.0, 1.0 - cos_a * cos_a))
	var elbow := b.origin.lerp(elbow_ik, w)
	a.basis = _aim(a.basis, b.origin - a.origin, elbow - a.origin)
	sk.set_bone_global_pose(ia, a)
	b = sk.get_bone_global_pose(ib)
	c = sk.get_bone_global_pose(ic)
	b.basis = _aim(b.basis, c.origin - b.origin, a.origin + dir * d - b.origin if w > 0.99 else want - b.origin)
	sk.set_bone_global_pose(ib, b)
	var h := sk.get_bone_global_pose(ic)
	h.basis = Basis(h.basis.get_rotation_quaternion().slerp(t.basis.get_rotation_quaternion(), w))
	sk.set_bone_global_pose(ic, h)
	miss[s] = h.origin.distance_to(t.origin)

func _aim(basis: Basis, from: Vector3, to: Vector3) -> Basis:
	return Basis(Quaternion(from.normalized(), to.normalized())) * basis

func _fingers(sk: Skeleton3D, s: String, w: float) -> void:
	for f in 5:
		for j in ["", "1", "2"]:
			var i := sk.find_bone("Bip01 %s Finger%d%s" % [s, f, j])
			if i < 0: continue
			var bend: float = curl[s] * (0.35 if f == 0 else 1.0)
			if typing > 0.0 and f > 0 and j == "":
				var beat := sin(_t * (9.0 + f * 1.7) + f * 2.1 + (3.0 if s == "R" else 0.0))
				bend += maxf(0.0, beat) * 0.35 * typing
			var q := sk.get_bone_rest(i).basis.get_rotation_quaternion() * Quaternion(Vector3.BACK, bend)
			sk.set_bone_pose_rotation(i, sk.get_bone_pose_rotation(i).slerp(q, w))
