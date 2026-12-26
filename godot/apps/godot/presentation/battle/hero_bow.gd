extends RefCounted
## The hero's drawn bow (#114): the string's tension as an arc in front of him, and where the arrow goes as a ring the size of
## its spread. The ring runs out to the cursor while the bow is drawn; at the full draw both turn gold and a ring flares.
const BASE_RADIUS := 34.0
const MOUNT_RADIUS := 8.0
const OFFSET := Vector2(0, -14)
const Demo = preload("res://apps/godot/presentation/battle/demo_config.gd")
const NOCKED_TIP := 31.0  # The arrow on the string: its tip before the draw and how far the draw pulls it back.
const PULL := 11.0
const HALF_ARC := 0.62
const WIDTH := 3.0
const FLARE_SECONDS := 0.35
const FLARE_GROWTH := 14.0
const DRAWING := Color(1.0, 0.98, 0.9)
const READY := Color(1.0, 0.8, 0.32)

static func pose(bow: Dictionary) -> Dictionary:
	if bow.is_empty(): return {}
	var ready: bool = bow.tension >= 1.0
	var direction := Vector2.from_angle(bow.facing)
	var center := Vector2(bow.position) + OFFSET
	return {"center": center, "radius": BASE_RADIUS + (MOUNT_RADIUS if bow.mounted else 0.0),
		"direction": direction, "half_arc": HALF_ARC * float(bow.tension), "color": READY if ready else DRAWING,
		"target": Vector2(bow.position) + direction * float(bow.distance), "spread": float(bow.spread),
		"tip": center + direction * (NOCKED_TIP + (MOUNT_RADIUS if bow.mounted else 0.0) - PULL * float(bow.tension)),
		"flare": clampf(1.0 - float(bow.held) / FLARE_SECONDS, 0.0, 1.0) if ready else 0.0}

static func draw(canvas: CanvasItem, bow: Dictionary) -> void:
	var p := pose(bow)
	if p.is_empty(): return
	var angle: float = p.direction.angle()
	var color: Color = p.color
	canvas.draw_arc(p.center, p.radius, angle - HALF_ARC, angle + HALF_ARC, 20, Color(color, 0.22), WIDTH, true)
	if p.half_arc > 0.01:
		canvas.draw_arc(p.center, p.radius, angle - p.half_arc, angle + p.half_arc, 20, Color(color, 0.85), WIDTH, true)
	var nock: Vector2 = p.tip - p.direction * Demo.ARROW_LENGTH
	canvas.draw_line(nock, p.tip, Demo.PROJECTILE_COLOR, Demo.ARROW_WIDTH, true)
	canvas.draw_line(nock, nock + p.direction * (Demo.FLETCHING_END - Demo.FLETCHING_START), Demo.PROJECTILE_FLETCHING_COLOR, Demo.FLETCHING_WIDTH, true)
	if p.flare > 0.0:
		canvas.draw_arc(p.center, p.radius + FLARE_GROWTH * (1.0 - p.flare), angle - HALF_ARC, angle + HALF_ARC, 20, Color(READY, 0.8 * p.flare), WIDTH, true)
	canvas.draw_arc(p.target, p.spread, 0.0, TAU, 32, Color(0, 0, 0, 0.35), WIDTH + 1.0, true)
	canvas.draw_arc(p.target, p.spread, 0.0, TAU, 32, Color(color, 0.8), WIDTH * 0.6, true)
	canvas.draw_circle(p.target, 2.0, Color(color, 0.9), true, -1, true)
