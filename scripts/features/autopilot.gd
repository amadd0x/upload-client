extends Node
## AUTOPILOT (Q): plays the Deep Stack on its own.
##
## Loop: reboot if crashed -> enter the Deep Stack from the Sandbox -> fight
## what's offered (Burst clusters, Sweep, Packet, Strike, Jump/Defrag once for
## K-8) -> open Caches, loot (make room when the bag is full) -> sort gear
## (fill empty slots, drop one spare) -> explore the nearest unmapped edge ->
## take the open Uplink. Daemons keep handling evade/Restore/upgrade equips.
##
## Same rules as a human: every intent is gated on what the server offers in
## the latest snapshot, and nothing ever targets another Upload.
##   godot --path . -- --autopilot            start with autopilot on
##   --autopilot-mode=practice                 run in the Simulation instead
##   --autopilot-mode=hub                      hunt in the Wilds (gates to the region of our level)
## The on-screen PLACE button (or M) switches Wilds <-> Descent and is saved in
## user://autopilot.cfg, which wins over --autopilot-mode.
##   --autopilot-depth=N                       stop on reaching layer N

const THINK_S := 0.2
const AFTER_SEND_S := 0.12       # one snapshot (20/s) to reflect what we just sent
const MAX_SENDS_PER_S := 5       # fair-play cap, well under the server's rate limit
const ENGAGE_RANGE := 9.0
const LOOT_RANGE := 14.0
const STUCK_S := 5.0
const BLACKLIST_S := 12.0
const MELEE_REACH := 1.5         # catalogue attack range
const KITE_MIN := 3.0            # step away from foes closer than this (edge to centre)
const KITE_STEP := 2.5
const STANDOFF := 5.5            # preferred Packet distance
const AGGRO_R := 10.5            # monsters notice us within ~10 tiles (logged max 10.0)
const PULL_SCAN := 16.0          # idle monsters this close count toward a pack
const PULL_DIST := 7.2           # pull from just inside Packet range (8)
const PACK_N := 3                # this many idle in view = pull, don't walk in
const RETREAT_AT := 0.35
const ELITE_MARGIN := 0.7        # extra tiles beyond an elite's reach
const JUMP_RESERVE_R := 12.0     # an elite this close: Jump is only for leaving burning ground
const PREWALK_TICKS := 7.0       # start walking this long before an elite's swing lands on us
const GROUND_CLEAR := 2.4        # walk this far to leave the 1.5-radius ground centred on us
const CHICKEN_AT := 0.2
const CHICKEN_RESUME := 0.95
const RETREAT_END := 0.55
const RECHARGE_AT := 0.45        # Compute below this with nobody on us: don't pull or move on
const RECHARGE_END := 0.9        # ...until it is back to this
const RECHARGE_MAX_S := 25.0     # never wait longer than this (mana returns at ~6/s)
const RECHARGE_HEAL_MAX_S := 150.0  # ...or this when Integrity is the one still short

var world: Node2D
var hud: CanvasLayer
var active := false
var mode_pref := "ranked"
var max_depth := 0               # 0 = no limit
var start_depth := 0             # --autopilot-start=N: first entry starts a new ranked run at checkpoint N

var _skills: Node
var _inv: Node
var _daemons: Node
var _t := 0.0
var _wait := 0.0
var _now := 0.0
var _status := ""
var _label: Label
var _used := {}                  # skill ids used this session (K-8)
var _dropped_items := {}         # item ids we dropped: never loot them back
var _black := {}                 # key -> expiry (_now)
var _ours := {}                  # requestId -> blacklist key
var _goal := Vector2.INF
var _goal_key := ""
var _goal_since := 0.0
var _goal_start_pos := Vector2.INF
var _enter_sent_at := -100.0
var _greeted := false
var _last_equip_at := -100.0
var _last_socket_at := -100.0
var _equip_tried := {}           # item ids the optimiser already equipped (never flip-flop)
var _socket_tried := {}          # "skill/slot/augment" already sent
var _retreat_at := -100.0
var _escape_at := -100.0
var _kite_at := -100.0
var _dodge_at := -100.0
var _last_tick := -1
var chicken_enabled := "--chicken" in OS.get_cmdline_user_args()
var _chickened := false
var _chicken_at := -100.0
var _send_times: Array = []
var _idle: Array = []
var _retreating := false
## The way we came in: spots we walked with nothing on us, oldest first, this
## room only. Known open, already cleared, and leading away from the homes of
## whatever we meet ahead. Evading leans toward it, and when a straight step
## has no way out we walk back along it (archers corner us otherwise: 11 of
## 34 hit deaths at depth 121-123, "cornered by skeleton_archer: no way out").
var _trail: Array = []
var _trail_room := ""
const TRAIL_STEP := 1.0
const TRAIL_MAX := 240
const TRAIL_CLEAR := 1.0
const TRAIL_FIGHT_R := 6.0        # a monster on us this close: in a fight, no crumbs
const SWARM_N := 3                # this many lethal monsters on us: break off
const SWARM_CLEAR := 6.0          # ...to a crumb this far outside all their reaches
var _swarming := false          # a fall-back spot this far outside every foe's reach
const CFG_PATH := "user://autopilot.cfg"
const VAULT_SPAN := 3            # open vaults only within this many floors of our deepest
const WILDS_LEVELS := 9
const WILDS_CHAMBERS := 12       # four by three chambers per region (SPEC: The Wilds)
const WILDS_WEAK_GAP := 15       # passing through: ignore monsters this many levels below us
const WILDS_BLOCK_R := 3.0       # ...unless they are this close (they box us in)          # region r holds monsters of level 9(r-1)+1 .. 9r
var _mode_btn: Button
var control_on := true           # CONTROL [K]: pinned Stagger/Chill sockets and the Stagger rule
var _ctl_btn: Button
var _stun_immune := {}           # monster id -> tick it may be stunned again
var _stagger := {}               # last Stagger: {id, name, lands}
var _last_pin_at := -10.0
var _status_kind := ""
static var thinks := 0             # for the [perf] log (scripts/dev/perf_log.gd)
static var think_us := 0
static var think_us_max := 0
var _wilds_chamber := -1         # index into Game.room.regions we are heading for
var _wilds_goal_since := 0.0
var _wilds_goal_pos := Vector2.INF
var _wilds_mark := Vector2.INF    # where we were when we last made progress
var _wilds_mark_t := 0.0
var _wilds_fight_until := 0.0
var _wilds_travel_t := -10.0
var _wilds_logged_room := ""      # last time _wilds_travel ran (a gap = we were busy)     # stuck: fight back regardless of level until then
var cfg_path := CFG_PATH          # tests point this elsewhere
var _cp_tried := false             # once per session: restart at our checkpoint (see _think)
var _best_depth := 0              # deepest Descent floor reached (saved in CFG_PATH)
var _vault_floor := false          # a Cert turned up on this floor: it has a vault
var _vault_door := {}              # last seen locked door on this floor: {"id", "pos"}
var _vault_opened := false
var _recharging := false         # waiting for Compute before the next pull (see _recharge)
var _recharge_since := 0.0
var _recharge_step_at := 0.0
var _last_cast := {}             # skill id -> _now when we last sent it
var _blocked_dirs: Array = []    # [heading, expiry]: headings the server just answered no_path
const RECAST_GUARD_S := 0.3      # Game's skill lock does the real work
## Modes where the K-14/K-12 hunt runs. Ranked only: checks never count elsewhere.
var hunt_modes: Array = ["ranked"]
var _hunting := false
var _k14_heals := 0
const HEAL_AT := 0.38            # a Restore at ~39% Integrity has met K-14 for another team
const K14_MAX_TRIES := 3


func _ready() -> void:
	_skills = get_parent().get_node_or_null("Skills")
	_inv = get_parent().get_node_or_null("InventoryPanel")
	_daemons = get_parent().get_node_or_null("Daemons")
	var layer := CanvasLayer.new()
	layer.layer = 7
	add_child(layer)
	_label = Label.new()
	_label.set_anchors_preset(Control.PRESET_CENTER_TOP)
	_label.offset_top = 40
	_label.offset_left = -300
	_label.offset_right = 300
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_label.add_theme_color_override("font_color", Look.SYSOP)
	_label.add_theme_font_size_override("font_size", 14)
	_label.visible = false
	layer.add_child(_label)
	_mode_btn = Button.new()
	_mode_btn.set_anchors_preset(Control.PRESET_CENTER_TOP)
	_mode_btn.offset_top = 62
	_mode_btn.offset_left = -130
	_mode_btn.offset_right = 130
	_mode_btn.focus_mode = Control.FOCUS_NONE
	_mode_btn.add_theme_font_size_override("font_size", 12)
	_mode_btn.tooltip_text = "Where the autopilot hunts: the Descent or the Wilds (M)"
	_mode_btn.pressed.connect(toggle_place)
	_mode_btn.visible = false
	layer.add_child(_mode_btn)
	_ctl_btn = Button.new()
	_ctl_btn.set_anchors_preset(Control.PRESET_CENTER_TOP)
	_ctl_btn.offset_top = 92
	_ctl_btn.offset_left = -130
	_ctl_btn.offset_right = 130
	_ctl_btn.focus_mode = Control.FOCUS_NONE
	_ctl_btn.add_theme_font_size_override("font_size", 12)
	_ctl_btn.tooltip_text = "Crowd control: Stagger on Sweep, Chill on Packet, Sweep to cancel a lethal swing (K)"
	_ctl_btn.pressed.connect(toggle_control)
	_ctl_btn.visible = false
	layer.add_child(_ctl_btn)
	Net.request_rejected.connect(_on_reject)
	Game.game_event.connect(_on_event)
	Game.room_changed.connect(func(_r): _clear_goal(); _black.clear(); _vault_reset())
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--autopilot-mode="):
			mode_pref = arg.trim_prefix("--autopilot-mode=")
		elif arg.begins_with("--autopilot-depth="):
			max_depth = int(arg.trim_prefix("--autopilot-depth="))
		elif arg.begins_with("--autopilot-start="):
			start_depth = int(arg.trim_prefix("--autopilot-start="))
	var cfg := ConfigFile.new()
	if cfg.load(cfg_path) == OK and String(cfg.get_value("autopilot", "place", "")) in ["hub", "ranked"]:
		mode_pref = String(cfg.get_value("autopilot", "place"))
	_best_depth = int(cfg.get_value("autopilot", "best_depth", 0))
	control_on = bool(cfg.get_value("autopilot", "control", true))
	_update_mode_btn()
	if "--autopilot" in OS.get_cmdline_user_args():
		set_active(true)


func set_active(on: bool) -> void:
	active = on
	_label.visible = on
	_mode_btn.visible = on
	_update_mode_btn()
	# Autopilot loots itself (with bag-full handling); avoid racing Daemon LOOT.
	# In-memory only: Daemons.set_enabled() would save this to the player's config.
	_daemon_override("loot", not on)
	if _daemons and "areas_handled_elsewhere" in _daemons:
		_daemons.areas_handled_elsewhere = on
	if not on:
		_hunt_off()
	if hud:
		hud.push_line("AUTOPILOT %s" % ("ENGAGED" if on else "DISENGAGED"), Look.SYSOP)
	_clear_goal()


## Switch where the autopilot hunts: the Descent (ranked) <-> the Wilds (hub).
## Leaving the Descent pauses the run; entering again resumes it (SPEC 8).
func toggle_place() -> void:
	mode_pref = "hub" if mode_pref == "ranked" else "ranked"
	start_depth = 0
	_cp_tried = false  # back to the Descent: may restart at our checkpoint again (once per switch)
	var cfg := ConfigFile.new()
	cfg.load(cfg_path)
	cfg.set_value("autopilot", "place", mode_pref)
	cfg.save(cfg_path)
	_update_mode_btn()
	_clear_goal()
	_wilds_chamber = -1
	if hud:
		hud.push_line("AUTOPILOT: hunting in %s" % Look.PLACE.get(mode_pref, mode_pref), Look.SYSOP)


func _update_mode_btn() -> void:
	if _mode_btn:
		var other := "ranked" if mode_pref == "hub" else "hub"
		_mode_btn.text = "HUNTING: %s  ·  switch to %s [M]" % [
			"WILDS" if mode_pref == "hub" else "DESCENT", "Descent" if other == "ranked" else "Wilds"]
		_mode_btn.visible = active and mode_pref in ["hub", "ranked"]
	if _ctl_btn:
		_ctl_btn.text = "CONTROL: %s  ·  [K]" % ("ON" if control_on else "OFF")
		_ctl_btn.visible = active


## CONTROL on/off. Off hands every socket back to the damage optimiser.
func toggle_control() -> void:
	control_on = not control_on
	var cfg := ConfigFile.new()
	cfg.load(cfg_path)
	cfg.set_value("autopilot", "control", control_on)
	cfg.save(cfg_path)
	_socket_tried.clear()
	_update_mode_btn()
	if hud:
		hud.push_line("AUTOPILOT: crowd control %s" % ("ON" if control_on else "OFF"), Look.SYSOP)


func _unhandled_key_input(event: InputEvent) -> void:
	if active and event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_M:
		toggle_place()
		get_viewport().set_input_as_handled()
	elif active and event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_K:
		toggle_control()
		get_viewport().set_input_as_handled()


func _daemon_override(name: String, on: bool) -> void:
	if _daemons and "enabled" in _daemons:
		_daemons.enabled[name] = on


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_Q:
		set_active(not active)


func _process(delta: float) -> void:
	_now += delta
	if not active:
		return
	_t += delta
	_wait = maxf(0.0, _wait - delta)
	# Think on every new snapshot (20/s), or at THINK_S if none arrive.
	var tick := int(Game.snapshot.get("tick", -1))
	if _wait > 0.0 or (tick == _last_tick and _t < THINK_S):
		return
	_last_tick = tick
	_t = 0.0
	if Net.status != "online" or Game.snapshot.is_empty():
		_say("waiting for link")
		return
	if not Game.in_sync():
		_say("changing floors")
		return
	var t0 := Time.get_ticks_usec()
	_think()
	var us := Time.get_ticks_usec() - t0
	think_us_max = maxi(think_us_max, us)
	think_us += us
	thinks += 1


# ------------------------------------------------------------------ brain

func _think() -> void:
	var you := Game.you()
	if you.get("state") == "dead":
		_trail.clear()
		if Game.can("respawn"):
			_send("respawn", {}, "", "rebooting")
		return
	_note_trail(you)
	var m := Game.mode()
	var wilds := mode_pref == "hub"
	if m == "hub" and not wilds:
		_think_hub(you)
		return
	if m != mode_pref or (start_depth > 0 and not wilds):  # start_depth: go out to start the new run
		if Game.can("leave_dungeon"):
			_send("leave_dungeon", {}, "", "wrong place, heading home")
		return
	if wilds and _chickened and you.get("safe", false):
		# Pulled out to the Gatehouse: recover there before walking out again.
		var hf := float(you.get("health", 0)) / maxf(1.0, float(you.get("maxHealth", 1)))
		if hf < CHICKEN_RESUME and _now - _chicken_at < 180.0:
			_say("recovering in the Gatehouse (%d%%)" % int(hf * 100))
			return
		_chickened = false
	var depth := int(Game.snapshot.get("dungeon", {}).get("depth", 0))
	# Entered the Descent and found a fresh run far above our deepest floor (the
	# paused run was gone: we landed on depth 1 and climbed from there). Start a
	# new run at our highest checkpoint instead; once per session, so a refused
	# depth can't make us loop.
	if m == "ranked" and not _cp_tried and mode_pref == "ranked" and start_depth == 0:
		_cp_tried = true
		var cp := best_checkpoint()
		if cp > 0 and depth < cp - 5 and Game.can("leave_dungeon"):
			print("[ap] depth %d is far above checkpoint %d (deepest %d): restarting the run there" % [depth, cp, _best_depth])
			start_depth = cp
			_send("leave_dungeon", {}, "", "restarting at checkpoint %d" % cp)
			return
	if m == "ranked" and depth > _best_depth:
		_best_depth = depth
		var cfg := ConfigFile.new()
		cfg.load(cfg_path)
		cfg.set_value("autopilot", "best_depth", depth)
		cfg.save(cfg_path)
	_set_caution(depth)
	if max_depth > 0 and depth >= max_depth:
		_say("reached layer %d; holding" % depth)
		set_active(false)
		return
	if _chicken(you):
		return
	if _escape_area(you):
		return
	_stagger_report()
	if _stagger_swing(you):
		return
	if _dodge_elite(you):
		return
	if _route_guard(you):
		return
	if _hunt(you):
		return
	if not you.get("danger", []).is_empty():
		_say("evading")  # Daemon EVADE owns this moment
		return
	var busy: bool = you.get("state") in ["winding_up", "recovering"] or you.get("queued") != null
	if busy:
		# Line up the next Packet during recovery: the server queues it and
		# starts it the moment we're free, instead of after our next think.
		if you.get("state") == "recovering" and you.get("queued") == null:
			_queue_packet(you)
		return
	if _fight(you):
		return
	if _top_up(you):
		return
	if _recharge(you):
		return
	if _inventory_chores():
		return
	if wilds and _wilds_passing():
		_wilds_travel(you)  # low regions: no caches or loot detours
		return
	if _open_caches(you):
		return
	if _loot(you):
		return
	if _open_vault(you):
		return
	if wilds:
		_wilds_travel(you)
		return
	if _shrine_for_k12(you):
		return
	if _take_uplink(you):
		return
	_explore(you)


## K-14 (heal when hurt) and K-12 (die and respawn) need us to actually be in
## trouble, which a strong autopilot avoids. While either is open (and only in
## hunt_modes), let Corruptions hit us: pause EVADE/RESTORE, walk up to the
## nearest one and stand still. At HEAL_AT Integrity, drink a Restore (K-14).
## Once K-14 is done: touch a corrupted shrine if one is offered, otherwise
## keep tanking until we Crash (K-12). Reboot is handled at the top of _think.
func _hunt(you: Dictionary) -> bool:
	if not Game.mode() in hunt_modes or not Game.checks_loaded:
		return _hunt_off()
	var need14 := not Game.checks_met_ids.has("K-14") and _k14_heals < K14_MAX_TRIES
	var need12 := not Game.checks_met_ids.has("K-12")
	if not need14 and not need12:
		return _hunt_off()
	if not _hunting:
		_hunting = true
		_daemon_override("dodge", false)
		_daemon_override("restore", false)
		hud.push_line("AUTOPILOT: hunting K-14/K-12 (letting Corruptions hit us)", Look.SYSOP)
	var frac := float(you.get("health", 0)) / maxf(1.0, float(you.get("maxHealth", 1)))
	if need14:
		if frac <= HEAL_AT:
			return _heal_for_k14(you, frac)
	else:
		var sh := _nearest(you, func(e): return e.get("kind") == "shrine" and e.get("shrineType") == "cursed" and "interact" in e.get("actions", []), 60.0)
		if not sh.is_empty():
			return _act_on("interact", sh, "touching the corrupted shrine (K-12)")
	# Find trouble: the nearest Corruption, then stand still next to it.
	var me := Look.entity_pos(you)
	var foe := _nearest(you, func(e): return e.get("kind") == "monster" and not e.get("actions", []).is_empty(), 40.0)
	if foe.is_empty():
		return false  # nothing to tank yet: explore normally (no fighting back is fine)
	var d := me.distance_to(Look.entity_pos(foe))
	if d > 2.0:
		_go(Look.entity_pos(foe), "h:" + str(foe["id"]), "walking up to %s to get hit" % Look.entity_label(foe))
	else:
		if you.get("state") == "moving" and Game.can("stop"):
			_send("stop", {}, "", "standing still")
		_say("tanking %s: Integrity %d%%" % [Look.entity_label(foe), int(frac * 100)])
	return true


func _heal_for_k14(you: Dictionary, frac: float) -> bool:
	if int(you.get("potions", 0)) > 0 and Game.can("use_potion"):
		_k14_heals += 1
		_send("use_potion", {}, "", "Restore at %d%% Integrity (K-14 attempt %d)" % [int(frac * 100), _k14_heals])
		_wait = 2.6
		return true
	if _ready_skill("mend"):
		_k14_heals += 1
		_cast("mend", Look.entity_pos(you), "Defrag at %d%% Integrity (K-14 attempt %d)" % [int(frac * 100), _k14_heals])
		_wait = 1.2
		return true
	return true  # nothing to heal with yet; keep still rather than fight


func _hunt_off() -> bool:
	if _hunting:
		_hunting = false
		_daemon_override("dodge", true)
		_daemon_override("restore", true)
	return false


func _think_hub(you: Dictionary) -> void:
	if not _greeted and not Game.checks_met_ids.has("K-22"):
		for e in Game.entities():
			if e.get("kind") == "player" and e.get("bot", false) and "greet" in e.get("actions", []):
				_greeted = true
				_send("greet", {"targetId": e["id"]}, "", "greeting the Sysop")
				return
	# After a leave-instead-of-dying: recover in the safe Gatehouse first.
	if _chickened:
		var frac := float(you.get("health", 0)) / maxf(1.0, float(you.get("maxHealth", 1)))
		if frac < CHICKEN_RESUME and _now - _chicken_at < 180.0:
			_say("recovering in the Gatehouse (%d%%)" % int(frac * 100))
			return
		_chickened = false
	if Game.can("enter_dungeon"):
		if _now - _enter_sent_at > 3.0:
			_enter_sent_at = _now
			var fields := {"mode": mode_pref}
			if start_depth > 0 and mode_pref == "ranked":
				# Once per session: a new run at that checkpoint (restart drops the current run).
				fields.merge({"depth": start_depth, "restart": true})
				start_depth = 0
			_send("enter_dungeon", fields, "", "entering " + Look.PLACE.get(mode_pref, mode_pref))
		return
	# Outside the Sandbox: walk back to the entrance.
	var ent := Vector2(float(Game.room.get("entrance", {}).get("x", 3.5)), float(Game.room.get("entrance", {}).get("y", 3.5)))
	_go(ent, "home", "returning to the Sandbox")


# ----------------------------------------------------------------- combat

func _fight(you: Dictionary) -> bool:
	var me := Look.entity_pos(you)
	var my_id := str(you.get("id"))
	var foes: Array = []
	var engaged: Array = []
	_idle = []
	for e in Game.entities():
		if e.get("kind") != "monster":
			continue
		var acts: Array = e.get("actions", [])
		if acts.is_empty() or _black.has("m:" + str(e["id"])) and _black["m:" + str(e["id"])] > _now:
			continue
		var d := me.distance_to(Look.entity_pos(e))
		if str(e.get("targetId")) == my_id:
			engaged.append(e)
			foes.append(e)
		elif e.get("targetId") == null and d <= PULL_SCAN:
			_idle.append(e)
			if d <= ENGAGE_RANGE:
				foes.append(e)
	# Passing through a low region of the Wilds: monsters far below our level
	# can't hurt us and come back in 25 s, so fighting them only stalls the
	# walk to the gate. Ignore them unless we're actually getting hurt.
	if Game.mode() == "hub" and _wilds_passing():
		var hpf := float(you.get("health", 0)) / maxf(1.0, float(you.get("maxHealth", 1)))
		if hpf >= 0.6 and _now >= _wilds_fight_until:
			var floor_lvl := int(you.get("level", 1)) - WILDS_WEAK_GAP
			# Weak ones that are right on us still get cleared: their bodies
			# box us in (we stood surrounded, walking nowhere), and one hit kills.
			var strong := func(e): return int(e.get("level", 0)) > floor_lvl or me.distance_to(Look.entity_pos(e)) < WILDS_BLOCK_R
			engaged = engaged.filter(strong)
			foes = foes.filter(strong)
		if engaged.is_empty():
			return false
	# Low Compute and nobody on us: don't start the next fight (_recharge waits).
	if engaged.is_empty() and _need_recharge(you):
		return false
	# A pack ahead and nobody on us yet: pull one from its edge instead of
	# walking in. With some already on us, fight those and don't wake the rest.
	if engaged.is_empty() and _idle.size() >= PACK_N:
		if _pull(you, me):
			return true
	elif not engaged.is_empty() and _idle.size() >= PACK_N - 1:
		foes = engaged + foes.filter(func(f): return not f in engaged and me.distance_to(Look.entity_pos(f)) < 4.0)
	if foes.is_empty():
		return false
	foes.sort_custom(func(a, b): return me.distance_to(Look.entity_pos(a)) < me.distance_to(Look.entity_pos(b)))
	# Prefer the nearest foe we can reach without crossing a hit zone. If every
	# foe is behind one, fight the nearest from range only.
	var target: Dictionary = foes[0]
	for f in foes:
		if _approach_safe(me, Look.entity_pos(f)):
			target = f
			break
	# An archer shooting at us goes first when Packet reaches it: it is the
	# frailest thing here (22 base vs a Brute's 90) and the one that corners
	# us. Fighting a Brute under archer fire killed us twice at depth 126.
	for f in engaged:
		if Game.attack_of(f).get("kind") == "ranged" and "bolt" in f.get("actions", []):
			target = f
			break
	var tp := Look.entity_pos(target)
	var dist := me.distance_to(tp)
	var reach := MELEE_REACH + float(target.get("radius", 0.4))
	var safe := _approach_safe(me, tp)
	var tname := Look.entity_label(target)
	var hp_frac := float(you.get("health", 0)) / maxf(1.0, float(you.get("maxHealth", 1)))

	# Retreat: low with no Restore and Defrag cooling down. Get clear (Jump if
	# it's up), keep stepping away, and only fire Packet when nothing is close.
	# Ends at 55% or as soon as a Restore or Defrag is available.
	var no_heal := int(you.get("potions", 0)) == 0 and not _ready_skill("mend")
	if no_heal and hp_frac < RETREAT_AT and not _one_shot():
		_retreating = true
	if _retreating and (not no_heal or hp_frac > RETREAT_END):
		_retreating = false
	if _retreating:
		var near := INF
		for f in engaged:
			near = minf(near, me.distance_to(Look.entity_pos(f)))
		if near < 6.0:
			if _ready_skill("dash") and not _jump_reserved():
				var out := _kite_point(me, engaged, float(Game.skill("dash").get("range", 5.0)) * 0.9)
				if out != Vector2.INF and _cast("dash", out, "Jump clear (retreating at %d%%)" % int(hp_frac * 100)):
					return true
			var back := _kite_point(me, engaged, 3.5)
			if back != Vector2.INF and Game.can("move") and _now - _retreat_at > 0.4:
				_retreat_at = _now
				_clear_goal()
				var dv := back - me
				_send("move", {"direction": snappedf(dv.angle(), 0.0001), "distance": snappedf(dv.length(), 0.01)}, "", "retreating (Integrity %d%%, no heal)" % int(hp_frac * 100))
				return true
		if near >= 3.0 and "bolt" in target.get("actions", []) and _ready_skill("bolt") and dist <= 8.0:
			if _cast("bolt", tp, "Packet while retreating"):
				return true
		if near >= 6.0:
			return true  # clear of them: wait for Defrag / regen, don't re-engage
	# Too many on us: one hit kills, and with three or four at once the dodges
	# for each cancel out (5 deaths at depth 121, runs 9-12). Break off back
	# along the way in: we walk 6, they 3-4, and past their leash (16 from
	# home) they go home. Then the pull logic takes them one at a time.
	var swarm := 0
	for f in engaged:
		if Game.is_lethal(f) and me.distance_to(Look.entity_pos(f)) < 10.0:
			swarm += 1
	if swarm >= SWARM_N or (_swarming and swarm >= 2):
		if not _swarming:
			var nearest := INF
			for c in _trail:
				nearest = minf(nearest, me.distance_to(c))
			print("[ap] %d on us: breaking off along the way in (trail %d crumbs, nearest %.1f, clearance here %.1f, spot %s)" % [
				swarm, _trail.size(), nearest, _clearance(me, engaged), _trail_spot(me, engaged, SWARM_CLEAR)])
		_swarming = true
		if _goal_key == "trail" and you.get("state") == "moving" and _now - _goal_since < 0.8:
			_say("breaking off from %d" % swarm)
			return true
		if _fall_back(me, engaged, "breaking off from %d" % swarm, SWARM_CLEAR):
			return true
	else:
		_swarming = false
	# A lethal hit could land before even a Packet finishes: no casting now.
	# Step out of its reach (the strike then misses and leaves no burning
	# ground), or hold still, free to dodge the moment a windup starts.
	var risk := Game.hit_risk(me, Game.cast_ticks("bolt"))
	if not risk.is_empty():
		var rp := Look.entity_pos(risk)
		# Step out to where a Packet is safe again, not just out of its reach:
		# a chasing elite still blocks casting out to ~4 tiles, and 3-tile steps
		# left us dancing round one for minutes without a shot (run 8). It
		# closes while we walk, so walk farther than the gap.
		var need := _cast_clear_dist(me, risk, Game.cast_ticks("bolt"))
		var d_now := me.distance_to(rp)
		if d_now < need and Game.can("move") and _now - _kite_at > 0.3:
			var ranged: bool = Game.attack_of(risk).get("kind") == "ranged"
			var gain := 1.0 - minf(0.8, Game._monster_speed(risk) / maxf(1.0, float(you.get("stats", {}).get("moveSpeed", 6.0))))
			var step := clampf((need - d_now + 0.3) / gain, need - d_now + 0.3, 7.0)
			# Away from a melee chaser in a straight line: leaning toward the way
			# back made us orbit a trail crumb. Archers: lean, corners kill.
			var out := _escape_point(me, rp, step, maxf(step, 4.0), false, false, ranged)
			# No room for a full step: a wall is coming up. Shorter and shorter
			# steps straight at it ended cornered (run 14); walk back along the
			# way in instead, to a fixed spot (no orbiting).
			if out == Vector2.INF and _fall_back(me, _on_us(my_id, risk), "wall behind, %s on us" % Look.entity_label(risk), Game.reach_of(risk) + 3.0):
				_kite_at = _now
				return true
			if out == Vector2.INF:
				out = _escape_point(me, rp, need - d_now + 0.3, 4.0, false, false, ranged)
			if out == Vector2.INF:
				out = _cornered_escape(me, rp, need, risk)
			if out == Vector2.INF and _now - _kite_at > 0.3 and _fall_back(me, _on_us(my_id, risk), "boxed in by %s" % Look.entity_label(risk)):
				_kite_at = _now
				return true
			if out != Vector2.INF:
				_kite_at = _now
				_clear_goal()
				var ov := out - me
				_send("move", {"direction": snappedf(ov.angle(), 0.0001), "distance": snappedf(ov.length(), 0.01)}, "", "stepping out of %s's reach" % Look.entity_label(risk), true)
				return true
		if you.get("state") == "moving" and _goal_key.begins_with("m:") and Game.can("stop"):
			_clear_goal()
			_send("stop", {}, "", "waiting out %s" % Look.entity_label(risk))
			return true
		_say("waiting out %s" % Look.entity_label(risk))
		return true
	# Burst where it hits the most (K-9 wants two at once).
	var blast := Game.skill("blast")
	if _ready_skill("blast"):
		var rad := float((blast.get("shape") if blast.get("shape") is Dictionary else {}).get("radius", 2.5))
		var best := {}
		var best_n := 0
		for f in foes:
			if not "blast" in f.get("actions", []):
				continue
			var n := 0
			for g in foes:
				if Look.entity_pos(f).distance_to(Look.entity_pos(g)) <= rad + float(g.get("radius", 0.4)) - 0.2:
					n += 1
			if n > best_n:
				best_n = n
				best = f
		if best_n >= 2 or (best_n == 1 and not _used.has("blast")):
			if _cast("blast", Look.entity_pos(best), "Burst on %s (%d caught)" % [Look.entity_label(best), best_n]):
				return true
	# Range fighting (Packet-first): hold off at Packet range, use Packet's
	# cooldown gaps to step away from anything closing in, melee only when
	# cornered or finishing a nearly dead target.
	var near_d := INF
	for f in foes:
		near_d = minf(near_d, me.distance_to(Look.entity_pos(f)) - float(f.get("radius", 0.4)))
	var elite_near := _elite_too_close(me, foes)
	var close := near_d < KITE_MIN or elite_near
	var kite := _kite_point(me, foes, KITE_STEP) if close else Vector2.INF
	var cornered := close and kite == Vector2.INF
	var t_frac := float(target.get("health", 1)) / maxf(1.0, float(target.get("maxHealth", 1)))
	var finishing := t_frac < 0.2 and dist <= reach + 0.5
	if _ready_skill("cleave") and dist <= 2.3 and (cornered or finishing):
		if _cast("cleave", tp, "Sweep at " + tname):
			return true
	# Cornered with an archer on us: a dead end is where its shots land.
	if cornered and _now - _kite_at > 0.45:
		for f in engaged:
			if Game.attack_of(f).get("kind") == "ranged" and me.distance_to(Look.entity_pos(f)) < Game.reach_of(f) + 0.5:
				if _fall_back(me, engaged, "cornered under %s's shots" % Look.entity_label(f)):
					_kite_at = _now
					return true
				break
	# Defrag when hurt (Daemon RESTORE covers the emergency band).
	if _ready_skill("mend") and (hp_frac < 0.7 or (not _used.has("mend") and hp_frac < 0.95)):
		if _cast("mend", me, "Defrag"):
			return true
	# Jump out when hurt and crowded.
	if close and hp_frac < 0.5 and _ready_skill("dash") and not _jump_reserved():
		var out := _kite_point(me, foes, float(Game.skill("dash").get("range", 5.0)) * 0.9, true)
		if out != Vector2.INF and _cast("dash", out, "Jump clear"):
			return true
	# An elite near us: get distance first. Its hit leaves burning ground that
	# one-shots us at this depth, and a cast would root us while it lands.
	if elite_near and kite != Vector2.INF and Game.can("move") and _now - _kite_at > 0.3:
		_kite_at = _now
		_clear_goal()
		var ev := kite - me
		_send("move", {"direction": snappedf(ev.angle(), 0.0001), "distance": snappedf(ev.length(), 0.01)}, "", "keeping clear of an elite")
		return true
	var bolt_rng := float(Game.skill("bolt").get("range", 8.0))
	# CONTROL: an elite closing on us that isn't slowed takes the next Packet.
	if control_on and _ready_skill("bolt") and CrowdControl.has_aug(you, "bolt", "bolt_chill"):
		var st := CrowdControl.slow_target(you, Game.entities(), bolt_rng)
		if not st.is_empty() and _cast("bolt", Look.entity_pos(st), "Chill Packet at " + Look.entity_label(st)):
			return true
	# Packet whenever it's up and has a line.
	if "bolt" in target.get("actions", []) and _ready_skill("bolt") and dist <= bolt_rng:
		if _cast("bolt", tp, "Packet at " + tname):
			return true
	# Between Packets: step away from anything inside KITE_MIN.
	if close and kite != Vector2.INF and Game.can("move") and _now - _kite_at > 0.45:
		_kite_at = _now
		_clear_goal()
		var dv := kite - me
		_send("move", {"direction": snappedf(dv.angle(), 0.0001), "distance": snappedf(dv.length(), 0.01)}, "", "keeping distance")
		return true
	# Behind a hit zone: never walk in. Hold still (stop any approach) and let
	# Packet/Burst cooldowns come round; the zone usually clears in a second.
	if not safe and dist > reach:
		if you.get("state") == "moving" and Game.can("stop"):
			_clear_goal()
			_send("stop", {}, "", "%s is in a hit zone; holding" % tname)
		else:
			_say("%s is in a hit zone; holding" % tname)
		return true
	# Strike only when cornered or finishing, or when Packet has no way to hit it.
	var no_line: bool = not "bolt" in target.get("actions", [])
	if "attack" in target.get("actions", []) and (cornered or finishing or (no_line and dist <= reach + 0.3)) \
			and Game.hit_risk(me, Game.cast_ticks("attack")).is_empty():
		if you.get("state") == "moving" and _goal_key == "m:" + str(target["id"]):
			return true  # already closing in
		if _start_blocked(tp, "m:" + str(target["id"])):
			return true
		_goal_key = "m:" + str(target["id"])
		_used["attack"] = true
		_send("attack", {"targetId": target["id"]}, "m:" + str(target["id"]), "striking " + tname)
		return true
	# Too far for Packet: Jump to standoff range if the landing is safe. Never
	# while something is winding up on us: the Jump carried us into an archer's
	# range just as its shot landed (4 of the 16 deaths at depth 76-79).
	var sd := _standoff(target, bolt_rng)
	if dist > bolt_rng and _ready_skill("dash") and not _jump_reserved() and not _windup_on_us(my_id):
		var land := _jump_landing(me, tp, sd / 0.7)
		if land != Vector2.INF and _cast("dash", land, "Jump to range of " + tname):
			return true
	# Out of range or no line of sight: close in until Packet is offered.
	if dist > sd or no_line:
		if you.get("state") == "moving" and _goal_key == "m:" + str(target["id"]):
			return true
		if Game.is_walkable_point(tp):
			_go(tp, "m:" + str(target["id"]), "closing to range of " + tname)
			return true
		return false  # can't reach or see it: let exploring carry on
	elif you.get("state") == "moving" and _goal_key == "m:" + str(target["id"]) and Game.can("stop"):
		_clear_goal()
		_send("stop", {}, "", "in range of " + tname)
		return true
	return true  # in range, Packet cooling down: hold position


## Where to stand to Packet `m`: STANDOFF, or for a ranged monster that
## Packet outranges (archers: shot 7.6 with radii, Packet 8), just outside its
## reach. Its shot misses once we're out of range when it lands (SPEC).
func _standoff(m: Dictionary, bolt_rng: float) -> float:
	var a := _attack_of(m)
	if a.get("kind") == "ranged":
		var r := Game.reach_of(m)
		if r + 0.15 < bolt_rng:
			return (r + bolt_rng) / 2.0
	return STANDOFF


func _windup_on_us(my_id: String) -> bool:
	for e in Game.entities():
		var w = e.get("windup")
		if e.get("kind") == "monster" and w is Dictionary and str(w.get("targetId")) == my_id:
			return true
	return false


func _attack_of(m: Dictionary) -> Dictionary:
	return Game.attack_of(m)


## Distance at which an elite's attack can't reach us: its range plus both radii
## plus a margin. Ranged elites need line of sight too, but range is what we control.
func _elite_safe_dist(m: Dictionary) -> float:
	var a := _attack_of(m)
	var r := float(a.get("range", 1.5))
	if a.get("kind") == "ranged":
		return r + 0.6
	return r + float(m.get("radius", 0.4)) + 0.35 + ELITE_MARGIN


## Is any elite inside the distance where it could start an attack that lands
## on us before we could walk away (melee: reach + what it closes during a cast)?
func _elite_too_close(me: Vector2, foes: Array) -> bool:
	for f in foes:
		if f.get("rank") != "elite":
			continue
		if f.get("state") == "recovering":
			continue  # it just swung: that's our window to cast (fast elites outrun us)
		var a := _attack_of(f)
		var d := me.distance_to(Look.entity_pos(f))
		var need := _elite_safe_dist(f)
		if a.get("kind") != "ranged":
			need += float(f.get("speed", 4.0)) * 0.4  # it keeps coming while we cast
		if d < need:
			return true
	return false


## A lethal hit is winding up on us: be out of its reach when it lands.
## Highest priority after leaving burning ground; works from idle or
## recovering (the move queues).
## An elite's swing drops burning ground under us wherever we are when it
## lands, so dodging the hit doesn't dodge the ground. Against elites we walk
## (dodging the hit still matters: chilling slows, concussive stuns), never
## Jump (that's kept for leaving the ground), and keep walking through the
## landing so we are already on our way out when the ground appears.
func _dodge_elite(you: Dictionary) -> bool:
	if you.get("state") == "winding_up" or not Game.can("move") or _now - _dodge_at < 0.25:
		return false
	var me := Look.entity_pos(you)
	var my_id := str(you.get("id"))
	var speed := maxf(1.0, float(you.get("stats", {}).get("moveSpeed", 6.0)))
	var rate := float(Game.welcome.get("tickRate", 30))
	for m in Game.entities():
		if m.get("kind") != "monster" or not m.get("windup") is Dictionary or not Game.is_lethal(m):
			continue
		var w: Dictionary = m["windup"]
		if str(w.get("targetId")) != my_id:
			continue
		var elite: bool = m.get("rank") == "elite"
		if w.get("shape") != null and not elite:
			continue  # shaped attacks are EVADE's (you.danger)
		var mp := Look.entity_pos(m)
		var need := Game.reach_of(m) + (ELITE_MARGIN if elite else 0.4)
		var d := me.distance_to(mp)
		var ranged: bool = Game.attack_of(m).get("kind") == "ranged"
		var ticks_left := float(w.get("landsAt", 0)) - Game.est_tick()
		if d >= need or w.get("shape") != null:
			# Out of reach (or a shaped swing EVADE handles): the ground still
			# lands on us. Without Jump to leave it, be walking when it lands.
			if elite and ticks_left <= PREWALK_TICKS and you.get("state") != "moving" \
					and not _ready_skill("dash") and _prewalk(me, mp, speed, m):
				return true
			continue
		var walk_ticks := (need - d) / speed * rate + 4.0
		var to := Vector2.INF
		if walk_ticks < ticks_left:
			if elite:  # walk on ~0.4 s past the landing, through where the ground will be
				to = _escape_point(me, mp, need - d + 0.3 + speed * (ticks_left / rate + 0.4), 6.0, false, false, ranged)
			if to == Vector2.INF:
				to = _escape_point(me, mp, need - d + 0.3, 4.5, false, false, ranged)
		# Jump stays reserved for burning ground, unless this hit alone would
		# kill us (two elites: walled in by the first one's ground, the second's
		# 808 strike beat our 793 Integrity).
		# A concussive hit stuns us 0.5 s (the whole time we have to leave the
		# ground it drops), a chilling one slows us: as deadly as a big hit.
		var mods: Array = m.get("mods", [])
		var kills_us: bool = Game.max_hit(m) >= float(you.get("health", 0)) * 0.9 \
				or (elite and ("concussive" in mods or "chilling" in mods))
		if to == Vector2.INF and _ready_skill("dash") and (kills_us or (not elite and not _jump_reserved())):
			var jrng := float(Game.skill("dash").get("range", 5.0)) * 0.95
			var jt := _escape_point(me, mp, maxf(need - d + 0.5, 2.5), jrng, true)
			if jt == Vector2.INF:
				# Walled in by old ground: a Jump crosses a patch in ~0.1 s
				# (pulses are 0.5 s apart), far better than a sure hit.
				jt = _escape_point(me, mp, maxf(need - d + 0.5, 2.5), jrng, true, true)
			if jt != Vector2.INF and _cast("dash", jt, "Jump out of %s's reach" % Look.entity_label(m)):
				_dodge_at = _now
				return true
		if to == Vector2.INF:
			to = _escape_point(me, mp, need - d + 0.3, 4.5, false, false, ranged)  # too late to be sure; try anyway
		if to == Vector2.INF and ranged and _fall_back(me, _on_us(my_id, m), "boxed in by %s" % Look.entity_label(m)):
			_dodge_at = _now
			return true
		if to == Vector2.INF:
			to = _cornered_escape(me, mp, need, m)
		if to == Vector2.INF and _fall_back(me, _on_us(my_id, m), "boxed in by %s" % Look.entity_label(m)):
			_dodge_at = _now
			return true
		if to == Vector2.INF:
			print("[ap] cornered by %s at %.1f tiles: no way out" % [Look.entity_label(m), d])
			return false
		_dodge_at = _now
		_clear_goal()
		var dv := to - me
		_send("move", {"direction": snappedf(dv.angle(), 0.0001), "distance": snappedf(dv.length(), 0.01)}, "", "dodging %s's %s" % [Look.entity_label(m), w.get("attackId", "hit")], true)
		return true
	return false


## No clean way out of a lethal hit's reach. Standing still meant a sure
## death (12 of 16 deaths at depth 76-79 came after "waiting out" an elite
## at 1.3 tiles). In order:
## 1. away from it even across burning ground, ending outside any: a patch
##    pulses every 0.5 s, so a quick crossing may take none;
## 2. around it: the nearest point just outside its reach on any side, by a
##    straight line that doesn't brush its body.
func _cornered_escape(me: Vector2, from: Vector2, need: float, m: Dictionary) -> Vector2:
	var d := me.distance_to(from)
	var to := _escape_point(me, from, need - d + 0.3, 4.5, false, true)
	if to != Vector2.INF:
		print("[ap] cornered by %s: crossing burning ground to get out" % Look.entity_label(m))
		return to
	var best := Vector2.INF
	var r := need + 0.3
	var body := float(m.get("radius", 0.4)) + 0.5
	for k in 24:
		var p := from + Vector2.RIGHT.rotated(TAU * k / 24.0) * r
		if me.distance_to(p) > 5.0 or not Game.is_walkable_point(p) or Game.in_hazard(p, 0.3) or not _dash_clear(me, p):
			continue
		if Geometry2D.get_closest_point_to_segment(from, me, p).distance_to(from) < body:
			continue  # the straight line runs through it
		if best == Vector2.INF or me.distance_to(p) < me.distance_to(best):
			best = p
	if best != Vector2.INF:
		print("[ap] cornered by %s: going around it" % Look.entity_label(m))
	return best


## CONTROL: a lethal swing is winding up on us and Sweep's Stagger would
## land first: stun it (the swing is cancelled, and an elite's drops no
## burning ground). Too late, and the dodge below takes over.
func _stagger_swing(you: Dictionary) -> bool:
	var rate := float(Game.welcome.get("tickRate", 30))
	var now := Game.est_tick()
	CrowdControl.track_stuns(Game.entities(), _stun_immune, rate, now)
	if not control_on or not _ready_skill("cleave") or not CrowdControl.has_aug(you, "cleave", "cleave_stagger"):
		return false
	var busy := 0.0
	if you.get("state") in ["winding_up", "recovering"] and you.get("stateEndsAt") != null:
		busy = maxf(0.0, float(you["stateEndsAt"]) - now)
	var radius := 2.5
	var sh = Game.skill("cleave").get("shape")
	if sh is Dictionary:
		radius = float(sh.get("radius", sh.get("range", 2.5)))
	var cat_cleave := {}
	for cs in Game.catalogue.get("skills", []):
		if cs.get("id") == "cleave":
			cat_cleave = cs
	var m := CrowdControl.stagger_target(you, Game.entities(), _stun_immune, now, radius,
		float(cat_cleave.get("windupTicks", 9)), busy, func(e): return Game.is_lethal(e))
	if m.is_empty():
		return false
	if not _cast("cleave", Look.entity_pos(m), "Stagger %s's %s" % [Look.entity_label(m), m["windup"].get("attackId", "swing")], true, true):
		return false
	_stagger = {"id": str(m["id"]), "name": Look.entity_label(m), "lands": float(m["windup"].get("landsAt", 0))}
	_clear_goal()
	return true


## Log how the last Stagger went: the target stunned before its swing landed.
func _stagger_report() -> void:
	if _stagger.is_empty():
		return
	var m := {}
	for e in Game.entities():
		if str(e.get("id")) == _stagger["id"]:
			m = e
	if not m.is_empty() and "stunned" in m.get("mods", []):
		print("[ap] Stagger cancelled %s's swing" % _stagger["name"])
		_stagger = {}
	elif m.is_empty() or Game.est_tick() > float(_stagger["lands"]) + 6.0:
		print("[ap] Stagger too late on %s" % _stagger["name"] if not m.is_empty() else "[ap] Stagger target %s gone" % _stagger["name"])
		_stagger = {}


## Jump is our only sure way off burning ground in the ~0.5 s before its
## first pulse (walking takes ~0.35 s plus reaction time; a slow or stun ends
## it). Keep it while an elite is on us or near: no Jumping in, ahead, or
## away from swings.
func _jump_reserved() -> bool:
	var you := Game.you()
	var me := Look.entity_pos(you)
	var my_id := str(you.get("id"))
	for m in Game.entities():
		if m.get("kind") != "monster" or m.get("rank") != "elite" or float(m.get("health", 1)) <= 0.0:
			continue
		if str(m.get("targetId")) == my_id or me.distance_to(Look.entity_pos(m)) <= JUMP_RESERVE_R:
			return true
	return false


## An elite's swing is about to land on us out of its reach and Jump is
## cooling down: start walking now so we are already leaving the ground it drops.
func _prewalk(me: Vector2, from: Vector2, speed: float, m: Dictionary) -> bool:
	var to := _escape_point(me, from, GROUND_CLEAR, GROUND_CLEAR + speed * 0.3)
	if to == Vector2.INF:
		return false
	_dodge_at = _now
	_clear_goal()
	var dv := to - me
	_send("move", {"direction": snappedf(dv.angle(), 0.0001), "distance": snappedf(dv.length(), 0.01)}, "", "walking through %s's swing (no Jump)" % Look.entity_label(m))
	return true


## Nearest-first spot at least `min_step` away that ends farther from `from`
## than we are: walkable, out of hazards, straight clear line. Unlike
## _kite_point it ignores sleeping monsters: a hit now beats a pull later.
func _escape_point(me: Vector2, from: Vector2, min_step: float, max_step: float, dash := false, cross_ok := false, lean := true) -> Vector2:
	var away := (me - from).normalized() if me.distance_to(from) > 0.05 else Vector2.RIGHT
	var degs: Array = [0, 30, -30, 60, -60, 90, -90, 120, -120]
	if lean:
		degs = _toward_trail(me, away, degs)
	var step := maxf(0.8, min_step)
	while step <= max_step + 0.01:
		for deg in degs:
			var to := me + away.rotated(deg_to_rad(deg)) * step
			if to.distance_to(from) < me.distance_to(from) + min_step * 0.6:
				continue
			if not Game.is_walkable_point(to) or Game.in_hazard(to, 0.3) or (not cross_ok and Game.segment_hazard(me, to)):
				continue
			if not _dash_clear(me, to):
				continue
			if _into_other(me, to, from):
				continue
			return to
		step += 0.75
	return Vector2.INF


var _engaged_at := -1.0
var _engaged_c: Array = []

## Would stepping `me` -> `to` carry us deeper into the reach of a monster on
## us other than the one at `from`? Dodges each answered one threat, so with
## an elite, an archer and a skeleton on us they cancelled out, stepping east
## from one and back west from the next until a hit landed (run 11).
func _into_other(me: Vector2, to: Vector2, from: Vector2) -> bool:
	if _engaged_at != _now:
		_engaged_at = _now
		_engaged_c = []
		var my_id := str(Game.you().get("id"))
		for e in Game.entities():
			if e.get("kind") == "monster" and str(e.get("targetId")) == my_id and Game.is_lethal(e):
				_engaged_c.append(e)
	for g in _engaged_c:
		var gp := Look.entity_pos(g)
		if gp.distance_to(from) < 0.3:
			continue
		var r := Game.reach_of(g) + 0.3
		var dt := to.distance_to(gp)
		if dt < r and dt < me.distance_to(gp) - 0.2:
			return true
	return false


## Pull: from the idle monsters in view, pick the one we can shoot from a spot
## (Packet range) that is outside every other idle monster's notice range, go
## there and fire. Fewest extra wakers first, then the shortest walk.
func _pull(you: Dictionary, me: Vector2) -> bool:
	var best := {}
	var best_score := INF
	for m in _idle:
		var mp := Look.entity_pos(m)
		var base_dir := (me - mp).normalized() if me.distance_to(mp) > 0.1 else Vector2.RIGHT
		for deg in [0, 25, -25, 50, -50, 80, -80]:
			var spot := mp + base_dir.rotated(deg_to_rad(deg)) * _pull_dist(m)
			if not Game.is_walkable_point(spot) or Game.in_hazard(spot, 0.3):
				continue
			var extra := 0
			for o in _idle:
				if o != m and spot.distance_to(Look.entity_pos(o)) < AGGRO_R:
					extra += 1
			var score := extra * 100.0 + me.distance_to(spot)
			if score < best_score:
				best_score = score
				best = {"m": m, "spot": spot, "extra": extra}
	if best.is_empty():
		return false
	var m: Dictionary = best["m"]
	var mp := Look.entity_pos(m)
	var spot: Vector2 = best["spot"]
	var here_extra := 0
	for o in _idle:
		if o != m and me.distance_to(Look.entity_pos(o)) < AGGRO_R:
			here_extra += 1
	# Already somewhere as good as the spot, in range with a line: shoot.
	if here_extra <= int(best["extra"]) and me.distance_to(mp) <= 8.0 and "bolt" in m.get("actions", []):
		if _ready_skill("bolt"):
			return _cast("bolt", mp, "pulling %s (%d others stay asleep)" % [Look.entity_label(m), _idle.size() - 1 - here_extra])
		return true  # in position, Packet cooling down
	if me.distance_to(spot) < 0.8:
		return false  # at the spot but no line: fight normally
	_go(spot, "pull:" + str(m["id"]), "lining up a pull on %s (pack of %d)" % [Look.entity_label(m), _idle.size()])
	return true


## How far from `m` to pull it from. An archer's shot reaches 7.6 and
## Packet 8: pulling one from PULL_DIST (7.2) walked us into its first shot
## (depth 121, run 10), so stand off just outside its reach, as in a fight.
func _pull_dist(m: Dictionary) -> float:
	if Game.attack_of(m).get("kind") == "ranged":
		return maxf(PULL_DIST, _standoff(m, float(Game.skill("bolt").get("range", 8.0))))
	return PULL_DIST


## Leave instead of dying (off unless --chicken): nearly dead, no Restore, no
## Defrag, no Jump, and something on us. The run is kept paused; we heal in
## the Gatehouse and `enter_dungeon` resumes it. Pending a practice-mode test.
func _chicken(you: Dictionary) -> bool:
	if not chicken_enabled or not Game.can("leave_dungeon"):
		return false
	var frac := float(you.get("health", 0)) / maxf(1.0, float(you.get("maxHealth", 1)))
	if frac >= CHICKEN_AT or int(you.get("potions", 0)) > 0 or _ready_skill("mend") or _ready_skill("dash"):
		return false
	var me := Look.entity_pos(you)
	var threatened: bool = not you.get("danger", []).is_empty()
	for e in Game.entities():
		if e.get("kind") == "monster" and str(e.get("targetId")) == str(you.get("id")) and me.distance_to(Look.entity_pos(e)) < 6.0:
			threatened = true
	if not threatened:
		return false
	_chickened = true
	_chicken_at = _now
	_clear_goal()
	_send("leave_dungeon", {}, "", "pulling out at %d%% to recover" % int(frac * 100))
	return true


func _queue_packet(you: Dictionary) -> void:
	if not _ready_skill("bolt"):
		return
	var me := Look.entity_pos(you)
	# A queued Packet roots us for the rest of this recovery plus its own cast.
	# If a strike on us lands inside that, leave the next think free to step
	# out (died on depth 109, 2026-12-14: queued under a Skeleton's windup).
	var rest := 0.0
	if you.get("stateEndsAt") != null:
		rest = maxf(0.0, float(you["stateEndsAt"]) - Game.est_tick())
	if not Game.hit_risk(me, rest + Game.cast_ticks("bolt")).is_empty():
		return
	var my_id := str(you.get("id"))
	var best := {}
	var best_d := INF
	for e in Game.entities():
		if e.get("kind") == "monster" and str(e.get("targetId")) == my_id and "bolt" in e.get("actions", []):
			var d := me.distance_to(Look.entity_pos(e))
			if d < best_d:
				best_d = d
				best = e
	if not best.is_empty():
		_cast("bolt", Look.entity_pos(best), "Packet queued at " + Look.entity_label(best))


## A spot `step` away from the nearby foes: walkable, out of hazards, a clear
## straight line, and farther from every foe than we are now. INF if boxed in.
func _kite_point(me: Vector2, foes: Array, step: float, _dash := false) -> Vector2:
	var away := Vector2.ZERO
	var now_min := INF
	for f in foes:
		var fp := Look.entity_pos(f)
		var d := me.distance_to(fp)
		now_min = minf(now_min, d)
		if d < KITE_MIN + 2.0:
			away += (me - fp).normalized() / maxf(0.5, d)
	if away == Vector2.ZERO:
		return Vector2.INF
	away = away.normalized()
	var degs: Array = [0, 35, -35, 70, -70, 105, -105]
	for f in foes:  # lean toward the way back only with an archer about (see _escape_point)
		if Game.attack_of(f).get("kind") == "ranged":
			degs = _toward_trail(me, away, degs)
			break
	for deg in degs:
		var to := me + away.rotated(deg_to_rad(deg)) * step
		if not Game.is_walkable_point(to) or Game.in_hazard(to, 0.3) or Game.segment_hazard(me, to):
			continue
		if not _dash_clear(me, to):
			continue  # a move intent and a Jump both go in a straight line
		var new_min := INF
		for f in foes:
			new_min = minf(new_min, to.distance_to(Look.entity_pos(f)))
		if new_min <= now_min + 0.8:
			continue
		var wakes := false
		for m in _idle:
			if not m in foes and to.distance_to(Look.entity_pos(m)) < AGGRO_R and to.distance_to(Look.entity_pos(m)) < me.distance_to(Look.entity_pos(m)):
				wakes = true  # would step into a sleeping monster's notice range
		if not wakes:
			return to
	return Vector2.INF


# ------------------------------------------------------------- the way back

## Drop a crumb every TRAIL_STEP while nothing is on us. In a fight we may be
## pushed anywhere; only the way in is known to be open and cleared.
func _note_trail(you: Dictionary) -> void:
	var rid := str(Game.room.get("roomId", ""))
	if rid != _trail_room:
		_trail_room = rid
		_trail.clear()
	if not Game.in_sync():
		return
	var me := Look.entity_pos(you)
	# Respawned at the floor start: the old trail is elsewhere (_think clears
	# it while we're dead). Not by distance: kiting wiped it (run 13), and so
	# did a long "jumping ahead" Jump, leaving 6 crumbs 17 tiles off when a
	# pack of six caught us (depth 128, run 18).
	# Only a close fight stops the crumbs. Any monster on us used to: an
	# archer that noticed us across the room left the trail 6 crumbs long
	# and 16 tiles behind when a pack closed in (deaths at depth 128, run 19).
	var my_id := str(you.get("id"))
	for e in Game.entities():
		if e.get("kind") == "monster" and str(e.get("targetId")) == my_id and me.distance_to(Look.entity_pos(e)) < TRAIL_FIGHT_R:
			return
	if _trail.is_empty() or me.distance_to(_trail[-1]) >= TRAIL_STEP:
		_trail.append(me)
		if _trail.size() > TRAIL_MAX:
			_trail.pop_front()


var _trail_dir_at := -1.0
var _trail_dir_v := Vector2.ZERO

## Which way the way back starts from here: toward the newest crumb at least
## 2 tiles off that a straight line reaches. ZERO if none (once per think).
func _trail_dir(me: Vector2) -> Vector2:
	if _trail_dir_at == _now:
		return _trail_dir_v
	_trail_dir_at = _now
	_trail_dir_v = Vector2.ZERO
	var looked := 0
	for i in range(_trail.size() - 1, -1, -1):
		var c: Vector2 = _trail[i]
		var d := me.distance_to(c)
		if d < 2.0 or d > 12.0:
			continue
		looked += 1
		if looked > 12:
			break
		if _dash_clear(me, c):
			_trail_dir_v = (c - me).normalized()
			break
	return _trail_dir_v


## `degs` (offsets from `away`) reordered so the way back comes first. The
## callers still demand each step end farther from the threat, so this only
## picks among escapes that work, but it stops a run of "straight away"
## steps from ending in a dead end.
func _toward_trail(me: Vector2, away: Vector2, degs: Array) -> Array:
	var back := _trail_dir(me)
	if back == Vector2.ZERO:
		return degs
	var out := degs.duplicate()
	out.sort_custom(func(a, b):
		var da := absf(away.rotated(deg_to_rad(a)).angle_to(back))
		var db := absf(away.rotated(deg_to_rad(b)).angle_to(back))
		return da < db - 0.001 or (absf(da - db) <= 0.001 and absi(a) < absi(b)))
	return out


## Where on the way back to fall back to. First choice: the newest crumb
## outside every foe's reach (plus TRAIL_CLEAR), off burning ground, waking
## nobody. Failing that (fresh off a respawn the trail is short, and a pack
## asleep by the entrance ruled out every crumb: death at depth 121, run 9),
## the crumb with the most clearance, sleepers counted against it, if it beats
## where we stand by a tile. Dying is worse than waking one. INF if none.
func _trail_spot(me: Vector2, foes: Array, want := TRAIL_CLEAR) -> Vector2:
	var here := _clearance(me, foes)
	var best := Vector2.INF
	var best_score := here + 1.0
	# Only behind us: crumbs older than the one we stand nearest, and none
	# past a melee foe standing on the trail. Picking any crumb sent us 19
	# tiles forward through the pack that was on us (run 15).
	var near_i := -1
	var near_d := INF
	for i in _trail.size():
		var dd := me.distance_to(_trail[i])
		if dd < near_d:
			near_d = dd
			near_i = i
	for i in range(near_i, -1, -1):
		var c: Vector2 = _trail[i]
		var blocked := false
		for f in foes:
			if Game.attack_of(f).get("kind") != "ranged" and c.distance_to(Look.entity_pos(f)) < Game.reach_of(f) + 0.3 \
					and c.distance_to(Look.entity_pos(f)) < me.distance_to(Look.entity_pos(f)):
				blocked = true
		if blocked:
			break
		if me.distance_to(c) < 1.5:
			continue
		if me.distance_to(c) > 30.0:
			break
		if Game.in_hazard(c, 0.3) or not Game.is_walkable_point(c):
			continue
		var clear := _clearance(c, foes)
		var wakes := 0
		for m in _idle:
			if not m in foes and c.distance_to(Look.entity_pos(m)) < AGGRO_R:
				wakes += 1
		if clear >= want and wakes == 0:
			return c
		var score := minf(clear, want + 1.0) - 1.5 * wakes  # capped: the nearer of two good spots
		if score > best_score:
			best_score = score
			best = c
	return best


## The way back is blocked (melee foes between us and every crumb behind:
## two deaths at depth 127-128, run 20, "spot (inf, inf)"). Any seen, open
## spot 8-14 tiles off instead: the most clearance from every foe, a straight
## route that doesn't brush a melee foe, waking nobody. INF if none beats
## where we stand by 2 tiles.
func _open_spot(me: Vector2, foes: Array) -> Vector2:
	var best := Vector2.INF
	var best_c := _clearance(me, foes) + 2.0
	for r in [8.0, 11.0, 14.0]:
		for k in 18:
			var p: Vector2 = me + Vector2.RIGHT.rotated(TAU * k / 18.0) * r
			if not Game.is_walkable_point(p) or Game.in_hazard(p, 0.3):
				continue
			var c := _clearance(p, foes)
			if c <= best_c:
				continue
			var ok := true
			for f in foes:
				if Game.attack_of(f).get("kind") == "ranged":
					continue
				var fp := Look.entity_pos(f)
				if Geometry2D.get_closest_point_to_segment(fp, me, p).distance_to(fp) < Game.reach_of(f) + 0.3 \
						and fp.distance_to(me) >= Game.reach_of(f):
					ok = false  # the route passes through its reach
					break
			for m in _idle:
				if ok and not m in foes and p.distance_to(Look.entity_pos(m)) < AGGRO_R:
					ok = false
			if ok:
				best_c = c
				best = p
	return best


## How far `p` is outside the nearest foe's reach (negative inside it).
func _clearance(p: Vector2, foes: Array) -> float:
	var c := INF
	for f in foes:
		c = minf(c, p.distance_to(Look.entity_pos(f)) - Game.reach_of(f))
	return c


## Distance from `m` at which hit_risk stops naming it for a `busy`-tick cast,
## along the line from it through us; its reach + 0.5 if none within 9 tiles
## (a windup already on us: only stepping out of reach helps).
func _cast_clear_dist(me: Vector2, m: Dictionary, busy: float) -> float:
	var mp := Look.entity_pos(m)
	var dir := (me - mp).normalized() if me.distance_to(mp) > 0.05 else Vector2.RIGHT
	var d := Game.reach_of(m)
	while d <= 9.0:
		if Game.hit_risk(mp + dir * d, busy).get("id") != m.get("id"):
			return d + 0.4
		d += 0.25
	return Game.reach_of(m) + 0.5


## Monsters on us, `also` included.
func _on_us(my_id: String, also: Dictionary) -> Array:
	var out: Array = [also]
	for e in Game.entities():
		if e.get("kind") == "monster" and str(e.get("targetId")) == my_id and e.get("id") != also.get("id"):
			out.append(e)
	return out


## No straight step gets us out: walk back along the way we came (the
## server paths it round corners, which also breaks an archer's sight).
func _fall_back(me: Vector2, foes: Array, why: String, want := TRAIL_CLEAR) -> bool:
	if not Game.can("move"):
		return false
	var spot := _trail_spot(me, foes, want)
	if spot == Vector2.INF and want > TRAIL_CLEAR:
		spot = _open_spot(me, foes)  # the way back is blocked: anywhere open and clear
	if spot == Vector2.INF:
		return false
	if _goal_key == "trail" and Game.you().get("state") == "moving" and _goal.distance_to(spot) < 1.5:
		_say(why)
		return true
	print("[ap] %s: falling back %.1f tiles along the way in" % [why, me.distance_to(spot)])
	_goal = spot
	_goal_key = "trail"
	_goal_since = _now
	_goal_start_pos = me
	var w := Game.wire_point(spot)
	return _send("move", {"x": w.x, "y": w.y}, "trail", why, true)  # a dodge: urgent


## A skill is only "ready" if the snapshot says usable AND we haven't just sent
## it: a request queued behind a swing starts its cooldown later, so the next
## snapshot can still say usable and a resend would earn an on_cooldown warning.
## The strongest hit here kills us from full health: health is all-or-nothing,
## so waiting to heal or retreating when low only costs time. Dying costs
## nothing but the floor (respawn at the checkpoint), so keep pushing.
func _one_shot() -> bool:
	return BuildLive.ready() and Build.one_shot(BuildLive.stats())


func _ready_skill(id: String) -> bool:
	if _skills == null or not bool(Game.skill(id).get("usable", false)):
		return false
	if Game.you().get("queued") != null:
		return false
	return _now - float(_last_cast.get(id, -100.0)) > RECAST_GUARD_S


func _cast(id: String, at: Vector2, why: String, urgent := false, ignore_risk := false) -> bool:
	if _skills == null:
		return false
	if not _budget_ok(urgent):
		return false
	if id != "dash" and not ignore_risk:
		# Queued behind a swing, the cast only starts when that one ends.
		var you := Game.you()
		var busy := Game.cast_ticks(id)
		if you.get("state") in ["winding_up", "recovering"] and you.get("stateEndsAt") != null:
			busy += maxf(0.0, float(you["stateEndsAt"]) - Game.est_tick())
		var risk := Game.hit_risk(Look.entity_pos(you), busy)
		if not risk.is_empty():
			_say("holding %s: %s would land first" % [Look.skill_name(id), Look.entity_label(risk)])
			return false
	var plan: Dictionary = _skills.plan_cast(id, at)
	if plan.has("error"):
		return false
	_skills.cast(id, at)
	_send_times.append(_now)
	_last_cast[id] = _now
	_used[id] = true
	_say(why)
	_wait = AFTER_SEND_S
	return true


# ------------------------------------------------------------ world tasks

func _open_caches(you: Dictionary) -> bool:
	var e := _nearest(you, func(e): return e.get("kind") == "chest" and "interact" in e.get("actions", []) and _safe_to_fetch(e), LOOT_RANGE * 2)
	if e.is_empty():
		return false
	return _act_on("interact", e, "decrypting Cache")


func _loot(you: Dictionary) -> bool:
	var e := _nearest(you, _lootable, LOOT_RANGE)
	if e.is_empty():
		return false
	if "pick_up" in e.get("actions", []):
		return _act_on("pick_up", e, "acquiring " + Look.entity_label(e))
	if _inv.is_busy():
		_say("making room in the bag")
		return true
	if _black.has("o:" + str(e["id"])) and _black["o:" + str(e["id"])] > _now:
		return false
	_black["o:" + str(e["id"])] = _now + BLACKLIST_S
	var w: Dictionary = _inv.weakest_item()
	_dropped_items[str(w.get("id"))] = true
	_inv.make_room_and_pick_up(str(e["id"]))
	_say("bag full: ejecting %s for %s" % [w.get("name", "?"), Look.entity_label(e)])
	_wait = 1.0
	return true


## Never fetch something sitting in (or straight behind) an active hazard:
## wait for the burning ground / telegraph to clear instead.
func _safe_to_fetch(e: Dictionary) -> bool:
	var p := Look.entity_pos(e)
	return not Game.in_hazard(p) and not Game.segment_hazard(Look.entity_pos(Game.you()), p)


func _lootable(e: Dictionary) -> bool:
	if not _safe_to_fetch(e):
		return false
	if not e.get("kind") in ["item", "key", "rune"]:
		return false
	if e.get("kind") == "item" and _dropped_items.has(str(e.get("item", {}).get("id"))):
		return false
	if "pick_up" in e.get("actions", []):
		return e.get("kind") != "item" or _wanted(e.get("item", {}))
	# Full bag: items stop offering pick_up. Make room for anything better than our worst.
	return e.get("kind") == "item" and _inv != null and _inv.bag_full() and _worth_room(e)


## Loot filter (Packet-first plan): weapons (they scale hardest), uniques, and
## anything that improves the best loadout by MIN_GAIN. The rest stays on the floor.
func _wanted(it: Dictionary) -> bool:
	if it.get("rarity") == "unique":
		return true
	if it.get("slot") == "weapon" and it.get("rarity") != "normal":
		return true
	var g := BuildLive.item_gain(it)
	return g < 0.0 or g >= Build.MIN_GAIN


## Worth swapping into a full bag: unique/rare always, otherwise anything that
## beats our weakest by rarity. Keeps K-18 flowing without churning junk.
func _worth_room(e: Dictionary) -> bool:
	var it: Dictionary = e.get("item", {})
	var w: Dictionary = _inv.weakest_item()
	if w.is_empty():
		return false
	if it.get("rarity") == "unique" and _inv.unique_count() < 2:
		return true
	if not _wanted(it):
		return false
	var g_new := BuildLive.item_gain(it)
	var g_old := BuildLive.item_gain(w)
	if g_new >= 0.0 and g_old >= 0.0:
		return g_new > g_old * 1.02
	const R := {"normal": 0, "magic": 1, "rare": 2, "unique": 3}
	return int(R.get(it.get("rarity"), 0)) >= 2 or int(R.get(it.get("rarity"), 0)) > int(R.get(w.get("rarity"), 0))


## Fill empty slots (K-19/K-20) and drop one spare Module once (K-17).
func _inventory_chores() -> bool:
	if _inv == null or _inv.is_busy() or not Game.can("equip"):
		return false
	var inv := Game.inventory
	for slot in ["weapon", "head", "body", "feet", "ring"]:
		if inv.get("equipment", {}).get(slot) != null:
			continue
		for it in inv.get("bag", []):
			if it.get("slot") == slot:
				_inv.equip_item(str(it["id"]))
				_say("mounting %s" % it.get("name", "?"))
				_wait = 0.8
				return true
	# Build optimiser: equip the Module the damage model prefers (not the server's `upgrade`).
	var pick := BuildLive.best_equip()
	if not pick.is_empty() and _now - _last_equip_at > 2.0:
		var id := str(pick["item"]["id"])
		if not _equip_tried.has(id):
			_equip_tried[id] = true
			_last_equip_at = _now
			_inv.equip_item(id)
			_say("optimiser: mounting %s (+%d%%)" % [pick["item"].get("name", "?"), int((float(pick["gain"]) - 1.0) * 100)])
			_wait = 1.0
			return true
	# CONTROL: pinned sockets first (Stagger on Sweep, Chill on Packet).
	if control_on and Game.can("socket") and _now - _last_pin_at > 3.0:
		for ch in CrowdControl.socket_changes(inv.get("sockets", {}), inv.get("augments", [])):
			_last_pin_at = _now
			_send("socket", {"skillId": ch["skillId"], "slot": int(ch["slot"]), "augmentId": ch["augmentId"]}, "",
				"control: socketing %s into %s" % [ch["augmentId"], Look.SKILL_NAME.get(ch["skillId"], ch["skillId"])])
			_wait = 1.0
			return true
	if Game.can("socket") and _now - _last_socket_at > 2.0:
		for ch in BuildLive.best_sockets():
			if control_on and CrowdControl.pinned(String(ch["skillId"])):
				continue
			var key := "%s/%d/%s" % [ch["skillId"], ch["slot"], ch["augmentId"]]
			if _socket_tried.has(key):
				continue
			_socket_tried[key] = true
			_last_socket_at = _now
			_send("socket", {"skillId": ch["skillId"], "slot": int(ch["slot"]), "augmentId": ch["augmentId"]}, "",
				"optimiser: socketing %s into %s" % [ch["augmentId"], Look.SKILL_NAME.get(ch["skillId"], ch["skillId"])])
			_wait = 1.0
			return true
	if not Game.checks_met_ids.has("K-17") and not _used.has("drop") and Game.can("drop"):
		for it in inv.get("bag", []):
			if not it.get("upgrade", false) and str(it.get("rarity")) == "normal":
				_used["drop"] = true
				_dropped_items[str(it["id"])] = true
				_inv.drop_item(str(it["id"]))
				_say("ejecting spare %s" % it.get("name", "?"))
				_wait = 0.8
				return true
	return false


## K-12 needs a crash and reboot. A corrupted shrine is the clean way.
func _shrine_for_k12(you: Dictionary) -> bool:
	if Game.checks_met_ids.has("K-12") or mode_pref != Game.mode():
		return false
	var e := _nearest(you, func(e): return e.get("kind") == "shrine" and e.get("shrineType") == "cursed" and "interact" in e.get("actions", []), 40.0)
	if e.is_empty():
		return false
	return _act_on("interact", e, "touching the corrupted shrine (K-12)")


func _take_uplink(you: Dictionary) -> bool:
	if _vault_search_wanted() and _frontier(Look.entity_pos(you)) != Vector2.INF:
		return false  # this floor has a vault we can open: find its door first (_explore)
	var e := _nearest(you, func(e): return e.get("kind") == "portal" and "interact" in e.get("actions", []), 999.0)
	if e.is_empty():
		return false
	_wait = 1.5  # the floor changes right after this; don't act on the old map
	return _act_on("interact", e, "taking the Uplink")


# --------------------------------------------------------------- explore

func _explore(you: Dictionary) -> void:
	var me := Look.entity_pos(you)
	if _goal != Vector2.INF and _goal_key.begins_with("f:"):
		# Keep going unless we arrived or got stuck.
		if me.distance_to(_goal) < 0.8 or Game.tile_at(int(_goal.x), int(_goal.y)) == "?":
			_clear_goal()
		elif _now - _goal_since > STUCK_S and me.distance_to(_goal_start_pos) < 1.0:
			_black[_goal_key] = _now + 60.0
			_clear_goal()
		elif you.get("state") == "moving":
			_say("exploring")
			return
	var f := _frontier(me)
	if f == Vector2.INF:
		# Map explored but the Uplink is sealed: some Corruption is still alive.
		# _fight only engages nearby ones, so walk to the nearest visible one.
		var far := _nearest(you, func(e): return e.get("kind") == "monster", 999.0)
		if not far.is_empty():
			if not _jump_ahead(me, Look.entity_pos(far)):
				_go(Look.entity_pos(far), "s:" + str(far["id"]), "hunting down %s" % Look.entity_label(far))
			return
		_say("no unmapped edges reachable; sweeping")
		_wander(me)
		return
	if _jump_ahead(me, f):
		return
	_go(f, "f:%d,%d" % [int(f.x), int(f.y)], "exploring")


## Nearest reachable seen tile that borders unmapped ground (BFS on tiles).
func _frontier(me: Vector2) -> Vector2:
	var start := Vector2i(int(floor(me.x)), int(floor(me.y)))
	var seen := {start: true}
	var q: Array[Vector2i] = [start]
	var head := 0
	var dirs := [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]
	while head < q.size() and head < 20000:
		var c: Vector2i = q[head]
		head += 1
		var key := "f:%d,%d" % [c.x, c.y]
		var is_frontier := false
		for d in dirs:
			if Game.tile_at(c.x + d.x, c.y + d.y) == "?":
				is_frontier = true
		if is_frontier and c != start and not (_black.has(key) and _black[key] > _now):
			var p := Vector2(c.x + 0.5, c.y + 0.5)
			if Game.is_walkable_point(p):
				return p
		var h0 := float(Game.tile_def(Game.tile_at(c.x, c.y)).get("h", 0))
		for d in dirs:
			var n: Vector2i = c + d
			if seen.has(n):
				continue
			var code := Game.tile_at(n.x, n.y)
			if code == "?" or not bool(Game.tile_def(code).get("walk", false)):
				continue
			if absf(float(Game.tile_def(code).get("h", 0)) - h0) > 0.5:
				continue
			if not Game.is_walkable_point(Vector2(n.x + 0.5, n.y + 0.5)):
				continue
			seen[n] = true
			q.append(n)
	return Vector2.INF


func _wander(me: Vector2) -> void:
	for i in 30:
		var p := Vector2(randf() * Game.tiles[0].length(), randf() * Game.tiles.size())
		p = Vector2(floor(p.x) + 0.5, floor(p.y) + 0.5)
		if p.distance_to(me) > 6.0 and Game.is_walkable_point(p):
			_go(p, "w:%d,%d" % [int(p.x), int(p.y)], "sweeping for stragglers")
			return


# ---------------------------------------------------------------- hazards

## Standing in burning ground (a lingering `area`)? Step out by the shortest
## way before anything else: it did most of the damage in every recent crash,
## and EVADE only reacts to telegraphed hits, not to ground that's already lit.
func _escape_area(you: Dictionary) -> bool:
	if you.get("state") in ["winding_up", "dead"] or not Game.can("move"):
		return false
	# Give a sent escape time to show, but if it already ended short (a Jump
	# the server cut off at an obstacle) and we're still inside, go again now.
	var since := _now - _escape_at
	if since < 0.12 or (since < 0.4 and you.get("state") != "idle"):
		return false
	var me := Look.entity_pos(you)
	for e in Game.entities():
		if e.get("kind") != "area" or not e.get("shape") is Dictionary:
			continue
		var sh: Dictionary = e["shape"]
		if not Game.shape_contains(sh, me, 0.3):
			continue
		var c := Vector2(float(sh.get("x", me.x)), float(sh.get("y", me.y)))
		var r := float(sh.get("radius", 1.5))
		# Burning ground is usually centred on us (an elite swing lands where we
		# are): prefer away from monsters, but try every heading.
		var away := _away_from_monsters(me)
		var pref := away
		if me.distance_to(c) > 0.3:
			pref = ((me - c).normalized() + away * 0.5).normalized()
		var dirs: Array = []
		for i in 16:
			dirs.append(Vector2.from_angle(TAU * i / 16.0))
		dirs.sort_custom(func(u, v): return u.dot(pref) > v.dot(pref))
		var out_t := func(u: Vector2) -> float:  # distance along u to clear the shape by 0.45
			var o := me - c
			var R := r + 0.45
			var bq := o.dot(u)
			return -bq + sqrt(maxf(0.0, bq * bq - (o.length_squared() - R * R)))
		# Jump first: ~0.1 s, where walking takes ~0.35 s of the ~0.5 s before
		# the first pulse, which one-shots us deep down.
		if _ready_skill("dash"):
			var rng := float(Game.skill("dash").get("range", 5.0))
			for u in dirs:
				var t: float = out_t.call(u)
				for want in [maxf(t + 0.8, 2.5), t + 0.2]:
					var L := minf(float(want), rng)
					if L < t:
						continue
					var jt: Vector2 = me + u * L
					if Game.is_walkable_point(jt) and not Game.in_hazard(jt, 0.3) and _dash_clear(me, jt) and not _near_monster(jt, 0.7):
						if _cast("dash", jt, "Jumping off burning ground", true):
							_escape_at = _now
							_clear_goal()
							return true
		for u in dirs:
			var t: float = out_t.call(u)
			var to: Vector2 = me + u * t
			if Game.is_walkable_point(to) and not Game.in_hazard(to, 0.2) and _dash_clear(me, to) and not _near_monster(to, 0.5):
				if _send("move", {"direction": snappedf(u.angle(), 0.0001), "distance": snappedf(t, 0.01)}, "", "leaving burning ground", true):
					_escape_at = _now
					_clear_goal()
				return true
		# Boxed in by our own checks: take the server's exit.
		for d in you.get("danger", []):
			if d.get("landsAt") == null and d.get("exit") is Dictionary and Game.shape_contains(d.get("shape", {}), me, 0.3):
				var p := Game.wire_point(Vector2(float(d["exit"]["x"]), float(d["exit"]["y"])))
				if Game.is_walkable_point(p):
					if _send("move", {"x": p.x, "y": p.y}, "", "leaving burning ground (server's exit)", true):
						_escape_at = _now
						_clear_goal()
					return true
	return false


## Something solid (a live monster) within `pad` of its body at `p`.
func _near_monster(p: Vector2, pad: float) -> bool:
	for m in Game.entities():
		if m.get("kind") == "monster" and float(m.get("health", 1)) > 0.0:
			if p.distance_to(Look.entity_pos(m)) < float(m.get("radius", 0.4)) + pad:
				return true
	return false


func _away_from_monsters(me: Vector2) -> Vector2:
	var v := Vector2.ZERO
	for m in Game.entities():
		if m.get("kind") == "monster":
			var d := me.distance_to(Look.entity_pos(m))
			if d < 8.0 and d > 0.05:
				v += (me - Look.entity_pos(m)).normalized() / d
	return v.normalized() if v != Vector2.ZERO else Vector2.from_angle(randf() * TAU)


## Errands (loot, Caches, exploring, the Uplink) are never worth walking
## through a hit. If the server's route now crosses a hazard, stop and put
## that errand aside for a few seconds. Fighting is left alone: EVADE and
## the combat logic handle being in danger mid-fight.
func _route_guard(you: Dictionary) -> bool:
	# Falling back along the trail is fighting, not an errand: stopping it
	# left us standing among three (depth 126, run 17). EVADE owns the zones.
	if you.get("state") != "moving" or _goal_key == "" or _goal_key.begins_with("m:") or _goal_key == "trail":
		return false
	if not Game.path_hazard():
		return false
	_black[_goal_key] = _now + 4.0
	_clear_goal()
	if Game.can("stop"):
		_send("stop", {}, "", "route crosses a hit zone; waiting")
	return true


# ------------------------------------------------------------- momentum

## Jump toward `p` when nothing hostile is close and the straight line is walkable.
func _jump_ahead(me: Vector2, p: Vector2) -> bool:
	if not _ready_skill("dash") or _jump_reserved() or me.distance_to(p) < 4.0 or not _dash_clear(me, p):
		return false
	var rng := float(Game.skill("dash").get("range", 5.0))
	var land := me + (p - me).normalized() * minf(rng, me.distance_to(p))
	if Game.in_hazard(land) or Game.segment_hazard(me, land):
		return false
	var near := _nearest(Game.you(), func(e): return e.get("kind") == "monster" and not e.get("actions", []).is_empty(), 6.0)
	if not near.is_empty():
		return false
	return _cast("dash", p, "jumping ahead")


## Safe to walk up to `p`: not standing in a hit zone and no zone in between.
func _approach_safe(me: Vector2, p: Vector2) -> bool:
	return not Game.in_hazard(p, 0.3) and not Game.segment_hazard(me, p)


## Where to Jump so we land within Strike `reach` of the target at `tp`, or
## INF if Jump can't get us that close, or the line/landing is unsafe.
func _jump_landing(me: Vector2, tp: Vector2, reach: float) -> Vector2:
	var rng := float(Game.skill("dash").get("range", 5.0))
	var dist := me.distance_to(tp)
	var want := dist - reach * 0.7     # stop a little inside reach, not on top of it
	if want > rng or want < 1.0:
		return Vector2.INF
	var land := me + (tp - me).normalized() * want
	if not _dash_clear(me, land) or Game.in_hazard(land) or Game.segment_hazard(me, land):
		return Vector2.INF
	return land


## Dash (and a `move` with a heading) needs a straight walkable line wide
## enough for our body: sample it (seen, walkable, height steps <= 0.5).
func _dash_clear(me: Vector2, p: Vector2) -> bool:
	var rng := float(Game.skill("dash").get("range", 5.0))
	var dist := minf(rng, me.distance_to(p))
	var dir := (p - me).normalized()
	if _dir_blocked(dir):
		return false
	var side := dir.orthogonal() * (float(Game.you().get("radius", 0.35)) + 0.05)
	var prev_h := float(Game.tile_def(Game.tile_at(int(floor(me.x)), int(floor(me.y)))).get("h", 0))
	var t := 0.4
	while t <= dist:
		var q := me + dir * t
		if not Game.is_walkable_point(q) or not Game.is_walkable_point(q + side) or not Game.is_walkable_point(q - side):
			return false
		var h := float(Game.tile_def(Game.tile_at(int(floor(q.x)), int(floor(q.y)))).get("h", 0))
		if absf(h - prev_h) > 0.5:
			return false
		prev_h = h
		t += 0.4
	return true


func _dir_blocked(dir: Vector2) -> bool:
	_blocked_dirs = _blocked_dirs.filter(func(b): return b[1] > _now)
	for b in _blocked_dirs:
		if absf(angle_difference(dir.angle(), b[0])) < 0.35:
			return true
	return false


## Restore earlier the deeper we are, earliest on the floor before a checkpoint
## (a crash there replays up to five floors). Glass cannon needs this.
# ------------------------------------------------------------------ vaults

## Highest checkpoint at or above our deepest floor: 6, 11, 16, ... (0 if none).
func best_checkpoint() -> int:
	if _best_depth < 6:
		return 0
	return 1 + 5 * ((_best_depth - 1) / 5)


func _vault_reset() -> void:
	_vault_floor = false
	_vault_door = {}
	_vault_opened = false


## Vault loot is the floor's level, so a Cert is only worth spending near our
## deepest floor (not on the way back down from a checkpoint).
func _vault_depth_ok() -> bool:
	if Game.mode() != "ranked":
		return false
	return int(Game.snapshot.get("dungeon", {}).get("depth", 0)) >= _best_depth - VAULT_SPAN


func _vault_search_wanted() -> bool:
	return _vault_floor and not _vault_opened and _vault_door.is_empty() \
		and int(Game.inventory.get("keys", 0)) > 0 and _vault_depth_ok()


## Open a locked vault door when we hold a Cert and the floor is deep enough.
## The door lists `interact` only while we hold one (SPEC: keys and doors).
## Its chests are then ordinary Caches for _open_caches.
func _open_vault(you: Dictionary) -> bool:
	if _vault_opened or not _vault_depth_ok() or int(Game.inventory.get("keys", 0)) <= 0:
		return false
	for e in Game.entities():
		if e.get("kind") == "door" and e.get("state") == "locked":
			_vault_door = {"id": str(e["id"]), "pos": Look.entity_pos(e)}
			_vault_floor = true
			if "interact" in e.get("actions", []) and _safe_to_fetch(e):
				return _act_on("interact", e, "opening the vault (%d Certs)" % int(Game.inventory.get("keys", 0)))
	if _vault_door.is_empty():
		return false
	# Seen earlier but not listed now (out of sight): walk back next to it.
	var dp: Vector2 = _vault_door["pos"]
	var me := Look.entity_pos(you)
	if me.distance_to(dp) < 2.0:
		return false
	for off in [Vector2(1, 0), Vector2(-1, 0), Vector2(0, 1), Vector2(0, -1)]:
		var p: Vector2 = dp + off
		var key := "v:%d,%d" % [int(p.x), int(p.y)]
		if Game.is_walkable_point(p) and not (_black.has(key) and _black[key] > _now):
			_go(p, key, "returning to the vault door")
			return true
	return false


# ------------------------------------------------------------------ wilds

## Which region of the Wilds we are in (1 = the Gatehouse's).
func _wilds_region() -> int:
	var rx := RegEx.create_from_string("region (\\d+)")
	var mt := rx.search(String(Game.room.get("name", "")))
	return int(mt.get_string(1)) if mt else 1


## The region whose monsters match our level: 9(r-1)+1 .. 9r.
func _wilds_target() -> int:
	return maxi(1, ceili(float(Game.you().get("level", 1)) / WILDS_LEVELS))


func _wilds_passing() -> bool:
	return _wilds_region() < _wilds_target()


func _wilds_chambers() -> Array:
	return Game.room.get("regions", []).filter(func(r): return r.get("kind") == "chamber" and not r.get("safe", false))


static func _region_center(r: Dictionary) -> Vector2:
	return Vector2(float(r.get("x", 0)) + float(r.get("width", 0)) / 2.0, float(r.get("y", 0)) + float(r.get("height", 0)) / 2.0)


## Below our region: head for the gate in the chamber farthest from the
## entrance (the boss's) and take it. At our region: sweep chamber to chamber;
## monsters come back 25 s after they die, so this never runs dry.
func _wilds_travel(you: Dictionary) -> void:
	var me := Look.entity_pos(you)
	# Not getting anywhere (boxed in, or a target the server can't path to):
	# drop the target for a while and fight whatever is on us.
	if _wilds_mark == Vector2.INF or me.distance_to(_wilds_mark) > 1.5 or _now - _wilds_travel_t > 1.0:
		_wilds_mark = me
		_wilds_mark_t = _now
	elif _now - _wilds_mark_t > 6.0:
		print("[ap] stuck at %s for 6 s: dropping %s, fighting back" % [me.round(), _goal_key])
		if _goal_key != "":
			_black[_goal_key] = _now + 30.0
		_clear_goal()
		_wilds_chamber = -1
		_wilds_fight_until = _now + 8.0
		_wilds_mark = me
		_wilds_mark_t = _now
	_wilds_travel_t = _now
	var chambers := _wilds_chambers()
	if chambers.is_empty():
		_explore(you)
		return
	var ent := Vector2(float(Game.room.get("entrance", {}).get("x", 0)), float(Game.room.get("entrance", {}).get("y", 0)))
	if _wilds_passing():
		var gate := _nearest(you, func(e): return e.get("kind") == "portal" and "interact" in e.get("actions", []), 30.0)
		if not gate.is_empty():
			_wait = 1.5  # the region changes right after this
			_act_on("interact", gate, "taking the gate to region %d (level %d needs region %d)" % [_wilds_region() + 1, int(you.get("level", 0)), _wilds_target()])
			return
		var far := _gate_chamber(ent)
		if _wilds_logged_room != String(Game.room.get("name", "")):
			_wilds_logged_room = String(Game.room.get("name", ""))
			print("[ap] %s: entrance %s, gate chamber %s %s" % [_wilds_logged_room, ent, far.get("name"), [far.get("x"), far.get("y"), far.get("width"), far.get("height")]])
			for c in chambers:
				print("[ap]   chamber %s %s" % [c.get("name"), [c.get("x"), c.get("y"), c.get("width"), c.get("height")]])
		_wilds_head_to(you, me, far, "heading for the gate (region %d -> %d)" % [_wilds_region(), _wilds_target()])
		return
	# The server lists only chambers we have seen: explore until we know them all.
	if chambers.size() < WILDS_CHAMBERS - 1 and _frontier(me) != Vector2.INF:
		_explore(you)
		return
	if _wilds_chamber < 0 or _wilds_chamber >= chambers.size() or _region_center(chambers[_wilds_chamber]).distance_to(me) < 4.0:
		# Next chamber: the nearest one we are not standing in, a little random so it roams.
		var order := range(chambers.size())
		order.sort_custom(func(a, b): return _region_center(chambers[a]).distance_to(me) < _region_center(chambers[b]).distance_to(me))
		var pick: int = order[mini(order.size() - 1, 1 + randi() % 3)] if order.size() > 1 else order[0]
		_wilds_chamber = pick
		_wilds_goal_since = _now
		_wilds_goal_pos = me
	elif _now - _wilds_goal_since > 30.0:
		if me.distance_to(_wilds_goal_pos) < 3.0:
			_wilds_chamber = -1  # not getting there: choose another
			return
		_wilds_goal_since = _now
		_wilds_goal_pos = me
	_wilds_head_to(you, me, chambers[_wilds_chamber], "hunting through %s (region %d)" % [String(chambers[_wilds_chamber].get("name", "?")), _wilds_region()])


## The boss's chamber, where the gate stands: the map corner opposite the
## entrance. `regions` lists only chambers we have seen, so until that one is
## among them, aim at a chamber-sized box in that corner (explored toward).
func _gate_chamber(ent: Vector2) -> Dictionary:
	var w := float(Game.room.get("width", 0)); var h := float(Game.room.get("height", 0))
	var corner := Vector2(0.0 if ent.x > w / 2.0 else w, 0.0 if ent.y > h / 2.0 else h)
	for c in _wilds_chambers():
		var r := Rect2(float(c.get("x", 0)), float(c.get("y", 0)), float(c.get("width", 0)), float(c.get("height", 0)))
		if r.grow(1.0).has_point(corner.clamp(Vector2(0.5, 0.5), Vector2(w - 0.5, h - 0.5))):
			return c
	var bw := 32.0; var bh := 24.0
	return {"name": "the far corner", "x": int(clampf(corner.x - bw, 0.0, w - bw)) if corner.x > 0.0 else 0,
		"y": int(clampf(corner.y - bh, 0.0, h - bh)) if corner.y > 0.0 else 0, "width": int(bw), "height": int(bh)}


## Walk to a chamber: to its nearest seen walkable tile if we have seen any,
## otherwise to the seen edge of the map closest to it.
func _wilds_head_to(you: Dictionary, me: Vector2, r: Dictionary, why: String) -> void:
	var c := _region_center(r)
	var best := Vector2.INF
	var x0 := int(r.get("x", 0)); var y0 := int(r.get("y", 0))
	for y in range(y0, y0 + int(r.get("height", 0))):
		for x in range(x0, x0 + int(r.get("width", 0))):
			var p := Vector2(x + 0.5, y + 0.5)
			if Game.tile_at(x, y) != "?" and Game.is_walkable_point(p) and p.distance_to(c) < best.distance_to(c):
				var key := "c:%d,%d" % [x, y]
				if not (_black.has(key) and _black[key] > _now):
					best = p
	if best != Vector2.INF:
		if me.distance_to(best) < 1.5:
			_wilds_chamber = -1
			_black["c:%d,%d" % [int(best.x), int(best.y)]] = _now + 20.0  # there: next time pick elsewhere
			_explore(you)
			return
		if not _jump_ahead(me, best):
			_go(best, "c:%d,%d" % [int(best.x), int(best.y)], why)
		return
	var f := _frontier_toward(me, c)
	if f == Vector2.INF:
		_explore(you)
		return
	if me.distance_to(f) < 1.5:
		# Standing on it and the fog beyond never lifts (a wall's far side):
		# set it aside, or we pick the same edge forever.
		_black["f:%d,%d" % [int(f.x), int(f.y)]] = _now + 60.0
		return
	if not _jump_ahead(me, f):
		_go(f, "f:%d,%d" % [int(f.x), int(f.y)], why)


## Seen walkable tile bordering unmapped ground that is closest to `target`.
func _frontier_toward(me: Vector2, target: Vector2) -> Vector2:
	var start := Vector2i(int(floor(me.x)), int(floor(me.y)))
	var seen := {start: true}
	var q: Array[Vector2i] = [start]
	var head := 0
	var best := Vector2.INF
	var dirs := [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]
	while head < q.size() and head < 30000:
		var cell: Vector2i = q[head]
		head += 1
		var key := "f:%d,%d" % [cell.x, cell.y]
		for d in dirs:
			if Game.tile_at(cell.x + d.x, cell.y + d.y) == "?" and cell != start and not (_black.has(key) and _black[key] > _now):
				var p := Vector2(cell.x + 0.5, cell.y + 0.5)
				if Game.is_walkable_point(p) and p.distance_to(target) < best.distance_to(target):
					best = p
				break
		var h0 := float(Game.tile_def(Game.tile_at(cell.x, cell.y)).get("h", 0))
		for d in dirs:
			var n: Vector2i = cell + d
			if seen.has(n):
				continue
			var code := Game.tile_at(n.x, n.y)
			if code == "?" or not bool(Game.tile_def(code).get("walk", false)):
				continue
			if absf(float(Game.tile_def(code).get("h", 0)) - h0) > 0.5:
				continue
			seen[n] = true
			q.append(n)
	return best


## Out of combat and missing Integrity: cast Defrag every time it's ready
## until we're full. Daemon RESTORE only uses it below its threshold, so we
## used to walk into the next pack a few hundred down. Never costs the next
## fight its Compute: free with Effortless, otherwise only if we stay above
## RECHARGE_AT.
func _top_up(you: Dictionary) -> bool:
	var mx := float(you.get("maxHealth", 0))
	if mx <= 0.0 or float(you.get("health", 0)) >= mx - 1.0 or not _ready_skill("mend") or not Game.can("mend"):
		return false
	if not you.get("danger", []).is_empty():
		return false
	var my_id := str(you.get("id"))
	for e in Game.entities():
		if e.get("kind") == "monster" and str(e.get("targetId")) == my_id:
			return false
	var me := Look.entity_pos(you)
	if not Game.hit_risk(me, Game.cast_ticks("mend")).is_empty() or Game.in_hazard(me):
		return false
	var cost := float(Game.skill("mend").get("manaCost", 0))
	var mana := float(you.get("mana", 0))
	if cost > 0.0 and mana - cost < float(you.get("maxMana", 0)) * RECHARGE_AT:
		return false
	return _cast("mend", me, "Defrag top-up (Integrity %d/%d)" % [int(you.get("health", 0)), int(mx)])


## Compute (mana) is low and nothing is fighting us: starting the next pull now
## leaves us unable to shoot back. Hysteresis: start below RECHARGE_AT, wait
## until RECHARGE_END or RECHARGE_MAX_S. Any monster targeting us ends it.
func _need_recharge(you: Dictionary) -> bool:
	var mx := float(you.get("maxMana", 0))
	var hmx := float(you.get("maxHealth", 0))
	if mx <= 0.0 or hmx <= 0.0:
		return false
	var frac := float(you.get("mana", 0)) / mx
	var hp := float(you.get("health", 0))
	var hurt := hp < hmx - 1.0 and not _one_shot()  # one-shot: missing health changes nothing
	var my_id := str(you.get("id"))
	for e in Game.entities():
		if e.get("kind") == "monster" and str(e.get("targetId")) == my_id:
			if _recharging:
				print("[autopilot] recharge interrupted: %s is on us (Compute %d%%, Integrity %d/%d)" % [Look.entity_label(e), int(frac * 100), int(hp), int(hmx)])
			_recharging = false
			return false
	# Start when Compute is low or Integrity isn't full; finish only when both
	# are back (Compute to RECHARGE_END, Integrity to full). Integrity returns
	# slowly (2/s after 5 s unhurt, plus Defrag top-ups), so it gets a longer cap.
	var cap := RECHARGE_HEAL_MAX_S if hurt else RECHARGE_MAX_S
	if not _recharging and (frac < RECHARGE_AT or hurt):
		_recharging = true
		_recharge_since = _now
		hud.push_line("AUTOPILOT: Compute %d%%, Integrity %d/%d: recovering before the next fight" % [int(frac * 100), int(hp), int(hmx)], Look.SYSOP)
		print("[autopilot] recharge start: Compute %d%%, Integrity %d/%d" % [int(frac * 100), int(hp), int(hmx)])
	elif _recharging and ((frac >= RECHARGE_END and not hurt) or _now - _recharge_since > cap):
		_recharging = false
		print("[autopilot] recharge done: Compute %d%%, Integrity %d/%d after %.1f s" % [int(frac * 100), int(hp), int(hmx), _now - _recharge_since])
	return _recharging


## While recharging: stand still out of reach of sleeping monsters, so walking
## on (explore, loot runs, the next room) doesn't pull them early.
func _recharge(you: Dictionary) -> bool:
	if Game.mode() == "hub" and _wilds_passing():
		return false  # nothing down here needs Compute; keep walking
	if not _need_recharge(you):
		return false
	var me := Look.entity_pos(you)
	var close: Array = _idle.filter(func(e): return me.distance_to(Look.entity_pos(e)) < AGGRO_R)
	if not close.is_empty() and Game.can("move") and _now - _recharge_step_at > 0.6:
		var out := _kite_point(me, close, 3.0)
		if out != Vector2.INF and not _near_monster(out, 0.0):
			_recharge_step_at = _now
			_clear_goal()
			var dv := out - me
			_send("move", {"direction": snappedf(dv.angle(), 0.0001), "distance": snappedf(dv.length(), 0.01)}, "", "backing away to recharge")
			return true
	if you.get("state") == "moving" and Game.can("stop"):
		_clear_goal()
		_send("stop", {}, "", "recharging Compute")
		return true
	var frac := float(you.get("mana", 0)) / maxf(1.0, float(you.get("maxMana", 1)))
	_say("recovering: Compute %d%%, Integrity %d/%d" % [int(frac * 100), int(you.get("health", 0)), int(you.get("maxHealth", 0))])
	return true


func _set_caution(depth: int) -> void:
	if _daemons == null or not "restore_at" in _daemons:
		return
	var at := 0.35
	if depth >= 16:
		at = 0.5
	if depth >= 10 and depth % 5 == 0:
		at = 0.6
	_daemons.restore_at = at


# ------------------------------------------------------------------ helpers

func _nearest(you: Dictionary, pred: Callable, max_d: float) -> Dictionary:
	var me := Look.entity_pos(you)
	var best := {}
	var bd := max_d
	for e in Game.entities():
		var key := "o:" + str(e.get("id"))
		if _black.has(key) and _black[key] > _now:
			continue
		if not pred.call(e):
			continue
		var d := me.distance_to(Look.entity_pos(e))
		if d < bd:
			bd = d
			best = e
	return best


func _act_on(intent: String, e: Dictionary, why: String) -> bool:
	var key := "o:" + str(e["id"])
	if Game.you().get("state") == "moving" and _goal_key == key:
		return true  # already walking there
	if _start_blocked(Look.entity_pos(e), key):
		return true
	_goal_key = key
	_goal = Look.entity_pos(e)
	_send(intent, {"targetId": e["id"]}, key, why)
	return true


## The server's path ignores burning ground, and the route guard only sees
## the path once we're on it: having just jumped off a patch (it lasts 5 s),
## the walk to the next goal went straight back through it. If the way
## starts through a hit zone, hold off that goal for a second.
func _start_blocked(p: Vector2, key: String) -> bool:
	var me := Look.entity_pos(Game.you())
	if not Game.segment_hazard(me, me + (p - me).limit_length(3.0), 0.45):
		return false
	_black[key] = _now + 1.0
	_say("waiting for a hit zone to clear")
	return true


func _go(p: Vector2, key: String, why: String) -> void:
	if not Game.can("move") or not Game.is_walkable_point(p):
		_black[key] = _now + BLACKLIST_S
		return
	if _goal_key == key and Game.you().get("state") == "moving":
		_say(why)
		return
	if _start_blocked(p, key):
		return
	_goal = p
	_goal_key = key
	_goal_since = _now
	_goal_start_pos = Look.entity_pos(Game.you())
	var w := Game.wire_point(p)
	_send("move", {"x": w.x, "y": w.y}, key, why)


## Fair-play cap: at most MAX_SENDS_PER_S autopilot intents in any second.
## One send a second stays in reserve for `urgent` ones (leaving burning
## ground): dodge moves used to spend the whole budget just before the
## ground landed, and the escape was silently dropped.
func _budget_ok(urgent := false) -> bool:
	while not _send_times.is_empty() and _now - float(_send_times[0]) > 1.0:
		_send_times.pop_front()
	return _send_times.size() < MAX_SENDS_PER_S - (0 if urgent else 1)


func _send(type: String, fields: Dictionary, key: String, why: String, urgent := false) -> bool:
	if not _budget_ok(urgent):
		return false
	_send_times.append(_now)
	var rid := Net.send_intent(type, fields)
	if key != "" and rid != "":
		_ours[rid] = key
	_say(why)
	_wait = AFTER_SEND_S
	return true


func _clear_goal() -> void:
	_goal = Vector2.INF
	_goal_key = ""


func _say(s: String) -> void:
	if s == _status:
		return
	# Log what the autopilot is doing when the kind of thing changes (digits
	# stripped, so "recharging 43%" -> "44%" is one line, not fifty).
	var kind := RegEx.create_from_string("[0-9.%()-]+").sub(s, "", true)
	if kind != _status_kind:
		_status_kind = kind
		print("[ap] %s %s" % [Time.get_time_string_from_system(), s])
	_status = s
	_label.text = "AUTOPILOT · " + s.to_upper() + "   [Q]"


func _on_reject(msg: Dictionary, _req: Dictionary) -> void:
	# A heading with no room right now (usually our body against a wall or pit
	# edge the centre line misses): don't pick it again for a moment.
	if msg.get("code") == "no_path" and _req.get("direction") != null:
		_blocked_dirs.append([float(_req["direction"]), _now + 1.5])
	var key: String = _ours.get(msg.get("requestId"), "")
	_ours.erase(msg.get("requestId"))
	if key != "":
		_black[key] = _now + BLACKLIST_S
		if key == _goal_key:
			_clear_goal()


func _on_event(ev: Dictionary) -> void:
	match ev.get("type"):
		"action_interrupted":
			var key: String = _ours.get(ev.get("requestId"), "")
			if key != "" and ev.get("reason") not in ["replaced"]:
				_black[key] = _now + 3.0
				if key == _goal_key:
					_clear_goal()
		"item_dropped":
			if ev.get("sourceId") == Game.you().get("id"):
				_dropped_items[str(ev.get("item", {}).get("id"))] = true
		"key_picked_up":
			if str(ev.get("by")) == str(Game.you().get("id")):
				_vault_floor = true
		"door_opened":
			if str(ev.get("by")) == str(Game.you().get("id")):
				_vault_opened = true
				print("[ap] vault opened at depth %d (%d Certs left)" % [int(Game.snapshot.get("dungeon", {}).get("depth", 0)), int(Game.inventory.get("keys", 0))])
		"dungeon_complete":
			hud.push_line("AUTOPILOT: course finished.", Look.BOSS)
