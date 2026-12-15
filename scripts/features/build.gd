class_name Build
extends RefCounted
## Build optimiser (see docs/plans/build-optimiser.md). Pure functions, no network.
##
## HIT MODEL (verified against 615 logged non-crit hits, 100% inside the range):
##   hit = U(damageMin, damageMax) * skill.damageMultiplier * (1 + tagBonus/100) * augmentDamage
## `you.stats.damageMin/Max` already include level and `increased` damage, so we
## never apply those ourselves. Everything below is expected damage per second
## on a single target (area skills get a small multi-target factor).
##
## Everything takes plain dictionaries (a `you` snapshot block, an `inventory`
## message, the `catalogue`) so it can be unit-tested offline: scripts/dev/test_build_offline.gd

const TICKS_PER_S := 30.0
const MULTI_TARGET := {"blast": 2.3, "cleave": 1.5}       # enemies hit per cast (tools/damage_report.py, 2026-12-10)
const SURVIVAL_EXPONENT := 0.4                            # value = dps * ehp^exp (0.25 died too often)
## Packet-first build: how much each skill's damage counts. Melee is rarely used
## now the autopilot fights from range (Strike/Sweep only when cornered).
const SKILL_WEIGHT := {"attack": 0.15, "cleave": 0.35}
const SLOTS := ["weapon", "head", "body", "feet", "ring"]
## Playstyle picks the damage model can't score: Momentum (Jump resets on a kill)
## plus Strike (Jump damages along its line) make Jump the clearing engine.
const PREFERRED := {"dash": ["dash_reset", "dash_strike", "dash_long"]}
const HITS_TARGET := 3.0                                  # survive 3 of the biggest hits at this depth
const HITS_EXPONENT := 1.0
const MIN_GAIN := 1.03                                    # ignore swaps that gain < 3% (no churn)
const CAPS := {"attackSpeed": 3.0, "cooldownRecovery": 250.0, "areaSize": 200.0, "critChance": 75.0, "moveSpeed": 10.0}

## Skill -> stat keys holding its tag bonuses (percent, added).
const TAG_STATS := {
	"attack": ["meleeDamage"], "bolt": ["projectileDamage"],
	"blast": ["areaDamage"], "cleave": ["meleeDamage", "areaDamage"],
}
## Patch effects on the damage model. Source: SPEC section H augments table.
## dmg = more-damage multiplier, cd = cooldown multiplier, targets = extra enemies factor.
## (you.skills[].cooldownTicks already includes cooldown augments, so `cd` is only
## used when comparing hypothetical sockets.)
const AUGMENTS := {
	"bolt_heavy": {"dmg": 1.5}, "blast_heavy": {"dmg": 1.4}, "cleave_heavy": {"dmg": 1.4},
	"bolt_swift": {"cd": 0.6}, "blast_swift": {"cd": 0.6},
	"bolt_chain": {"targets": 1.3}, "blast_wide": {"targets": 1.2}, "cleave_whirl": {"targets": 1.2},
}
## Added stats an affix id maps to (mode "added"). `increased` ones are handled separately.
const ADDED := {
	"life": "maxHealth", "mana": "maxMana", "armour": "armour", "crit_chance": "critChance",
	"crit_multi": "critMultiplier", "cooldown": "cooldownRecovery", "area": "areaSize", "leech": "lifeOnHit",
	"melee_damage": "meleeDamage", "projectile_damage": "projectileDamage", "area_damage": "areaDamage",
}


## Expected damage per second of the loadout described by `stats` + `skills`.
## `skills` is you.skills (carries cooldownTicks/augments after gear); `cat_skills`
## is catalogue.skills (windup/recovery/damageMultiplier).
static func dps(stats: Dictionary, skills: Array, cat_skills: Array) -> float:
	var atk_speed := maxf(0.1, float(stats.get("attackSpeed", 1.0)))
	var crit_c := clampf(float(stats.get("critChance", 5)), 0.0, 75.0) / 100.0
	var crit_m := float(stats.get("critMultiplier", 150)) / 100.0
	var crit_factor := 1.0 + crit_c * (crit_m - 1.0)
	var avg := (float(stats.get("damageMin", 0)) + float(stats.get("damageMax", 0))) / 2.0

	var rows: Array = []  # {dmg_per_cast, cast_s, max_share}
	for cs in cat_skills:
		var id := String(cs.get("id", ""))
		if not TAG_STATS.has(id):
			continue
		var mult := float(cs.get("damageMultiplier", 1.0))
		var tag := 0.0
		for k in TAG_STATS[id]:
			tag += float(stats.get(k, 0))
		var aug_dmg := 1.0
		var targets := float(MULTI_TARGET.get(id, 1.0))
		var cd_ticks := 0.0
		var owned: Array = []
		for s in skills:
			if s.get("id") == id:
				owned = s.get("augments", [])
				cd_ticks = float(s.get("cooldownTicks", cs.get("cooldownTicks", 0)))
		for a in owned:
			var e: Dictionary = AUGMENTS.get(a, {})
			aug_dmg *= float(e.get("dmg", 1.0))
			targets *= float(e.get("targets", 1.0))
		var hit := avg * mult * (1.0 + tag / 100.0) * aug_dmg * crit_factor * targets * float(SKILL_WEIGHT.get(id, 1.0))
		var cast_s := (float(cs.get("windupTicks", 9)) + float(cs.get("recoveryTicks", 6))) / atk_speed / TICKS_PER_S
		var share := 1.0
		if cd_ticks > 0.0:
			share = minf(1.0, cast_s / (cd_ticks / TICKS_PER_S))
		rows.append({"dmg": hit, "cast_s": cast_s, "share": share})

	# Time-share rotation: best damage per cast-second first, each limited by cooldown.
	rows.sort_custom(func(a, b): return a.dmg / a.cast_s > b.dmg / b.cast_s)
	var free := 1.0
	var total := 0.0
	for r in rows:
		var take := minf(free, r.share)
		total += take * r.dmg / r.cast_s
		free -= take
		if free <= 0.0:
			break
	return total


## One hit of `id` with the current stats (the verified model). For tooltips.
## Returns {"min","max","avg","tag","aug","crit_chance","crit_mult"}.
static func skill_hit(stats: Dictionary, id: String, cat_skill: Dictionary, augments: Array) -> Dictionary:
	var mult := float(cat_skill.get("damageMultiplier", 1.0)) if cat_skill.get("damageMultiplier") != null else 0.0
	var tag := 0.0
	for k in TAG_STATS.get(id, []):
		tag += float(stats.get(k, 0))
	var aug := 1.0
	for a in augments:
		aug *= float(AUGMENTS.get(a, {}).get("dmg", 1.0))
	if id == "dash" and "dash_strike" in augments:
		mult = 0.8  # Strike: 80% damage along the line
	var k := mult * (1.0 + tag / 100.0) * aug
	var lo := float(stats.get("damageMin", 0)) * k
	var hi := float(stats.get("damageMax", 0)) * k
	return {"min": lo, "max": hi, "avg": (lo + hi) / 2.0, "tag": tag, "aug": aug,
		"crit_chance": clampf(float(stats.get("critChance", 5)), 0, 75), "crit_mult": float(stats.get("critMultiplier", 150))}


static func ehp(stats: Dictionary) -> float:
	var arm := float(stats.get("armour", 0))
	return float(stats.get("maxHealth", 100)) * (1.0 + arm / 100.0)


## Single score: damage weighted by durability. When `stats._threat_raw` (the
## strongest unshaped monster hit at this depth, before armour) is known, a
## build that dies to fewer than HITS_TARGET of them is scaled down in
## proportion: deaths come from 2-hit kills, and ehp^0.4 alone let damage
## affixes crowd out every life roll.
##
## One-shot regime: when the strongest hit kills us from full health anyway,
## health and armour buy nothing until they reach that hit. Durability is then
## scored as if we survived exactly one hit (htd = ehp / raw, so clamping ehp
## at raw makes the score flat below 1 hit and continuous above it), and the
## pick comes down to damage alone. Deep in the Descent (depth ~95+, 2026-12-14)
## the leader ran 875 health and pure damage gear and outscored us.
static func value(stats: Dictionary, skills: Array, cat_skills: Array) -> float:
	# `_surv_exp`/`_hits_target`: BuildDial's learned balance (defaults when absent).
	var durable := maxf(1.0, ehp(stats))
	var raw := float(stats.get("_threat_raw", 0))
	if raw > 0.0:
		durable = maxf(durable, raw)
	var v := dps(stats, skills, cat_skills) * pow(durable, float(stats.get("_surv_exp", SURVIVAL_EXPONENT)))
	var htd := maxf(1.0, hits_to_die(stats))
	var target := float(stats.get("_hits_target", HITS_TARGET))
	if htd < target:
		v *= pow(htd / target, HITS_EXPONENT)
	return v


## How many of the strongest hits at this depth we survive at full health (INF if unknown).
static func hits_to_die(stats: Dictionary) -> float:
	var raw := float(stats.get("_threat_raw", 0))
	if raw <= 0.0:
		return INF
	var hit := raw * 100.0 / (float(stats.get("armour", 0)) + 100.0)
	return float(stats.get("maxHealth", 100)) / maxf(1.0, hit)


## True when the strongest hit at this depth kills us from full health:
## health is then all-or-nothing, so healing and retreating don't help.
static func one_shot(stats: Dictionary) -> bool:
	return hits_to_die(stats) < 1.0


## Stats after swapping `candidate` into `slot` (replacing `current`, which may be null).
static func with_item(stats: Dictionary, equipment: Dictionary, current: Variant, candidate: Dictionary) -> Dictionary:
	var ne := equipment.duplicate()
	ne[String(candidate.get("slot", ""))] = candidate
	return with_set(stats, equipment, ne)


## Stats if `new_eq` (slot -> item or null) replaced the worn `equipment`.
static func with_set(stats: Dictionary, equipment: Dictionary, new_eq: Dictionary) -> Dictionary:
	var out := stats.duplicate()
	var old_aff := _sum_affixes(equipment)
	var new_aff := _sum_affixes(new_eq)
	# Gear `damage` affixes sum among themselves and MULTIPLY the level bonus
	# (damageMin = weaponMin * (1 + 0.05 * (level - 1)) * (1 + gear damage %)).
	# Verified live 2026-12-14: level 77, Grim war axe 101461 base, +136% worn
	# -> 1149350; without it 487013 (server: 487012.8). Pooling them with the
	# level bonus made every +% damage roll look ~5x weaker than it is.
	var d_dmg := (1.0 + float(new_aff.get("damage", 0)) / 100.0) / (1.0 + float(old_aff.get("damage", 0)) / 100.0)
	var as_old := float(old_aff.get("attack_speed", 0))
	var as_new := float(new_aff.get("attack_speed", 0))
	var d_as := (1.0 + as_new / 100.0) / (1.0 + as_old / 100.0)
	var d_base := 1.0
	var wa := _base_damage(equipment.get("weapon"))
	var wb := _base_damage(new_eq.get("weapon"))
	if wa > 0.0 and wb > 0.0:
		d_base = wb / wa
	out["damageMin"] = float(stats.get("damageMin", 0)) * d_dmg * d_base
	out["damageMax"] = float(stats.get("damageMax", 0)) * d_dmg * d_base
	out["attackSpeed"] = float(stats.get("attackSpeed", 1.0)) * d_as
	for id in ADDED:
		var key: String = ADDED[id]
		out[key] = float(out.get(key, 0)) + float(new_aff.get(id, 0)) - float(old_aff.get(id, 0))
	for slot in SLOTS:
		out["armour"] = float(out.get("armour", 0)) + _base_armour(new_eq.get(slot)) - _base_armour(equipment.get(slot))
	for k in CAPS:
		if out.has(k):
			out[k] = minf(float(out[k]), float(CAPS[k]))
	return out


## Unique Modules grant a Patch with no socket. `you.skills[].augments` may or may
## not list it, so: drop the grants of `old_eq`, add the grants of `new_eq`.
static func regrant(skills: Array, old_eq: Dictionary, new_eq: Dictionary) -> Array:
	var old_g := grants_of(old_eq)
	var new_g := grants_of(new_eq)
	var out: Array = []
	for s in skills:
		var augs: Array = (s.get("augments", []) as Array).duplicate()
		for g in old_g:
			if g in augs and not g in new_g:
				augs.erase(g)
		for g in new_g:
			if String(g).get_slice("_", 0) == String(s.get("id")) and not g in augs:
				augs.append(g)
		var c: Dictionary = s.duplicate()
		c["augments"] = augs
		out.append(c)
	return out


static func grants_of(eq: Dictionary) -> Array:
	var g: Array = []
	for slot in eq:
		var it = eq[slot]
		if it is Dictionary and it.get("grants") != null:
			g.append(String(it["grants"]))
	return g


## Best full loadout from what's worn plus the bag (every combination; the bag is
## small). Returns {"equipment": slot -> item, "value": v, "base": v_now}.
static func best_set(stats: Dictionary, skills: Array, cat_skills: Array, equipment: Dictionary, bag: Array) -> Dictionary:
	var pools := {}
	for slot in SLOTS:
		pools[slot] = [equipment.get(slot)]
	for it in bag:
		var sl := String(it.get("slot", ""))
		if pools.has(sl):
			pools[sl].append(it)
	var base := value(stats, regrant(skills, equipment, equipment), cat_skills)
	var best := {"equipment": equipment, "value": base, "base": base}
	_enumerate(stats, skills, cat_skills, equipment, pools, 0, {}, best)
	return best


static func _enumerate(stats: Dictionary, skills: Array, cat_skills: Array, equipment: Dictionary, pools: Dictionary, i: int, cur: Dictionary, best: Dictionary) -> void:
	if i == SLOTS.size():
		var v := value(with_set(stats, equipment, cur), regrant(skills, equipment, cur), cat_skills)
		if v > float(best["value"]) * 1.0001:
			best["value"] = v
			best["equipment"] = cur.duplicate()
		return
	var slot: String = SLOTS[i]
	for it in pools[slot]:
		if it == null and pools[slot].size() > 1:
			continue  # never choose an empty slot over a Module
		cur[slot] = it
		_enumerate(stats, skills, cat_skills, equipment, pools, i + 1, cur, best)
	cur.erase(slot)


## Next Module to equip toward the best loadout, or {} if it beats today's by < MIN_GAIN.
## Returns {"item": <bag item>, "gain": ratio, "slot": slot}.
static func best_equip(stats: Dictionary, skills: Array, cat_skills: Array, inventory: Dictionary) -> Dictionary:
	var equipment: Dictionary = inventory.get("equipment", {})
	var bs := best_set(stats, skills, cat_skills, equipment, inventory.get("bag", []))
	var gain := float(bs["value"]) / maxf(0.0001, float(bs["base"]))
	if gain < MIN_GAIN:
		return {}
	for slot in SLOTS:
		var want = bs["equipment"].get(slot)
		var have = equipment.get(slot)
		if want != null and (have == null or str(want.get("id")) != str(have.get("id"))):
			return {"item": want, "gain": gain, "slot": slot}
	return {}


## What a Module adds to the best loadout we could wear (ratio, 1.0 = nothing).
## For a bag item: best with it vs without it. For one on the ground: best if we
## had it vs today's bag. Sees combinations (e.g. a unique's Patch).
static func item_gain(stats: Dictionary, skills: Array, cat_skills: Array, inventory: Dictionary, item: Dictionary, bag_best: Dictionary = {}) -> float:
	var equipment: Dictionary = inventory.get("equipment", {})
	var bag: Array = inventory.get("bag", [])
	var id := str(item.get("id"))
	for slot in equipment:
		if equipment[slot] is Dictionary and str(equipment[slot].get("id")) == id:
			return 1.5  # worn: never "weak"
	if bag_best.is_empty():
		bag_best = best_set(stats, skills, cat_skills, equipment, bag)
	var in_bag := bag.any(func(x): return str(x.get("id")) == id)
	if in_bag:
		# Not part of the best loadout: removing it changes nothing.
		var used := false
		for slot in bag_best["equipment"]:
			var it = bag_best["equipment"][slot]
			if it is Dictionary and str(it.get("id")) == id:
				used = true
		if not used:
			return 1.0
		var without: Array = bag.filter(func(x): return str(x.get("id")) != id)
		return float(bag_best["value"]) / maxf(0.0001, float(best_set(stats, skills, cat_skills, equipment, without)["value"]))
	var v_with := float(best_set(stats, skills, cat_skills, equipment, bag + [item])["value"])
	return v_with / maxf(0.0001, float(bag_best["value"]))


## Desired socket changes: for each skill, the best owned augments (up to its socket count).
## Returns [{"skillId", "slot", "augmentId"}] for sockets that should change.
static func best_sockets(stats: Dictionary, skills: Array, cat_skills: Array, inventory: Dictionary, catalogue_augments: Array) -> Array:
	var owned: Array = inventory.get("augments", [])
	var sockets: Dictionary = inventory.get("sockets", {})
	var equipment: Dictionary = inventory.get("equipment", {})
	var granted := grants_of(equipment)
	skills = regrant(skills, equipment, equipment)
	var changes: Array = []
	for skill_id in sockets:
		if not TAG_STATS.has(skill_id) and not PREFERRED.has(skill_id):
			continue  # e.g. Defrag: leave the server's choice
		var slots: Array = sockets[skill_id]
		var mine: Array = []
		for a in owned:
			for ca in catalogue_augments:
				if ca.get("id") == a and ca.get("skillId") == skill_id and not a in granted:
					mine.append(a)  # a unique already grants it: don't spend a socket
		if mine.is_empty() or slots.is_empty():
			continue
		var chosen: Array = []
		if PREFERRED.has(skill_id):
			for a in PREFERRED[skill_id]:
				if a in mine and chosen.size() < slots.size():
					chosen.append(a)
			var cur: Array = slots.filter(func(x): return x != null)
			cur.sort()
			var cs := chosen.duplicate()
			cs.sort()
			if chosen.is_empty() or cur == cs:
				continue
		else:
			# Greedy: pick augments one at a time by marginal value.
			for _i in slots.size():
				var best_a := ""
				var best_v := -1.0
				for a in mine:
					if a in chosen:
						continue
					var v := value(stats, _with_augments(skills, skill_id, chosen + [a] + _granted_for(granted, skill_id)), cat_skills)
					if v > best_v:
						best_v = v
						best_a = a
				if best_a == "":
					break
				chosen.append(best_a)
			# Only act on a real improvement over what's socketed now.
			var g := _granted_for(granted, skill_id)
			var now_v := value(stats, _with_augments(skills, skill_id, slots.filter(func(x): return x != null) + g), cat_skills)
			var new_v := value(stats, _with_augments(skills, skill_id, chosen + g), cat_skills)
			if new_v <= now_v * 1.01:
				continue
		# Keep augments that stay in the set in their current socket; fill the rest.
		var placed: Array = []
		placed.resize(slots.size())
		for i in slots.size():
			if slots[i] != null and slots[i] in chosen:
				placed[i] = slots[i]
		for a in chosen:
			if a in placed:
				continue
			for i in slots.size():
				if placed[i] == null:
					placed[i] = a
					break
		for i in slots.size():
			if slots[i] != placed[i]:
				changes.append({"skillId": skill_id, "slot": i, "augmentId": placed[i]})
	return changes


# ------------------------------------------------------------------ internals

static func _granted_for(granted: Array, skill_id: String) -> Array:
	return granted.filter(func(g): return String(g).get_slice("_", 0) == skill_id)


static func _sum_affixes(eq: Dictionary) -> Dictionary:
	var out := {}
	for slot in eq:
		var a := _affix_sums(eq[slot])
		for k in a:
			out[k] = float(out.get(k, 0)) + float(a[k])
	return out


static func _with_augments(skills: Array, skill_id: String, augs: Array) -> Array:
	var out: Array = []
	for s in skills:
		if s.get("id") == skill_id:
			var c: Dictionary = s.duplicate()
			# cooldownTicks already reflects the current augments: swap their cooldown factors.
			var cd := float(c.get("cooldownTicks", 0))
			for a in s.get("augments", []):
				cd /= float(AUGMENTS.get(a, {}).get("cd", 1.0))
			for a in augs:
				cd *= float(AUGMENTS.get(a, {}).get("cd", 1.0))
			c["cooldownTicks"] = cd
			c["augments"] = augs
			out.append(c)
		else:
			out.append(s)
	return out


static func _affix_sums(item: Variant) -> Dictionary:
	var out := {}
	if item == null:
		return out
	for a in item.get("affixes", []):
		out[a.get("id")] = float(out.get(a.get("id"), 0)) + float(a.get("value", 0))
	return out


## Ratio of the candidate weapon's base damage to the current one (1.0 if not a weapon swap).
static func _weapon_ratio(current: Variant, candidate: Dictionary) -> float:
	if candidate.get("slot") != "weapon" or current == null:
		return 1.0
	var a := _base_damage(current)
	var b := _base_damage(candidate)
	return b / a if a > 0.0 else 1.0


## Average base damage parsed from the first "A to B damage" line.
static func _base_damage(item: Variant) -> float:
	if item == null:
		return 0.0
	var re := RegEx.new()
	re.compile("(\\d+(?:\\.\\d+)?) to (\\d+(?:\\.\\d+)?) damage")
	for line in item.get("lines", []):
		var m := re.search(String(line))
		if m:
			return (float(m.get_string(1)) + float(m.get_string(2))) / 2.0
	return 0.0


static func _base_armour(item: Variant) -> float:
	if item == null:
		return 0.0
	var re := RegEx.new()
	re.compile("(\\d+(?:\\.\\d+)?) armour")
	for line in item.get("lines", []):
		var s := String(line)
		if s.begins_with("+"):
			continue  # affix lines ("+N armour") are counted via affixes
		var m := re.search(s)
		if m:
			return float(m.get_string(1))
	return 0.0
