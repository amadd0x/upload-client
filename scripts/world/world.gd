extends Node2D
## The playable view: map + entities + camera, and turning player input into
## intents. Every intent is gated on what the server said is valid
## (`you.actions`, entity `actions`, walkable seen tiles) so we never earn
## warnings for asking the impossible.

signal notice(text: String, color: Color)

const HOLD_RESEND_S := 0.15   # hold-to-walk resend interval
const HOLD_MIN_DELTA := 0.75  # tiles the cursor must move before resending
const WASD_RESEND_S := 0.2    # keyboard walking: how often the heading is re-sent
const WASD_DISTANCE := 2.5    # tiles per heading command (replaced before it ends)

## Opt-in manual PvP. Off by default: clicking another Upload never attacks.
var pvp_enabled := false
## Optional hook (set by the inventory feature): called with a clicked ground
## item before anything is sent; returns true if it handled the click (e.g. a
## full bag), in which case World sends nothing and does not walk.
var item_click_guard: Callable

var map_view: Node2D
var entity_view: Node2D
var camera: Camera2D
var _holding := false
var _hold_t := 0.0
var _last_hold_target := Vector2.INF
var _wasd_dir := Vector2.ZERO   # heading currently being walked with the keyboard
var _wasd_t := 0.0
var _wasd_rids := {}            # requestIds of keyboard moves (their rejects stay quiet)
var _hold_attack_id := ""  # holding the button on a Corruption keeps swinging


func _ready() -> void:
	map_view = Node2D.new()
	map_view.set_script(load("res://scripts/world/map_view.gd"))
	add_child(map_view)
	entity_view = Node2D.new()
	entity_view.set_script(load("res://scripts/world/entity_view.gd"))
	add_child(entity_view)
	camera = Camera2D.new()
	camera.position_smoothing_enabled = true
	camera.position_smoothing_speed = 8.0
	add_child(camera)
	camera.make_current()
	Net.request_rejected.connect(_on_reject)
	Game.game_event.connect(_on_event)


func _process(delta: float) -> void:
	var you := Game.you()
	if not you.is_empty():
		camera.position = entity_view.display_pos(String(you["id"]), Look.entity_pos(you)) * Look.TILE
	var mouse := mouse_tiles()
	var hov := entity_at(mouse)
	entity_view.hovered_id = String(hov.get("id", ""))

	_wasd(delta)
	if _hold_attack_id != "":
		_hold_t += delta
		var m := Game.entity(_hold_attack_id)
		if m.is_empty() or not "attack" in m.get("actions", []):
			_hold_attack_id = ""
		elif _hold_t >= HOLD_RESEND_S and you.get("state") == "idle" and you.get("queued") == null:
			_hold_t = 0.0
			Net.send_intent("attack", {"targetId": _hold_attack_id})
	elif _holding:
		_hold_t += delta
		if _hold_t >= HOLD_RESEND_S and mouse.distance_to(_last_hold_target) > HOLD_MIN_DELTA:
			_hold_t = 0.0
			if Game.is_walkable_point(mouse) and Game.can("move"):
				_last_hold_target = mouse
				var wm := Game.wire_point(mouse)
				Net.send_intent("move", {"x": wm.x, "y": wm.y})


## WASD walking: hold keys to walk along a heading. The server walks as far
## as the way is clear, so no path or tile checks are needed. Releasing sends
## `stop`. Taking the keyboard hands control back from the autopilot.
func _wasd(delta: float) -> void:
	var focus := get_viewport().gui_get_focus_owner()
	var typing := focus is LineEdit or focus is TextEdit
	var dir := Vector2.ZERO
	if not typing:
		dir = Vector2(
			float(Input.is_physical_key_pressed(KEY_D)) - float(Input.is_physical_key_pressed(KEY_A)),
			float(Input.is_physical_key_pressed(KEY_S)) - float(Input.is_physical_key_pressed(KEY_W)))
	if dir == Vector2.ZERO:
		if _wasd_dir != Vector2.ZERO:
			_wasd_dir = Vector2.ZERO
			if Game.can("stop") and Game.you().get("state") == "moving":
				Net.send_intent("stop")
		return
	var ap := get_parent().get_node_or_null("Autopilot")
	if ap and ap.active:
		ap.set_active(false)
	_holding = false
	_hold_attack_id = ""
	_wasd_t += delta
	if dir != _wasd_dir or _wasd_t >= WASD_RESEND_S:
		if Game.can("move"):
			_wasd_dir = dir
			_wasd_t = 0.0
			var rid := Net.send_intent("move", {"direction": snappedf(dir.angle(), 0.0001), "distance": WASD_DISTANCE})
			_wasd_rids[rid] = true


func mouse_tiles() -> Vector2:
	return get_global_mouse_position() / Look.TILE


## Topmost entity whose body is under the point (tiles), or {}.
func entity_at(p: Vector2) -> Dictionary:
	var best := {}
	var best_d := INF
	for e in Game.entities():
		if e.get("kind") == "area":
			continue
		var d := p.distance_to(entity_view.display_pos(String(e["id"]), Look.entity_pos(e)))
		if d <= float(e.get("radius", 0.4)) + 0.35 and d < best_d:
			best = e
			best_d = d
	return best


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				var under := entity_at(mouse_tiles())
				var walked := click(mouse_tiles(), mb.shift_pressed)
				_holding = walked
				_hold_t = 0.0
				_last_hold_target = mouse_tiles()
				if not walked and under.get("kind") == "monster" and primary_action(under) == "attack":
					_hold_attack_id = String(under["id"])
			else:
				_holding = false
				_hold_attack_id = ""
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP:
			camera.zoom = (camera.zoom * 1.1).clamp(Vector2(0.4, 0.4), Vector2(3, 3))
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			camera.zoom = (camera.zoom / 1.1).clamp(Vector2(0.4, 0.4), Vector2(3, 3))
	elif event is InputEventKey and event.pressed and not event.echo:
		match (event as InputEventKey).keycode:
			KEY_X: stop()
			KEY_E: use_potion()
			KEY_G: greet_nearest()
			KEY_R: respawn()


## Left click at a point in tiles. Does the entity's primary action if one is
## offered, otherwise walks there. Returns true if it started a walk.
func click(p: Vector2, shift := false) -> bool:
	var e := entity_at(p)
	if not e.is_empty():
		if e.get("kind") == "item" and item_click_guard.is_valid() and item_click_guard.call(e):
			return false
		var act := primary_action(e, shift)
		if act != "":
			Net.send_intent(act, {"targetId": e["id"]})
			entity_view.mark_click(Look.entity_pos(e))
			return false
	return walk_to(p)


## Which intent a plain click means for this entity, from its offered actions.
func primary_action(e: Dictionary, shift := false) -> String:
	var acts: Array = e.get("actions", [])
	match e.get("kind"):
		"monster":
			return "attack" if "attack" in acts else ""
		"player":
			if "greet" in acts:
				return "greet"
			if pvp_enabled and shift and "attack" in acts:
				return "attack"
			return ""
		"item", "key", "rune":
			return "pick_up" if "pick_up" in acts else ""
		"chest", "portal", "door":
			return "interact" if "interact" in acts else ""
		"shrine":
			# A corrupted shrine kills you: only on purpose (shift-click).
			return "interact" if shift and "interact" in acts else ""
	return ""


func walk_to(p: Vector2) -> bool:
	if not Game.can("move"):
		if Game.you().get("state") == "dead":
			notice.emit("You crashed. Press R to reboot.", Look.MONSTER)
		return false
	if not Game.is_walkable_point(p):
		notice.emit("Can't route there.", Look.TEXT_DIM)
		return false
	var wp := Game.wire_point(p)
	Net.send_intent("move", {"x": wp.x, "y": wp.y})
	entity_view.mark_click(p)
	return true


func stop() -> void:
	_holding = false
	_wasd_dir = Vector2.ZERO
	_hold_attack_id = ""
	if Game.can("stop"):
		Net.send_intent("stop")


func use_potion() -> void:
	if Game.can("use_potion"):
		Net.send_intent("use_potion")
	else:
		notice.emit("Restore not available.", Look.TEXT_DIM)


func respawn() -> void:
	if Game.can("respawn"):
		Net.send_intent("respawn")


func greet_nearest() -> void:
	var you_p := Look.entity_pos(Game.you())
	var best := {}
	for e in Game.entities():
		if e.get("kind") == "player" and "greet" in e.get("actions", []):
			if best.is_empty() or you_p.distance_to(Look.entity_pos(e)) < you_p.distance_to(Look.entity_pos(best)):
				best = e
	if best.is_empty():
		notice.emit("No Upload in range to greet.", Look.TEXT_DIM)
	else:
		Net.send_intent("greet", {"targetId": best["id"]})


func _r(v: float) -> float:
	return snappedf(v, 0.01)


func _on_reject(msg: Dictionary, _req: Dictionary) -> void:
	if _wasd_rids.erase(msg.get("requestId")):
		return  # walking into a wall is expected, not worth a feed line
	var col := Look.MONSTER if msg.get("tier") != "normal" else Look.TEXT_DIM
	notice.emit(String(msg.get("message", msg.get("code", "rejected"))), col)


func _on_event(ev: Dictionary) -> void:
	var me := String(Game.you().get("id", ""))
	match ev.get("type"):
		"action_interrupted":
			notice.emit("Interrupted: %s (%s)" % [ev.get("action"), ev.get("reason")], Look.TEXT_DIM)
		"death":
			if ev.get("entityId") == me:
				notice.emit("CRASH. Integrity lost. Press R to reboot.", Look.MONSTER)
			elif ev.get("killerId") == me:
				notice.emit("Corruption purged.", Look.PLAYER)
		"respawn":
			if ev.get("entityId") == me:
				notice.emit("Rebooted.", Look.YOU)
		"item_picked_up":
			if ev.get("by") == me:
				notice.emit("Acquired Module: %s" % ev.get("item", {}).get("name", "?"), Look.RARITY.get(ev.get("item", {}).get("rarity", "normal"), Look.TEXT))
		"chest_opened":
			if ev.get("by") == me:
				notice.emit("Cache decrypted.", Look.RARITY["rare"])
		"key_picked_up":
			notice.emit("Cert acquired (%d)." % int(ev.get("keys", 0)), Look.RARITY["rare"])
		"door_opened":
			notice.emit("Firewall breached.", Look.PLAYER)
		"room_cleared":
			notice.emit("Sector clean. The Uplink is open.", Look.PLAYER)
		"level_up":
			if ev.get("entityId") == me:
				notice.emit("Upload expanded to level %d." % int(ev.get("level", 0)), Look.YOU)
		"greeted":
			notice.emit("%s greeted %s." % [ev.get("fromName", "?"), "you" if ev.get("toId") == me else "an Upload"], Look.SYSOP)
		"requirement_met":
			notice.emit("CHECK %s: %s (%d/%d)" % [ev.get("checkId"), ev.get("name"), int(ev.get("met", 0)), int(ev.get("total", 22))], Look.PLAYER)
		"milestone_met":
			notice.emit("MILESTONE: %s" % ev.get("name"), Look.BOSS)
		"dungeon_complete":
			notice.emit("Kernel defeated. Layer complete.", Look.BOSS)
		"warning":
			notice.emit("Server warning: %s" % ev.get("message", JSON.stringify(ev)), Look.ELITE)
