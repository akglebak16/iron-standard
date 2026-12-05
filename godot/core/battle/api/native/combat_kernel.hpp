#pragma once
#include "../../../../runtime/simulation/native/contact_solver.hpp"
#include "../../simulation/native/combat_parameters.hpp"
#include "../../simulation/native/unit_columns.hpp"
#include "column_operations.hpp"
#include "terrain_grid.hpp"
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <functional>
#include <vector>
namespace iron::battle {
// ADR-027, part 6a: melee damage, block, charge, armour, hurt and kill of the battle, bit for bit the GDScript reference
// (rules/combat.gd strike, rules/block.gd, rules/charge.gd hit, rules/damage.gd, rules/terrain_rules.gd strike_scale,
// model/state.gd hurt, hit_morale_multiplier and kill). Part 6b: the arrows (rules/combat.gd shoot and arrow_hit,
// rules/combat_step.gd resolve_projectiles, terrain_rules.gd hit_chance, siege_wall.gd projectile_multiplier) with their
// own column store, one row per arrow in flight (Projectiles). Sequential and engine-free like movement_kernel.hpp: the columns
// are borrowed for one call, the numbers come as one packet (combat_parameters.hpp), the engine's RNG and math arrive
// as functions, so every call happens at the same point of the rule and under the same condition as in the reference.
//
// The kernel does not build event dictionaries: it writes records (kind, rows, amount, flags; positions and facing at
// the moment of the event) that State parses right after the call, in their order, into the same events and the
// bookkeeping that lives in State (handles, retirements, missile losses, reserve, the Unit of a source that left).
class CombatKernel {
public:
  // Below 100 Event.Kind: the events of a blow and a shot, and the notice of an arrow that hit nobody (REC_MISS); the
  // others are State bookkeeping without an event.
  enum Record {
    REC_HIT,
    REC_BLOCK,
    REC_CHARGE,
    REC_DOWN,
    REC_LAST_STAND,
    REC_SHOT,
    REC_MISS = 13,
    REC_GONE = 100,
    REC_BOND_RESERVE,
    REC_NO_RANDOM
  };
  // Event.Attack.
  enum Attack { ATTACK_NONE, ATTACK_MELEE, ATTACK_PROJECTILE, ATTACK_CHARGE, ATTACK_COUNTER };
  // Record flags: what State.record_event reads at the moment of the event and may change before the batch ends.
  // FLAG_THROWING: a missed arrow was thrown (REC_MISS).
  enum Flag { FLAG_LETHAL = 1, FLAG_SOURCE = 2, FLAG_SOURCE_ALIVE = 4, FLAG_LEADER = 8, FLAG_THROWING = 16 };
  // Record layout: integers [kind, attack, target row, source row, amount, flags]; reals [target x, y, source x, y,
  // contact (block: the incoming angle and the contact distance, Vector2.from_angle in GDScript; an arrow's block:
  // Vector2(cos(angle) * distance, 0)), target facing]. A source out of the columns is -1 for a single call (State
  // knows it) or -2 - its place in State.units for an arrow. REC_MISS: no rows, reals [impact x, y, trajectory x, y].
  static constexpr int RECORD_INTEGERS = 6, RECORD_REALS = 7;
  // What hit_morale_multiplier reads of a group: the charge order, the formed line and its direction.
  struct Frame {
    bool charge = false, formed = false;
    double direction = 0;
  };
  static constexpr int MAX_GROUPS = 9;

  Vec2 *positions = nullptr, *velocities = nullptr;
  double *reals = nullptr;
  int64_t *integers = nullptr;
  int capacity = 0, count = 0;
  std::vector<double> parameters;
  Frame groups[MAX_GROUPS];
  int group_count = 0;
  TerrainGrid terrain; // Invalid on an open, flat field: State.terrain_rules is null and strike_scale is skipped.
  bool relief = false;
  std::function<double()> random;
  std::function<double(double, double)> random_range;
  bool has_random = true; // State.kill without the battle RNG stops before the leader bond, as the reference does.
  std::function<double(Vec2)> angle;
  std::function<double(double)> cosine, sine;
  std::function<double(double, double, double)> wrap;
  // A source that is no longer in the columns (an arrow of a shooter whose row was compacted): its position and
  // Unit.dead for this call; State applies the kill to its Unit when it parses the records.
  Vec2 external_from;
  bool external_alive = false;
  // Set when the player's hero falls: State.kill orders every group of the player to charge. The movement kernel
  // reads it after each blow and changes its own copy of the groups, as the reference plans the next fighters.
  bool player_charge = false;
  // The arrow's shooter out of the columns: his place in State.units, -1 for none or a single call.
  int64_t external_history = -1;
  std::vector<int64_t> record_integers;
  std::vector<double> record_reals;

  // Part 6b: the arrows in flight, State.projectiles of the reference as columns, one row per arrow in launch order.
  // `source` is the shooter's row, or -1 once the compaction of the columns dropped it (detach_sources): then
  // `source_at` and SHOT_SOURCE_ALIVE are his position and Unit.dead at that moment, as Unit.detach_motion keeps them.
  // `history` is his place in State.units, -1 for an arrow without a shooter.
  enum ShotFlag { SHOT_THROWING = 1, SHOT_CROSSBOW = 2, SHOT_SOURCE_ALIVE = 4 };
  struct Projectiles {
    std::vector<Vec2> origin, impact, source_at;
    std::vector<double> time, duration, damage, pierce;
    std::vector<int64_t> side, source, history, damage_type, flags;
    int size() const { return int(time.size()); }
    void push(Vec2 from, Vec2 to, double flight_time, double flight, double amount, double armour_pierce,
              int64_t shot_side, int64_t row, int64_t place, Vec2 at, int64_t type, int64_t shot_flags) {
      origin.push_back(from);
      impact.push_back(to);
      source_at.push_back(at);
      time.push_back(flight_time);
      duration.push_back(flight);
      damage.push_back(amount);
      pierce.push_back(armour_pierce);
      side.push_back(shot_side);
      source.push_back(row);
      history.push_back(place);
      damage_type.push_back(type);
      flags.push_back(shot_flags);
    }
    // Drops the arrows marked in `landed` and keeps the order of the others, as remove_at in the reference.
    void drop(const std::vector<uint8_t> &landed) {
      int write = 0;
      for (int read = 0; read < size(); ++read) {
        if (landed[read])
          continue;
        if (write != read) {
          origin[write] = origin[read];
          impact[write] = impact[read];
          source_at[write] = source_at[read];
          time[write] = time[read];
          duration[write] = duration[read];
          damage[write] = damage[read];
          pierce[write] = pierce[read];
          side[write] = side[read];
          source[write] = source[read];
          history[write] = history[read];
          damage_type[write] = damage_type[read];
          flags[write] = flags[read];
        }
        ++write;
      }
      resize(write);
    }
    void resize(int n) {
      origin.resize(n);
      impact.resize(n);
      source_at.resize(n);
      time.resize(n);
      duration.resize(n);
      damage.resize(n);
      pierce.resize(n);
      side.resize(n);
      source.resize(n);
      history.resize(n);
      damage_type.resize(n);
      flags.resize(n);
    }
  };
  Projectiles projectiles;
  // What resolve() reads of the battle besides the columns: the shield wall of each group (Group.wall, #333), the
  // siege wall (SiegeWall.projectile_multiplier: its x, the open gaps and the siege skill).
  bool walls[MAX_GROUPS] = {};
  bool siege = false;
  double wall_x = 0, siege_skill = 0;
  std::vector<Vec2> wall_gaps;

  int records() const { return int(record_integers.size() / RECORD_INTEGERS); }
  void clear_records() {
    record_integers.clear();
    record_reals.clear();
  }

  // Combat.strike: a blow of `a` on `t`.
  int64_t strike(int a, int t, double damage_scale = 1.0) {
    const Vec2 at = positions[a], target = positions[t];
    const double incoming = angle(at - target);
    const bool rear = turn(incoming, r(R_FACING, t)) > p(combat::REAR_ANGLE);
    double base = r(R_DAMAGE, a);
    if (r(R_ATTACK_RANGE, a) > 0.0)
      base = r(R_RANGED_MELEE_DAMAGE, a) > 0.0 ? r(R_RANGED_MELEE_DAMAGE, a)
                                                : base * p(combat::RANGED_MELEE_DAMAGE_MULTIPLIER);
    double raw = base * damage_scale * random_range(p(combat::MELEE_DAMAGE_MIN), p(combat::MELEE_DAMAGE_MAX));
    if (!rear && block(t, incoming, false, false)) {
      event(REC_BLOCK, ATTACK_MELEE, t, a, true, 0, incoming, p(combat::MELEE_BLOCK_CONTACT));
      return 0;
    }
    if (rear)
      raw *= p(combat::REAR_DAMAGE_MULTIPLIER);
    if (i(I_WAVERING, a))
      raw *= p(combat::MORALE_WAVER_DAMAGE_MULTIPLIER);
    if (i(I_ANTI_CAVALRY, a) && i(I_MOUNTED, t))
      raw *= p(combat::ANTI_CAVALRY_MULTIPLIER);
    if (terrain.valid())
      raw *= strike_scale(at, target);
    const int64_t kind = i(I_DAMAGE_TYPE, a);
    if (kind == DAMAGE_BLUNT || (kind == DAMAGE_NONE && i(I_BLUNT_MELEE, a)))
      raw *= r(R_BLUNT_MELEE_DAMAGE_MULTIPLIER, t);
    if (kind == DAMAGE_NONE)
      return hurt(t, raw, a, true, 0.0, ATTACK_MELEE);
    const double armor = r(R_ARMOR, t);
    return hurt(t, raw * type_multiplier(kind, armor), a, true, type_pierce(kind, armor, r(R_PIERCE, a)), ATTACK_MELEE);
  }

  // CombatStep.advance_unit, the melee branch: the swing starts and the next attack waits.
  void start_swing(int row, int target) {
    r(R_AI_WINDUP, row) = p(combat::AI_MELEE_WINDUP_SECONDS);
    i(I_AI_WIND_TARGET_HANDLE, row) = i(I_UNIT_HANDLE, target);
    r(R_ATTACK_COOLDOWN, row) =
        r(R_ATTACK_INTERVAL, row) * random_range(p(combat::AI_MELEE_COOLDOWN_MIN), p(combat::AI_MELEE_COOLDOWN_MAX));
  }

  // CombatStep._advance_wind once the swing is over: the blow lands on the swing's target if it is still alive
  // (`target` is its live row or -1) and within reach.
  void land_swing(int row, int target) {
    if (target >= 0 && (positions[row] - positions[target]).length() < r(R_COLLISION_RADIUS, row) +
                                                                           r(R_COLLISION_RADIUS, target) +
                                                                           r(R_MELEE_REACH, row) +
                                                                           p(combat::AI_WIND_HIT_EXTRA_REACH))
      strike(row, target);
  }

  // Charge.hit: the charge of `a` on `t`.
  int64_t charge_hit(int a, int t) {
    const double speed = velocities[a].length();
    r(R_CHARGE_COOLDOWN, a) = p(combat::CHARGE_COOLDOWN);
    double damage = r(R_DAMAGE, a) * (p(combat::CHARGE_BASE_DAMAGE) + speed / p(combat::CHARGE_SPEED_DAMAGE_DIVISOR));
    if (i(I_WAVERING, a))
      damage *= p(combat::MORALE_WAVER_DAMAGE_MULTIPLIER);
    if (terrain.valid())
      damage *= strike_scale(positions[a], positions[t]);
    const double incoming = angle(positions[a] - positions[t]);
    const bool front = turn(incoming, r(R_FACING, t)) < p(combat::CHARGE_FRONT_ARC);
    const bool spear = i(I_ANTI_CAVALRY, t) != 0;
    // Stage 1b: the charge shakes its victim, unless a spearman meets it face on.
    if (!(spear && front))
      r(R_MORALE, t) -= p(combat::MORALE_CHARGE_SHOCK) * hit_morale_multiplier(t, positions[a]);
    if (spear && front && !i(I_FLEEING, t)) {
      damage *= p(combat::CHARGE_ANTI_DAMAGE_MULTIPLIER);
      hurt(a,
           p(combat::CHARGE_COUNTER_DAMAGE) *
               random_range(p(combat::CHARGE_COUNTER_RANDOM_MIN), p(combat::CHARGE_COUNTER_RANDOM_MAX)),
           t, true, 0.0, ATTACK_COUNTER);
    } else if (front && block(t, incoming, false, false)) {
      damage *= p(combat::CHARGE_BLOCK_DAMAGE_MULTIPLIER);
    }
    positions[t] = positions[t] - Vec2{float(cosine(incoming)), float(sine(incoming))} *
                                      (p(combat::CHARGE_KNOCKBACK) / r(R_MASS, t));
    velocities[a] = velocities[a] * p(combat::CHARGE_ATTACKER_VELOCITY_MULTIPLIER);
    r(R_ATTACK_COOLDOWN, a) = maximum(r(R_ATTACK_COOLDOWN, a), p(combat::CHARGE_ATTACK_COOLDOWN));
    event(REC_CHARGE, ATTACK_CHARGE, t, a, true, 0);
    return !i(I_DEAD, t) && !i(I_GONE, t) ? hurt(t, damage, a, true, 0.0, ATTACK_CHARGE) : 0;
  }

  // Block.check: `incoming` is the angle from the target to the blow.
  bool block(int t, double incoming, bool arrow, bool wall) {
    double probability = block_chance(t, arrow, wall);
    if (i(I_WAVERING, t))
      probability *= p(combat::MORALE_WAVER_BLOCK_MULTIPLIER);
    if (probability <= 0.0 || turn(incoming, r(R_FACING, t)) > p(combat::BLOCK_ARC))
      return false;
    return random() < probability;
  }

  // Block.chance; `wall`: a shield bearer in the commander's shield wall (stage 1g part 5, #270) holds arrows better.
  double block_chance(int t, bool arrow, bool wall) {
    const double base = r(R_BLOCK_CHANCE, t);
    double shield = r(R_SHIELD_BLOCK, t);
    if (i(I_HERO, t)) {
      if (i(I_BLOCKING, t))
        return minimum(p(combat::HERO_MAX_BLOCK_CHANCE),
                       base + p(combat::HERO_ACTIVE_BLOCK_BONUS) +
                           (arrow ? shield * p(combat::HERO_SHIELD_ACTIVE_ARROW_MULTIPLIER) : 0.0));
      return base * p(combat::HERO_IDLE_BLOCK_MULTIPLIER) +
             (arrow ? shield * p(combat::HERO_SHIELD_IDLE_ARROW_MULTIPLIER) : 0.0);
    }
    if (arrow) {
      if (shield <= 0.0)
        return base * p(combat::UNSHIELDED_ARROW_BLOCK_MULTIPLIER);
      if (wall)
        shield += p(combat::AI_CMD_WALL_ARROW_BLOCK);
      return minimum(p(combat::SHIELD_ARROW_MAX_BLOCK), base * p(combat::SHIELD_ARROW_BONUS_MULTIPLIER) + shield);
    }
    return base;
  }

  // State.hurt. `s`: the source row, or -1 for none (`present` false) or a source out of the columns (`present` true,
  // see external_from).
  int64_t hurt(int t, double raw, int s, bool present, double pierce, int attack) {
    if (i(I_DEAD, t))
      return 0;
    const int64_t amount = after_armor(raw, r(R_ARMOR, t), pierce);
    r(R_HP, t) -= double(amount);
    r(R_MORALE, t) -= double(amount) * p(combat::HIT_MORALE_PER_DAMAGE) *
                      (present ? hit_morale_multiplier(t, source_at(s)) : 1.0);
    event(REC_HIT, attack, t, s, present, amount);
    if (r(R_HP, t) <= 0.0 && i(I_HERO, t) && !i(I_LAST_STAND_USED, t)) {
      const double recovery = r(R_LAST_STAND, t);
      if (recovery > 0.0) {
        i(I_LAST_STAND_USED, t) = 1;
        r(R_HP, t) = maximum(1.0, r(R_MAX_HP, t) * recovery);
        event(REC_LAST_STAND, attack, t, s, present, 0);
      }
    }
    if (r(R_HP, t) <= 0.0)
      kill(t, s, present, attack, amount);
    return amount;
  }

  // State.kill.
  void kill(int t, int s, bool present, int attack, int64_t amount) {
    if (i(I_DEAD, t))
      return;
    i(I_DEAD, t) = 1;
    r(R_HP, t) = 0.0;
    event(REC_DOWN, attack, t, s, present, amount);
    if (present && s >= 0) {
      i(I_KILLS, s) += 1;
      r(R_MORALE, s) = minimum(r(R_BASE_MORALE, s), r(R_MORALE, s) + p(combat::KILL_MORALE_BONUS));
      if (i(I_HERO, s)) {
        const double heal = r(R_KILL_HEAL, s);
        if (heal > 0.0)
          r(R_HP, s) = minimum(r(R_MAX_HP, s), r(R_HP, s) + r(R_MAX_HP, s) * heal);
      }
    }
    const Vec2 at = positions[t];
    const int64_t side = i(I_SIDE, t);
    const double radius = p(combat::DEATH_MORALE_RADIUS);
    // Every row within the radius in any order: each changes only its own morale (State.kill reads nearby() rows).
    const double ally_loss = i(I_LEADER, t) || i(I_HERO, t)
                                 ? p(combat::LEADER_DEATH_MORALE)
                                 : p(combat::ALLY_DEATH_MORALE) + double(i(I_TIER, t)) * p(combat::ALLY_DEATH_MORALE_PER_TIER);
    for (int row = 0; row < count; ++row) {
      if (double((positions[row] - at).length()) > radius || i(I_DEAD, row) || i(I_GONE, row))
        continue;
      if (i(I_SIDE, row) == side)
        r(R_MORALE, row) -= ally_loss;
      else
        r(R_MORALE, row) = minimum(r(R_BASE_MORALE, row), r(R_MORALE, row) + p(combat::ENEMY_DEATH_MORALE_BONUS));
    }
    if (i(I_COMPANION, t)) {
      for (int row = 0; row < count; ++row)
        if (i(I_SIDE, row) == side && double((positions[row] - at).length()) < radius)
          r(R_MORALE, row) -= p(combat::COMPANION_DOWN_MORALE_LOSS);
    }
    if (i(I_HERO, t) && side == 0 && !i(I_COMPANION, t)) {
      for (int slot = 0; slot < 3 && slot < group_count; ++slot)
        groups[slot].charge = true;
      if (group_count > 0)
        player_charge = true;
      for (int row = 0; row < count; ++row)
        if (i(I_SIDE, row) == side)
          r(R_MORALE, row) -= p(combat::HERO_DOWN_MORALE_LOSS);
      return;
    }
    if (i(I_HERO, t) || i(I_COMPANION, t) || !i(I_LEADER, t))
      return;
    const int64_t bond = i(I_LEADER_BOND, t);
    if (bond != 0) {
      if (!has_random) {
        record(REC_NO_RANDOM, ATTACK_NONE, t, -1, 0, 0, at, Vec2{}, 0.0, 0.0, 0.0);
        return;
      }
      for (int row = 0; row < count; ++row) {
        if (i(I_SIDE, row) == side && !i(I_DEAD, row) && !i(I_GONE, row) && i(I_LEADER_BOND, row) == bond &&
            r(R_LEADER_LOSS_CHANCE, row) > 0.0 && random() < r(R_LEADER_LOSS_CHANCE, row)) {
          i(I_LEADER, row) = 0;
          kill(row, -1, false, ATTACK_NONE, 0);
        }
      }
      // The reserve waiting behind the line loses its share: State keeps the reserve.
      record(REC_BOND_RESERVE, ATTACK_NONE, t, -1, 0, 0, at, Vec2{}, 0.0, 0.0, 0.0);
    } else {
      for (int row = 0; row < count; ++row)
        if (i(I_SIDE, row) == side)
          r(R_MORALE, row) -= p(combat::LEADER_GLOBAL_MORALE_LOSS);
    }
  }

  // Movement leaves the field: State.mark_gone in the columns; State does its bookkeeping from the record.
  void gone(int row) {
    if (i(I_GONE, row))
      return;
    i(I_GONE, row) = 1;
    record(REC_GONE, ATTACK_NONE, row, -1, 0, 0, positions[row], Vec2{}, 0.0, 0.0, r(R_FACING, row));
  }

  // CombatStep.shoot_unit: Combat.shoot of `a` at `t` (four draws of the scatter), the SHOT event, then the next shot
  // waits (the cooldown draw).
  void shoot(int a, int t) {
    const Vec2 target = positions[t];
    const double distance = (positions[a] - target).length();
    const double duration = flight_duration(a, distance);
    // Vector2 times a float, left to right: (velocity * duration) * AIM_VELOCITY_LEAD, each a float product.
    const Vec2 aim = target + velocities[t] * duration * p(combat::AIM_VELOCITY_LEAD);
    const double spread = p(combat::SHOT_BASE_SCATTER) + distance * r(R_ACCURACY, a);
    // The four draws in the order of the reference: x, then y.
    const double x1 = random();
    const double x2 = random();
    const double dx = (x1 + x2 - 1.0) * spread;
    const double y1 = random();
    const double y2 = random();
    const double dy = (y1 + y2 - 1.0) * spread;
    const Vec2 impact = aim + Vec2{float(dx), float(dy)};
    const int64_t weapon = i(I_WEAPON_KIND, a);
    projectiles.push(positions[a] - Vec2{0.0f, float(p(combat::PROJECTILE_START_HEIGHT))}, impact, 0.0, duration,
                     r(R_DAMAGE, a) * (i(I_WAVERING, a) ? p(combat::MORALE_WAVER_DAMAGE_MULTIPLIER) : 1.0),
                     r(R_PIERCE, a), i(I_SIDE, a), a, i(I_HISTORY_INDEX, a), Vec2{}, i(I_DAMAGE_TYPE, a),
                     (weapon == WEAPON_THROW ? SHOT_THROWING : 0) | (weapon == WEAPON_CROSSBOW ? SHOT_CROSSBOW : 0));
    event(REC_SHOT, ATTACK_PROJECTILE, a, -1, false, 0);
    r(R_ATTACK_COOLDOWN, a) =
        r(R_ATTACK_INTERVAL, a) * random_range(p(combat::AI_SHOOT_COOLDOWN_MIN), p(combat::AI_SHOOT_COOLDOWN_MAX));
  }

  // CombatStep.resolve_projectiles: every arrow flies `dt`, from the last one down; one that lands hits the nearest
  // enemy within his radius of the impact (Combat.arrow_hit) or nobody (a PROJECTILE_MISSED notice). The candidates
  // come from one grid query over the landing arrows, as projectile_candidates of the column backend, once there are
  // SPATIAL_MIN_UNITS rows and `spatial`; otherwise every row, in row order.
  void resolve(double dt, bool spatial, Vec2 arena) {
    Projectiles &pool = projectiles;
    const int n = pool.size();
    const bool grid = spatial && double(count) >= p(combat::SPATIAL_MIN_UNITS);
    landed.assign(n, 0);
    batches.clear();
    if (grid) {
      impacts.clear();
      for (int k = n - 1; k >= 0; --k)
        if (pool.time[k] + dt >= pool.duration[k])
          impacts.push_back(pool.impact[k]);
      if (!impacts.empty())
        batches = queries.query(
            ColumnView{count, capacity, reals, integers}, [this](int row) { return positions[row]; }, impacts, arena,
            p(combat::PROJECTILE_HIT_PADDING), p(combat::PROJECTILE_HIT_HEIGHT), p(combat::SPATIAL_CELL_SIZE));
    }
    int batch = 0;
    const Vec2 height{0.0f, float(p(combat::PROJECTILE_HIT_HEIGHT))};
    for (int k = n - 1; k >= 0; --k) {
      pool.time[k] += dt;
      if (pool.time[k] < pool.duration[k])
        continue;
      landed[k] = 1;
      int victim = -1;
      double closest = INFINITY;
      const auto consider = [&](int row) {
        if (i(I_SIDE, row) == pool.side[k] || i(I_DEAD, row) || i(I_GONE, row))
          return;
        const double distance = ((positions[row] - height) - pool.impact[k]).length();
        if (distance < r(R_COLLISION_RADIUS, row) + p(combat::PROJECTILE_HIT_PADDING) && distance < closest) {
          victim = row;
          closest = distance;
        }
      };
      if (grid) {
        for (int row : batches[batch])
          consider(row);
        ++batch;
      } else {
        for (int row = 0; row < count; ++row)
          consider(row);
      }
      if (victim >= 0)
        arrow_hit(k, victim);
      else
        miss(k);
    }
    pool.drop(landed);
  }

  // Combat.arrow_hit: arrow `k` lands on `t`. The forest and the brush catch part of the arrows (TERRAIN.md 4.4), a
  // shield blocks (the shield wall of #333 holds better), the siege wall covers the defenders behind it.
  void arrow_hit(int k, int t) {
    const Projectiles &pool = projectiles;
    bool present = false;
    const int s = source_of(k, present);
    if (terrain.valid()) {
      const uint8_t cover = terrain.cover_at(positions[t].x, positions[t].y);
      const double chance = cover == FOREST  ? p(combat::TERRAIN_FOREST_HIT_CHANCE)
                            : cover == BRUSH ? p(combat::TERRAIN_BRUSH_HIT_CHANCE)
                                             : 1.0;
      if (chance < 1.0 && random() >= chance) {
        miss(k);
        external_history = -1;
        return;
      }
    }
    const double incoming = angle(pool.origin[k] - positions[t]);
    const int64_t kind = i(I_GROUP_KIND, t), slot = i(I_COMMAND, t) * 3 + kind;
    const bool wall = r(R_SHIELD_BLOCK, t) > 0.0 && !i(I_HERO, t) && kind >= 0 && kind < 3 && slot >= 0 &&
                      slot < group_count && walls[slot];
    if (block(t, incoming, true, wall)) {
      event(REC_BLOCK, ATTACK_PROJECTILE, t, s, present, 0, incoming, p(combat::PROJECTILE_BLOCK_CONTACT_X));
      external_history = -1;
      return;
    }
    double raw = pool.damage[k] * random_range(p(combat::ARROW_DAMAGE_MIN), p(combat::ARROW_DAMAGE_MAX));
    if (siege)
      raw *= siege_cover(t, pool.origin[k]);
    raw *= r(R_PROJECTILE_DAMAGE_MULTIPLIER, t);
    const int64_t type = pool.damage_type[k];
    if (type == DAMAGE_NONE) {
      hurt(t, raw, s, present, pool.pierce[k], ATTACK_PROJECTILE);
    } else {
      const double armor = r(R_ARMOR, t);
      hurt(t, raw * type_multiplier(type, armor), s, present, type_pierce(type, armor, pool.pierce[k]),
           ATTACK_PROJECTILE);
    }
    external_history = -1;
  }

  // State.compact_inactive drops the rows `retired` (ascending, `n` of them): an arrow of a dropped shooter keeps his
  // position and Unit.dead, as Unit.detach_motion does; the others follow their shooter's new row.
  void detach_sources(const int32_t *retired, int n) {
    Projectiles &pool = projectiles;
    for (int k = 0; k < pool.size(); ++k) {
      const int64_t row = pool.source[k];
      if (row < 0)
        continue;
      const int32_t *at = std::lower_bound(retired, retired + n, int32_t(row));
      if (at != retired + n && *at == row) {
        pool.source[k] = -1;
        pool.source_at[k] = positions[row];
        pool.flags[k] = (pool.flags[k] & ~int64_t(SHOT_SOURCE_ALIVE)) | (i(I_DEAD, int(row)) ? 0 : SHOT_SOURCE_ALIVE);
      } else {
        pool.source[k] = row - int64_t(at - retired);
      }
    }
  }

  // State.hit_morale_multiplier (stage 1b): a blow from the flank or the rear of the target's formation costs more.
  double hit_morale_multiplier(int t, Vec2 from) {
    double facing = r(R_FACING, t);
    const int64_t kind = i(I_GROUP_KIND, t), slot = i(I_COMMAND, t) * 3 + kind;
    if (kind >= 0 && kind < 3 && slot >= 0 && slot < group_count) {
      const Frame &g = groups[slot];
      if (!g.charge || g.formed)
        facing = g.direction;
    }
    const Vec2 offset = from - positions[t];
    if (offset.x == 0 && offset.y == 0)
      return 1.0;
    const double a = turn(angle(offset), facing);
    if (a <= p(combat::AI_FIELD_FRONT_ARC))
      return 1.0;
    return a >= p(combat::AI_FIELD_REAR_ARC) ? p(combat::MORALE_REAR_HIT_MULTIPLIER)
                                             : p(combat::MORALE_FLANK_HIT_MULTIPLIER);
  }

private:
  static constexpr double PI = 3.14159265358979323846;
  // resolve()'s buffers, kept between ticks.
  std::vector<uint8_t> landed;
  std::vector<Vec2> impacts;
  std::vector<std::vector<int>> batches;
  ProjectileQueries queries;
  double p(combat::Parameter f) const { return parameters[f]; }
  double &r(R f, int row) { return reals[int(f) * capacity + row]; }
  int64_t &i(I f, int row) { return integers[int(f) * capacity + row]; }
  // GDScript's minf and maxf (Godot's MIN and MAX), operand order included; clampf is Godot's CLAMP.
  static double minimum(double a, double b) { return a < b ? a : b; }
  static double maximum(double a, double b) { return a > b ? a : b; }
  static double clamp(double v, double low, double high) { return v < low ? low : (v > high ? high : v); }
  // absf(wrapf(a - facing, -PI, PI)) with the engine's wrapf.
  double turn(double a, double facing) { return std::abs(wrap(a - facing, -PI, PI)); }
  Vec2 source_at(int s) const { return s >= 0 ? positions[s] : external_from; }

  // Combat._flight_duration.
  double flight_duration(int a, double distance) {
    const double speed = i(I_WEAPON_KIND, a) == WEAPON_THROW ? p(combat::THROW_SPEED) : p(combat::SHOT_SPEED);
    return distance / speed + p(combat::PROJECTILE_START_DELAY);
  }
  // The shooter of arrow `k` for hurt and the events: his row, or out of the columns the external source.
  int source_of(int k, bool &present) {
    const Projectiles &pool = projectiles;
    external_history = -1;
    if (pool.source[k] >= 0) {
      present = true;
      return int(pool.source[k]);
    }
    present = pool.history[k] >= 0;
    external_from = pool.source_at[k];
    external_alive = (pool.flags[k] & SHOT_SOURCE_ALIVE) != 0;
    external_history = pool.history[k];
    return -1;
  }
  // The PROJECTILE_MISSED notice of arrow `k`.
  void miss(int k) {
    const Projectiles &pool = projectiles;
    record(REC_MISS, ATTACK_PROJECTILE, -1, -1, 0, (pool.flags[k] & SHOT_THROWING) ? FLAG_THROWING : 0, pool.impact[k],
           pool.impact[k] - pool.origin[k], 0.0, 0.0, 0.0);
  }
  // SiegeWall.projectile_multiplier: a defender just behind the wall, out of the open gaps, shot from outside it.
  double siege_cover(int t, Vec2 origin) const {
    const Vec2 at = positions[t];
    if (integers[int(I_SIDE) * capacity + t] == 1 && at.x > wall_x && at.x < wall_x + p(combat::SIEGE_COVER_DEPTH) &&
        origin.x < wall_x && !in_gap(at.y))
      return p(combat::SIEGE_COVER_DAMAGE_MULTIPLIER) + p(combat::SIEGE_COVER_SKILL_SCALE) * siege_skill;
    return 1.0;
  }
  // SiegeWall.gap_at found an open gap.
  bool in_gap(double y) const {
    for (const Vec2 &gap : wall_gaps)
      if (y > gap.x && y < gap.y)
        return true;
    return false;
  }

  // Damage.after_armor.
  int64_t after_armor(double damage, double armor, double pierce) const {
    const double effective = armor * (1.0 - pierce);
    const int64_t amount =
        int64_t(std::floor(damage * (1.0 - effective / (effective + p(combat::ARMOR_SCALE))) + 0.5));
    const int64_t least = int64_t(p(combat::MIN_HIT_DAMAGE));
    return least > amount ? least : amount;
  }
  // DamageType.armor_class, pierce and multiplier, with the equipment tables of the packet.
  int armor_class(double armor) const {
    if (armor < p(combat::ARMOR_LIGHT_MAX))
      return 0;
    return armor < p(combat::ARMOR_MEDIUM_MAX) ? 1 : 2;
  }
  double type_pierce(int64_t kind, double armor, double extra) const {
    double base = 0.0;
    if (kind >= DAMAGE_CUT && kind <= DAMAGE_BLUNT)
      base = parameters[combat::CUT_PIERCE_CLASS_0 + int(kind - DAMAGE_CUT) * 3 + armor_class(armor)];
    return clamp(base + extra, 0.0, p(combat::DAMAGE_TYPE_PIERCE_CAP));
  }
  double type_multiplier(int64_t kind, double armor) const {
    return kind == DAMAGE_CUT && armor_class(armor) == 0 ? p(combat::LIGHT_ARMOR_CUT_MULTIPLIER) : 1.0;
  }
  // TerrainRules.strike_scale: higher ground, and the bank against a man wading in a ford.
  static bool wading(uint8_t cover) { return cover == FORD || cover == WATER; }
  double strike_scale(Vec2 at, Vec2 target) const {
    const int from = terrain.index(at.x, at.y), to = terrain.index(target.x, target.y);
    double scale = 1.0;
    if (relief && int(terrain.elevation[from]) - int(terrain.elevation[to]) >= p(combat::TERRAIN_HIGHER_STEP))
      scale *= p(combat::TERRAIN_HIGH_STRIKE_MULTIPLIER);
    if (wading(terrain.cover[from]) && !wading(terrain.cover[to]))
      scale /= p(combat::TERRAIN_BANK_DEFENSE);
    return scale;
  }

  void record(int kind, int attack, int target, int64_t source, int64_t amount, int64_t flags, Vec2 at, Vec2 from,
              double contact_a, double contact_b, double facing) {
    record_integers.insert(record_integers.end(), {int64_t(kind), int64_t(attack), int64_t(target), source,
                                                   amount, flags});
    record_reals.insert(record_reals.end(),
                        {double(at.x), double(at.y), double(from.x), double(from.y), contact_a, contact_b, facing});
  }
  // State.record_event: what it reads of the target and the source now.
  void event(int kind, int attack, int t, int s, bool present, int64_t amount, double contact_a = 0.0,
             double contact_b = 0.0) {
    int64_t flags = 0;
    if (r(R_HP, t) <= 0.0)
      flags |= FLAG_LETHAL;
    if (present) {
      flags |= FLAG_SOURCE;
      if (s >= 0 ? !i(I_DEAD, s) : external_alive)
        flags |= FLAG_SOURCE_ALIVE;
    }
    if (i(I_LEADER, t))
      flags |= FLAG_LEADER;
    const int64_t source = s >= 0 || !present || external_history < 0 ? int64_t(s) : -2 - external_history;
    record(kind, attack, t, source, amount, flags, positions[t], present ? source_at(s) : Vec2{}, contact_a,
           contact_b, r(R_FACING, t));
  }
};
} // namespace iron::battle
