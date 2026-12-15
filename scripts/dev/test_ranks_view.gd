extends Node
## Offline look at the RANKS pane and the edge tabs (no network):
##   DUNGEON_TOKEN=x DUNGEON_URL=ws://127.0.0.1:9/ godot --path . --resolution 1280x720 -- --test=ranks_view --shot-out=/tmp/r.png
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
	var lb: Node = get_parent().get_node_or_null("Leaderboard")
	check(lb != null, "RANKS pane mounted")
	if lb == null:
		get_tree().quit(1)
		return
	var saved := [lb.open, lb.online_only]
	Game.welcome = {"name": "omdb"}
	Game.snapshot = {"you": {"id": "p1", "level": 66}, "entities": []}
	lb.rows = [
		{"name": "just-jake", "connected": false, "maxDepth": 87, "level": 61, "maxRegion": 2, "topHit": 11883942, "kills": 26, "deaths": 0},
		{"name": "omdb", "connected": true, "maxDepth": 83, "level": 66, "maxRegion": 8, "topHit": 4899206, "kills": 0, "deaths": 0},
		{"name": "Thoplo", "connected": false, "maxDepth": 83, "level": 61, "maxRegion": 5, "topHit": 5476302, "kills": 5, "deaths": 1},
		{"name": "a-very-long-team-name-indeed", "connected": true, "maxDepth": 40, "level": 30, "maxRegion": 3, "topHit": 912000, "kills": 1, "deaths": 4},
	]
	lb.fetched_at = 0.0
	lb._busy = true  # no real fetch in the test
	lb.open = true
	lb.online_only = false
	var sp: Node = get_parent().get_node_or_null("StatsPanel")
	var bh: Node = get_parent().get_node_or_null("BuildHistory")
	var saved_sp: bool = sp.open if sp else false
	var saved_bh: bool = bh.open if bh else false
	if sp: sp.open = false
	if bh: bh.open = false
	check(lb.shown().size() == 4, "all four rows")
	lb.online_only = true
	check(lb.shown().size() == 2 and lb.shown()[0]["rank"] == 2, "online only: 2 rows, keeping overall rank")
	lb.online_only = false
	await get_tree().create_timer(0.3).timeout
	var pr: Rect2 = lb._view.get_global_rect()
	var vp := get_viewport().get_visible_rect().size
	check(pr.end.x <= vp.x + 0.5 and pr.position.x >= 0.0 and pr.end.y <= vp.y, "pane fits the screen %s" % pr)
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--shot-out="):
			get_viewport().get_texture().get_image().save_png(a.trim_prefix("--shot-out="))
	lb.open = saved[0]; lb.online_only = saved[1]
	if sp: sp.open = saved_sp
	if bh: bh.open = saved_bh
	print("FAILED %d" % fails if fails > 0 else "ALL PASS")
	get_tree().quit(1 if fails > 0 else 0)
