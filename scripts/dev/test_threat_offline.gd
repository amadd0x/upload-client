extends Node
## Offline test for Game.wire_point and Game.hit_risk. Never connects:
##   DUNGEON_TOKEN=x DUNGEON_URL=ws://127.0.0.1:9/ godot --headless --path . -- --test=threat_offline
var world: Node2D
var hud: Node
var fails := 0
func check(ok: bool, what: String) -> void:
	print(("  ok   " if ok else "  FAIL ") + what)
	if not ok: fails += 1

func _ready() -> void:
	var G = load("res://scripts/state/game_state.gd").new()
	# Rounding never crosses a tile edge (the overnight 54k-warning loop).
	for p in [Vector2(9.32, 17.998), Vector2(3.999, 4.0), Vector2(2.004, 7.996)]:
		var w: Vector2 = G.wire_point(p)
		check(floor(w.x) == floor(p.x) and floor(w.y) == floor(p.y) and w.distance_to(p) < 0.02, "wire_point %s -> %s" % [p, w])
	G.catalogue = {"rules": {"monsterGrowthPerLevel": 1.15, "playerRadius": 0.4},
		"monsters": [{"id": "skeleton", "speed": 4, "attacks": [{"id": "strike", "kind": "melee", "range": 1.4, "damageMax": 10, "shape": null}]},
			{"id": "archer", "speed": 3.5, "attacks": [{"id": "shot", "kind": "ranged", "range": 7, "damageMax": 9, "shape": null}]}],
		"skills": [{"id": "bolt", "windupTicks": 6, "recoveryTicks": 6}]}
	G.welcome = {"tickRate": 30}
	var you := {"id": "p1", "kind": "player", "x": 10.0, "y": 10.0, "health": 600, "stats": {"armour": 5635, "moveSpeed": 6}}
	var elite := {"id": "m1", "kind": "monster", "type": "skeleton", "rank": "elite", "level": 54, "x": 12.0, "y": 10.0, "radius": 0.4, "state": "chasing"}
	G.snapshot = {"tick": 1000, "you": you, "entities": [you, elite]}
	G.snapshot_ms = Time.get_ticks_msec()
	G._entity_by_id = {"p1": you, "m1": elite}
	var me := Vector2(10, 10)
	check(not G.hit_risk(me, 12).is_empty(), "chasing elite 2 tiles away: no casting")
	elite["state"] = "recovering"
	check(G.hit_risk(me, 12).is_empty(), "elite recovering: cast window")
	elite["state"] = "idle"
	check(G.hit_risk(me, 12).is_empty(), "elite asleep 2 tiles away: not a threat yet")
	elite["state"] = "winding_up"
	elite["windup"] = {"attackId": "strike", "targetId": "p1", "shape": null, "landsAt": 1018}
	check(not G.hit_risk(me, 12).is_empty(), "elite windup on us, in reach: no casting")
	elite["x"] = 14.0
	check(G.hit_risk(me, 12).is_empty(), "elite windup out of reach, cast ends before it lands: fine")
	# Its burning ground lands on us wherever we are: no cast may still root us then.
	elite["windup"]["landsAt"] = 1010
	check(not G.hit_risk(me, 12).is_empty(), "elite windup out of reach, lands mid-cast: no casting")
	elite["x"] = 30.0
	check(not G.hit_risk(me, 12).is_empty(), "elite windup 20 tiles away, lands mid-cast: no casting")
	elite["windup"]["shape"] = {"shape": "circle", "x": 30.0, "y": 10.0, "radius": 2.0}
	check(not G.hit_risk(me, 12).is_empty(), "shaped elite windup on us, lands mid-cast: no casting")
	elite["windup"]["targetId"] = "p9"
	check(G.hit_risk(me, 12).is_empty(), "elite winding up on someone else, far away: fine")
	elite["windup"] = {"attackId": "strike", "targetId": "p1", "shape": null, "landsAt": 1018}
	elite["x"] = 14.0
	# Normal archer: dangerous only when its hit could take most of our health.
	var archer := {"id": "m2", "kind": "monster", "type": "archer", "rank": "normal", "level": 54, "x": 15.0, "y": 10.0, "radius": 0.4,
		"state": "winding_up", "windup": {"attackId": "shot", "targetId": "p1", "shape": null, "landsAt": 1015}}
	G.snapshot["entities"] = [you, archer]
	var hit: float = G.max_hit(archer)
	check(hit > 200 and hit < 300, "archer max hit after armour %.0f (~260 observed)" % hit)
	check(G.hit_risk(me, 12).is_empty(), "archer at full health: ignore")
	you["health"] = 300
	check(not G.hit_risk(me, 12).is_empty(), "archer at 300 health: dodge first")
	# Depth 109 (2026-12-14): a normal Skeleton chasing us one-shots us. Casting
	# at 2.0 tiles roots us through its windup; at 4 tiles there's time.
	you["health"] = 716
	G.catalogue["monsters"][0]["attacks"][0]["windupTicks"] = 18
	G.catalogue["monsters"][0]["attacks"][0]["damageMax"] = 1e9
	var skel := {"id": "m3", "kind": "monster", "type": "skeleton", "rank": "normal", "level": 109, "x": 12.0, "y": 10.0, "radius": 0.4,
		"state": "chasing", "targetId": "p1"}
	G.snapshot["entities"] = [you, skel]
	check(not G.hit_risk(me, 12).is_empty(), "one-shot Skeleton chasing at 2 tiles: no casting")
	skel["x"] = 14.0
	check(G.hit_risk(me, 12).is_empty(), "...at 4 tiles: cast")
	skel["targetId"] = "p9"; skel["x"] = 12.0
	check(G.hit_risk(me, 12).is_empty(), "...chasing someone else: not ours to fear")
	# Mana in flight: Burst (25) then Packet (10) at 32 mana, before any snapshot
	# shows Burst's cost (counted not_enough_mana, depth 121, 2026-12-14).
	var sk_blast := {"id": "blast", "usable": true, "readyAt": 0, "cooldownTicks": 164, "manaCost": 25}
	var sk_bolt := {"id": "bolt", "usable": true, "readyAt": 0, "cooldownTicks": 27, "manaCost": 10}
	you["mana"] = 32
	you["skills"] = [sk_blast, sk_bolt]
	G.snapshot["you"] = you
	check(bool(G.skill("bolt")["usable"]), "32 mana: Packet usable")
	G.note_cast("blast")
	check(not bool(G.skill("bolt")["usable"]) and G.skill("bolt")["reason"] == "not_enough_mana", "Burst sent, not yet seen: Packet held (7 left)")
	sk_blast["readyAt"] = 1200  # a snapshot shows Burst registered...
	you["mana"] = 12            # ...with its cost already paid
	check(bool(G.skill("bolt")["usable"]), "Burst seen in a snapshot: reservation released, 12 mana pays for Packet")
	sk_blast["readyAt"] = 0; you["mana"] = 32
	G.note_cast("blast")
	G._mana_pending.erase("blast")  # what Net does when the server rejects it
	check(bool(G.skill("bolt")["usable"]), "Burst rejected: nothing spent, Packet usable")

	print("FAILED %d" % fails if fails > 0 else "ALL PASS")
	get_tree().quit(1 if fails > 0 else 0)
