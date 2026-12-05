extends "res://core/battle/api/column_backend.gd"
const MoraleParameters = preload("res://core/battle/api/morale_parameters.gd")
const CombatParameters = preload("res://core/battle/api/combat_parameters.gd")
var _kernel: RefCounted
var _morale: RefCounted # ADR-026: the native morale check and field assessment pass; null leaves both to GDScript.
var _combat: RefCounted # ADR-027: the native damage, block, charge, hurt, kill and arrows; null leaves them to GDScript.
static func create() -> RefCounted:
	if not ClassDB.class_exists("IronColumnKernel"): return null
	var port = new()
	port._kernel = ClassDB.instantiate("IronColumnKernel")
	if ClassDB.class_exists("IronMoraleKernel"):
		port._morale = ClassDB.instantiate("IronMoraleKernel")
		if not port._morale.configure(MoraleParameters.values()): port._morale = null
	if ClassDB.class_exists("IronCombatKernel"):
		port._combat = ClassDB.instantiate("IronCombatKernel")
		# Part 6b: the arrows live in the same kernel; a library without them leaves all of combat to GDScript.
		if not port._combat.has_method("resolve") or not port._combat.configure(CombatParameters.values()): port._combat = null
	return port
static func _values(columns: RefCounted) -> Array:
	return [columns.capacity, columns.positions, columns.velocities, columns.real_fields, columns.integer_fields, columns.vector_fields]
func retired_rows(columns: RefCounted) -> PackedInt32Array:
	return _kernel.retired_rows(_values(columns))
func drop_rows(columns: RefCounted, retired: PackedInt32Array) -> void:
	# Synchronous ownership handoff, as in movement.gd (#298): every column leaves the store, so the native
	# adapter is its only owner and compacts it in place without a copy-on-write copy (#322). A rejection
	# leaves the packet slots untouched and the columns go back unchanged.
	var packet := _values(columns)
	# ADR-027, part 6b: the arrows of the dropped shooters keep where they stood, the others follow their rows.
	if _combat != null and not _combat.detach_sources(packet, retired):
		assert(false, "native arrows rejected the retired rows")
	columns.positions = PackedVector2Array()
	columns.velocities = PackedVector2Array()
	columns.real_fields = PackedFloat64Array()
	columns.integer_fields = PackedInt64Array()
	columns.vector_fields = PackedVector2Array()
	var out: Array = _kernel.drop_rows(packet, retired)
	if out.size() != 5:
		columns.positions = packet[1]
		columns.velocities = packet[2]
		columns.real_fields = packet[3]
		columns.integer_fields = packet[4]
		columns.vector_fields = packet[5]
		assert(false, "native storage compaction rejected its rows")
		return
	columns.positions = out[0]
	columns.velocities = out[1]
	columns.real_fields = out[2]
	columns.integer_fields = out[3]
	columns.vector_fields = out[4]
func capture(columns: RefCounted, previous: PackedVector2Array) -> PackedVector2Array:
	return _kernel.capture(_values(columns), previous)
func summary(columns: RefCounted) -> Array:
	return _kernel.summary(_values(columns))
func wall_status(columns: RefCounted, inside_x: float, alert_x: float, defender_x: float) -> Array:
	return _kernel.wall_status(_values(columns), inside_x, alert_x, defender_x)
func render(columns: RefCounted, previous: PackedVector2Array, special_flags: PackedInt32Array, definitions: Array[Dictionary]) -> Array:
	return _kernel.render(_values(columns), previous, special_flags, definitions)
func nearby(columns: RefCounted, position: Vector2, radius: float) -> PackedInt32Array:
	return _kernel.nearby(_values(columns), position, radius)
func nearest_ready(columns: RefCounted, position: Vector2, side: int) -> float:
	return _kernel.nearest_ready(_values(columns), position, side)

func densest_ready(columns: RefCounted, side: int, low_x: float, high_x: float, half: float, arena: Vector2, cell: float) -> PackedInt32Array:
	return _kernel.densest_ready(_values(columns), side, low_x, high_x, half, arena, cell)

func projectile_candidates(columns: RefCounted, impacts: PackedVector2Array, arena: Vector2, padding: float, height: float, cell: float) -> Array:
	return _kernel.projectile_candidates(_values(columns), impacts, arena, padding, height, cell)

func terrain_cells(cover: PackedByteArray, elevation: PackedByteArray, width: int, cell: float, points: PackedVector2Array) -> PackedInt32Array:
	return _kernel.terrain_cells(cover, elevation, width, cell, points)

func field_sums(columns: RefCounted, laterals: PackedVector2Array, loose: PackedByteArray, cover: PackedByteArray, elevation: PackedByteArray, width: int) -> PackedFloat64Array:
	if _morale == null: return PackedFloat64Array()
	return _morale.assess(_values(columns), laterals, loose, cover, elevation, width)

func morale_check(columns: RefCounted, losses: PackedFloat64Array, starting: PackedInt64Array, arena_width: float, grouped: bool, cell: float) -> Array:
	if _morale == null: return []
	# Synchronous ownership handoff of the two columns the check writes, as in movement.gd (#298): the native adapter is
	# their only owner and writes them in place. A rejection leaves the packet untouched and they go back unchanged.
	var packet := _values(columns)
	columns.real_fields = PackedFloat64Array()
	columns.integer_fields = PackedInt64Array()
	var out: Array = _morale.check(packet, losses, starting, arena_width, grouped, cell)
	if out.size() != 6:
		columns.real_fields = packet[3]
		columns.integer_fields = packet[4]
		assert(false, "native morale check rejected its columns")
		return []
	columns.real_fields = out[4]
	columns.integer_fields = out[5]
	return out.slice(0, 4)

func combat() -> RefCounted:
	return _combat

func combat_records() -> Array:
	return _combat.take_records() if _combat != null else []

func combat_hurt(columns: RefCounted, groups: PackedFloat64Array, rng: RandomNumberGenerator, call: PackedFloat64Array) -> int:
	if _combat == null: return -1
	var out := _written(columns, _combat.hurt.bind(groups, rng, call), false)
	return out[0] if not out.is_empty() else -1

func combat_kill(columns: RefCounted, groups: PackedFloat64Array, rng: RandomNumberGenerator, call: PackedFloat64Array) -> bool:
	if _combat == null: return false
	return not _written(columns, _combat.kill.bind(groups, rng, call), false).is_empty()

func combat_strike(columns: RefCounted, groups: PackedFloat64Array, terrain: Dictionary, rng: RandomNumberGenerator, call: PackedFloat64Array) -> int:
	if _combat == null: return -1
	var out := _written(columns, _combat.strike.bind(groups, terrain, rng, call), false)
	return out[0] if not out.is_empty() else -1

func combat_charge(columns: RefCounted, groups: PackedFloat64Array, terrain: Dictionary, rng: RandomNumberGenerator, call: PackedFloat64Array) -> int:
	if _combat == null: return -1
	var out := _written(columns, _combat.charge.bind(groups, terrain, rng, call), true)
	return out[0] if not out.is_empty() else -1

func combat_block(columns: RefCounted, rng: RandomNumberGenerator, call: PackedFloat64Array) -> int:
	if _combat == null: return -1
	return _combat.block(_values(columns), rng, call)

func combat_launch(columns: RefCounted, call: PackedFloat64Array) -> bool:
	return _combat != null and _combat.launch(_values(columns), call)

func combat_resolve(columns: RefCounted, groups: PackedFloat64Array, terrain: Dictionary, gaps: PackedVector2Array, rng: RandomNumberGenerator, call: PackedFloat64Array) -> bool:
	if _combat == null: return false
	return not _written(columns, _combat.resolve.bind(groups, terrain, gaps, rng, call), false).is_empty()

func combat_projectile_count() -> int:
	return _combat.projectile_count() if _combat != null else 0

func combat_projectiles() -> Array:
	return _combat.projectiles() if _combat != null else []

## A single call of the combat kernel that writes columns: a synchronous ownership handoff as in morale_check (#298), of
## the reals and integers, and with `moving` the positions and velocities too (a charge). Returns the call's result
## without the columns, or empty on a rejection, which leaves the packet and the RNG untouched: the columns go back.
func _written(columns: RefCounted, call: Callable, moving: bool) -> Array:
	var packet := _values(columns)
	columns.real_fields = PackedFloat64Array()
	columns.integer_fields = PackedInt64Array()
	if moving:
		columns.positions = PackedVector2Array()
		columns.velocities = PackedVector2Array()
	var out: Array = call.call(packet)
	if out.size() != (5 if moving else 3):
		columns.positions = packet[1]
		columns.velocities = packet[2]
		columns.real_fields = packet[3]
		columns.integer_fields = packet[4]
		return [] # State then runs the reference rule: a battle without groups, a fighter out of the columns.
	if moving:
		columns.positions = out[1]
		columns.velocities = out[2]
	columns.real_fields = out[-2]
	columns.integer_fields = out[-1]
	return out.slice(0, 1)
