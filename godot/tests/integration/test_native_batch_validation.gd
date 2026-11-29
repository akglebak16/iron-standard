extends SceneTree
const State = preload("res://core/battle/model/state.gd")
const Unit = preload("res://core/battle/model/unit.gd")
const Movement = preload("res://adapters/godot/native/movement.gd")
const NativeColumns = preload("res://adapters/godot/native/columns.gd")
func _initialize() -> void:
	var state := State.new()
	state.setup_groups()
	state.add_unit(Unit.new(0, 0, Vector2(80, 100), 100, 0, 1))
	state.add_unit(Unit.new(1, 1, Vector2(180, 100), 100, 0, 1))
	for unit: Unit in state.units: unit.speed = 60.0 # #298: the fighters move, so the vector columns change.
	var rng := RandomNumberGenerator.new()
	rng.seed = 17
	var port := Movement.create()
	assert(port.is_valid())
	var original_reals := state.motion.real_fields.duplicate()
	var original_integers := state.motion.integer_fields.duplicate()
	var original_positions := state.motion.positions.duplicate()
	var original_velocities := state.motion.velocities.duplicate()
	var original_vectors := state.motion.vector_fields.duplicate()
	var original_rng := rng.state
	assert(port.call(state.motion, {}, rng, 1.0 / 60.0, true).is_empty())
	assert(state.motion.real_fields == original_reals and state.motion.integer_fields == original_integers)
	# #298: the vector columns are handed off too and must come back unchanged on a rejection.
	assert(state.motion.positions == original_positions and state.motion.velocities == original_velocities
		and state.motion.vector_fields == original_vectors)
	assert(rng.state == original_rng, "Rejected batches cannot consume RNG or abandon columns")
	var groups := PackedFloat64Array()
	for side in state.groups:
		# Movement._step_batch: frame, order flags, stage 1v doctrine (formed, rally, screen point and line).
		for group in side: groups.append_array(PackedFloat64Array([100,100,0,1,1,0,0,0,0, 0,0,INF,INF,0,1]))
	var context := {"groups":groups,"arena":state.arena_size}
	# Retaining a value across handoff must trigger COW, not alias later native writes.
	var retained_reals := state.motion.real_fields
	var retained_integers := state.motion.integer_fields
	var retained_positions := state.motion.positions
	var retained_velocities := state.motion.velocities
	var retained_vectors := state.motion.vector_fields
	var result: Array = port.call(state.motion, context, rng, 1.0 / 60.0, true)
	assert(result.size() == 4 and result[0] == 0 and result[3] == 0)
	assert(retained_reals == original_reals and retained_integers == original_integers)
	# #298: the kernel writes the vector columns in place; a value held outside the store keeps its old rows.
	assert(retained_positions == original_positions and retained_velocities == original_velocities
		and retained_vectors == original_vectors)
	assert(state.motion.positions != original_positions and state.motion.velocities != original_velocities)
	assert(state.motion.positions.size() == original_positions.size() and state.motion.vector_fields.size() == original_vectors.size())
	assert(state.motion.real_fields != original_reals)
	# ADR-027: a single call of the combat kernel with a row out of the columns or without the groups is rejected; it
	# takes no RNG and the columns come back as they were, so State runs the reference rule.
	var backend = NativeColumns.create()
	assert(backend != null and backend.combat() != null, "the native combat kernel is in the library")
	var frames := PackedFloat64Array()
	for n in 6: frames.append_array(PackedFloat64Array([0, 0, 0]))
	var before_reals := state.motion.real_fields.duplicate()
	var before_integers := state.motion.integer_fields.duplicate()
	var before_rng := rng.state
	assert(backend.combat_hurt(state.motion, frames, rng, PackedFloat64Array([5, 10, -1, 0, 0, 0, 0, 0, 0])) == -1)
	assert(backend.combat_hurt(state.motion, PackedFloat64Array(), rng, PackedFloat64Array([0, 10, -1, 0, 0, 0, 0, 0, 0])) == -1)
	assert(backend.combat_strike(state.motion, frames, {}, rng, PackedFloat64Array([0, 0, 1])) == -1)
	assert(backend.combat_charge(state.motion, frames, {}, rng, PackedFloat64Array([0, 2])) == -1)
	assert(backend.combat_block(state.motion, rng, PackedFloat64Array([2, 0, 0, 0])) == -1)
	assert(not backend.combat_kill(state.motion, frames, rng, PackedFloat64Array([0, 3, 1, 1, 0, 0, 0, 0])))
	assert(state.motion.real_fields == before_reals and state.motion.integer_fields == before_integers)
	assert(rng.state == before_rng and backend.combat_records()[0].is_empty())
	# A good call writes in place: the hurt lands in the store's own columns.
	assert(backend.combat_hurt(state.motion, frames, rng, PackedFloat64Array([1, 10, 0, 1, 1, 80, 100, 0, 1])) == 10)
	assert(state.units[1].hp == 90.0 and backend.combat_records()[0].size() == 6)
	print("Native batch validation tests passed")
	quit(0)
