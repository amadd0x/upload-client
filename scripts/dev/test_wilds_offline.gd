extends Node
## Offline test for the autopilot's Wilds helpers and the place switch. Never connects:
##   DUNGEON_TOKEN=x DUNGEON_URL=ws://127.0.0.1:9/ godot --headless --path . -- --test=wilds_offline
var world: Node2D
var hud: Node
var fails := 0

func check(ok: bool, what: String) -> void:
	print(("  ok   " if ok else "  FAIL ") + what)
	if not ok: fails += 1

func _ready() -> void:
	await get_tree().process_frame
	var ap: Node = null
	for n in get_parent().get_children():
		if n.has_method("toggle_place"):
			ap = n
	check(ap != null, "autopilot mounted")
	if ap == null:
		get_tree().quit(1)
		return
	Game.room = {"name": "The Wilds", "mode": "hub", "regions": [
		{"id": "a", "kind": "chamber", "safe": true, "x": 0, "y": 0, "width": 10, "height": 10},
		{"id": "b", "kind": "corridor", "safe": false, "x": 10, "y": 0, "width": 10, "height": 3},
		{"id": "c", "kind": "chamber", "safe": false, "x": 20, "y": 0, "width": 10, "height": 10}]}
	check(ap._wilds_region() == 1, "\"The Wilds\" is region 1")
	Game.room["name"] = "The Wilds, region 7"
	check(ap._wilds_region() == 7, "\"The Wilds, region 7\" is region 7")
	Game.snapshot = {"you": {"id": "p1", "level": 76}, "entities": []}
	check(ap._wilds_target() == 9, "level 76 hunts in region 9 (levels 73-81), got %d" % ap._wilds_target())
	Game.snapshot["you"]["level"] = 81
	check(ap._wilds_target() == 9, "level 81 still region 9")
	Game.snapshot["you"]["level"] = 82
	check(ap._wilds_target() == 10, "level 82 moves on to region 10")
	check(ap._wilds_passing(), "region 7 at level 82 is passing through")
	check(ap._wilds_chambers().size() == 1, "safe Gatehouse and corridors are not hunting grounds")
	# Gate chamber: the corner opposite the entrance, even before that chamber is seen.
	Game.room = {"name": "The Wilds, region 2", "mode": "hub", "width": 164, "height": 92, "entrance": {"x": 3.5, "y": 12.5},
		"regions": [{"id": "g", "kind": "chamber", "safe": true, "x": 0, "y": 0, "width": 32, "height": 24},
			{"id": "d", "name": "Dead Man's Reach", "kind": "chamber", "safe": false, "x": 0, "y": 34, "width": 32, "height": 24}]}
	var gc: Dictionary = ap._gate_chamber(Vector2(3.5, 12.5))
	check(int(gc["x"]) == 132 and int(gc["y"]) == 68, "unseen gate chamber: box in the far corner, got %s" % gc)
	Game.room["regions"].append({"id": "w", "name": "The Warden's Seat", "kind": "chamber", "safe": false, "x": 132, "y": 68, "width": 32, "height": 24})
	check(ap._gate_chamber(Vector2(3.5, 12.5)).get("name") == "The Warden's Seat", "seen gate chamber is used once known")
	# Vaults: only near our deepest floor, only with a Cert, only once per floor.
	var saved_best: int = ap._best_depth
	ap._best_depth = 79
	Game.room = {"name": "The Deep Stack", "mode": "ranked"}
	Game.snapshot = {"you": {"id": "p1", "level": 65}, "entities": [], "dungeon": {"depth": 77, "mode": "ranked"}}
	Game.inventory = {"keys": 2}
	check(ap._vault_depth_ok(), "depth 77 with deepest 79: vaults worth opening")
	Game.snapshot["dungeon"]["depth"] = 75
	check(not ap._vault_depth_ok(), "depth 75 with deepest 79: not worth a Cert")
	Game.snapshot["dungeon"]["depth"] = 78
	ap._vault_reset()
	check(not ap._vault_search_wanted(), "no Cert found on this floor: no vault search")
	ap._vault_floor = true
	check(ap._vault_search_wanted(), "Cert found here: search for the door before the Uplink")
	Game.inventory = {"keys": 0}
	check(not ap._vault_search_wanted(), "no Certs held: no search")
	Game.inventory = {"keys": 2}
	ap._vault_opened = true
	check(not ap._vault_search_wanted(), "vault already opened: no search")
	ap._vault_reset()
	ap._best_depth = saved_best
	var before: String = ap.mode_pref
	var real_cfg: String = ap.cfg_path
	ap.cfg_path = "user://autopilot_test.cfg"  # never touch the live client's settings
	ap.active = true
	ap.toggle_place()
	check(ap.mode_pref == ("hub" if before == "ranked" else "ranked"), "toggle switches the place (%s -> %s)" % [before, ap.mode_pref])
	check("WILDS" in ap._mode_btn.text or "DESCENT" in ap._mode_btn.text, "button shows the place: %s" % ap._mode_btn.text)
	ap.toggle_place()
	check(ap.mode_pref == before, "toggle back restores %s (saved file restored)" % before)
	ap.active = false
	DirAccess.remove_absolute(ProjectSettings.globalize_path(ap.cfg_path))
	ap.cfg_path = real_cfg
	# Standoff: just outside an archer's 7.6 reach (Packet reaches 8); 5.5 for the rest.
	var saved_cat: Dictionary = Game.catalogue
	Game.catalogue = {"rules": {"playerRadius": 0.4}, "monsters": [
		{"id": "archer", "attacks": [{"id": "shot", "kind": "ranged", "range": 7, "shape": null}]},
		{"id": "skeleton", "attacks": [{"id": "strike", "kind": "melee", "range": 1.4, "shape": null}]}]}
	var sd_a: float = ap._standoff({"type": "archer", "radius": 0.4}, 8.0)
	check(sd_a > 7.6 and sd_a < 8.0, "archer standoff %.2f: outside its 7.6 reach, inside Packet's 8" % sd_a)
	check(is_equal_approx(ap._standoff({"type": "skeleton", "radius": 0.4}, 8.0), ap.STANDOFF), "melee standoff stays %.1f" % ap.STANDOFF)
	Game.catalogue = saved_cat
	# Checkpoints: 6, 11, ... at or above the deepest floor.
	for pair in [[79, 76], [76, 76], [75, 71], [6, 6], [5, 0]]:
		ap._best_depth = pair[0]
		check(ap.best_checkpoint() == pair[1], "deepest %d -> checkpoint %d (got %d)" % [pair[0], pair[1], ap.best_checkpoint()])
	ap._best_depth = saved_best
	print("FAILED %d" % fails if fails > 0 else "ALL PASS")
	get_tree().quit(1 if fails > 0 else 0)
