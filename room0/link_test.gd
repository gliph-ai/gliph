extends SceneTree
## The game as the Gliph app runs it, with room0/link-test.mjs as the app: `bin/room0 --test-link`.

var failed := false
var room

func _initialize() -> void:
	_run()

func wait(s: float) -> void:
	await create_timer(s).timeout

func check(ok: bool, what: String) -> void:
	print("ok    " if ok else "FAIL  ", what)
	if not ok: failed = true

func until(f: Callable, most := 5.0) -> bool:
	var t := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t < most * 1000.0:
		if f.call(): return true
		await process_frame
	return false

func said() -> String:
	return "\n".join(room.hud.log_box.get_children().map(func(l): return l.get_parsed_text()))

func _run() -> void:
	await process_frame
	room = load("res://main.tscn").instantiate()
	room.args = ["--test"]
	room.scripted = true
	root.add_child(room)
	check(await until(func(): return room.me != null and room.net.you != "", 30.0), "the app starts the game and it is in the room")
	check("before you came" in said() and "you walked in" in said(), "with the channel's last lines")
	check(room.channel == "general" and room.everyone().any(func(r): return r.name == "bram" and r.place == ""), "and who is not here")

	room.speak("hello from the office")
	check(await until(func(): return "hello from the office" in said()), "what you say comes back from the channel")
	check(room.me.saying == "hello from the office", "and hangs over your head")
	check(await until(func(): return "[#general]" in said()), "a line from outside wears the channel's name")
	room.quiet_please()
	check(await until(func(): return room.quiet), "quiet goes on")

	room.open_board()
	var b: Board = room.hud.panel
	check(await until(func(): return b.rev == 0), "the board opens, and nobody saved one yet")
	b.data.lanes[0].notes.append({"id": "n1", "title": "Plan the launch", "body": "", "color": 0})
	b.touch()
	check(await until(func(): return b.rev == 1 and not b._saving), "a sticky is saved")
	check(await until(func(): return room.boards.tasks.data.lanes[0].notes.size() == 1), "and is on the wall")
	room.link.say("test", {"do": "other_saves"})
	check(await until(func(): return b.rev == 2), "a teammate's change shows up in the open board")
	b._saving = true        # ours is on its way when theirs lands
	room.link.say("test", {"do": "other_saves"})
	await wait(0.5)
	b._saving = false
	b.data.lanes[1].notes.append({"id": "n2", "title": "Mine", "body": "", "color": 1})
	b.touch()
	check(await until(func(): return b._choice.visible), "two changes at once: the person chooses")
	room.hud.close()
	check(room.hud.panel == b, "and the board does not close over that question")
	b._choice.get_child(1).get_child(0).pressed.emit()
	check(await until(func(): return room.hud.panel == null), "keeping mine saves it and closes the board")
	room.open_board()
	b = room.hud.panel
	check(await until(func(): return b.rev == 4 and b.data.lanes[1].notes.any(func(n): return n.title == "Mine")), "and the server has it")
	var was: Dictionary = b.data.lanes[1].notes[-1]
	b._move(was, b.data.lanes[1], b.data.lanes[0])
	check(b.data.lanes[0].notes[-1] == was and not was in b.data.lanes[1].notes, "a sticky moves to another lane")
	await wait(0.2)
	check(room.get_viewport().gui_get_focus_owner() is LineEdit, "and keeps the keyboard")
	b._move(was, b.data.lanes[0], b.data.lanes[1])
	check(await until(func(): return not b._unsaved), "and that is saved")
	var none := Board.new()
	room.add_child(none)
	none.loaded(5, {"lanes": []})
	check(none.data.lanes.is_empty(), "a board without lanes stays without")
	none.free()
	room.link.say("test", {"do": "server_fails"})
	await wait(0.2)
	b.data.lanes[0].title = "Later"
	b.touch()
	await wait(1.5)
	check(b._unsaved and not b._choice.visible, "a save that fails says so")
	check(room.boards.tasks.data != b.data, "and the wall keeps what the server has")
	check(room.everyone()[0].name not in ["", "you"], "the team list has our own name")
	room.hud.close()
	check(await until(func(): return b._choice.visible) and room.hud.panel == b, "and closing keeps the board open")
	room.hud.team()
	check(room.hud.panel == b, "whatever else is asked for")
	room.link.say("test", {"do": "server_works"})
	await wait(0.2)
	b._choice.get_child(1).get_child(0).pressed.emit()
	check(await until(func(): return room.hud.panel == null), "and trying again closes it")

	check(await until(func(): return room.notes.size() == 1), "the voice note on the wall is there")
	room.record()
	check(await until(func(): return "microphone" in room._said), "without a microphone it says so")
	room.toggle_voice()
	check("work" in room._said, "no live voice where people work")
	room.ask_in({"id": "", "name": "bram"})
	room.link.say("test", {"do": "restart"})
	check(await until(func(): return room.net.you == "", 10.0), "the server restarts")
	check(await until(func(): return room.net.you != "", 20.0), "and a new ticket lets us in again")
	print("ok    all of it" if not failed else "FAIL  something")
	quit(1 if failed else 0)
