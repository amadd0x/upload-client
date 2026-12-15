class_name BuildLive
extends RefCounted
## Build (pure model) applied to the live Game state. Empty results when the
## data isn't there yet, so callers fall back to the old behaviour.


static func ready() -> bool:
	return not Game.you().get("stats", {}).is_empty() and not Game.catalogue.get("skills", []).is_empty() \
		and not Game.inventory.is_empty()


## you.stats plus `_threat_raw` for Build.value's hits-to-die term.
static func stats() -> Dictionary:
	var s: Dictionary = Game.you().get("stats", {}).duplicate()
	s["_threat_raw"] = threat_raw()
	return BuildDial.apply(s, int(Game.snapshot.get("dungeon", {}).get("depth", 0)))


## Strongest unshaped monster hit (before armour) at the highest monster level
## seen on this run's recent floors: elite x1.3, level growth from the catalogue.
## Shaped attacks are dodgeable telegraphs, so they don't set the bar.
static var _level_seen := 0
static var _level_depth := -1

static func threat_raw() -> float:
	var depth := int(Game.snapshot.get("dungeon", {}).get("depth", 0))
	if depth < _level_depth - 3:
		_level_seen = 0  # back near the top (new run): forget the deep floors
	_level_depth = depth
	for m in Game.entities():
		if m.get("kind") == "monster":
			_level_seen = maxi(_level_seen, int(m.get("level", 0)))
	if _level_seen <= 0:
		return 0.0
	var top := 0.0
	for cm in Game.catalogue.get("monsters", []):
		for a in cm.get("attacks", []):
			if a.get("shape") == null:
				top = maxf(top, float(a.get("damageMax", 0)))
	var growth := float(Game.catalogue.get("rules", {}).get("monsterGrowthPerLevel", 1.15))
	return top * pow(growth, _level_seen - 1) * 1.3


## Everything the scores depend on, worked out at most once per frame. The
## optimiser scores every gear combination, and callers ask every frame
## (EQUIP daemon) or every think (autopilot): ~60 ms a think in the Wilds.
static var _inv_ref = null
static var _inv_gen := 0
static var _key_frame := -1
static var _key := ""

static func _cache_key() -> String:
	var f := Engine.get_process_frames()
	if f == _key_frame:
		return _key
	_key_frame = f
	if not is_same(_inv_ref, Game.inventory):  # Game swaps in a new dict per inventory message
		_inv_ref = Game.inventory
		_inv_gen += 1
	var you := Game.you()
	_key = "%d/%s/%d/%d/%.2f" % [_inv_gen, str(you.get("level")), you.get("stats", {}).hash(), int(threat_raw()),
		BuildDial.position(int(Game.snapshot.get("dungeon", {}).get("depth", 0)))]
	return _key


## {"item", "gain", "slot"} or {}.
static var _equip_key := ""
static var _equip_pick := {}

static func best_equip() -> Dictionary:
	if not ready():
		return {}
	var key := _cache_key()
	if key != _equip_key:
		_equip_key = key
		var you := Game.you()
		_equip_pick = Build.best_equip(stats(), you.get("skills", []), Game.catalogue.get("skills", []), Game.inventory)
	return _equip_pick


## What this Module adds to the best loadout (1.0 = nothing). -1 when unknown.
## Cached per inventory update: it scores every combination twice.
static var _gain_cache := {}
static var _gain_key := ""
static var _bag_best := {}

static func item_gain(item: Dictionary) -> float:
	if not ready() or String(item.get("slot", "")) == "":
		return -1.0
	var you := Game.you()
	var key := _cache_key()
	if key != _gain_key:
		_gain_key = key
		_gain_cache.clear()
		_bag_best = Build.best_set(stats(), you.get("skills", []), Game.catalogue.get("skills", []),
			Game.inventory.get("equipment", {}), Game.inventory.get("bag", []))
	var id := str(item.get("id"))
	if not _gain_cache.has(id):
		_gain_cache[id] = Build.item_gain(stats(), you.get("skills", []), Game.catalogue.get("skills", []), Game.inventory, item, _bag_best)
	return float(_gain_cache[id])


## [{"skillId","slot","augmentId"}] socket changes worth making.
static var _sock_key := ""
static var _sock_pick := []

static func best_sockets() -> Array:
	if not ready():
		return []
	var key := "%s/%d" % [_cache_key(), Game.you().get("skills", []).hash()]
	if key != _sock_key:
		_sock_key = key
		var you := Game.you()
		_sock_pick = Build.best_sockets(stats(), you.get("skills", []), Game.catalogue.get("skills", []),
			Game.inventory, Game.catalogue.get("augments", []))
	return _sock_pick
