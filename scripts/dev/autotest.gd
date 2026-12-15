extends Node
## Scripted run of the core loop in the Simulation (practice; nothing counts),
## driven through World's real click/stop paths so it tests what players use.
##   godot --path . -- --autotest            (add --shot=/path.png for a picture)
## Exits 0 on success, 1 on failure/timeout. Then check `tools/api.sh problems`.

const TIMEOUT_S := 90.0

var world: Node2D
var _step := "wait_hub"
var _t := 0.0
var _total := 0.0
var _target_id := ""
var _goal := Vector2.ZERO
var _failures: Array[String] = []
var _room_seen := false


func _ready() -> void:
	Game.game_event.connect(_on_event)
	Game.room_changed.connect(func(_r): _room_seen = true)
	# "normal" rejects are honest races (target died mid-flight); only errors/warnings fail.
	Net.request_rejected.connect(func(m, _r):
		if m.get("tier") != "normal":
			_failures.append("reject %s: %s" % [m.get("code"), m.get("message")]))


func _log(s: String) -> void:
	print("[autotest] ", s)


func _go(step: String) -> void:
	_log("-> " + step)
	_step = step
	_t = 0.0


func _process(delta: float) -> void:
	_t += delta
	_total += delta
	if _total > TIMEOUT_S:
		_finish("timed out in step " + _step)
		return
	if Game.snapshot.is_empty():
		return
	var you := Game.you()
	if you.get("state") == "dead" and _step in ["wait_hub", "settle"]:
		if Game.can("respawn") and _t > 0.5:
			_log("starting crashed; rebooting")
			Net.send_intent("respawn")
			_t = 0.0
		return
	match _step:
		"wait_hub":
			if Game.mode() == "practice":
				# Leftover run: throw it away so we start clean and alone.
				_room_seen = false
				Net.send_intent("debug", {"command": "reset"})
				_go("resetting")
			elif Game.can("enter_dungeon"):
				Net.send_intent("enter_dungeon", {"mode": "practice", "restart": true})
				_go("entering")
		"resetting":
			if _room_seen:
				_go("settle")
		"entering":
			if Game.mode() == "practice":
				_go("settle")
		"settle":
			if _t > 1.0:
				# Walk: pick a seen floor point ~3 tiles away.
				var here := Look.entity_pos(you)
				for dir in [Vector2.RIGHT, Vector2.DOWN, Vector2.LEFT, Vector2.UP]:
					var p: Vector2 = here + dir * 3.0
					if Game.is_walkable_point(p):
						_goal = p
						break
				if _goal == Vector2.ZERO:
					_finish("no walkable point near spawn")
					return
				world.click(_goal)
				_go("walking")
		"walking":
			if _t > 0.3 and you.get("state") == "idle":
				var d := Look.entity_pos(you).distance_to(_goal)
				_log("arrived %.2f tiles from goal" % d)
				if d > 0.6:
					_failures.append("walk ended %.2f from goal" % d)
				# Stop mid-walk: head back toward spawn, then stop.
				var back: Vector2 = Vector2(float(Game.room["entrance"]["x"]), float(Game.room["entrance"]["y"]))
				world.click(back)
				_go("stopping")
		"stopping":
			if _t > 0.25 and you.get("state") == "moving":
				world.stop()
				_go("stopped")
			elif _t > 2.0:
				_failures.append("never saw moving state for stop test")
				_go("spawn")
		"stopped":
			if _t > 0.4:
				if you.get("state") != "idle" or not you.get("path", []).is_empty():
					_failures.append("still moving after stop")
				_go("spawn")
		"spawn":
			Net.send_intent("debug", {"command": "spawn_monster"})
			_go("find_monster")
		"find_monster":
			for e in Game.entities():
				if e.get("kind") == "monster" and "attack" in e.get("actions", []):
					_target_id = String(e["id"])
					world.click(Look.entity_pos(e))
					_go("fighting")
					return
			if _t > 3.0:
				_finish("spawned monster never offered attack")
		"fighting":
			var m := Game.entity(_target_id)
			if m.is_empty():
				_go("loot")
			elif you.get("state") == "idle" and _t > 1.0 and "attack" in m.get("actions", []):
				world.click(Look.entity_pos(m))  # re-engage if the swing chain ended
				_t = 0.0
			if you.get("state") == "dead":
				_finish("died fighting")
		"loot":
			if _t > 0.8:
				for e in Game.entities():
					if e.get("kind") == "item" and "pick_up" in e.get("actions", []):
						world.click(Look.entity_pos(e))
						_log("picking up " + String(e.get("name")))
						break
				_go("linger")
		"linger":
			if _t > 3.0:
				if "--shot=" in " ".join(OS.get_cmdline_user_args()):
					_go("wait_shot")
				else:
					_go("leave")
		"wait_shot":
			if _t > 2.0:
				for arg in OS.get_cmdline_user_args():
					if arg.begins_with("--shot="):
						get_viewport().get_texture().get_image().save_png(arg.trim_prefix("--shot="))
						_log("screenshot saved")
				_go("leave")
		"leave":
			if Game.can("leave_dungeon"):
				Net.send_intent("leave_dungeon")
			_go("back_home")
		"back_home":
			if Game.mode() == "hub":
				_finish("")


func _on_event(ev: Dictionary) -> void:
	if ev.get("type") == "death" and ev.get("entityId") == _target_id:
		_log("monster down")
	if ev.get("type") == "action_interrupted":
		_log("interrupted: %s" % JSON.stringify(ev))


func _finish(err: String) -> void:
	set_process(false)
	if err != "":
		_failures.append(err)
	if _failures.is_empty():
		print("[autotest] PASS")
	else:
		printerr("[autotest] FAIL: ", "; ".join(_failures))
	Net.disconnect_from_server()
	await get_tree().create_timer(0.3).timeout
	get_tree().quit(0 if _failures.is_empty() else 1)
