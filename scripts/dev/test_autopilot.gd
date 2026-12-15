extends Node
## Autopilot in the Simulation: from a fresh practice run, it must clear floor 1
## and take the Uplink (room index rises) or finish, with no error/warning rejects.
##   tools/server-lock.sh godot --headless --path . -- --test=autopilot

const TIMEOUT_S := 300.0

var world: Node2D
var _ap: Node
var _t := 0.0
var _step := "boot"
var _start_index := -1
var _failures: Array[String] = []
var _room_seen := false


func _ready() -> void:
	_ap = get_parent().get_node("Autopilot")
	Game.room_changed.connect(func(_r): _room_seen = true)
	Net.request_rejected.connect(func(m, _r):
		if m.get("tier") != "normal":
			_failures.append("%s: %s" % [m.get("code"), m.get("message")]))
	Game.game_event.connect(func(ev):
		if ev.get("type") in ["requirement_met", "dungeon_complete", "death", "room_cleared"]:
			if ev.get("type") != "death" or ev.get("entityId") == Game.you().get("id"):
				print("[test_autopilot] event ", JSON.stringify(ev)))


func _process(delta: float) -> void:
	_t += delta
	if _t > TIMEOUT_S:
		_finish("timed out (%s)" % _ap._status)
		return
	if Game.snapshot.is_empty():
		return
	match _step:
		"boot":
			if Game.mode() == "practice":
				_room_seen = false
				Net.send_intent("debug", {"command": "reset"})
				_step = "resetting"
			else:
				_go()
		"resetting":
			if _room_seen:
				_go()
		"running":
			if Game.mode() == "practice":
				if _start_index < 0:
					_start_index = int(Game.room.get("roomIndex", 0))
				elif int(Game.room.get("roomIndex", 0)) > _start_index:
					_finish("")
			if not _failures.is_empty():
				_finish("")


func _go() -> void:
	_ap.mode_pref = "practice"
	_ap.set_active(true)
	_step = "running"
	print("[test_autopilot] autopilot engaged")


func _finish(err: String) -> void:
	set_process(false)
	_ap.set_active(false)
	if err != "":
		_failures.append(err)
	print("[test_autopilot] used skills: ", _ap._used.keys())
	if _failures.is_empty():
		print("[test_autopilot] PASS")
	else:
		printerr("[test_autopilot] FAIL: ", "; ".join(_failures))
	if Game.can("leave_dungeon"):
		Net.send_intent("leave_dungeon")
	await get_tree().create_timer(0.8).timeout
	Net.disconnect_from_server()
	get_tree().quit(0 if _failures.is_empty() else 1)
