class_name Hud extends CanvasLayer
## Everything flat: what is said, who is here, the hint, voice notes, and the open board.
## While one of these has the mouse, `busy()` is true and the player stands still.

const INK := Color(0.05, 0.065, 0.1, 0.82)
const LINE := Color(1, 1, 1, 0.1)
const TEXT := Color(0.9, 0.92, 0.95)
const DIM := Color(0.6, 0.65, 0.72)
const PINK := Color("ef6a90")
const BLUE := Color("39c6ff")
const GREEN := Color("7bd88f")
const HELP := [["WASD", "walk, Shift to run, Space to jump"], ["Mouse", "look around, click to throw"], ["E", "use what is in front of you"], ["Q", "drop what you hold"], ["T", "talk in the channel"],
	["1 to 6", "wave, dance, heart, laugh, thumbs up, cheer"], ["V", "join or leave the voice, X mutes you"], ["R", "leave a voice note, L plays them"],
	["P", "the team: walk over, or ask someone in"], ["C", "change who you are"], ["M", "sound off and on"], ["Esc", "back, stand up, free the mouse"]]

var room                          # main.gd
var hint: Label
var dot: Label                    # where a throw is aimed
var top: RichTextLabel
var log_box: VBoxContainer
var input: LineEdit
var where: Button
var panel: Control                # the team, the notes, the help or a board, one at a time
var panel_name := ""
var _bubbles := {}                # Person -> Control
var _shown := {}                  # ids of the lines we had
var _came_in := false             # the lines from before we came are shown
var _again := 0.0
static var _theme: Theme

static func look_of() -> Theme:
	if _theme: return _theme
	_theme = Theme.new()
	var mono := SystemFont.new()
	mono.font_names = ["JetBrains Mono", "SF Mono", "Menlo", "Cascadia Mono", "Consolas", "DejaVu Sans Mono", "monospace"]
	_theme.default_font = mono
	_theme.default_font_size = 16
	for c in ["Label", "Button", "LineEdit", "TextEdit"]: _theme.set_color("font_color", c, TEXT)
	_theme.set_color("default_color", "RichTextLabel", TEXT)
	_theme.set_stylebox("panel", "PanelContainer", flat(INK, 10, 14))
	_theme.set_stylebox("normal", "Button", flat(Color(1, 1, 1, 0.07), 6, 8))
	_theme.set_stylebox("hover", "Button", flat(Color(1, 1, 1, 0.16), 6, 8))
	_theme.set_stylebox("pressed", "Button", flat(Color(1, 1, 1, 0.22), 6, 8))
	_theme.set_stylebox("focus", "Button", flat(Color(0.22, 0.78, 1, 0.25), 6, 8))
	for c in ["LineEdit", "TextEdit"]:
		_theme.set_stylebox("normal", c, flat(Color(0, 0, 0, 0.35), 6, 8))
		_theme.set_stylebox("focus", c, flat(Color(0.22, 0.78, 1, 0.12), 6, 8))
	return _theme

static func flat(c: Color, r: int, pad: int) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = c
	s.set_corner_radius_all(r)
	s.set_content_margin_all(pad)
	return s

static func text(t: String, c := TEXT, size := 16) -> Label:
	var l := Label.new()
	l.text = t
	l.add_theme_color_override("font_color", c)
	l.add_theme_font_size_override("font_size", size)
	return l

## `says`: what it does, for a button that is only a sign.
static func button(t: String, f: Callable, says := "") -> Button:
	var b := Button.new()
	b.text = t
	b.accessibility_name = says
	b.tooltip_text = says
	b.pressed.connect(f)
	return b

func _ready() -> void:
	add_to_group("hud")
	var root := Control.new()
	root.theme = look_of()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.name = "Root"
	add_child(root)
	hint = _outlined(text("", TEXT, 20))
	hint.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM)
	hint.grow_horizontal = Control.GROW_DIRECTION_BOTH
	hint.position.y -= 60
	root.add_child(hint)
	dot = _outlined(text("•", Color.WHITE, 28))
	dot.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	dot.grow_horizontal = Control.GROW_DIRECTION_BOTH
	dot.grow_vertical = Control.GROW_DIRECTION_BOTH
	root.add_child(dot)
	top = RichTextLabel.new()
	top.bbcode_enabled = true
	top.fit_content = true
	top.autowrap_mode = TextServer.AUTOWRAP_OFF
	top.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top.position = Vector2(24, 20)
	top.add_theme_constant_override("outline_size", 4)
	top.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.5))
	root.add_child(top)
	var low := VBoxContainer.new()
	low.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT)
	low.grow_vertical = Control.GROW_DIRECTION_BEGIN
	low.offset_left = 24
	low.offset_right = 620
	low.offset_bottom = -24
	low.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(low)
	log_box = VBoxContainer.new()
	log_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	low.add_child(log_box)
	var bar := HBoxContainer.new()
	low.add_child(bar)
	input = LineEdit.new()
	input.max_length = 200
	input.placeholder_text = "Say something"
	input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	input.visible = false
	input.text_submitted.connect(_said)
	bar.add_child(input)
	where = button("", func(): room.quiet_please())
	where.visible = false
	bar.add_child(where)

func _outlined(l: Label) -> Label:
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.add_theme_constant_override("outline_size", 8)
	l.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.55))
	return l

func busy() -> bool:
	return input.visible or panel != null

# ---------------------------------------------------------------- talking

func talk() -> void:
	if not close(): return
	input.visible = true
	where.visible = room.link != null
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	input.grab_focus()
	for l in log_box.get_children(): l.modulate.a = 1.0

func hush() -> void:
	input.visible = false
	where.visible = false
	input.text = ""
	input.release_focus()
	_back()

func _back() -> void:
	if not busy(): Input.mouse_mode = Input.MOUSE_MODE_CAPTURED

func _said(t: String) -> void:
	hush()
	t = t.strip_edges()
	if t != "": room.speak(t)

func line(who: String, t: String, mark := "", old := false) -> void:
	var l := RichTextLabel.new()
	l.fit_content = true
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.add_theme_constant_override("outline_size", 4)
	l.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.6))
	if mark != "":
		l.push_color(DIM)
		l.add_text("[%s] " % mark)
		l.pop()
	if who != "":
		l.push_color(BLUE)
		l.add_text(who + "  ")
		l.pop()
	l.push_color(DIM if old or who == "" else TEXT)
	l.add_text(t)
	log_box.add_child(l)
	if log_box.get_child_count() > 8: log_box.get_child(0).free()
	l.set_meta("fade", Time.get_ticks_msec() + 15000)

## The channel's last lines. Those we had already are skipped.
func lines(list: Array) -> void:
	var first := not _came_in
	_came_in = true
	for r in list:
		if _shown.has(r.id): continue
		_shown[r.id] = true
		if not first and not r.mine and r.place == room.here: room.heard_here(r.who, r.text)
		line(r.who, r.text, "#" + room.channel if r.place == "" else PLACE(r.place) if r.place != room.here else "", first)
	if first: line("", "you walked in")

func PLACE(p: String) -> String:
	return room.PLACES.get(p, p).trim_prefix("the ")

# ---------------------------------------------------------------- the one open panel

## Opens `n`, or closes it when it was open. Returns the box to fill, or null.
func open(n: String, title: String, wide := 420.0) -> VBoxContainer:
	var was := panel_name
	if not close() or was == n: return null
	panel_name = n
	var p := PanelContainer.new()
	p.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	p.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	p.offset_right = -24
	p.offset_top = 20
	p.custom_minimum_size.x = wide
	var v := VBoxContainer.new()
	p.add_child(v)
	var h := HBoxContainer.new()
	var l := text(title, PINK, 18)
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	h.add_child(l)
	h.add_child(button("×", close, "Close"))
	v.add_child(h)
	get_node("Root").add_child(p)
	panel = p
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	return v

func show_panel(n: String, c: Control) -> void:
	if not close(): return c.queue_free()
	panel_name = n
	panel = c
	get_node("Root").add_child(c)
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE

## False when it stays: a board that still has to be saved.
func close() -> bool:
	if panel == null: return true
	if panel is Board and not panel.may_close(): return false
	shut()
	return true

func shut() -> void:
	panel.queue_free()
	panel = null
	panel_name = ""
	_back()

func help() -> void:
	var v := open("help", "Keys")
	if not v: return
	for k in HELP:
		var h := HBoxContainer.new()
		var a := text(k[0], BLUE)
		a.custom_minimum_size.x = 80
		h.add_child(a)
		h.add_child(text(k[1]))
		v.add_child(h)

## Who is in the channel: here, in another place, or not in the room at all.
func team(keep := false) -> void:
	if room.me == null: return
	var was := _take_down("team") if keep else []
	if keep and not was: return
	var v := open("team", "Team")
	if not v: return
	var rows: Array = room.everyone()
	v.add_child(text("%d in the room" % rows.filter(func(r): return r.place != "").size(), DIM, 14))
	var list := _list(v, rows.size())
	for r in rows:
		var away: bool = r.place == ""
		var b := button("", func(): room.ask_in(r) if away else room.visit(r))
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.text = "%s %s   %s" % ["○" if away else "◐" if r.away else "●", r.name + (" (you)" if r.me and room.link else ""), "not here" if away else ("away, " if r.away else "") + room.PLACES.get(r.place, r.place)]
		b.add_theme_color_override("font_color", DIM if away else TEXT)
		b.disabled = r.me or (away and room.link == null)
		b.tooltip_text = "" if r.me else "Ask %s in" % r.name if away else "Walk over to %s" % r.name
		list.add_child(b)
	if room.link: v.add_child(button("Ask the whole channel in", func(): room.ask_in({})))
	_put_back(was)

## Rows that scroll when there are many.
func _list(v: VBoxContainer, rows: int) -> VBoxContainer:
	var sc := ScrollContainer.new()
	sc.name = "Scroll"
	sc.follow_focus = true
	sc.custom_minimum_size.y = minf(520.0, rows * 42.0)
	var list := VBoxContainer.new()
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sc.add_child(list)
	v.add_child(sc)
	return list

## A panel made again because something changed: the keyboard and the scrolling stay where they were.
## Empty when it is not the one that is open.
func _take_down(n: String) -> Array:
	if panel_name != n: return []
	var was := [panel.find_children("", "Button", true, false).find(get_viewport().gui_get_focus_owner()), panel.find_child("Scroll", true, false).scroll_vertical]
	panel.free()
	panel = null
	panel_name = ""
	return was

func _put_back(was: Array) -> void:
	if not was: return
	var b := panel.find_children("", "Button", true, false)
	if was[0] >= 0: b[mini(was[0], b.size() - 1)].grab_focus()
	panel.find_child("Scroll", true, false).set_deferred("scroll_vertical", was[1])

## The voice notes left in this place.
func notes(keep := false) -> void:
	var was := _take_down("notes") if keep else []
	if keep and not was: return
	var v := open("notes", "Voice notes in " + room.PLACES[room.here])
	if not v: return
	if room.notes.is_empty(): v.add_child(text("Nobody left one here. Press R to leave yours.", DIM, 14))
	var list := _list(v, room.notes.size())
	for n in room.notes:
		var h := HBoxContainer.new()
		var on: bool = room.playing == n.id
		h.add_child(button("■" if on else "▶", func(): room.link.say("note_play", {"id": "" if on else n.id}), "Stop" if on else "Play"))
		var l := text("%s   %s, %s" % ["you" if n.mine else n.who, _long(n.ms), n.age], TEXT if n.mine or n.played else PINK)
		l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		h.add_child(l)
		if n.mine: h.add_child(button("delete", func(): room.link.say("note_delete", {"id": n.id})))
		list.add_child(h)
	_put_back(was)

static func _long(ms: float) -> String:
	var s := maxi(1, roundi(ms / 1000.0))
	return "%ds" % s if s < 60 else "%dm %ds" % [s / 60, s % 60]

## A question with answers: [[what the button says, what it does], ...]
func ask(title: String, t: String, answers: Array) -> void:
	var v := open("ask", title)
	if not v: return
	var l := text(t)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.custom_minimum_size.x = 390
	v.add_child(l)
	for a in answers: v.add_child(button(a[0], func():
		close()
		a[1].call()))

# ---------------------------------------------------------------- every frame

func _process(_d: float) -> void:
	var now := Time.get_ticks_msec()
	if not input.visible:
		for l in log_box.get_children(): l.modulate.a = clampf((l.get_meta("fade") - now) / 1500.0, 0.0, 1.0)
	else: where.text = "quiet" if room.quiet else "#%s hears it" % room.channel
	_status()
	var cam := get_viewport().get_camera_3d()
	for p in _bubbles.keys():
		if not is_instance_valid(p) or p not in room.people:
			_bubbles[p].queue_free()
			_bubbles.erase(p)
	if cam == null: return
	for p: Person in room.people: _bubble(p, cam)

func _status() -> void:
	if room.me == null: return
	var t := "[color=#%s]%s[/color]" % [PINK.to_html(false), room.PLACES[room.here].trim_prefix("the ")]
	if room.channel != "": t += "  [color=#%s]#%s[/color]" % [DIM.to_html(false), room.channel.replace("[", "[lb]")]
	if room.voice.active: t += "  [color=#%s]voice %d%s[/color]" % [GREEN.to_html(false), int(room.voice.connected) + 1, ", muted" if room.voice.muted else ""]
	if room.quiet: t += "  quiet"
	if room.recording >= 0.0: t += "  [color=#%s]● %ds, R sends it, Esc does not[/color]" % [PINK.to_html(false), int(room.recording)]
	var new: int = room.notes.filter(func(n): return not n.played and not n.mine).size()
	if new > 0: t += "  [color=#%s]%d new voice note%s, L[/color]" % [PINK.to_html(false), new, "" if new == 1 else "s"]
	if AudioServer.is_bus_mute(0): t += "  sound off"
	if top.text != t: top.text = t

## What someone says, over their head.
func _bubble(p: Person, cam: Camera3D) -> void:
	if p.said_until < Time.get_ticks_msec() / 1000.0: p.saying = ""
	var t := "..." if p.writing and p != room.me else p.saying
	var head := p.head() + Vector3.UP * (0.42 if p.label != "" else 0.3)
	var b: PanelContainer = _bubbles.get(p)
	if t == "" or cam.is_position_behind(head) or cam.global_position.distance_to(head) > 30.0:
		if b: b.visible = false
		return
	if b == null:
		b = PanelContainer.new()
		b.add_theme_stylebox_override("panel", flat(Color(0.97, 0.97, 0.95, 0.94), 12, 10))
		b.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var l := text("", Color(0.1, 0.11, 0.14))
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		b.add_child(l)
		get_node("Root").add_child(b)
		get_node("Root").move_child(b, 0)
		_bubbles[p] = b
	var l: Label = b.get_child(0)
	if l.text != t:
		l.text = t
		l.custom_minimum_size.x = minf(280.0, l.get_theme_font("font").get_string_size(t, HORIZONTAL_ALIGNMENT_LEFT, -1, 16).x + 4.0)
	b.reset_size()      # the label only knows its height a frame after its text
	b.visible = true
	b.position = cam.unproject_position(head) - Vector2(b.size.x / 2.0, b.size.y)
