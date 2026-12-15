class_name CrowdControl
extends RefCounted
## Crowd control: pinned control sockets, stun tracking and the Stagger
## decision. Pure functions of what the server told us; the autopilot sends
## the intents.
##
## Why: 12 of 16 deaths at depth 76-79 were a winding-up elite swing we could
## not walk out of. A Stagger stun cancels a swing that is winding up (SPEC:
## "any attack it was winding up is cancelled"), and a cancelled elite swing
## drops no burning ground. Chill on Packet keeps its target 40% slower.

## Pinned while the toggle is on; the damage optimiser keeps Burst (Blast).
const PINS := {
	"cleave": ["cleave_whirl", "cleave_stagger"],
	"bolt": ["bolt_swift", "bolt_chill"],
}
const STUN_IMMUNE_S := 4.0       # SPEC: no new stun within 4 s of one ending
const LATENCY_TICKS := 3.0       # our intent reaching the server
const CLOSING_R := 8.0           # an elite this close and after us is "closing"


static func pinned(skill_id: String) -> bool:
	return PINS.has(skill_id)


## Socket intents that make `sockets` hold the pins, skipping augments we
## don't own. [{skillId, slot, augmentId}], at most one per call per skill.
static func socket_changes(sockets: Dictionary, owned: Array) -> Array:
	var out := []
	for skill in PINS:
		var have: Array = sockets.get(skill, [])
		if have.is_empty():
			continue
		var want: Array = (PINS[skill] as Array).filter(func(a): return a in owned)
		var missing: Array = want.filter(func(a): return not a in have)
		if missing.is_empty():
			continue
		for slot in have.size():
			if not have[slot] in want:
				out.append({"skillId": skill, "slot": slot, "augmentId": missing[0]})
				break
	return out


## Is `skill_id` carrying augment `aug` right now (sockets or a unique)?
static func has_aug(you: Dictionary, skill_id: String, aug: String) -> bool:
	for s in you.get("skills", []):
		if s.get("id") == skill_id:
			return aug in s.get("augments", [])
	return false


## Remember when each stunned monster may be stunned again: {id: tick}.
static func track_stuns(entities: Array, immune: Dictionary, rate: float, now_tick: float) -> void:
	for e in entities:
		if e.get("kind") != "monster":
			continue
		if "stunned" in e.get("mods", []) and e.get("stateEndsAt") != null:
			immune[str(e.get("id"))] = float(e["stateEndsAt"]) + STUN_IMMUNE_S * rate
	for id in immune.keys():
		if float(immune[id]) < now_tick:
			immune.erase(id)


## The monster to Stagger now, or {}: lethal, winding up on us, inside the
## Cleave circle, not stunned or immune, and its swing lands after our Cleave
## would (wind-up + `busy_ticks` we are still tied up + latency).
static func stagger_target(you: Dictionary, entities: Array, immune: Dictionary, now_tick: float,
		cleave_radius: float, cleave_windup: float, busy_ticks: float, lethal: Callable) -> Dictionary:
	var me := Vector2(float(you.get("x", 0)), float(you.get("y", 0)))
	var my_id := str(you.get("id"))
	var best := {}
	var best_left := INF
	for m in entities:
		if m.get("kind") != "monster" or not m.get("windup") is Dictionary:
			continue
		var w: Dictionary = m["windup"]
		if str(w.get("targetId")) != my_id or "stunned" in m.get("mods", []) or immune.has(str(m.get("id"))):
			continue
		if not lethal.call(m):
			continue
		var d := me.distance_to(Vector2(float(m.get("x", 0)), float(m.get("y", 0))))
		if d > cleave_radius + float(m.get("radius", 0.4)) - 0.1:
			continue
		var left := float(w.get("landsAt", 0)) - now_tick
		if left < cleave_windup + busy_ticks + LATENCY_TICKS:
			continue
		if left < best_left:  # the swing landing first
			best_left = left
			best = m
	return best


## An elite after us, within `rng` and Packet-able, that isn't slowed yet.
static func slow_target(you: Dictionary, entities: Array, rng: float) -> Dictionary:
	var me := Vector2(float(you.get("x", 0)), float(you.get("y", 0)))
	var my_id := str(you.get("id"))
	var best := {}
	var best_d := INF
	for m in entities:
		if m.get("kind") != "monster" or m.get("rank") != "elite" or float(m.get("health", 1)) <= 0.0:
			continue
		if str(m.get("targetId")) != my_id or "slowed" in m.get("mods", []) or not "bolt" in m.get("actions", []):
			continue
		var d := me.distance_to(Vector2(float(m.get("x", 0)), float(m.get("y", 0))))
		if d <= minf(rng, CLOSING_R) and d < best_d:
			best_d = d
			best = m
	return best
