extends SceneTree
## ADR-027 acceptance, part 6a: the native combat kernel (core/battle/api/native/combat_kernel.hpp) against the GDScript
## reference (rules/combat.gd, block.gd, charge.gd, damage.gd, terrain_rules.gd strike_scale, model/state.gd hurt, kill,
## hit_morale_multiplier), bit for bit: every column (to_byte_array), the RNG state, the events (var_to_bytes) and the
## bookkeeping of State. No tolerance: one ULP is a porting error.
##
## Rules: two equal small fields, `a` without a column backend (the reference) and `b` with the native one, and the same
## call on both; on `b` it goes through the single calls of the kernel (State.native_strike, native_charge, block, hurt,
## kill), as the hero, the siege and the arrows do. Every scenario proves from the reference that its rule decided
## something (a rule that never fires proves nothing by equal columns).
##
## Battles: `a` moves and fights in GDScript (the full reference), `b` with the native movement batch that resolves blows,
## swings and charges inside it. Compared every tick. "hero_falls" also runs `c`, the native movement without the combat
## kernel (blows yield to GDScript): it must part from the reference, which proves the scenario tests the order change of
## the fallen hero in the middle of the batch.
const Loader = preload("res://adapters/content/catalog_loader.gd")
const Catalog = preload("res://core/troops/data/catalog.gd")
const Factory = preload("res://core/battle/application/factory.gd")
const ArmyBuilder = preload("res://core/battle/data/army_builder.gd")
const NativeColumns = preload("res://adapters/godot/native/columns.gd")
const Contacts = preload("res://adapters/godot/native/contacts.gd")
const Movement = preload("res://adapters/godot/native/movement.gd")
const Config = preload("res://core/battle/config.gd")
const Event = preload("res://core/battle/combat_event.gd")
const State = preload("res://core/battle/model/state.gd")
const Unit = preload("res://core/battle/model/unit.gd")
const TerrainGrid = preload("res://core/battle/model/terrain_grid.gd")
const Combat = preload("res://core/battle/rules/combat.gd")
const Charge = preload("res://core/battle/rules/charge.gd")
const TerrainRules = preload("res://core/battle/rules/terrain_rules.gd")
const INF_KIND := Config.GROUP_INFANTRY
const ARCHER_KIND := Config.GROUP_ARCHERS
const CAVALRY_KIND := Config.GROUP_CAVALRY
const COLUMNS := ["positions", "velocities", "real_fields", "integer_fields", "vector_fields"]
const BATTLES := {
	"clash": ["melee_hit", "melee_block", "swing", "charge", "down", "gone", "shot"],
	"hero_falls": ["hero_blow", "orders", "parted"],
	"siege": ["siege_hit", "oil_or_stone", "melee_hit"],
	"large": ["melee_hit", "melee_block", "charge", "down"],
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
	_rule_block_and_rear()
	_rule_modifiers()
	_rule_armor()
	_rule_terrain()
	_rule_morale_sectors()
	_rule_charge()
	_rule_deaths()
	_rule_hero()
	_rule_arrows()
	for battle in BATTLES:
		_battle(battle)
	print("Native combat parity tests passed")
	quit(0)

# --- Rules: single calls on two small fields ---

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
	_ra.seed = 337
	_rb.seed = 337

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

## Calls `act(state, rng)` on both fields and compares everything; returns the reference's events.
func _both(act: Callable) -> Array[Dictionary]:
	var left = act.call(_a, _ra)
	var right = act.call(_b, _rb)
	assert(var_to_bytes(left) == var_to_bytes(right), "%s: result %s vs %s" % [_label, left, right])
	return _same_states(_a, _b, _ra, _rb, _label)

func _same_states(a: State, b: State, ra: RandomNumberGenerator, rb: RandomNumberGenerator, label: String) -> Array[Dictionary]:
	for field in COLUMNS:
		assert(a.motion.get(field).to_byte_array() == b.motion.get(field).to_byte_array(), "%s: columns %s" % [label, field])
	assert(ra.state == rb.state, "%s: RNG" % label)
	var left := a.take_events()
	var right := b.take_events()
	assert(var_to_bytes(left) == var_to_bytes(right), "%s: events\n%s\n%s" % [label, left, right])
	assert(var_to_bytes(a.missile_losses) == var_to_bytes(b.missile_losses) and a.reserve_lost == b.reserve_lost, "%s: losses" % label)
	assert(a.pending_retirements == b.pending_retirements and a.handles.compact_dense() == b.handles.compact_dense(), "%s: retirements" % label)
	for n in a.units.size():
		var x: Unit = a.units[n]
		var y: Unit = b.units[n]
		assert(var_to_bytes([x.hp, x.morale, x.kills, x.dead, x.gone, x.leader, x.last_stand_used]) == var_to_bytes([y.hp, y.morale, y.kills, y.dead, y.gone, y.leader, y.last_stand_used]), "%s: unit %d" % [label, n])
	for command in a.groups.size():
		for kind in a.groups[command].size():
			assert(a.groups[command][kind].order == b.groups[command][kind].order, "%s: group order" % label)
	return left

static func _count(events: Array[Dictionary], kind: int, attack := -1) -> int:
	var found := 0
	for event in events:
		if event.kind == kind and (attack < 0 or event.attack == attack):
			found += 1
	return found

func _strike(attacker: int, target: int) -> Callable:
	return func(state: State, rng: RandomNumberGenerator) -> int:
		return Combat.strike(state, state.units[attacker], state.units[target], rng)

func _done(fired: Dictionary) -> void:
	for key in fired:
		assert(fired[key], "%s: the rule %s must decide something: %s" % [_label, key, fired])
	print("  %s: %s" % [_label, fired.keys()])

## Block in front, none from behind (REAR_ANGLE), the damage roll.
func _rule_block_and_rear() -> void:
	_begin("block_and_rear")
	var attacker := _add(0, INF_KIND, Vector2(500, 500), 0.0, 100, 0)
	var facing_him := _add(1, INF_KIND, Vector2(520, 500), PI, 100000, 10, {"block_chance": 0.5})
	var turned := _add(1, INF_KIND, Vector2(520, 520), 0.0, 100000, 10, {"block_chance": 0.5})
	var fired := {"block": false, "front_hit": false, "rear_hit": false, "rear_no_block": true}
	for n in 40:
		var events := _both(_strike(attacker, facing_him))
		if _count(events, Event.Kind.BLOCK, Event.Attack.MELEE) > 0: fired.block = true
		if _count(events, Event.Kind.HIT, Event.Attack.MELEE) > 0: fired.front_hit = true
		events = _both(_strike(attacker, turned))
		if _count(events, Event.Kind.BLOCK) > 0: fired.rear_no_block = false
		if _count(events, Event.Kind.HIT, Event.Attack.MELEE) > 0: fired.rear_hit = true
	_done(fired)

## The wavering attacker hits softer, the wavering target blocks worse, the spearman hits riders harder.
func _rule_modifiers() -> void:
	_begin("modifiers")
	var shaken := _add(0, INF_KIND, Vector2(500, 500), 0.0, 100, 0, {"wavering": true})
	var spear := _add(0, INF_KIND, Vector2(500, 600), 0.0, 100, 0, {"anti_cavalry": true})
	var rider := _add(1, CAVALRY_KIND, Vector2(520, 600), PI, 100000, 20, {"mounted": true, "block_chance": 0.3})
	var wavering := _add(1, INF_KIND, Vector2(520, 500), PI, 100000, 5, {"block_chance": 0.6, "wavering": true})
	var ranged := _add(0, ARCHER_KIND, Vector2(500, 700), 0.0, 100, 0, {"attack_range": 300.0})
	var ranged_own := _add(0, ARCHER_KIND, Vector2(500, 720), 0.0, 100, 0, {"attack_range": 300.0, "ranged_melee_damage": 7.0})
	var target := _add(1, INF_KIND, Vector2(520, 710), 0.0, 100000, 0)
	var fired := {"wavering_attacker": false, "wavering_block": false, "anti_cavalry": false, "ranged_fallback": false, "ranged_own": false}
	for n in 30:
		var events := _both(_strike(shaken, wavering))
		if _count(events, Event.Kind.HIT) > 0: fired.wavering_attacker = true
		if _count(events, Event.Kind.BLOCK) > 0: fired.wavering_block = true
		if _count(_both(_strike(spear, rider)), Event.Kind.HIT) > 0: fired.anti_cavalry = true
		if _count(_both(_strike(ranged, target)), Event.Kind.HIT) > 0: fired.ranged_fallback = true
		if _count(_both(_strike(ranged_own, target)), Event.Kind.HIT) > 0: fired.ranged_own = true
	_done(fired)

## Damage types against the three armour classes (DamageType), innate blunt blows and an unknown weapon type.
func _rule_armor() -> void:
	_begin("armor")
	var kinds := [["", false], ["", true], ["cut", false], ["pierce", false], ["blunt", false], ["maul", false]]
	var attackers: Array[int] = []
	for n in kinds.size():
		attackers.append(_add(0, INF_KIND, Vector2(400, 300 + n * 60), 0.0, 100, 0, {"damage_type": kinds[n][0], "blunt_melee": kinds[n][1], "pierce": 0.05 * n}))
	var targets: Array[int] = []
	for armor in [10.0, 25.0, 45.0]:
		targets.append(_add(1, INF_KIND, Vector2(420, 300), 0.0, 100000, armor, {"blunt_melee_damage_multiplier": 1.25}))
	var fired := {}
	for kind in kinds:
		for armor in [10, 25, 45]: fired["%s%s/%d" % [kind[0], "~" if kind[1] else "", armor]] = false
	for n in attackers.size():
		for t in targets.size():
			for state in [_a, _b]: # Behind the target (no block), next to it.
				state.units[targets[t]].position = state.units[attackers[n]].position + Vector2(20, 0)
			var events := _both(_strike(attackers[n], targets[t]))
			if _count(events, Event.Kind.HIT, Event.Attack.MELEE) == 1:
				fired["%s%s/%d" % [kinds[n][0], "~" if kinds[n][1] else "", int(_a.units[targets[t]].armor)]] = true
	_done(fired)

## TERRAIN.md 4.4: a blow from higher ground and against a man wading in a ford; a charge from the hill.
func _rule_terrain() -> void:
	_begin("terrain", true)
	var high := _add(0, INF_KIND, Vector2(1000, 950), 0.0, 100, 0)
	var low := _add(1, INF_KIND, Vector2(1400, 600), 0.0, 100000, 10)
	var wading := _add(0, INF_KIND, Vector2(1550, 600), 0.0, 100, 0)
	var bank := _add(1, INF_KIND, Vector2(1630, 600), 0.0, 100000, 10)
	var rider := _add(0, CAVALRY_KIND, Vector2(1000, 900), 0.0, 100, 0, {"mounted": true})
	var fired := {"higher": false, "bank": false, "charge_higher": false}
	for n in 10:
		for state in [_a, _b]:
			state.units[low].position = state.units[high].position + Vector2(400, -350)
		fired.higher = fired.higher or TerrainRules.strike_scale(_a.terrain_rules, _a.units[high].position, _a.units[low].position) > 1.0
		_both(_strike(high, low))
		for state in [_a, _b]:
			state.units[bank].position = Vector2(1630, 600)
		fired.bank = fired.bank or TerrainRules.strike_scale(_a.terrain_rules, _a.units[wading].position, _a.units[bank].position) < 1.0
		_both(_strike(wading, bank))
		for state in [_a, _b]:
			state.units[rider].velocity = Vector2(160, 0)
			state.units[rider].charge_cooldown = 0.0
			state.units[low].position = state.units[rider].position + Vector2(400, -300)
		fired.charge_higher = fired.charge_higher or TerrainRules.strike_scale(_a.terrain_rules, _a.units[rider].position, _a.units[low].position) > 1.0
		_both(func(state: State, rng: RandomNumberGenerator) -> int: return Charge.hit(state, state.units[rider], state.units[low], rng))
	_done(fired)

## Stage 1b: blows from the front, flank and rear of a formed group and of a loose charge (hit_morale_multiplier).
func _rule_morale_sectors() -> void:
	_begin("morale_sectors")
	var target := _add(1, INF_KIND, Vector2(800, 800), 0.5, 100000, 0)
	var attackers: Array[int] = []
	for angle in [PI, PI * 0.5, 0.0, -PI * 0.6]:
		attackers.append(_add(0, INF_KIND, Vector2(800, 800) + Vector2.from_angle(angle) * 25.0, 0.0, 100, 0))
	var seen := {}
	for order in [Config.ORDER_HOLD, Config.ORDER_CHARGE]:
		for state in [_a, _b]:
			state.groups[1][INF_KIND].order = order
			state.groups[1][INF_KIND].direction = PI
			state.groups[1][INF_KIND].formed = false
		for attacker in attackers:
			for n in 6:
				seen[_a.hit_morale_multiplier(_a.units[target], _a.units[attacker].position)] = true
				_both(_strike(attacker, target))
	var fired := {"front": seen.has(1.0), "flank": seen.has(Config.MORALE_FLANK_HIT_MULTIPLIER), "rear": seen.has(Config.MORALE_REAR_HIT_MULTIPLIER)}
	_done(fired)

## Charge.hit: the spearman's counter, a charge into a shield, from the flank (morale shock), the knockback, a wavering
## rider, a fleeing spearman (no counter).
func _rule_charge() -> void:
	_begin("charge")
	var riders: Array[int] = []
	for n in 5:
		riders.append(_add(0, CAVALRY_KIND, Vector2(600, 300 + n * 150), 0.0, 1000, 15, {"mounted": true, "damage": 15.0, "wavering": n == 3}))
	var spear := _add(1, INF_KIND, Vector2(630, 300), PI, 100000, 10, {"anti_cavalry": true})
	var shield := _add(1, INF_KIND, Vector2(630, 450), PI, 100000, 10, {"block_chance": 0.7, "mass": 2.0})
	var flank := _add(1, INF_KIND, Vector2(630, 600), PI * 0.5, 100000, 10)
	var shaken_target := _add(1, INF_KIND, Vector2(630, 750), PI, 100000, 10)
	var fleeing := _add(1, INF_KIND, Vector2(630, 900), PI, 100000, 10, {"anti_cavalry": true, "fleeing": true})
	var targets := [spear, shield, flank, shaken_target, fleeing]
	var fired := {"counter": false, "shield_block": false, "shock": false, "knockback": false, "no_counter": true, "charge": false}
	for n in 12:
		for k in riders.size():
			for state in [_a, _b]:
				state.units[riders[k]].velocity = Vector2(140 + n * 5, 0)
				state.units[riders[k]].charge_cooldown = 0.0
				state.units[targets[k]].position = state.units[riders[k]].position + Vector2(30, 0)
			var morale_before := _a.units[targets[k]].morale
			var events := _both(func(state: State, rng: RandomNumberGenerator) -> int: return Charge.hit(state, state.units[riders[k]], state.units[targets[k]], rng))
			if _count(events, Event.Kind.HIT, Event.Attack.COUNTER) > 0:
				fired.counter = true
				if k == 4: fired.no_counter = false
			if _count(events, Event.Kind.CHARGE) > 0: fired.charge = true
			if k == 1 and _a.units[shield].block_chance > 0.0: fired.shield_block = true
			if k == 2 and _a.units[flank].morale < morale_before: fired.shock = true
			if _a.units[targets[k]].position != _a.units[riders[k]].position + Vector2(30, 0): fired.knockback = true
	_done(fired)

## State.hurt and State.kill: the leader bond with its RNG and the reserve, a leader without a bond, a companion, the
## last stand and the fall of the player's hero, the hero's heal for a kill, a source that left the columns.
func _rule_deaths() -> void:
	_begin("deaths")
	var killer := _add(0, INF_KIND, Vector2(600, 600), 0.0, 100, 0)
	var leader := _add(1, INF_KIND, Vector2(640, 600), PI, 5, 0, {"leader": true, "leader_bond": "warband"})
	var bonded: Array[int] = []
	for n in 12:
		bonded.append(_add(1, INF_KIND, Vector2(660 + n * 12, 640), PI, 50, 0, {"leader_bond": "warband", "leader_loss_chance": 0.5}))
	var lord := _add(1, CAVALRY_KIND, Vector2(900, 600), PI, 5, 0, {"leader": true})
	var companion := _add(0, INF_KIND, Vector2(500, 600), 0.0, 5, 0, {"companion_id": "vikenty"})
	var hero := _add(0, -1, Vector2(450, 600), 0.0, 40, 0, {"hero": true, "perk_effects": {"lastStand": 0.25, "killHeal": 0.05}})
	var weak := _add(1, INF_KIND, Vector2(470, 600), PI, 3, 0)
	var shot_down := _add(1, INF_KIND, Vector2(480, 640), PI, 3, 0)
	for state in [_a, _b]:
		state.reserve[1].assign([{"type": "e1"}, {"type": "e1"}, {"type": "e1"}, {"type": "e1"}, {"type": "e1"}])
	var archers: Array[Unit] = [Unit.new(900, 0, Vector2(300, 640), 50, 0, 1), Unit.new(900, 0, Vector2(300, 640), 50, 0, 1)]
	var fired := {"bond_fell": false, "reserve": false, "global": false, "companion": false, "heal": false, "last_stand": false, "hero_down": false, "external": false}
	_both(func(state: State, rng: RandomNumberGenerator) -> int: return state.hurt(state.units[leader], 100, state.units[killer], 0.0, rng, Event.Attack.MELEE))
	var bond_downs := 0
	for n in bonded: if _a.units[n].dead: bond_downs += 1
	fired.bond_fell = bond_downs > 0 and bond_downs < bonded.size()
	fired.reserve = _a.reserve_lost[1] > 0
	var morale_before := _a.units[bonded[0]].morale
	_both(func(state: State, rng: RandomNumberGenerator) -> int: return state.hurt(state.units[lord], 100, state.units[killer], 0.0, rng, Event.Attack.MELEE))
	fired.global = _a.units[lord].dead and (_a.units[bonded[0]].dead or _a.units[bonded[0]].morale < morale_before)
	var events := _both(func(state: State, rng: RandomNumberGenerator) -> int: return state.hurt(state.units[companion], 100, state.units[weak], 0.0, rng, Event.Attack.MELEE))
	fired.companion = _a.units[companion].dead and _count(events, Event.Kind.DOWN) == 1
	_a.units[hero].hp = 10.0
	_b.units[hero].hp = 10.0
	_both(func(state: State, rng: RandomNumberGenerator) -> int: return state.hurt(state.units[weak], 100, state.units[hero], 0.0, rng, Event.Attack.MELEE))
	fired.heal = _a.units[weak].dead and _a.units[hero].hp > 10.0
	events = _both(func(state: State, rng: RandomNumberGenerator) -> int: return state.hurt(state.units[hero], 500, state.units[killer], 0.0, rng, Event.Attack.MELEE))
	fired.last_stand = _count(events, Event.Kind.LAST_STAND) == 1 and not _a.units[hero].dead
	events = _both(func(state: State, rng: RandomNumberGenerator) -> int: return state.hurt(state.units[hero], 500, state.units[killer], 0.0, rng, Event.Attack.MELEE))
	fired.hero_down = _a.units[hero].dead and _a.groups[0][INF_KIND].order == Config.ORDER_CHARGE and _a.groups[0][CAVALRY_KIND].order == Config.ORDER_CHARGE
	# An arrow of a shooter who is out of the columns: the Unit gets the kill, the side counts a missile loss.
	var left: int = archers[0].kills
	var a_archer: Unit = archers[0]
	var b_archer: Unit = archers[1]
	var dealt_a := _a.hurt(_a.units[shot_down], 100, a_archer, 0.0, _ra, Event.Attack.PROJECTILE)
	var dealt_b := _b.hurt(_b.units[shot_down], 100, b_archer, 0.0, _rb, Event.Attack.PROJECTILE)
	assert(dealt_a == dealt_b)
	_same_states(_a, _b, _ra, _rb, _label)
	assert(var_to_bytes([a_archer.kills, a_archer.morale, a_archer.hp]) == var_to_bytes([b_archer.kills, b_archer.morale, b_archer.hp]), "deaths: external source")
	fired.external = a_archer.kills == left + 1 and _a.missile_losses[1] == 1.0
	_done(fired)

## The hero's own blow (Combat.hero_strike) and charge reach the kernel through its single calls; blows on the hero with
## and without his active block.
func _rule_hero() -> void:
	_begin("hero")
	var hero := _add(0, -1, Vector2(700, 700), 0.0, 1000000, 20, {"hero": true, "damage": 30.0, "damage_type": "cut", "block_chance": 0.3})
	var enemies: Array[int] = []
	for n in 4:
		enemies.append(_add(1, INF_KIND, Vector2(730, 690 + n * 8), PI, 100000, 15, {"block_chance": 0.5}))
	var fired := {"hero_hit": false, "hero_block": false, "blocking_hit": false, "idle_hit": false, "hero_charge": false}
	for n in 30:
		for k in enemies.size():
			var events := _both(func(state: State, rng: RandomNumberGenerator) -> int: return Combat.hero_strike(state, state.units[hero], state.units[enemies[k]], k, rng))
			for event in events:
				if event.source_hero and event.kind == Event.Kind.HIT: fired.hero_hit = true
				if event.source_hero and event.kind == Event.Kind.BLOCK: fired.hero_block = true
		for state in [_a, _b]:
			state.units[hero].blocking = n % 2 == 0
		var events := _both(_strike(enemies[0], hero))
		if _count(events, Event.Kind.HIT) > 0:
			if n % 2 == 0: fired.blocking_hit = true
			else: fired.idle_hit = true
		for state in [_a, _b]:
			state.units[hero].mounted = true
			state.units[hero].velocity = Vector2(180, 0)
			state.units[hero].charge_cooldown = 0.0
			state.units[enemies[1]].position = state.units[hero].position + Vector2(28, 0)
		if _count(_both(func(state: State, rng: RandomNumberGenerator) -> int: return Charge.hit(state, state.units[hero], state.units[enemies[1]], rng)), Event.Kind.CHARGE) > 0:
			fired.hero_charge = true
		for state in [_a, _b]:
			state.units[hero].mounted = false
			state.units[hero].velocity = Vector2.ZERO
	_done(fired)

## Arrows stay GDScript's until part 6b, but their block (the shield wall of #333 included) and hurt go to the kernel.
func _rule_arrows() -> void:
	_begin("arrows", true)
	var archer := _add(0, ARCHER_KIND, Vector2(500, 600), 0.0, 100, 0, {"attack_range": 400.0})
	var walled := _add(1, INF_KIND, Vector2(800, 600), PI, 100000, 10, {"shield_block": 0.3, "block_chance": 0.2})
	var open := _add(1, ARCHER_KIND, Vector2(800, 700), PI, 100000, 5, {"block_chance": 0.2})
	var in_forest := _add(1, CAVALRY_KIND, Vector2(800, 1100), PI, 100000, 5, {"mounted": true})
	for state in [_a, _b]:
		state.groups[1][INF_KIND].wall = true
	var fired := {"wall": false, "arrow_block": false, "arrow_hit": false, "forest": false}
	for n in 40:
		for target in [walled, open, in_forest]:
			var events := _both(func(state: State, rng: RandomNumberGenerator) -> int:
				var source: Unit = state.units[archer]
				var shot := {"side": 0, "source": source, "origin": source.position - Vector2(0, 14), "impact": state.units[target].position,
					"damage": 9.0, "pierce": 0.1, "damage_type": "pierce" if n % 2 else "", "throwing": false, "crossbow": false, "time": 1.0, "duration": 1.0}
				return Combat.arrow_hit(state, shot, state.units[target], rng))
			if _count(events, Event.Kind.BLOCK, Event.Attack.PROJECTILE) > 0:
				fired.arrow_block = true
				if target == walled: fired.wall = true
			if _count(events, Event.Kind.HIT, Event.Attack.PROJECTILE) > 0: fired.arrow_hit = true
			if target == in_forest and _count(events, Event.Kind.PROJECTILE_MISSED) > 0: fired.forest = true
	_done(fired)

static func _terrain_grid(arena: Vector2):
	var grid = TerrainGrid.create(arena)
	for y in grid.height:
		for x in grid.width:
			var center: Vector2 = grid.cell_center(x, y)
			var k: int = y * grid.width + x
			if center.y > 1000.0: grid.cover[k] = TerrainGrid.Cover.FOREST
			if center.x >= 1500.0 and center.x < 1600.0 and center.y <= 1000.0:
				grid.cover[k] = TerrainGrid.Cover.FORD if center.y < 700.0 else TerrainGrid.Cover.WATER
			var d := center.distance_to(Vector2(1000, 950)) / 450.0
			grid.elevation[k] = clampi(roundi(220.0 * exp(-d * d * 2.0)), 0, 255)
	return grid

# --- Battles: GDScript movement and combat against the native batch, every tick ---

func _battle(scenario: String) -> void:
	var setup = load("res://content/scenarios/demo_battle.tres").to_setup()
	setup.companion_profiles.clear()
	setup.hero_profile.clear()
	setup.siege = scenario == "siege"
	var ticks := 900
	match scenario:
		"clash":
			setup.player_army.assign([{"type": "n1", "n": 40}, {"type": "n2s", "n": 16}, {"type": "n2a", "n": 16}, {"type": "n3c", "n": 18}])
			setup.enemy_army.assign([{"type": "k1", "n": 40}, {"type": "k2a", "n": 16}, {"type": "k2c", "n": 24}])
		"hero_falls":
			setup.player_army.assign([{"type": "n1", "n": 20}, {"type": "n2a", "n": 8}])
			setup.enemy_army.assign([{"type": "e1", "n": 40}, {"type": "e3c", "n": 16}])
			ticks = 600
		"siege":
			setup.player_army.assign([{"type": "n1", "n": 40}, {"type": "n2a", "n": 12}])
			setup.enemy_army.assign([{"type": "e1", "n": 24}, {"type": "e2a", "n": 12}])
			ticks = 1500
		"large":
			setup.player_army.assign([{"type": "n1", "n": 160}, {"type": "n2a", "n": 60}, {"type": "n3c", "n": 50}])
			setup.enemy_army.assign([{"type": "e1", "n": 160}, {"type": "e2a", "n": 60}, {"type": "e3c", "n": 50}])
			ticks = 900
	var a := Factory.create(setup, _catalog, null, null, null, Contacts.create())
	var b := Factory.create(setup, _catalog, null, null, null, Contacts.create(), Movement.create(), NativeColumns.create())
	var c = Factory.create(setup, _catalog, null, null, null, Contacts.create(), Movement.create()) if scenario == "hero_falls" else null
	assert(a != null and b != null and not a._state.movement_solver.is_valid() and b._state.native_combat())
	var sessions := [a, b, c] if c != null else [a, b]
	for battle in sessions:
		_prepare(scenario, battle)
	var fired := {"melee_hit": false, "melee_block": false, "counter": false, "charge": false, "down": false, "shot": false}
	for key in BATTLES[scenario]: fired[key] = false
	var parted := false
	var hero_tick := -1
	for tick in ticks:
		if scenario == "siege" and tick == 300:
			for battle in sessions: battle._state.wall.open_main_gate()
		if scenario == "clash" and tick == 500:
			# A handful of the enemy run for the edge of the field and leave it (a GONE record of the kernel).
			for battle in sessions:
				var fled := 0
				for unit in battle._state.active_units:
					if unit.side == 1 and not unit.dead and not unit.hero and fled < 6:
						unit.fleeing = true
						unit.position = Vector2(battle._state.arena_size.x - 20.0, unit.position.y)
						fled += 1
		var orders_before: String = a._state.groups[0][INF_KIND].order
		for battle in sessions:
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
		if c != null:
			c.take_events()
			if c._state.motion.positions.to_byte_array() != a._state.motion.positions.to_byte_array() or c._state.motion.integer_fields.to_byte_array() != a._state.motion.integer_fields.to_byte_array():
				parted = true
		for event in events:
			match event.kind:
				Event.Kind.HIT:
					if event.attack == Event.Attack.MELEE: fired.melee_hit = true
					if event.attack == Event.Attack.COUNTER: fired.counter = true
					if scenario == "siege" and event.source_id < 0 and event.attack == Event.Attack.NONE: fired.siege_hit = true
				Event.Kind.BLOCK:
					if event.attack == Event.Attack.MELEE: fired.melee_block = true
				Event.Kind.CHARGE: fired.charge = true
				Event.Kind.DOWN:
					fired.down = true
					if scenario == "hero_falls" and event.target_hero and event.attack != Event.Attack.NONE:
						fired.hero_blow = true
						hero_tick = tick
				Event.Kind.SHOT: fired.shot = true
				Event.Kind.STONE_LANDED, Event.Kind.OIL_POURED: if fired.has("oil_or_stone"): fired.oil_or_stone = true
		if fired.has("swing") and b._state.native_movement_steps > 0:
			for unit in a._state.active_units:
				if unit.ai_windup >= 0.0: fired.swing = true
		if fired.has("gone"):
			for unit in a._state.units:
				if unit.gone: fired.gone = true
		if tick == hero_tick and orders_before != Config.ORDER_CHARGE and a._state.groups[0][INF_KIND].order == Config.ORDER_CHARGE:
			fired.orders = true
		if fired.has("parted") and hero_tick >= 0 and tick <= hero_tick + 1 and parted:
			fired.parted = true
	for key in BATTLES[scenario]:
		assert(fired[key], "%s: the rule %s must decide something: %s" % [scenario, key, fired])
	print("  battle %s: %s" % [scenario, fired])

func _prepare(scenario: String, battle) -> void:
	var state = battle._state
	match scenario:
		"clash", "large", "siege":
			battle.issue_order("charge", Vector2.ZERO, 3)
		"hero_falls":
			# The hero stands alone in front of a charging enemy, his men hold. More of his men join behind him, in rows
			# after the hero's: the reference plans them with the charge order the hero's fall gives.
			assert(ArmyBuilder.spawn(state, 0, [{"type": "n1", "n": 12}], state.side_factions[0], _catalog, battle._rng, 64))
			for group in state.groups[0]:
				group.order = Config.ORDER_HOLD
				group.center = Vector2(600, group.center.y)
				group.layout()
				for unit in group.units:
					unit.position = group.slot_position(unit, state.arena_size)
			for group in state.groups[1]:
				group.order = Config.ORDER_CHARGE
			battle._hero.position = Vector2(1100, state.groups[1][INF_KIND].center.y)
			battle._hero.max_hp = 60.0
			battle._hero.hp = 60.0
