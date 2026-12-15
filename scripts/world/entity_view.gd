extends Node2D
## Draws everything that moves or can be acted on: you, entities, telegraphed
## danger, your path, floating hit numbers. Positions are smoothed between
## snapshots purely for looks; the snapshot is always the truth.

const SMOOTH := 18.0       # higher = snappier interpolation
const SNAP_DIST := 3.0     # tiles; teleports/respawns jump instead of sliding

var hovered_id := ""
var click_marker := Vector2.INF
var _click_t := 0.0
var _disp := {}            # id -> Vector2 display position (tiles)
var _floaters: Array = []  # {pos, text, color, t}
var _fx: Array = []        # cosmetic effects: {kind, a, b, t, dur, col, rad, ang, seed}
var _font: Font
var _t := 0.0


func _ready() -> void:
	_font = ThemeDB.fallback_font
	Game.game_event.connect(_on_event)
	Game.room_changed.connect(func(_r): _disp.clear(); _floaters.clear(); _fx.clear())


## Smoothed display position of an entity or of you (by id), in tiles.
func display_pos(id: String, fallback: Vector2) -> Vector2:
	return _disp.get(id, fallback)


func mark_click(p: Vector2) -> void:
	click_marker = p
	_click_t = 0.0


func _process(delta: float) -> void:
	_t += delta
	_click_t += delta
	var k := 1.0 - exp(-SMOOTH * delta)
	var seen := {}
	var you := Game.you()
	if not you.is_empty():
		_smooth(String(you["id"]), Look.entity_pos(you), k)
		seen[you["id"]] = true
	for e in Game.entities():
		_smooth(String(e["id"]), Look.entity_pos(e), k)
		seen[e["id"]] = true
	for id in _disp.keys():
		if not seen.has(id):
			_disp.erase(id)
	for f in _floaters:
		f.t += delta
	_floaters = _floaters.filter(func(f): return f.t < 1.1)
	for f in _fx:
		f.t += delta
	_fx = _fx.filter(func(f): return f.t < f.dur)
	queue_redraw()


func _smooth(id: String, target: Vector2, k: float) -> void:
	var cur: Vector2 = _disp.get(id, target)
	_disp[id] = target if cur.distance_to(target) > SNAP_DIST else cur.lerp(target, k)


func _draw() -> void:
	var T := Look.TILE
	var now := Game.est_tick()
	var you := Game.you()

	# Ground areas and every telegraphed hit: draw first, under bodies.
	for e in Game.entities():
		if e.get("kind") == "area" and e.has("shape"):
			_draw_shape(e["shape"], Look.BURN, Look.BURN * Color(1, 1, 1, 3), 1.0)
		var w = e.get("windup")
		if w is Dictionary and w.get("shape") is Dictionary:
			_draw_windup(w["shape"], _num(w.get("landsAt"), now), _num(e.get("stateEndsAt"), now), now)
	for d in you.get("danger", []):
		_draw_shape(d["shape"], Color(0, 0, 0, 0), Look.DANGER_EDGE, 2.0)
		if d.get("exit") is Dictionary:
			var ex := Vector2(float(d["exit"]["x"]), float(d["exit"]["y"])) * T
			draw_arc(ex, 6, 0, TAU, 16, Look.PLAYER, 2.0)

	# Your planned route.
	if not you.is_empty():
		var prev: Vector2 = display_pos(String(you["id"]), Look.entity_pos(you)) * T
		for wp in you.get("path", []):
			var p := Vector2(float(wp[0]), float(wp[1])) * T
			draw_dashed_line(prev, p, Look.PATH, 1.5, 6.0)
			prev = p
	if click_marker != Vector2.INF and _click_t < 0.6:
		var a := 1.0 - _click_t / 0.6
		draw_arc(click_marker * T, 4 + 10 * _click_t, 0, TAU, 20, Look.YOU * Color(1, 1, 1, a), 2.0)

	for e in Game.entities():
		_draw_entity(e)
	if not you.is_empty():
		_draw_you(you)

	for f in _fx:
		_draw_fx(f)

	for f in _floaters:
		var p: Vector2 = f.pos * T + Vector2(-8, -18 - 28 * f.t)
		draw_string(_font, p, f.text, HORIZONTAL_ALIGNMENT_LEFT, -1, 16 if f.get("big", false) else 13,
			f.color * Color(1, 1, 1, clampf(1.6 - f.t * 1.4, 0, 1)))


func _draw_you(you: Dictionary) -> void:
	var T := Look.TILE
	var p: Vector2 = display_pos(String(you["id"]), Look.entity_pos(you)) * T
	var r := float(you.get("radius", 0.35)) * T
	var dead: bool = you.get("state") == "dead"
	var col := Look.TEXT_DIM if dead else Look.YOU
	var pulse := 0.5 + 0.5 * sin(_t * 4.0)
	draw_circle(p, r + 6 + pulse * 2, col * Color(1, 1, 1, 0.12))
	draw_arc(p, r, 0, TAU, 28, col, 2.5)
	draw_circle(p, r * 0.35, col)
	var f := float(you.get("facing", 0))
	draw_line(p + Vector2.from_angle(f) * r, p + Vector2.from_angle(f) * (r + 7), col, 2.0)
	if you.get("state") in ["winding_up", "recovering"]:
		draw_arc(p, r + 4, -PI / 2, -PI / 2 + TAU * pulse, 24, Look.TEXT, 1.5)


func _draw_entity(e: Dictionary) -> void:
	var T := Look.TILE
	var id := String(e["id"])
	var p: Vector2 = display_pos(id, Look.entity_pos(e)) * T
	var r := float(e.get("radius", 0.4)) * T
	var hov := id == hovered_id
	match e.get("kind"):
		"monster":
			var col := Look.MONSTER
			match e.get("rank"):
				"elite": col = Look.ELITE
				"boss": col = Look.BOSS
			var pts := PackedVector2Array([p + Vector2(0, -r), p + Vector2(r, 0), p + Vector2(0, r), p + Vector2(-r, 0), p + Vector2(0, -r)])
			draw_colored_polygon(pts, col * Color(1, 1, 1, 0.18))
			draw_polyline(pts, col, 2.0 if not hov else 3.0)
			if e.get("rank") != "normal":
				draw_arc(p, r + 5, 0, TAU, 24, col * Color(1, 1, 1, 0.6), 1.5)
			_health_bar(p, r, float(e.get("health", 0)), float(e.get("maxHealth", 1)), col)
			var wu = e.get("windup")
			if e.get("state") == "winding_up" and wu is Dictionary and wu.get("shape") == null:
				var k := 1.0 - clampf((_num(wu.get("landsAt"), Game.est_tick()) - Game.est_tick()) / 30.0, 0.0, 1.0)
				var tid := String(wu.get("targetId", ""))
				var tp := _pos_of(tid) if tid != "" else Vector2.INF
				if tp != Vector2.INF:
					_draw_reticle(tp * T, 12.0, k)
					draw_dashed_line(p, tp * T, Look.DANGER_EDGE * Color(1, 1, 1, 0.4), 1.0, 4.0)
				else:
					draw_arc(p, r + 9, 0, TAU, 24, Look.DANGER_EDGE, 2.0)
		"player":
			var col := Look.SYSOP if e.get("bot", false) else Look.PLAYER
			draw_arc(p, r, 0, TAU, 24, col, 2.0)
			draw_circle(p, r * 0.3, col)
			if not e.get("bot", false):
				_health_bar(p, r, float(e.get("health", 0)), float(e.get("maxHealth", 1)), col)
		"item":
			var col: Color = Look.RARITY.get(e.get("item", {}).get("rarity", "normal"), Look.TEXT)
			var s := r * 1.4
			draw_rect(Rect2(p - Vector2(s, s) / 2, Vector2(s, s)), col * Color(1, 1, 1, 0.25))
			draw_rect(Rect2(p - Vector2(s, s) / 2, Vector2(s, s)), col, false, 1.5)
			_label(p, r, Look.entity_label(e), col * Color(1, 1, 1, 0.85))
		"chest":
			var open: bool = e.get("state") == "open"
			var col := Look.TEXT_DIM if open else Look.RARITY["rare"]
			draw_rect(Rect2(p - Vector2(r, r * 0.75), Vector2(r * 2, r * 1.5)), col, false, 2.0)
			if not open:
				draw_line(p - Vector2(r, 0), p + Vector2(r, 0), col, 1.5)
		"portal":
			var open: bool = e.get("state") == "open"
			var col := Look.PLAYER if open else Look.TEXT_DIM
			var spin := _t * (2.0 if open else 0.3)
			for i in 3:
				draw_arc(p, r * (0.5 + i * 0.25), spin + i, spin + i + PI * 1.2, 20, col, 2.0)
			_label(p, r, Look.entity_label(e), col)
		"key":
			draw_rect(Rect2(p - Vector2(r, r * 0.6), Vector2(r * 2, r * 1.2)), Look.RARITY["rare"], false, 2.0)
		"door":
			var col := Look.MONSTER if e.get("state") == "locked" else Look.PLAYER
			draw_rect(Rect2(p - Vector2(T, T) / 2, Vector2(T, T)), col * Color(1, 1, 1, 0.3))
			draw_rect(Rect2(p - Vector2(T, T) / 2, Vector2(T, T)), col, false, 2.0)
		"rune":
			var pts := PackedVector2Array()
			for i in 7:
				pts.append(p + Vector2.from_angle(i * TAU / 6.0 + _t) * r * 1.3)
			draw_polyline(pts, Look.BOSS, 2.0)
		"shrine":
			var col := Look.BOSS if e.get("state") == "ready" else Look.TEXT_DIM
			draw_polyline(PackedVector2Array([p + Vector2(0, -r), p + Vector2(r, r), p + Vector2(-r, r), p + Vector2(0, -r)]), col, 2.0)
		"area":
			pass
		_:
			draw_arc(p, r, 0, TAU, 16, Look.TEXT_DIM, 1.0)  # unknown kind: still visible
	if hov:
		draw_arc(p, r + 8, 0, TAU, 28, Look.TEXT, 1.0)
		if e.get("kind") not in ["item", "portal"]:
			_label(p, r, Look.entity_label(e), Look.TEXT)


func _health_bar(p: Vector2, r: float, hp: float, maxhp: float, col: Color) -> void:
	if maxhp <= 0:
		return
	var w := maxf(r * 2.4, 24.0)
	var top := p + Vector2(-w / 2, -r - 9)
	draw_rect(Rect2(top, Vector2(w, 3)), Color(0, 0, 0, 0.6))
	draw_rect(Rect2(top, Vector2(w * clampf(hp / maxhp, 0, 1), 3)), col)


func _label(p: Vector2, r: float, text: String, col: Color) -> void:
	draw_string(_font, p + Vector2(-60, r + 14), text, HORIZONTAL_ALIGNMENT_CENTER, 120, 11, col)


func _draw_windup(shape: Dictionary, lands_at: float, _ends: float, now: float) -> void:
	# Outline shows the whole hit; a fill grows from its origin and reaches the
	# edge as it lands. The edge flickers faster as the hit gets closer.
	var left := clampf((lands_at - now) / 30.0, 0.0, 1.0)
	var k := 1.0 - left
	var flick := 0.6 + 0.4 * sin(_t * (10.0 + 30.0 * k))
	_draw_shape(shape, Look.DANGER * Color(1, 1, 1, 0.25), Look.DANGER_EDGE * Color(1, 1, 1, flick), 2.0)
	# Growing front: faint fill with a bright edge that reaches the outline as it lands.
	_draw_shape(_scaled(shape, maxf(0.05, k)), Look.DANGER * Color(1, 1, 1, 0.4 + 0.8 * k), Color(1, 0.6, 0.65, 0.5 + 0.5 * k), 1.5)


## Shape shrunk toward its origin by k (0..1) for the growing telegraph fill.
func _scaled(s: Dictionary, k: float) -> Dictionary:
	var c := s.duplicate()
	match s.get("shape"):
		"circle": c["radius"] = float(s.get("radius", 1)) * k
		"cone": c["range"] = float(s.get("range", 2)) * k
		"line": c["length"] = float(s.get("length", 1)) * k
	return c


## Lock-on reticle over whoever a single-target swing is aimed at.
func _draw_reticle(p: Vector2, r: float, k: float) -> void:
	var rr := r + 14.0 - 8.0 * k
	var col := Look.DANGER_EDGE
	for i in 4:
		var a := i * PI / 2 + _t * 2.0
		draw_arc(p, rr, a - 0.35, a + 0.35, 6, col, 2.0)
		draw_line(p + Vector2.from_angle(a) * (rr + 2), p + Vector2.from_angle(a) * (rr + 7), col, 2.0)


func _draw_shape(s: Dictionary, fill: Color, edge: Color, width: float) -> void:
	var T := Look.TILE
	var o := Vector2(float(s.get("x", 0)), float(s.get("y", 0))) * T
	match s.get("shape"):
		"circle":
			var rad := float(s.get("radius", 1)) * T
			draw_circle(o, rad, fill)
			draw_arc(o, rad, 0, TAU, 40, edge, width)
		"cone":
			var f := float(s.get("facing", 0))
			var half := deg_to_rad(float(s.get("angle", 90))) / 2.0
			var rng := float(s.get("range", 2)) * T
			var pts := PackedVector2Array([o])
			for i in 17:
				pts.append(o + Vector2.from_angle(f - half + 2.0 * half * i / 16.0) * rng)
			draw_colored_polygon(pts, fill)
			pts.append(o)
			draw_polyline(pts, edge, width)
		"line":
			var f := float(s.get("facing", 0))
			var dir := Vector2.from_angle(f)
			var n := dir.orthogonal() * float(s.get("width", 1)) * T / 2.0
			var e := o + dir * float(s.get("length", 1)) * T
			var pts := PackedVector2Array([o + n, e + n, e - n, o - n])
			draw_colored_polygon(pts, fill)
			pts.append(o + n)
			draw_polyline(pts, edge, width)


func _on_event(ev: Dictionary) -> void:
	match ev.get("type"):
		"skill_used":
			_fx_skill(ev)
		"death":
			var t := _pos_of(String(ev.get("entityId", "")))
			if t != Vector2.INF and ev.get("entityId") != Game.you().get("id"):
				var e := Game.entity(String(ev.get("entityId", "")))
				var col := Look.MONSTER
				match e.get("rank"):
					"elite": col = Look.ELITE
					"boss": col = Look.BOSS
				_fx.append({"kind": "derez", "a": t, "t": 0.0, "dur": 0.7, "col": col, "seed": randi()})
		"damage":
			var t := _pos_of(String(ev.get("targetId", "")))
			if t != Vector2.INF:
				var mine: bool = ev.get("targetId") == Game.you().get("id")
				var col := Look.MONSTER if mine else (Look.RARITY["rare"] if ev.get("crit", false) else Look.TEXT)
				var sk = ev.get("skillId")
				var hit_col := Look.MONSTER if mine else (Look.RARITY["rare"] if ev.get("crit", false) else Look.YOU)
				if sk == null or sk == "attack":
					var src := _pos_of(String(ev.get("sourceId", "")))
					var ang := (t - src).angle() if src != Vector2.INF else randf() * TAU
					_fx.append({"kind": "slash", "a": t, "ang": ang, "t": 0.0, "dur": 0.22, "col": hit_col})
				_fx.append({"kind": "spark", "a": t, "t": 0.0, "dur": 0.3 if not ev.get("crit", false) else 0.45,
					"col": hit_col, "rad": 1.6 if ev.get("crit", false) else 1.0, "seed": randi()})
				_floaters.append({"pos": t, "text": str(int(ev.get("amount", 0))) + ("!" if ev.get("crit", false) else ""),
					"color": col, "t": 0.0, "big": ev.get("crit", false)})
		"heal":
			var t := _pos_of(String(ev.get("targetId", "")))
			if t != Vector2.INF:
				_floaters.append({"pos": t, "text": "+" + str(int(ev.get("amount", 0))), "color": Look.PLAYER, "t": 0.0})


func _pos_of(id: String) -> Vector2:
	if _disp.has(id):
		return _disp[id]
	var e := Game.entity(id)
	if not e.is_empty():
		return Look.entity_pos(e)
	if Game.you().get("id") == id:
		return Look.entity_pos(Game.you())
	return Vector2.INF


# ----------------------------------------------------------------- effects

func _fx_skill(ev: Dictionary) -> void:
	var src_id := String(ev.get("sourceId", ""))
	var src := _pos_of(src_id)
	if src == Vector2.INF:
		return
	var mine := src_id == String(Game.you().get("id", ""))
	var col := Look.YOU if mine else (Look.PLAYER if src_id.begins_with("p_") else Look.MONSTER)
	var at := src
	if ev.get("targetId") != null:
		var tp := _pos_of(String(ev["targetId"]))
		if tp != Vector2.INF:
			at = tp
	if ev.get("x") != null and ev.get("y") != null:
		at = Vector2(float(ev["x"]), float(ev["y"]))
	var shape: Dictionary = {}
	if mine:
		var sh = Game.skill(String(ev.get("skillId", ""))).get("shape")
		if sh is Dictionary:
			shape = sh
	match ev.get("skillId"):
		"bolt":
			_fx.append({"kind": "packet", "a": src, "b": at, "t": 0.0, "dur": 0.22, "col": col})
		"blast":
			_fx.append({"kind": "burst", "a": at, "t": 0.0, "dur": 0.45, "col": col, "rad": float(shape.get("radius", 2.5))})
		"cleave":
			_fx.append({"kind": "sweep", "a": src, "ang": (at - src).angle(), "t": 0.0, "dur": 0.28, "col": col,
				"rad": float(shape.get("range", 2.5)), "spread": deg_to_rad(float(shape.get("angle", 90)))})
		"dash":
			_fx.append({"kind": "jump", "a": src, "b": at, "t": 0.0, "dur": 0.4, "col": col})
		"mend":
			_fx.append({"kind": "defrag", "a": src, "t": 0.0, "dur": 0.7, "col": Look.PLAYER, "seed": randi()})


func _draw_fx(f: Dictionary) -> void:
	var T := Look.TILE
	var k: float = f.t / f.dur                       # 0 -> 1 over the effect
	var fade := 1.0 - k
	var col: Color = f.col
	match f.kind:
		"packet":
			# A bright packet with a binary tail, travelling source -> target.
			var a: Vector2 = f.a * T
			var b: Vector2 = f.b * T
			var head := a.lerp(b, minf(1.0, k * 1.6))
			var tail := a.lerp(b, maxf(0.0, k * 1.6 - 0.35))
			draw_line(tail, head, col * Color(1, 1, 1, 0.5 * fade), 3.0)
			draw_line(tail, head, Color(1, 1, 1, 0.8 * fade), 1.0)
			draw_rect(Rect2(head - Vector2(4, 4), Vector2(8, 8)), col)
			draw_rect(Rect2(head - Vector2(2, 2), Vector2(4, 4)), Color.WHITE)
		"burst":
			# Shockwave ring plus a hex grid flash inside the blast circle.
			var c: Vector2 = f.a * T
			var R: float = f.rad * T
			draw_circle(c, R * minf(1.0, k * 2.0), col * Color(1, 1, 1, 0.12 * fade))
			draw_arc(c, R * minf(1.0, 0.3 + k * 1.2), 0, TAU, 48, col * Color(1, 1, 1, fade), 3.0)
			draw_arc(c, R * k * 0.7, 0, TAU, 32, Color(1, 1, 1, 0.6 * fade), 1.5)
			for i in 6:
				var ang := i * TAU / 6.0 + k
				draw_line(c, c + Vector2.from_angle(ang) * R * minf(1.0, k * 1.5), col * Color(1, 1, 1, 0.5 * fade), 1.0)
				var hp := PackedVector2Array()
				for j in 7:
					hp.append(c + Vector2.from_angle(ang) * R * 0.55 + Vector2.from_angle(j * TAU / 6.0) * R * 0.18)
				draw_polyline(hp, col * Color(1, 1, 1, 0.35 * fade), 1.0)
		"sweep":
			# An arc that sweeps across the cone (or all the way round for Whirl).
			var c: Vector2 = f.a * T
			var R: float = f.rad * T
			var half: float = f.spread / 2.0
			var start: float = f.ang - half
			var cur: float = start + f.spread * minf(1.0, k * 1.5)
			for i in 3:
				var rr := R * (0.55 + i * 0.22)
				draw_arc(c, rr, start, cur, 24, col * Color(1, 1, 1, fade * (0.4 + i * 0.3)), 2.0 + i)
			draw_line(c, c + Vector2.from_angle(cur) * R, Color(1, 1, 1, 0.7 * fade), 2.0)
		"jump":
			# Afterimage ghosts along the jump path.
			var a: Vector2 = f.a * T
			var b: Vector2 = f.b * T
			draw_line(a, b, col * Color(1, 1, 1, 0.5 * fade), 6.0 * fade + 1.0)
			for i in 5:
				var q := a.lerp(b, i / 4.0)
				draw_arc(q, 8.0 + i, 0, TAU, 16, col * Color(1, 1, 1, fade * (0.2 + i * 0.15)), 2.0)
		"defrag":
			# Blocks converging onto the Upload and locking in place.
			var c: Vector2 = f.a * T
			var rng := RandomNumberGenerator.new()
			rng.seed = f.seed
			for i in 10:
				var ang := rng.randf() * TAU
				var d := (1.0 - minf(1.0, k * 1.4)) * (18.0 + rng.randf() * 20.0) + 6.0
				var q := c + Vector2.from_angle(ang) * d
				draw_rect(Rect2(q - Vector2(3, 3), Vector2(6, 6)), col * Color(1, 1, 1, fade))
			draw_arc(c, 14.0, -PI / 2, -PI / 2 + TAU * minf(1.0, k * 1.3), 24, col * Color(1, 1, 1, fade), 2.0)
		"slash":
			# Two crossing slash strokes at the hit point.
			var c: Vector2 = f.a * T
			var d := Vector2.from_angle(f.ang + PI / 4) * 12.0
			var e := Vector2.from_angle(f.ang - PI / 4) * 12.0 * minf(1.0, k * 2.0)
			draw_line(c - d, c + d, col * Color(1, 1, 1, fade), 2.5)
			draw_line(c - e, c + e, Color(1, 1, 1, 0.8 * fade), 1.5)
		"spark":
			# Short radial sparks at the impact.
			var c: Vector2 = f.a * T
			var rng := RandomNumberGenerator.new()
			rng.seed = f.seed
			for i in 7:
				var ang := rng.randf() * TAU
				var r0: float = 4.0 + k * 10.0 * f.rad
				var r1: float = r0 + (6.0 + rng.randf() * 6.0) * f.rad * fade
				draw_line(c + Vector2.from_angle(ang) * r0, c + Vector2.from_angle(ang) * r1, col * Color(1, 1, 1, fade), 1.5)
		"derez":
			# The Corruption de-rezzes: pixels scatter and fade, plus a glitch bar.
			var c: Vector2 = f.a * T
			var rng := RandomNumberGenerator.new()
			rng.seed = f.seed
			for i in 16:
				var ang := rng.randf() * TAU
				var spd := 10.0 + rng.randf() * 26.0
				var q := c + Vector2.from_angle(ang) * spd * k + Vector2(0, -8.0 * k)
				var sz := 2.0 + rng.randf() * 4.0
				draw_rect(Rect2(q - Vector2(sz, sz) / 2, Vector2(sz, sz)), col * Color(1, 1, 1, fade))
			if k < 0.3:
				draw_rect(Rect2(c - Vector2(16, 2), Vector2(32, 4)), Color(1, 1, 1, 0.8 * (1.0 - k / 0.3)))


## A number field that may be missing or null on the wire.
static func _num(v: Variant, fallback: float) -> float:
	return float(v) if v is float or v is int else fallback
