extends SceneTree
## Safe routes (#318, DESIGN.md §5.7.11): a caravan on its trade route and a lord or vassal riding to rest check the route
## once on the threat map and go round the worst place through one waypoint. First on synthetic data (straight-line
## routes, a hand-built threat map, made-up factions), then in the live world: party_roster.path_to bends a caravan's
## route round a band, keeps a strong lord's route, and the bent route survives a save.
const SafeRoute = preload("res://core/campaign/world/safe_route.gd")
const ThreatMap = preload("res://core/campaign/world/threat_map.gd")
const Config = preload("res://core/campaign/config.gd")
const ContentLoader = preload("res://adapters/content/catalog_loader.gd")
const WorldState = preload("res://core/campaign/world/world_state.gd")
const WorldCheckpoint = preload("res://core/campaign/world/world_checkpoint.gd")
const EuropeData = preload("res://core/campaign/data/europe_data.gd")

## Straight lines over land everywhere: the route to a point is the point itself; counts the searches.
class Lines extends RefCounted:
	var searches := 0
	var sea := Rect2()  # no land here
	func find_path(_sx: float, _sy: float, tx: float, ty: float):
		searches += 1
		return [Vector2(tx, ty)]
	func terr_at(x: float, y: float) -> int:
		return 0 if sea.has_point(Vector2(x, y)) else 1
	func passable_type(t: int) -> bool:
		return t >= 1 and t <= 3

var tm: ThreatMap = null
var lines := Lines.new()

func _initialize() -> void:
	_check_synthetic()
	_check_world()
	print("World safe route tests passed")
	quit(0)

func _route() -> SafeRoute:
	var enemies := func(f: String) -> Array:
		return tm.enemies_of(f, func(a, b): return a != b and (a == "bandit" or b == "bandit" or a == "undead" or b == "undead" or (a + b) in ["bluered", "redblue"]))
	return SafeRoute.new(lines, func(): return tm, enemies, func(p): return float(p.n))

func _map(sources: Array) -> void:
	tm = ThreatMap.new()
	tm.rebuild(sources)

static func _party(kind: String, fac: String, x: float, y: float, n: int, extra := {}) -> Dictionary:
	var p := {"id": 1, "kind": kind, "fac": fac, "x": x, "y": y, "n": n, "state": "travel", "goal": "", "path": [], "pi": 0}
	p.merge(extra, true)
	return p

## The farthest any point of the route lies off the straight line from the start to the end.
static func _land(s: RefCounted, at: Vector2) -> bool:
	return s.map.paths.passable_type(s.map.paths.terr_at(at.x, at.y))

static func _off(start: Vector2, route: Array) -> float:
	var end: Vector2 = route[route.size() - 1]
	var dir := (end - start).normalized()
	var most := 0.0
	for q in route:
		var v: Vector2 = q - start
		most = maxf(most, absf(v.x * dir.y - v.y * dir.x))
	return most

func _check_synthetic() -> void:
	var r := _route()
	# who checks: a travelling caravan, a lord or vassal riding to rest; not a hunt, not a march with the host, not a patrol
	assert(SafeRoute.wants(_party("caravan", "blue", 0, 0, 5)), "a caravan on its way checks its route")
	assert(SafeRoute.wants(_party("lord", "blue", 0, 0, 5, {"goal": "rest"})), "a lord riding to rest checks")
	assert(SafeRoute.wants(_party("vassal", "blue", 0, 0, 5, {"goal": "rest"})), "a vassal riding to rest checks")
	assert(not SafeRoute.wants(_party("lord", "blue", 0, 0, 5, {"goal": "rest", "army": true})), "the host follows its marshal")
	assert(not SafeRoute.wants(_party("lord", "blue", 0, 0, 5, {"goal": "patrol", "state": "roam"})), "a patrol goes where it goes")
	assert(not SafeRoute.wants(_party("lord", "blue", 0, 0, 5, {"goal": "hunt", "state": "hunt"})), "a hunt goes for its prey")
	assert(not SafeRoute.wants(_party("caravan", "blue", 0, 0, 5, {"state": "flee"})), "a flight has its own safe target")
	assert(not SafeRoute.wants(_party("bandit", "bandit", 0, 0, 5)), "bandits do not go round")
	# a band right on the way of a caravan: the route goes round it, through one waypoint, safe and not much longer
	_map([{"fac": "bandit", "x": 1500.0, "y": 1000.0, "strength": 40.0}])
	var car := _party("caravan", "blue", 1000.0, 1000.0, 5)
	var direct := [Vector2(2000.0, 1000.0)]
	var before := lines.searches
	var round: Array = r.safer(car, direct, 2000.0, 1000.0)
	assert(round.size() == 2, "one waypoint: %s" % [round])
	assert(round[1] == Vector2(2000.0, 1000.0), "the route still ends at the destination")
	assert(absf(round[0].y - 1000.0) >= Config.ROUTE_AVOID_OFFSETS[0] - 0.01, "the waypoint is off to the side: %s" % [round[0]])
	assert(lines.searches - before == 2, "a detour costs two searches")
	assert(tm.threat(round[0].x, round[0].y, ["bandit"]) < 5.0, "the waypoint is safe")
	assert(r.checked == 1 and r.dangerous == 1 and r.detours == 1 and int(r.by_kind.caravan) == 1, "counted: %d %d %d" % [r.checked, r.dangerous, r.detours])
	# the band off to one side: the waypoint is on the other side
	_map([{"fac": "bandit", "x": 1500.0, "y": 1100.0, "strength": 40.0}])
	round = r.safer(car, direct, 2000.0, 1000.0)
	assert(round.size() == 2 and round[0].y < 1000.0, "away from the band: %s" % [round])
	# the same band far off the way, and a weak one on it: no detour, no search
	_map([{"fac": "bandit", "x": 1500.0, "y": 1400.0, "strength": 40.0}, {"fac": "bandit", "x": 1500.0, "y": 1000.0, "strength": 2.0}])
	before = lines.searches
	assert(r.safer(car, direct, 2000.0, 1000.0) == direct, "nothing to fear on the way: the direct route")
	assert(lines.searches == before, "a safe route costs no search")
	# a strong party does not fear the band: a lord riding to rest keeps the direct route
	_map([{"fac": "bandit", "x": 1500.0, "y": 1000.0, "strength": 40.0}])
	var lord := _party("lord", "blue", 1000.0, 1000.0, 60, {"goal": "rest"})
	assert(r.safer(lord, direct, 2000.0, 1000.0) == direct, "a lord stronger than the band rides straight")
	var weak := _party("vassal", "blue", 1000.0, 1000.0, 20, {"goal": "rest"})
	assert(r.safer(weak, direct, 2000.0, 1000.0).size() == 2, "a weak vassal goes round the band")
	# a caravan fears only the outlaws: an army of a state at war on the way is no danger to it, but to a lord riding to rest
	_map([{"fac": "red", "x": 1500.0, "y": 1000.0, "strength": 400.0}])
	assert(r.safer(car, direct, 2000.0, 1000.0) == direct, "states at war leave caravans alone")
	assert(r.safer(weak, direct, 2000.0, 1000.0).size() == 2, "a weak vassal goes round the enemy army")
	# a band close to the start: no way round is safe, but one at most half as dangerous as riding through it is taken
	_map([{"fac": "bandit", "x": 1250.0, "y": 1000.0, "strength": 40.0}])
	round = r.safer(car, direct, 2000.0, 1000.0)
	assert(round.size() == 2, "the caravan at the edge of the band rides round its middle: %s" % [round])
	var through := float(SafeRoute._worst(tm, ["bandit"], Vector2(1000.0, 1000.0), direct).threat)
	var past := float(SafeRoute._worst(tm, ["bandit"], Vector2(1000.0, 1000.0), round).threat)
	assert(past >= 5.0 and past <= through * Config.ROUTE_AVOID_BETTER, "not safe, but half as dangerous: %f of %f" % [past, through])
	# a band at the destination: the end is not sampled, and no way round reaches the destination safely
	_map([{"fac": "bandit", "x": 2050.0, "y": 1000.0, "strength": 40.0}])
	var into := [Vector2(2050.0, 1000.0)]
	var dangerous := r.dangerous
	assert(r.safer(car, into, 2050.0, 1000.0) == into, "the destination itself cannot be avoided")
	assert(r.dangerous == dangerous + 1, "the edge of the band on the way still counts as danger")
	# a band at the start (the caravan leaves a town it stands by): within ROUTE_AVOID_ENDS nothing is sampled
	_map([{"fac": "bandit", "x": 1000.0, "y": 1000.0, "strength": 4.0}])
	dangerous = r.dangerous
	assert(r.safer(car, direct, 2000.0, 1000.0) == direct and r.dangerous == dangerous, "what stands at the start is left to the flight")
	# no safe waypoint (bands everywhere) or only sea to the sides: the direct route
	var wall: Array = []
	for y in range(200, 2000, 100):
		wall.append({"fac": "bandit", "x": 1500.0, "y": float(y), "strength": 40.0})
	_map(wall)
	assert(r.safer(car, direct, 2000.0, 1000.0) == direct, "no way round: the direct route")
	_map([{"fac": "bandit", "x": 1500.0, "y": 1000.0, "strength": 40.0}])
	lines.sea = Rect2(1000.0, 0.0, 1000.0, 3400.0)
	var trips := lines.searches
	assert(r.safer(car, direct, 2000.0, 1000.0) == direct, "no land to the sides: the direct route")
	assert(lines.searches == trips, "no waypoint, no search")
	lines.sea = Rect2()
	# a detour much longer than the way itself is not taken: a short hop past a big band
	_map([{"fac": "bandit", "x": 1200.0, "y": 1000.0, "strength": 200.0}])
	var hop := [Vector2(1300.0, 1000.0)]
	assert(r.safer(car, hop, 1300.0, 1000.0) == hop, "a short route keeps its way rather than double its length")
	assert(int(r.kept.get("destination", 0)) >= 1 and int(r.kept.get("no_waypoint", 0)) >= 1, "why routes were kept: %s" % [r.kept])
	# no threat map yet: the direct route
	tm = null
	assert(r.safer(car, direct, 2000.0, 1000.0) == direct, "no threat map: the direct route")

func _check_world() -> void:
	var data := EuropeData.new()
	assert(ContentLoader.populate(data))
	var s: RefCounted = WorldState.create(5, data, "emp", ContentLoader.registry())
	s.player.away = true
	assert(s.roster.route != null, "the world lays safe routes")
	var fa := "emp"
	var town: Dictionary = {}
	for st in s.map.settles:
		if st.kind == "town" and st.fac == fa:
			town = st
			break
	var troop: String = s.roster.gen_troops(fa, 1, 0.5)[0].type
	var route: RefCounted = s.roster.route
	# a caravan rides 1000 across land with a band half-way. Rivers and coasts leave room to go round only in some places:
	# the first such place on a coarse grid
	var c := Vector2.ZERO
	var car: Dictionary = {}
	for gx in range(900, 4400, 300):
		for gy in range(700, 2800, 300):
			var at := Vector2(gx, gy)
			if not (_land(s, at) and _land(s, at - Vector2(500.0, 0.0)) and _land(s, at + Vector2(500.0, 0.0))):
				continue
			s.roster.parties.clear()
			car = s.roster.make_party("caravan", fa, "Тест караван", at.x - 500.0, at.y, [{"type": troop, "n": 4}],
				{"home": town.id, "sid": town.id, "state": "travel"})
			s.roster.make_party("bandit", "bandit", "Тест шайка", at.x, at.y, [{"type": troop, "n": 40}])
			s._threat_step += 1  # a new step: the threat map is built with the band on it
			if not s.roster.path_to(car, at.x + 500.0, at.y):
				continue  # another land mass
			if route.detours == 1:
				c = at
				break
		if c != Vector2.ZERO:
			break
	assert(c != Vector2.ZERO, "somewhere on the map the route goes round the band: %d of %d" % [route.detours, route.dangerous])
	assert(_off(Vector2(car.x, car.y), car.path) >= 200.0, "it bends away from the band: %f" % _off(Vector2(car.x, car.y), car.path))
	var end: Vector2 = car.path[car.path.size() - 1]
	assert(end.distance_to(Vector2(c.x + 500.0, c.y)) < 1.0, "and still ends where it was going")
	# a strong lord riding to rest past the same band rides straight; on a hunt nobody checks
	var lord: Dictionary = s.roster.make_party("lord", fa, "Тест лорд", c.x - 500.0, c.y + 40.0, [{"type": troop, "n": 200}],
		{"goal": "rest", "state": "travel"})
	var dangerous: int = route.dangerous
	s.roster.path_to(lord, c.x + 500.0, c.y + 40.0)
	assert(route.dangerous == dangerous and route.detours == 1, "the band is no danger to the lord")
	lord.goal = "hunt"
	lord.state = "hunt"
	var checked: int = route.checked
	s.roster.path_to(lord, c.x + 500.0, c.y + 40.0)
	assert(route.checked == checked, "a hunt is not checked")
	# the bent route is only points of the saved path: it survives a save, and the restored world lays safe routes too
	var saved := WorldCheckpoint.capture(s)
	assert(WorldCheckpoint.valid(saved), "the world saves")
	var back: RefCounted = WorldCheckpoint.restore(saved, data, ContentLoader.registry())
	assert(back != null and back.roster.route != null, "the restored world lays safe routes")
	var again: Dictionary = back.roster.party_by_id(car.id)
	assert(not again.is_empty() and again.path.size() == car.path.size(), "the caravan keeps its bent route")
	for i in car.path.size():
		assert(Vector2(again.path[i]).distance_to(car.path[i]) < 0.01, "point %d of the route" % i)
	back.dispose()
	s.dispose()
	assert(s.roster == null, "disposed")
