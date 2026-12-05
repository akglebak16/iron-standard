extends RefCounted

const Damage = preload("res://core/battle/rules/damage.gd")
const Block = preload("res://core/battle/rules/block.gd")
const Group = preload("res://core/battle/model/group.gd")
const Config = preload("res://core/battle/config.gd")
const Unit = preload("res://core/battle/model/unit.gd")
const SiegeWall = preload("res://core/battle/model/siege_wall.gd")
const SiegeDefense = preload("res://core/battle/model/siege_defense.gd")
const Plant = preload("res://core/battle/model/plant.gd")
const TerrainGrid = preload("res://core/battle/model/terrain_grid.gd")
const Event = preload("res://core/battle/combat_event.gd")
const Equipment = preload("res://core/equipment/config.gd")
const SpatialIndex = preload("res://core/battle/rules/spatial_index.gd")
const ArenaLayout = preload("res://core/battle/rules/arena_layout.gd")
const CollisionGrid = preload("res://core/battle/rules/collision_grid.gd")
const PhaseProfiler = preload("res://runtime/diagnostics/phase_profiler.gd")
const MotionStore = preload("res://core/battle/model/unit_columns.gd")
const StaticObstacleIndex = preload("res://runtime/spatial/static_obstacle_index.gd")
const GenerationHandles = preload("res://runtime/simulation/generation_handles.gd")
const DecisionTrace = preload("res://core/battle/simulation/ai/decision_trace.gd")
const BLUNT_LOOK_WEAPONS := ["club", "mace"]
## ADR-027: records of the native combat kernel (combat_kernel.hpp, CombatKernel): integers [kind, attack, target row,
## source row, amount, flags] and reals [target x, y, source x, y, block angle, block contact, target facing]. Kinds below
## 100 are Event.Kind; the others are bookkeeping of State without an event. A source row of -2 - n is the shooter of
## an arrow out of the columns, units[n]. PROJECTILE_MISSED (part 6b) has no rows: reals [impact x, y, trajectory x, y].
const RECORD_INTEGERS := 6
const RECORD_REALS := 7
const RECORD_GONE := 100
const RECORD_BOND_RESERVE := 101
const RECORD_NO_RANDOM := 102
const RECORD_LETHAL := 1
const RECORD_SOURCE := 2
const RECORD_SOURCE_ALIVE := 4
const RECORD_LEADER := 8
const RECORD_THROWING := 16
## combat_projectiles flags (combat_kernel.hpp, CombatKernel::ShotFlag).
const SHOT_THROWING := 1
const SHOT_CROSSBOW := 2
const SHOT_SOURCE_ALIVE := 4

var wall: SiegeWall
var siege_defense: SiegeDefense
var plants: Array[Plant] = []
var trunks: Array[Plant] = []
var siege_skill := 0.0

## Append-only outcome history. Hot systems iterate active_units instead.
var units: Array[Unit] = []
var active_units: Array[Unit] = []
var _visible_units: Array[Unit] = []
var retired_render_units: Array[Unit] = []
## Above this many removals a list is compacted in one pass rather than shifted per removal (#322).
const BULK_DROP := 32
## Named casualties who left the field after their row retired; the next compaction hides them (ADR-013).
var _gone_named: Array[Unit] = []
var pending_retirements := 0
var _next_unit_id := 0
var handles := GenerationHandles.new()
var profiler := PhaseProfiler.new()
## Phase workspaces belong to this battle; differential tests may disable its index.
var use_spatial_index := true
var movement_index: SpatialIndex
var projectile_index: SpatialIndex
var collision_grid: CollisionGrid
var collision_candidates: Array[int] = []
var projectile_candidates: Array[int] = []
var motion := MotionStore.new()
## Optional batch port injected by composition. The reference solver needs no engine adapter.
var contact_solver := Callable()
var movement_solver := Callable()
var native_movement_steps := 0
var native_movement_failures := 0
var native_movement_interactions := 0
var column_backend: RefCounted
var native_contact_steps := 0
var native_contact_failures := 0
var _contact_geometry: Dictionary = {}
var _contact_revision := -1
var _contact_wall: SiegeWall
var _contact_wall_revision := -1
var _contact_arena := Vector2.ZERO
var _contact_wall_shape := Vector2.INF
var static_obstacles := StaticObstacleIndex.new()
var terrain := TerrainGrid.new() # TERRAIN.md 3.4: cover and height per cell; set by the factory (stage Р0б).
## The grid the terrain rules read (rules/terrain_rules.gd, stage Р1а), or null on an open, flat field: there the rules
## are skipped and the battle is bit for bit the one without terrain. set_terrain() keeps both in step.
var terrain_rules: TerrainGrid = null
## The grid for the native movement kernel (Movement._step_batch context), built once in set_terrain(); empty without rules.
var terrain_context := {}
var terrain_template := "open" # data/terrain_templates.gd: the template the field was filled by.
## Stage Р3: the static terrain layer of the field assessment (simulation/ai/field_assessment.gd survey), for the grid
## it was made from; built with the field by the factory, or on the first assessment after set_terrain().
var terrain_survey := {}
var terrain_survey_grid: TerrainGrid = null
var arena_size := Config.ARENA_SIZE
var groups: Array = []
## The arrows in flight of the reference (Combat.shoot dictionaries). With the native combat kernel they live in its
## column store instead (ADR-027, part 6b), and this stays empty: read them through projectile_views().
var projectiles: Array = []
var starting_units := [0, 0]
var morale_timer := 0.0
var formation_timer := 0.0
var siege_alerted := false
## Figures above the cap that enter later in waves (browser B.reserve / B.cap / B.resDead).
var reserve: Array = [[], []]
var reserve_definitions: Dictionary = {}
var side_factions := ["", ""]
var reserve_caps := [0, 0]
var reserve_lost := [0, 0]
var active_counts := [0, 0] # Combat-ready units at the latest morale check.
var missile_losses := [0.0, 0.0] # Fighters lost to missiles, decayed over AI_MISSILE_LOSS_MEMORY_SECONDS by tactics.
var ai_scan_timers := [0.0, 0.0, 0.0] # per command (#243)
# Formation centre fitted to each group at the start of the GDScript movement tick (side * 3 + kind), the anchor
# of the charge leash; Vector2.INF without ready fighters. The native kernel keeps its own copy.
# Per group, command * 3 + kind: the player, the enemy, the player's allies (#243).
var formation_centers := PackedVector2Array([Vector2.INF, Vector2.INF, Vector2.INF, Vector2.INF, Vector2.INF, Vector2.INF, Vector2.INF, Vector2.INF, Vector2.INF])
## Observation port (ADR-022): brains write decision records here only while the session traces them.
## No rule reads it; it is not part of snapshots or results.
var ai_trace: DecisionTrace = null
## Field assessment (simulation/ai/field_assessment.gd) of the latest morale check, kept for the commanders (stage 1g,
## DESIGN.md 4.2.2): they read it instead of a pass of their own over the fighters. Empty before the first check;
## assessment_serial counts the checks. Nothing but the commanders reads it, so the reference battle stays the same.
var assessment: Dictionary = {}
var assessment_serial := 0
## Per command (the player's side, the enemy, the allies): the commander's plan and tasks (commander.gd), created by the
## commander on its first step; null for a command no commander leads. A battle is never saved mid-fight.
var commanders: Array = [null, null, null]
var _events: Array[Dictionary] = []
## ADR-027: the number of each leader bond in the LEADER_BOND column, from 1; 0 is no bond.
var _bond_numbers := {}

func contact_geometry() -> Dictionary:
	var wall_shape := Vector2(wall.x, wall.half_width) if wall != null else Vector2.INF
	var wall_revision := wall.revision if wall != null else -1
	if _contact_revision == static_obstacles.revision and _contact_wall == wall and _contact_wall_shape == wall_shape and _contact_wall_revision == wall_revision and _contact_arena == arena_size and not _contact_geometry.is_empty():
		return _contact_geometry
	var positions := PackedVector2Array()
	var radii := PackedFloat64Array()
	for trunk in trunks:
		positions.append(trunk.position)
		radii.append(trunk.trunk_radius)
	_contact_geometry = {
		"parameters": PackedFloat64Array([arena_size.x, arena_size.y, CollisionGrid.PAD, CollisionGrid.CELL,
			Config.CONTACT_QUERY_SLACK, Config.MIN_COLLISION_DISTANCE, Config.FRIEND_COLLISION_PUSH, Config.ENEMY_COLLISION_PUSH,
			Config.FIELD_LEFT_RIGHT_MARGIN, Config.FIELD_TOP_MARGIN, Config.FIELD_BOTTOM_MARGIN,
			wall.x if wall != null else INF, wall.half_width if wall != null else 0.0,
			Config.SIEGE_WALL_RADIUS_PADDING, Config.SIEGE_GAP_RADIUS_PADDING]),
		"positions": positions, "radii": radii,
		"gaps": PackedVector2Array(wall.gaps()) if wall != null else PackedVector2Array(),
	}
	_contact_revision = static_obstacles.revision
	_contact_wall = wall
	_contact_wall_shape = wall_shape
	_contact_wall_revision = wall_revision
	_contact_arena = arena_size
	return _contact_geometry

func set_terrain(grid: TerrainGrid) -> void:
	terrain = grid
	grid.refresh()
	terrain_rules = null if grid.is_open() else grid
	terrain_context = {}
	if terrain_rules != null:
		terrain_context = {"terrain_cover": grid.cover, "terrain_height": grid.elevation, "terrain_width": grid.width,
			"terrain_relief": grid.relief, "terrain_speed": PackedFloat64Array(Config.TERRAIN_COVER_SPEED)}

func set_plants(layout: Array[Plant]) -> void:
	plants = layout
	trunks.assign(plants.filter(func(plant: Plant): return plant.trunk_radius > 0.0))
	var positions := PackedVector2Array()
	var radii := PackedFloat64Array()
	for trunk in trunks:
		positions.append(trunk.position)
		radii.append(trunk.trunk_radius)
	static_obstacles.rebuild(positions, radii)

func record_notice(kind: Event.Kind, details: Dictionary = {}) -> void:
	var notice := {"kind": kind}
	notice.merge(details)
	_events.append(notice)

func record_unit_notice(kind: Event.Kind, unit: Unit) -> void:
	record_notice(kind, {"side": unit.side, "target_id": unit.id, "target_name": unit.name, "position": unit.position})

func launch_projectile(shot: Dictionary) -> void:
	if native_combat():
		# ADR-027, part 6b: a shot GDScript made (the hero, the movement without the native batch) joins the kernel's arrows.
		var source: Unit = shot.get("source")
		var call := PackedFloat64Array([-1, -1, 0, 0, 0, shot.side, shot.origin.x, shot.origin.y, shot.impact.x, shot.impact.y,
			shot.damage, shot.pierce, Unit.damage_type_number(shot.get("damage_type", "")), float(shot.get("throwing", false)),
			float(shot.get("crossbow", false)), shot.time, shot.duration])
		if source != null:
			_put_source(call, 0, source)
			call[1] = source.history_index
		if column_backend.combat_launch(motion, call):
			record_event(Event.Kind.SHOT, source, null, Event.Attack.PROJECTILE)
			return
		push_error("The native combat kernel rejected a shot")
	projectiles.append(shot)
	record_event(Event.Kind.SHOT, shot.source, null, Event.Attack.PROJECTILE)

## The arrows in flight for the view: origin, impact, flight progress, thrown, crossbow.
func projectile_views() -> Array[Dictionary]:
	var shots: Array[Dictionary] = []
	if native_combat():
		var pool: Array = column_backend.combat_projectiles()
		var origins: PackedVector2Array = pool[0]
		var impacts: PackedVector2Array = pool[1]
		var times: PackedFloat64Array = pool[2]
		var flags: PackedInt64Array = pool[3]
		for k in origins.size():
			var shot_flags := flags[k * 5 + 4]
			shots.append({"origin": origins[k], "impact": impacts[k], "progress": clampf(times[k * 4] / times[k * 4 + 1], 0.0, 1.0),
				"throwing": shot_flags & SHOT_THROWING != 0, "crossbow": shot_flags & SHOT_CROSSBOW != 0})
		return shots
	for shot in projectiles:
		shots.append({"origin": shot.origin, "impact": shot.impact, "progress": clampf(shot.time / shot.duration, 0.0, 1.0), "throwing": shot.throwing, "crossbow": shot.crossbow})
	return shots

## ADR-027, part 6b: CombatStep.resolve_projectiles over the arrows of the combat kernel, nothing while it holds none. A
## rejection is an error: the arrows cannot go back to the reference.
func native_resolve_projectiles(dt: float, rng: RandomNumberGenerator, use_spatial: bool) -> void:
	if column_backend.combat_projectile_count() == 0:
		return
	var frames := PackedFloat64Array()
	for command_groups in groups:
		for group: Group in command_groups:
			frames.append(float(group.order == Config.ORDER_CHARGE))
			frames.append(float(group.formed))
			frames.append(group.direction)
			frames.append(float(group.wall))
	var gaps := PackedVector2Array(wall.gaps()) if wall != null else PackedVector2Array()
	var call := PackedFloat64Array([dt, float(use_spatial), arena_size.x, arena_size.y, float(wall != null), wall.x if wall != null else 0.0, siege_skill])
	if not column_backend.combat_resolve(motion, frames, terrain_context, gaps, rng, call):
		push_error("The native combat kernel rejected the arrows")
		return
	take_combat_records()

func record_event(kind: Event.Kind, target: Unit, source: Unit = null, attack: Event.Attack = Event.Attack.NONE, amount: int = 0, contact_offset: Vector2 = Vector2.ZERO) -> void:
	_append_event(kind, target, source, attack, amount, contact_offset, target.position, target.hp <= 0.0,
		source != null and not source.dead, target.leader, source.position if source != null else Vector2.ZERO, target.facing)

## The event of a blow from what changes during a tick, read at the moment of the event: by record_event now, or by the
## native combat kernel into its records (ADR-027). The rest of the target and the source does not change in a battle.
func _append_event(kind: int, target: Unit, source: Unit, attack: int, amount: int, contact_offset: Vector2, position: Vector2, lethal: bool, source_alive: bool, leader: bool, source_position: Vector2, facing: float) -> void:
	var event := {
		"kind": kind, "attack": attack, "amount": amount,
		"position": position, "contact_offset": contact_offset, "target_id": target.id,
		"target_hero": target.hero, "target_companion": target.companion,
		"target_leader": leader, "target_name": target.name,
		"target_side": target.side, "target_bonded": not target.leader_bond.is_empty(),
		"source_hero": source != null and source.hero,
		"source_id": source.id if source != null else -1,
		"source_alive": source_alive,
		"impact_style": target.impact_style,
		"damage_fraction": float(amount) / maxf(target.max_hp, 1.0),
		"lethal": lethal,
		"impact_direction": Vector2.ZERO if source == null else position - source_position,
	}
	if kind == Event.Kind.DOWN:
		event.melee_impact = _melee_impact(attack, source)
		event.target_visual = {
			"look": target.appearance.duplicate(true), "side": target.side, "faction": target.faction,
			"mounted": target.mounted, "facing": facing, "hero": target.hero, "companion": target.companion,
			"id": target.id, "position": position, "radius": target.collision_radius,
			"dead": true, "gone": false, "speed": 0.0, "windup": -1.0, "blocking": false,
			"fleeing": false, "leader": leader, "group_kind": target.group_kind, "health_fraction": 0.0,
		}
	_events.append(event)

static func _melee_impact(attack: Event.Attack, source: Unit) -> Event.MeleeImpact:
	if attack != Event.Attack.MELEE:
		return Event.MeleeImpact.NONE
	if source != null:
		match source.damage_type:
			Equipment.DAMAGE_TYPE_BLUNT: return Event.MeleeImpact.BLUNT
			Equipment.DAMAGE_TYPE_PIERCE: return Event.MeleeImpact.PIERCE
			"":
				if source.weapon_kind in BLUNT_LOOK_WEAPONS:
					return Event.MeleeImpact.BLUNT
	return Event.MeleeImpact.CUT

func take_events() -> Array[Dictionary]:
	var batch := _events
	_events = []
	return batch

## Groups per command: [player, enemy] and, with `allies`, the allied command on the player's side (#243), which
## stands on the flank away from the player's cavalry.
func setup_groups(cavalry_flank: int = 1, allies: bool = false) -> void:
	groups.clear()
	for side in 2:
		var forward := -1.0 if side == 1 else 1.0
		var facing := PI if side == 1 else 0.0
		var front := ArenaLayout.front_x(arena_size)
		var x := arena_size.x - front if side == 1 else front
		var center_y := ArenaLayout.center_y(arena_size)
		var grow := ArenaLayout.scale(arena_size) # (1, 1) on the base field: the browser numbers stay exact.
		groups.append([
			Group.new(side, Config.GROUP_INFANTRY, Vector2(x, center_y), facing),
			Group.new(side, Config.GROUP_ARCHERS, Vector2(x - forward * Config.ARCHER_REAR_OFFSET * grow.x, center_y), facing),
			Group.new(side, Config.GROUP_CAVALRY, Vector2(x - forward * Config.CAVALRY_REAR_OFFSET * grow.x, center_y + cavalry_flank * Config.CAVALRY_FLANK_OFFSET * grow.y), facing),
		])
	if allies:
		var front := ArenaLayout.front_x(arena_size)
		var grow := ArenaLayout.scale(arena_size)
		var ally_y := ArenaLayout.center_y(arena_size) - cavalry_flank * Config.ALLY_FLANK_OFFSET * grow.y
		groups.append([
			Group.new(0, Config.GROUP_INFANTRY, Vector2(front, ally_y), 0.0),
			Group.new(0, Config.GROUP_ARCHERS, Vector2(front - Config.ARCHER_REAR_OFFSET * grow.x, ally_y), 0.0),
			Group.new(0, Config.GROUP_CAVALRY, Vector2(front - Config.CAVALRY_REAR_OFFSET * grow.x, ally_y - cavalry_flank * Config.CAVALRY_FLANK_OFFSET * 0.5 * grow.y), 0.0),
		])

## The group a fighter stands in: the groups of its command (#243), by its kind.
func group_of(unit: Unit) -> Group:
	return groups[unit.command][unit.group_kind]

## Groups of the other side as seen by `command`: the enemy sees the player's and the allied groups.
func foe_groups(command: int) -> Array:
	if command == Config.COMMAND_ENEMY:
		return groups[0] + groups[Config.COMMAND_ALLY] if groups.size() > Config.COMMAND_ALLY else groups[0]
	return groups[Config.COMMAND_ENEMY]

## The side a command fights on.
static func side_of(command: int) -> int:
	return 1 if command == Config.COMMAND_ENEMY else 0

func has_allies() -> bool:
	return groups.size() > Config.COMMAND_ALLY

func add_grouped_unit(unit: Unit, kind: int) -> void:
	if unit == null or kind < 0 or kind >= Config.GROUP_KINDS or groups.is_empty(): return
	if not add_unit(unit): return
	unit.group_kind = kind
	groups[unit.command][kind].units.append(unit)
	groups[unit.command][kind].enlist(unit)

func place_units() -> void:
	for side_groups in groups:
		for group in side_groups:
			group.layout(true)
			for unit in group.active_units():
				unit.position = group.slot_position(unit, arena_size)

func give_order(order: String, point: Vector2, selection: int = Config.ALL_GROUPS) -> bool:
	if not order in [Config.ORDER_HOLD, Config.ORDER_FOLLOW, Config.ORDER_CHARGE, Config.ORDER_RETREAT] or selection < 0 or selection > Config.ALL_GROUPS:
		return false
	var foe := centroid(1)
	var changed := false
	for group in groups[0]:
		if selection != Config.ALL_GROUPS and group.kind != selection or not group.has_active_units():
			continue
		changed = true
		if order == Config.ORDER_HOLD:
			group.order = Config.ORDER_HOLD
			group.center = point
			if selection == Config.ALL_GROUPS:
				var face: float = (foe - point).angle() if foe != Vector2.INF else 0.0
				group.center -= Vector2(cos(face), sin(face)) * (Config.HOLD_ARCHER_OFFSET if group.kind == Config.GROUP_ARCHERS else 0.0)
				group.center += Vector2(sin(face), -cos(face)) * (Config.HOLD_CAVALRY_OFFSET if group.kind == Config.GROUP_CAVALRY else 0.0)
			if foe != Vector2.INF:
				group.direction = (foe - group.center).angle()
			group.layout()
		elif order == Config.ORDER_RETREAT:
			group.order = Config.ORDER_HOLD
			group.backing = true
			var face: float = (foe - group.center).angle() if foe != Vector2.INF else 0.0
			group.center = (group.centroid() - Vector2(cos(face), sin(face)) * Config.RETREAT_DISTANCE).clamp(Vector2.ONE * Config.RETREAT_EDGE, arena_size - Vector2.ONE * Config.RETREAT_EDGE)
			group.layout()
		else:
			group.order = order
			if order == Config.ORDER_FOLLOW:
				group.layout()
		if order != Config.ORDER_RETREAT:
			group.backing = false
		# A new order ends a cavalry rally (stage 1v); the line formation follows the order by itself.
		group.rally = false
		group.contact_seconds = 0.0
	return changed

func centroid(side: int) -> Vector2:
	if column_backend != null:
		var values: Array = column_backend.summary(motion)
		return values[1][side] / values[2][side] if values[2][side] else Vector2.INF
	var count := 0
	var total := Vector2.ZERO
	var positions := motion.positions
	for unit: Unit in active_units:
		if unit.side == side and not unit.dead and not unit.gone and not unit.fleeing:
			total += positions[unit.battle_index]
			count += 1
	return total / count if count else Vector2.INF

func add_unit(unit: Unit) -> bool:
	if unit == null or unit.battle_index != -1 or unit.unit_handle != 0 or unit.side < 0 or unit.side > 1: return false
	unit.battle_index = active_units.size()
	motion.resize(unit.battle_index + 1)
	unit.bind_motion(motion)
	motion.integer_fields[MotionStore.I.LEADER_BOND * motion.capacity + unit.battle_index] = _bond_number(unit.leader_bond)
	unit.history_index = units.size()
	unit.unit_handle = handles.allocate(unit.battle_index)
	units.append(unit)
	active_units.append(unit)
	_visible_units.append(unit)
	_next_unit_id = maxi(_next_unit_id, unit.id + 1)
	starting_units[unit.side] += 1
	return true

## ADR-027: the native combat kernel compares leader bonds as numbers (State.kill, the leader bond).
func _bond_number(bond: String) -> int:
	if bond.is_empty(): return 0
	if not _bond_numbers.has(bond): _bond_numbers[bond] = _bond_numbers.size() + 1
	return _bond_numbers[bond]

func allocate_unit_id() -> int:
	var allocated := _next_unit_id
	_next_unit_id += 1
	return allocated

func unit_for(handle: int) -> Unit:
	var index := handles.resolve(handle)
	return active_units[index] if index >= 0 and index < active_units.size() else null

func render_units() -> Array[Unit]:
	return _visible_units

## Stable compaction preserves iteration/tie order. History owns result data.
## Only the retired fighters and the rows after the first of them are touched (#322): the native column backend
## finds the retired rows and compacts the columns in place; the lists drop exactly the units the old filters
## dropped, without a lambda per unit.
func compact_inactive(tick: int) -> int:
	var before := active_units.size()
	var rows: PackedInt32Array = column_backend.retired_rows(motion) if column_backend != null else _retired_rows()
	pending_retirements = 0
	if rows.is_empty(): return 0
	var retired: Array[Unit] = []
	var retired_groups: Array[Group] = []
	var hidden: Array[Unit] = []
	for row in rows:
		var unit := active_units[row]
		retired_groups.append(_listed_group(unit))
		handles.release(unit.unit_handle)
		unit.detach_motion()
		unit.battle_index = -1
		unit.retired_tick = tick
		if not unit.gone and (unit.hero or unit.companion): retired_render_units.append(unit)
		else: hidden.append(unit)
		retired.append(unit)
	if column_backend != null: column_backend.drop_rows(motion, rows)
	var write := rows[0]
	for n in rows.size():
		var end := rows[n + 1] if n + 1 < rows.size() else before
		for read in range(rows[n] + 1, end):
			var unit := active_units[read]
			if column_backend == null: motion.copy_row(read, write)
			active_units[write] = unit
			unit.battle_index = write
			write += 1
	var compacted := handles.compact_dense()
	assert(compacted == write, "Active rows and handles must compact in the same stable order")
	active_units.resize(write)
	motion.resize(write)
	# Visible: active fighters and named casualties until they leave the field (ADR-013).
	hidden.append_array(_gone_named)
	_gone_named.clear()
	_drop_listed(_visible_units, hidden)
	if retired.size() > BULK_DROP:
		for command_groups in groups:
			for group: Group in command_groups: _keep_active(group.units)
	else:
		for k in retired.size():
			_drop_from_group(retired[k], retired_groups[k])
	if movement_index != null: movement_index.rebuild()
	if projectile_index != null: projectile_index.rebuild()
	return before - write

## The reference backend's pass over the flags, the same rows the native retired_rows returns.
func _retired_rows() -> PackedInt32Array:
	var rows := PackedInt32Array()
	var flags := motion.integer_fields
	var dead_offset := MotionStore.I.DEAD * motion.capacity
	var gone_offset := MotionStore.I.GONE * motion.capacity
	for read in active_units.size():
		if flags[dead_offset + read] or flags[gone_offset + read]: rows.append(read)
	return rows

## The group a fighter should be listed in, read while its row is still bound; null outside the groups.
func _listed_group(unit: Unit) -> Group:
	var command := unit.command
	var kind := unit.group_kind
	if command < 0 or command >= groups.size() or kind < 0 or kind >= Config.GROUP_KINDS: return null
	return groups[command][kind]

## Removes `unit` from its group, or from whichever group lists it: groups keep only active fighters.
func _drop_from_group(unit: Unit, group: Group) -> void:
	if group != null:
		var listed := group.units.size()
		group.units.erase(unit)
		if group.units.size() < listed: return
	for command_groups in groups:
		for other: Group in command_groups:
			other.units.erase(unit)

## Removes `drops` from `list` in one pass: they come in list order, so each native search starts after the last hit.
static func _drop_listed(list: Array[Unit], drops: Array[Unit]) -> void:
	var hits := PackedInt32Array()
	var from := 0
	for unit in drops:
		var at := list.find(unit, from)
		if at < 0: at = list.find(unit)
		if at < 0: continue
		hits.append(at)
		from = at + 1
	hits.sort()
	if hits.size() <= BULK_DROP:
		for n in range(hits.size() - 1, -1, -1):
			list.remove_at(hits[n])
		return
	# Many at once (the undead crumbling with their necromancer): one pass instead of a shift per removal.
	var write := hits[0]
	var next := 0
	for read in range(hits[0], list.size()):
		if next < hits.size() and hits[next] == read:
			next += 1
			continue
		list[write] = list[read]
		write += 1
	list.resize(write)

## Group lists keep only active fighters: one pass by battle_index, for a compaction with many casualties.
static func _keep_active(list: Array[Unit]) -> void:
	var write := 0
	for unit in list:
		if unit.battle_index >= 0:
			list[write] = unit
			write += 1
	list.resize(write)

func mark_gone(unit: Unit) -> void:
	if unit.gone: return
	unit.gone = true
	_left_field(unit)

## The bookkeeping of a fighter who left the field (mark_gone, or a GONE record of the native kernel).
func _left_field(unit: Unit) -> void:
	if unit.battle_index < 0: _gone_named.append(unit)
	retired_render_units.erase(unit)
	pending_retirements += 1
	handles.release(unit.unit_handle)

func hurt(target: Unit, raw_damage: float, source: Unit = null, pierce: float = 0.0, rng: RandomNumberGenerator = null, attack: Event.Attack = Event.Attack.NONE) -> int:
	if target.dead:
		return 0
	if target.battle_index >= 0 and native_combat():
		var call := PackedFloat64Array([target.battle_index, raw_damage, -1, 0, 0, 0, 0, pierce, attack])
		_put_source(call, 2, source)
		var dealt: int = column_backend.combat_hurt(motion, _combat_groups(), rng, call)
		if dealt >= 0:
			take_combat_records(source)
			return dealt
	var amount: int = Damage.after_armor(raw_damage, target.armor, pierce)
	target.hp -= amount
	target.morale -= amount * Config.HIT_MORALE_PER_DAMAGE * (hit_morale_multiplier(target, source.position) if source != null else 1.0)
	record_event(Event.Kind.HIT, target, source, attack, amount)
	if target.hp <= 0.0 and target.hero and not target.last_stand_used:
		var recovery: float = float(target.perk_effects.get("lastStand", 0.0))
		if recovery > 0.0:
			target.last_stand_used = true
			target.hp = maxf(1.0, target.max_hp * recovery)
			record_event(Event.Kind.LAST_STAND, target, source, attack)
	if target.hp <= 0.0:
		kill(target, source, rng, attack, amount)
	return amount

## Stage 1b (DESIGN.md 4.5): a blow from the flank or the rear of the target's formation costs more morale. The frame
## is the group's facing while the group keeps a formation (holding, following, a formed line) and the fighter's own
## facing in a loose charge; the sectors are those of the field assessment (AI_FIELD_FRONT_ARC, AI_FIELD_REAR_ARC).
func hit_morale_multiplier(target: Unit, from: Vector2) -> float:
	var facing := target.facing
	if target.command < groups.size() and target.group_kind >= 0 and target.group_kind < groups[target.command].size():
		var group: Group = groups[target.command][target.group_kind]
		if group.order != Config.ORDER_CHARGE or group.formed:
			facing = group.direction
	var offset := from - target.position
	if offset == Vector2.ZERO:
		return 1.0
	var angle := absf(wrapf(offset.angle() - facing, -PI, PI))
	if angle <= Config.AI_FIELD_FRONT_ARC:
		return 1.0
	return Config.MORALE_REAR_HIT_MULTIPLIER if angle >= Config.AI_FIELD_REAR_ARC else Config.MORALE_FLANK_HIT_MULTIPLIER

func kill(target: Unit, source: Unit = null, rng: RandomNumberGenerator = null, attack: Event.Attack = Event.Attack.NONE, amount: int = 0) -> void:
	if target.dead:
		return
	if target.battle_index >= 0 and native_combat():
		var call := PackedFloat64Array([target.battle_index, -1, 0, 0, 0, 0, attack, amount])
		_put_source(call, 1, source)
		if column_backend.combat_kill(motion, _combat_groups(), rng, call):
			take_combat_records(source)
			return
	target.dead = true
	pending_retirements += 1
	handles.release(target.unit_handle)
	target.hp = 0.0
	record_event(Event.Kind.DOWN, target, source, attack, amount)
	if attack == Event.Attack.PROJECTILE:
		missile_losses[target.side] += 1.0
	if source != null:
		_credit_kill(source)
	var positions := motion.positions
	var target_position := target.position
	var candidates: PackedInt32Array = column_backend.nearby(motion, target_position, Config.DEATH_MORALE_RADIUS) if column_backend != null else PackedInt32Array(range(active_units.size()))
	# Straight over the columns by row (an active unit's battle_index is its row): morale is a column since ADR-026, and
	# this loop runs for every neighbour of every death; the Unit properties would cost a call per field.
	var flags := motion.integer_fields
	var capacity := motion.capacity
	var morale_at: int = MotionStore.R.MORALE * capacity
	var base_at: int = MotionStore.R.BASE_MORALE * capacity
	var ally_loss: float = Config.LEADER_DEATH_MORALE if target.leader or target.hero else Config.ALLY_DEATH_MORALE + target.tier * Config.ALLY_DEATH_MORALE_PER_TIER
	var side := target.side
	for row in candidates:
		if positions[row].distance_to(target_position) > Config.DEATH_MORALE_RADIUS or flags[MotionStore.I.DEAD * capacity + row] or flags[MotionStore.I.GONE * capacity + row]:
			continue
		if flags[MotionStore.I.SIDE * capacity + row] == side:
			motion.real_fields[morale_at + row] -= ally_loss
		else:
			motion.real_fields[morale_at + row] = minf(motion.real_fields[base_at + row], motion.real_fields[morale_at + row] + Config.ENEMY_DEATH_MORALE_BONUS)
	if target.companion:
		for unit: Unit in active_units:
			if unit.side == target.side and positions[unit.battle_index].distance_to(target_position) < Config.DEATH_MORALE_RADIUS:
				unit.morale -= Config.COMPANION_DOWN_MORALE_LOSS
	if target.hero and target.side == 0 and not target.companion:
		if not groups.is_empty():
			for group: Group in groups[0]:
				group.order = Config.ORDER_CHARGE
		for unit: Unit in active_units:
			if unit.side == target.side:
				unit.morale -= Config.HERO_DOWN_MORALE_LOSS
		return
	if target.hero or target.companion or not target.leader:
		return
	if not target.leader_bond.is_empty():
		if rng == null:
			push_error("Leader loss requires the battle RNG")
			return
		for unit: Unit in active_units:
			if unit.side == target.side and not unit.dead and not unit.gone and unit.leader_bond == target.leader_bond and unit.leader_loss_chance > 0.0 and rng.randf() < unit.leader_loss_chance:
				unit.leader = false
				kill(unit, null, rng)
		_bond_reserve_loss(target.side)
	else:
		for unit: Unit in active_units:
			if unit.side == target.side:
				unit.morale -= Config.LEADER_GLOBAL_MORALE_LOSS

func _credit_kill(source: Unit) -> void:
	source.kills += 1
	source.morale = minf(source.base_morale, source.morale + Config.KILL_MORALE_BONUS)
	if source.hero:
		var heal: float = float(source.perk_effects.get("killHeal", 0.0))
		if heal > 0.0:
			source.hp = minf(source.max_hp, source.hp + source.max_hp * heal)

## The reserve waiting behind the line loses its share when the leader of its bond falls.
func _bond_reserve_loss(side: int) -> void:
	var waiting: Array = reserve[side]
	if not waiting.is_empty():
		var lost := roundi(waiting.size() * Config.LEADER_BOND_RESERVE_LOSS)
		waiting.assign(waiting.slice(lost))
		reserve_lost[side] += lost

## ADR-027: melee damage, block, charge, hurt and kill run in the native combat kernel when the column backend has one;
## the movement batch then resolves blows inside it, and the hero, the siege and the arrows reach it by single calls.
func native_combat() -> bool:
	return column_backend != null and column_backend.combat() != null

## Block.check through the combat kernel on the native path, the reference otherwise.
func block(target: Unit, incoming: float, arrow: bool, rng: RandomNumberGenerator, wall := false) -> bool:
	if target.battle_index >= 0 and native_combat():
		var blocked: int = column_backend.combat_block(motion, rng, PackedFloat64Array([target.battle_index, incoming, float(arrow), float(wall)]))
		if blocked >= 0:
			return blocked == 1
	return Block.check(target, incoming, arrow, rng, wall)

## Combat.strike in the combat kernel: the amount dealt, or -1 when the kernel cannot take it (then GDScript strikes).
func native_strike(attacker: Unit, target: Unit, rng: RandomNumberGenerator, damage_scale: float) -> int:
	if attacker.battle_index < 0 or target.battle_index < 0 or not native_combat():
		return -1
	var dealt: int = column_backend.combat_strike(motion, _combat_groups(), terrain_context, rng, PackedFloat64Array([attacker.battle_index, target.battle_index, damage_scale]))
	if dealt >= 0:
		take_combat_records()
	return dealt

## Charge.hit in the combat kernel, as native_strike.
func native_charge(attacker: Unit, target: Unit, rng: RandomNumberGenerator) -> int:
	if attacker.battle_index < 0 or target.battle_index < 0 or not native_combat():
		return -1
	var dealt: int = column_backend.combat_charge(motion, _combat_groups(), terrain_context, rng, PackedFloat64Array([attacker.battle_index, target.battle_index]))
	if dealt >= 0:
		take_combat_records()
	return dealt

## What hit_morale_multiplier reads of every group: [charge, formed, direction] per group, command by command.
func _combat_groups() -> PackedFloat64Array:
	var frames := PackedFloat64Array()
	for command_groups in groups:
		for group: Group in command_groups:
			frames.append(float(group.order == Config.ORDER_CHARGE))
			frames.append(float(group.formed))
			frames.append(group.direction)
	return frames

## A source of a single call from `at` in `call`: [row, present, alive, x, y]; a source out of the columns keeps row -1.
static func _put_source(call: PackedFloat64Array, at: int, source: Unit) -> void:
	if source == null:
		return
	var position := source.position
	call[at] = source.battle_index
	call[at + 1] = 1.0
	call[at + 2] = float(not source.dead)
	call[at + 3] = position.x
	call[at + 4] = position.y

## Parses the records of the native combat kernel in their order, right after its call and before any other step
## (ADR-027): the same events record_event would write, and the bookkeeping State keeps. `external` is the source of a
## single call if it is out of the columns, an arrow's shooter out of them comes by his place in `units`: the kernel
## leaves their kills to these Units.
func take_combat_records(external: Unit = null) -> void:
	var out: Array = column_backend.combat_records()
	if out.is_empty():
		return
	var integers: PackedInt64Array = out[0]
	var reals: PackedFloat64Array = out[1]
	if external != null and external.battle_index >= 0:
		external = null
	for k in integers.size() / RECORD_INTEGERS:
		var n := k * RECORD_INTEGERS
		var f := k * RECORD_REALS
		var kind := integers[n]
		if kind == Event.Kind.PROJECTILE_MISSED:
			record_notice(Event.Kind.PROJECTILE_MISSED, {"position": Vector2(reals[f], reals[f + 1]),
				"trajectory": Vector2(reals[f + 2], reals[f + 3]), "throwing": integers[n + 5] & RECORD_THROWING != 0})
			continue
		var target := active_units[integers[n + 2]]
		if kind == RECORD_GONE:
			_left_field(target)
			continue
		if kind == RECORD_BOND_RESERVE:
			_bond_reserve_loss(target.side)
			continue
		if kind == RECORD_NO_RANDOM:
			push_error("Leader loss requires the battle RNG")
			continue
		var flags := integers[n + 5]
		var source: Unit = null
		var outside := false # The kernel leaves the kill of a source out of the columns to its Unit.
		if integers[n + 3] >= 0:
			source = active_units[integers[n + 3]]
		elif integers[n + 3] <= -2:
			source = units[-2 - integers[n + 3]]
			outside = true
		elif flags & RECORD_SOURCE:
			source = external
			outside = external != null
		var attack := integers[n + 1]
		var offset := Vector2.ZERO
		if kind == Event.Kind.BLOCK:
			# Combat.arrow_hit and Combat.strike place the shield's contact differently.
			offset = Vector2(cos(reals[f + 4]) * reals[f + 5], 0) if attack == Event.Attack.PROJECTILE else Vector2.from_angle(reals[f + 4]) * reals[f + 5]
		_append_event(kind, target, source, attack, integers[n + 4], offset, Vector2(reals[f], reals[f + 1]),
			flags & RECORD_LETHAL != 0, flags & RECORD_SOURCE_ALIVE != 0, flags & RECORD_LEADER != 0,
			Vector2(reals[f + 2], reals[f + 3]), reals[f + 6])
		if kind != Event.Kind.DOWN:
			continue
		pending_retirements += 1
		handles.release(target.unit_handle)
		if attack == Event.Attack.PROJECTILE:
			missile_losses[target.side] += 1.0
		if outside:
			_credit_kill(source)
		if target.hero and target.side == 0 and not target.companion and not groups.is_empty():
			for group: Group in groups[0]:
				group.order = Config.ORDER_CHARGE
