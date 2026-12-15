extends Node
## Scripted inventory test in the Simulation (practice; nothing counts), driven
## through the inventory panel's real action functions and World's click path.
##   godot --headless --path . -- --test=inventory
## Covers: pick up Modules for every slot, equip (fill every slot), unequip,
## drop, full bag (no doomed pick_up; make room + take). Exit 0 PASS / 1 FAIL.

const TIMEOUT_S := 85.0
const BASES := [
	["short_sword", "rare"], ["leather_cap", "magic"], ["padded_vest", "normal"],
	["leather_boots", "magic"], ["bone_ring", "rare"],
]

var world: Node2D
var panel: Node
var _step := "wait_hub"
var _t := 0.0
var _total := 0.0
var _failures: Array[String] = []
var _room_seen := false
var _spawned := 0
var _picked := 0
var _ground_before := {}
var _target := {}         # ground entity under test
var _target_item_id := ""
var _equips := 0
var _bag_size := 0
var _tries := 0
var _unequipped_id := ""
var _dropped_id := ""


func _ready() -> void:
	# Daemons would loot/equip ahead of the test's own clicks; switch those off
	# for this run only (not saved to the player's config).
	var d := get_parent().get_node_or_null("Daemons")
	if d:
		d.enabled["loot"] = false
		d.enabled["equip"] = false
	panel = get_parent().get_node("InventoryPanel")
	Game.room_changed.connect(func(_r): _room_seen = true)
	Net.request_rejected.connect(func(m, r):
		if m.get("tier") != "normal":
			_failures.append("reject %s on %s: %s" % [m.get("code"), r.get("type"), m.get("message")])
		else:
			_log("normal reject %s on %s" % [m.get("code"), r.get("type")]))


func _log(s: String) -> void:
	print("[test_inventory] ", s)


func _go(step: String) -> void:
	_log("-> " + step)
	_step = step
	_t = 0.0


func _fail(s: String) -> void:
	_failures.append(s)
	_log("FAIL " + s)


func _ground_items() -> Array:
	var out := []
	for e in Game.entities():
		if e.get("kind") == "item":
			out.append(e)
	return out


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
			Net.send_intent("respawn")
			_t = 0.0
		return
	match _step:
		"wait_hub":
			if Game.mode() == "practice":
				_room_seen = false
				Net.send_intent("debug", {"command": "reset"})
				_go("resetting")
			elif Game.can("enter_dungeon"):
				Net.send_intent("enter_dungeon", {"mode": "practice", "restart": true})
				_go("entering")
		"resetting":
			if _room_seen and Game.mode() == "practice":
				_go("settle")
		"entering":
			if Game.mode() == "practice":
				_go("settle")
		"settle":
			if _t > 1.0 and not Game.inventory.is_empty():
				_log("start inventory: bag %d/%d, equipped %s" % [panel.bag().size(), panel.capacity(),
					JSON.stringify(Game.inventory.get("equipment", {}).keys().filter(func(k): return Game.inventory["equipment"][k] != null))])
				panel.toggle()
				if not panel.is_open():
					_fail("panel did not open")
				_go("spawn")
		"spawn":
			if _spawned < BASES.size():
				if _t > 0.15:
					Net.send_intent("debug", {"command": "spawn_item", "base": BASES[_spawned][0], "rarity": BASES[_spawned][1]})
					_spawned += 1
					_t = 0.0
			elif _t > 0.8:
				_go("pick")
		"pick":
			if _t < 0.3:
				return
			if _picked >= BASES.size():
				_go("equip_all")
				return
			for e in _ground_items():
				if "pick_up" in e.get("actions", []):
					_bag_size = panel.bag().size()
					world.click(Look.entity_pos(e))
					_picked += 1
					_go("pick_wait")
					return
			_fail("no ground item offered pick_up (picked %d)" % _picked)
			_go("equip_all")
		"pick_wait":
			# Condition-based: a reconnect (another client took the token) also
			# sends an inventory, so wait for the bag to actually grow.
			if panel.bag().size() > _bag_size:
				_go("pick")
			elif _t > 3.0:
				_log("pick_up not confirmed; retrying")
				_picked -= 1
				_go("pick")
		"equip_all":
			# Mount one bag Module for every slot not yet filled (or an upgrade).
			if _t < 0.3 or panel.is_busy():
				return
			if _equips >= 10:
				_fail("too many equips")
				_go("check_slots")
				return
			for it in panel.bag():
				var slot := String(it["slot"])
				if panel.equipped(slot) == null or it.get("upgrade", false):
					var was_up: bool = it.get("upgrade", false)
					if not panel.equip_item(String(it["id"])):
						_fail("equip_item refused " + String(it["name"]))
						_go("check_slots")
						return
					_target_item_id = String(it["id"])
					_equips += 1
					_log("equip %s (%s, upgrade=%s)" % [it["name"], slot, was_up])
					_go("equip_wait")
					return
			_go("check_slots")
		"equip_wait":
			if _find_slot_of(_target_item_id) != "" or _t > 3.0:
				_go("equip_all")
		"check_slots":
			for slot in panel.SLOTS:
				if panel.equipped(slot) == null:
					_fail("slot %s still empty" % slot)
			_log("every slot filled")
			_unequipped_id = String(panel.equipped("ring")["id"]) if panel.equipped("ring") != null else ""
			_go("unequip")
		"unequip":
			if _t < 0.3 or panel.is_busy():
				return
			if not panel.unequip_slot("ring"):
				_fail("unequip_slot refused")
			_go("unequip_wait")
		"unequip_wait":
			if panel.equipped("ring") == null and not panel.bag_item(_unequipped_id).is_empty():
				_log("unequipped ring to bag")
				_go("reequip")
			elif _t > 3.0:
				_tries += 1
				if _tries > 2:
					_finish("unequip never confirmed")
				else:
					_go("unequip")
		"reequip":
			if _t < 0.3 or panel.is_busy():
				return
			panel.equip_item(_unequipped_id)
			_go("reequip_wait")
		"reequip_wait":
			if panel.equipped("ring") != null:
				_tries = 0
				_go("drop")
			elif _t > 3.0:
				_tries += 1
				if _tries > 2:
					_finish("re-equip never confirmed")
				else:
					_go("reequip")
		"drop":
			if _t < 0.3 or panel.is_busy():
				return
			var w: Dictionary = panel.weakest_item()
			if w.is_empty():
				_finish("bag empty, nothing to drop")
				return
			_dropped_id = String(w["id"])
			if not panel.drop_item(_dropped_id):
				_fail("drop_item refused")
			# Busy guard: a second inventory intent before the reply must be refused.
			if panel.drop_item(_dropped_id):
				_fail("double drop was sent while busy")
			_go("drop_wait")
		"drop_wait":
			if panel.bag_item(_dropped_id).is_empty():
				_log("dropped %s" % _dropped_id)
				Net.send_intent("debug", {"command": "fill_bag"})
				_go("fill_wait")
			elif _t > 3.0:
				_tries += 1
				if _tries > 2:
					_finish("drop never confirmed")
				else:
					_go("drop")
		"fill_wait":
			if panel.bag_full():
				_log("bag full %d/%d" % [panel.bag().size(), panel.capacity()])
				# Unmount must be refused locally with a full bag.
				if panel.unequip_slot("ring"):
					_fail("unequip sent with a full bag")
				_ground_before.clear()
				for e in _ground_items():
					_ground_before[String(e["id"])] = true
				Net.send_intent("debug", {"command": "spawn_item", "base": "silver_ring", "rarity": "unique"})
				_go("find_new")
			elif _t > 3.0:
				_finish("fill_bag never filled the bag")
		"find_new":
			for e in _ground_items():
				if not _ground_before.has(String(e["id"])):
					_target = e
					_target_item_id = String(e.get("item", {}).get("id", ""))
					_log("new ground Module %s, actions with full bag: %s" % [e.get("name"), e.get("actions")])
					_go("full_click")
					return
			if _t > 3.0:
				_finish("spawned Module never appeared")
		"full_click":
			if _t < 0.4:
				return
			var before := Net._outbox.size()
			var t := Game.entity(String(_target["id"]))
			world.click(Look.entity_pos(t))
			if Net._outbox.size() != before:
				_fail("full-bag click sent an intent: %s" % JSON.stringify(Net._outbox.back()))
			if not panel.has_offer():
				_fail("full-bag click made no offer")
			# Second click on the same Module confirms: make room + take.
			world.click(Look.entity_pos(t))
			if not panel.is_busy():
				_fail("confirm click did not start make-room")
			_go("make_room_wait")
		"make_room_wait":
			if not panel.bag_item(_target_item_id).is_empty():
				_log("make room + take OK: %s in bag (%d/%d)" % [_target_item_id, panel.bag().size(), panel.capacity()])
				_go("leave")
			elif _t > 6.0:
				_finish("make-room never picked up the target")
		"leave":
			if _t > 0.5:
				panel.toggle()
				if Game.can("leave_dungeon"):
					Net.send_intent("leave_dungeon")
				_go("back_home")
		"back_home":
			if Game.mode() == "hub":
				_finish("")


func _find_slot_of(item_id: String) -> String:
	for slot in panel.SLOTS:
		var e = panel.equipped(slot)
		if e != null and String(e["id"]) == item_id:
			return slot
	return ""


func _finish(err: String) -> void:
	set_process(false)
	if err != "":
		_failures.append(err)
	if _failures.is_empty():
		print("[test_inventory] PASS")
	else:
		printerr("[test_inventory] FAIL: ", "; ".join(_failures))
	Net.disconnect_from_server()
	await get_tree().create_timer(0.3).timeout
	get_tree().quit(0 if _failures.is_empty() else 1)
