extends Node
## Root: sign-in, the game world + HUD, and a link console overlay (F1).
##
## User args (after `--`):
##   --smoke          exit 0 once signed in and the world arrived (headless OK)
##   --autotest       scripted practice-mode run of the core loop (scripts/dev/autotest.gd)
##   --test=<name>    run scripts/dev/test_<name>.gd (same contract as autotest)
##   --shot=<path>    save a screenshot after a few seconds in the world (needs a window)

var _status: Label
var _summary: Label
var _log: RichTextLabel
var _signin: HBoxContainer
var _token_edit: LineEdit
var _smoke := false
var _got := {}
var _console: CanvasLayer
var world: Node2D
var hud: CanvasLayer


func _ready() -> void:
	_smoke = "--smoke" in OS.get_cmdline_user_args()
	RenderingServer.set_default_clear_color(Look.BG)
	var perf := Node.new()
	perf.set_script(load("res://scripts/dev/perf_log.gd"))
	add_child(perf)
	world = Node2D.new()
	world.set_script(load("res://scripts/world/world.gd"))
	add_child(world)
	hud = CanvasLayer.new()
	hud.set_script(load("res://scripts/ui/hud.gd"))
	hud.world = world
	add_child(hud)
	# Feature modules: each owns one stream of work (see CLAUDE.md "Features").
	for f in ["skills", "inventory_panel", "daemons", "autopilot", "stats_panel", "build_history", "leaderboard"]:
		var n := Node.new()
		n.name = f.to_pascal_case()
		n.set_script(load("res://scripts/features/%s.gd" % f))
		n.world = world
		n.hud = hud
		add_child(n)
	_console = CanvasLayer.new()
	_console.layer = 20
	add_child(_console)
	_build_ui()
	Game.welcomed.connect(func(_w): if not _smoke: _console.visible = false)
	for arg in OS.get_cmdline_user_args():
		if arg == "--autotest":
			var t := Node.new()
			t.set_script(load("res://scripts/dev/autotest.gd"))
			t.world = world
			add_child(t)
		elif arg.begins_with("--test="):
			# Scripted test: scripts/dev/test_<name>.gd, given `world` like autotest.
			var t := Node.new()
			t.set_script(load("res://scripts/dev/test_%s.gd" % arg.trim_prefix("--test=")))
			t.world = world
			add_child(t)
		elif arg.begins_with("--shot=") and not "--autotest" in OS.get_cmdline_user_args():
			_take_shot_later(arg.trim_prefix("--shot="))
	Net.status_changed.connect(_on_status)
	Net.request_rejected.connect(_on_reject)
	Net.server_closing.connect(func(r, m): _append("[color=orange]closing: %s %s[/color]" % [r, m]))
	Game.welcomed.connect(func(w): _mark("welcome"); _append("Signed in as [b]%s[/b] (resumed=%s)" % [w.get("name"), w.get("resumed")]))
	Game.catalogue_changed.connect(func(_c): _mark("catalogue"))
	Game.room_changed.connect(func(r): _mark("room"); _append("Room: %s (%s) %dx%d" % [r.get("name"), r.get("mode"), r.get("width"), r.get("height")]))
	Game.inventory_changed.connect(func(_i): _mark("inventory"))
	Game.snapshot_received.connect(_on_snapshot)
	Game.game_event.connect(_on_event)

	var token := TokenStore.load_token()
	if token == "":
		if _smoke:
			printerr("[smoke] no token: set DUNGEON_TOKEN or .env")
			get_tree().quit(2)
			return
		_signin.visible = true
		_append("No token found. Paste your team token to sign in.")
	else:
		_start(token)

	if _smoke:
		get_tree().create_timer(20.0).timeout.connect(func():
			printerr("[smoke] timed out; got: %s" % _got.keys())
			get_tree().quit(1))


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_F1:
		_console.visible = not _console.visible
	elif event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_F9:
		Net.reconnect()


func _take_shot_later(path: String) -> void:
	await get_tree().create_timer(6.0).timeout
	var img := get_viewport().get_texture().get_image()
	img.save_png(path)
	print("[shot] saved ", path)
	if not "--autotest" in OS.get_cmdline_user_args():
		Net.disconnect_from_server()
		get_tree().quit(0)


func _start(token: String) -> void:
	var url := TokenStore.load_url()
	if url == "":
		_status.text = "Link: no server set (DUNGEON_URL in the environment or .env)"
		if _smoke:
			printerr("[smoke] FAIL: no server set (DUNGEON_URL in the environment or .env)")
			get_tree().quit(1)
		return
	_signin.visible = false
	Net.connect_to_server(token, url)


func _mark(what: String) -> void:
	_got[what] = true
	if _smoke and _got.has_all(["welcome", "catalogue", "room", "inventory", "snapshot"]):
		print("[smoke] OK: signed in and received the world")
		Net.disconnect_from_server()
		get_tree().quit(0)


func _on_status(s: String) -> void:
	_status.text = "Link: %s" % s


func _on_reject(msg: Dictionary, _req: Dictionary) -> void:
	_append("[color=red]reject %s (%s): %s[/color]" % [msg.get("code"), msg.get("tier"), msg.get("message")])
	if msg.get("code") == "invalid_token":
		TokenStore.clear_saved_token()
		_signin.visible = true
		_console.visible = true


func _on_snapshot(snap: Dictionary) -> void:
	if not _got.has("snapshot"):
		_mark("snapshot")
	var you: Dictionary = snap.get("you", {})
	var dungeon: Dictionary = snap.get("dungeon", {})
	_summary.text = "Upload %s  L%s  Integrity %s/%s  Compute %s/%s  @(%.1f, %.1f)  %s  | %d entities | %s" % [
		you.get("name", "?"), you.get("level", "?"),
		you.get("health", "?"), you.get("maxHealth", "?"),
		you.get("mana", "?"), you.get("maxMana", "?"),
		float(you.get("x", 0)), float(you.get("y", 0)), you.get("state", "?"),
		snap.get("entities", []).size(), dungeon.get("mode", "?")]


func _on_event(ev: Dictionary) -> void:
	match ev.get("type"):
		"requirement_met", "milestone_met":
			_append("[color=lime]%s[/color] %s" % [ev.get("type"), JSON.stringify(ev)])
		"warning":
			_append("[color=yellow]server warning[/color] %s" % JSON.stringify(ev))


func _append(bb: String) -> void:
	_log.append_text(bb + "\n")


func _build_ui() -> void:
	var bg := ColorRect.new()
	bg.color = Color(0.02, 0.03, 0.06, 0.94)
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	_console.add_child(bg)

	var box := VBoxContainer.new()
	box.set_anchors_preset(Control.PRESET_FULL_RECT)
	box.offset_left = 16; box.offset_top = 16; box.offset_right = -16; box.offset_bottom = -16
	_console.add_child(box)

	var title := Label.new()
	title.text = "UPLOAD // link console"
	title.add_theme_color_override("font_color", Color("#38f2ff"))
	title.add_theme_font_size_override("font_size", 24)
	box.add_child(title)

	_status = Label.new()
	_status.text = "Link: offline"
	box.add_child(_status)

	_summary = Label.new()
	_summary.add_theme_color_override("font_color", Color("#9be7ff"))
	box.add_child(_summary)

	_signin = HBoxContainer.new()
	_signin.visible = false
	_token_edit = LineEdit.new()
	_token_edit.secret = true
	_token_edit.placeholder_text = "dgn_…"
	_token_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var btn := Button.new()
	btn.text = "Sign in"
	btn.pressed.connect(func():
		var t := _token_edit.text.strip_edges()
		if t != "":
			TokenStore.save_token(t)
			_start(t))
	_signin.add_child(_token_edit)
	_signin.add_child(btn)
	box.add_child(_signin)

	_log = RichTextLabel.new()
	_log.bbcode_enabled = true
	_log.scroll_following = true
	_log.size_flags_vertical = Control.SIZE_EXPAND_FILL
	box.add_child(_log)
