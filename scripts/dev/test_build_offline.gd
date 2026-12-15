extends SceneTree
## Offline unit test for Build (no network, safe while the live game runs):
##   godot --headless --path . --script scripts/dev/test_build_offline.gd

var fails := 0

func check(ok: bool, what: String) -> void:
	print(("  ok   " if ok else "  FAIL ") + what)
	if not ok:
		fails += 1

func _init() -> void:
	var cat_skills := [
		{"id": "attack", "damageMultiplier": 1, "windupTicks": 9, "recoveryTicks": 6, "cooldownTicks": 0},
		{"id": "bolt", "damageMultiplier": 1.2, "windupTicks": 6, "recoveryTicks": 6, "cooldownTicks": 30},
		{"id": "blast", "damageMultiplier": 1.5, "windupTicks": 9, "recoveryTicks": 9, "cooldownTicks": 180},
		{"id": "cleave", "damageMultiplier": 1.3, "windupTicks": 9, "recoveryTicks": 6, "cooldownTicks": 90},
	]
	var skills := [
		{"id": "attack", "cooldownTicks": 0, "augments": []},
		{"id": "bolt", "cooldownTicks": 30, "augments": []},
		{"id": "blast", "cooldownTicks": 180, "augments": []},
		{"id": "cleave", "cooldownTicks": 90, "augments": []},
	]
	var stats := {"damageMin": 100.0, "damageMax": 140.0, "attackSpeed": 1.0, "critChance": 5.0, "critMultiplier": 150.0,
		"cooldownRecovery": 100.0, "areaSize": 100.0, "maxHealth": 200.0, "armour": 20.0,
		"meleeDamage": 0.0, "projectileDamage": 0.0, "areaDamage": 0.0}

	print("dps model")
	var base := Build.dps(stats, skills, cat_skills)
	check(base > 0.0, "baseline dps positive (%.1f)" % base)
	var s2 := stats.duplicate(); s2["damageMin"] = 200.0; s2["damageMax"] = 280.0
	check(Build.dps(s2, skills, cat_skills) > base * 1.9, "doubling weapon damage ~doubles dps")
	var s3 := stats.duplicate(); s3["attackSpeed"] = 9.0
	var s3c := Build.with_item(s3, {}, null, {"slot": "ring", "affixes": []})
	check(float(s3c["attackSpeed"]) <= 3.0, "attack speed capped at 3 after with_item")
	var s4 := stats.duplicate(); s4["critChance"] = 50.0; s4["critMultiplier"] = 250.0
	check(Build.dps(s4, skills, cat_skills) > base * 1.5, "crit chance and multiplier raise dps")

	print("equip choice")
	var equipment := {"weapon": {"id": "w0", "slot": "weapon", "affixes": [], "lines": ["80 to 112 damage"]}, "head": null, "body": null, "feet": null, "ring": null}
	var dmg_ring := {"id": "r1", "slot": "ring", "affixes": [{"id": "damage", "value": 20}], "lines": ["+20% damage"]}
	var life_ring := {"id": "r2", "slot": "ring", "affixes": [{"id": "life", "value": 30}], "lines": ["+30 maximum health"], "upgrade": true}
	var inv := {"equipment": equipment, "bag": [life_ring, dmg_ring]}
	var pick := Build.best_equip(stats, skills, cat_skills, inv)
	check(not pick.is_empty() and pick["item"]["id"] == "r1", "damage ring beats a life ring that the server flags as an upgrade")
	var junk := {"id": "r3", "slot": "ring", "affixes": [{"id": "mana", "value": 10}], "lines": ["+10 maximum mana"]}
	check(Build.best_equip(stats, skills, cat_skills, {"equipment": equipment, "bag": [junk]}).is_empty(), "a mana ring is not worth equipping (below MIN_GAIN)")
	var big_axe := {"id": "w2", "slot": "weapon", "affixes": [], "lines": ["200 to 300 damage"]}
	var pickw := Build.best_equip(stats, skills, cat_skills, {"equipment": equipment, "bag": [big_axe]})
	check(not pickw.is_empty() and pickw["gain"] > 2.0, "a much bigger weapon is a big gain (%.2f)" % float(pickw.get("gain", 0)))

	print("level-aware damage")
	# Gear +% damage multiplies the level bonus (it doesn't pool with it).
	var ring25 := {"id": "r3", "slot": "ring", "affixes": [{"id": "damage", "value": 25}], "lines": []}
	var ns := Build.with_item(stats, equipment, null, ring25)
	check(absf(float(ns["damageMin"]) - 125.0) < 0.5, "+25%% gear damage on a level bonus gives 125 (got %.1f)" % float(ns["damageMin"]))
	# Live, 2026-12-14: level 77, Grim war axe (101461 base), Arrow mail's +136% worn.
	var arrow := {"id": "b1", "slot": "body", "affixes": [{"id": "projectile_damage", "value": 158}, {"id": "damage", "value": 136}], "lines": ["59995 armour"]}
	var grimb := {"id": "b2", "slot": "body", "affixes": [{"id": "melee_damage", "value": 174}, {"id": "crit_chance", "value": 7}, {"id": "projectile_damage", "value": 149}], "lines": ["218531 armour"]}
	var live_eq := {"weapon": {"id": "w9", "slot": "weapon", "affixes": [], "lines": ["101461 to 156094 damage"]}, "body": arrow}
	var live := stats.duplicate(); live["damageMin"] = 1149350.2; live["damageMax"] = 1768163.0
	live["projectileDamage"] = 440.0; live["critChance"] = 20.0; live["armour"] = 144683.0; live["maxHealth"] = 708.0; live["_threat_raw"] = 7.0e6
	var swapped := Build.with_item(live, live_eq, arrow, grimb)
	check(absf(float(swapped["damageMin"]) - 487012.8) < 5.0, "dropping +136%% matches the server's 487013 (got %.1f)" % float(swapped["damageMin"]))
	var live_eq_g := live_eq.duplicate(); live_eq_g["body"] = grimb
	var swapped_back := Build.with_item(swapped, live_eq_g, grimb, arrow)
	var v_arrow := Build.value(live, skills, cat_skills)
	var v_grim := Build.value(swapped, skills, cat_skills)
	check(v_arrow > v_grim and Build.value(swapped_back, skills, cat_skills) > v_grim, "Arrow beats Grim whichever is worn (no flip-flop)")

	print("uniques and sets")
	var bskills := [
		{"id": "attack", "cooldownTicks": 0, "augments": []},
		{"id": "bolt", "cooldownTicks": 15, "augments": ["bolt_heavy"]},
		{"id": "blast", "cooldownTicks": 180, "augments": []},
		{"id": "cleave", "cooldownTicks": 90, "augments": []},
	]
	var storm := {"id": "u1", "slot": "ring", "rarity": "unique", "grants": "bolt_chain",
		"affixes": [{"id": "projectile_damage", "value": 30}, {"id": "crit_chance", "value": 8}], "lines": []}
	var plain := {"id": "r4", "slot": "ring", "affixes": [{"id": "projectile_damage", "value": 30}, {"id": "crit_chance", "value": 8}], "lines": []}
	var g_storm := Build.item_gain(stats, bskills, cat_skills, {"equipment": equipment, "bag": []}, storm)
	var g_plain := Build.item_gain(stats, bskills, cat_skills, {"equipment": equipment, "bag": []}, plain)
	check(g_storm > g_plain * 1.2, "Stormcaller's granted Chain counts (%.2f vs %.2f)" % [g_storm, g_plain])
	var rg := Build.regrant(bskills, {}, {"ring": storm})
	check("bolt_chain" in rg[1]["augments"] and rg[1]["augments"].size() == 2, "regrant adds Chain to Packet once")
	check(not "bolt_chain" in Build.regrant(rg, {"ring": storm}, {})[1]["augments"], "regrant removes it when unequipped")
	# Combination: two pieces only pay together (crit chance + crit damage).
	var cc := {"id": "h1", "slot": "head", "affixes": [{"id": "crit_chance", "value": 60}], "lines": []}
	var cm := {"id": "f1", "slot": "feet", "affixes": [{"id": "crit_multi", "value": 300}], "lines": []}
	var bs := Build.best_set(stats, skills, cat_skills, equipment, [cc, cm])
	check(bs["equipment"].get("head") == cc and bs["equipment"].get("feet") == cm, "set scoring wears both halves of a combo")
	var inv_u := {"equipment": equipment, "bag": [storm], "sockets": {"bolt": ["bolt_heavy", null]}, "augments": ["bolt_heavy", "bolt_chain", "bolt_swift"]}
	var eq_u := equipment.duplicate(); eq_u["ring"] = storm
	inv_u["equipment"] = eq_u
	var cat_augs_u := [{"id": "bolt_heavy", "skillId": "bolt"}, {"id": "bolt_chain", "skillId": "bolt"}, {"id": "bolt_swift", "skillId": "bolt"}]
	var ch_u := Build.best_sockets(stats, bskills, cat_skills, inv_u, cat_augs_u)
	check(ch_u.size() == 1 and ch_u[0]["augmentId"] == "bolt_swift", "granted Chain isn't socketed again; Swift fills the slot: %s" % [ch_u])

	print("sockets")
	var aug_cat := [
		{"id": "bolt_heavy", "skillId": "bolt"}, {"id": "bolt_chain", "skillId": "bolt"}, {"id": "bolt_swift", "skillId": "bolt"},
	]
	var inv2 := {"equipment": equipment, "bag": [], "augments": ["bolt_heavy", "bolt_chain"],
		"sockets": {"bolt": [null], "blast": [null], "cleave": [null]}}
	var ch := Build.best_sockets(stats, skills, cat_skills, inv2, aug_cat)
	check(ch.size() == 1 and ch[0]["augmentId"] == "bolt_heavy" and ch[0]["skillId"] == "bolt", "one bolt socket takes Heavy over Chain: " + str(ch))

	var inv3 := {"equipment": equipment, "bag": [], "augments": ["bolt_heavy", "bolt_chain"],
		"sockets": {"bolt": ["bolt_heavy"]}}
	check(Build.best_sockets(stats, skills, cat_skills, inv3, aug_cat).is_empty(), "already-best socket: no change (no churn)")
	var inv4 := {"equipment": equipment, "bag": [], "augments": ["dash_long", "dash_strike"],
		"sockets": {"dash": ["dash_long"]}}
	var dash_cat := [{"id": "dash_long", "skillId": "dash"}, {"id": "dash_strike", "skillId": "dash"}, {"id": "dash_reset", "skillId": "dash"}]
	var inv4b := {"equipment": equipment, "bag": [], "augments": ["dash_long", "dash_strike", "dash_reset"], "sockets": {"dash": ["dash_strike", "dash_long"]}}
	var ch4 := Build.best_sockets(stats, skills, cat_skills, inv4b, dash_cat)
	check(ch4.size() == 1 and ch4[0]["slot"] == 1 and ch4[0]["augmentId"] == "dash_reset", "Jump: Momentum replaces Long, Strike stays: " + str(ch4))
	var inv4c := {"equipment": equipment, "bag": [], "augments": ["dash_long", "dash_strike", "dash_reset"], "sockets": {"dash": ["dash_reset", "dash_strike"]}}
	check(Build.best_sockets(stats, skills, cat_skills, inv4c, dash_cat).is_empty(), "Jump already Momentum+Strike: no change")
	var swift_skills := skills.duplicate(true)
	swift_skills[1]["augments"] = ["bolt_swift"]
	swift_skills[1]["cooldownTicks"] = 18
	var back := Build._with_augments(swift_skills, "bolt", ["bolt_heavy"])
	check(absf(float(back[1]["cooldownTicks"]) - 30.0) < 0.01, "swapping Swift out restores Bolt's cooldown (%.1f)" % float(back[1]["cooldownTicks"]))
	var inv5 := {"equipment": equipment, "bag": [], "augments": ["bolt_heavy", "bolt_chain"], "sockets": {"bolt": ["bolt_chain", null]}}
	var ch5 := Build.best_sockets(stats, skills, cat_skills, inv5, aug_cat)
	check(ch5.size() == 1 and ch5[0]["slot"] == 1 and ch5[0]["augmentId"] == "bolt_heavy", "second socket filled, first kept in place: " + str(ch5))

	# Hits-to-die: below 3 of the biggest hits, health outweighs a little damage.
	var hs := {"maxHealth": 548.0, "armour": 5635.0, "_threat_raw": 21425.0}
	check(absf(Build.hits_to_die(hs) - 1.47) < 0.02, "hits_to_die at depth 56: %.2f" % Build.hits_to_die(hs))
	var tank := hs.duplicate(); tank["maxHealth"] = 643.0
	check(Build.hits_to_die(tank) > Build.hits_to_die(hs), "more health, more hits")
	var safe := hs.duplicate(); safe["_threat_raw"] = 0.0
	check(Build.hits_to_die(safe) == INF, "no threat known: no penalty")
	var b0 := stats.duplicate(); b0["maxHealth"] = 548.0; b0["armour"] = 5635.0; b0["_threat_raw"] = 21425.0
	var b1 := b0.duplicate(); b1["maxHealth"] = 643.0; b1["damageMin"] = float(b0["damageMin"]) * 0.9; b1["damageMax"] = float(b0["damageMax"]) * 0.9
	var sk: Array = [{"id": "bolt", "usable": true, "cooldownTicks": 30, "augments": []}]
	var csk: Array = [{"id": "bolt", "damageMultiplier": 1.2, "windupTicks": 6, "recoveryTicks": 6, "cooldownTicks": 30, "tags": ["projectile"]}]
	check(Build.value(b1, sk, csk) > Build.value(b0, sk, csk), "+95 life beats 10% damage when 2 hits kill")
	b0["_threat_raw"] = 0.0; b1["_threat_raw"] = 0.0
	check(Build.value(b1, sk, csk) < Build.value(b0, sk, csk), "...but not when nothing hits that hard")

	print("one-shot regime")
	# Depth ~96 (2026-12-14 logs): ~4.5K after 231K armour, so ~10M raw; 1,250 health.
	var g0 := stats.duplicate(); g0["maxHealth"] = 1250.0; g0["armour"] = 169376.0; g0["_threat_raw"] = 10.4e6
	check(Build.one_shot(g0), "1,250 health at 169K armour is one-shot (%.2f hits)" % Build.hits_to_die(g0))
	check(not Build.one_shot(hs), "depth 56 build survives a hit: not one-shot")
	var g1 := g0.duplicate(); g1["maxHealth"] = 1700.0  # +450 health...
	var g2 := g0.duplicate(); g2["damageMin"] = float(g0["damageMin"]) * 1.1; g2["damageMax"] = float(g0["damageMax"]) * 1.1  # ...or +10% damage
	check(Build.value(g2, sk, csk) > Build.value(g1, sk, csk), "one-shot: +10% damage beats +450 health")
	check(is_equal_approx(Build.value(g1, sk, csk), Build.value(g0, sk, csk)), "one-shot: health below the hit is worth nothing")
	var g3 := g0.duplicate(); g3["armour"] = 400000.0
	check(is_equal_approx(Build.value(g3, sk, csk), Build.value(g0, sk, csk)), "one-shot: armour that still can't stop the hit is worth nothing")
	var g4 := g0.duplicate(); g4["maxHealth"] = 13000.0  # survives one hit
	check(Build.value(g4, sk, csk) > Build.value(g0, sk, csk), "...but reaching a survived hit still counts")
	var gc := g0.duplicate(); gc["critChance"] = 35.0; gc["critMultiplier"] = 512.0
	var gc0 := g0.duplicate(); gc0["critChance"] = 13.0; gc0["critMultiplier"] = 512.0
	var gl := gc0.duplicate(); gl["maxHealth"] = 1465.0; gl["lifeOnHit"] = 23.0
	check(Build.value(gc, sk, csk) > Build.value(gl, sk, csk), "one-shot: +22% crit chance beats +215 health and leech")

	print("build dial")
	var tp := "user://build_dial_test.cfg"
	DirAccess.remove_absolute(ProjectSettings.globalize_path(tp))
	BuildDial.reset_for_test(tp)
	var p0 := BuildDial.params(0.0)
	check(is_equal_approx(p0["exp"], Build.SURVIVAL_EXPONENT) and is_equal_approx(p0["hits"], Build.HITS_TARGET), "dial 0 is the old fixed balance")
	var pd := BuildDial.params(1.0); var po := BuildDial.params(-1.0)
	check(is_equal_approx(pd["exp"], 0.8) and is_equal_approx(pd["hits"], 5.0) and is_equal_approx(po["exp"], 0.3) and is_equal_approx(po["hits"], 2.0), "dial ends are 0.3/2 hits and 0.8/5 hits")
	check(BuildDial.band(61) == 61 and BuildDial.band(65) == 61 and BuildDial.band(66) == 66 and BuildDial.band(1) == 1, "depth bands of 5 (61-65, 66-70)")
	BuildDial.on_death(67, "area")
	check(BuildDial.position(67) == 0.0, "burning-ground death leaves the dial alone")
	BuildDial.on_death(67, "")
	check(BuildDial.position(67) == 0.0, "unknown killer leaves the dial alone")
	BuildDial.on_death(67, "monster")
	check(is_equal_approx(BuildDial.position(67), BuildDial.STEP_DEATH), "hit death moves the band toward defence")
	check(BuildDial.position(61) == 0.0, "...and only that band")
	for i in 30:
		BuildDial.on_death(68, "monster")
	check(is_equal_approx(BuildDial.position(68), 1.0), "dial stops at +1")
	# Floors: 66 -> 67 clean is offence for band 66; a hit-death on the floor blocks it.
	BuildDial.reset_for_test(tp)
	BuildDial.on_depth(61); BuildDial.on_depth(62)
	check(is_equal_approx(BuildDial.position(61), -BuildDial.STEP_FLOOR), "clean floor clear steps toward offence")
	BuildDial.on_depth(63); BuildDial.on_death(63, "monster"); BuildDial.on_depth(61); BuildDial.on_depth(62)
	check(is_equal_approx(BuildDial.position(61), -BuildDial.STEP_FLOOR), "hit-death floor and checkpoint respawn don't count as clears")
	BuildDial.on_depth(0); BuildDial.on_depth(61)
	check(is_equal_approx(BuildDial.position(61), -BuildDial.STEP_FLOOR), "hub and back is not a clear")
	BuildDial.reset_for_test(tp)
	check(BuildDial.position(66) > 0.99, "dial survives a restart (file reload)")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(tp))
	BuildDial.reset_for_test(tp)
	# Ranking: +28% life for -10% damage loses at dial 0, wins at full defence.
	var c0 := stats.duplicate(); c0["maxHealth"] = 548.0; c0["armour"] = 5635.0
	var c1 := c0.duplicate(); c1["maxHealth"] = 700.0; c1["damageMin"] = float(c0["damageMin"]) * 0.9; c1["damageMax"] = float(c0["damageMax"]) * 0.9
	check(Build.value(BuildDial.apply(c1.duplicate(), 61), sk, csk) < Build.value(BuildDial.apply(c0.duplicate(), 61), sk, csk), "dial 0: damage set wins")
	for i in 10:
		BuildDial.on_death(61, "monster")
	check(Build.value(BuildDial.apply(c1.duplicate(), 61), sk, csk) > Build.value(BuildDial.apply(c0.duplicate(), 61), sk, csk), "dial +1: life set wins")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(tp))
	print("FAILED %d" % fails if fails > 0 else "ALL PASS")
	quit(1 if fails > 0 else 0)
