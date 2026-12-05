extends SceneTree
## Joint hunts (#316, DESIGN.md §5.7.10): a hunt counts the strength of its pack — the parties already hunting the target on
## the same side — instead of every own party nearby; a lord or vassal that sees an enemy too strong for it alone gathers the
## own parties in sight (goal "gather"), those who see the gathering answer it (goal "rally"), and all strike at once. The
## evaluator on synthetic data (made-up faction IDs), then the live world: no instant rally any more, a gathering answered
## and struck together, a save in the middle of it, and a gathering nobody answers given up.
const Goals = preload("res://core/campaign/world/party_goals.gd")
const Config = preload("res://core/campaign/config.gd")
const ContentLoader = preload("res://adapters/content/catalog_loader.gd")
const WorldState = preload("res://core/campaign/world/world_state.gd")
const WorldCheckpoint = preload("res://core/campaign/world/world_checkpoint.gd")
const EuropeData = preload("res://core/campaign/data/europe_data.gd")
const Rules = preload("res://core/campaign/world/party_rules.gd")

var parties: Array = []
var settles: Array = []
var hunters := {}  # target id -> parties hunting it (the chasers of a step)
var rallies := {}  # gatherer id -> parties riding to it
var musters: Array = []
var wars := {"blue|red": true, "green|red": true}
var next_id := 1

func _initialize() -> void:
	_check_pack()
	_check_gather()
	_check_rally()
	_check_world()
	print("World hunt tests passed")
	quit(0)

# ---------- synthetic ----------

func _goals() -> Goals:
	var g := Goals.new()
	g.parties = parties
	g.settles = settles
	g.strength = func(p): return float(p.troops.reduce(func(a, t): return a + int(t.n), 0))
	g.speed = func(p): return float(p.get("spd", 20.0))
	g.hostile = func(a, b):
		if a.fac == b.fac:
			return false
		if a.fac == "bandit" or b.fac == "bandit":
			return true
		return wars.has(_key(a.fac, b.fac))
	g.at_war = func(a, b): return wars.has(_key(a, b))
	g.chasers = func(id): return hunters.get(id, [])
	g.answers = func(id): return rallies.get(id, [])
	g.musters = func(): return musters
	return g

static func _key(a: String, b: String) -> String:
	return a + "|" + b if a < b else b + "|" + a

func _reset() -> void:
	parties.clear()
	settles.clear()
	hunters.clear()
	rallies.clear()
	musters.clear()
	next_id = 1

func _party(kind: String, fac: String, x: float, y: float, n: int, extra := {}) -> Dictionary:
	var p := {"id": next_id, "kind": kind, "fac": fac, "name": kind, "x": x, "y": y, "troops": [{"type": "t", "n": n}],
		"hide": false, "path": [], "pi": 0, "state": "idle", "wait": 0.0, "goal": "", "gid": null, "ga": 0.0, "gs": 0.0}
	p.merge(extra, true)
	next_id += 1
	parties.append(p)
	return p

static func _of(cands: Array, goal: String, gid: Variant = "any") -> Dictionary:
	for c in cands:
		if c.goal == goal and (gid is String or c.gid == gid):
			return c
	return {}

## The pack: only the parties that hunt the same target on the same side add to a hunt; the strength of own parties nearby
## (allies) still keeps a party from fleeing, but no longer makes a strong enemy prey.
func _check_pack() -> void:
	_reset()
	var g := _goals()
	var lord := _party("lord", "red", 1000.0, 1000.0, 200)
	var foe := _party("lord", "blue", 1150.0, 1000.0, 200)
	assert(_of(g.candidates(lord), "hunt", foe.id).is_empty(), "an enemy as strong as the lord is no prey for it alone")
	g.allies = func(_p): return 1000.0
	assert(_of(g.candidates(lord), "hunt", foe.id).is_empty(), "own parties nearby that do not hunt it make no pack")
	# a pack: an own vassal already hunting the enemy next to it
	var mate := _party("vassal", "red", 1200.0, 1050.0, 150, {"state": "hunt", "tid": foe.id, "goal": "hunt", "gid": foe.id})
	hunters[foe.id] = [mate]
	g.rebuild_claims()
	var joint := _of(g.candidates(lord), "hunt", foe.id)
	assert(not joint.is_empty(), "with the pack the enemy is prey: %s" % [g.candidates(lord)])
	# a pack the lord is needed in is no crowd: the score does not drop for the claim of the hunting vassal
	var weak := _party("bandit", "bandit", 950.0, 950.0, 20)
	var alone := float(_of(g.candidates(lord), "hunt", weak.id).score)
	hunters[weak.id] = [_party("vassal", "red", 960.0, 960.0, 80, {"state": "hunt", "tid": weak.id, "goal": "hunt", "gid": weak.id})]
	g.rebuild_claims()
	assert(float(_of(g.candidates(lord), "hunt", weak.id).score) < alone, "a target the lord takes alone is less worth when another already hunts it")
	assert(float(_of(g.candidates(lord), "hunt", foe.id).score) >= float(joint.score) * 0.999, "a pack it is needed in does not push it away")
	# a hunter of another faction, hostile to the lord, is no pack of it
	hunters[foe.id] = [_party("bandit", "bandit", 1200.0, 950.0, 150, {"state": "hunt", "tid": foe.id})]
	assert(_of(g.candidates(lord), "hunt", foe.id).is_empty(), "a hunter hostile to the lord is not on its side")
	# the enemy of my enemy: a lord of a state at war with the target and at peace with the lord counts
	hunters[foe.id] = [_party("lord", "green", 1200.0, 950.0, 150, {"state": "hunt", "tid": foe.id})]
	wars.erase("green|red")
	wars["blue|green"] = true
	assert(not _of(g.candidates(lord), "hunt", foe.id).is_empty(), "a hunter of a friendly state at war with the target is on its side")
	wars.erase("blue|green")
	wars["green|red"] = true
	# a hunter far from the target is no pack
	hunters[foe.id] = [mate]
	mate.x = foe.x + Config.GOAL_PACK_RANGE + 50.0
	assert(_of(g.candidates(lord), "hunt", foe.id).is_empty(), "a hunter far from the target is not part of the pack")
	# the allies still count for flight: a stronger enemy close by
	_reset()
	g = _goals()
	lord = _party("lord", "red", 1000.0, 1000.0, 200)
	_party("lord", "blue", 1100.0, 1000.0, 300)
	assert(not _of(g.candidates(lord), "flee").is_empty(), "a lord alone flees from a much stronger enemy")
	g.allies = func(_p): return 200.0
	assert(_of(g.candidates(lord), "flee").is_empty(), "with own parties at hand it stands")

## The gatherer: an enemy too strong alone, own lords and vassals in sight that can come in time.
func _check_gather() -> void:
	_reset()
	var g := _goals()
	var lord := _party("lord", "red", 1000.0, 1000.0, 200)
	var foe := _party("lord", "blue", 1150.0, 1000.0, 220)
	assert(_of(g.candidates(lord), "gather").is_empty(), "no gathering without own parties in sight")
	var ride := Config.GOAL_GATHER_HOURS * Config.GOAL_ASSIST_IN_TIME.x * 20.0
	var mate := _party("vassal", "red", 1000.0 - ride + 10.0, 1000.0, 150)
	var c := _of(g.candidates(lord), "gather", foe.id)
	assert(not c.is_empty() and c.x == lord.x and c.y == lord.y, "a lord gathers own parties at its place against a strong enemy: %s" % [g.candidates(lord)])
	assert(_of(g.candidates(lord), "hunt", foe.id).is_empty(), "it does not hunt that enemy alone")
	mate.x = 1000.0 - ride - 30.0
	assert(_of(g.candidates(lord), "gather").is_empty(), "a mate that cannot come while the gathering lasts is no help")
	mate.x = 1000.0 - 60.0
	mate.goal = "escort"
	mate.gid = 99
	mate.wait = 1.0
	assert(_of(g.candidates(lord), "gather").is_empty(), "a mate escorting a caravan does not leave it for a hunt")
	mate.goal = ""
	mate.gid = null
	mate.wait = 0.0
	foe.troops[0].n = 1000
	assert(_of(g.candidates(lord), "gather").is_empty(), "an enemy too strong even together is not gathered for")
	foe.troops[0].n = 220
	assert(_of(g.candidates(lord, {"army": true}), "gather").is_empty(), "a party in a faction campaign follows its marshal")
	var band := _party("bandit", "bandit", 1050.0, 1300.0, 160)
	_party("bandit", "bandit", 1100.0, 1300.0, 100)
	assert(_of(g.candidates(band), "gather").is_empty(), "bands do not gather (part 6, #317)")
	parties.erase(band)
	# another own party already gathers for this enemy: the lord answers that one instead
	var other := _party("lord", "red", 900.0, 1100.0, 100, {"goal": "gather", "gid": foe.id, "wait": 1.0})
	g.rebuild_claims()
	assert(_of(g.candidates(lord), "gather").is_empty(), "no second gathering for the same enemy")
	parties.erase(other)
	g.rebuild_claims()
	# its own gathering: kept while answered and not late, given up when nobody answers or it waits too long
	lord.goal = "gather"
	lord.gid = foe.id
	lord.wait = 1.0
	lord.ga = Config.GOAL_GATHER_ANSWER_HOURS + 0.5
	g.rebuild_claims()
	assert(_of(g.candidates(lord), "gather", foe.id).is_empty(), "a gathering nobody answered is given up")
	rallies[lord.id] = [mate]
	mate.goal = "rally"
	mate.gid = lord.id
	assert(not _of(g.candidates(lord), "gather", foe.id).is_empty(), "an answered gathering goes on")
	lord.ga = Config.GOAL_GATHER_HOURS + 0.5
	assert(_of(g.candidates(lord), "gather", foe.id).is_empty(), "a gathering without the strike for too long is given up")

## The answer: a gathering in reach, on a side the party takes, that it makes possible and reaches in time.
func _check_rally() -> void:
	_reset()
	var g := _goals()
	var lord := _party("lord", "red", 1000.0, 1000.0, 200, {"goal": "gather", "wait": 1.0})
	var foe := _party("lord", "blue", 1200.0, 1000.0, 220)
	lord.gid = foe.id
	var m := {"id": lord.id, "fac": "red", "x": lord.x, "y": lord.y, "party": lord, "tid": foe.id, "target": foe, "strength": 220.0,
		"pledged": 200.0, "left": Config.GOAL_GATHER_HOURS, "ratio": 0.75}
	musters.append(m)
	var vassal := _party("vassal", "red", 1000.0, 1080.0, 150)
	var c := _of(g.candidates(vassal), "rally", lord.id)
	assert(not c.is_empty() and c.x == lord.x and c.y == lord.y, "an own vassal answers the gathering: %s" % [g.candidates(vassal)])
	assert(float(c.score) > 0.5, "an answer that makes the strike possible is urgent: %f" % c.score)
	# not the gatherer itself, not a party helping someone, not one that comes too late, not a hopeless one
	assert(_of(g.candidates(lord), "rally").is_empty(), "the gatherer does not answer itself")
	vassal.goal = "rescue"
	vassal.gid = 77
	vassal.state = "roam"
	vassal.path = [Vector2(1100.0, 1100.0)]
	assert(_of(g.candidates(vassal), "rally").is_empty(), "a party answering a call does not leave it for a hunt")
	vassal.goal = ""
	vassal.gid = null
	vassal.state = "idle"
	vassal.path = []
	m.left = 0.6
	assert(_of(g.candidates(vassal), "rally").is_empty(), "a gathering it cannot reach in time is not answered")
	m.left = Config.GOAL_GATHER_HOURS
	m.strength = 1000.0
	assert(_of(g.candidates(vassal), "rally").is_empty(), "a gathering it cannot make strong enough is not answered")
	m.strength = 220.0
	# sides by the rule of the fights: an enemy of the gatherer does not answer, the enemy of my enemy does
	var enemy := _party("lord", "green", 1000.0, 1100.0, 150)
	assert(_of(g.candidates(enemy), "rally").is_empty(), "a lord at war with the gatherer does not answer it")
	wars.erase("green|red")
	wars["blue|green"] = true
	assert(not _of(g.candidates(enemy), "rally", lord.id).is_empty(), "a lord at war with the target and at peace with the gatherer answers")
	wars.erase("blue|green")
	wars["green|red"] = true
	# out of reach
	vassal.y = 1000.0 + Config.GOAL_ASSIST_RANGE + 20.0
	assert(_of(g.candidates(vassal), "rally").is_empty(), "a gathering out of reach is not seen")

# ---------- the live world ----------

func _check_world() -> void:
	var data := EuropeData.new()
	assert(ContentLoader.populate(data))
	var s: RefCounted = WorldState.create(5, data, "emp", ContentLoader.registry())
	s.player.away = true
	var spot := _lonely_spot(s)
	var fa: String = Rules.REAL_FACTIONS[0]
	var fb := _enemy_of(s, fa)
	assert(fb != fa and Rules.at_war(fa, fb, s.wars.wars), "two states at war")
	var troop: String = s.roster.gen_troops(fa, 1, 0.5)[0].type  # one troop type everywhere: same speed, plain strengths
	s.roster.parties.clear()  # nobody else around
	# no instant rally: a lord that hunts a weak band no longer sends the own parties near it after the band
	var lord: Dictionary = s.roster.make_party("lord", fa, "Тест лорд", spot.x, spot.y, [{"type": troop, "n": 200}])
	var vassal: Dictionary = s.roster.make_party("vassal", fa, "Тест вассал", spot.x - 40.0, spot.y, [{"type": troop, "n": 150}], {"lid": lord.id})
	var band: Dictionary = s.roster.make_party("bandit", "bandit", "Тест шайка", spot.x + 120.0, spot.y, [{"type": troop, "n": 20}])
	band.ai = 1000.0
	vassal.ai = 1000.0
	s.ai._fresh()
	s.ai._apply(lord, {"goal": "hunt", "gid": band.id, "x": band.x, "y": band.y, "score": 1.0}, {"army": false})
	assert(lord.state == "hunt" and vassal.state != "hunt", "a hunt no longer rallies the neighbours at once: vassal %s" % [vassal.state])
	s.roster.remove(band)
	lord.state = "idle"
	lord.tid = null
	lord.goal = ""
	lord.gid = null
	lord.path = []
	# a strong enemy: the lord gathers, the vassal answers and rides to it, and they strike together
	var foe: Dictionary = s.roster.make_party("lord", fb, "Тест враг", spot.x + 120.0, spot.y, [{"type": troop, "n": 220}])
	foe.ai = 1000.0  # stands: only the gatherers decide here
	s._threat_step += 1  # a new step for the threat map: it is built again with only these parties on it
	s.ai._fresh()
	var cands: Array = s.ai.goals.candidates(lord, s.ai._context(lord, {}))
	var gather := _of(cands, "gather", foe.id)
	assert(not gather.is_empty(), "the lord would gather for the enemy: %s" % [cands])
	assert(_of(cands, "hunt", foe.id).is_empty(), "but not hunt it alone")
	s.ai._apply(lord, gather, {"army": false})
	s.ai.goals.rebuild_claims()
	assert(lord.goal == "gather" and lord.state == "idle", "the lord waits where it is")
	lord.ai = 1000.0  # keeps its gathering: the executor alone decides the strike
	vassal.x = spot.x - 55.0  # beyond half the gathering radius: it rides in; within the ride of the gathering (foot 13/h)
	vassal.ai = 0.0
	var answered := false
	var saved_mid := false
	var struck := -1
	for i in 5 * 24:  # up to a day
		s.step(0.2)
		if i % 5 == 4:
			s.hour_tick()
		if vassal.get("goal") == "rally" and vassal.get("gid") == lord.id and not answered:
			answered = true
			if lord.goal == "gather":
				# a save in the middle of the gathering loads with the gathering
				var saved := WorldCheckpoint.capture(s)
				assert(WorldCheckpoint.valid(saved), "a world with a gathering saves")
				var back: RefCounted = WorldCheckpoint.restore(saved, data, ContentLoader.registry())
				assert(back != null, "and loads")
				var lord2: Dictionary = back.roster.party_by_id(lord.id)
				var vassal2: Dictionary = back.roster.party_by_id(vassal.id)
				assert(lord2.goal == "gather" and int(lord2.gid) == foe.id, "the gathering comes back")
				assert(vassal2.goal == "rally" and int(vassal2.gid) == lord.id, "the answer comes back")
				saved_mid = true
		if lord.state == "hunt" or vassal.state == "hunt":
			struck = i
			break
	assert(saved_mid, "the world was saved in the middle of the gathering")
	assert(answered, "the vassal answered the gathering: %s %s" % [vassal.get("goal"), vassal.get("gid")])
	assert(struck >= 0, "they struck: lord %s %s, vassal %s %s at %s" % [lord.state, lord.goal, vassal.state, vassal.goal, Vector2(vassal.x - lord.x, vassal.y - lord.y).length()])
	assert(lord.state == "hunt" and lord.tid == foe.id and lord.goal == "hunt", "the gatherer hunts the enemy")
	assert(vassal.state == "hunt" and vassal.tid == foe.id and vassal.goal == "hunt", "and the vassal with it, at once")
	assert(Vector2(vassal.x - lord.x, vassal.y - lord.y).length() <= Config.GOAL_GATHER_RADIUS, "after they gathered")
	# the pack goes on hunting: each of them sees the enemy as prey together with the other
	s.ai._fresh()
	assert(not _of(s.ai.goals.candidates(vassal, s.ai._context(vassal, {})), "hunt", foe.id).is_empty(), "the vassal keeps the hunt with the pack")
	# a gathering nobody answers is given up
	s.roster.remove(vassal)
	lord.state = "idle"
	lord.tid = null
	lord.path = []
	lord.ai = 1000.0
	s.ai._fresh()
	var lonely := {"goal": "gather", "gid": foe.id, "x": lord.x, "y": lord.y, "score": 0.5}
	s.ai._apply(lord, lonely, {"army": false})
	s.ai.goals.rebuild_claims()
	lord.ga = Config.GOAL_GATHER_ANSWER_HOURS + 0.1
	var mate: Dictionary = s.roster.make_party("vassal", fa, "Тест сосед", spot.x - 40.0, spot.y, [{"type": troop, "n": 150}], {"lid": lord.id})
	mate.ai = 1000.0  # in sight, but it never answers
	s.ai._fresh()
	assert(_of(s.ai.goals.candidates(lord, s.ai._context(lord, {})), "gather", foe.id).is_empty(), "nobody answered: the gathering is given up")

func _enemy_of(s: RefCounted, fa: String) -> String:
	for b in Rules.REAL_FACTIONS:
		if b != fa and Rules.at_war(fa, b, s.wars.wars):
			return b
	return fa

## A point far from settlements with passable land around it, so nobody rests or defends right there and every route is short.
func _lonely_spot(s: RefCounted) -> Vector2:
	var best := Vector2(2600.0, 1700.0)
	var best_d := -1.0
	for gx in range(800, 4600, 100):
		for gy in range(600, 2800, 100):
			var c := Vector2(gx, gy)
			var ok := true
			for dx in range(-300, 301, 50):
				for dy in [-60.0, 0.0, 120.0]:
					if not s.map.paths.passable_type(s.map.paths.terr_at(c.x + dx, c.y + dy)):
						ok = false
			if not ok:
				continue
			var d := INF
			for st in s.map.settles:
				d = minf(d, c.distance_to(Vector2(st.x, st.y)))
			if d > best_d:
				best_d = d
				best = c
	return best
