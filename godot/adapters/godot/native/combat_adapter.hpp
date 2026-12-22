#pragma once
#include "../../../core/battle/api/native/combat_kernel.hpp"
#include <godot_cpp/classes/random_number_generator.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
namespace godot {
// ADR-027, part 6a: the native combat kernel (core/battle/api/native/combat_kernel.hpp) of one battle. The movement
// kernel resolves melee blows, charges and shots with it inside its batch (movement_adapter.cpp); the hero and the siege
// reach the same rules through the single calls below. Part 6b: the kernel keeps the battle's arrows in flight
// (launch, resolve, projectiles, detach_sources). Packed arrays are read and written only through
// ptr()/ptrw() (#263), the written columns after the store handed them over (#298). The records of every call wait
// here until State takes them (take_records).
class IronCombatKernel : public RefCounted {
  GDCLASS(IronCombatKernel, RefCounted)

public:
  iron::battle::CombatKernel kernel;
  bool ready = false;

  bool configure(const PackedFloat64Array &parameters);
  // Borrowed columns and the battle's RNG for one call of the movement kernel; release() forgets them.
  void borrow(iron::Vec2 *positions, iron::Vec2 *velocities, double *reals, int64_t *integers, int capacity, int count);
  void use_random(const Ref<RandomNumberGenerator> &rng);
  void release();

  int64_t pending_records() const { return kernel.records(); }
  Array take_records();
  Array hurt(Array columns, const PackedFloat64Array &groups, const Ref<RandomNumberGenerator> &rng,
             const PackedFloat64Array &call);
  Array kill(Array columns, const PackedFloat64Array &groups, const Ref<RandomNumberGenerator> &rng,
             const PackedFloat64Array &call);
  Array strike(Array columns, const PackedFloat64Array &groups, const Dictionary &terrain,
               const Ref<RandomNumberGenerator> &rng, const PackedFloat64Array &call);
  Array charge(Array columns, const PackedFloat64Array &groups, const Dictionary &terrain,
               const Ref<RandomNumberGenerator> &rng, const PackedFloat64Array &call);
  int64_t block(const Array &columns, const Ref<RandomNumberGenerator> &rng, const PackedFloat64Array &call);
  bool launch(const Array &columns, const PackedFloat64Array &call);
  Array resolve(Array columns, const PackedFloat64Array &groups, const Dictionary &terrain, const PackedVector2Array &gaps,
                const Ref<RandomNumberGenerator> &rng, const PackedFloat64Array &call);
  int64_t projectile_count() const { return kernel.projectiles.size(); }
  Array projectiles() const;
  bool detach_sources(const Array &columns, const PackedInt32Array &retired);

protected:
  static void _bind_methods();

private:
  // Owned for the kernel's TerrainGrid pointers during a single call.
  PackedByteArray terrain_cover, terrain_height;
  bool bind(const Array &columns, PackedVector2Array &positions, PackedVector2Array &velocities,
            PackedFloat64Array &reals, PackedInt64Array &integers);
  bool read_groups(const PackedFloat64Array &groups);
  bool read_terrain(const Dictionary &terrain);
  bool row(double value, bool source = false) const;
  void external(const PackedFloat64Array &call, int first);
};
} // namespace godot
