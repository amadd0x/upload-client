extends Node
## Scripted practice-mode test of the Daemons (nothing counts in practice).
##   godot --headless --path . -- --test=daemons
## Restore: set Integrity low, expect a heal event on us.
## Evade:   spawn a Brute, expect at least one slam we were warned about to miss.
## Loot + equip: spawn a strong weapon nearby, expect it picked up and worn.
## Exits 0 on PASS, 1 on FAIL. Then check `tools/api.sh problems`.

const TIMEOUT_S := 85.0

var world: Node2D
var _step := "wait_hub"
var _t := 0.0
var _total := 0.0
var _failures: Array[String] = []
var _room_seen := false
var _healed := ""
var _warned := {}      # key -> {"src", "lands"}
var _hits := {}        # sourceId -> [ticks]
var _dodged := 0
var _slammed := 0
var _brute_id := ""
var _picked_item_id := ""


func _ready() -> void:
	Game.game_event.connect(_on_event)
	Game.room_changed.connect(func(_r): _room_seen = true)
	Game.snapshot_received.connect(_on_snapshot)
	Net.request_rejected.connect(func(m, _r):
		if m.get("tier") != "normal":
			_failures.append("reject %s: %s" % [m.get("code"), m.get("message")]))


func _log(s: String) -> void:
	print("[test_daemons] ", s)


func _go(step: String) -> void:
	_log("-> " + step)
	_step = step
	_t = 0.0


func _daemons() -> Node:
	return get_parent().get_node_or_null("Daemons")


func _process(delta: float) -> void:
	_t += delta
	_total += delta
	if _total > TIMEOUT_S:
		_finish("timed out in step " + _step)
		return
	if Game.snapshot.is_empty():
		return
	var you := Game.you()
	if you.get("state") == "dead":
		if Game.can("respawn") and _t > 0.5:
			if not _step in ["wait_hub", "settle", "resetting", "entering"]:
				_failures.append("crashed during " + _step)
			Net.send_intent("respawn")
			_t = 0.0
		return
	match _step:
		"wait_hub":
			var d := _daemons()
			if d == null:
				_finish("Daemons node not mounted")
				return
			for n in ["dodge", "restore", "equip", "loot"]:
				if not d.enabled[n]:
					d.set_enabled(n, true)
			if Game.mode() == "practice":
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
				Net.send_intent("debug", {"command": "kill_all"})
				_go("restore")
		# --- Restore -----------------------------------------------------
		"restore":
			if _t > 0.6:
				Net.send_intent("debug", {"command": "set_health", "value": 12})
				_go("await_heal")
		"await_heal":
			if _healed != "":
				_log("healed by %s" % _healed)
				_go("heal_settle")
			elif _t > 5.0:
				_failures.append("no heal after Integrity set to 12")
				_go("heal_settle")
		"heal_settle":
			if _t > 2.6:
				Net.send_intent("debug", {"command": "set_health", "value": float(you.get("maxHealth", 100))})
				_go("spawn_brute")
		# --- Evade -------------------------------------------------------
		"spawn_brute":
			if _t > 0.4:
				Net.send_intent("debug", {"command": "spawn_monster", "monster": "brute"})
				_go("dodging")
		"dodging":
			if _brute_id == "":
				for e in Game.entities():
					if e.get("kind") == "monster" and e.get("type") == "brute":
						_brute_id = String(e["id"])
						_log("brute %s" % _brute_id)
			_judge_dangers()
			if _dodged >= 1:
				_log("dodged %d warned slam(s), took %d" % [_dodged, _slammed])
				Net.send_intent("debug", {"command": "kill_all"})
				_go("loot")
			elif _slammed >= 2:
				_finish("Evade failed: %d warned slams landed" % _slammed)
			elif _t > 25.0:
				_finish("no warned slam seen (warnings %d)" % _warned.size())
		# --- Loot + equip ------------------------------------------------
		"loot":
			if _t > 1.0:
				var here := Look.entity_pos(you)
				var spot := Vector2.ZERO
				for dir in [Vector2.RIGHT, Vector2.DOWN, Vector2.LEFT, Vector2.UP]:
					var p: Vector2 = (here + dir * 2.5).floor() + Vector2(0.5, 0.5)
					if Game.is_walkable_point(p):
						spot = p
						break
				if spot == Vector2.ZERO:
					_finish("no floor near you for the item")
					return
				Net.send_intent("debug", {"command": "spawn_item", "base": "war_axe", "rarity": "rare", "level": 5, "x": spot.x, "y": spot.y})
				_go("await_pickup")
		"await_pickup":
			if _picked_item_id != "":
				_go("await_equip")
			elif _t > 10.0:
				_finish("Loot never picked up the spawned item")
		"await_equip":
			var w = Game.inventory.get("equipment", {}).get("weapon")
			if w is Dictionary and w.get("id") == _picked_item_id:
				_log("upgrade equipped: %s" % w.get("name"))
				_go("leave")
			elif _t > 6.0:
				var up := false
				for it in Game.inventory.get("bag", []):
					if it.get("id") == _picked_item_id:
						up = bool(it.get("upgrade", false))
				if up:
					_failures.append("upgrade was in the bag but not equipped")
				else:
					_log("spawned axe was not an upgrade; equip not expected")
				_go("leave")
		"leave":
			if Game.can("leave_dungeon"):
				Net.send_intent("leave_dungeon")
			_go("back_home")
		"back_home":
			if Game.mode() == "hub":
				_finish("")
			elif _t > 5.0:
				_finish("never got back to the Commons")


func _on_snapshot(snap: Dictionary) -> void:
	for d in snap.get("you", {}).get("danger", []):
		if d.get("landsAt") == null:
			continue
		var key := "%s@%d" % [d.get("sourceId"), int(d["landsAt"])]
		if not _warned.has(key):
			_warned[key] = {"src": str(d.get("sourceId")), "lands": int(d["landsAt"]), "judged": false}
			_log("warned: %s lands at %d (now ~%d)" % [key, int(d["landsAt"]), int(Game.est_tick())])


func _judge_dangers() -> void:
	var now := int(snapshot_tick())
	for key in _warned:
		var w: Dictionary = _warned[key]
		if w["judged"] or now < int(w["lands"]) + 6:
			continue
		w["judged"] = true
		var hit := false
		for t in _hits.get(w["src"], []):
			if absi(int(t) - int(w["lands"])) <= 3:
				hit = true
		if hit:
			_slammed += 1
			_log("%s landed on us" % key)
		else:
			_dodged += 1
			_log("%s dodged" % key)


func snapshot_tick() -> int:
	return int(Game.snapshot.get("tick", 0))


func _on_event(ev: Dictionary) -> void:
	var me := String(Game.you().get("id", ""))
	match ev.get("type"):
		"heal":
			if ev.get("targetId") == me and ev.get("source") in ["potion", "mend"] and float(ev.get("amount", 0)) > 0.0:
				if _healed == "":
					_healed = "%s +%s -> %s" % [ev.get("source"), ev.get("amount"), ev.get("targetHealth")]
		"damage":
			if ev.get("targetId") == me:
				var src := str(ev.get("sourceId"))
				var arr: Array = _hits.get(src, [])
				arr.append(int(ev.get("tick", 0)))
				_hits[src] = arr
		"item_picked_up":
			if ev.get("by") == me:
				_picked_item_id = String(ev.get("item", {}).get("id", ""))
				_log("picked up %s" % ev.get("item", {}).get("name"))


func _finish(err: String) -> void:
	set_process(false)
	if err != "":
		_failures.append(err)
	if _failures.is_empty():
		print("[test_daemons] PASS")
	else:
		printerr("[test_daemons] FAIL: ", "; ".join(_failures))
	Net.disconnect_from_server()
	await get_tree().create_timer(0.3).timeout
	get_tree().quit(0 if _failures.is_empty() else 1)
