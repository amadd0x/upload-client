extends Node
## The K-14/K-12 hunt, run in the Simulation (nothing counts there, so this only
## proves the mechanics): the autopilot must let a Corruption hurt us, drink a
## Restore at <= 40% Integrity, then tank until a Crash and reboot.
##   tools/server-lock.sh godot --headless --path . -- --test=hunt

const TIMEOUT_S := 150.0

var world: Node2D
var _ap: Node
var _t := 0.0
var _step := "boot"
var _room_seen := false
var _healed_low := false
var _crashed := false
var _rebooted := false
var _failures: Array[String] = []


func _ready() -> void:
	_ap = get_parent().get_node("Autopilot")
	Game.room_changed.connect(func(_r): _room_seen = true)
	Net.request_rejected.connect(func(m, _r):
		if m.get("tier") != "normal":
			_failures.append("%s: %s" % [m.get("code"), m.get("message")]))
	Game.game_event.connect(_on_event)


func _on_event(ev: Dictionary) -> void:
	var me := str(Game.you().get("id"))
	match ev.get("type"):
		"heal":
			if ev.get("targetId") == me and ev.get("source") == "potion":
				var frac := float(ev.get("targetHealth", 0)) / maxf(1.0, float(Game.you().get("maxHealth", 1)))
				print("[test_hunt] potion at %d%%" % int(frac * 100))
				if frac <= 0.40:
					_healed_low = true
		"death":
			if ev.get("entityId") == me:
				print("[test_hunt] crashed")
				_crashed = true
		"respawn":
			if ev.get("entityId") == me:
				print("[test_hunt] rebooted")
				_rebooted = true


func _process(delta: float) -> void:
	_t += delta
	if _t > TIMEOUT_S:
		_finish("timed out: healed_low=%s crashed=%s rebooted=%s (%s)" % [_healed_low, _crashed, _rebooted, _ap._status])
		return
	if Game.snapshot.is_empty():
		return
	match _step:
		"boot":
			if Game.mode() == "practice":
				_room_seen = false
				Net.send_intent("debug", {"command": "reset"})
				_step = "resetting"
			elif Game.can("enter_dungeon"):
				Net.send_intent("enter_dungeon", {"mode": "practice", "restart": true})
				_step = "resetting"
		"resetting":
			if _room_seen and Game.mode() == "practice":
				_ap.mode_pref = "practice"
				_ap.hunt_modes = ["practice"]
				_ap.set_active(true)
				_t = 0.0
				_step = "bait"
		"bait":
			# A level-4 Corruption right next to us to do the hurting.
			if _t > 1.0:
				Net.send_intent("debug", {"command": "spawn_monster", "level": 4})
				_step = "run"
		"run":
			if _healed_low and _crashed and _rebooted:
				_finish("")


func _finish(err: String) -> void:
	set_process(false)
	_ap.set_active(false)
	if err != "":
		_failures.append(err)
	if _failures.is_empty():
		print("[test_hunt] PASS")
	else:
		printerr("[test_hunt] FAIL: ", "; ".join(_failures))
	await get_tree().create_timer(0.5).timeout
	Net.disconnect_from_server()
	get_tree().quit(0 if _failures.is_empty() else 1)
