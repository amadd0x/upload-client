extends Node
## BUILD (B): a collapsible pane under STATS charting how the build's offence
## (modelled DPS) and defence (effective HP: max health x armour) changed over
## time, with a marker at every gear swap.
##
## Two stacked charts on one shared x axis (never one chart with two y scales).
## Samples are taken on every gear change and once a minute when something
## moved, and saved to user://build_history.json so they survive restarts.
## Colours: dataviz reference dark slots 2 (orange) and 1 (blue), validated
## against the pane surface (CVD dE 27.5, contrast >= 3:1).

const SAVE_PATH := "user://build_history.json"
const MAX_SAMPLES := 2000
const SAMPLE_EVERY_S := 60.0
const SAVE_EVERY_S := 60.0
const OFFENCE := Color("#e76624")
const DEFENCE := Color("#338ced")
const SURFACE := Color("#0a1220")
const SLOTS := ["weapon", "head", "body", "feet", "ring"]

var world: Node2D
var hud: CanvasLayer
var open := false
var samples: Array = []        # [{t, depth, level, dps, ehp, hp, armour, htd, dial, gear: {slot: name}, swaps: [str]}]
var _gear_ids := {}            # slot -> item id, to spot swaps
var _last_sample_t := -1e9
var _last_save_t := 0.0
var _dirty := false
var _now := 0.0
var _view: _Pane


func _ready() -> void:
	_load()
	var layer := CanvasLayer.new()
	layer.layer = 9
	add_child(layer)
	_view = _Pane.new()
	_view.owner_node = self
	layer.add_child(_view)
	var cfg := ConfigFile.new()
	if cfg.load("user://ui.cfg") == OK:
		open = bool(cfg.get_value("build", "open", false))
	Game.inventory_changed.connect(func(_i): _sample(true))


func toggle() -> void:
	open = not open
	var cfg := ConfigFile.new()
	cfg.load("user://ui.cfg")
	cfg.set_value("build", "open", open)
	cfg.save("user://ui.cfg")


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_B:
		var focus := get_viewport().gui_get_focus_owner()
		if focus is LineEdit or focus is TextEdit:
			return
		toggle()
		get_viewport().set_input_as_handled()


func _process(delta: float) -> void:
	_now += delta
	if _now - _last_sample_t >= SAMPLE_EVERY_S:
		_sample(false)
	if _dirty and _now - _last_save_t >= SAVE_EVERY_S:
		_save()


## One point: always when the gear changed, otherwise only if a number moved.
func _sample(gear_event: bool) -> void:
	if not BuildLive.ready() or Game.mode() == "":
		return
	var you := Game.you()
	var eq: Dictionary = Game.inventory.get("equipment", {})
	var ids := {}
	var names := {}
	var swaps := []
	for slot in SLOTS:
		var it = eq.get(slot)
		ids[slot] = str(it.get("id")) if it is Dictionary else ""
		names[slot] = String(it.get("name", "")) if it is Dictionary else ""
	if not _gear_ids.is_empty():
		for slot in SLOTS:
			if ids[slot] != _gear_ids.get(slot, ""):
				var old := String(samples[-1].get("gear", {}).get(slot, "")) if not samples.is_empty() else ""
				swaps.append("%s: %s -> %s" % [slot, old if old != "" else "empty", names[slot] if names[slot] != "" else "empty"])
	_gear_ids = ids
	if gear_event and swaps.is_empty() and not samples.is_empty():
		return  # an inventory message without a swap (loot, potions)
	var st := BuildLive.stats()
	var depth := int(Game.snapshot.get("dungeon", {}).get("depth", 0))
	var s := {
		"t": int(Time.get_unix_time_from_system()), "depth": depth, "level": int(you.get("level", 0)),
		"dps": snappedf(Build.dps(st, you.get("skills", []), Game.catalogue.get("skills", [])), 0.1),
		"ehp": snappedf(Build.ehp(st), 1.0), "hp": int(st.get("maxHealth", 0)), "armour": int(st.get("armour", 0)),
		"htd": snappedf(minf(99.0, Build.hits_to_die(st)), 0.01), "dial": snappedf(BuildDial.position(depth), 0.01),
		"gear": names, "swaps": swaps,
	}
	if not samples.is_empty() and swaps.is_empty():
		var p: Dictionary = samples[-1]
		var moved: bool = absf(float(p["dps"]) - s["dps"]) > 0.005 * maxf(1.0, s["dps"]) \
			or absf(float(p["ehp"]) - s["ehp"]) > 0.005 * maxf(1.0, s["ehp"]) or int(p["level"]) != s["level"]
		if not moved:
			_last_sample_t = _now
			return
	samples.append(s)
	if samples.size() > MAX_SAMPLES:
		samples = samples.slice(samples.size() - MAX_SAMPLES)
	_last_sample_t = _now
	_dirty = true
	if not swaps.is_empty():
		_save()
	_view.queue_redraw()


func _load() -> void:
	if not FileAccess.file_exists(SAVE_PATH):
		return
	var data = JSON.parse_string(FileAccess.get_file_as_string(SAVE_PATH))
	if data is Array:
		samples = data
		# _gear_ids stays empty until the first live inventory: no false swap on start.


func _save() -> void:
	var f := FileAccess.open(SAVE_PATH, FileAccess.WRITE)
	if f:
		f.store_string(JSON.stringify(samples))
	_last_save_t = _now
	_dirty = false


func _exit_tree() -> void:
	if _dirty:
		_save()


class _Pane extends Control:
	const TAB_W := 22.0
	const TAB_H := 92.0
	const W := 560.0
	const H := 360.0
	const PAD := 12.0
	var owner_node: Node
	var _font: Font
	var _hover := -1             # sample index under the mouse
	var _plot := Rect2()         # x range shared by both charts (screen space, local)

	func _ready() -> void:
		_font = ThemeDB.fallback_font
		mouse_filter = Control.MOUSE_FILTER_STOP

	## Sits under the STATS tab; slides out to the right of STATS when that is open.
	func _x0() -> float:
		var sp := owner_node.get_parent().get_node_or_null("StatsPanel")
		return (290.0 if sp != null and sp.open else 0.0)

	func _process(_d: float) -> void:
		var o: bool = owner_node.open
		position = Vector2(_x0(), 48.0 + 100.0)
		size = Vector2((W if o else 0.0) + TAB_W, H if o else TAB_H)
		visible = not Game.you().is_empty()

	func _gui_input(event: InputEvent) -> void:
		var o: bool = owner_node.open
		if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			if event.position.x >= (W if o else 0.0) and event.position.y <= TAB_H:
				owner_node.toggle()
				queue_redraw()
		elif event is InputEventMouseMotion and o:
			var n: int = owner_node.samples.size()
			var h := -1
			if n > 0 and _plot.size.x > 0 and event.position.x >= _plot.position.x - 6 and event.position.x <= _plot.end.x + 6:
				var f := clampf((event.position.x - _plot.position.x) / _plot.size.x, 0.0, 1.0)
				h = int(round(f * (n - 1))) if n > 1 else 0
			if h != _hover:
				_hover = h
				queue_redraw()
		accept_event()  # clicks on the pane never walk

	func _notification(what: int) -> void:
		if what == NOTIFICATION_MOUSE_EXIT and _hover != -1:
			_hover = -1
			queue_redraw()

	func _draw() -> void:
		var o: bool = owner_node.open
		var tab_x := W if o else 0.0
		var tab := Rect2(Vector2(tab_x, 0), Vector2(TAB_W, TAB_H))
		Look.draw_vtab(self, tab, ("◂ BUILD" if o else "BUILD ▸") + " [B]", _font, 11, Look.YOU)
		if not o:
			return
		var box := Rect2(Vector2.ZERO, Vector2(W, H))
		draw_rect(box, Color(OWNER_SURFACE(), 0.96))
		draw_rect(box, Look.YOU * Color(1, 1, 1, 0.35), false, 1.0)
		var ss: Array = owner_node.samples
		draw_string(_font, Vector2(PAD, PAD + 12), "BUILD HISTORY  ·  %d samples  ·  B close" % ss.size(), HORIZONTAL_ALIGNMENT_LEFT, -1, 13, Look.TEXT)
		if ss.size() < 2:
			draw_string(_font, Vector2(PAD, PAD + 44), "Collecting: a point on every gear swap and each minute something changes.", HORIZONTAL_ALIGNMENT_LEFT, W - 2 * PAD, 11, Look.TEXT_DIM)
			return
		var left := PAD + 52.0
		var right := W - PAD - 8.0
		_plot = Rect2(left, 0, right - left, 0)
		var top1 := PAD + 34.0
		var ch := (H - top1 - PAD - 38.0) / 2.0 - 10.0
		var r1 := Rect2(left, top1, right - left, ch)
		var r2 := Rect2(left, top1 + ch + 26.0, right - left, ch)
		_chart(r1, ss, "dps", "OFFENCE  modelled DPS", OFFENCE_C())
		_chart(r2, ss, "ehp", "DEFENCE  effective HP (max HP × armour)", DEFENCE_C())
		# Gear swaps: one recessive line through both charts, a tick on top.
		var n := ss.size()
		for i in n:
			if (ss[i].get("swaps", []) as Array).is_empty():
				continue
			var x := left + (right - left) * i / float(n - 1)
			draw_line(Vector2(x, r1.position.y), Vector2(x, r2.end.y), Color(Look.TEXT, 0.22), 1.0)
			draw_rect(Rect2(x - 3, r1.position.y - 7, 6, 6), Look.SYSOP)
		# Time axis: first and last sample, plus the middle.
		var ty := r2.end.y + 14.0
		for k in [0, n / 2, n - 1]:
			var x: float = left + (right - left) * k / float(n - 1)
			var ts := Time.get_datetime_string_from_unix_time(int(ss[k]["t"]) + _tz(), true).substr(5, 11).replace("T", " ")
			var al := HORIZONTAL_ALIGNMENT_LEFT if k == 0 else (HORIZONTAL_ALIGNMENT_RIGHT if k == n - 1 else HORIZONTAL_ALIGNMENT_CENTER)
			var bx: float = x if k == 0 else (x - 90.0 if k == n - 1 else x - 45.0)
			draw_string(_font, Vector2(bx, ty), ts, al, 90.0, 10, Look.TEXT_DIM)
		draw_string(_font, Vector2(left, ty + 14), "■ gear swap (hover for details)", HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Look.TEXT_DIM)
		draw_rect(Rect2(left, ty + 6, 7, 7), Look.SYSOP)
		if _hover >= 0 and _hover < n:
			_crosshair(_hover, r1, r2, ss)

	static func _tz() -> int:
		return int(Time.get_time_zone_from_system().get("bias", 0)) * 60

	func OWNER_SURFACE() -> Color:
		return owner_node.SURFACE

	func OFFENCE_C() -> Color:
		return owner_node.OFFENCE

	func DEFENCE_C() -> Color:
		return owner_node.DEFENCE

	func _range(ss: Array, key: String) -> Vector2:
		var lo := INF
		var hi := -INF
		for s in ss:
			lo = minf(lo, float(s[key])); hi = maxf(hi, float(s[key]))
		if hi - lo < hi * 0.02:
			var pad := maxf(1.0, hi * 0.05)
			lo -= pad; hi += pad
		var m := (hi - lo) * 0.08
		return Vector2(maxf(0.0, lo - m), hi + m)

	func _chart(r: Rect2, ss: Array, key: String, title: String, col: Color) -> void:
		draw_string(_font, r.position + Vector2(-52, -6), title, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Look.TEXT)
		var rg := _range(ss, key)
		# Recessive grid: three lines, values in text ink.
		for k in 3:
			var f := k / 2.0
			var y := r.end.y - r.size.y * f
			draw_line(Vector2(r.position.x, y), Vector2(r.end.x, y), Color(Look.TEXT, 0.08), 1.0)
			draw_string(_font, Vector2(r.position.x - 50, y + 4), _fmt(lerpf(rg.x, rg.y, f)), HORIZONTAL_ALIGNMENT_RIGHT, 44, 10, Look.TEXT_DIM)
		var n := ss.size()
		var pts := PackedVector2Array()
		for i in n:
			var v := float(ss[i][key])
			pts.append(Vector2(r.position.x + r.size.x * i / float(n - 1), r.end.y - r.size.y * (v - rg.x) / (rg.y - rg.x)))
		# A step line: values hold until the next sample.
		var step := PackedVector2Array()
		for i in n:
			if i > 0:
				step.append(Vector2(pts[i].x, pts[i - 1].y))
			step.append(pts[i])
		draw_polyline(step, col, 2.0, true)
		# Direct label at the end: latest value in text ink beside a coloured dot.
		draw_circle(pts[n - 1], 3.0, col)

	func _crosshair(i: int, r1: Rect2, r2: Rect2, ss: Array) -> void:
		var n := ss.size()
		var x := r1.position.x + r1.size.x * i / float(n - 1)
		draw_line(Vector2(x, r1.position.y), Vector2(x, r2.end.y), Color(Look.TEXT, 0.5), 1.0)
		var s: Dictionary = ss[i]
		var lines := [
			Time.get_datetime_string_from_unix_time(int(s["t"]) + _tz(), true).replace("T", " "),
			"depth %d  ·  level %d  ·  dial %+.2f" % [int(s["depth"]), int(s["level"]), float(s.get("dial", 0))],
			"DPS %s" % _fmt(float(s["dps"])),
			"eff. HP %s  (max HP %d, armour %s)" % [_fmt(float(s["ehp"])), int(s["hp"]), _fmt(float(s["armour"]))],
			"survives %.1f of the biggest hits" % float(s.get("htd", 0)),
		]
		for sw in s.get("swaps", []):
			lines.append("swap  " + String(sw))
		var w := 0.0
		for l in lines:
			w = maxf(w, _font.get_string_size(l, HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x)
		var bh := 16.0 * lines.size() + 10.0
		var bx := x + 10.0 if x + 10.0 + w + 16.0 < W else x - 10.0 - w - 16.0
		var box := Rect2(bx, r1.position.y + 4, w + 16.0, bh)
		draw_rect(box, Color(0.02, 0.04, 0.08, 0.97))
		draw_rect(box, Color(Look.TEXT, 0.4), false, 1.0)
		for k in lines.size():
			var col := Look.TEXT
			if k == 2:
				draw_rect(Rect2(box.position.x + 6, box.position.y + 8 + 16 * k, 6, 6), owner_node.OFFENCE)
			elif k == 3:
				draw_rect(Rect2(box.position.x + 6, box.position.y + 8 + 16 * k, 6, 6), owner_node.DEFENCE)
			var tx := box.position.x + (16.0 if k in [2, 3] else 8.0)
			draw_string(_font, Vector2(tx, box.position.y + 16 + 16 * k), lines[k], HORIZONTAL_ALIGNMENT_LEFT, -1, 11, col if k < 5 else Look.SYSOP)

	static func _fmt(v: float) -> String:
		if absf(v) >= 1e6:
			return "%.2fM" % (v / 1e6)
		if absf(v) >= 1e4:
			return "%.0fk" % (v / 1e3)
		if absf(v) >= 1e3:
			return "%.1fk" % (v / 1e3)
		return "%.0f" % v
