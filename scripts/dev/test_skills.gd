extends Node
## Scripted practice-mode test of the Skills feature, driven through
## skills.gd's real cast() path with a fake cursor point:
##   godot --headless --path . -- --test=skills
## Spawns two Corruptions side by side, then Burst (point aim), Packet,
## Sweep (heading), Jump (heading + distance) and Defrag. Passes when every
## skill was used, one area skill hit 2+ targets at once, and the server
## raised no warning/error. Exits 0 on PASS, 1 on FAIL.

const TIMEOUT_S := 80.0

var world: Node2D
var skills: Node
var _step := "wait_hub"
var _t := 0.0
var _total := 0.0
var _failures: Array[String] = []
var _room_seen := false
var _used := {}         # skillId -> true (skill_used by me)
var _area_hits := {}    # "skill@tick" -> {targetId: true}
var _away := Vector2.ZERO  # direction with room to Jump into
var _spawn_dir := Vector2.ZERO


func _ready() -> void:
	Game.game_event.connect(_on_event)
	Game.room_changed.connect(func(_r): _room_seen = true)
	Net.request_rejected.connect(func(m, r):
		if m.get("tier") != "normal":
			_failures.append("reject %s: %s (%s)" % [m.get("code"), m.get("message"), JSON.stringify(r)])
		else:
			_log("normal reject %s: %s" % [m.get("code"), m.get("message")]))
	skills = get_parent().get_node("Skills")


func _log(s: String) -> void:
	print("[test_skills] ", s)


func _go(step: String) -> void:
	_log("-> " + step)
	_step = step
	_t = 0.0


## Monsters nearest first (the practice room has its own, farther away).
func _monsters() -> Array:
	var out := []
	var me := Look.entity_pos(Game.you())
	for e in Game.entities():
		if e.get("kind") == "monster":
			out.append(e)
	out.sort_custom(func(a, b): return Look.entity_pos(a).distance_to(me) < Look.entity_pos(b).distance_to(me))
	return out


func _try(id: String, cursor: Vector2) -> bool:
	# Only press the key when the skill would actually go (avoid notice spam).
	if skills.plan_cast(id, cursor).has("fields"):
		return skills.cast(id, cursor)
	return false


func _process(delta: float) -> void:
	_t += delta
	_total += delta
	if _total > TIMEOUT_S:
		_finish("timed out in step " + _step)
		return
	if Game.snapshot.is_empty():
		return
	var you := Game.you()
	var me := Look.entity_pos(you)
	if you.get("state") == "dead":
		if _step in ["wait_hub", "settle"]:
			if Game.can("respawn") and _t > 0.5:
				Net.send_intent("respawn")
				_t = 0.0
			return
		_finish("crashed in step " + _step)
		return
	match _step:
		"wait_hub":
			if Game.mode() == "practice":
				_room_seen = false
				Net.send_intent("debug", {"command": "reset"})
				_go("resetting")
			elif Game.can("enter_dungeon"):
				Net.send_intent("enter_dungeon", {"mode": "practice", "restart": true})
				_go("entering")
		"resetting":
			if _room_seen:
				_go("settle")
		"entering":
			if Game.mode() == "practice":
				_go("settle")
		"settle":
			if _t > 1.0:
				# Two spawn spots 3 tiles out, side by side; Jump the other way.
				for dir in [Vector2.RIGHT, Vector2.DOWN, Vector2.LEFT, Vector2.UP]:
					var a: Vector2 = me + dir * 3.0
					var b: Vector2 = a + dir.orthogonal() * 1.0
					if Game.is_walkable_point(a) and Game.is_walkable_point(b) and Game.is_walkable_point(me + dir * 1.5):
						_spawn_dir = dir
						for p in [a, b]:
							Net.send_intent("debug", {"command": "spawn_monster", "monster": "skeleton", "level": 3,
								"x": floor(p.x) + 0.5, "y": floor(p.y) + 0.5})
						break
				if _spawn_dir == Vector2.ZERO:
					_finish("no room to spawn two monsters")
					return
				var best := 0.0
				for dir in [-_spawn_dir, _spawn_dir.orthogonal(), -_spawn_dir.orthogonal()]:
					var room := 0.0
					while room < 4.0 and Game.is_walkable_point(me + dir * (room + 0.5)):
						room += 0.5
					if room > best:
						best = room
						_away = dir
				_go("blast")
		"blast":
			var ms := _monsters()
			if _t > 0.6 and ms.size() >= 2:
				var mid := (Look.entity_pos(ms[0]) + Look.entity_pos(ms[1])) / 2.0
				# Aim at open ground just beside the pair, so the point path is used.
				var off := (mid - me).normalized().orthogonal() * 1.2
				if _try("blast", mid + off) or _try("blast", mid - off):
					_go("wait_blast")
			if _t > 5.0:
				_finish("never got to cast Burst (monsters=%d)" % ms.size())
		"wait_blast":
			if _used.has("blast") and you.get("state") == "idle":
				_go("bolt")
			elif _t > 3.0:
				_finish("Burst never resolved")
		"bolt":
			for m in _monsters():
				if _try("bolt", Look.entity_pos(m)):
					_go("wait_bolt")
					return
			if _t > 4.0:
				_finish("never got to cast Packet")
		"wait_bolt":
			if _used.has("bolt") and you.get("state") == "idle":
				_go("cleave")
			elif _t > 3.0:
				_finish("Packet never resolved")
		"cleave":
			var ms := _monsters()
			if ms.is_empty():
				_log("monsters already purged; Sweep at the air")
				if _try("cleave", me + _spawn_dir * 2.0):
					_go("wait_cleave")
				return
			var near := []
			for m in ms:
				if Look.entity_pos(m).distance_to(me) < 2.2:
					near.append(m)
			if near.size() >= mini(2, ms.size()) or _t > 3.0:
				var c := Vector2.ZERO
				for m in (near if not near.is_empty() else ms):
					c += Look.entity_pos(m)
				c /= float(maxi(1, (near if not near.is_empty() else ms).size()))
				if _try("cleave", c):
					_go("wait_cleave")
			if _t > 6.0:
				_finish("never got to cast Sweep")
		"wait_cleave":
			if _used.has("cleave") and you.get("state") == "idle":
				_go("dash")
			elif _t > 3.0:
				_finish("Sweep never resolved")
		"dash":
			if _try("dash", me + _away * 4.0):
				_go("wait_dash")
			elif _t > 5.0:
				_finish("never got to cast Jump")
		"wait_dash":
			if _used.has("dash") and you.get("state") == "idle":
				_go("mend")
			elif _t > 3.0:
				_finish("Jump never resolved")
		"mend":
			if _try("mend", me):
				_go("wait_mend")
			elif _t > 8.0:
				_finish("never got to cast Defrag")
		"wait_mend":
			if _used.has("mend"):
				Net.send_intent("debug", {"command": "kill_all"})
				_go("leave")
			elif _t > 3.0:
				_finish("Defrag never resolved")
		"leave":
			if _t > 0.5:
				if Game.can("leave_dungeon"):
					Net.send_intent("leave_dungeon")
				_go("back_home")
		"back_home":
			if Game.mode() == "hub":
				_finish("")


func _on_event(ev: Dictionary) -> void:
	var me := String(Game.you().get("id", ""))
	match ev.get("type"):
		"skill_used":
			if ev.get("sourceId") == me:
				_used[ev.get("skillId")] = true
				_log("skill_used " + JSON.stringify(ev))
		"damage":
			if ev.get("sourceId") == me and ev.get("skillId") in ["blast", "cleave"]:
				var key := "%s@%d" % [ev.get("skillId"), int(ev.get("tick", 0))]
				if not _area_hits.has(key):
					_area_hits[key] = {}
				_area_hits[key][ev.get("targetId")] = true
		"action_interrupted":
			_log("interrupted: " + JSON.stringify(ev))


func _finish(err: String) -> void:
	set_process(false)
	if err != "":
		_failures.append(err)
	for id in ["bolt", "blast", "cleave", "dash", "mend"]:
		if not _used.has(id):
			_failures.append("no skill_used for " + id)
	var best := 0
	for key in _area_hits:
		_log("area hit %s -> %d targets" % [key, _area_hits[key].size()])
		best = maxi(best, _area_hits[key].size())
	if best < 2:
		_failures.append("no area skill hit two targets at once")
	if _failures.is_empty():
		print("[test_skills] PASS")
	else:
		printerr("[test_skills] FAIL: ", "; ".join(_failures))
	Net.disconnect_from_server()
	await get_tree().create_timer(0.3).timeout
	get_tree().quit(0 if _failures.is_empty() else 1)
