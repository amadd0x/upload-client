extends CanvasLayer
## Heads-up display: location, Integrity/Compute/XP, Restores, checks,
## a feed of what happened, and place buttons gated on `you.actions`.

const FEED_LINES := 9

var world: Node2D
var _place: Label
var _checks: Label
var _hp: ProgressBar
var _mp: ProgressBar
var _xp: ProgressBar
var _stats: Label
var _feed: RichTextLabel
var _buttons := {}  # name -> Button
var _feed_lines: Array[String] = []


func _ready() -> void:
	layer = 5
	_build()
	Game.snapshot_received.connect(_on_snapshot)
	Game.checks_changed.connect(_on_checks)
	Net.status_changed.connect(func(s):
		if s == "offline" and Net._want_connected: push_line("Link lost. Reconnecting…", Look.ELITE)
		elif s == "online": push_line("Link established.", Look.YOU))
	Net.server_closing.connect(func(reason, _m):
		if reason == "replaced":
			push_line("Link taken by another session. Press F9 to reclaim it.", Look.ELITE))
	if world:
		world.notice.connect(push_line)
	_on_checks()


func push_line(text: String, color: Color = Look.TEXT) -> void:
	_feed_lines.append("[color=#%s]%s[/color]" % [color.to_html(false), text.replace("[", "(")])
	while _feed_lines.size() > FEED_LINES:
		_feed_lines.pop_front()
	_feed.text = "\n".join(_feed_lines)


func _on_checks() -> void:
	_checks.text = "CHECKS %d/%d" % [Game.checks_met, Game.checks_total]


func _on_snapshot(snap: Dictionary) -> void:
	var you: Dictionary = snap.get("you", {})
	var d: Dictionary = snap.get("dungeon", {})
	var m := String(d.get("mode", ""))
	var where: String = Look.PLACE.get(m, m.to_upper())
	if m == "ranked":
		where += "  ·  LAYER %d" % int(d.get("depth", 0))
	for reg in Game.room.get("regions", []):
		if reg.get("id") == d.get("regionId"):
			where += "  ·  SECTOR " + String(reg.get("name", "")).to_upper()
			break
	if you.get("safe", false):
		where += "  ·  SANDBOX (safe)"
	_place.text = where

	_hp.max_value = float(you.get("maxHealth", 100))
	_hp.value = float(you.get("health", 0))
	_mp.max_value = float(you.get("maxMana", 100))
	_mp.value = float(you.get("mana", 0))
	_xp.max_value = maxf(1.0, float(you.get("xpNext", 1)))
	_xp.value = float(you.get("xp", 0))
	_stats.text = "L%d  ·  INTEGRITY %d/%d  ·  COMPUTE %d/%d  ·  RESTORE ×%d  ·  %s" % [
		int(you.get("level", 1)), int(you.get("health", 0)), int(you.get("maxHealth", 0)),
		int(you.get("mana", 0)), int(you.get("maxMana", 0)), int(you.get("potions", 0)),
		String(you.get("state", "")).to_upper()]

	_buttons["sim"].visible = Game.can("enter_dungeon")
	_buttons["stack"].visible = Game.can("enter_dungeon")
	_update_checkpoint()
	_buttons["checkpoint"].visible = Game.can("enter_dungeon") and _checkpoint > 0
	_buttons["checkpoint"].text = "ENTER DEEP STACK AT %d" % _checkpoint
	_buttons["leave"].visible = Game.can("leave_dungeon")
	_buttons["reboot"].visible = Game.can("respawn")


## Highest checkpoint reached (6, 11, 16, ...): our deepest floor from the
## autopilot's record or this session, whichever is deeper. 0 if none.
var _checkpoint := 0
var _deepest := 0
var _cp_read_at := -1e9

func _update_checkpoint() -> void:
	var depth := int(Game.snapshot.get("dungeon", {}).get("depth", 0))
	if Game.mode() == "ranked":
		_deepest = maxi(_deepest, depth)
	var t := Time.get_ticks_msec() / 1000.0
	if t - _cp_read_at > 5.0:
		_cp_read_at = t
		var cfg := ConfigFile.new()
		if cfg.load("user://autopilot.cfg") == OK:
			_deepest = maxi(_deepest, int(cfg.get_value("autopilot", "best_depth", 0)))
	_checkpoint = 0 if _deepest < 6 else 1 + 5 * ((_deepest - 1) / 5)


func _build() -> void:
	var root := Control.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(root)

	# Top bar: where you are, checks, place buttons.
	var top := HBoxContainer.new()
	top.set_anchors_preset(Control.PRESET_TOP_WIDE)
	top.offset_left = 12; top.offset_top = 8; top.offset_right = -12
	top.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(top)
	_place = _label("", 16, Look.YOU)
	_place.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top.add_child(_place)
	_buttons["sim"] = _button("ENTER SIMULATION", func(): Net.send_intent("enter_dungeon", {"mode": "practice"}))
	_buttons["stack"] = _button("ENTER DEEP STACK", func(): Net.send_intent("enter_dungeon", {"mode": "ranked"}))
	# A new run at our highest checkpoint (SPEC: enter_dungeon depth). Drops a paused run.
	_buttons["checkpoint"] = _button("ENTER DEEP STACK AT ?", func():
		if _checkpoint > 0: Net.send_intent("enter_dungeon", {"mode": "ranked", "depth": _checkpoint, "restart": true}))
	_buttons["checkpoint"].tooltip_text = "Start a new run at your highest checkpoint (ends any paused run)"
	_buttons["leave"] = _button("RETURN TO SANDBOX", func(): Net.send_intent("leave_dungeon"))
	_buttons["reboot"] = _button("REBOOT [R]", func(): if Game.can("respawn"): Net.send_intent("respawn"))
	for k in ["sim", "stack", "checkpoint", "leave", "reboot"]:
		_buttons[k].visible = false
		top.add_child(_buttons[k])
	_checks = _label("CHECKS ?/22", 16, Look.PLAYER)
	top.add_child(_checks)

	# Feed, right side.
	_feed = RichTextLabel.new()
	_feed.bbcode_enabled = true
	_feed.fit_content = true
	_feed.scroll_active = false
	_feed.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_feed.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	_feed.offset_left = -440; _feed.offset_top = 44; _feed.offset_right = -12; _feed.offset_bottom = 260
	_feed.add_theme_font_size_override("normal_font_size", 13)
	root.add_child(_feed)

	# Bottom: bars and stat line.
	var bottom := VBoxContainer.new()
	bottom.set_anchors_preset(Control.PRESET_BOTTOM_WIDE)
	bottom.offset_left = 12; bottom.offset_right = -12; bottom.offset_top = -78; bottom.offset_bottom = -10
	bottom.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(bottom)
	_hp = _bar(Look.MONSTER)
	_mp = _bar(Color("#5aa8ff"))
	_xp = _bar(Look.SYSOP, 4)
	bottom.add_child(_hp)
	bottom.add_child(_mp)
	bottom.add_child(_xp)
	_stats = _label("", 13, Look.TEXT)
	bottom.add_child(_stats)
	var help := _label("WASD walk · CLICK move/act · 1-5 skills · E restore · X stop · Q autopilot · I bag · C stats · G greet · R reboot · SHIFT+CLICK shrine · F1 log", 11, Look.TEXT_DIM)
	bottom.add_child(help)


func _label(text: String, size: int, col: Color) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", col)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l


func _button(text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	b.pressed.connect(cb)
	return b


func _bar(col: Color, height := 8) -> ProgressBar:
	var b := ProgressBar.new()
	b.show_percentage = false
	b.custom_minimum_size = Vector2(0, height)
	var fill := StyleBoxFlat.new()
	fill.bg_color = col
	var bg := StyleBoxFlat.new()
	bg.bg_color = Color(col, 0.15)
	b.add_theme_stylebox_override("fill", fill)
	b.add_theme_stylebox_override("background", bg)
	b.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return b
