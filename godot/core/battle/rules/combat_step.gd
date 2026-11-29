extends RefCounted
const Config = preload("res://core/battle/config.gd")
const Event = preload("res://core/battle/combat_event.gd")
const State = preload("res://core/battle/model/state.gd")
const Unit = preload("res://core/battle/model/unit.gd")
const Combat = preload("res://core/battle/rules/combat.gd")
const Targeting = preload("res://core/battle/rules/targeting.gd")
const SpatialIndex = preload("res://core/battle/rules/spatial_index.gd")
const TerrainRules = preload("res://core/battle/rules/terrain_rules.gd")

static func step(battle: State, dt: float, rng: RandomNumberGenerator, index: SpatialIndex = null) -> void:
	if dt <= 0.0:
		return
	if index == null and battle.active_units.size() >= Config.SPATIAL_MIN_UNITS:
		index = SpatialIndex.new(battle.active_units, battle.arena_size, battle.motion)
	for unit: Unit in battle.active_units:
		if unit.dead or unit.gone or unit.fleeing or unit.hero:
			continue
		unit.attack_cooldown -= dt
		var target: Unit = Targeting.current(battle, unit) if unit.ai_mode != Config.AI_MODE_UNASSIGNED else Targeting.nearest_enemy(battle, unit, index)
		var distance := unit.position.distance_to(target.position) if target != null else INF
		advance_unit(battle, unit, target, distance, dt, rng)
	resolve_projectiles(battle, dt, rng)

## Called by Movement after steering and before changing this unit's position.
## The standalone step() above keeps rule-level tests able to exercise attacks without movement.
static func advance_unit(battle: State, unit: Unit, target: Unit, distance: float, dt: float, rng: RandomNumberGenerator) -> void:
	if unit.dead or unit.gone or unit.fleeing or unit.hero:
		return
	if target != null and unit.attack_cooldown <= 0.0:
		if unit.ai_mode == Config.AI_MODE_UNASSIGNED:
			# Existing test-only units have no AI plan; preserve their old direct attack path.
			if unit.attack_range > 0.0 and distance <= unit.attack_range and unit.velocity.length() < Config.SHOOT_MOVE_SPEED_LIMIT:
				battle.launch_projectile(Combat.shoot(unit, target, rng))
				unit.attack_cooldown = unit.attack_interval
			elif distance <= unit.collision_radius + target.collision_radius + unit.melee_reach:
				Combat.strike(battle, unit, target, rng)
				unit.attack_cooldown = unit.attack_interval
		elif unit.ai_mode == Config.AI_MODE_MELEE and distance <= unit.collision_radius + target.collision_radius + unit.melee_reach and unit.ai_windup < 0.0:
			unit.ai_windup = Config.AI_MELEE_WINDUP_SECONDS
			unit.ai_wind_target_handle = target.unit_handle
			unit.attack_cooldown = unit.attack_interval * rng.randf_range(Config.AI_MELEE_COOLDOWN_MIN, Config.AI_MELEE_COOLDOWN_MAX)
		elif unit.attack_range > 0.0 and _can_shoot(unit, distance, TerrainRules.range_scale(battle.terrain_rules, unit.position, target.position)):
			battle.launch_projectile(Combat.shoot(unit, target, rng))
			unit.attack_cooldown = unit.attack_interval * rng.randf_range(Config.AI_SHOOT_COOLDOWN_MIN, Config.AI_SHOOT_COOLDOWN_MAX)
	if unit.ai_mode != Config.AI_MODE_UNASSIGNED:
		_advance_wind(battle, unit, dt, rng)

## ADR-027: the native movement batch resolves blows and swings itself and yields only a shot (part 6b moves it): the
## shooting branch of advance_unit, after which the kernel goes on with the swing.
static func shoot_unit(battle: State, unit: Unit, target: Unit, rng: RandomNumberGenerator) -> void:
	battle.launch_projectile(Combat.shoot(unit, target, rng))
	unit.attack_cooldown = unit.attack_interval * rng.randf_range(Config.AI_SHOOT_COOLDOWN_MIN, Config.AI_SHOOT_COOLDOWN_MAX)

static func resolve_projectiles(battle: State, dt: float, rng: RandomNumberGenerator, use_spatial: bool = true) -> void:
	if dt <= 0.0:
		return
	# Build only when a projectile actually lands, after movement/contact corrections.
	# Reusing the pre-movement target grid would miss units pushed across cell boundaries.
	var index: SpatialIndex = null
	var hit_radius := Config.PROJECTILE_HIT_PADDING
	var batches: Array = []
	var batch_index := 0
	var native_queries := use_spatial and battle.column_backend != null and battle.active_units.size() >= Config.SPATIAL_MIN_UNITS
	if native_queries:
		var impacts := PackedVector2Array()
		for i in range(battle.projectiles.size() - 1, -1, -1):
			var shot: Dictionary = battle.projectiles[i]
			if shot.time + dt >= shot.duration: impacts.append(shot.impact)
		if not impacts.is_empty(): batches = battle.column_backend.projectile_candidates(battle.motion, impacts, battle.arena_size, Config.PROJECTILE_HIT_PADDING, Config.PROJECTILE_HIT_HEIGHT, Config.SPATIAL_CELL_SIZE)
	elif use_spatial and battle.active_units.size() >= Config.SPATIAL_MIN_UNITS:
		for shot in battle.projectiles:
			if shot.time + dt >= shot.duration:
				if battle.projectile_index == null:
					battle.projectile_index = SpatialIndex.new(battle.active_units, battle.arena_size, battle.motion)
				else:
					battle.projectile_index.synchronize()
				index = battle.projectile_index
				for unit in battle.active_units: hit_radius = maxf(hit_radius, unit.collision_radius + Config.PROJECTILE_HIT_PADDING)
				break
	battle.hold_combat_groups(true)
	for i in range(battle.projectiles.size() - 1, -1, -1):
		var shot: Dictionary = battle.projectiles[i]
		shot.time += dt
		if shot.time < shot.duration:
			continue
		battle.projectiles.remove_at(i)
		var victim: Unit = null
		var closest := INF
		var candidates := battle.projectile_candidates
		if native_queries:
			candidates.assign(batches[batch_index])
			batch_index += 1
		elif index != null:
			index.nearby_into(shot.impact + Vector2(0.0, Config.PROJECTILE_HIT_HEIGHT), hit_radius, 0, candidates)
		elif not native_queries:
			candidates.clear()
			for unit_index in battle.active_units.size(): candidates.append(unit_index)
		for unit_index in candidates:
			var unit: Unit = battle.active_units[unit_index]
			if unit.side == shot.side or unit.dead or unit.gone:
				continue
			var distance: float = (unit.position - Vector2(0.0, Config.PROJECTILE_HIT_HEIGHT)).distance_to(shot.impact)
			if distance < unit.collision_radius + Config.PROJECTILE_HIT_PADDING and distance < closest:
				victim = unit
				closest = distance
		if victim != null:
			Combat.arrow_hit(battle, shot, victim, rng)
		else:
			battle.record_notice(Event.Kind.PROJECTILE_MISSED, {
				"position": shot.impact, "trajectory": shot.impact - shot.origin, "throwing": shot.get("throwing", false),
			})
	battle.hold_combat_groups(false)

## `range_scale`: the terrain's multiplier of the range (TerrainRules.range_scale), as in AiDecision.plan_into.
static func _can_shoot(unit: Unit, distance: float, range_scale := 1.0) -> bool:
	if unit.attack_range <= 0.0 or distance >= unit.attack_range * range_scale:
		return false
	if unit.ai_mode == Config.AI_MODE_SKIRMISH:
		return true
	return (unit.ai_mode == Config.AI_MODE_SHOOT or unit.ai_mode == Config.AI_MODE_SHOOT_SLOT) and unit.velocity.length() < Config.SHOOT_MOVE_SPEED_LIMIT

static func _advance_wind(battle: State, unit: Unit, dt: float, rng: RandomNumberGenerator) -> void:
	if unit.ai_windup < 0.0:
		return
	unit.ai_windup -= dt
	if unit.ai_windup >= 0.0:
		return
	var target := battle.unit_for(unit.ai_wind_target_handle)
	if target != null and not target.dead and not target.gone and unit.position.distance_to(target.position) < unit.collision_radius + target.collision_radius + unit.melee_reach + Config.AI_WIND_HIT_EXTRA_REACH:
		Combat.strike(battle, unit, target, rng)
	unit.ai_wind_target_handle = 0
