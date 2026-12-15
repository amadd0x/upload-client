extends Node
## Offline test for the autopilot's way back (trail) when an archer corners us.
## Never connects:
##   DUNGEON_TOKEN=x DUNGEON_URL=ws://127.0.0.1:9/ godot --headless --path . -- --test=trail_offline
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
	# A corridor (x 1-8, rows 5-6) into a room (x 9-22, rows 1-10).
	var rows: Array[String] = []
	for y in 12:
		var r := ""
		for x in 24:
			var open := (x >= 9 and x <= 22 and y >= 1 and y <= 10) or (x >= 1 and x <= 8 and (y == 5 or y == 6))
			r += "." if open else "#"
		rows.append(r)
	Game.catalogue = {"tiles": [{"code": ".", "walk": true, "h": 0}, {"code": "#", "walk": false, "h": 0}],
		"rules": {"monsterGrowthPerLevel": 1.15, "playerRadius": 0.4},
		"monsters": [{"id": "skeleton", "speed": 4, "attacks": [{"id": "strike", "kind": "melee", "range": 1.4, "damageMax": 10, "windupTicks": 18, "shape": null}]},
			{"id": "archer", "speed": 3.5, "attacks": [{"id": "shot", "kind": "ranged", "range": 7, "damageMax": 9, "shape": null}]}]}
	Game._tile_defs = {".": {"code": ".", "walk": true, "h": 0}, "#": {"code": "#", "walk": false, "h": 0}}
	Game.room = {"roomId": "r1", "name": "Test", "mode": "ranked"}
	Game.tiles = rows
	Game.welcome = {"tickRate": 30}
	var you := {"id": "p1", "kind": "player", "x": 2.5, "y": 5.5, "radius": 0.35, "health": 700, "maxHealth": 700, "state": "moving"}
	Game.snapshot = {"roomId": "r1", "tick": 1000, "you": you, "entities": [you]}
	Game._entity_by_id = {"p1": you}
	ap._idle = []
	# Walk in along the corridor and into the room: crumbs every tile.
	for i in 11:
		you["x"] = 2.5 + i
		ap._now += 0.2
		ap._note_trail(you)
	check(ap._trail.size() == 11, "a crumb per tile walked (%d)" % ap._trail.size())
	# An archer wakes and targets us: no more crumbs while it's on us.
	var archer := {"id": "m1", "kind": "monster", "type": "archer", "rank": "normal", "level": 120, "x": 17.0, "y": 7.0,
		"radius": 0.4, "state": "chasing", "targetId": "p1", "windup": null}
	Game.snapshot["entities"] = [you, archer]
	you["x"] = 14.5
	ap._note_trail(you)
	check(ap._trail.size() == 11, "no crumbs in a close fight")
	for k in 6:  # kite 9 tiles off, a step at a time, the archer close behind: the trail stays
		you["x"] = 14.5 + 1.5 * (k + 1)
		archer["x"] = float(you["x"]) - 3.0
		ap._note_trail(you)
	archer["x"] = 17.0
	check(ap._trail.size() == 11, "kiting far from the last crumb keeps the trail (%d)" % ap._trail.size())
	# Straight away from the archer at (15, 6) heads for the room's bottom-right;
	# the way back is west. The escape leans west.
	var me := Vector2(15.0, 6.0)
	var from := Vector2(12.0, 3.0)
	Game.snapshot["entities"] = [you]  # just the lean: nothing else on us
	var saved: Array = ap._trail
	ap._trail = []
	ap._now += 1.0
	var plain: Vector2 = ap._escape_point(me, from, 1.5, 4.0)
	ap._trail = saved
	ap._now += 1.0
	var leaned: Vector2 = ap._escape_point(me, from, 1.5, 4.0)
	Game.snapshot["entities"] = [you, archer]
	check(plain != Vector2.INF and leaned != Vector2.INF, "both find an escape (%s, %s)" % [plain, leaned])
	check(leaned.distance_to(from) >= me.distance_to(from) + 0.9, "the leaned escape still gets farther away")
	check(leaned.x < plain.x - 0.3, "it leans toward the way back (x %.1f < %.1f)" % [leaned.x, plain.x])
	# Cornered at the bottom-right with the archer 5 tiles off: no straight
	# step clears its reach, but the corridor does.
	me = Vector2(21.6, 9.6)
	var spot: Vector2 = ap._trail_spot(me, [archer])
	check(spot != Vector2.INF, "a fall-back spot on the way in (%s)" % spot)
	check(spot.distance_to(Vector2(17, 7)) >= Game.reach_of(archer) + 1.0, "outside the archer's reach + 1 (%.1f)" % spot.distance_to(Vector2(17, 7)))
	check(spot.x <= 9.0, "it's back toward the corridor (x %.1f)" % spot.x)
	# The newest such spot: as the archer moves off, a nearer crumb will do.
	archer["x"] = 21.0
	archer["y"] = 2.0
	me = Vector2(21.6, 9.6)
	var nearer: Vector2 = ap._trail_spot(me, [archer])
	check(nearer != Vector2.INF and nearer.x > spot.x, "newest clear crumb first (%.1f > %.1f)" % [nearer.x, spot.x])
	# A sleeping monster near the corridor: don't fall back into its notice range.
	var sleeper := {"id": "m2", "kind": "monster", "type": "archer", "x": 4.0, "y": 5.5, "state": "idle", "targetId": null}
	archer["x"] = 17.0
	archer["y"] = 7.0
	ap._idle = [sleeper]
	var woke: Vector2 = ap._trail_spot(me, [archer])
	check(woke != Vector2.INF and woke.distance_to(Vector2(17, 7)) >= Game.reach_of(archer) + 1.0,
		"every clear crumb is by a sleeper: still fall back, waking one beats dying (%s)" % woke)
	check(woke.x > 6.0, "and not all the way back: the nearest good spot (x %.1f)" % woke.x)
	archer["x"] = 9.0
	archer["y"] = 5.5
	check(ap._trail_spot(me, [archer]) == Vector2.INF, "archer in the corridor: no crumb beats standing here")
	ap._idle = []
	# A chasing elite Skeleton (run 8): step out to where a Packet is safe
	# (hit_risk clears), not just out of its reach, and straight away: leaning
	# toward the trail orbited a crumb for minutes without a shot.
	var elite := {"id": "m3", "kind": "monster", "type": "skeleton", "rank": "elite", "level": 120, "x": 15.0, "y": 6.0,
		"radius": 0.4, "state": "chasing", "targetId": "p1", "windup": null, "mods": []}
	you["x"] = 18.0
	you["y"] = 6.0
	Game.snapshot["entities"] = [you, elite]
	me = Vector2(18.0, 6.0)
	var clear: float = ap._cast_clear_dist(me, elite, 12.0)
	check(clear > Game.reach_of(elite) + 1.0, "cast-safe distance %.2f is well past its reach %.2f" % [clear, Game.reach_of(elite)])
	check(Game.hit_risk(Vector2(15.0 + clear, 6.0), 12.0).is_empty(), "and a Packet there is allowed")
	ap._now += 1.0
	var straight: Vector2 = ap._escape_point(me, Vector2(15, 6), 2.0, 4.0, false, false, false)
	check(straight != Vector2.INF and absf(straight.y - 6.0) < 0.01, "no lean: straight away from a melee chaser (%s)" % straight)
	# Elite to the west, archer to the east (run 11): stepping out from the
	# elite must not walk us deeper into the archer's reach.
	var archer2 := {"id": "m4", "kind": "monster", "type": "archer", "rank": "normal", "level": 120, "x": 21.5, "y": 6.0,
		"radius": 0.4, "state": "chasing", "targetId": "p1", "windup": null, "mods": []}
	Game.snapshot["entities"] = [you, elite, archer2]
	you["health"] = 100
	ap._now += 1.0
	var both: Vector2 = ap._escape_point(me, Vector2(15, 6), 2.0, 4.0, false, false, false)
	check(both != Vector2.INF and both.distance_to(Vector2(21.5, 6)) >= me.distance_to(Vector2(21.5, 6)) - 0.2,
		"escape from the elite doesn't close on the archer (%s)" % both)
	Game.snapshot["entities"] = [you, elite]
	# Breaking off from a swarm: a crumb well clear of all of them.
	elite["x"] = 20.0  # both ahead of us, the way back open
	var far: Vector2 = ap._trail_spot(Vector2(18, 6), [elite, archer2], ap.SWARM_CLEAR)
	check(far != Vector2.INF and ap._clearance(far, [elite, archer2]) >= 3.0, "swarm fall-back well clear (%s, %.1f)" % [far, ap._clearance(far, [elite, archer2]) if far != Vector2.INF else -1.0])
	# Only behind us: standing mid-trail, a crumb ahead of us never counts.
	var mid := Vector2(8.5, 5.5)
	var ahead_archer := {"id": "m5", "kind": "monster", "type": "archer", "x": 3.0, "y": 5.5, "radius": 0.4, "state": "chasing", "targetId": "p1"}
	var sp: Vector2 = ap._trail_spot(mid, [ahead_archer])
	check(sp == Vector2.INF or sp.x <= 8.5, "no crumb ahead of us on the trail (%s)" % sp)
	# A melee elite on the trail behind us: nothing past it.
	var blocker := {"id": "m6", "kind": "monster", "type": "skeleton", "rank": "elite", "x": 6.0, "y": 5.5, "radius": 0.4, "state": "chasing", "targetId": "p1"}
	var sb: Vector2 = ap._trail_spot(Vector2(10.5, 5.5), [blocker])
	check(sb == Vector2.INF or sb.x > 6.0, "never past a melee foe on the trail (%s)" % sb)
	# The way back blocked: an open spot in the room instead, clear of both.
	var saved_trail: Array = ap._trail
	ap._trail = []
	var blk := {"id": "m8", "kind": "monster", "type": "skeleton", "rank": "elite", "x": 12.0, "y": 5.5, "radius": 0.4, "state": "chasing", "targetId": "p1"}
	var op: Vector2 = ap._open_spot(Vector2(14.0, 5.5), [blk])
	check(op != Vector2.INF and ap._clearance(op, [blk]) >= 4.0, "open spot away from a blocker (%s)" % op)
	ap._trail = saved_trail
	# Pulling an archer: stand outside its 7.6 reach, inside Packet's 8.
	var pd: float = ap._pull_dist(archer)
	check(pd > Game.reach_of(archer) and pd < 8.0, "archer pull distance %.2f: outside its reach, in Packet range" % pd)
	check(ap._pull_dist(elite) == ap.PULL_DIST, "melee pulls keep PULL_DIST")
	# A monster on us but far off (an archer across the room): keep dropping crumbs.
	var far_one := {"id": "m7", "kind": "monster", "type": "archer", "x": 2.0, "y": 1.0, "state": "chasing", "targetId": "p1"}
	ap._trail = [Vector2(12.5, 5.5)]
	Game.snapshot["entities"] = [you, far_one]
	you["x"] = 14.0
	you["y"] = 5.5
	ap._note_trail(you)
	check(ap._trail.size() == 2, "a monster on us 12 tiles off doesn't stop the trail")
	# A new room starts a new trail; so does a respawn far from the last crumb.
	you["x"] = 2.5
	you["y"] = 5.5
	Game.room = {"roomId": "r2", "name": "Next", "mode": "ranked"}
	Game.snapshot["roomId"] = "r2"
	Game.snapshot["entities"] = [you]
	ap._note_trail(you)
	check(ap._trail.size() == 1, "new room, new trail")
	you["x"] = 2.5
	you["y"] = 5.5
	you["x"] = 12.0
	ap._note_trail(you)
	check(ap._trail.size() == 2, "a 9.5-tile Jump keeps the trail (%d)" % ap._trail.size())
	print("trail_offline: %s" % ("PASS" if fails == 0 else "FAIL (%d)" % fails))
	get_tree().quit(0 if fails == 0 else 1)
