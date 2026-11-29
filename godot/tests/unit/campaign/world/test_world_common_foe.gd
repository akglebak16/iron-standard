extends SceneTree
## The enemy of my enemy (#314, DESIGN.md §5.7): one rule picks the side of a party — hostile to someone on the other side,
## to no one on this one (WorldSkirmish.join_side) — for the start of a fight (contact), for joining it (hour_tick) and for the
## AI that rides to help (assist) or answers a call (rescue), whatever the factions. The rule and the evaluator on synthetic
## data (made-up faction IDs), then the live world: a fight that starts with the neighbours of both sides, and a lord of a third
## state that rides to the fight of another and is taken in on the side of their common enemy's foe.
const Goals = preload("res://core/campaign/world/party_goals.gd")
const WorldSkirmish = preload("res://core/campaign/world/world_skirmish.gd")
const ContentLoader = preload("res://adapters/content/catalog_loader.gd")
const WorldState = preload("res://core/campaign/world/world_state.gd")
const EuropeData = preload("res://core/campaign/data/europe_data.gd")
const Rules = preload("res://core/campaign/world/party_rules.gd")

var parties: Array = []
var fights: Array = []
var calls: Array = []
# red and white fight blue; red and green are at war too; white and green are at peace with each other
var wars := {"blue|red": true, "blue|white": true, "green|red": true}
var next_id := 1

func _initialize() -> void:
	_check_rule()
	_check_assist()
	_check_rescue()
	_check_world()
	print("World common foe tests passed")
	quit(0)

# ---------- synthetic ----------

func _hostile(a: Dictionary, b: Dictionary) -> bool:
	if a.fac == b.fac:
		return false
	if a.fac == "bandit" or b.fac == "bandit":
		return true
	return a.kind != "caravan" and b.kind != "caravan" and wars.has(Rules.war_key(a.fac, b.fac))

func _goals() -> Goals:
	var g := Goals.new()
	g.parties = parties
	g.settles = []
	g.strength = func(p): return float(p.troops.reduce(func(a, t): return a + int(t.n), 0))
	g.speed = func(p): return float(p.get("spd", 20.0))
	g.hostile = _hostile
	g.at_war = func(a, b): return wars.has(Rules.war_key(a, b))
	g.battles = func(): return fights
	g.calls = func(): return calls
	return g

func _reset() -> void:
	parties.clear()
	fights.clear()
	calls.clear()
	next_id = 1

func _party(kind: String, fac: String, x: float, y: float, n: int, extra := {}) -> Dictionary:
	var p := {"id": next_id, "kind": kind, "fac": fac, "name": kind, "x": x, "y": y, "troops": [{"type": "t", "n": n}],
		"hide": false, "path": [], "pi": 0, "state": "idle", "wait": 0.0, "goal": "", "gid": null, "ga": 0.0, "gs": 0.0}
	p.merge(extra, true)
	next_id += 1
	parties.append(p)
	return p

func _fight(id: int, x: float, y: float, a: Array, b: Array, left := 20.0) -> Dictionary:
	var sa := 0.0
	var sb := 0.0
	for p in a:
		sa += float(p.troops[0].n)
		p.fight = id
	for p in b:
		sb += float(p.troops[0].n)
		p.fight = id
	var f := {"id": id, "x": x, "y": y, "sides": [a, b], "strength": [sa, sb], "left": left}
	fights.append(f)
	return f

## A call as PartyAI._beacons describes it, with its party and hunters and the detail already worked out.
func _call(c: Dictionary, hunters: Array, foe: float, left := 20.0) -> Dictionary:
	var e := {"id": c.id, "fac": c.fac, "x": c.x, "y": c.y, "party": c, "hunters": hunters, "own": float(c.troops[0].n), "foe": foe, "left": left}
	calls.append(e)
	return e

static func _of(cands: Array, goal: String, gid: Variant = "any") -> Dictionary:
	for c in cands:
		if c.goal == goal and (gid is String or c.gid == gid):
			return c
	return {}

func _check_rule() -> void:
	_reset()
	var red := _party("lord", "red", 0.0, 0.0, 10)
	var white := _party("lord", "white", 0.0, 0.0, 10)
	var blue := _party("lord", "blue", 0.0, 0.0, 10)
	var green := _party("lord", "green", 0.0, 0.0, 10)
	var band := _party("bandit", "bandit", 0.0, 0.0, 10)
	var h := _hostile
	assert(WorldSkirmish.join_side(red, [[white], [blue]], h) == 0, "at war with blue, at peace with white: red takes white's side")
	assert(WorldSkirmish.join_side(red, [[blue], [white]], h) == 1, "the same, whichever side white is on")
	assert(WorldSkirmish.join_side(red, [[white, green], [blue]], h) == -1, "a side with an enemy of red on it is not red's side")
	assert(WorldSkirmish.join_side(green, [[white], [blue]], h) == -1, "at peace with both: green stays out")
	assert(WorldSkirmish.join_side(red, [[red], [blue, green]], h) == 0, "an own lord takes the own side, as before")
	assert(WorldSkirmish.join_side(white, [[green], [band]], h) == 0, "everyone fights the outlaws: white helps green against a band")
	assert(WorldSkirmish.join_side(band, [[green], [white]], h) == -1, "a band is hostile to both sides")

## Help in battle for the fight of another faction against a common enemy.
func _check_assist() -> void:
	_reset()
	var g := _goals()
	var me := _party("lord", "red", 1000.0, 1000.0, 60)
	var ally := _party("lord", "white", 1250.0, 1000.0, 80)
	var foe := _party("lord", "blue", 1255.0, 1000.0, 100)
	_fight(7, 1252.0, 1000.0, [ally], [foe])
	assert(g.side_for(me, fights[0].sides) == 0, "the side against the common enemy")
	var c := _of(g.candidates(me), "assist", 7)
	assert(not c.is_empty(), "a lord helps the fight of another state against their common enemy: %s" % [g.candidates(me)])
	# the same factors as its own faction's fight: a winning side needs it less, a hopeless one is not joined
	var needy := float(c.score)
	foe.troops[0].n = 50
	fights[0].strength = [80.0, 50.0]
	assert(float(_of(g.candidates(me), "assist", 7).score) < needy, "a side that wins anyway needs help less")
	foe.troops[0].n = 400
	fights[0].strength = [80.0, 400.0]
	assert(_of(g.candidates(me), "assist").is_empty(), "a hopeless fight is not joined")
	foe.troops[0].n = 100
	fights[0].strength = [80.0, 100.0]
	# a side with an enemy of the party on it, or a fight between two states it is at peace with: no help
	var green := _party("lord", "green", 1245.0, 1000.0, 20)
	fights[0].sides = [[ally, green], [foe]]
	assert(_of(g.candidates(me), "assist").is_empty(), "red does not fight beside green, its enemy")
	parties.erase(green)
	fights[0].sides = [[ally], [foe]]
	var neutral := _party("lord", "green", 1000.0, 1040.0, 60)
	assert(_of(g.candidates(neutral), "assist").is_empty(), "green is at peace with both white and blue: not its fight")
	# who helps is as in part 1: lords and vassals, not campaign armies, caravans or bands
	assert(_of(g.candidates(me, {"army": true}), "assist").is_empty(), "a party in a faction campaign follows its marshal")
	assert(not _of(g.candidates(_party("vassal", "red", 1000.0, 1020.0, 60)), "assist", 7).is_empty(), "a faction vassal helps too")
	assert(_of(g.candidates(_party("caravan", "red", 1000.0, 1060.0, 60)), "assist").is_empty(), "a caravan never rides to a fight")
	# the crowd is counted per faction: own parties on the way, not those of the helped state
	var alone := float(_of(g.candidates(me), "assist", 7).score)
	_party("lord", "white", 900.0, 900.0, 60, {"goal": "assist", "gid": 7, "state": "roam"})
	g.rebuild_claims()
	assert(is_equal_approx(float(_of(g.candidates(me), "assist", 7).score), alone), "white helpers on the way do not crowd red out")
	_party("lord", "red", 900.0, 910.0, 60, {"goal": "assist", "gid": 7, "state": "roam"})
	g.rebuild_claims()
	assert(float(_of(g.candidates(me), "assist", 7).score) < alone, "red helpers on the way do")

## Calls for help of other factions: answered when the caller is hunted by an enemy of the party, not otherwise.
func _check_rescue() -> void:
	_reset()
	var g := _goals()
	var me := _party("lord", "red", 1000.0, 1000.0, 80)
	var caller := _party("lord", "white", 1250.0, 1000.0, 50, {"state": "flee"})
	var hunter := _party("lord", "blue", 1400.0, 1000.0, 100, {"state": "hunt", "tid": caller.id})
	var e := _call(caller, [hunter], 100.0)
	assert(g.answers_call(me, e), "red answers white hunted by blue")
	assert(not _of(g.candidates(me), "rescue", caller.id).is_empty(), "the answer is a goal: %s" % [g.candidates(me)])
	# a flight without hunters has no enemy to side against: only its own faction answers it
	e.hunters = []
	assert(_of(g.candidates(me), "rescue").is_empty(), "a flight of another faction without hunters is left to its own")
	var own := _party("lord", "white", 1000.0, 1040.0, 80)
	assert(not _of(g.candidates(own), "rescue", caller.id).is_empty(), "an own lord answers it, as before")
	e.hunters = [hunter]
	# hunted by a party the helper is at peace with, or the helper at war with the caller: no answer
	var green := _party("lord", "green", 1000.0, 960.0, 80)
	assert(_of(g.candidates(green), "rescue").is_empty(), "green is at peace with blue: not its call")
	var blue_lord := _party("lord", "blue", 1000.0, 920.0, 80)
	assert(_of(g.candidates(blue_lord), "rescue").is_empty(), "the hunter's own state does not answer")
	# a caravan hunted by a band: lords at peace with its state guard it, a state at war with it leaves it alone
	var caravan := _party("caravan", "white", 1200.0, 1100.0, 10, {"state": "flee"})
	var band := _party("bandit", "bandit", 1300.0, 1100.0, 30, {"state": "hunt", "tid": caravan.id})
	calls.clear()
	_call(caravan, [band], 30.0)
	assert(not _of(g.candidates(green), "rescue", caravan.id).is_empty(), "green answers the call of a white caravan hunted by a band")
	assert(_of(g.candidates(blue_lord), "rescue").is_empty(), "blue is at war with white: it does not guard white caravans")

# ---------- live world ----------

func _check_world() -> void:
	var data := EuropeData.new()
	assert(ContentLoader.populate(data))
	var s: RefCounted = WorldState.create(5, data, "emp", ContentLoader.registry())
	s.player.away = true
	var fa: String = Rules.REAL_FACTIONS[0]
	var fb: String = Rules.REAL_FACTIONS[1]
	var fc: String = Rules.REAL_FACTIONS[2]
	var fd: String = Rules.REAL_FACTIONS[3]
	# fa and fc fight fb; fd is at war with fa only
	s.wars.wars.clear()
	for k in [Rules.war_key(fa, fb), Rules.war_key(fc, fb), Rules.war_key(fd, fa)]:
		s.wars.wars[k] = {"since": 1, "gain": {}}
	var troop: String = s.roster.gen_troops(fa, 1, 0.5)[0].type  # one troop type everywhere: even strengths
	var spot := _lonely_spot(s)
	s.roster.parties.clear()
	# contact: the neighbours of both sides take sides at once, by the same rule
	var a: Dictionary = s.roster.make_party("lord", fa, "Тест А", spot.x, spot.y, [{"type": troop, "n": 60}])
	var b: Dictionary = s.roster.make_party("lord", fb, "Тест Б", spot.x + 5.0, spot.y, [{"type": troop, "n": 60}])
	var own: Dictionary = s.roster.make_party("lord", fa, "Тест свой", spot.x - 40.0, spot.y, [{"type": troop, "n": 20}])
	var third: Dictionary = s.roster.make_party("lord", fc, "Тест третий", spot.x, spot.y + 40.0, [{"type": troop, "n": 20}])
	var foes: Dictionary = s.roster.make_party("lord", fd, "Тест враг А", spot.x + 30.0, spot.y - 30.0, [{"type": troop, "n": 60}])
	var far: Dictionary = s.roster.make_party("lord", fc, "Тест далеко", spot.x - 200.0, spot.y + 120.0, [{"type": troop, "n": 60}])
	s.skirmish.contact(a, b, s.ai.auto_fight)
	var sk: Dictionary = s.skirmish.fight_of(a)
	assert(not sk.is_empty() and b.get("fight") == sk.id, "two lords fight for hours")
	assert(own.id in sk.A and third.id in sk.A, "an own lord and a lord of a third state at war with the enemy join at once: %s" % [sk])
	assert(foes.id in sk.B, "a lord at war with A only joins B, the enemy of its enemy: %s" % [sk])
	assert(far.get("fight") == null, "a party farther than %d stays out of the start" % WorldSkirmish.CONTACT_JOIN)
	assert(int(sk.a0) == 100 and int(sk.b0) == 120, "the sides count their men: %d / %d" % [sk.a0, sk.b0])
	# the lord of the third state further away rides to the fight and hour_tick takes it in on the side against the common enemy
	far.ai = 0.0
	var rode := false
	for i in 24 * 5:
		s.step(0.2)
		if i % 5 == 4:
			s.hour_tick()
		if far.get("goal") == "assist" and far.state == "roam":
			rode = true
		if far.get("fight") != null or not s.skirmish.has_fight(sk.id):
			break
	assert(rode, "the lord of the third state rode to the fight of another")
	assert(far.get("fight") == sk.id and far.id in sk.A, "and joined the side against the common enemy: %s" % [far])

## A passable point far from settlements, with passable land around it, so nobody rests or defends right there.
func _lonely_spot(s: RefCounted) -> Vector2:
	var best := Vector2(2600.0, 1700.0)
	var best_d := -1.0
	for gx in range(800, 4600, 100):
		for gy in range(600, 2900, 100):
			var c := Vector2(gx, gy)
			var ok := true
			for dx in range(-250, 101, 50):
				for dy in [-50.0, 0.0, 150.0]:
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
