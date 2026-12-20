extends RefCounted
## Pure data. Coordinates are logical canvas pixels, never paths or expressions.


static func defaults(raw: Dictionary) -> Dictionary:
	var result := raw.duplicate(true)
	result.canvas = result.get("canvas", [256, 256])
	var canvas := vector(result.canvas)
	result.window_size = result.get("window_size", [760, 420])
	result.base_scale = result.get("base_scale", 1.0)
	result.anchor = result.get("anchor", [canvas.x * 0.5, canvas.y])
	result.bubble_anchor = result.get("bubble_anchor", [0, canvas.y * 0.2])
	result.static_hit = result.get("static_hit", {"rect": [0, 0, canvas.x, canvas.y]})
	return result


static func vector(pair: Array) -> Vector2:
	return Vector2(float(pair[0]), float(pair[1]))


static func polygon(shape: Dictionary) -> PackedVector2Array:
	if shape.has("polygon"):
		var points := PackedVector2Array()
		for point: Array in shape.polygon:
			points.append(vector(point))
		return points
	var r: Array = shape.rect
	return PackedVector2Array([Vector2(r[0], r[1]), Vector2(r[0] + r[2], r[1]),
		Vector2(r[0] + r[2], r[1] + r[3]), Vector2(r[0], r[1] + r[3])])


static func validate(data: Dictionary) -> Dictionary:
	var raw: Variant = data.get("presentation", {})
	if not raw is Dictionary:
		return error("/presentation", "Expected an object.")
	for key: String in raw:
		if key not in ["canvas", "window_size", "base_scale", "anchor", "bubble_anchor", "static_hit"]:
			return error("/presentation/" + pointer(key), "Unknown presentation field.")
	if not pair(raw.get("canvas", [256, 256]), Vector2(16, 16), Vector2(2048, 2048), true):
		return error("/presentation/canvas", "Canvas must contain two integers in 16..2048.")
	if not pair(raw.get("window_size", [760, 420]), Vector2(480, 420), Vector2(1200, 900), true):
		return error("/presentation/window_size", "Window size must be integers in 480..1200 by 420..900.")
	var value := defaults(raw)
	var canvas := vector(value.canvas)
	if not number(value.base_scale) or value.base_scale < 0.1 or value.base_scale > 4.0:
		return error("/presentation/base_scale", "Scale must be finite in 0.1..4.")
	var displayed: Vector2 = canvas * float(value.base_scale)
	var available := vector(value.window_size) - Vector2(16, 16)
	if displayed.x < 16 or displayed.y < 16 or displayed.x > available.x or displayed.y > available.y:
		return error("/presentation", "Scaled canvas must be at least 16 pixels and fit the window with an 8-pixel margin.")
	for key: String in ["anchor", "bubble_anchor"]:
		if not pair(value[key], Vector2.ZERO, canvas):
			return error("/presentation/" + key, "Anchor must be a finite canvas coordinate.")
	var shape: Variant = value.static_hit
	if not shape is Dictionary or shape.size() != 1:
		return error("/presentation/static_hit", "Provide exactly one rect or polygon.")
	if shape.has("rect"):
		var rect: Variant = shape.rect
		if not rect is Array or rect.size() != 4:
			return error("/presentation/static_hit/rect", "Expected [x,y,width,height].")
		for n in rect:
			if not number(n):
				return error("/presentation/static_hit/rect", "Rect coordinates must be finite numbers.")
		if rect[0] < 0 or rect[1] < 0 or rect[2] < 1 or rect[3] < 1 or rect[0] + rect[2] > canvas.x or rect[1] + rect[3] > canvas.y:
			return error("/presentation/static_hit/rect", "Nonempty rect must lie within the canvas.")
	elif not shape.has("polygon") or not valid_polygon(shape.polygon, canvas):
		return error("/presentation/static_hit", "Expected a strictly convex canvas polygon with 3..32 vertices.")
	var hits: Variant = data.get("hit_shapes", {})
	if not hits is Dictionary:
		return error("/hit_shapes", "Hit shapes must be inline data, not a path.")
	var total_frames := 0
	for id: String in hits:
		var path := "/hit_shapes/" + pointer(id)
		if not data.actions.has(id) or data.actions[id].type != "packed_alpha_ogv":
			return error(path, "Frame data must reference a local OGV action.")
		var track: Variant = hits[id]
		if not track is Dictionary or track.size() != 2 or not track.has("fps") or not track.has("frames"):
			return error(path, "A track requires exactly fps and frames.")
		if not number(track.fps) or track.fps < 1 or track.fps > 60:
			return error(path + "/fps", "Sampling fps must be finite in 1..60.")
		if not track.frames is Array or track.frames.is_empty() or track.frames.size() > 600:
			return error(path + "/frames", "Expected 1..600 polygons.")
		total_frames += track.frames.size()
		if total_frames > 1200:
			return error("/hit_shapes", "At most 1200 frames across all tracks.")
		for i in range(track.frames.size()):
			if not valid_polygon(track.frames[i], canvas):
				return error(path + "/frames/" + str(i), "Expected a strictly convex canvas polygon with 3..32 vertices.")
	return {}


static func valid_polygon(raw: Variant, canvas: Vector2) -> bool:
	if not raw is Array or raw.size() < 3 or raw.size() > 32:
		return false
	for p in raw:
		if not pair(p, Vector2.ZERO, canvas):
			return false
	# All other vertices must lie strictly on the same side of every edge.
	# Rejects crossings, duplicates, collinear edges and concave polygons.
	var winding := 0.0
	for i in range(raw.size()):
		var a := vector(raw[i])
		var b := vector(raw[(i + 1) % raw.size()])
		for j in range(raw.size()):
			if j == i or j == (i + 1) % raw.size():
				continue
			var cross := (b - a).cross(vector(raw[j]) - a)
			if absf(cross) < 0.01:
				return false
			if winding == 0.0:
				winding = signf(cross)
			elif signf(cross) != winding:
				return false
	return true


static func number(value: Variant) -> bool:
	return (value is int or value is float) and is_finite(float(value))


static func pair(value: Variant, minimum: Vector2, maximum: Vector2, integral: bool = false) -> bool:
	if not value is Array or value.size() != 2:
		return false
	for i in range(2):
		if not number(value[i]) or value[i] < minimum[i] or value[i] > maximum[i]:
			return false
		if integral and floor(float(value[i])) != float(value[i]):
			return false
	return true


static func pointer(value: String) -> String:
	return value.replace("~", "~0").replace("/", "~1")


static func error(path: String, message: String) -> Dictionary:
	return {"code": "invalid_presentation", "path": path, "message": message}
