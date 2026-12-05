extends SceneTree
## ADR-027 acceptance, part 6b: the arrows of the native combat kernel (core/battle/api/native/combat_kernel.hpp: shoot,
## resolve, arrow_hit, the Projectiles store) against the GDScript reference (rules/combat.gd shoot and arrow_hit,
## rules/combat_step.gd resolve_projectiles, terrain_rules.gd hit_chance, siege_wall.gd projectile_multiplier), bit for
## bit: every column (to_byte_array), the RNG state, the events (var_to_bytes), the bookkeeping of State and the arrows in
## flight, the kernel's store row by row against the reference's dictionaries. No tolerance: one ULP is a porting error.
##
## Rules: two equal small fields, `a` without a column backend (the reference) and `b` with the native one; the same
## arrows are launched on both (on `b` they join the kernel's store through State.launch_projectile, as the hero's
## shots do) and land in CombatStep.resolve_projectiles. Every scenario proves from the reference that its rule decided
## something: an arrow aimed at the target's feet hits him unless the forest or the brush catch it, a shield blocks it,
## the siege wall covers him.
##
## Battles: `a` moves, shoots and fights in GDScript (the full reference), `b` with the native movement batch that shoots
## inside it and the kernel's arrow phase. Compared every tick, the arrows too.
const Loader = preload("res://adapters/content/catalog_loader.gd")
const Catalog = preload("res://core/troops/data/catalog.gd")
const Factory = preload("res://core/battle/application/factory.gd")
const NativeColumns = preload("res://adapters/godot/native/columns.gd")
const Contacts = preload("res://adapters/godot/native/contacts.gd")
const Movement = preload("res://adapters/godot/native/movement.gd")
const Config = preload("res://core/battle/config.gd")
const Event = preload("res://core/battle/combat_event.gd")
const State = preload("res://core/battle/model/state.gd")
const Unit = preload("res://core/battle/model/unit.gd")
const MotionStore = preload("res://core/battle/model/unit_columns.gd")
const SiegeWall = preload("res://core/battle/model/siege_wall.gd")
const TerrainGrid = preload("res://core/battle/model/terrain_grid.gd")
const Block = preload("res://core/battle/rules/block.gd")
const Combat = preload("res://core/battle/rules/combat.gd")
const CombatStep = preload("res://core/battle/rules/combat_step.gd")
const TerrainRules = preload("res://core/battle/rules/terrain_rules.gd")
const INF_KIND := Config.GROUP_INFANTRY
const ARCHER_KIND := Config.GROUP_ARCHERS
const CAVALRY_KIND := Config.GROUP_CAVALRY
const TICK := 1.0 / 60.0
const COLUMNS := ["positions", "velocities", "real_fields", "integer_fields", "vector_fields"]
const BATTLES := {
	"archers": ["shot", "throw", "crossbow", "miss", "arrow_block", "arrow_hit", "arrow_down", "forest", "compacted"],
	"siege": ["shot", "crossbow", "arrow_hit", "siege_cover"],
	"large": ["shot", "crossbow", "miss", "arrow_block", "arrow_down"],
}

var _catalog: Catalog
var _a: State
var _b: State
var _ra: RandomNumberGenerator
var _rb: RandomNumberGenerator
var _label := ""

func _initialize() -> void:
	_catalog = Catalog.new()
	assert(Loader.populate(_catalog))
	var backend = NativeColumns.create()
	assert(backend != null and backend.combat() != null, "the native combat kernel is in the library")
	# The weapon kinds the kernel knows by number are the names the reference compares (MotionStore.WEAPON_KINDS).
	assert(MotionStore.WEAPON_KINDS == ["", Config.PROJECTILE_THROW_WEAPON, Config.PROJECTILE_CROSSBOW_WEAPON])
	_rule_flight()
	_rule_shield()
	_rule_cover()
	_rule_siege_wall()
	_rule_fallen_shooter()
	for battle in BATTLES:
		_battle(battle)
	print("Native projectile parity tests passed")
	quit(0)

# --- Rules: arrows launched on two small fields ---

func _begin(label: String, terrain := false) -> void:
	_label = label
	_a = State.new()
	_b = State.new()
	_b.column_backend = NativeColumns.create()
	for state in [_a, _b]:
		state.setup_groups()
		if terrain:
			state.set_terrain(_terrain_grid(state.arena_size))
	_ra = RandomNumberGenerator.new()
	_rb = RandomNumberGenerator.new()
	_ra.seed = 344
	_rb.seed = 344

## The same fighter on both fields; `fields` are Unit properties. Returns its index in State.units.
func _add(side: int, kind: int, at: Vector2, facing: float, hp: float, armor: float, fields := {}) -> int:
	for state in [_a, _b]:
		var unit := Unit.new(state.allocate_unit_id(), side, at, hp, armor, 1)
		unit.facing = facing
		unit.damage = 12.0
		for key in fields:
			unit.set(key, fields[key])
		if kind < 0:
			assert(state.add_unit(unit))
		else:
			state.add_grouped_unit(unit, kind)
			assert(unit.battle_index >= 0)
	return _a.units.size() - 1

## An arrow of `shooter` that lands at the feet of `target` (the hit point is PROJECTILE_HIT_HEIGHT above them) in the
## next resolve, or at `impact` when given.
func _arrow(state: State, shooter: int, target: int, fields := {}, impact := Vector2.INF) -> Dictionary:
	var source: Unit = state.units[shooter]
	var shot := {"side": source.side, "source": source, "origin": source.position - Vector2(0.0, Config.PROJECTILE_START_HEIGHT),
		"impact": impact if impact.is_finite() else state.units[target].position - Vector2(0.0, Config.PROJECTILE_HIT_HEIGHT),
		"damage": source.damage, "pierce": source.pierce, "damage_type": source.damage_type,
		"throwing": source.weapon_kind == Config.PROJECTILE_THROW_WEAPON, "crossbow": source.weapon_kind == Config.PROJECTILE_CROSSBOW_WEAPON,
		"time": 0.0, "duration": TICK * 0.5}
	shot.merge(fields, true)
	return shot

## Launches `shots(state, rng)` on both fields, then one arrow phase; compares the arrows after each step and returns the
## reference's events.
func _volley(shots: Callable) -> Array[Dictionary]:
	for pair in [[_a, _ra], [_b, _rb]]:
		for shot in shots.call(pair[0], pair[1]):
			pair[0].launch_projectile(shot)
	_same_arrows(_a, _b, _label)
	var launched := _same_states(_a, _b, _ra, _rb, _label)
	for pair in [[_a, _ra], [_b, _rb]]:
		CombatStep.resolve_projectiles(pair[0], TICK, pair[1])
	_same_arrows(_a, _b, _label)
	launched.append_array(_same_states(_a, _b, _ra, _rb, _label))
	return launched

func _same_states(a: State, b: State, ra: RandomNumberGenerator, rb: RandomNumberGenerator, label: String) -> Array[Dictionary]:
	for field in COLUMNS:
		assert(a.motion.get(field).to_byte_array() == b.motion.get(field).to_byte_array(), "%s: columns %s" % [label, field])
	assert(ra.state == rb.state, "%s: RNG" % label)
	var left := a.take_events()
	var right := b.take_events()
	assert(var_to_bytes(left) == var_to_bytes(right), "%s: events\n%s\n%s" % [label, left, right])
	assert(var_to_bytes(a.missile_losses) == var_to_bytes(b.missile_losses) and a.reserve_lost == b.reserve_lost, "%s: losses" % label)
	assert(a.pending_retirements == b.pending_retirements and a.handles.compact_dense() == b.handles.compact_dense(), "%s: retirements" % label)
	assert(a.units.size() == b.units.size(), "%s: units" % label)
	for n in a.units.size():
		var x: Unit = a.units[n]
		var y: Unit = b.units[n]
		assert(var_to_bytes([x.hp, x.morale, x.kills, x.dead, x.gone, x.leader, x.battle_index]) == var_to_bytes([y.hp, y.morale, y.kills, y.dead, y.gone, y.leader, y.battle_index]), "%s: unit %d" % [label, n])
	for command in a.groups.size():
		for kind in a.groups[command].size():
			assert(a.groups[command][kind].order == b.groups[command][kind].order, "%s: group order" % label)
	return left

## The kernel's arrows of `b` against the dictionaries of the reference `a`, in order, every field; the shooter by his row
## while he is in the columns and by his place in State.units, position and Unit.dead once his row was dropped.
static func _same_arrows(a: State, b: State, label: String) -> void:
	assert(b.projectiles.is_empty(), "%s: the native field keeps no reference arrows" % label)
	var pool: Array = b.column_backend.combat_projectiles()
	var origins: PackedVector2Array = pool[0]
	var impacts: PackedVector2Array = pool[1]
	var reals: PackedFloat64Array = pool[2]
	var integers: PackedInt64Array = pool[3]
	var away: PackedVector2Array = pool[4]
	assert(origins.size() == a.projectiles.size(), "%s: arrows %d vs %d" % [label, a.projectiles.size(), origins.size()])
	for k in origins.size():
		var shot: Dictionary = a.projectiles[k]
		var source: Unit = shot.source
		var flags := integers[k * 5 + 4]
		var left := [shot.origin, shot.impact, shot.time, shot.duration, shot.damage, shot.pierce, shot.side,
			source.history_index, Unit.damage_type_number(shot.damage_type), shot.throwing, shot.crossbow]
		var right := [origins[k], impacts[k], reals[k * 4], reals[k * 4 + 1], reals[k * 4 + 2], reals[k * 4 + 3], integers[k * 5],
			integers[k * 5 + 2], integers[k * 5 + 3], flags & State.SHOT_THROWING != 0, flags & State.SHOT_CROSSBOW != 0]
		assert(var_to_bytes(left) == var_to_bytes(right), "%s: arrow %d\n%s\n%s" % [label, k, left, right])
		if source.battle_index >= 0:
			assert(integers[k * 5 + 1] == source.battle_index, "%s: arrow %d shooter row" % [label, k])
		else:
			assert(integers[k * 5 + 1] == -1 and away[k] == source.position and (flags & State.SHOT_SOURCE_ALIVE != 0) == (not source.dead), "%s: arrow %d shooter out of the columns" % [label, k])

static func _count(events: Array[Dictionary], kind: int, attack := -1) -> int:
	var found := 0
	for event in events:
		if event.kind == kind and (attack < 0 or event.attack == attack):
			found += 1
	return found

func _done(fired: Dictionary) -> void:
	for key in fired:
		assert(fired[key], "%s: the rule %s must decide something: %s" % [_label, key, fired])
	print("  %s: %s" % [_label, fired.keys()])

## Shots of a bow, a thrown weapon and a crossbow made by Combat.shoot (scatter, lead, flight time), the arrows that miss
## everybody, hits with the three damage kinds and an unknown one, a wavering shooter, a hero's shot (Combat.shoot_aim),
## the arrows that kill. Arrows fly several ticks: the store keeps their order while the first ones land.
func _rule_flight() -> void:
	_begin("flight")
	var bow := _add(0, ARCHER_KIND, Vector2(400, 500), 0.0, 100, 0, {"attack_range": 700.0, "accuracy": 0.09, "damage": 14.0, "pierce": 0.1})
	var thrower := _add(0, ARCHER_KIND, Vector2(400, 560), 0.0, 100, 0, {"attack_range": 300.0, "accuracy": 0.05, "damage": 20.0, "weapon_kind": Config.PROJECTILE_THROW_WEAPON, "damage_type": "pierce"})
	var crossbow := _add(0, ARCHER_KIND, Vector2(400, 620), 0.0, 100, 0, {"attack_range": 720.0, "accuracy": 0.03, "damage": 19.0, "weapon_kind": Config.PROJECTILE_CROSSBOW_WEAPON, "damage_type": "blunt", "wavering": true})
	var odd := _add(0, ARCHER_KIND, Vector2(400, 680), 0.0, 100, 0, {"attack_range": 700.0, "damage_type": "maul", "weapon_kind": "sling"})
	var hero := _add(0, -1, Vector2(380, 440), 0.0, 200, 0, {"hero": true, "attack_range": 600.0, "accuracy": 0.04, "damage": 30.0, "weapon_kind": Config.PROJECTILE_THROW_WEAPON})
	var targets: Array[int] = []
	for n in 6:
		targets.append(_add(1, INF_KIND, Vector2(520 + (n % 2) * 40, 480 + n * 40), PI, 60 if n % 3 == 0 else 2000, [5.0, 20.0, 40.0][n % 3], {"velocity": Vector2(-30, 10 * n), "collision_radius": 12.0}))
	var fired := {"shot": false, "throw": false, "crossbow": false, "other_weapon": false, "hero_shot": false, "miss": false, "arrow_hit": false, "arrow_down": false, "in_flight": false}
	for n in 30:
		var shooters := [bow, thrower, crossbow, odd]
		var events := _volley(func(state: State, rng: RandomNumberGenerator) -> Array:
			var shots := []
			for k in shooters.size():
				var target: Unit = state.units[targets[(n + k) % targets.size()]]
				if not target.dead:
					shots.append(Combat.shoot(state.units[shooters[k]], target, rng))
					# And one at his feet, sure to land on him: the damage kinds of each weapon.
					shots.append(_arrow(state, shooters[k], targets[(n + k) % targets.size()]))
			shots.append(Combat.shoot_aim(state.units[hero], 0.3 * (n % 5) - 0.6, 180.0 + 10.0 * n, rng))
			# An arrow nobody stands under.
			shots.append(_arrow(state, bow, targets[0], {"duration": TICK * 0.5}, Vector2(100, 1800)))
			return shots)
		for shot in _a.projectiles:
			if shot.throwing: fired.throw = true
			if shot.crossbow: fired.crossbow = true
		if _a.projectiles.size() > 1: fired.in_flight = true
		for event in events:
			if event.kind == Event.Kind.SHOT:
				fired.shot = true
				if event.target_hero: fired.hero_shot = true
			if event.kind == Event.Kind.PROJECTILE_MISSED: fired.miss = true
			if event.kind == Event.Kind.HIT and event.attack == Event.Attack.PROJECTILE:
				fired.arrow_hit = true
				if event.source_id == _a.units[odd].id: fired.other_weapon = true
			if event.kind == Event.Kind.DOWN and event.attack == Event.Attack.PROJECTILE: fired.arrow_down = true
	# The arrows still in flight land.
	for n in 120:
		_volley(func(_state: State, _rng: RandomNumberGenerator) -> Array: return [])
	assert(_a.projectiles.is_empty())
	_done(fired)

## A shield blocks an arrow from the front (Block.chance with the arrow bonus), the commander's shield wall of #333 holds
## better (AI_CMD_WALL_ARROW_BLOCK), an arrow in the back is never blocked, a wavering man blocks worse, the hero's block.
func _rule_shield() -> void:
	_begin("shield")
	var archer := _add(0, ARCHER_KIND, Vector2(400, 600), 0.0, 100, 0, {"attack_range": 600.0, "damage": 10.0})
	var behind := _add(0, ARCHER_KIND, Vector2(1100, 760), PI, 100, 0, {"attack_range": 600.0, "damage": 10.0})
	var walled := _add(1, INF_KIND, Vector2(800, 600), PI, 100000, 10, {"shield_block": 0.3, "block_chance": 0.2})
	var loose := _add(1, CAVALRY_KIND, Vector2(800, 680), PI, 100000, 10, {"shield_block": 0.3, "block_chance": 0.2, "mounted": true})
	var turned := _add(1, ARCHER_KIND, Vector2(800, 760), PI, 100000, 10, {"shield_block": 0.3, "block_chance": 0.4})
	var shaken := _add(1, ARCHER_KIND, Vector2(800, 840), PI, 100000, 10, {"block_chance": 0.4, "wavering": true})
	var hero := _add(1, -1, Vector2(800, 920), PI, 100000, 10, {"hero": true, "block_chance": 0.3, "shield_block": 0.2})
	for state in [_a, _b]:
		state.groups[1][INF_KIND].wall = true
	var walled_unit: Unit = _a.units[walled]
	var loose_unit: Unit = _a.units[loose]
	assert(Block.chance(walled_unit, true, true) > Block.chance(loose_unit, true, false), "the shield wall must hold arrows better")
	var fired := {"wall_block": false, "loose_block": false, "arrow_hit": false, "rear_never_blocked": true, "wavering_block": false, "hero_block": false, "hero_hit": false}
	for n in 60:
		var events := _volley(func(state: State, _rng: RandomNumberGenerator) -> Array:
			state.units[hero].blocking = n % 2 == 0
			return [_arrow(state, archer, walled), _arrow(state, archer, loose), _arrow(state, behind, turned),
				_arrow(state, archer, shaken), _arrow(state, archer, hero)])
		for event in events:
			if event.attack != Event.Attack.PROJECTILE:
				continue
			var id: int = event.get("target_id", -1)
			if event.kind == Event.Kind.BLOCK:
				if id == walled_unit.id: fired.wall_block = true
				if id == loose_unit.id: fired.loose_block = true
				if id == _a.units[turned].id: fired.rear_never_blocked = false
				if id == _a.units[shaken].id: fired.wavering_block = true
				if id == _a.units[hero].id: fired.hero_block = true
			if event.kind == Event.Kind.HIT:
				fired.arrow_hit = true
				if id == _a.units[hero].id: fired.hero_hit = true
	_done(fired)

## TERRAIN.md 4.4: the trees catch an arrow aimed at a man in the forest with TERRAIN_FOREST_HIT_CHANCE, the brush with
## TERRAIN_BRUSH_HIT_CHANCE; on the open field and the road every such arrow hits.
func _rule_cover() -> void:
	_begin("cover", true)
	var archer := _add(0, ARCHER_KIND, Vector2(400, 900), 0.0, 100, 0, {"attack_range": 800.0, "damage": 10.0})
	var in_forest := _add(1, INF_KIND, Vector2(800, 1200), PI, 100000, 5)
	var in_brush := _add(1, INF_KIND, Vector2(800, 400), PI, 100000, 5)
	var in_open := _add(1, INF_KIND, Vector2(800, 800), PI, 100000, 5)
	assert(TerrainRules.hit_chance(_a.terrain_rules, _a.units[in_forest].position) == Config.TERRAIN_FOREST_HIT_CHANCE)
	assert(TerrainRules.hit_chance(_a.terrain_rules, _a.units[in_brush].position) == Config.TERRAIN_BRUSH_HIT_CHANCE)
	assert(TerrainRules.hit_chance(_a.terrain_rules, _a.units[in_open].position) == 1.0)
	var fired := {"forest": false, "forest_hit": false, "brush": false, "brush_hit": false, "open_always_hit": true}
	for n in 60:
		var events := _volley(func(state: State, _rng: RandomNumberGenerator) -> Array:
			return [_arrow(state, archer, in_forest), _arrow(state, archer, in_brush), _arrow(state, archer, in_open)])
		# Each arrow lands at its target's feet: a miss is the cover's.
		var hits := {}
		var misses := 0
		for event in events:
			if event.kind == Event.Kind.PROJECTILE_MISSED: misses += 1
			if event.kind == Event.Kind.HIT: hits[event.target_id] = true
		if not hits.has(_a.units[in_open].id): fired.open_always_hit = false
		if hits.has(_a.units[in_forest].id): fired.forest_hit = true
		else: fired.forest = true
		if hits.has(_a.units[in_brush].id): fired.brush_hit = true
		else: fired.brush = true
		assert(misses == 3 - hits.size())
	_done(fired)

## SiegeWall.projectile_multiplier: a defender just behind the wall takes less from an arrow shot from outside it (with
## the attackers' siege skill), not in an open gap, not from an arrow shot from inside, not an attacker there.
func _rule_siege_wall() -> void:
	_begin("siege_wall")
	for state in [_a, _b]:
		state.wall = SiegeWall.new(state.arena_size, 0.0, false, 0.4)
		state.siege_skill = 0.4
		assert(state.wall.open_main_gate())
	var wall: SiegeWall = _a.wall
	var gap: Vector2 = wall.gaps()[0]
	var outside := _add(0, ARCHER_KIND, Vector2(wall.x - 300.0, 400), 0.0, 100, 0, {"attack_range": 800.0, "damage": 10.0})
	var inside := _add(0, ARCHER_KIND, Vector2(wall.x + 120.0, 300), PI, 100, 0, {"attack_range": 800.0, "damage": 10.0})
	var covered := _add(1, INF_KIND, Vector2(wall.x + 40.0, 400), PI, 100000, 5)
	var in_gap := _add(1, INF_KIND, Vector2(wall.x + 40.0, (gap.x + gap.y) * 0.5), PI, 100000, 5)
	var attacker := _add(0, INF_KIND, Vector2(wall.x + 40.0, 520), 0.0, 100000, 5)
	var defender := _add(1, ARCHER_KIND, Vector2(wall.x + 30.0, 640), PI, 100, 0, {"attack_range": 800.0, "damage": 10.0})
	assert(wall.projectile_multiplier(_a.units[covered], _a.units[outside].position, 0.4) < 1.0)
	assert(wall.projectile_multiplier(_a.units[in_gap], _a.units[outside].position, 0.4) == 1.0)
	assert(wall.projectile_multiplier(_a.units[covered], _a.units[inside].position, 0.4) == 1.0)
	var fired := {"covered": false, "gap": false, "from_inside": false, "attacker": false}
	for n in 20:
		var events := _volley(func(state: State, _rng: RandomNumberGenerator) -> Array:
			return [_arrow(state, outside, covered), _arrow(state, outside, in_gap), _arrow(state, inside, covered), _arrow(state, defender, attacker)])
		var hits := 0
		for event in events:
			if event.kind == Event.Kind.HIT and event.attack == Event.Attack.PROJECTILE: hits += 1
		if hits == 4:
			fired.covered = true
			fired.gap = true
			fired.from_inside = true
			fired.attacker = true
	_done(fired)

## The shooter falls while his arrow flies, and the compaction drops his row before it lands: the arrow keeps where he
## stood and that he is dead (the morale of its blow, source_alive) and its kill goes to his Unit. A shooter who fled is
## out of the columns but alive. A living shooter whose row moved up keeps his arrows.
func _rule_fallen_shooter() -> void:
	_begin("fallen_shooter")
	var first := _add(0, INF_KIND, Vector2(300, 300), 0.0, 100, 0)
	var doomed := _add(0, ARCHER_KIND, Vector2(400, 500), 0.0, 100, 0, {"attack_range": 600.0, "damage": 40.0})
	var fled := _add(0, ARCHER_KIND, Vector2(400, 560), 0.0, 100, 0, {"attack_range": 600.0, "damage": 40.0})
	var steady := _add(0, ARCHER_KIND, Vector2(400, 620), 0.0, 100, 0, {"attack_range": 600.0, "damage": 40.0})
	var victims: Array[int] = []
	for n in 6:
		victims.append(_add(1, INF_KIND, Vector2(700, 480 + n * 50), PI if n % 2 else 0.0, 20, 0, {"block_chance": 0.3, "shield_block": 0.2}))
	var fired := {"dead_shooter": false, "dead_shooter_kill": false, "fled_shooter": false, "moved_row": false}
	for n in 3:
		var launched := func(state: State, _rng: RandomNumberGenerator) -> Array:
			var shots := []
			for k in 3:
				var shooter: int = [doomed, fled, steady][k]
				var victim: int = victims[(n * 3 + k) % victims.size()]
				if not state.units[shooter].dead and not state.units[victim].dead:
					shots.append(_arrow(state, shooter, victim, {"duration": TICK * 2.5}))
			return shots
		for pair in [[_a, _ra], [_b, _rb]]:
			for shot in launched.call(pair[0], pair[1]):
				pair[0].launch_projectile(shot)
			CombatStep.resolve_projectiles(pair[0], TICK, pair[1])
		_same_arrows(_a, _b, _label)
		_same_states(_a, _b, _ra, _rb, _label)
		if n == 0:
			# The archer falls and a comrade leaves the field; the first row goes too, so the living rows move up.
			for pair in [[_a, _ra], [_b, _rb]]:
				var state: State = pair[0]
				state.kill(state.units[doomed], null, pair[1])
				state.kill(state.units[first], null, pair[1])
				state.units[fled].fleeing = true
				state.mark_gone(state.units[fled])
				state.compact_inactive(1)
			_same_arrows(_a, _b, _label)
			_same_states(_a, _b, _ra, _rb, _label)
			for shot in _a.projectiles:
				if shot.source == _a.units[doomed]: fired.dead_shooter = true
				if shot.source == _a.units[fled]: fired.fled_shooter = true
				if shot.source == _a.units[steady] and _a.units[steady].battle_index < 3: fired.moved_row = true
	for n in 4:
		_volley(func(_state: State, _rng: RandomNumberGenerator) -> Array: return [])
	assert(_a.projectiles.is_empty())
	# No arrow had landed before the compaction: every kill of theirs was credited to a Unit out of the columns.
	fired.dead_shooter_kill = _a.units[doomed].kills > 0 and _a.units[fled].kills > 0
	_done(fired)

## Brush in the upper band, forest in the lower one, the open field between.
static func _terrain_grid(arena: Vector2):
	var grid = TerrainGrid.create(arena)
	for y in grid.height:
		for x in grid.width:
			var center: Vector2 = grid.cell_center(x, y)
			var k: int = y * grid.width + x
			if center.y > 1000.0: grid.cover[k] = TerrainGrid.Cover.FOREST
			elif center.y < 600.0: grid.cover[k] = TerrainGrid.Cover.BRUSH
	return grid

# --- Battles: GDScript movement, shots and arrows against the native batch and arrow phase, every tick ---

func _battle(scenario: String) -> void:
	var setup = load("res://content/scenarios/demo_battle.tres").to_setup()
	setup.companion_profiles.clear()
	setup.hero_profile.clear()
	setup.siege = scenario == "siege"
	var ticks := 900
	match scenario:
		"archers":
			setup.player_army.assign([{"type": "n2a", "n": 40}, {"type": "n1", "n": 24}])
			setup.enemy_army.assign([{"type": "e2a", "n": 30}, {"type": "e1", "n": 40}])
			ticks = 2700
		"siege":
			setup.player_army.assign([{"type": "n1", "n": 40}, {"type": "n2a", "n": 24}])
			setup.enemy_army.assign([{"type": "e1", "n": 24}, {"type": "e2a", "n": 20}])
			ticks = 1500
		"large":
			setup.player_army.assign([{"type": "n1", "n": 160}, {"type": "n2a", "n": 60}, {"type": "n3c", "n": 50}])
			setup.enemy_army.assign([{"type": "e1", "n": 160}, {"type": "e2a", "n": 60}, {"type": "e3c", "n": 50}])
	var a := Factory.create(setup, _catalog, null, null, null, Contacts.create())
	var b := Factory.create(setup, _catalog, null, null, null, Contacts.create(), Movement.create(), NativeColumns.create())
	assert(a != null and b != null and not a._state.movement_solver.is_valid() and b._state.native_combat())
	for battle in [a, b]:
		_prepare(scenario, battle)
	var fired := {}
	for key in BATTLES[scenario]: fired[key] = false
	for tick in ticks:
		# The arrows that land in this tick's arrow phase, by their impact: the ones flying now that reach it (a shot of
		# this tick flies at least PROJECTILE_START_DELAY).
		var landing := {}
		for shot in a._state.projectiles:
			if shot.time + TICK >= shot.duration: landing[shot.impact] = shot.side
		if scenario == "siege" and tick == 600:
			for battle in [a, b]: battle._state.wall.open_main_gate()
		for battle in [a, b]:
			battle.step()
		var events: Array[Dictionary] = a.take_events()
		var native: Array[Dictionary] = b.take_events()
		var label := "%s tick %d" % [scenario, tick]
		assert(a._rng.state == b._rng.state, "%s: RNG" % label)
		assert(var_to_bytes(events) == var_to_bytes(native), "%s: events" % label)
		for field in COLUMNS:
			assert(a._state.motion.get(field).to_byte_array() == b._state.motion.get(field).to_byte_array(), "%s: columns %s" % [label, field])
		for n in a._state.units.size():
			var x: Unit = a._state.units[n]
			var y: Unit = b._state.units[n]
			assert(var_to_bytes([x.hp, x.morale, x.kills, x.dead, x.gone]) == var_to_bytes([y.hp, y.morale, y.kills, y.dead, y.gone]), "%s: unit %d" % [label, n])
		assert(var_to_bytes([a._state.missile_losses, a._state.reserve_lost, a._state.retired_render_units.size()]) == var_to_bytes([b._state.missile_losses, b._state.reserve_lost, b._state.retired_render_units.size()]), "%s: bookkeeping" % label)
		_same_arrows(a._state, b._state, label)
		assert(var_to_bytes(a._state.projectile_views()) == var_to_bytes(b._state.projectile_views()), "%s: arrows for the view" % label)
		for shot in a._state.projectiles:
			if shot.source.battle_index < 0 and fired.has("compacted"): fired.compacted = true
		var wall: SiegeWall = a._state.wall
		for event in events:
			match event.kind:
				Event.Kind.SHOT:
					fired.shot = true
				Event.Kind.PROJECTILE_MISSED:
					if fired.has("miss"): fired.miss = true
				Event.Kind.BLOCK:
					if event.attack == Event.Attack.PROJECTILE and fired.has("arrow_block"): fired.arrow_block = true
				Event.Kind.HIT:
					if event.attack == Event.Attack.PROJECTILE:
						fired.arrow_hit = true
						# The event keeps the target's and the shooter's positions: a defender just behind the wall, shot from outside.
						var from: Vector2 = event.position - event.impact_direction
						if wall != null and event.target_side == 1 and event.position.x > wall.x and event.position.x < wall.x + Config.SIEGE_COVER_DEPTH and from.x < wall.x and wall.gap_at(event.position.y) == Vector2.ZERO:
							fired.siege_cover = true
				Event.Kind.DOWN:
					if event.attack == Event.Attack.PROJECTILE and fired.has("arrow_down"): fired.arrow_down = true
		for shot in a._state.projectiles:
			if shot.throwing and fired.has("throw"): fired.throw = true
			if shot.crossbow: fired.crossbow = true
		if fired.has("forest"):
			# An arrow that missed although an enemy of its shooter stood within his reach of the impact: the cover caught it.
			for event in events:
				if event.kind != Event.Kind.PROJECTILE_MISSED or not landing.has(event.position):
					continue
				for unit in a._state.active_units:
					if unit.side != landing[event.position] and not unit.dead and not unit.gone and (unit.position - Vector2(0.0, Config.PROJECTILE_HIT_HEIGHT)).distance_to(event.position) < unit.collision_radius + Config.PROJECTILE_HIT_PADDING:
						assert(TerrainRules.hit_chance(a._state.terrain_rules, unit.position) < 1.0, "%s: a miss over a man in the open" % label)
						fired.forest = true
	assert(b._state.native_movement_interactions == 0, "%s: the native batch must not yield for a shot" % scenario)
	for key in BATTLES[scenario]:
		assert(fired[key], "%s: the rule %s must decide something: %s" % [scenario, key, fired])
	print("  battle %s: %s" % [scenario, fired])

func _prepare(scenario: String, battle) -> void:
	var state = battle._state
	battle.issue_order("charge", Vector2.ZERO, 3)
	match scenario:
		"archers":
			# Half the player's archers throw javelins (no troop does: only a hero's weapon), the enemy infantry raises a
			# shield wall (#333) and stands in the forest, the player's archers in the brush.
			var archers: Array = state.groups[0][ARCHER_KIND].units
			for n in archers.size():
				if n % 2 == 1: archers[n].weapon_kind = Config.PROJECTILE_THROW_WEAPON
			state.groups[1][INF_KIND].wall = true
			state.groups[1][INF_KIND].order = Config.ORDER_HOLD
			state.groups[1][ARCHER_KIND].order = Config.ORDER_HOLD
			state.set_terrain(_battle_terrain(state.arena_size, state.groups[1][INF_KIND].center.x))

## Forest from just before the enemy's line to the arena's edge, brush over the player's half: the enemy advances
## out of a narrow band before the archers reach him, so the whole field gives cover and every arrow can be caught.
static func _battle_terrain(arena: Vector2, line_x: float):
	var grid = TerrainGrid.create(arena)
	for y in grid.height:
		for x in grid.width:
			var center: Vector2 = grid.cell_center(x, y)
			var k: int = y * grid.width + x
			grid.cover[k] = TerrainGrid.Cover.FOREST if center.x > line_x - 120.0 else TerrainGrid.Cover.BRUSH
	return grid
