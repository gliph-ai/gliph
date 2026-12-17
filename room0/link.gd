class_name Link extends Node
## The line to the Gliph app, which holds the account, the keys and the microphone (docs/plans/room0-godot.md).
## It started us, so it is at the other end of our standard input and output: one message a line, {"t","d"}.

signal heard(t: String, d: Dictionary)

const MARK := "room0> "        # what the engine prints itself goes out on the same pipe
var _thread := Thread.new()

static func wanted() -> bool:
	return OS.has_environment("ROOM0_LINK")

func _ready() -> void:
	_thread.start(_read)

func _read() -> void:
	while true:
		var line := OS.read_string_from_stdin(1 << 22)
		if line == "":                                   # the app is gone, and so are we
			_end.call_deferred()
			return
		var f = JSON.parse_string(line)
		if f is Dictionary: _hear.call_deferred(f.get("t", ""), f.get("d", {}))

func _hear(t: String, d: Dictionary) -> void:
	heard.emit(t, d)

func _end() -> void:
	get_tree().quit()

func say(t: String, d := {}) -> void:
	print(MARK + JSON.stringify({"t": t, "d": d}))

func _exit_tree() -> void:
	say("closed")
	# the app answers by closing our input, which is what the reading thread waits for
	for i in 100: if _thread.is_alive(): OS.delay_msec(20)
	if _thread.is_alive(): OS.kill(OS.get_process_id())      # it did not, and nothing else interrupts a read
	elif _thread.is_started(): _thread.wait_to_finish()
