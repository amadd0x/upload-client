class_name BuildDial
extends RefCounted
## Offence/defence dial for the build optimiser, learned while we play.
##
## One number per depth band, x in [-1, 1]. 0 is the old fixed balance
## (Build.SURVIVAL_EXPONENT 0.4, Build.HITS_TARGET 3); +1 is the most
## defensive (0.8, 5 hits), -1 the most offensive (0.3, 2 hits).
##   - a death from a direct hit (killer is a monster)  -> +STEP_DEATH
##   - a floor cleared with no such death               -> -STEP_FLOOR
## Burning-ground deaths (killer is an area) don't count: no gear survives
## them. The dial goes to Build.value through stats `_surv_exp`/`_hits_target`
## (BuildLive.stats) and is saved per band in user://build_dial.cfg.

const CFG_PATH := "user://build_dial.cfg"
const BAND := 5
const STEP_DEATH := 0.1
const STEP_FLOOR := 0.05
const EXP_RANGE := [0.3, 0.4, 0.8]      # x = -1, 0, +1
const HITS_RANGE := [2.0, 3.0, 5.0]

static var _x := {}                      # band start depth -> x
static var _loaded := false
static var _cfg_path := CFG_PATH         # tests point this elsewhere
static var _depth := 0                   # current floor
static var _hit_death_here := false      # a hit killed us on this floor


## First depth of the band holding `depth` (61..65 -> 61, 66..70 -> 66).
static func band(depth: int) -> int:
	return (maxi(depth, 1) - 1) / BAND * BAND + 1


static func _lerp3(r: Array, x: float) -> float:
	return lerpf(r[1], r[2], x) if x >= 0.0 else lerpf(r[1], r[0], -x)


## {"exp", "hits"} for dial position x.
static func params(x: float) -> Dictionary:
	x = clampf(x, -1.0, 1.0)
	return {"exp": _lerp3(EXP_RANGE, x), "hits": _lerp3(HITS_RANGE, x)}


static func position(depth: int) -> float:
	_load()
	return float(_x.get(band(depth), 0.0))


## Stats keys Build.value reads for this depth.
static func apply(stats: Dictionary, depth: int) -> Dictionary:
	var p := params(position(depth))
	stats["_surv_exp"] = p["exp"]
	stats["_hits_target"] = p["hits"]
	return stats


## Move the dial for `depth`'s band by `delta`; returns the new position.
static func nudge(depth: int, delta: float, why: String) -> float:
	_load()
	var b := band(depth)
	var old := float(_x.get(b, 0.0))
	var nx := clampf(old + delta, -1.0, 1.0)
	if is_equal_approx(nx, old):
		return old
	_x[b] = nx
	_save()
	var p := params(nx)
	print("[dial] depths %d-%d: %s -> %+.2f (durability exp %.2f, survive %.1f hits)" % [b, b + BAND - 1, why, nx, p["exp"], p["hits"]])
	return nx


## Our death: `killer_kind` is the killer entity's kind ("" if unknown).
static func on_death(depth: int, killer_kind: String) -> void:
	if depth <= 0:
		return
	if killer_kind == "area":
		print("[dial] depth %d: burning-ground death, dial unchanged" % depth)
		return
	if killer_kind == "":
		print("[dial] depth %d: death with unknown killer, dial unchanged" % depth)
		return
	_hit_death_here = true
	nudge(depth, STEP_DEATH, "death from a hit")


## Every snapshot's depth. Going one floor deeper with no hit-death on the
## floor we left counts as a clean clear for that floor's band.
static func on_depth(depth: int) -> void:
	if depth <= 0 or depth == _depth:
		return
	if _depth > 0 and depth == _depth + 1 and not _hit_death_here:
		nudge(_depth, -STEP_FLOOR, "floor %d cleared without a hit-death" % _depth)
	_depth = depth
	_hit_death_here = false


static func _load() -> void:
	if _loaded:
		return
	_loaded = true
	_x.clear()
	var cfg := ConfigFile.new()
	if cfg.load(_cfg_path) != OK:
		return
	for k in cfg.get_section_keys("dial") if cfg.has_section("dial") else []:
		_x[int(k)] = clampf(float(cfg.get_value("dial", k, 0.0)), -1.0, 1.0)


static func _save() -> void:
	var cfg := ConfigFile.new()
	for b in _x:
		cfg.set_value("dial", str(b), _x[b])
	cfg.save(_cfg_path)


## Tests only: forget everything and use another file.
static func reset_for_test(path: String) -> void:
	_cfg_path = path
	_x.clear()
	_loaded = false
	_depth = 0
	_hit_death_here = false
