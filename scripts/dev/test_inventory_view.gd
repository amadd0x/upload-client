extends Node
## Offline look at the Module panel (I) with a full bag and a hover tooltip.
## Never connects; needs a window for the screenshot:
##   DUNGEON_TOKEN=x DUNGEON_URL=ws://127.0.0.1:9/ godot --path . --resolution 1280x720 -- --test=inventory_view --shot-out=/tmp/inv.png
var world: Node2D
var hud: Node
var fails := 0

func check(ok: bool, what: String) -> void:
	print(("  ok   " if ok else "  FAIL ") + what)
	if not ok: fails += 1

func _item(id: String, name: String, slot: String, rarity: String, lines: Array, upgrade := false) -> Dictionary:
	return {"id": id, "name": name, "slot": slot, "rarity": rarity, "level": 76, "itemLevel": 4,
		"lines": lines, "affixes": [], "upgrade": upgrade, "grants": null}

func _ready() -> void:
	await get_tree().process_frame
	var panel: Node = null
	for n in get_parent().get_children():
		if n.has_method("toggle") and n.has_method("bag_full"):
			panel = n
	check(panel != null, "inventory panel mounted")
	if panel == null:
		get_tree().quit(1)
		return
	var bag := []
	for i in 12:
		bag.append(_item("b%d" % i, ["Blinkstep", "Sallow plated boots", "Stormcaller", "Whirlwind", "Hollow chain mail", "Iron helm of Life"][i % 6],
			["feet", "feet", "ring", "weapon", "body", "head"][i % 6], ["unique", "rare", "unique", "unique", "rare", "magic"][i % 6],
			["17953 armour", "+67 maximum health", "+91% damage with projectile skills", "+8% chance to deal a critical hit", "+15% area of effect"], i == 1))
	Game.inventory = {"bag": bag, "capacity": 12, "potions": 0, "maxPotions": 3, "keys": 28,
		"equipment": {"weapon": _item("e0", "Dire war axe", "weapon", "rare", ["8335 to 12824 damage", "+105 armour", "+44% damage", "+12% attack speed"]),
			"head": _item("e1", "Ashen iron helm", "head", "rare", ["9412 armour", "+56% damage", "+30 maximum health"]),
			"body": _item("e2", "Dire chain mail", "body", "rare", ["17953 armour", "+15% area of effect", "+80 maximum health"]),
			"feet": _item("e3", "Plated boots of Ruin", "feet", "magic", ["6476 armour", "+112% critical hit damage", "+8% movement speed"]),
			"ring": _item("e4", "Stormcaller", "ring", "unique", ["+116% damage with projectile skills", "+8% chance to deal a critical hit"])},
		"augments": ["wide", "whirl", "swift", "heavy", "strike", "quick", "stagger", "leech", "long", "effortless", "frost", "chill"],
		"sockets": {"bolt": ["swift", "heavy"], "blast": ["swift", "heavy"], "cleave": ["whirl", "heavy"], "dash": ["strike", "momentum"], "mend": ["quick", "effortless"]}}
	if "_console" in get_parent():
		get_parent()._console.visible = false
	panel.toggle()
	await get_tree().create_timer(0.3).timeout
	var vp := get_viewport().get_visible_rect().size
	var pr: Rect2 = panel._panel.get_global_rect()
	check(pr.end.y <= vp.y + 0.5, "panel fits the screen (bottom %.0f of %.0f)" % [pr.end.y, vp.y])
	# Hover the last bag cell (bottom-right: worst case for the tooltip).
	var cell: Control = panel._bag_grid.get_child(11)
	var at := cell.get_global_rect().get_center()
	get_viewport().warp_mouse(at)
	await get_tree().process_frame
	panel._show_details(bag[11], "Left-click: mount · Right-click: eject", true)
	await get_tree().create_timer(0.3).timeout
	var tr: Rect2 = panel._tip.get_global_rect()
	check(panel._tip.visible, "tooltip shown on hover")
	check(tr.position.x >= 0 and tr.position.y >= 0 and tr.end.x <= vp.x + 0.5 and tr.end.y <= vp.y + 0.5, "tooltip on screen %s in %s" % [tr, vp])
	check("MOUNTED NOW" in panel._tip_text.text and "Iron helm of Life" in panel._tip_text.text and "Ashen iron helm" in panel._tip_text.text, "tooltip compares with the mounted helm")
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--shot-out="):
			var img := get_viewport().get_texture().get_image()
			img.save_png(a.trim_prefix("--shot-out="))
	panel._hide_tip()
	print("FAILED %d" % fails if fails > 0 else "ALL PASS")
	get_tree().quit(1 if fails > 0 else 0)
