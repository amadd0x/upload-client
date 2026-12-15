extends Node
## Offline look at the chunked map view (no network). Fills a Wilds-sized room,
## reveals part of it, and checks chunks appear and only changed ones redraw:
##   DUNGEON_TOKEN=x DUNGEON_URL=ws://127.0.0.1:9/ godot --path . --resolution 1280x720 -- --test=map_view --shot-out=/tmp/map.png
var world: Node2D
var hud: Node
var fails := 0
const MV := preload("res://scripts/world/map_view.gd")

func check(ok: bool, what: String) -> void:
	print(("  ok   " if ok else "  FAIL ") + what)
	if not ok: fails += 1

func _rows(w: int, h: int, seen_w: int) -> Array[String]:
	var out: Array[String] = []
	for y in h:
		var row := ""
		for x in w:
			if x >= seen_w: row += "?"
			elif x == 0 or y == 0 or y == h - 1 or (x % 20 == 10 and y % 12 != 6): row += "#"
			elif (x * 7 + y * 3) % 41 == 0: row += "o"
			else: row += "."
		out.append(row)
	return out

func _ready() -> void:
	await get_tree().process_frame
	if "_console" in get_parent():
		get_parent()._console.visible = false
	var mv: Node = world.map_view
	Game.tiles = _rows(164, 92, 40)
	Game.room = {"name": "The Wilds", "mode": "hub", "width": 164, "height": 92, "entrance": {"x": 3.5, "y": 12.5},
		"regions": [{"id": "g", "name": "Gatehouse", "kind": "chamber", "safe": true, "x": 0, "y": 0, "width": 32, "height": 24}]}
	Game.room_changed.emit(Game.room)
	await get_tree().process_frame
	await get_tree().process_frame
	var n0: int = mv._chunks.size()
	check(n0 == 3 * 6, "chunks only where tiles are seen: %d (want 18)" % n0)
	MV.draws = 0
	# Reveal columns 40..55: chunk column 2 (32..47) and 3 (48..63) change, plus the border.
	Game.tiles = _rows(164, 92, 56)
	Game.map_revealed.emit({})
	await get_tree().process_frame
	await get_tree().process_frame
	check(mv._chunks.size() == 4 * 6, "new chunks for the newly seen columns: %d (want 24)" % mv._chunks.size())
	check(MV.draws > 0 and MV.draws <= 12, "a reveal redraws only the touched chunks: %d (want <= 12 of 24)" % MV.draws)
	MV.draws = 0
	Game.map_revealed.emit({})
	await get_tree().process_frame
	await get_tree().process_frame
	check(MV.draws == 0, "nothing changed: no redraw (%d)" % MV.draws)
	world.camera.position = Vector2(20, 12) * Look.TILE
	await get_tree().create_timer(0.3).timeout
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--shot-out="):
			get_viewport().get_texture().get_image().save_png(a.trim_prefix("--shot-out="))
	print("FAILED %d" % fails if fails > 0 else "ALL PASS")
	get_tree().quit(1 if fails > 0 else 0)
