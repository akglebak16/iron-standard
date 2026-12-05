extends RefCounted
## Optional pure column operations; injected by the composition root.
## State.compact_inactive (#322): rows of the dead and gone, ascending; then a stable compaction without them.
func retired_rows(_columns: RefCounted) -> PackedInt32Array: return PackedInt32Array()
func drop_rows(_columns: RefCounted, _retired: PackedInt32Array) -> void: pass
func capture(_columns: RefCounted, previous: PackedVector2Array) -> PackedVector2Array: return previous
func summary(_columns: RefCounted) -> Array: return []
func wall_status(_columns: RefCounted, _inside_x: float, _alert_x: float, _defender_x: float) -> Array: return []
func render(_columns: RefCounted, _previous: PackedVector2Array, _special_flags: PackedInt32Array, _definitions: Array[Dictionary]) -> Array: return []
func nearby(_columns: RefCounted, _position: Vector2, _radius: float) -> PackedInt32Array: return PackedInt32Array()
func nearest_ready(_columns: RefCounted, _position: Vector2, _side: int) -> float: return INF
func densest_ready(_columns: RefCounted, _side: int, _low_x: float, _high_x: float, _half: float, _arena: Vector2, _cell: float) -> PackedInt32Array: return PackedInt32Array()

func projectile_candidates(_columns: RefCounted, _impacts: PackedVector2Array, _arena: Vector2, _padding: float, _height: float, _cell: float) -> Array: return []
## TERRAIN.md 3.4: the terrain grid read by the native reader at `points` (cover | height << 8); empty without one.
func terrain_cells(_cover: PackedByteArray, _elevation: PackedByteArray, _width: int, _cell: float, _points: PackedVector2Array) -> PackedInt32Array: return PackedInt32Array()
## ADR-026, FieldAssessment.assess: the pass over the fighters as per-slot sums (morale_kernel.hpp, MoraleKernel::Sum);
## empty leaves the pass to GDScript.
func field_sums(_columns: RefCounted, _laterals: PackedVector2Array, _loose: PackedByteArray, _cover: PackedByteArray, _elevation: PackedByteArray, _width: int) -> PackedFloat64Array: return PackedFloat64Array()
## ADR-026, Morale.tick after the group losses: [active side 0, active side 1, notices (row, kind), rallied groups
## (command * GROUP_KINDS + kind)], with the morale columns written; empty leaves the check to GDScript.
func morale_check(_columns: RefCounted, _losses: PackedFloat64Array, _starting: PackedInt64Array, _arena_width: float, _grouped: bool, _cell: float) -> Array: return []
## ADR-027: the native combat kernel the movement batch resolves blows with, or null: blows then yield to GDScript.
func combat() -> RefCounted: return null
## The records of the latest combat calls, [integers, reals] (combat_kernel.hpp, CombatKernel::Record); State parses them.
func combat_records() -> Array: return []
## Single calls of the combat kernel (State.hurt, State.kill, Combat.strike, Charge.hit, Block.check); a negative result
## (false for kill) leaves the rule to GDScript.
func combat_hurt(_columns: RefCounted, _groups: PackedFloat64Array, _rng: RandomNumberGenerator, _call: PackedFloat64Array) -> int: return -1
func combat_kill(_columns: RefCounted, _groups: PackedFloat64Array, _rng: RandomNumberGenerator, _call: PackedFloat64Array) -> bool: return false
func combat_strike(_columns: RefCounted, _groups: PackedFloat64Array, _terrain: Dictionary, _rng: RandomNumberGenerator, _call: PackedFloat64Array) -> int: return -1
func combat_charge(_columns: RefCounted, _groups: PackedFloat64Array, _terrain: Dictionary, _rng: RandomNumberGenerator, _call: PackedFloat64Array) -> int: return -1
func combat_block(_columns: RefCounted, _rng: RandomNumberGenerator, _call: PackedFloat64Array) -> int: return -1
## ADR-027, part 6b: the arrows in flight live in the combat kernel. combat_launch adds a shot GDScript made (the hero);
## combat_resolve is CombatStep.resolve_projectiles over them, its records wait in combat_records; combat_projectiles is
## [origins, impacts, per arrow [time, duration, damage, pierce], per arrow [side, source row, place in State.units,
## damage type, flags], positions of shooters out of the columns] (combat_kernel.hpp, Projectiles).
func combat_launch(_columns: RefCounted, _call: PackedFloat64Array) -> bool: return false
func combat_resolve(_columns: RefCounted, _groups: PackedFloat64Array, _terrain: Dictionary, _gaps: PackedVector2Array, _rng: RandomNumberGenerator, _call: PackedFloat64Array) -> bool: return false
func combat_projectile_count() -> int: return 0
func combat_projectiles() -> Array: return []
