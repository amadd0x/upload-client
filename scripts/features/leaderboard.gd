extends Node
## RANKS (L): a collapsible leaderboard on the right edge, from the public
## GET /api/leaderboard (no token sent). Fetched when opened and every 30 s
## while open; nothing while closed. "ONLINE ONLY" filters to connected teams.

const POLL_S := 30.0
const UI_CFG := "user://ui.cfg"

var world: Node2D
var hud: CanvasLayer
var open := false
var online_only := false
var rows: Array = []
var fetched_at := -1.0           # _now of the last good fetch
var error := ""
var _now := 0.0
var _busy := false
var _http: HTTPRequest
var _view: _Panel


func _ready() -> void:
	_http = HTTPRequest.new()
	_http.timeout = 10.0
	add_child(_http)
	_http.request_completed.connect(_on_done)
	var layer := CanvasLayer.new()
	layer.layer = 9
	add_child(layer)
	_view = _Panel.new()
	_view.owner_node = self
	layer.add_child(_view)
	var cfg := ConfigFile.new()
	if cfg.load(UI_CFG) == OK:
		open = bool(cfg.get_value("ranks", "open", false))
		online_only = bool(cfg.get_value("ranks", "online_only", false))


func _save_ui() -> void:
	var cfg := ConfigFile.new()
	cfg.load(UI_CFG)
	cfg.set_value("ranks", "open", open)
	cfg.set_value("ranks", "online_only", online_only)
	cfg.save(UI_CFG)


func toggle() -> void:
	open = not open
	_save_ui()
	if open and (fetched_at < 0.0 or _now - fetched_at > 5.0):
		_fetch()


func toggle_online() -> void:
	online_only = not online_only
	_save_ui()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_L:
		var focus := get_viewport().gui_get_focus_owner()
		if focus is LineEdit or focus is TextEdit:
			return
		toggle()
		get_viewport().set_input_as_handled()


func _process(delta: float) -> void:
	_now += delta
	if open and not _busy and (fetched_at < 0.0 or _now - fetched_at >= POLL_S) and _now - _last_try >= POLL_S / 3.0:
		_fetch()


var _last_try := -1e9

func _fetch() -> void:
	if _busy:
		return
	_last_try = _now
	_busy = true
	if _http.request(Net.http_base() + "/api/leaderboard") != OK:
		_busy = false
		error = "request failed"


func _on_done(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	_busy = false
	if result != HTTPRequest.RESULT_SUCCESS or code != 200:
		error = "leaderboard unavailable (%s)" % (str(code) if code else "no reply")
		return
	var data = JSON.parse_string(body.get_string_from_utf8())
	if not data is Dictionary or not data.get("rows") is Array:
		error = "leaderboard: unexpected reply"
		return
	rows = data["rows"]
	error = ""
	fetched_at = _now
	_view.queue_redraw()


## The rows to show, in the server's order, with each row's overall rank.
func shown() -> Array:
	var out := []
	for i in rows.size():
		var r: Dictionary = rows[i]
		if online_only and not bool(r.get("connected", false)):
			continue
		out.append({"rank": i + 1, "row": r})
	return out


class _Panel extends Control:
	const TAB_W := 22.0
	const TAB_H := 92.0
	const W := 470.0
	const TOP := 76.0
	const ROW_H := 20.0
	# Column x (left edge, inside the body) and alignment.
	const COLS := [["#", 10.0, 22.0], ["TEAM", 38.0, 0.0], ["DEPTH", 186.0, 46.0], ["LVL", 236.0, 34.0],
		["REGION", 274.0, 50.0], ["TOP HIT", 330.0, 64.0], ["PvP K/D", 398.0, 60.0]]
	var owner_node: Node
	var _font: Font
	var _filter_rect := Rect2()
	var _t := 0.0

	func _ready() -> void:
		_font = ThemeDB.fallback_font
		mouse_filter = Control.MOUSE_FILTER_STOP

	func _body_h() -> float:
		var n: int = maxi(1, owner_node.shown().size())
		var vp := get_viewport_rect().size
		return minf(86.0 + n * ROW_H, vp.y - TOP - 150.0)

	func _process(delta: float) -> void:
		var vp := get_viewport_rect().size
		var o: bool = owner_node.open
		var w := (W if o else 0.0) + TAB_W
		position = Vector2(vp.x - w, TOP)
		size = Vector2(w, maxf(TAB_H, _body_h()) if o else TAB_H)
		visible = not Game.you().is_empty()
		_t += delta
		if o and _t > 1.0:  # the "updated Ns ago" line
			_t = 0.0
			queue_redraw()

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			if event.position.x <= TAB_W and event.position.y <= TAB_H:
				owner_node.toggle()
			elif owner_node.open and _filter_rect.has_point(event.position):
				owner_node.toggle_online()
			queue_redraw()
		accept_event()  # clicks on the panel never walk

	func _draw() -> void:
		var o: bool = owner_node.open
		Look.draw_vtab(self, Rect2(Vector2.ZERO, Vector2(TAB_W, TAB_H)), ("RANKS ▸" if o else "◂ RANKS") + " [L]", _font, 11, Look.YOU)
		if not o:
			return
		var bx := TAB_W
		var h := _body_h()
		draw_rect(Rect2(bx, 0, W, h), Color(0.02, 0.05, 0.09, 0.94))
		draw_rect(Rect2(bx, 0, W, h), Look.YOU * Color(1, 1, 1, 0.35), false, 1.0)
		var all: Array = owner_node.rows
		var online := all.filter(func(r): return bool(r.get("connected", false))).size()
		draw_string(_font, Vector2(bx + 12, 22), "LEADERBOARD", HORIZONTAL_ALIGNMENT_LEFT, -1, 14, Look.TEXT)
		draw_string(_font, Vector2(bx + 120, 22), "%d teams · %d online" % [all.size(), online], HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Look.TEXT_DIM)
		# Filter toggle: a checkbox, so it's not colour alone.
		var on: bool = owner_node.online_only
		_filter_rect = Rect2(bx + W - 132, 8, 120, 20)
		draw_rect(_filter_rect, Look.PLAYER * Color(1, 1, 1, 0.18 if on else 0.06))
		draw_rect(_filter_rect, Look.PLAYER * Color(1, 1, 1, 0.7 if on else 0.35), false, 1.0)
		draw_string(_font, _filter_rect.position + Vector2(8, 14), ("☑" if on else "☐") + " ONLINE ONLY", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Look.TEXT)
		# Status line.
		var status := ""
		if owner_node.error != "":
			status = owner_node.error
		elif owner_node.fetched_at < 0.0:
			status = "loading…"
		else:
			status = "updated %ds ago · refreshes every 30 s" % int(owner_node._now - owner_node.fetched_at)
		draw_string(_font, Vector2(bx + 12, 42), status, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Look.TEXT_DIM)
		# Header.
		var y := 64.0
		for c in COLS:
			_cell(bx, y, c, String(c[0]), Look.TEXT_DIM, 10)
		draw_line(Vector2(bx + 8, y + 6), Vector2(bx + W - 8, y + 6), Color(Look.TEXT, 0.15), 1.0)
		y += ROW_H + 2
		var me := String(Game.welcome.get("name", "")).to_lower()
		var list: Array = owner_node.shown()
		if list.is_empty() and owner_node.fetched_at >= 0.0:
			draw_string(_font, Vector2(bx + 38, y), "nobody online", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Look.TEXT_DIM)
		for item in list:
			if y > h - 6:
				break
			var r: Dictionary = item["row"]
			var mine := String(r.get("name", "")).to_lower() == me and me != ""
			if mine:
				draw_rect(Rect2(bx + 4, y - 14, W - 8, ROW_H), Look.YOU * Color(1, 1, 1, 0.12))
			var col := Look.TEXT if bool(r.get("connected", false)) or mine else Look.TEXT_DIM
			_cell(bx, y, COLS[0], str(item["rank"]), Look.TEXT_DIM, 11)
			# Online: a filled dot; offline: a ring (shape, not only colour).
			var dot := Vector2(bx + COLS[1][1] + 4, y - 4)
			if bool(r.get("connected", false)):
				draw_circle(dot, 4.0, Look.PLAYER)
			else:
				draw_arc(dot, 3.5, 0, TAU, 12, Color(Look.TEXT, 0.35), 1.0)
			draw_string(_font, Vector2(bx + COLS[1][1] + 14, y), String(r.get("name", "?")) + ("  (you)" if mine else ""),
				HORIZONTAL_ALIGNMENT_LEFT, 132, 11, Look.YOU if mine else col)
			_cell(bx, y, COLS[2], str(int(r.get("maxDepth", 0))), col, 11)
			_cell(bx, y, COLS[3], str(int(r.get("level", 0))), col, 11)
			_cell(bx, y, COLS[4], str(int(r.get("maxRegion", 0))), col, 11)
			_cell(bx, y, COLS[5], _fmt(float(r.get("topHit", 0))), col, 11)
			_cell(bx, y, COLS[6], "%d / %d" % [int(r.get("kills", 0)), int(r.get("deaths", 0))], col, 11)
			y += ROW_H

	func _cell(bx: float, y: float, c: Array, text: String, col: Color, fs: int) -> void:
		var x: float = bx + float(c[1])
		var w: float = float(c[2])
		if w > 0.0:  # numbers right-aligned in their column
			draw_string(_font, Vector2(x, y), text, HORIZONTAL_ALIGNMENT_RIGHT, w, fs, col)
		else:
			draw_string(_font, Vector2(x, y), text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, col)

	static func _fmt(v: float) -> String:
		if v >= 1e6:
			return "%.1fM" % (v / 1e6)
		if v >= 1e3:
			return "%.0fk" % (v / 1e3)
		return "%d" % int(v)
