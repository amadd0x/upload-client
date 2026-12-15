extends Node
## Offline look at the BUILD pane with a made-up history (no network):
##   DUNGEON_TOKEN=x DUNGEON_URL=ws://127.0.0.1:9/ godot --path . --resolution 1280x720 -- --test=build_history_view --shot-out=/tmp/b.png
var world: Node2D
var hud: Node
var fails := 0

func check(ok: bool, what: String) -> void:
	print(("  ok   " if ok else "  FAIL ") + what)
	if not ok: fails += 1

func _ready() -> void:
	await get_tree().process_frame
	if "_console" in get_parent():
		get_parent()._console.visible = false
	var bh: Node = get_parent().get_node_or_null("BuildHistory")
	check(bh != null, "BUILD pane mounted")
	if bh == null:
		get_tree().quit(1)
		return
	var saved: Array = bh.samples
	var t0 := int(Time.get_unix_time_from_system()) - 6 * 3600
	var ss := []
	var dps := 41000.0; var ehp := 160000.0; var hp := 900
	for i in 120:
		var swaps := []
		if i in [20, 55, 90]:
			swaps = ["body: Dire chain mail -> Hollow chain mail"] if i != 55 else ["ring: Stormcaller -> Bone ring of Life", "feet: Blinkstep -> Plated boots of Ruin"]
			dps *= 0.93 if i != 90 else 1.12
			ehp *= 1.18 if i != 90 else 0.97
			hp += 40
		dps *= 1.0 + 0.002 * sin(i)
		ss.append({"t": t0 + i * 180, "depth": 76 + i % 3, "level": 65 + i / 60, "dps": dps, "ehp": ehp, "hp": hp, "armour": int(ehp / hp * 100 - 100), "htd": 1.1 + i * 0.004, "dial": minf(1.0, i * 0.01), "gear": {}, "swaps": swaps})
	bh.samples = ss
	# Fake a player so the pane shows.
	Game.snapshot = {"you": {"id": "p1", "level": 66}, "entities": []}
	bh.open = true
	await get_tree().create_timer(0.3).timeout
	var pane: Control = bh._view
	var vp := get_viewport().get_visible_rect().size
	var pr := pane.get_global_rect()
	check(pr.end.x <= vp.x and pr.end.y <= vp.y, "pane fits the screen %s in %s" % [pr, vp])
	# Hover the second swap.
	var x: float = pane._plot.position.x + pane._plot.size.x * 55.0 / 119.0
	var ev := InputEventMouseMotion.new()
	ev.position = Vector2(x, 120)
	pane._gui_input(ev)
	await get_tree().create_timer(0.2).timeout
	check(pane._hover == 55, "hover picks the sample under the mouse (%d)" % pane._hover)
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--shot-out="):
			get_viewport().get_texture().get_image().save_png(a.trim_prefix("--shot-out="))
	bh.samples = saved
	bh._dirty = false   # never write the fake history to the real file
	bh.open = false
	print("FAILED %d" % fails if fails > 0 else "ALL PASS")
	get_tree().quit(1 if fails > 0 else 0)
