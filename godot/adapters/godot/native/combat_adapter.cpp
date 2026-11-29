#include "combat_adapter.hpp"
#include <godot_cpp/godot.hpp>
#include <godot_cpp/variant/string_name.hpp>
#include <godot_cpp/variant/utility_functions.hpp>
#include <type_traits>
namespace godot {
using iron::battle::CombatKernel;
static_assert(std::is_same_v<real_t, float> && sizeof(Vector2) == sizeof(iron::Vec2) &&
                  alignof(Vector2) == alignof(iron::Vec2),
              "the combat kernel borrows PackedVector2Array buffers as iron::Vec2");

void IronCombatKernel::_bind_methods() {
  ClassDB::bind_method(D_METHOD("configure", "parameters"), &IronCombatKernel::configure);
  ClassDB::bind_method(D_METHOD("take_records"), &IronCombatKernel::take_records);
  ClassDB::bind_method(D_METHOD("hurt", "columns", "groups", "rng", "call"), &IronCombatKernel::hurt);
  ClassDB::bind_method(D_METHOD("kill", "columns", "groups", "rng", "call"), &IronCombatKernel::kill);
  ClassDB::bind_method(D_METHOD("strike", "columns", "groups", "terrain", "rng", "call"), &IronCombatKernel::strike);
  ClassDB::bind_method(D_METHOD("charge", "columns", "groups", "terrain", "rng", "call"), &IronCombatKernel::charge);
  ClassDB::bind_method(D_METHOD("block", "columns", "rng", "call"), &IronCombatKernel::block);
}

bool IronCombatKernel::configure(const PackedFloat64Array &parameters) {
  ready = false;
  if (parameters.size() != iron::battle::combat::PARAMETER_COUNT)
    return false;
  const double *values = parameters.ptr();
  for (int64_t n = 0; n < parameters.size(); ++n)
    if (!std::isfinite(values[n]))
      return false;
  if (!(values[iron::battle::combat::TERRAIN_CELL] > 0))
    return false;
  StringName name("angle");
  auto angle = gdextension_interface::variant_get_ptr_builtin_method(GDEXTENSION_VARIANT_TYPE_VECTOR2,
                                                                     name._native_ptr(), 466405837);
  if (!angle)
    return false;
  // Vector2.angle, cos, sin and wrapf are the engine's own: the same results as GDScript, bit for bit.
  kernel.angle = [angle](iron::Vec2 at) {
    Vector2 v(at.x, at.y);
    double result = 0;
    angle(&v, nullptr, &result, 0);
    return result;
  };
  kernel.cosine = [](double x) { return UtilityFunctions::cos(x); };
  kernel.sine = [](double x) { return UtilityFunctions::sin(x); };
  kernel.wrap = [](double x, double low, double high) { return UtilityFunctions::wrapf(x, low, high); };
  kernel.parameters.assign(values, values + parameters.size());
  ready = true;
  return true;
}

void IronCombatKernel::borrow(iron::Vec2 *positions, iron::Vec2 *velocities, double *reals, int64_t *integers,
                              int capacity, int count) {
  kernel.positions = positions;
  kernel.velocities = velocities;
  kernel.reals = reals;
  kernel.integers = integers;
  kernel.capacity = capacity;
  kernel.count = count;
}

void IronCombatKernel::use_random(const Ref<RandomNumberGenerator> &rng) {
  kernel.has_random = rng.is_valid();
  if (kernel.has_random) {
    RandomNumberGenerator *source = rng.ptr();
    kernel.random = [source]() { return source->randf(); };
    kernel.random_range = [source](double low, double high) { return source->randf_range(low, high); };
  } else {
    // Without the battle RNG only a leader bond would draw, and the kernel stops before it (has_random).
    kernel.random = []() { return 0.0; };
    kernel.random_range = [](double low, double) { return low; };
  }
}

void IronCombatKernel::release() {
  kernel.positions = kernel.velocities = nullptr;
  kernel.reals = nullptr;
  kernel.integers = nullptr;
  kernel.random = {};
  kernel.random_range = {};
  kernel.terrain = {};
  kernel.relief = false;
}

Array IronCombatKernel::take_records() {
  PackedInt64Array integers;
  PackedFloat64Array reals;
  integers.resize(int64_t(kernel.record_integers.size()));
  reals.resize(int64_t(kernel.record_reals.size()));
  std::copy(kernel.record_integers.begin(), kernel.record_integers.end(), integers.ptrw());
  std::copy(kernel.record_reals.begin(), kernel.record_reals.end(), reals.ptrw());
  kernel.clear_records();
  Array out;
  out.push_back(integers);
  out.push_back(reals);
  return out;
}

// The columns packet [capacity, positions, velocities, reals, integers, vectors], as in column_adapter.cpp. Rows the
// kernel indexes by number are checked per call (row()); the side, the group and the handles of other rows are only
// compared, never used as an index.
bool IronCombatKernel::bind(const Array &columns, PackedVector2Array &positions, PackedVector2Array &velocities,
                            PackedFloat64Array &reals, PackedInt64Array &integers) {
  using namespace iron::battle;
  if (!ready || columns.size() != 6)
    return false;
  const int64_t capacity = columns[0];
  positions = columns[1];
  velocities = columns[2];
  reals = columns[3];
  integers = columns[4];
  const PackedVector2Array vectors = columns[5];
  const int64_t count = positions.size();
  if (capacity < count || capacity > 131072 || capacity < 0 || velocities.size() != count ||
      reals.size() != capacity * R_COUNT || integers.size() != capacity * I_COUNT ||
      vectors.size() != capacity * V_COUNT)
    return false;
  kernel.capacity = int(capacity);
  kernel.count = int(count);
  return true;
}

bool IronCombatKernel::read_groups(const PackedFloat64Array &groups) {
  // State._combat_groups: per group [charge, formed, direction]; 6 groups, or 9 with the player's allies (#243).
  if (groups.size() != 6 * 3 && groups.size() != 9 * 3)
    return false;
  const double *g = groups.ptr();
  kernel.group_count = int(groups.size() / 3);
  for (int n = 0; n < kernel.group_count; ++n) {
    if (!std::isfinite(g[n * 3 + 2]))
      return false;
    kernel.groups[n] = {g[n * 3] != 0, g[n * 3 + 1] != 0, g[n * 3 + 2]};
  }
  return true;
}

// State.terrain_context: the grid of the terrain rules, empty on an open, flat field.
bool IronCombatKernel::read_terrain(const Dictionary &terrain) {
  kernel.terrain = {};
  kernel.relief = false;
  if (terrain.is_empty())
    return true;
  terrain_cover = terrain.get("terrain_cover", PackedByteArray());
  terrain_height = terrain.get("terrain_height", PackedByteArray());
  const int64_t width = terrain.get("terrain_width", 0);
  if (width <= 0 || terrain_cover.is_empty() || terrain_cover.size() != terrain_height.size() ||
      terrain_cover.size() % width != 0)
    return false;
  kernel.terrain.width = int(width);
  kernel.terrain.height = int(terrain_cover.size() / width);
  kernel.terrain.cell = kernel.parameters[iron::battle::combat::TERRAIN_CELL];
  kernel.terrain.cover = terrain_cover.ptr();
  kernel.terrain.elevation = terrain_height.ptr();
  kernel.relief = bool(terrain.get("terrain_relief", false));
  return true;
}

bool IronCombatKernel::row(double value, bool source) const {
  return value == std::floor(value) && value >= (source ? -1.0 : 0.0) && value < double(kernel.count);
}

// A source given as [source row, present, alive, x, y] from `first`: a row of the columns, none, or a fighter who left
// them (the kernel then takes his position and Unit.dead from here).
void IronCombatKernel::external(const PackedFloat64Array &call, int first) {
  const double *c = call.ptr();
  kernel.external_alive = c[first + 2] != 0;
  kernel.external_from = {float(c[first + 3]), float(c[first + 4])};
}

// State.hurt. `call`: [target, raw, source, present, alive, x, y, pierce, attack]; the store handed over its reals and
// integers. Returns [amount, reals, integers], or empty on a rejection with the packet untouched.
Array IronCombatKernel::hurt(Array columns, const PackedFloat64Array &groups, const Ref<RandomNumberGenerator> &rng,
                             const PackedFloat64Array &call) {
  PackedVector2Array positions, velocities;
  PackedFloat64Array reals;
  PackedInt64Array integers;
  if (call.size() != 9 || !bind(columns, positions, velocities, reals, integers) || !read_groups(groups))
    return {};
  const double *c = call.ptr();
  if (!row(c[0]) || !row(c[2], true) || !std::isfinite(c[1]) || !std::isfinite(c[7]) || c[8] < 0 || c[8] > 4)
    return {};
  external(call, 2);
  columns[3] = Variant();
  columns[4] = Variant();
  borrow(reinterpret_cast<iron::Vec2 *>(const_cast<Vector2 *>(positions.ptr())), nullptr, reals.ptrw(),
         integers.ptrw(), kernel.capacity, kernel.count);
  use_random(rng);
  const int64_t amount = kernel.hurt(int(c[0]), c[1], int(c[2]), c[3] != 0, c[7], int(c[8]));
  release();
  Array out;
  out.push_back(amount);
  out.push_back(reals);
  out.push_back(integers);
  return out;
}

// State.kill. `call`: [target, source, present, alive, x, y, attack, amount]. Returns [0, reals, integers].
Array IronCombatKernel::kill(Array columns, const PackedFloat64Array &groups, const Ref<RandomNumberGenerator> &rng,
                             const PackedFloat64Array &call) {
  PackedVector2Array positions, velocities;
  PackedFloat64Array reals;
  PackedInt64Array integers;
  if (call.size() != 8 || !bind(columns, positions, velocities, reals, integers) || !read_groups(groups))
    return {};
  const double *c = call.ptr();
  if (!row(c[0]) || !row(c[1], true) || c[6] < 0 || c[6] > 4 || !std::isfinite(c[7]))
    return {};
  external(call, 1);
  columns[3] = Variant();
  columns[4] = Variant();
  borrow(reinterpret_cast<iron::Vec2 *>(const_cast<Vector2 *>(positions.ptr())), nullptr, reals.ptrw(),
         integers.ptrw(), kernel.capacity, kernel.count);
  use_random(rng);
  kernel.kill(int(c[0]), int(c[1]), c[2] != 0, int(c[6]), int64_t(c[7]));
  release();
  Array out;
  out.push_back(0);
  out.push_back(reals);
  out.push_back(integers);
  return out;
}

// Combat.strike. `call`: [attacker, target, damage scale]. Returns [amount, reals, integers].
Array IronCombatKernel::strike(Array columns, const PackedFloat64Array &groups, const Dictionary &terrain,
                               const Ref<RandomNumberGenerator> &rng, const PackedFloat64Array &call) {
  PackedVector2Array positions, velocities;
  PackedFloat64Array reals;
  PackedInt64Array integers;
  if (call.size() != 3 || rng.is_null() || !bind(columns, positions, velocities, reals, integers) ||
      !read_groups(groups))
    return {};
  const double *c = call.ptr();
  if (!row(c[0]) || !row(c[1]) || c[0] == c[1] || !std::isfinite(c[2]) || !read_terrain(terrain))
    return {};
  columns[3] = Variant();
  columns[4] = Variant();
  const iron::battle::TerrainGrid grid = kernel.terrain;
  const bool relief = kernel.relief;
  borrow(reinterpret_cast<iron::Vec2 *>(const_cast<Vector2 *>(positions.ptr())), nullptr, reals.ptrw(),
         integers.ptrw(), kernel.capacity, kernel.count);
  kernel.terrain = grid;
  kernel.relief = relief;
  use_random(rng);
  const int64_t amount = kernel.strike(int(c[0]), int(c[1]), c[2]);
  release();
  Array out;
  out.push_back(amount);
  out.push_back(reals);
  out.push_back(integers);
  return out;
}

// Charge.hit. `call`: [attacker, target]; the store handed over positions, velocities, reals and integers. Returns
// [amount, positions, velocities, reals, integers].
Array IronCombatKernel::charge(Array columns, const PackedFloat64Array &groups, const Dictionary &terrain,
                               const Ref<RandomNumberGenerator> &rng, const PackedFloat64Array &call) {
  PackedVector2Array positions, velocities;
  PackedFloat64Array reals;
  PackedInt64Array integers;
  if (call.size() != 2 || rng.is_null() || !bind(columns, positions, velocities, reals, integers) ||
      !read_groups(groups))
    return {};
  const double *c = call.ptr();
  if (!row(c[0]) || !row(c[1]) || c[0] == c[1] || !read_terrain(terrain))
    return {};
  for (int slot = 1; slot < 5; ++slot)
    columns[slot] = Variant();
  const iron::battle::TerrainGrid grid = kernel.terrain;
  const bool relief = kernel.relief;
  borrow(reinterpret_cast<iron::Vec2 *>(positions.ptrw()), reinterpret_cast<iron::Vec2 *>(velocities.ptrw()),
         reals.ptrw(), integers.ptrw(), kernel.capacity, kernel.count);
  kernel.terrain = grid;
  kernel.relief = relief;
  use_random(rng);
  const int64_t amount = kernel.charge_hit(int(c[0]), int(c[1]));
  release();
  Array out;
  out.push_back(amount);
  out.push_back(positions);
  out.push_back(velocities);
  out.push_back(reals);
  out.push_back(integers);
  return out;
}

// Block.check, reading the columns only. `call`: [target, incoming, arrow, wall]. 1 blocked, 0 not, -1 rejected.
int64_t IronCombatKernel::block(const Array &columns, const Ref<RandomNumberGenerator> &rng,
                                const PackedFloat64Array &call) {
  PackedVector2Array positions, velocities;
  PackedFloat64Array reals;
  PackedInt64Array integers;
  if (call.size() != 4 || rng.is_null() || !bind(columns, positions, velocities, reals, integers))
    return -1;
  const double *c = call.ptr();
  if (!row(c[0]) || !std::isfinite(c[1]))
    return -1;
  // Read only: const pointers, no copy-on-write of the store's columns.
  borrow(reinterpret_cast<iron::Vec2 *>(const_cast<Vector2 *>(positions.ptr())), nullptr,
         const_cast<double *>(reals.ptr()), const_cast<int64_t *>(integers.ptr()), kernel.capacity, kernel.count);
  use_random(rng);
  const bool blocked = kernel.block(int(c[0]), c[1], c[2] != 0, c[3] != 0);
  release();
  return blocked ? 1 : 0;
}

void register_combat_kernel() { ClassDB::register_class<IronCombatKernel>(); }
} // namespace godot
