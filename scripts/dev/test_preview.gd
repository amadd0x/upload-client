extends Node
## Offline visual preview: replays a saved room + snapshot (from tools/api.sh log)
## into Game without any server, fires one of every combat effect, and saves a
## screenshot. Safe while the real client plays (never connects).
##   DUNGEON_URL=ws://127.0.0.1:9/ PREVIEW_DIR=<dir with prev_*.json> \
##   godot --path . -- --test=preview --preview-out=/path/shot.png

var world: Node2D
var _t := 0.0
var _fired := false
var _base := 0.0
var _you := {}
var _mons: Array = []


func _load(n: String) -> Variant:
	var f := FileAccess.open(OS.get_environment("PREVIEW_DIR").path_join("prev_%s.json" % n), FileAccess.READ)
	return JSON.parse_string(f.get_as_text())


func _ready() -> void:
	var snap: Dictionary = _load("snapshot")
	var room: Dictionary = _load("room")
	_base = float(snap["tick"])
	_you = snap["you"]
	Net.message_received.emit({"type": "welcome", "playerId": _you["id"], "tickRate": 30, "snapshotRate": 20, "tick": _base})
	Net.message_received.emit(_load("catalogue"))
	Net.message_received.emit(room)
	for rv in _load("reveals"):
		if rv.get("roomId") == room.get("roomId"):
			Net.message_received.emit(rv)
	# Telegraphs: an area windup on one Corruption, a single-target swing on another.
	for e in snap["entities"]:
		if e.get("kind") == "monster":
			_mons.append(e)
	if _mons.size() > 0:
		var m: Dictionary = _mons[0]
		m["state"] = "winding_up"
		m["windup"] = {"shape": {"shape": "circle", "x": m["x"], "y": m["y"], "radius": 2.0}, "landsAt": _base + 14}
	if _mons.size() > 1:
		var m2: Dictionary = _mons[1]
		m2["state"] = "winding_up"
		m2["windup"] = {"shape": null, "targetId": _you["id"], "landsAt": _base + 10}
	if _mons.size() > 2:
		var m3: Dictionary = _mons[2]
		m3["state"] = "winding_up"
		m3["windup"] = {"shape": {"shape": "cone", "x": m3["x"], "y": m3["y"], "facing": atan2(float(_you["y"]) - float(m3["y"]), float(_you["x"]) - float(m3["x"])), "angle": 70, "range": 3.0}, "landsAt": _base + 18}
	Net.message_received.emit(snap)
	var inv = _load("inventory")
	if inv is Dictionary:
		Net.message_received.emit(inv)
	for a in OS.get_cmdline_user_args():
		if a == "--preview-stats":
			get_parent().get_node("StatsPanel").open = true
		if a.begins_with("--preview-hover="):
			get_parent().get_node("Skills").hovered_slot = a.trim_prefix("--preview-hover=")


func _ev(d: Dictionary) -> void:
	Game.game_event.emit(d)


func _process(delta: float) -> void:
	_t += delta
	if _t > 1.0 and not _fired:
		_fired = true
		var me := String(_you["id"])
		var yx := float(_you["x"])
		var yy := float(_you["y"])
		var m := func(i): return _mons[mini(i, _mons.size() - 1)]
		_ev({"type": "skill_used", "sourceId": me, "skillId": "bolt", "targetId": m.call(3)["id"], "x": null, "y": null})
		_ev({"type": "skill_used", "sourceId": me, "skillId": "blast", "targetId": null, "x": float(m.call(4)["x"]), "y": float(m.call(4)["y"])})
		_ev({"type": "skill_used", "sourceId": me, "skillId": "cleave", "targetId": null, "x": yx + 1.0, "y": yy})
		_ev({"type": "skill_used", "sourceId": me, "skillId": "mend", "targetId": null, "x": null, "y": null})
		_ev({"type": "skill_used", "sourceId": m.call(5)["id"], "skillId": "dash", "targetId": null, "x": float(m.call(5)["x"]) - 3.0, "y": float(m.call(5)["y"])})
		_ev({"type": "damage", "sourceId": me, "targetId": m.call(3)["id"], "amount": 4011, "skillId": null, "targetHealth": 10, "crit": true})
		_ev({"type": "damage", "sourceId": m.call(1)["id"], "targetId": me, "amount": 37, "skillId": null, "targetHealth": 200, "crit": false})
		_ev({"type": "death", "entityId": m.call(6)["id"]})
	if _t > 1.13 and _fired:
		set_process(false)
		var out := ""
		for a in OS.get_cmdline_user_args():
			if a.begins_with("--preview-out="):
				out = a.trim_prefix("--preview-out=")
		get_viewport().get_texture().get_image().save_png(out)
		print("[preview] saved ", out)
		get_tree().quit(0)
