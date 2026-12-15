extends Node
## Daemons: four client-side assists that only send normal intents built from
## what the server already told us (fair-play line in CLAUDE.md).
##
##   F5 EVADE    you.danger[] -> `move` to its `exit` (Jump if it lands too soon)
##   F6 RESTORE  low Integrity -> `use_potion` (Restore) or `mend` (Defrag)
##   F7 EQUIP    bag item with `upgrade: true` -> `equip`, one per inventory message
##   F8 LOOT     idle, safe, nothing hunting you -> `pick_up` nearby items/keys/runes
##
## Every intent is gated on `you.actions`, entity `actions` or
## `you.skills[].usable`; all Daemons share a ~3/s send budget; nothing acts
## while crashed (dead); Daemons never target or touch other players.
## Toggles persist in user://daemons.cfg.

const CFG_PATH := "user://daemons.cfg"
const NAMES := ["dodge", "restore", "equip", "loot"]
const LABELS := {"dodge": "EVADE", "restore": "RESTORE", "equip": "EQUIP", "loot": "LOOT"}
const KEYS := {KEY_F5: "dodge", KEY_F6: "restore", KEY_F7: "equip", KEY_F8: "loot"}

## Send budget shared by all Daemons: ~3 a second, small burst for a dodge.
const RATE_PER_S := 3.0
const BURST := 2.0

## Restore. Below 35% a potion (40) or Defrag (35, 56 with Greater) is always
## fully absorbed and clearly "hurt" (see the K-14 notes in the report/commit).
var restore_at := 0.35  # the autopilot raises this at depth (in memory only)
const POTION_BUSY_S := 2.4     # potion heals over 2 s
const MEND_BUSY_S := 0.8

## Evade.
const DODGE_RETRY_S := 0.45    # re-check a dodge that didn't take
const DODGE_MAX_TRIES := 3
const DODGE_MARGIN_TICKS := 5.0  # latency + the server's turnaround

## Loot.
const LOOT_RANGE := 6.0
const LOOT_IDLE_S := 0.5
const LOOT_RETRY_S := 2.5
const LOOT_MAX_TRIES := 2

## Equip.
const EQUIP_TIMEOUT_S := 3.0
const SETTLE_S := 1.0          # after a room/inventory change, let the dust settle

var world: Node2D
var hud: CanvasLayer

var enabled := {"dodge": true, "restore": true, "equip": true, "loot": true}
## Set by the autopilot while it flies: it leaves lingering areas (burning
## ground) itself, Jump first and away from monsters; two movers would fight.
var areas_handled_elsewhere := false

var _budget := BURST
var _buttons := {}
var _ours := {}             # requestId -> {"kind": ..., "id": ...}
var _now := 0.0             # seconds since start (local clock, presentation/pacing only)

var _dodges := {}           # danger key -> {"t": last send, "tries": n}
var _no_exit_logged := {}
var _heal_busy_until := 0.0
var _equip_waiting := false
var _equip_sent_at := 0.0
var _equip_skip := {}       # item ids not to auto-equip again
var _equip_stats := -1      # you.stats hash when we last equipped; -1 once it has changed
var _equipped_by_us := {}
var _loot_tries := {}       # entity id -> {"t": last send, "n": tries}
var _idle_since := -1.0
var _room_at := -100.0
var _inv_at := -100.0


func _ready() -> void:
	_load()
	_build_ui()
	Game.inventory_changed.connect(_on_inventory)
	Game.game_event.connect(_on_event)
	Game.room_changed.connect(_on_room)
	Net.request_rejected.connect(_on_reject)
	Game.snapshot_received.connect(func(snap: Dictionary): BuildDial.on_depth(int(snap.get("dungeon", {}).get("depth", 0))))


func _process(delta: float) -> void:
	_now += delta
	_budget = minf(BURST, _budget + RATE_PER_S * delta)
	if Game.snapshot.is_empty() or Net.status != "online":
		return
	var you := Game.you()
	if you.is_empty() or you.get("state") == "dead":
		_idle_since = -1.0
		return
	if you.get("state") == "idle":
		if _idle_since < 0.0:
			_idle_since = _now
	else:
		_idle_since = -1.0
	if _budget < 1.0 or _now - _room_at < SETTLE_S:
		return
	# Priority: get out of the blast, then patch up, then gear, then loot.
	if enabled["dodge"] and _try_dodge(you):
		return
	if enabled["restore"] and _try_restore(you):
		return
	if enabled["equip"] and _try_equip(you):
		return
	if enabled["loot"]:
		_try_loot(you)


# --- Evade ---------------------------------------------------------------

func _try_dodge(you: Dictionary) -> bool:
	var danger: Array = you.get("danger", [])
	if danger.is_empty():
		return false
	# The soonest pending hit matters most; lingering areas (no landsAt) after.
	var pick: Dictionary = {}
	var pick_lands := INF
	for d in danger:
		var lands = d.get("landsAt")
		if lands == null and areas_handled_elsewhere:
			continue
		var t := float(lands) if lands != null else 1.0e12
		if pick.is_empty() or t < pick_lands:
			pick = d
			pick_lands = t
	if pick.is_empty():
		return false
	var key := _danger_key(pick)
	var ex = pick.get("exit")
	if ex == null:
		if not _no_exit_logged.has(key):
			_no_exit_logged[key] = true
			_say("EVADE: no clear exit from %s" % _source_name(pick), Look.ELITE)
		return false
	var exit_p := Vector2(float(ex["x"]), float(ex["y"]))
	var here := Look.entity_pos(you)
	var st: Dictionary = _dodges.get(key, {})
	if not st.is_empty():
		# Already sent for this warning. Only act again if we're still inside
		# and not on our way out (the player moved us back in, or it didn't take).
		if int(st["tries"]) >= DODGE_MAX_TRIES or _now - float(st["t"]) < DODGE_RETRY_S:
			return false
		if _heading_to(you, exit_p):
			return false
	var dist := here.distance_to(exit_p)
	var stats: Dictionary = you.get("stats", {})
	var speed := maxf(0.5, float(stats.get("moveSpeed", 6.0)))
	var tick_rate := float(Game.welcome.get("tickRate", 30))
	var walk_ticks := dist / speed * tick_rate + DODGE_MARGIN_TICKS
	var ticks_left := pick_lands - Game.est_tick() if pick.get("landsAt") != null else INF
	var dash := Game.skill("dash")
	var can_dash: bool = bool(dash.get("usable", false)) and Game.can("dash")
	var sent := false
	if walk_ticks > ticks_left and can_dash and dist > 0.05:
		var rng := float(dash.get("range", 5.0)) if dash.get("range") != null else 5.0
		var dir := here.angle_to_point(exit_p)
		var dist_go := minf(dist + 0.3, rng)
		sent = _send("use_skill", {"skillId": "dash", "direction": snappedf(dir, 0.0001), "distance": snappedf(dist_go, 0.01)}, "dodge", key)
		if sent:
			_say("EVADE: Jump clear of %s" % _source_name(pick), Look.YOU)
	elif Game.can("move"):
		var p := Game.wire_point(exit_p)
		if not Game.is_walkable_point(p):
			return false  # the server's exit sits on a wall edge: autopilot steps out instead
		sent = _send("move", {"x": p.x, "y": p.y}, "dodge", key)
		if sent:
			_say("EVADE: stepping out of %s (%.1f tiles)" % [_source_name(pick), dist], Look.YOU)
	if sent:
		_dodges[key] = {"t": _now, "tries": int(st.get("tries", 0)) + 1}
	return sent


func _danger_key(d: Dictionary) -> String:
	var when = d.get("landsAt")
	if when == null:
		return "%s~%s" % [d.get("sourceId", "?"), str(d.get("expiresAt"))]
	return "%s@%d" % [d.get("sourceId", "?"), int(when)]


func _heading_to(you: Dictionary, p: Vector2) -> bool:
	var path: Array = you.get("path", [])
	if path.is_empty():
		return false
	var last: Array = path[path.size() - 1]
	return Vector2(float(last[0]), float(last[1])).distance_to(p) < 0.6


func _source_name(d: Dictionary) -> String:
	var e := Game.entity(String(d.get("sourceId", "")))
	if e.is_empty():
		return "the warned zone"
	if e.get("kind") == "area":
		return "burning ground"
	return Look.entity_label(e)


# --- Restore -------------------------------------------------------------

func _try_restore(you: Dictionary) -> bool:
	if _now < _heal_busy_until or you.get("safe", false):
		return false
	var hp := float(you.get("health", 0))
	var mx := maxf(1.0, float(you.get("maxHealth", 100)))
	if hp <= 0.0 or hp / mx >= restore_at:
		return false
	if Game.can("use_potion") and int(you.get("potions", 0)) > 0:
		if _send("use_potion", {}, "potion", ""):
			_heal_busy_until = _now + POTION_BUSY_S
			_say("RESTORE: Integrity %d%% - Restore injected" % int(hp / mx * 100.0), Look.PLAYER)
			return true
	var mend := Game.skill("mend")
	# Defrag roots us for its windup: never start it inside a hit zone (EVADE first).
	var in_danger := not (you.get("danger", []) as Array).is_empty() or Game.in_hazard(Look.entity_pos(you), 0.2)
	in_danger = in_danger or not Game.hit_risk(Look.entity_pos(you), Game.cast_ticks("mend")).is_empty()
	if bool(mend.get("usable", false)) and Game.can("mend") and not in_danger:
		if _send("use_skill", {"skillId": "mend"}, "mend", ""):
			_heal_busy_until = _now + MEND_BUSY_S
			_say("RESTORE: Integrity %d%% - Defrag running" % int(hp / mx * 100.0), Look.PLAYER)
			return true
	return false


# --- Equip ---------------------------------------------------------------

func _try_equip(_you: Dictionary) -> bool:
	if _equip_waiting:
		if _now - _equip_sent_at < EQUIP_TIMEOUT_S:
			return false
		_equip_waiting = false
	# Never while a place change could be in flight (enter_dungeon is offered in
	# the Gatehouse): the bag would be swapped under the request (not_in_bag).
	if not Game.can("equip") or Game.can("enter_dungeon") or _now - _inv_at < SETTLE_S:
		return false
	# you.stats lags the inventory: judged against stats still holding the old
	# item, the old item looks better and we swapped back and forth (body
	# armour 5 times in 5 s). Wait until the snapshot shows the new gear.
	if _equip_stats != -1:
		if Game.you().get("stats", {}).hash() == _equip_stats and _now - _equip_sent_at < 2.0 * EQUIP_TIMEOUT_S:
			return false
		_equip_stats = -1
	var candidates: Array = Game.inventory.get("bag", [])
	if BuildLive.ready():
		# Build optimiser: only the damage model's pick (may be none even if the server flags upgrades).
		var pick := BuildLive.best_equip()
		candidates = [] if pick.is_empty() else [pick["item"]]
	for it in candidates:
		var id := String(it.get("id", ""))
		if (not BuildLive.ready() and not bool(it.get("upgrade", false))) or _equip_skip.has(id):
			continue
		if _equipped_by_us.has(id):
			# We wore it before and it came back: the player chose otherwise.
			_equip_skip[id] = true
			continue
		if _send("equip", {"itemId": id}, "equip", id):
			# What this replaces was taken off by us, not the player: the
			# build dial may want it back later, so don't block it.
			var worn = Game.inventory.get("equipment", {}).get(String(it.get("slot", "")))
			if worn is Dictionary:
				_equipped_by_us.erase(String(worn.get("id", "")))
			_equip_waiting = true
			_equip_sent_at = _now
			_equip_stats = Game.you().get("stats", {}).hash()
			_equipped_by_us[id] = true
			_say("EQUIP: optimised %s" % String(it.get("name", "?")), Look.RARITY.get(it.get("rarity", "normal"), Look.TEXT))
			return true
	return false


# --- Loot ----------------------------------------------------------------

func _try_loot(you: Dictionary) -> bool:
	if you.get("state") != "idle" or _idle_since < 0.0 or _now - _idle_since < LOOT_IDLE_S:
		return false
	if not (you.get("danger", []) as Array).is_empty() or you.get("queued") != null:
		return false
	# In the Gatehouse a 6-tile fetch could walk the player out of the safe zone.
	if you.get("safe", false):
		return false
	var me := String(you.get("id", ""))
	for e in Game.entities():
		if e.get("kind") == "monster" and str(e.get("targetId")) == me:
			return false
	var bag_full := (Game.inventory.get("bag", []) as Array).size() >= int(Game.inventory.get("capacity", 12))
	var here := Look.entity_pos(you)
	var best := {}
	var best_d := LOOT_RANGE
	for e in Game.entities():
		var kind := String(e.get("kind", ""))
		if not kind in ["item", "key", "rune"] or not "pick_up" in e.get("actions", []):
			continue
		if kind == "item" and bag_full:
			continue
		# Never walk into (or through) burning ground or a telegraphed hit for loot.
		if Game.in_hazard(Look.entity_pos(e)) or Game.segment_hazard(here, Look.entity_pos(e)):
			continue
		var id := String(e.get("id", ""))
		var tr: Dictionary = _loot_tries.get(id, {})
		if not tr.is_empty() and (int(tr["n"]) >= LOOT_MAX_TRIES or _now - float(tr["t"]) < LOOT_RETRY_S):
			continue
		var d := here.distance_to(Look.entity_pos(e))
		if d <= best_d:
			best = e
			best_d = d
	if best.is_empty():
		return false
	var bid := String(best["id"])
	if _send("pick_up", {"targetId": bid}, "loot", bid):
		var prev: Dictionary = _loot_tries.get(bid, {"n": 0})
		_loot_tries[bid] = {"t": _now, "n": int(prev["n"]) + 1}
		_say("LOOT: fetching %s" % Look.entity_label(best), Look.TEXT)
		return true
	return false


# --- Plumbing ------------------------------------------------------------

func _send(type: String, fields: Dictionary, kind: String, ref: String) -> bool:
	if _budget < 1.0:
		return false
	_budget -= 1.0
	var rid := Net.send_intent(type, fields)
	if rid == "":
		return false  # Net refused it (skill still cooling down)
	_ours[rid] = {"kind": kind, "id": ref}
	if _ours.size() > 64:
		_ours.erase(_ours.keys()[0])
	return true


func _say(text: String, color: Color) -> void:
	print("[daemon] ", text)
	if hud and hud.has_method("push_line"):
		hud.push_line("DAEMON " + text, color)


func _on_reject(msg: Dictionary, _req: Dictionary) -> void:
	var rid = msg.get("requestId")
	if not _ours.has(rid):
		return
	var mine: Dictionary = _ours[rid]
	_ours.erase(rid)
	match mine["kind"]:
		"potion", "mend":
			_heal_busy_until = 0.0
		"equip":
			_equip_waiting = false
			_equip_skip[mine["id"]] = true
		"loot":
			_loot_tries[mine["id"]] = {"t": _now, "n": LOOT_MAX_TRIES}


func _on_inventory(_inv: Dictionary) -> void:
	_equip_waiting = false
	_inv_at = _now


func _on_room(_r: Dictionary) -> void:
	# Ids from the old room stop being valid.
	_room_at = _now
	_equip_waiting = false
	_dodges.clear()
	_no_exit_logged.clear()
	_loot_tries.clear()
	_heal_busy_until = 0.0


func _on_event(ev: Dictionary) -> void:
	var me := String(Game.you().get("id", ""))
	match ev.get("type"):
		"heal":
			if ev.get("targetId") == me and ev.get("source") == "potion":
				# Potion still ticking: hold off a second heal until it's done.
				_heal_busy_until = maxf(_heal_busy_until, _now + 0.5)
		"item_dropped":
			# Something the player dropped on purpose stays dropped.
			if str(ev.get("sourceId")) == me:
				_loot_tries[str(ev.get("entityId"))] = {"t": _now, "n": LOOT_MAX_TRIES}
		"death":
			# Teach the build dial (BuildDial): hits move it toward defence, burning ground doesn't.
			if ev.get("entityId") == me:
				var killer := Game.entity(str(ev.get("killerId", "")))
				BuildDial.on_death(int(Game.snapshot.get("dungeon", {}).get("depth", 0)), str(killer.get("kind", "")))
		"respawn":
			if ev.get("entityId") == me:
				_heal_busy_until = 0.0
				_dodges.clear()


# --- Toggles + panel -----------------------------------------------------

func toggle(daemon: String) -> void:
	set_enabled(daemon, not enabled[daemon])


func set_enabled(daemon: String, on: bool) -> void:
	enabled[daemon] = on
	_save()
	_refresh_ui()
	_say("%s %s" % [LABELS[daemon], "online" if on else "offline"], Look.TEXT_DIM if not on else Look.YOU)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		var k := (event as InputEventKey).keycode
		if KEYS.has(k):
			toggle(KEYS[k])
			get_viewport().set_input_as_handled()


func _load() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(CFG_PATH) != OK:
		return
	for n in NAMES:
		enabled[n] = bool(cfg.get_value("daemons", n, true))


func _save() -> void:
	var cfg := ConfigFile.new()
	for n in NAMES:
		cfg.set_value("daemons", n, enabled[n])
	cfg.save(CFG_PATH)


func _build_ui() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 6
	add_child(layer)
	var panel := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.02, 0.04, 0.08, 0.82)
	sb.border_color = Color(Look.YOU, 0.55)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	sb.set_content_margin_all(6)
	panel.add_theme_stylebox_override("panel", sb)
	panel.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	panel.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	panel.grow_vertical = Control.GROW_DIRECTION_BEGIN
	panel.offset_right = -10
	panel.offset_bottom = -10
	layer.add_child(panel)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 2)
	panel.add_child(box)
	var title := Label.new()
	title.text = "DAEMONS"
	title.add_theme_color_override("font_color", Look.YOU)
	title.add_theme_font_size_override("font_size", 12)
	box.add_child(title)
	var fkeys := {"dodge": "F5", "restore": "F6", "equip": "F7", "loot": "F8"}
	for n in NAMES:
		var b := Button.new()
		b.toggle_mode = true
		b.focus_mode = Control.FOCUS_NONE
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.add_theme_font_size_override("font_size", 12)
		b.custom_minimum_size = Vector2(150, 0)
		var flat := StyleBoxFlat.new()
		flat.bg_color = Color(0, 0, 0, 0)
		flat.set_content_margin_all(2)
		for s in ["normal", "hover", "pressed", "hover_pressed", "focus"]:
			b.add_theme_stylebox_override(s, flat)
		b.set_meta("fkey", fkeys[n])
		b.toggled.connect(func(on: bool):
			if on != enabled[n]:
				set_enabled(n, on))
		box.add_child(b)
		_buttons[n] = b
	_refresh_ui()


func _refresh_ui() -> void:
	for n in _buttons:
		var b: Button = _buttons[n]
		var on: bool = enabled[n]
		b.set_pressed_no_signal(on)
		var extra := " <%d%%" % int(restore_at * 100.0) if n == "restore" else ""
		b.text = "%s  %s %s%s" % [b.get_meta("fkey"), "■" if on else "□", LABELS[n], extra]
		var col := Look.PLAYER if on else Look.TEXT_DIM
		for s in ["font_color", "font_hover_color", "font_pressed_color", "font_hover_pressed_color"]:
			b.add_theme_color_override(s, col)
