class_name Geom
extends RefCounted
## Pure shape geometry (no autoloads), shared by Game and offline tests.


static func shape_contains(s: Dictionary, p: Vector2, margin: float = 0.0) -> bool:
	var o := Vector2(float(s.get("x", 0)), float(s.get("y", 0)))
	match s.get("shape"):
		"circle":
			return p.distance_to(o) <= float(s.get("radius", 1)) + margin
		"cone":
			var v := p - o
			if v.length() > float(s.get("range", 2)) + margin:
				return false
			if v.length() <= margin:
				return true
			var half := deg_to_rad(float(s.get("angle", 90))) / 2.0
			return absf(angle_difference(float(s.get("facing", 0)), v.angle())) <= half + margin / maxf(0.5, v.length())
		"line":
			var dir := Vector2.from_angle(float(s.get("facing", 0)))
			var v := p - o
			var along := v.dot(dir)
			var across := absf(v.dot(dir.orthogonal()))
			return along >= -margin and along <= float(s.get("length", 1)) + margin and across <= float(s.get("width", 1)) / 2.0 + margin
	return false
