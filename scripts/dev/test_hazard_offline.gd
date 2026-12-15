extends SceneTree
## Offline geometry test for Game hazard helpers:
##   godot --headless --path . --script scripts/dev/test_hazard_offline.gd
var fails := 0
func check(ok: bool, what: String) -> void:
	print(("  ok   " if ok else "  FAIL ") + what)
	if not ok: fails += 1
func _init() -> void:
	var G = Geom
	var circle := {"shape": "circle", "x": 5.0, "y": 5.0, "radius": 2.0}
	check(G.shape_contains(circle, Vector2(6, 5)), "inside circle")
	check(not G.shape_contains(circle, Vector2(8, 5)), "outside circle")
	check(G.shape_contains(circle, Vector2(7.4, 5), 0.5), "circle margin")
	var cone := {"shape": "cone", "x": 0.0, "y": 0.0, "facing": 0.0, "angle": 90, "range": 3.0}
	check(G.shape_contains(cone, Vector2(2, 0.5)), "inside cone")
	check(not G.shape_contains(cone, Vector2(-2, 0)), "behind cone")
	check(not G.shape_contains(cone, Vector2(1, 2.5)), "beside cone")
	var line := {"shape": "line", "x": 0.0, "y": 0.0, "facing": PI / 2, "length": 4.0, "width": 1.0}
	check(G.shape_contains(line, Vector2(0.2, 3)), "inside line")
	check(not G.shape_contains(line, Vector2(1.5, 3)), "beside line")
	print("FAILED %d" % fails if fails > 0 else "ALL PASS")
	quit(1 if fails > 0 else 0)
