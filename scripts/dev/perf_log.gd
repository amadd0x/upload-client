extends Node
## Every 10 s, one [perf] line: frame rate, worst frame, and the two heavy
## spenders (map redraws, autopilot thinking). Cheap enough to leave on.
const EVERY_S := 10.0
const MapView := preload("res://scripts/world/map_view.gd")
const Autopilot := preload("res://scripts/features/autopilot.gd")
var _t := 0.0
var _frames := 0
var _worst := 0.0
var _slow := 0                # frames over 1/50 s


func _process(delta: float) -> void:
	_t += delta
	_frames += 1
	_worst = maxf(_worst, delta)
	if delta > 0.02:
		_slow += 1
	if _t < EVERY_S:
		return
	var md := MapView.draws
	print("[perf] %.0f fps (cap %d, vsync %s), worst frame %.0f ms, %d frames >20 ms | map redraws %d avg %.1f ms | autopilot thinks %d avg %.2f ms max %.1f ms" % [
		_frames / _t, Engine.max_fps, DisplayServer.window_get_vsync_mode() != DisplayServer.VSYNC_DISABLED,
		_worst * 1000.0, _slow, md, (MapView.draw_us / 1000.0 / md) if md > 0 else 0.0,
		Autopilot.thinks, (Autopilot.think_us / 1000.0 / Autopilot.thinks) if Autopilot.thinks > 0 else 0.0, Autopilot.think_us_max / 1000.0])
	_t = 0.0; _frames = 0; _worst = 0.0; _slow = 0
	MapView.draws = 0; MapView.draw_us = 0
	Autopilot.thinks = 0; Autopilot.think_us = 0; Autopilot.think_us_max = 0
