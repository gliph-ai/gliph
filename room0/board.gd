class_name Board extends PanelContainer
## The "This week" board: lanes of stickies, the same ones as in Gliph's browser room.
## Saving: a change waits a moment, one save at a time, and a save names the version it changes. When
## someone else saved in between, the person chooses. A board that did not load cannot be edited.

const COLOUR_NAMES := ["yellow", "pink", "blue", "green", "orange", "purple"]
const COLOURS := ["f7e463", "f9a8c9", "8fd0ff", "9fe6a0", "ffb36b", "c9a8f9"]
const WAIT := 0.8

signal load_please
signal save_please(rev: int, data: Dictionary)
signal done                       # may be closed now

var edit := true                  # false for the picture on the wall
var rev := -1                     # -1: not loaded
var data := {}
var alone := false                # nobody to save it with
var _unsaved := false
var _typing := {}                # the sticky or lane whose title gets the keyboard after a redraw
var _missed := false              # a board came in while ours was not saved yet
var _dirty_at := -1.0             # when the next save is due, counted from the last change
var _saving := false
var _changed := false             # since the save under way went out
var _closing := false
var _told: Label
var _choice: VBoxContainer
var _lanes: HBoxContainer

func _ready() -> void:
	theme = Hud.look_of()
	if edit:
		set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT, Control.PRESET_MODE_MINSIZE, 60)
		add_theme_stylebox_override("panel", Hud.flat(Color(0.07, 0.085, 0.13, 0.97), 12, 18))
	else: add_theme_stylebox_override("panel", Hud.flat(Color(0.97, 0.97, 0.95), 0, 24))
	var v := VBoxContainer.new()
	add_child(v)
	if edit:
		var h := HBoxContainer.new()
		v.add_child(h)
		h.add_child(Hud.text("This week", Hud.PINK, 20))
		_told = Hud.text("Loading the board", Hud.DIM)
		_told.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_told.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		h.add_child(_told)
		h.add_child(Hud.button("×", func(): get_tree().get_first_node_in_group("hud").close(), "Close"))
		_choice = VBoxContainer.new()
		_choice.visible = false
		v.add_child(_choice)
	var sc := ScrollContainer.new()
	sc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	v.add_child(sc)
	_lanes = HBoxContainer.new()
	_lanes.add_theme_constant_override("separation", 18)
	sc.add_child(_lanes)
	_draw_lanes()

static func new_id() -> String:
	return "%x" % (randi() << 16 | randi() & 0xffff)

static func fresh() -> Dictionary:
	return {"lanes": ["To do", "In progress", "Done"].map(func(t): return {"id": new_id(), "title": t, "notes": []})}

## What came from the server. Anything that is not a board leaves it closed for editing.
func loaded(r: int, d) -> void:
	if not d is Dictionary or not d.get("lanes", []) is Array: return failed()
	if _unsaved or _saving or _choice and _choice.visible:     # ours is newer, or they are choosing
		_missed = true
		return
	for l in d.get("lanes", []): if not l is Dictionary or not l.get("notes", []) is Array: return failed()
	rev = r
	data = d.duplicate(true) if r > 0 or d.get("lanes", []) else fresh()      # edits are ours until they are saved
	_say("")
	_draw_lanes()

func failed() -> void:
	if rev < 0: _say("Could not load the board. Close it and open it again.")

func saved(r: int) -> void:
	rev = r
	_saving = false
	if _changed: return _save()
	_unsaved = false
	_say("")
	if _closing: done.emit()
	elif _missed:
		_missed = false
		load_please.emit()

func not_saved() -> void:
	_saving = false
	_changed = false
	_dirty_at = -1.0
	if _closing: return _ask("Your last change is not saved.", [["Try again", _save], ["Close anyway", func(): done.emit()]])
	_say("Not saved yet. Your next change tries again.")

func conflict(r: int, theirs: Dictionary) -> void:
	_saving = false
	_ask("Someone else changed this board while you did. Keep yours and replace theirs, or take theirs and lose your last change.", [
		["Keep mine", func():
			rev = r
			_save()],
		["Take theirs", func():
			_dirty_at = -1.0
			_changed = false
			_unsaved = false
			loaded(r, theirs)
			if _closing: done.emit()]])

func _ask(t: String, answers: Array) -> void:
	for c in _choice.get_children(): c.queue_free()
	var l := Hud.text(t, Hud.PINK)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	var row := HFlowContainer.new()
	_choice.add_child(l)
	_choice.add_child(row)
	for a in answers: row.add_child(Hud.button(a[0], func():
		_choice.visible = false
		a[1].call()))
	_choice.visible = true

func _say(t: String) -> void:
	if _told: _told.text = t if t != "" or not alone else "Nobody else sees this: you are playing on your own."

## False while something still has to be saved. It closes by itself after that.
func may_close() -> bool:
	if alone or rev < 0 or not (_unsaved or _saving or _choice.visible): return true
	_closing = true
	if not _saving and not _choice.visible: _save()
	return false

func touch() -> void:
	_unsaved = true
	if _saving: _changed = true
	_dirty_at = Time.get_ticks_msec() / 1000.0
	if not alone: _say("Saving")

func _process(_d: float) -> void:
	if edit and not alone and _dirty_at >= 0.0 and not _saving and not _choice.visible and Time.get_ticks_msec() / 1000.0 - _dirty_at > WAIT: _save()

func _save() -> void:
	_saving = true
	_changed = false
	_dirty_at = -1.0
	_say("Saving")
	save_please.emit(rev, data.duplicate(true))

func _draw_lanes() -> void:
	for c in _lanes.get_children():     # one of them may be the button that asked for this
		_lanes.remove_child(c)
		c.queue_free()
	for lane in data.get("lanes", []): _lanes.add_child(_lane(lane))
	if edit and rev >= 0:
		var b := Hud.button("+ Add lane", func():
			_typing = {"id": new_id(), "title": "New lane", "notes": []}
			data.lanes.append(_typing)
			touch()
			_draw_lanes())
		b.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
		_lanes.add_child(b)

func _lane(lane: Dictionary) -> Control:
	var v := VBoxContainer.new()
	v.custom_minimum_size.x = 300 if edit else 440
	v.add_theme_constant_override("separation", 10)
	if edit:
		var h := HBoxContainer.new()
		var t := LineEdit.new()
		t.text = str(lane.get("title", ""))
		t.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		t.text_changed.connect(func(s):
			lane.title = s
			touch())
		_take_keyboard(t, lane)
		h.add_child(t)
		if lane.get("notes", []).is_empty(): h.add_child(Hud.button("×", func():
			data.lanes.erase(lane)
			touch()
			_draw_lanes(), "Delete this lane"))
		v.add_child(h)
	else: v.add_child(Hud.text(str(lane.get("title", "")), Color(0.12, 0.14, 0.16), 46))
	for n in lane.get("notes", []): if n is Dictionary: v.add_child(_note(lane, n))
	if edit:
		v.add_child(Hud.button("+ Add a sticky", func():
			if not lane.has("notes"): lane.notes = []
			_typing = {"id": new_id(), "title": "", "body": "", "color": lane.notes.size() % COLOURS.size()}
			lane.notes.append(_typing)
			touch()
			_draw_lanes()))
		v.size_flags_vertical = Control.SIZE_EXPAND_FILL
		v.mouse_filter = Control.MOUSE_FILTER_STOP
		v.set_drag_forwarding(Callable(), func(_at, d): return d is Array and d.size() == 3 and d[0] == "sticky", func(_at, d):
			_move(d[2], d[1], lane))
	return v

func _take_keyboard(title: LineEdit, of: Dictionary) -> void:
	if _typing and is_same(_typing, of): title.ready.connect(func():
		_typing = {}
		title.grab_focus())

func _move(n: Dictionary, from: Dictionary, to: Dictionary) -> void:
	if is_same(from, to): return
	from.notes.erase(n)
	if not to.has("notes"): to.notes = []
	to.notes.append(n)
	touch()
	_typing = n
	_draw_lanes.call_deferred()

func _note(lane: Dictionary, n: Dictionary) -> Control:
	var c = n.get("color", 0)      # an index from outside: anything else is the first colour
	var colour := Color(COLOURS[int(c) if (c is float or c is int) and c >= 0 and c < COLOURS.size() else 0])
	var p := PanelContainer.new()
	p.add_theme_stylebox_override("panel", Hud.flat(colour, 4, 10 if edit else 22))
	var v := VBoxContainer.new()
	v.mouse_filter = Control.MOUSE_FILTER_PASS
	p.add_child(v)
	var dark := Color(0.12, 0.12, 0.13)
	if not edit:
		for t in [[n.get("title", ""), 36], [n.get("body", ""), 26]]:
			if str(t[0]) == "": continue
			var l := Hud.text(str(t[0]), dark, t[1])
			l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			l.custom_minimum_size.x = 390
			l.max_lines_visible = 4
			v.add_child(l)
		return p
	var t := LineEdit.new()
	t.text = str(n.get("title", ""))
	t.placeholder_text = "Title"
	t.text_changed.connect(func(s):
		n.title = s
		touch())
	_take_keyboard(t, n)
	var b := TextEdit.new()
	b.text = str(n.get("body", ""))
	b.placeholder_text = "Details"
	b.custom_minimum_size.y = 64
	b.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	b.scroll_fit_content_height = true
	b.text_changed.connect(func():
		n.body = b.text
		touch())
	for e: Control in [t, b]:
		e.add_theme_color_override("font_color", dark)
		e.add_theme_color_override("font_placeholder_color", Color(dark, 0.45))
		e.add_theme_color_override("caret_color", dark)
		e.add_theme_stylebox_override("normal", Hud.flat(Color(1, 1, 1, 0.0), 4, 4))
		e.add_theme_stylebox_override("focus", Hud.flat(Color(1, 1, 1, 0.35), 4, 4))
	var h := HBoxContainer.new()
	h.mouse_filter = Control.MOUSE_FILTER_PASS
	var grip := Hud.text("⠿ drag", Color(dark, 0.5), 13)
	grip.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grip.mouse_filter = Control.MOUSE_FILTER_PASS
	h.add_child(grip)
	var lanes: Array = data.lanes
	if lanes.size() > 1:
		var on := Hud.button("→", func(): _move(n, lane, lanes[(lanes.find(lane) + 1) % lanes.size()]), "Move to the next lane")
		for s in ["font_color", "font_focus_color", "font_hover_color"]: on.add_theme_color_override(s, dark)
		h.add_child(on)
	for i in COLOURS.size():
		var d := Button.new()
		d.custom_minimum_size = Vector2(16, 16)
		d.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		for s in ["normal", "hover", "pressed", "hover_pressed"]: d.add_theme_stylebox_override(s, Hud.flat(Color(COLOURS[i]).darkened(0.25 if n.get("color", 0) == i else 0.08), 8, 0))
		var ring := Hud.flat(Color(COLOURS[i]), 8, 0)
		ring.border_color = dark
		ring.set_border_width_all(2)
		d.add_theme_stylebox_override("focus", ring)
		for s in ["font_color", "font_pressed_color", "font_hover_color", "font_hover_pressed_color", "font_focus_color"]: d.add_theme_color_override(s, dark)
		d.tooltip_text = COLOUR_NAMES[i]
		d.accessibility_name = COLOUR_NAMES[i]
		d.toggle_mode = true
		d.button_pressed = n.get("color", 0) == i
		if d.button_pressed: d.text = "✓"
		d.add_theme_font_size_override("font_size", 11)
		d.pressed.connect(func():
			n.color = i
			_typing = n
			touch()
			_draw_lanes())
		h.add_child(d)
	var x := Hud.button("×", func():
		lane.notes.erase(n)
		_typing = lane
		touch()
		_draw_lanes(), "Delete this sticky")
	x.add_theme_color_override("font_color", dark)
	h.add_child(x)
	v.add_child(t)
	v.add_child(b)
	v.add_child(h)
	p.mouse_default_cursor_shape = Control.CURSOR_MOVE
	p.set_drag_forwarding(func(_at):
		var ghost := Hud.text(str(n.get("title", "")), dark)
		ghost.add_theme_stylebox_override("normal", Hud.flat(colour, 4, 12))
		p.set_drag_preview(ghost)
		return ["sticky", lane, n], Callable(), Callable())
	return p
