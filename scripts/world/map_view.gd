extends Node2D
## Draws the room as a circuit board: floor is solder mask with copper traces
## and vias, walls are IC packages with pins, doorways are gold edge
## connectors, raised ground is a copper plane. Purely cosmetic and
## deterministic per tile, so it never flickers.
##
## The map is split into CHUNK x CHUNK-tile children. Godot skips drawing a
## child that is off screen, and a reveal redraws only the chunks whose tiles
## (or the one-tile border their edges depend on) changed. One canvas item for
## the whole 164x92 Wilds replayed every primitive every frame: 147 fps fell
## to 67 as the map filled in.

const CHUNK := 16

var _font: Font
var _chunks := {}            # Vector2i chunk coord -> Chunk
var _labels: Node2D          # sector names and safe tint, above the tiles

static var draws := 0         # for the [perf] log (scripts/dev/perf_log.gd)
static var draw_us := 0


static func count_draw(us: int) -> void:
	draws += 1
	draw_us += us


func _ready() -> void:
	_font = ThemeDB.fallback_font
	_labels = Node2D.new()
	_labels.z_index = 1
	_labels.draw.connect(_draw_labels)
	add_child(_labels)
	Game.room_changed.connect(func(_r): _rebuild())
	Game.map_revealed.connect(func(_r): _refresh())
	Game.catalogue_changed.connect(func(_c): _rebuild())


func _rebuild() -> void:
	for c in _chunks.values():
		remove_child(c)  # now, not at frame end: a smaller room must not draw old chunks
		c.queue_free()
	_chunks.clear()
	_refresh()


## Create missing chunks; redraw those whose tiles (plus a 1-tile border) changed.
func _refresh() -> void:
	var h := Game.tiles.size()
	var w := Game.tiles[0].length() if h > 0 else 0
	for cy in ceili(float(h) / CHUNK):
		for cx in ceili(float(w) / CHUNK):
			var key := Vector2i(cx, cy)
			var sig := _signature(cx, cy, w, h)
			var ch: Chunk = _chunks.get(key)
			if ch == null:
				if sig.replace("?", "").replace("|", "").is_empty():
					continue  # nothing seen here yet
				ch = Chunk.new()
				ch.view = self
				ch.x0 = cx * CHUNK; ch.y0 = cy * CHUNK
				ch.x1 = mini(w, ch.x0 + CHUNK); ch.y1 = mini(h, ch.y0 + CHUNK)
				_chunks[key] = ch
				add_child(ch)
				move_child(_labels, -1)
			if ch.sig != sig:
				ch.sig = sig
				ch.queue_redraw()
	_labels.queue_redraw()


func _signature(cx: int, cy: int, w: int, h: int) -> String:
	var x0 := maxi(0, cx * CHUNK - 1)
	var x1 := mini(w, cx * CHUNK + CHUNK + 1)
	var parts := PackedStringArray()
	for y in range(maxi(0, cy * CHUNK - 1), mini(h, cy * CHUNK + CHUNK + 1)):
		parts.append(Game.tiles[y].substr(x0, x1 - x0))
	return "|".join(parts)


class Chunk extends Node2D:
	var view
	var x0 := 0
	var y0 := 0
	var x1 := 0
	var y1 := 0
	var sig := ""

	func _draw() -> void:
		var t0 := Time.get_ticks_usec()
		view.draw_tiles(self, x0, y0, x1, y1)
		view.count_draw(Time.get_ticks_usec() - t0)


static func _hash(x: int, y: int) -> int:
	var h := (x * 73856093) ^ (y * 19349663) ^ 0x5bd1e995
	h = (h ^ (h >> 13)) * 1274126177
	return absi(h ^ (h >> 16))


func _floorish(c: String) -> bool:
	return c == "." or c == "+" or c == "^" or c == "/"


func draw_tiles(ci: CanvasItem, x0: int, y0: int, x1: int, y1: int) -> void:
	var T := Look.TILE
	for y in range(y0, mini(y1, Game.tiles.size())):
		var row := Game.tiles[y]
		for x in range(x0, mini(x1, row.length())):
			var c := row[x]
			if c == "?":
				continue
			var r := Rect2(x * T, y * T, T, T)
			match c:
				"#":
					_draw_chip(ci, x, y, r)
				"o":
					ci.draw_rect(r, Look.PIT)
					ci.draw_arc(r.get_center(), T * 0.3, 0, TAU, 16, Look.PIT_EDGE * Color(1, 1, 1, 0.5), 1.0)
					ci.draw_arc(r.get_center(), T * 0.14, 0, TAU, 12, Look.PIT_EDGE, 1.0)
				"^":
					ci.draw_rect(r, Look.RAISED)
					# Copper pour: diagonal hatch.
					for i in 4:
						var o := i * T / 4.0
						ci.draw_line(r.position + Vector2(o, 0), r.position + Vector2(0, o), Look.VIA * Color(1, 1, 1, 0.18), 1.0)
						ci.draw_line(r.end - Vector2(o, 0), r.end - Vector2(0, o), Look.VIA * Color(1, 1, 1, 0.18), 1.0)
				"/":
					ci.draw_rect(r, Look.RAMP)
					for i in 3:  # chevrons: a step between levels
						var yy := r.position.y + (i + 0.6) * T / 3.0
						ci.draw_polyline(PackedVector2Array([Vector2(r.position.x + 6, yy), Vector2(r.get_center().x, yy - 5), Vector2(r.end.x - 6, yy)]), Look.TRACE_HOT, 1.0)
				"+":
					ci.draw_rect(r, Look.PCB)
					_draw_connector(ci, x, y, r)
				_:
					ci.draw_rect(r, Look.PCB)
			if _floorish(c) and c != "+":
				_draw_traces(ci, x, y, r)



func _draw_labels() -> void:
	var T := Look.TILE
	# Sector names as silkscreen reference designators; safe sectors tinted.
	var n := 1
	for reg in Game.room.get("regions", []):
		var rr := Rect2(float(reg["x"]) * T, float(reg["y"]) * T, float(reg["width"]) * T, float(reg["height"]) * T)
		if reg.get("safe", false):
			_labels.draw_rect(rr, Look.SAFE_TINT)
		if reg.get("kind") == "chamber":
			var pos := rr.position + Vector2(T * 1.2, T * 1.7)
			_labels.draw_string(_font, pos, "U%d  %s" % [n, String(reg.get("name", "")).to_upper()],
				HORIZONTAL_ALIGNMENT_LEFT, -1, 13, Look.SILK)
			n += 1


## Copper traces: buses along every 4th row and 5th column, plus short random
## stubs, joined by vias. Only drawn toward neighbouring floor, so traces
## follow the corridors like real routing.
func _draw_traces(ci: CanvasItem, x: int, y: int, r: Rect2) -> void:
	var c := r.get_center()
	var T := Look.TILE
	var hv := _hash(x, y)
	# Irregular bus spacing (hashed per row/column) and gaps, so it reads as
	# routed copper rather than graph paper.
	var bus_h := _hash(7, y) % 3 == 0 and _hash(x / 6, y) % 5 != 0
	var bus_v := _hash(x, 11) % 4 == 0 and _hash(x, y / 6) % 5 != 0
	var col := Look.TRACE_HOT if hv % 11 == 0 else Look.TRACE
	var e := _floorish(Game.tile_at(x + 1, y))
	var w := _floorish(Game.tile_at(x - 1, y))
	var s := _floorish(Game.tile_at(x, y + 1))
	var nn := _floorish(Game.tile_at(x, y - 1))
	# Parallel pairs on some buses (differential lines).
	var pair := hv % 3 == 0
	if bus_h:
		if e: ci.draw_line(c, c + Vector2(T / 2, 0), col, 2.0)
		if w: ci.draw_line(c, c - Vector2(T / 2, 0), col, 2.0)
		if pair and e and w: ci.draw_line(c + Vector2(-T / 2, 5), c + Vector2(T / 2, 5), Look.TRACE, 1.0)
		if not e: ci.draw_rect(Rect2(c - Vector2(3, 3), Vector2(6, 6)), Look.VIA)   # pad at a dead end
	if bus_v:
		if s: ci.draw_line(c, c + Vector2(0, T / 2), col, 2.0)
		if nn: ci.draw_line(c, c - Vector2(0, T / 2), col, 2.0)
		if pair and s and nn: ci.draw_line(c + Vector2(5, -T / 2), c + Vector2(5, T / 2), Look.TRACE, 1.0)
		if not s: ci.draw_rect(Rect2(c - Vector2(3, 3), Vector2(6, 6)), Look.VIA)
	if bus_h and bus_v:
		ci.draw_circle(c, 3.5, Look.VIA)
		ci.draw_circle(c, 1.5, Look.PCB)
	elif (bus_h or bus_v) and hv % 7 == 0:
		# 45-degree stub off the bus ending in a pad.
		var d := Vector2(1, 1 if hv % 2 == 0 else -1).normalized() * T * 0.38
		ci.draw_line(c, c + d, Look.TRACE, 1.5)
		ci.draw_rect(Rect2(c + d - Vector2(2.5, 2.5), Vector2(5, 5)), Look.VIA)
	elif hv % 23 == 0:
		# Lone SMD component: a tiny resistor with two pads.
		ci.draw_rect(Rect2(c - Vector2(6, 2.5), Vector2(4, 5)), Look.VIA)
		ci.draw_rect(Rect2(c + Vector2(2, -2.5), Vector2(4, 5)), Look.VIA)
		ci.draw_rect(Rect2(c - Vector2(2, 2), Vector2(4, 4)), Look.CHIP_TOP)


## Walls as IC packages: dark body, lighter top, gold pins on sides that face
## open floor, neon edge kept for readability.
func _draw_chip(ci: CanvasItem, x: int, y: int, r: Rect2) -> void:
	ci.draw_rect(r, Look.CHIP)
	ci.draw_rect(r.grow(-3), Look.CHIP_TOP)
	var T := Look.TILE
	var col := Look.WALL_EDGE
	var pins := [0.25, 0.5, 0.75]
	if _open(x, y - 1):
		ci.draw_line(r.position, Vector2(r.end.x, r.position.y), col, 2.0)
		for f in pins: ci.draw_line(r.position + Vector2(T * f, 1), r.position + Vector2(T * f, 5), Look.PIN, 2.0)
	if _open(x, y + 1):
		ci.draw_line(Vector2(r.position.x, r.end.y), r.end, col, 2.0)
		for f in pins: ci.draw_line(Vector2(r.position.x + T * f, r.end.y - 1), Vector2(r.position.x + T * f, r.end.y - 5), Look.PIN, 2.0)
	if _open(x - 1, y):
		ci.draw_line(r.position, Vector2(r.position.x, r.end.y), col, 2.0)
		for f in pins: ci.draw_line(r.position + Vector2(1, T * f), r.position + Vector2(5, T * f), Look.PIN, 2.0)
	if _open(x + 1, y):
		ci.draw_line(Vector2(r.end.x, r.position.y), r.end, col, 2.0)
		for f in pins: ci.draw_line(Vector2(r.end.x - 1, r.position.y + T * f), Vector2(r.end.x - 5, r.position.y + T * f), Look.PIN, 2.0)
	# Pin-1 dot on some chips.
	if _hash(x, y) % 9 == 0:
		ci.draw_circle(r.position + Vector2(8, 8), 2.0, Look.SILK)


## Doorways as gold edge-connector fingers across the opening.
func _draw_connector(ci: CanvasItem, x: int, y: int, r: Rect2) -> void:
	var horizontal := _open(x - 1, y) or _open(x + 1, y)
	for i in 5:
		var f := (i + 0.5) / 5.0
		if horizontal:
			ci.draw_rect(Rect2(r.position + Vector2(4, r.size.y * f - 1.5), Vector2(r.size.x - 8, 3)), Look.VIA * Color(1, 1, 1, 0.7))
		else:
			ci.draw_rect(Rect2(r.position + Vector2(r.size.x * f - 1.5, 4), Vector2(3, r.size.y - 8)), Look.VIA * Color(1, 1, 1, 0.7))


func _open(x: int, y: int) -> bool:
	var c := Game.tile_at(x, y)
	return c != "#" and c != "?"
