extends Node
## STATS (C): a collapsible panel on the left edge with the Upload's numbers.
## Everything shown comes from the latest snapshot/inventory (`you.stats` is
## the server's final result); "Modelled DPS" is our Build estimate.

var world: Node2D
var hud: CanvasLayer
var open := false
var _view: _Panel


func _ready() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 9
	add_child(layer)
	_view = _Panel.new()
	_view.owner_node = self
	layer.add_child(_view)
	var cfg := ConfigFile.new()
	if cfg.load("user://ui.cfg") == OK:
		open = bool(cfg.get_value("stats", "open", false))


func toggle() -> void:
	open = not open
	var cfg := ConfigFile.new()
	cfg.load("user://ui.cfg")
	cfg.set_value("stats", "open", open)
	cfg.save("user://ui.cfg")


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_C:
		var focus := get_viewport().gui_get_focus_owner()
		if focus is LineEdit or focus is TextEdit:
			return
		toggle()
		get_viewport().set_input_as_handled()


class _Panel extends Control:
	const W := 290.0
	const TAB_W := 22.0
	const TOP := 48.0
	var owner_node: Node
	var _font: Font
	var _t := 0.0

	func _ready() -> void:
		_font = ThemeDB.fallback_font
		mouse_filter = Control.MOUSE_FILTER_STOP

	func _process(delta: float) -> void:
		_t += delta
		var vp := get_viewport_rect().size
		var w := (W if owner_node.open else 0.0) + TAB_W
		position = Vector2(0, TOP)
		size = Vector2(w, vp.y - TOP - 130.0)
		visible = not Game.you().is_empty()
		if _t > 0.25:
			_t = 0.0
			queue_redraw()

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			var tab_x := W if owner_node.open else 0.0
			if event.position.x >= tab_x:
				owner_node.toggle()
				queue_redraw()
		accept_event()  # clicks on the panel never walk

	func _draw() -> void:
		var open: bool = owner_node.open
		var tab_x := W if open else 0.0
		# Tab on the edge.
		var tab := Rect2(Vector2(tab_x, 0), Vector2(TAB_W, 92))
		Look.draw_vtab(self, tab, ("◂ STATS" if open else "STATS ▸") + " [C]", _font, 11, Look.YOU)
		if not open:
			return
		draw_rect(Rect2(Vector2.ZERO, Vector2(W, size.y)), Color(0.02, 0.05, 0.09, 0.92))
		draw_line(Vector2(W, 0), Vector2(W, size.y), Look.YOU * Color(1, 1, 1, 0.6), 1.5)

		var you := Game.you()
		var st: Dictionary = you.get("stats", {})
		var y := 22.0
		# Header + XP
		draw_string(_font, Vector2(12, y), String(you.get("name", "UPLOAD")).to_upper(), HORIZONTAL_ALIGNMENT_LEFT, -1, 16, Look.YOU)
		draw_string(_font, Vector2(12, y), "LEVEL %d" % int(you.get("level", 1)), HORIZONTAL_ALIGNMENT_RIGHT, W - 24, 14, Look.SYSOP)
		y += 10
		var xp := float(you.get("xp", 0))
		var nxt := maxf(1.0, float(you.get("xpNext", 1)))
		draw_rect(Rect2(12, y, W - 24, 4), Color(0, 0, 0, 0.6))
		draw_rect(Rect2(12, y, (W - 24) * clampf(xp / nxt, 0, 1), 4), Look.SYSOP)
		y += 16
		draw_string(_font, Vector2(12, y), "%s / %s XP" % [_n(xp), _n(nxt)], HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Look.TEXT_DIM)
		y += 8

		y = _section(y, "VITALS")
		y = _row(y, "Integrity", "%d / %d" % [int(you.get("health", 0)), int(you.get("maxHealth", 0))], Look.MONSTER)
		y = _row(y, "Compute", "%d / %d" % [int(you.get("mana", 0)), int(you.get("maxMana", 0))], Color("#5aa8ff"))
		y = _row(y, "Restores", "%d / %d" % [int(you.get("potions", 0)), int(Game.inventory.get("maxPotions", 3))], Look.PLAYER)
		y = _row(y, "Armour", _n(float(st.get("armour", 0))))
		var htd := Build.hits_to_die(BuildLive.stats()) if BuildLive.ready() else INF
		if htd < INF:
			y = _row(y, "Elite hits to crash", "%.1f" % htd, Look.MONSTER if htd < float(BuildLive.stats().get("_hits_target", Build.HITS_TARGET)) else Look.PLAYER)
		y = _row(y, "Integrity per hit", "+%d" % int(st.get("lifeOnHit", 0)))
		y = _row(y, "Move speed", "%.1f tiles/s" % float(st.get("moveSpeed", 0)))

		y = _section(y, "OFFENSE")
		y = _row(y, "Weapon damage", "%d – %d" % [int(st.get("damageMin", 0)), int(st.get("damageMax", 0))], Look.RARITY["rare"])
		y = _row(y, "Attack speed", "%.2f×" % float(st.get("attackSpeed", 1)))
		y = _row(y, "Crit chance", "%d%%" % int(st.get("critChance", 0)))
		y = _row(y, "Crit damage", "%d%%" % int(st.get("critMultiplier", 150)))
		y = _row(y, "Cooldown recovery", "%d%%" % int(st.get("cooldownRecovery", 100)))
		y = _row(y, "Area size", "%d%%" % int(st.get("areaSize", 100)))
		y = _row(y, "Melee / Projectile / Area", "+%d / +%d / +%d%%" % [int(st.get("meleeDamage", 0)), int(st.get("projectileDamage", 0)), int(st.get("areaDamage", 0))])
		var dps := Build.dps(st, you.get("skills", []), Game.catalogue.get("skills", []))
		y = _row(y, "Modelled DPS", _n(dps), Look.YOU)
		y = _row(y, "Power (server)", _n(float(st.get("power", 0))), Look.TEXT_DIM)

		y = _section(y, "RUN")
		var dg: Dictionary = Game.snapshot.get("dungeon", {})
		y = _row(y, "Place", Look.PLACE.get(Game.mode(), Game.mode()))
		if dg.get("depth") != null:
			y = _row(y, "Layer", str(int(dg.get("depth", 0))))
		y = _row(y, "Checks", "%d / %d" % [Game.checks_met, Game.checks_total])

		y = _section(y, "MODULES")
		var eq: Dictionary = Game.inventory.get("equipment", {})
		for slot in ["weapon", "head", "body", "feet", "ring"]:
			var it = eq.get(slot)
			if y > size.y - 14:
				break
			if it == null:
				y = _row(y, slot.capitalize(), "— empty —", Look.TEXT_DIM)
				continue
			var col: Color = Look.RARITY.get(it.get("rarity", "normal"), Look.TEXT)
			draw_string(_font, Vector2(12, y), slot.to_upper(), HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Look.TEXT_DIM)
			draw_string(_font, Vector2(64, y), String(it.get("name", "?")), HORIZONTAL_ALIGNMENT_LEFT, W - 76, 11, col)
			y += 14
			for line in it.get("lines", []):
				if y > size.y - 6:
					break
				draw_string(_font, Vector2(64, y), String(line), HORIZONTAL_ALIGNMENT_LEFT, W - 76, 10, Look.TEXT_DIM)
				y += 12
			y += 3

	func _section(y: float, title: String) -> float:
		y += 14
		draw_string(_font, Vector2(12, y), title, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Look.YOU * Color(1, 1, 1, 0.8))
		draw_line(Vector2(12, y + 4), Vector2(W - 12, y + 4), Look.YOU * Color(1, 1, 1, 0.25), 1.0)
		return y + 18

	func _row(y: float, k: String, v: String, col: Color = Look.TEXT) -> float:
		draw_string(_font, Vector2(12, y), k, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Look.TEXT_DIM)
		draw_string(_font, Vector2(12, y), v, HORIZONTAL_ALIGNMENT_RIGHT, W - 24, 12, col)
		return y + 16

	func _n(v: float) -> String:
		if v >= 1000000.0:
			return "%.1fM" % (v / 1000000.0)
		if v >= 10000.0:
			return "%.1fk" % (v / 1000.0)
		return str(int(v))
