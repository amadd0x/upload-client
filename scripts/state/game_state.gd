extends Node
## Autoload `Game`: the latest truth the server has told us.
##
## The client never simulates. Each snapshot replaces the last; `room`
## and `tiles` are patched only by `reveal`. Presentation reads from here
## and listens to the signals.

signal welcomed(welcome: Dictionary)
signal catalogue_changed(catalogue: Dictionary)
signal room_changed(room: Dictionary)
signal map_revealed(reveal: Dictionary)
signal inventory_changed(inventory: Dictionary)
signal snapshot_received(snapshot: Dictionary)
## One per server event, in order. See SPEC.md section E.
signal game_event(event: Dictionary)
signal checks_changed()

var welcome: Dictionary = {}
var catalogue: Dictionary = {}
var room: Dictionary = {}
## room.tiles as a mutable array; tiles[y][x] is the tile code.
var tiles: Array[String] = []
var inventory: Dictionary = {}
var snapshot: Dictionary = {}
## Local clock (ms) when the latest snapshot arrived, for tick estimates.
var snapshot_ms := 0
## Check progress as last reported by the server (requirement_met / HTTP).
var checks_met := 0
var checks_total := 22
var checks_met_ids := {}  # "K-7" -> true
var checks_loaded := false  # true once the HTTP check list has arrived

var _tile_defs := {}  # code -> catalogue tile entry
var _entity_by_id := {}


func _ready() -> void:
	Net.message_received.connect(_on_message)


## Convenience accessors over the latest snapshot.
func you() -> Dictionary:
	return snapshot.get("you", {})


func entities() -> Array:
	return snapshot.get("entities", [])


func entity(id: String) -> Dictionary:
	return _entity_by_id.get(id, {})


func mode() -> String:
	return String(snapshot.get("dungeon", {}).get("mode", room.get("mode", "")))


## Is this intent in you.actions right now? (target-less intents and ready skills)
func can(action: String) -> bool:
	return action in you().get("actions", [])


## A skill from `you.skills`, with `usable` forced false while our own cooldown
## lock holds. With high attack speed a whole cast fits between two snapshots,
## so the snapshot can still say usable after we sent it; resending earns a
## counted on_cooldown warning. Every sender (Skills, Daemons, Autopilot) reads
## this, and Net.send_intent locks on every use_skill.
func skill(id: String) -> Dictionary:
	for s in you().get("skills", []):
		if s.get("id") == id:
			var lock: Dictionary = _skill_lock.get(id, {})
			var now_ms := Time.get_ticks_msec()
			# Never earlier than cooldown + 0.15 s after sending (late snapshots
			# can't fool us); after that, as soon as readyAt shows the cast.
			if not lock.is_empty() and now_ms >= int(lock.get("min_ms", 0)) \
					and (float(s.get("readyAt", 0)) > float(lock.get("tick", INF)) or now_ms >= int(lock["ms"])):
				_skill_lock.erase(id)
				lock = {}
			var cost := float(s.get("manaCost", 0))
			var short := cost > 0.0 and float(you().get("mana", 0)) - _mana_reserved() < cost
			if not lock.is_empty() or float(s.get("readyAt", 0)) > est_tick() or short:
				var c: Dictionary = s.duplicate()
				c["usable"] = false
				if short and c.get("reason") == null:
					c["reason"] = "not_enough_mana"
				return c
			return s
	return {}


## Mana our sent-but-not-yet-seen casts will spend. A Burst and a Packet can
## both go out before a snapshot shows Burst's cost (counted not_enough_mana,
## depth 121, 2026-12-14: Bolt sent at 7 mana right after Blast).
func _mana_reserved() -> float:
	var total := 0.0
	var now_ms := Time.get_ticks_msec()
	for id in _mana_pending.keys():
		var p: Dictionary = _mana_pending[id]
		var seen := false
		for s in you().get("skills", []):
			if s.get("id") == id and float(s.get("readyAt", 0)) > float(p["tick"]):
				seen = true  # the cast is in this snapshot, and so is its cost
		if seen or now_ms >= int(p["ms"]):
			_mana_pending.erase(id)
		else:
			total += float(p["cost"])
	return total


## skill id -> {"cost", "tick" we sent at, "ms" fallback expiry}.
var _mana_pending := {}


## skill id -> {"ms": fallback expiry, "tick": tick we sent at}. Released early
## as soon as a snapshot's readyAt moves past the send tick (cast registered).
var _skill_lock := {}


## Called by Net for every use_skill sent: lock for the cast plus its cooldown.
func note_cast(id: String) -> void:
	var s := {}
	for x in you().get("skills", []):
		if x.get("id") == id:
			s = x
	var cd_s := float(s.get("cooldownTicks", 30)) / float(welcome.get("tickRate", 30))
	var t := Time.get_ticks_msec()
	_skill_lock[id] = {"min_ms": t + int((cd_s + 0.15) * 1000.0), "ms": t + int((cd_s + 0.6) * 1000.0), "tick": est_tick()}
	if float(s.get("manaCost", 0)) > 0.0:
		_mana_pending[id] = {"cost": float(s["manaCost"]), "tick": est_tick(), "ms": t + 1000}


## On an on_cooldown reject, trust the server's remaining time.
func note_cooldown_reject(id: String, seconds: float) -> void:
	var prev := int(_skill_lock.get(id, {}).get("ms", 0))
	var until := maxi(prev, Time.get_ticks_msec() + int((seconds + 0.3) * 1000.0))
	_skill_lock[id] = {"min_ms": until, "ms": until, "tick": INF}


# ------------------------------------------------------------------ hazards
## Everything that will hurt whoever stands in it: lingering areas (burning
## ground), every telegraphed hit being wound up, and our own `you.danger`.
func hazards() -> Array:
	var out: Array = []
	for e in entities():
		if e.get("kind") == "area" and e.get("shape") is Dictionary:
			out.append(e["shape"])
		var w = e.get("windup")
		if e.get("kind") == "monster" and w is Dictionary and w.get("shape") is Dictionary:
			out.append(w["shape"])
	for d in you().get("danger", []):
		if d.get("shape") is Dictionary:
			out.append(d["shape"])
	return out


static func shape_contains(s: Dictionary, p: Vector2, margin: float = 0.0) -> bool:
	return Geom.shape_contains(s, p, margin)


## True if `p` is inside any hazard (with a body-width margin).
func in_hazard(p: Vector2, margin: float = 0.5) -> bool:
	for s in hazards():
		if shape_contains(s, p, margin):
			return true
	return false


## True if walking straight from `a` to `b` would cross a hazard. Hazards
## that already contain `a` are ignored: leaving one must stay allowed.
func segment_hazard(a: Vector2, b: Vector2, margin: float = 0.5) -> bool:
	var hz := hazards().filter(func(s): return not shape_contains(s, a, 0.0))
	if hz.is_empty():
		return false
	var n := maxi(1, int(a.distance_to(b) / 0.3))
	for i in n + 1:
		var q := a.lerp(b, float(i) / n)
		for s in hz:
			if shape_contains(s, q, margin):
				return true
	return false


## True if our current server path (you.path) runs through a hazard.
func path_hazard(margin: float = 0.5) -> bool:
	var prev := Look.entity_pos(you())
	for wp in you().get("path", []):
		var q := Vector2(float(wp[0]), float(wp[1]))
		if segment_hazard(prev, q, margin):
			return true
		prev = q
	return false


## True when the latest snapshot is for the room whose map we hold.
func in_sync() -> bool:
	return str(snapshot.get("roomId", "")) == str(room.get("roomId", ""))


## Best guess of the server's current tick, for countdowns (presentation only).
func est_tick() -> float:
	var t := float(snapshot.get("tick", 0))
	return t + (Time.get_ticks_msec() - snapshot_ms) * float(welcome.get("tickRate", 30)) / 1000.0


func tile_at(x: int, y: int) -> String:
	if y < 0 or y >= tiles.size() or x < 0 or x >= tiles[y].length():
		return "?"
	return tiles[y][x]


func tile_def(code: String) -> Dictionary:
	return _tile_defs.get(code, {})


# --- Incoming hits (shared by the autopilot and RESTORE) ------------------

## Catalogue attack for a monster entity's current windup (or its first attack).
func attack_of(m: Dictionary) -> Dictionary:
	var aid := ""
	if m.get("windup") is Dictionary:
		aid = String(m["windup"].get("attackId", ""))
	for cm in catalogue.get("monsters", []):
		if cm.get("id") == m.get("type"):
			for a in cm.get("attacks", []):
				if aid == "" or a.get("id") == aid:
					return a
	return {"range": 1.5, "kind": "melee", "damageMax": 10}


## Distance beyond which this monster's unshaped attack misses us.
func reach_of(m: Dictionary) -> float:
	var a := attack_of(m)
	var r := float(a.get("range", 1.5))
	if a.get("kind") == "ranged":
		return r + 0.6
	return r + float(m.get("radius", 0.4)) + float(catalogue.get("rules", {}).get("playerRadius", 0.4)) + 0.3


## Biggest hit this monster's attack can do to us after armour (spec: level
## growth, elite x1.3, armour / (armour + 100) removed).
func max_hit(m: Dictionary) -> float:
	var a := attack_of(m)
	var rules: Dictionary = catalogue.get("rules", {})
	var dmg := float(a.get("damageMax", 10)) * pow(float(rules.get("monsterGrowthPerLevel", 1.15)), maxf(0.0, float(m.get("level", 1)) - 1.0))
	if m.get("rank") == "elite":
		dmg *= 1.3
	var armour := float(you().get("stats", {}).get("armour", 0))
	return dmg * 100.0 / (armour + 100.0)


## Worth dodging at any cost: elites (their hit leaves burning ground, which
## kills deep down), or any hit that could take most of what we have left.
func is_lethal(m: Dictionary) -> bool:
	return m.get("rank") == "elite" or float(you().get("health", 1)) <= 1.5 * max_hit(m)


## Ticks a cast of `skill_id` roots us (windup + recovery).
func cast_ticks(skill_id: String) -> float:
	for s in catalogue.get("skills", []):
		if s.get("id") == skill_id:
			return float(s.get("windupTicks", 0)) + float(s.get("recoveryTicks", 0))
	return 12.0


## The monster that would land a lethal hit on us if we stood rooted at `pos`
## for `busy_ticks` and then walked out; {} if none. Shaped attacks are
## left to EVADE (you.danger), except an elite's: see below.
func hit_risk(pos: Vector2, busy_ticks: float) -> Dictionary:
	var me := you()
	var my_id := str(me.get("id", ""))
	var speed := maxf(1.0, float(me.get("stats", {}).get("moveSpeed", 6.0)))
	var rate := float(welcome.get("tickRate", 30))
	var now := est_tick()
	for m in entities():
		if m.get("kind") != "monster" or not is_lethal(m):
			continue
		var w = m.get("windup")
		var on_us: bool = w is Dictionary and str(w.get("targetId", "")) == my_id
		# An elite's swing drops burning ground wherever its target is when it
		# lands, hit or miss, however far away (48 of 49 logged swings; deep
		# down one pulse kills). We must be free to walk out when it lands.
		if on_us and m.get("rank") == "elite" and float(w.get("landsAt", now)) - now < busy_ticks + 2.0:
			return m
		var a := attack_of(m)
		if a.get("shape") != null:
			continue
		var reach := reach_of(m)
		var d := pos.distance_to(Vector2(float(m.get("x", 0)), float(m.get("y", 0))))
		if on_us:
			if d >= reach:
				continue
			var escape := (reach - d) / speed * rate + 4.0
			if float(w.get("landsAt", now)) - now < busy_ticks + escape:
				return m
		elif m.get("rank") == "elite" and a.get("kind") != "ranged" and not m.get("state") in ["recovering", "idle", "returning"]:
			# Idle: it must notice us and close in first, and a swing has a
			# visible windup. Counting it froze us beside a sleeping elite.
			var mspeed := 4.0
			for cm in catalogue.get("monsters", []):
				if cm.get("id") == m.get("type"):
					mspeed = float(cm.get("speed", 4.0)) * (1.4 if "fast" in m.get("mods", []) else 1.0)
			if d < reach + mspeed * busy_ticks / rate:
				return m
		elif a.get("kind") == "melee" and str(m.get("targetId", "")) == my_id and m.get("state") == "chasing":
			# A normal melee monster closing on us. Its windup is visible, but a
			# cast started just before it roots us through most of it (depth 109
			# deaths, 2026-12-14: Packet at 1.2 tiles, strike began a tick later;
			# our step out came ~6 ticks after we were free). Risky if it could
			# reach striking range and finish its windup before we're free and out.
			var mspeed := _monster_speed(m)
			var strike_d := minf(d, float(a.get("range", 1.4)))
			var close_ticks := maxf(0.0, d - float(a.get("range", 1.4))) / mspeed * rate
			var escape := (reach - strike_d) / speed * rate + REACT_TICKS
			if close_ticks + float(a.get("windupTicks", 18)) < busy_ticks + escape:
				return m
	return {}


## Ticks from being free to our step out actually starting (think + send);
## ~6 measured live at depth 109.
const REACT_TICKS := 8.0


func _monster_speed(m: Dictionary) -> float:
	for cm in catalogue.get("monsters", []):
		if cm.get("id") == m.get("type"):
			return float(cm.get("speed", 4.0)) * (1.4 if "fast" in m.get("mods", []) else 1.0)
	return 4.0


## Round a destination to 0.01 for the wire without leaving its tile
## (17.998 would round to 18.00: the tile below, maybe a wall).
func wire_point(p: Vector2) -> Vector2:
	var q := Vector2(snappedf(p.x, 0.01), snappedf(p.y, 0.01))
	var lo := Vector2(floor(p.x), floor(p.y))
	return Vector2(clampf(q.x, lo.x + 0.01, lo.x + 0.99), clampf(q.y, lo.y + 0.01, lo.y + 0.99))


## Seen, walkable, and not blocked by a chest/shrine/locked door on that tile.
## Used to avoid sending moves the server would reject as a warning.
func is_walkable_point(p: Vector2) -> bool:
	# Mid floor-change the snapshot and the map can belong to different rooms;
	# tiles checked against the old map would be wrong for the new floor.
	if not in_sync():
		return false
	var tx := int(floor(p.x))
	var ty := int(floor(p.y))
	var code := tile_at(tx, ty)
	if code == "?" or not bool(tile_def(code).get("walk", false)):
		return false
	for e in entities():
		var k: String = e.get("kind", "")
		if k == "chest" or k == "shrine" or (k == "door" and e.get("state") == "locked"):
			if int(floor(float(e["x"]))) == tx and int(floor(float(e["y"]))) == ty:
				return false
	return true


func _on_message(msg: Dictionary) -> void:
	match String(msg.get("type", "")):
		"welcome":
			welcome = msg
			welcomed.emit(msg)
			refresh_checks()
		"catalogue":
			catalogue = msg
			_tile_defs.clear()
			for t in msg.get("tiles", []):
				_tile_defs[t.get("code")] = t
			catalogue_changed.emit(msg)
		"room":
			room = msg
			tiles.assign(msg.get("tiles", []))
			room_changed.emit(msg)
		"reveal":
			if msg.get("roomId") == room.get("roomId"):
				_apply_reveal(msg)
		"inventory":
			inventory = msg
			inventory_changed.emit(msg)
		"snapshot":
			snapshot = msg
			snapshot_ms = Time.get_ticks_msec()
			_entity_by_id.clear()
			for e in msg.get("entities", []):
				_entity_by_id[e.get("id")] = e
			snapshot_received.emit(msg)
			for ev in msg.get("events", []):
				if ev.get("type") == "requirement_met":
					checks_met = int(ev.get("met", checks_met))
					checks_total = int(ev.get("total", checks_total))
					checks_met_ids[str(ev.get("checkId"))] = true
					checks_changed.emit()
				game_event.emit(ev)
				if ev.get("type") in ["requirement_met", "milestone_met"]:
					print("[game] %s: %s" % [ev.get("type"), JSON.stringify(ev)])


func _apply_reveal(msg: Dictionary) -> void:
	for row in msg.get("rows", []):
		var y := int(row["y"])
		var x := int(row["x"])
		var t := String(row["tiles"])
		if y < 0 or y >= tiles.size():
			continue
		var line := tiles[y]
		tiles[y] = line.substr(0, x) + t + line.substr(x + t.length())
	room["regionsExplored"] = msg.get("regionsExplored", room.get("regionsExplored"))
	room["regionCount"] = msg.get("regionCount", room.get("regionCount"))
	var regions: Array = room.get("regions", [])
	regions.append(msg.get("region", {}))
	room["regions"] = regions
	map_revealed.emit(msg)


## Pull check progress from the HTTP API (the socket only reports new ones).
func refresh_checks() -> void:
	var req := HTTPRequest.new()
	add_child(req)
	req.request_completed.connect(func(_result, code, _headers, body):
		req.queue_free()
		if code != 200:
			return
		var d = JSON.parse_string(body.get_string_from_utf8())
		if d is Dictionary:
			checks_met = int(d.get("met", checks_met))
			checks_total = int(d.get("total", checks_total))
			for c in d.get("checks", []):
				if c.get("met", false):
					checks_met_ids[str(c.get("id"))] = true
			checks_loaded = true
			checks_changed.emit())
	req.request(Net.http_base() + "/api/checks", [Net.auth_header()])
