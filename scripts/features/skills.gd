extends Node
## Skills: keys 1-5 cast Packet/Burst/Sweep/Jump/Defrag at the mouse cursor,
## an aim preview while a key is held, a skill bar, and feed lines.
## Mounted by main.gd with `world` and `hud` set before _ready().
##
## Every send is gated on what the server offered in the latest snapshot:
## `you.skills[id].usable`, plus the skill in `you.actions` (point/heading/self
## aims) or in the target entity's `actions` (targetId aims). Ranges and shapes
## come from `you.skills` (gear changes them), never from the catalogue.

const SLOTS := ["bolt", "blast", "cleave", "dash", "mend"]
const KEYS := [KEY_1, KEY_2, KEY_3, KEY_4, KEY_5]
const RANGE_MARGIN := 0.05  # stay a hair inside the server's range check
const DASH_MIN := 0.5       # Dash needs at least half a tile of room

const REASON_TEXT := {
	"on_cooldown": "recompiling",
	"not_enough_mana": "not enough Compute",
	"you_are_dead": "you crashed",
	"wrong_place": "not available here",
}

var world: Node2D
var hud: CanvasLayer

## Skill whose key is held (aim preview), or "".
var held := ""
## Skill whose bar slot the mouse is over (preview too), or "".
var hovered_slot := ""
var _aim: Node2D
var _bar: Control


func _ready() -> void:
	_aim = _AimDraw.new()
	_aim.skills = self
	_aim.z_index = 50
	world.add_child(_aim)
	var layer := CanvasLayer.new()
	layer.layer = 6
	add_child(layer)
	_bar = _BarDraw.new()
	_bar.skills = self
	layer.add_child(_bar)
	Game.snapshot_received.connect(_on_snapshot)


func _unhandled_input(event: InputEvent) -> void:
	if not event is InputEventKey:
		return
	var k := event as InputEventKey
	var i := KEYS.find(k.keycode)
	if i < 0:
		return
	if k.pressed and not k.echo:
		held = SLOTS[i]
		cast(SLOTS[i], world.mouse_tiles())
		get_viewport().set_input_as_handled()
	elif not k.pressed and held == SLOTS[i]:
		held = ""


# ---------------------------------------------------------------- aiming --

## Cast `id` aimed at `cursor` (tiles). Returns true if an intent was sent.
## This is the real input path (keys call it); tests call it with a fake cursor.
func cast(id: String, cursor: Vector2) -> bool:
	var plan := plan_cast(id, cursor)
	if plan.has("error"):
		world.notice.emit(plan["error"], Look.TEXT_DIM)
		return false
	var fields: Dictionary = plan["fields"]
	Net.send_intent("use_skill", fields)
	if fields.has("x"):
		world.entity_view.mark_click(Vector2(fields["x"], fields["y"]))
	elif fields.has("targetId"):
		world.entity_view.mark_click(Look.entity_pos(Game.entity(fields["targetId"])))
	return true


## Work out exactly what would be sent for `id` at `cursor`, without sending.
## Returns {"fields": {...}} or {"error": "text for the player"}. Also used by
## the aim preview, so what you see is what goes out.
func plan_cast(id: String, cursor: Vector2) -> Dictionary:
	var you := Game.you()
	if you.is_empty():
		return {"error": "No link."}
	var s := Game.skill(id)
	var nm := Look.skill_name(id)
	if s.is_empty():
		return {"error": "%s not installed." % nm}
	if not bool(s.get("usable", false)):
		var r := String(s.get("reason", "")) if s.get("reason") != null else ""
		return {"error": "%s: %s." % [nm, REASON_TEXT.get(r, r if r != "" else "not ready")]}
	var me := Look.entity_pos(you)
	var tgt := _snap_target(id, cursor)
	match id:
		"bolt":
			if tgt.is_empty():
				return {"error": "%s needs a Corruption in sight and range under the cursor." % nm}
			return {"fields": {"skillId": id, "targetId": tgt["id"]}}
		"blast":
			if not tgt.is_empty():
				if _would_hit_player_at(Look.entity_pos(tgt), s):
					return {"error": "%s would hit an Upload (PvP is off)." % nm}
				return {"fields": {"skillId": id, "targetId": tgt["id"]}}
			if not Game.can(id):
				return {"error": "%s not available now." % nm}
			var p := _clamp_seen(me, cursor, float(s.get("range", 0)) - RANGE_MARGIN)
			if p == Vector2.INF:
				return {"error": "%s: aim at mapped ground." % nm}
			if _would_hit_player_at(p, s):
				return {"error": "%s would hit an Upload (PvP is off)." % nm}
			return {"fields": {"skillId": id, "x": _r(p.x), "y": _r(p.y)}}
		"cleave":
			if not Game.can(id):
				return {"error": "%s not available now." % nm}
			var aim_at: Vector2 = Look.entity_pos(tgt) if not tgt.is_empty() else cursor
			if aim_at.distance_to(me) < 0.05:
				return {"error": "%s: point away from yourself." % nm}
			var dir := (aim_at - me).angle()
			if _would_hit_player_dir(me, dir, s):
				return {"error": "%s would hit an Upload (PvP is off)." % nm}
			return {"fields": {"skillId": id, "direction": snappedf(dir, 0.0001)}}
		"dash":
			if not Game.can(id):
				return {"error": "%s not available now." % nm}
			var dist := minf(me.distance_to(cursor), float(s.get("range", 0)))
			if dist < DASH_MIN:
				return {"error": "%s: aim farther away." % nm}
			return {"fields": {"skillId": id, "direction": snappedf((cursor - me).angle(), 0.0001), "distance": _r(dist)}}
		"mend":
			if not Game.can(id):
				return {"error": "%s not available now." % nm}
			return {"fields": {"skillId": id}}
	return {"error": "Unknown skill %s." % id}


## The entity under the cursor if it offers this skill and is a fair target:
## Corruptions always, other Uploads only with manual PvP switched on.
func _snap_target(id: String, cursor: Vector2) -> Dictionary:
	var e: Dictionary = world.entity_at(cursor)
	if e.is_empty() or not id in e.get("actions", []):
		return {}
	match e.get("kind"):
		"monster":
			return e
		"player":
			return e if world.pvp_enabled else {}
	return {}


## Clamp `cursor` to `rng` from `me`, then pull it back toward `me` until it
## sits on a seen tile (unseen points are rejected as `unexplored`).
func _clamp_seen(me: Vector2, cursor: Vector2, rng: float) -> Vector2:
	var d := cursor - me
	if d.length() > rng:
		d = d.normalized() * maxf(rng, 0.0)
	var steps := int(ceil(d.length() / 0.25))
	for i in range(steps, -1, -1):
		var p := me + d * (float(i) / maxf(1.0, float(steps)))
		if Game.tile_at(int(floor(p.x)), int(floor(p.y))) != "?":
			return p
	return Vector2.INF


## With PvP off, never let an area skill touch an Upload that can be hurt
## (a player lists `attack` only when it can be attacked).
func _hittable_players() -> Array:
	var out := []
	if world.pvp_enabled:
		return out
	for e in Game.entities():
		if e.get("kind") == "player" and "attack" in e.get("actions", []):
			out.append(e)
	return out


func _would_hit_player_at(p: Vector2, s: Dictionary) -> bool:
	var rad := float((s.get("shape") if s.get("shape") is Dictionary else {}).get("radius", 2.5))
	for e in _hittable_players():
		if Look.entity_pos(e).distance_to(p) <= rad + float(e.get("radius", 0.35)) + 0.25:
			return true
	return false


func _would_hit_player_dir(me: Vector2, dir: float, s: Dictionary) -> bool:
	var sh: Dictionary = s.get("shape") if s.get("shape") is Dictionary else {}
	var rng := float(sh.get("range", 2.5))
	var half := deg_to_rad(float(sh.get("angle", 90))) / 2.0
	for e in _hittable_players():
		var v := Look.entity_pos(e) - me
		var r := float(e.get("radius", 0.35)) + 0.25
		if v.length() <= r:
			return true
		if v.length() <= rng + r and absf(angle_difference(dir, v.angle())) <= half + asin(minf(1.0, r / v.length())):
			return true
	return false


func _r(v: float) -> float:
	return snappedf(v, 0.01)


# ------------------------------------------------------------------ feed --

func _on_snapshot(snap: Dictionary) -> void:
	var me := String(Game.you().get("id", ""))
	if me == "":
		return
	var hits := {}  # "skill@tick" -> {targets}
	for ev in snap.get("events", []):
		match ev.get("type"):
			"skill_used":
				if ev.get("sourceId") == me:
					hud.push_line(_used_line(ev), Look.YOU)
			"damage":
				var sk := String(ev.get("skillId", "")) if ev.get("skillId") != null else ""
				if ev.get("sourceId") == me and sk in ["blast", "cleave"]:
					var key := "%s@%d" % [sk, int(ev.get("tick", 0))]
					if not hits.has(key):
						hits[key] = {}
					hits[key][ev.get("targetId")] = true
	for key in hits:
		var n: int = hits[key].size()
		var sk := String(key).get_slice("@", 0)
		hud.push_line("%s hit %d %s." % [Look.skill_name(sk), n, "Corruption" if n == 1 else "Corruptions"],
			Look.PLAYER if n >= 2 else Look.TEXT_DIM)


func _used_line(ev: Dictionary) -> String:
	var nm := Look.skill_name(String(ev.get("skillId", "")))
	var tid = ev.get("targetId")
	if tid != null and tid != "":
		var t := Game.entity(String(tid))
		return "%s → %s" % [nm, Look.entity_label(t) if not t.is_empty() else "target"]
	if ev.get("x") != null and ev.get("y") != null:
		return "%s → (%.1f, %.1f)" % [nm, float(ev["x"]), float(ev["y"])]
	return nm


# --------------------------------------------------------- aim preview --

class _AimDraw extends Node2D:
	var skills: Node

	func _process(_d: float) -> void:
		queue_redraw()

	func _draw() -> void:
		var id: String = skills.held if skills.held != "" else skills.hovered_slot
		var you := Game.you()
		if id == "" or you.is_empty() or you.get("state") == "dead":
			return
		var T := Look.TILE
		var s := Game.skill(id)
		var me := Look.entity_pos(you)
		var cursor: Vector2 = skills.world.mouse_tiles()
		var plan: Dictionary = skills.plan_cast(id, cursor)
		var ok := plan.has("fields")
		var col := Look.YOU if ok else Look.TEXT_DIM
		var fill := Color(col, 0.12)
		var rng = s.get("range")
		if rng != null and float(rng) > 0:
			draw_arc(me * T, float(rng) * T, 0, TAU, 64, Color(col, 0.45), 1.5)
		var f: Dictionary = plan.get("fields", {})
		var sh: Dictionary = s.get("shape") if s.get("shape") is Dictionary else {}
		match id:
			"bolt":
				if f.has("targetId"):
					var t := Look.entity_pos(Game.entity(f["targetId"]))
					draw_line(me * T, t * T, col, 2.0)
					draw_arc(t * T, 0.6 * T, 0, TAU, 24, col, 2.0)
				else:
					draw_dashed_line(me * T, cursor * T, Color(col, 0.5), 1.0, 5.0)
			"blast":
				var c := cursor
				if f.has("targetId"):
					c = Look.entity_pos(Game.entity(f["targetId"]))
				elif f.has("x"):
					c = Vector2(f["x"], f["y"])
				var rad := float(sh.get("radius", 2.5)) * T
				draw_circle(c * T, rad, fill)
				draw_arc(c * T, rad, 0, TAU, 48, col, 2.0)
			"cleave":
				var dir: float = f.get("direction", (cursor - me).angle())
				var half := deg_to_rad(float(sh.get("angle", 90))) / 2.0
				var r := float(sh.get("range", 2.5)) * T
				var pts := PackedVector2Array([me * T])
				for i in 17:
					pts.append(me * T + Vector2.from_angle(dir - half + 2.0 * half * i / 16.0) * r)
				draw_colored_polygon(pts, fill)
				pts.append(me * T)
				draw_polyline(pts, col, 2.0)
			"dash":
				var end := cursor
				if f.has("direction"):
					end = me + Vector2.from_angle(f["direction"]) * float(f["distance"])
				if end.distance_to(me) < 0.05:
					return
				var n := (end - me).normalized().orthogonal() * float(you.get("radius", 0.35)) * T
				var pts := PackedVector2Array([me * T + n, end * T + n, end * T - n, me * T - n])
				draw_colored_polygon(pts, fill)
				pts.append(me * T + n)
				draw_polyline(pts, col, 1.5)
				draw_arc(end * T, float(you.get("radius", 0.35)) * T, 0, TAU, 20, col, 2.0)
			"mend":
				draw_arc(me * T, 0.9 * T, 0, TAU, 32, Color(Look.PLAYER, 0.8 if ok else 0.3), 2.5)


# ------------------------------------------------------------ skill bar --

class _BarDraw extends Control:
	const SLOT := 58.0
	const GAP := 8.0
	var skills: Node
	var _font: Font

	func _ready() -> void:
		_font = ThemeDB.fallback_font
		mouse_filter = Control.MOUSE_FILTER_STOP
		var w := SLOT * 5 + GAP * 4
		set_anchors_preset(Control.PRESET_CENTER_BOTTOM)
		offset_left = -w / 2.0
		offset_right = w / 2.0
		offset_bottom = -92
		offset_top = -92 - SLOT
		mouse_exited.connect(func(): skills.hovered_slot = "")

	func _process(_d: float) -> void:
		visible = not Game.you().is_empty()
		queue_redraw()

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseMotion:
			var i := int(event.position.x / (SLOT + GAP))
			var inside := fmod(event.position.x, SLOT + GAP) <= SLOT and i >= 0 and i < 5
			skills.hovered_slot = SLOTS[i] if inside else ""
		accept_event()  # clicks on the bar never walk

	func _draw() -> void:
		var you := Game.you()
		var now := Game.est_tick()
		for i in 5:
			var id: String = SLOTS[i]
			var s := Game.skill(id)
			var r := Rect2(Vector2(i * (SLOT + GAP), 0), Vector2(SLOT, SLOT))
			var usable := bool(s.get("usable", false))
			var col := Look.YOU if usable else Look.TEXT_DIM
			if s.get("reason") == "not_enough_mana":
				col = Color("#5aa8ff") * Color(1, 1, 1, 0.6)
			draw_rect(r, Color(0.02, 0.05, 0.09, 0.85))
			# Cooldown sweep from readyAt vs our tick estimate (presentation only).
			# The shade drains downward as the cooldown runs out.
			var ready_at := float(s.get("readyAt", 0))
			var cd := float(s.get("cooldownTicks", 0))
			if cd > 0 and ready_at > now:
				var frac := clampf((ready_at - now) / cd, 0.0, 1.0)
				var h := SLOT * frac
				draw_rect(Rect2(r.position + Vector2(0, SLOT - h), Vector2(SLOT, h)), Color(Look.MONSTER, 0.25))
				var secs := (ready_at - now) / float(Game.welcome.get("tickRate", 30))
				draw_string(_font, r.position + Vector2(0, SLOT * 0.62), "%.1f" % secs,
					HORIZONTAL_ALIGNMENT_CENTER, SLOT, 15, Look.TEXT)
			var held: bool = skills.held == id or skills.hovered_slot == id
			draw_rect(r, col if not held else Look.TEXT, false, 2.0 if held else 1.5)
			draw_string(_font, r.position + Vector2(4, 13), str(i + 1), HORIZONTAL_ALIGNMENT_LEFT, -1, 11, col)
			var cost := int(s.get("manaCost", 0))
			if cost > 0:
				draw_string(_font, r.position + Vector2(0, 13), str(cost), HORIZONTAL_ALIGNMENT_RIGHT, SLOT - 4, 11, Color("#5aa8ff"))
			draw_string(_font, r.position + Vector2(0, SLOT - 8), Look.skill_name(id).to_upper(),
				HORIZONTAL_ALIGNMENT_CENTER, SLOT, 11, col)
		if you.get("state") == "dead":
			draw_rect(Rect2(Vector2.ZERO, size), Color(0, 0, 0, 0.4))
		if skills.hovered_slot != "":
			_draw_tooltip(skills.hovered_slot, SLOTS.find(skills.hovered_slot))

	## Hover card: what the skill does, and what it hits for with today's gear.
	func _draw_tooltip(id: String, slot_i: int) -> void:
		var you := Game.you()
		var s := Game.skill(id)
		var stats: Dictionary = you.get("stats", {})
		var cs := {}
		for c in Game.catalogue.get("skills", []):
			if c.get("id") == id:
				cs = c
		var tr := float(Game.welcome.get("tickRate", 30))
		var augs: Array = s.get("augments", [])
		var lines: Array = []  # [text, color, size]
		lines.append(["%s  ·  %s" % [Look.skill_name(id).to_upper(), String(cs.get("name", id))], Look.YOU, 15])
		if cs.get("description"):
			lines.append([String(cs["description"]), Look.TEXT_DIM, 12])
		# Damage
		if id != "mend" and (cs.get("damageMultiplier") != null or (id == "dash" and "dash_strike" in augs)):
			var h := Build.skill_hit(stats, id, cs, augs)
			lines.append(["Hits for %d – %d  (avg %d)" % [int(h.min), int(h.max), int(h.avg)], Look.RARITY["rare"], 14])
			var parts: Array = []
			parts.append("weapon %d–%d" % [int(stats.get("damageMin", 0)), int(stats.get("damageMax", 0))])
			if cs.get("damageMultiplier") != null and id != "dash":
				parts.append("x%.1f skill" % float(cs["damageMultiplier"]))
			if h.tag > 0:
				parts.append("+%d%% %s gear" % [int(h.tag), "/".join(cs.get("tags", []))])
			if h.aug > 1.0:
				parts.append("x%.2f Patches" % h.aug)
			lines.append(["= " + ", ".join(parts), Look.TEXT_DIM, 11])
			lines.append(["Crit: %d%% chance for %d%% damage (%d)" % [int(h.crit_chance), int(h.crit_mult), int(h.max * h.crit_mult / 100.0)], Look.TEXT_DIM, 11])
		elif id == "mend":
			var heal := float(Game.catalogue.get("rules", {}).get("mendHeal", 35))
			if "mend_greater" in augs:
				heal *= 1.6
			lines.append(["Restores %d Integrity" % int(heal), Look.PLAYER, 14])
		# Reach and timing
		var info: Array = []
		var shape = s.get("shape") if s.get("shape") is Dictionary else cs.get("shape")
		if shape is Dictionary:
			match shape.get("shape"):
				"circle": info.append("radius %.1f" % float(shape.get("radius", 0)))
				"cone": info.append("%d° cone, %.1f long" % [int(shape.get("angle", 0)), float(shape.get("range", 0))])
		if s.get("range") != null:
			info.append("range %.1f" % float(s["range"]))
		var cd := float(s.get("cooldownTicks", 0)) / tr
		if cd > 0:
			info.append("cooldown %.1fs" % cd)
		if int(s.get("manaCost", 0)) > 0:
			info.append("%d Compute" % int(s["manaCost"]))
		var cast := (float(cs.get("windupTicks", 0)) + float(cs.get("recoveryTicks", 0))) / maxf(0.1, float(stats.get("attackSpeed", 1.0))) / tr
		info.append("cast %.2fs" % cast)
		lines.append([" · ".join(info), Look.TEXT, 12])
		# Patches in effect
		for a in augs:
			for ca in Game.catalogue.get("augments", []):
				if ca.get("id") == a:
					lines.append(["◆ %s: %s" % [ca.get("name", a), ca.get("description", "")], Look.BOSS, 11])
		var empty := 0
		for x in Game.inventory.get("sockets", {}).get(id, []):
			if x == null:
				empty += 1
		if empty > 0:
			lines.append(["◇ %d empty socket%s" % [empty, "s" if empty > 1 else ""], Look.TEXT_DIM, 11])
		if s.get("usable") == false and s.get("reason"):
			lines.append(["Not ready: " + String(s["reason"]).replace("_", " "), Look.MONSTER, 11])

		# Layout: wrap each line to the card width, stack upward from the bar.
		const W := 360.0
		const PAD := 10.0
		var hs: Array = []
		var total := PAD
		for l in lines:
			var sz := _font.get_multiline_string_size(l[0], HORIZONTAL_ALIGNMENT_LEFT, W - PAD * 2, l[2])
			hs.append(sz.y)
			total += sz.y + 3.0
		total += PAD
		var x := clampf(slot_i * (SLOT + GAP) + SLOT / 2.0 - W / 2.0, size.x / 2.0 - 620.0, size.x / 2.0 + 620.0 - W)
		var top := -total - 10.0
		var card := Rect2(Vector2(x, top), Vector2(W, total))
		draw_rect(card, Color(0.02, 0.05, 0.09, 0.95))
		draw_rect(card, Look.YOU * Color(1, 1, 1, 0.6), false, 1.5)
		var y := top + PAD
		for i in lines.size():
			var l: Array = lines[i]
			draw_multiline_string(_font, Vector2(x + PAD, y + l[2]), l[0], HORIZONTAL_ALIGNMENT_LEFT, W - PAD * 2, l[2], -1, l[1])
			y += float(hs[i]) + 3.0

