extends SceneTree
## Crowd control rules, offline:
##   godot --headless --path . --script scripts/dev/test_control_offline.gd
var fails := 0

func check(ok: bool, what: String) -> void:
	print(("  ok   " if ok else "  FAIL ") + what)
	if not ok: fails += 1

func _init() -> void:
	var owned := ["cleave_whirl", "cleave_heavy", "cleave_stagger", "bolt_swift", "bolt_heavy", "bolt_chill", "blast_swift", "blast_heavy"]
	# Sockets: replace the one non-pinned augment, keep the pinned one.
	var ch := CrowdControl.socket_changes({"cleave": ["cleave_whirl", "cleave_heavy"], "bolt": ["bolt_swift", "bolt_heavy"], "blast": ["blast_swift", "blast_heavy"]}, owned)
	check(ch.size() == 2, "two changes (cleave, bolt): %s" % [ch])
	check(ch.any(func(c): return c == {"skillId": "cleave", "slot": 1, "augmentId": "cleave_stagger"}), "Stagger replaces Heavy on Sweep")
	check(ch.any(func(c): return c == {"skillId": "bolt", "slot": 1, "augmentId": "bolt_chill"}), "Chill replaces Heavy on Packet")
	check(not ch.any(func(c): return c["skillId"] == "blast"), "Burst left to the optimiser")
	check(CrowdControl.socket_changes({"cleave": ["cleave_stagger", "cleave_whirl"], "bolt": ["bolt_chill", "bolt_swift"]}, owned).is_empty(), "nothing to do when pinned (any order)")
	check(CrowdControl.socket_changes({"cleave": ["cleave_whirl", "cleave_heavy"]}, ["cleave_whirl", "cleave_heavy"]).is_empty(), "no change for an augment we don't own")
	check(CrowdControl.socket_changes({"cleave": ["cleave_heavy", "cleave_leech"]}, owned).size() == 1, "one change per call per skill")
	# Stagger decision. Elite 1.3 tiles away, swing lands in 18 ticks.
	var you := {"id": "p1", "x": 10.0, "y": 10.0}
	var el := {"id": "e1", "kind": "monster", "rank": "elite", "x": 11.3, "y": 10.0, "radius": 0.5, "mods": [], "windup": {"targetId": "p1", "landsAt": 118.0, "attackId": "strike"}}
	var lethal := func(_m): return true
	var t := CrowdControl.stagger_target(you, [el], {}, 100.0, 2.5, 9.0, 0.0, lethal)
	check(str(t.get("id")) == "e1", "Stagger an elite winding up at 1.3 tiles with 0.6 s left")
	check(CrowdControl.stagger_target(you, [el], {}, 108.0, 2.5, 9.0, 0.0, lethal).is_empty(), "too late with 10 ticks left (needs 9 + 3)")
	check(CrowdControl.stagger_target(you, [el], {}, 100.0, 2.5, 9.0, 8.0, lethal).is_empty(), "too late while we're still busy 8 ticks")
	check(CrowdControl.stagger_target(you, [el], {"e1": 500.0}, 100.0, 2.5, 9.0, 0.0, lethal).is_empty(), "not while it's stun-immune")
	var far := el.duplicate(true); far["x"] = 13.5
	check(CrowdControl.stagger_target(you, [far], {}, 100.0, 2.5, 9.0, 0.0, lethal).is_empty(), "not outside the Sweep circle (3.5 tiles)")
	var other := el.duplicate(true); other["windup"]["targetId"] = "p2"
	check(CrowdControl.stagger_target(you, [other], {}, 100.0, 2.5, 9.0, 0.0, lethal).is_empty(), "not a swing at someone else")
	check(CrowdControl.stagger_target(you, [el], {}, 100.0, 2.5, 9.0, 0.0, func(_m): return false).is_empty(), "not a hit that can't kill us")
	# Stun tracking: immune until stateEndsAt + 4 s.
	var imm := {}
	CrowdControl.track_stuns([{"id": "e1", "kind": "monster", "mods": ["stunned"], "stateEndsAt": 130.0}], imm, 30.0, 100.0)
	check(is_equal_approx(float(imm.get("e1", 0)), 250.0), "stunned until 130 -> immune until 250")
	CrowdControl.track_stuns([], imm, 30.0, 251.0)
	check(imm.is_empty(), "immunity expires")
	# Slow target: elite after us, not slowed, Packet-able, within 8.
	var ch_el := {"id": "e2", "kind": "monster", "rank": "elite", "x": 16.0, "y": 10.0, "health": 5, "targetId": "p1", "mods": [], "actions": ["bolt"]}
	check(str(CrowdControl.slow_target(you, [ch_el], 8.0).get("id")) == "e2", "an unslowed elite closing at 6 tiles gets the Packet")
	var slowed := ch_el.duplicate(true); slowed["mods"] = ["slowed"]
	check(CrowdControl.slow_target(you, [slowed], 8.0).is_empty(), "not once it's slowed")
	var idle := ch_el.duplicate(true); idle["targetId"] = null
	check(CrowdControl.slow_target(you, [idle], 8.0).is_empty(), "not an elite that isn't after us")
	print("FAILED %d" % fails if fails > 0 else "ALL PASS")
	quit(1 if fails > 0 else 0)
