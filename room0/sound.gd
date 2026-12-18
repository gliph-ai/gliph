class_name Sound
## Short sounds made from noise, so there is nothing to download.
# ponytail: good enough to feel contact. Swap for recordings when the room gets its real sound.

static var _made := {}

static func play(at: Node3D, n: String, db := 0.0) -> void:
	if at.get_tree() == null: return
	var p := AudioStreamPlayer3D.new()
	p.stream = _make(n)
	p.volume_db = db
	p.pitch_scale = randf_range(0.9, 1.1)
	p.unit_size = 4.0
	p.position.y = 0.1
	at.add_child(p)
	p.finished.connect(p.queue_free)
	p.play()

## A sound that goes on: "sea", "fire", "wind", "hum", "trickle" or "motor". `size` is how far it carries.
static func loop(at: Node3D, n: String, db: float, size: float) -> AudioStreamPlayer3D:
	var p := AudioStreamPlayer3D.new()
	p.stream = _going_on(n)
	p.volume_db = db
	p.unit_size = size
	p.autoplay = true
	at.add_child(p)
	return p

static func _going_on(n: String) -> AudioStreamWAV:
	if _made.has(n): return _made[n]
	var rate := 22050
	var long := rate * 12
	var lap := rate                     # the end runs over into the beginning, so the seam is not heard
	var raw := PackedFloat32Array()
	raw.resize(long + lap)
	var low := 0.0
	var mid := 0.0
	var pop := 0.0
	for i in long + lap:
		var t := float(i) / rate
		var r := randf_range(-1.0, 1.0)
		low = lerpf(low, r, 0.02)
		mid = lerpf(mid, r, 0.22)
		match n:
			"sea":                      # a wave every six seconds, and its hiss a little later
				var wave := pow(0.5 + 0.5 * sin(TAU * t / 6.0), 2.0)
				var hiss := pow(0.5 + 0.5 * sin(TAU * t / 6.0 - 1.1), 4.0)
				raw[i] = low * (0.9 + 2.2 * wave) + mid * (0.05 + 0.4 * hiss)
			"fire":
				if randf() < 0.0005: pop = randf_range(0.2, 1.0)
				pop *= 0.985
				raw[i] = low * 1.1 + r * pop * 0.5
			"hum": raw[i] = (sin(TAU * 50.0 * t) * 0.5 + sin(TAU * 100.0 * t) * 0.25 + sin(TAU * 150.5 * t) * 0.1) * 0.5 + low * 0.5
			"trickle":                  # a thin stream on steel: hiss, and drops that ring
				if randf() < 0.004: pop = randf_range(0.3, 1.0)
				pop *= 0.97
				raw[i] = (r - mid) * 0.35 + sin(TAU * (900.0 + 500.0 * pop) * t) * pop * 0.25
			"motor":
				var turn := fmod(t * 36.0, 1.0)      # one cylinder, then the next
				raw[i] = exp(-turn * 5.0) * sin(TAU * turn * 3.0) * 0.8 + mid * exp(-turn * 3.0) * 0.5
			_: raw[i] = low * (0.9 + 0.6 * sin(TAU * t / 4.0)) + mid * 0.05
	var data := PackedByteArray()
	data.resize(long * 2)
	for i in long:
		var f := minf(1.0, float(i) / lap)
		var v := raw[i] * sqrt(f) + (raw[long + i] * sqrt(1.0 - f) if i < lap else 0.0)
		data.encode_s16(i * 2, int(clampf(v, -1.0, 1.0) * 30000.0))
	var w := AudioStreamWAV.new()
	w.format = AudioStreamWAV.FORMAT_16_BITS
	w.mix_rate = rate
	w.data = data
	w.loop_mode = AudioStreamWAV.LOOP_FORWARD
	w.loop_end = long
	_made[n] = w
	return w

static func _make(n: String) -> AudioStreamWAV:
	if _made.has(n): return _made[n]
	# length in seconds, body tone in Hz, how much noise, how dull the noise is
	var v: Array = {"step": [0.11, 85.0, 0.5, 0.12], "door": [0.4, 62.0, 0.75, 0.05], "key": [0.035, 1900.0, 0.8, 0.6], "bounce": [0.16, 130.0, 0.3, 0.2], "splash": [0.45, 200.0, 1.0, 0.35]}[n]
	var rate := 44100
	var data := PackedByteArray()
	data.resize(int(v[0] * rate) * 2)
	var low := 0.0
	for i in int(v[0] * rate):
		var t := float(i) / rate
		low = lerpf(low, randf_range(-1.0, 1.0), v[3])
		var fade: float = exp(-t / v[0] * 6.0) * minf(1.0, t * 2000.0)
		data.encode_s16(i * 2, int(clampf((sin(TAU * v[1] * t) * (1.0 - v[2]) + low * v[2] * 2.0) * fade, -1.0, 1.0) * 30000.0))
	var w := AudioStreamWAV.new()
	w.format = AudioStreamWAV.FORMAT_16_BITS
	w.mix_rate = rate
	w.data = data
	_made[n] = w
	return w
