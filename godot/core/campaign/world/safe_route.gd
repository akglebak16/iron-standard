extends RefCounted
## Safe routes (#318, docs/modules/ai/DESIGN.md §5.7.11): a caravan on its trade route and a lord or vassal riding to rest
## check the route once, when it is laid (party_roster.path_to), on the threat map of the step. Where the enemies the party
## fears are felt on the way at ROUTE_AVOID_DANGER times its own strength or more, the route goes round the worst place
## through one waypoint to its side, if that route is safe (or at most ROUTE_AVOID_BETTER as dangerous: a party at the edge
## of the danger cannot leave it safely, but need not ride through its middle) and at most ROUTE_AVOID_LONGER times as long;
## else the party keeps the direct route. Fights are on the threat map too: every party in a fight is stamped where it stands.
## Cost: samples of one route on the threat map; only for a dangerous route, samples of the straight lines through up to six
## waypoints, and for at most ROUTE_AVOID_TRIES of them that are safe on straight lines two searches of the pathfinder each. No pass over the world, all inside the world step (ADR-024). Spends no RNG and saves
## nothing: the waypoint is only a point of the saved path. A caravan fears the outlaws (bandits and the dead): states at war
## do not attack caravans (party_rules.hostile).
const Config = preload("res://core/campaign/config.gd")

var paths: RefCounted               # Pathfinder: find_path, terr_at, passable_type
var threat_map: Callable            # () -> ThreatMap of the step, or null
var enemies: Callable               # (faction) -> factions hostile to it on the threat map
var strength: Callable              # (party) -> float
var width := 5200.0
var height := 3400.0
# What the campaign simulator reads; derived, never saved.
var checked := 0    # routes checked on the threat map
var dangerous := 0  # of them dangerous
var detours := 0    # of them laid round through a waypoint
var by_kind := {}   # party kind -> detours
var kept := {}      # why a dangerous route was kept: destination, no_waypoint, longer, unsafe

func _init(pathfinder: RefCounted, threat: Callable, hostile_factions: Callable, strength_of: Callable) -> void:
	paths = pathfinder
	threat_map = threat
	enemies = hostile_factions
	strength = strength_of

## Whether the route of `p` is checked: a caravan travelling to its destination, a lord or vassal riding to rest (not in a
## faction campaign: the marshal leads the host). Hunts, flights, help and patrols go where they go on purpose.
static func wants(p: Dictionary) -> bool:
	if p.get("state") != "travel" or p.get("army", false):
		return false
	if p.kind == "caravan":
		return true
	return (p.kind == "lord" or p.kind == "vassal") and p.get("goal", "") == "rest"

## The route of `p` to (x, y), as Pathfinder.find_path returns it (points after the start, or null when there is no way).
func find(p: Dictionary, x: float, y: float):
	var found = paths.find_path(p.x, p.y, x, y)
	if found == null or not wants(p):
		return found
	return safer(p, found, x, y)

## `found` or a route to (x, y) round the worst place on it (see the top of the file).
func safer(p: Dictionary, found: Array, x: float, y: float) -> Array:
	var m: RefCounted = threat_map.call() if threat_map.is_valid() else null
	if m == null:
		return found
	var foes := _foes(p)
	if foes.is_empty():
		return found
	checked += 1
	var start := Vector2(p.x, p.y)
	var limit := maxf(0.001, float(strength.call(p))) * Config.ROUTE_AVOID_DANGER
	var worst := _worst(m, foes, start, found)
	if float(worst.threat) < limit:
		return found
	dangerous += 1
	if m.threat(x, y, foes) >= limit:
		_keep("destination")
		return found  # the danger stands at the destination: no way round leads there
	var direct := _length(start, found)
	# good enough: safe, or at most ROUTE_AVOID_BETTER as dangerous as the direct route (a party already at the edge of the
	# danger cannot leave it safely, but it can stop riding through its middle)
	var enough := maxf(limit, float(worst.threat) * Config.ROUTE_AVOID_BETTER)
	var ways := _waypoints(m, foes, start, Vector2(x, y), worst, enough)
	var why := "no_waypoint"
	for w in ways:
		var a = paths.find_path(start.x, start.y, w.x, w.y)
		if a == null:
			continue
		var b = paths.find_path(w.x, w.y, x, y)
		if b == null:
			continue
		var route: Array = a + b
		if _length(start, route) > direct * Config.ROUTE_AVOID_LONGER:
			why = "longer"
			continue
		if float(_worst(m, foes, start, route).threat) >= enough:
			why = "unsafe"
			continue
		detours += 1
		by_kind[p.kind] = int(by_kind.get(p.kind, 0)) + 1
		return route
	_keep(why)
	return found

func _keep(why: String) -> void:
	kept[why] = int(kept.get(why, 0)) + 1

## Factions the party fears on the threat map: a caravan only the outlaws.
func _foes(p: Dictionary) -> Array:
	var all: Array = enemies.call(String(p.fac)) if enemies.is_valid() else []
	if p.kind != "caravan":
		return all
	return all.filter(func(f): return f == Config.BANDIT_FACTION or f == Config.UNDEAD_FACTION)

## The worst place on a route: {threat, at, dir} of the sample with the most enemy strength, every ROUTE_AVOID_STEP along
## the route, not closer than ROUTE_AVOID_ENDS to its start and its end. threat 0 when the route is too short to sample.
static func _worst(m: RefCounted, foes: Array, start: Vector2, route: Array) -> Dictionary:
	var out := {"threat": 0.0, "at": start, "dir": Vector2.RIGHT}
	var total := _length(start, route)
	var mark := Config.ROUTE_AVOID_ENDS
	var walked := 0.0
	var at := start
	for to in route:
		var seg := at.distance_to(to)
		while seg > 0.0 and mark <= walked + seg and mark <= total - Config.ROUTE_AVOID_ENDS:
			var q := at.lerp(to, (mark - walked) / seg)
			var t: float = m.threat(q.x, q.y, foes)
			if t > float(out.threat):
				out = {"threat": t, "at": q, "dir": (to - at) / seg}
			mark += Config.ROUTE_AVOID_STEP
		walked += seg
		at = to
	return out

static func _length(start: Vector2, route: Array) -> float:
	var d := 0.0
	var at := start
	for to in route:
		d += at.distance_to(to)
		at = to
	return d

## Waypoints to either side of the worst place, ROUTE_AVOID_OFFSETS away across the route: on passable land inside the map
## margins, and safe on the straight lines from the start through the waypoint to the end (samples on the threat map, no
## search). The nearest first, of two at one offset the safer side first. At most ROUTE_AVOID_TRIES.
func _waypoints(m: RefCounted, foes: Array, start: Vector2, end: Vector2, worst: Dictionary, limit: float) -> Array:
	var side := Vector2(-worst.dir.y, worst.dir.x)
	var out: Array = []
	for d in Config.ROUTE_AVOID_OFFSETS:
		var pair: Array = []
		for s in [1.0, -1.0]:
			var w: Vector2 = worst.at + side * s * float(d)
			if w.x < Config.GOAL_MAP_MARGIN or w.y < Config.GOAL_MAP_MARGIN or w.x > width - Config.GOAL_MAP_MARGIN or w.y > height - Config.GOAL_MAP_MARGIN:
				continue
			if not paths.passable_type(paths.terr_at(w.x, w.y)):
				continue
			var t: float = maxf(m.threat(w.x, w.y, foes), float(_worst(m, foes, start, [w, end]).threat))
			if t < limit:
				pair.append({"x": w.x, "y": w.y, "t": t, "s": s})
		pair.sort_custom(func(a, b): return a.t < b.t or (a.t == b.t and a.s > b.s))
		out.append_array(pair)
		if out.size() >= Config.ROUTE_AVOID_TRIES:
			break
	return out.slice(0, Config.ROUTE_AVOID_TRIES)
