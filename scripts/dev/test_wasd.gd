extends Node
## Keyboard walking in the Simulation: hold D, expect +x movement; release, expect a stop.
##   tools/server-lock.sh godot --headless --path . -- --test=wasd
var world: Node2D
var _t := 0.0
var _step := "boot"
var _x0 := 0.0
var _room_seen := false
var _fail: Array[String] = []

func _ready() -> void:
	Game.room_changed.connect(func(_r): _room_seen = true)
	Net.request_rejected.connect(func(m, _r):
		if m.get("tier") != "normal" and m.get("code") != "no_path":
			_fail.append("%s: %s" % [m.get("code"), m.get("message")]))

func _key(k: Key, down: bool) -> void:
	var e := InputEventKey.new()
	e.physical_keycode = k
	e.keycode = k
	e.pressed = down
	Input.parse_input_event(e)

func _process(delta: float) -> void:
	_t += delta
	if _t > 40.0:
		_finish("timed out in " + _step)
		return
	if Game.snapshot.is_empty():
		return
	match _step:
		"boot":
			if Game.mode() == "practice":
				_room_seen = false
				Net.send_intent("debug", {"command": "reset"})
			elif Game.can("enter_dungeon"):
				Net.send_intent("enter_dungeon", {"mode": "practice", "restart": true})
			else:
				return
			_step = "wait"; _t = 0.0
		"wait":
			if _room_seen and Game.mode() == "practice" and _t > 1.0:
				_x0 = float(Game.you().get("x", 0))
				_key(KEY_D, true)
				_step = "walk"; _t = 0.0
		"walk":
			if _t > 1.2:
				var dx := float(Game.you().get("x", 0)) - _x0
				print("[test_wasd] moved %.2f tiles east" % dx)
				if dx < 2.0:
					_fail.append("D moved only %.2f tiles" % dx)
				_key(KEY_D, false)
				_step = "release"; _t = 0.0
		"release":
			if _t > 0.8:
				if Game.you().get("state") != "idle":
					_fail.append("not idle after release: " + str(Game.you().get("state")))
				_finish("")

func _finish(err: String) -> void:
	set_process(false)
	if err != "":
		_fail.append(err)
	print("[test_wasd] PASS" if _fail.is_empty() else "[test_wasd] FAIL " + "; ".join(_fail))
	if Game.can("leave_dungeon"):
		Net.send_intent("leave_dungeon")
	await get_tree().create_timer(0.6).timeout
	Net.disconnect_from_server()
	get_tree().quit(0 if _fail.is_empty() else 1)
