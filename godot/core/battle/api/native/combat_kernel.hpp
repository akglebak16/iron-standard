#pragma once
#include "../../../../runtime/simulation/native/contact_solver.hpp"
#include "../../simulation/native/combat_parameters.hpp"
#include "../../simulation/native/unit_columns.hpp"
#include "terrain_grid.hpp"
#include <cmath>
#include <cstdint>
#include <functional>
#include <vector>
namespace iron::battle {
// ADR-027, part 6a: melee damage, block, charge, armour, hurt and kill of the battle, bit for bit the GDScript reference
// (rules/combat.gd strike, rules/block.gd, rules/charge.gd hit, rules/damage.gd, rules/terrain_rules.gd strike_scale,
// model/state.gd hurt, hit_morale_multiplier and kill). Sequential and engine-free like movement_kernel.hpp: the columns
// are borrowed for one call, the numbers come as one packet (combat_parameters.hpp), the engine's RNG and math arrive
// as functions, so every call happens at the same point of the rule and under the same condition as in the reference.
//
// The kernel does not build event dictionaries: it writes records (kind, rows, amount, flags; positions and facing at
// the moment of the event) that State parses right after the call, in their order, into the same events and the
// bookkeeping that lives in State (handles, retirements, missile losses, reserve, the Unit of a source that left).
class CombatKernel {
public:
  // The first five are Event.Kind; the others are State bookkeeping without an event.
  enum Record { REC_HIT, REC_BLOCK, REC_CHARGE, REC_DOWN, REC_LAST_STAND, REC_GONE = 100, REC_BOND_RESERVE, REC_NO_RANDOM };
  // Event.Attack.
  enum Attack { ATTACK_NONE, ATTACK_MELEE, ATTACK_PROJECTILE, ATTACK_CHARGE, ATTACK_COUNTER };
  // Record flags: what State.record_event reads at the moment of the event and may change before the batch ends.
  enum Flag { FLAG_LETHAL = 1, FLAG_SOURCE = 2, FLAG_SOURCE_ALIVE = 4, FLAG_LEADER = 8 };
  // Record layout: integers [kind, attack, target row, source row, amount, flags]; reals [target x, y, source x, y,
  // contact (block: the incoming angle and the contact distance, Vector2.from_angle in GDScript), target facing].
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
  std::vector<int64_t> record_integers;
  std::vector<double> record_reals;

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

  void record(int kind, int attack, int target, int source, int64_t amount, int64_t flags, Vec2 at, Vec2 from,
              double contact_a, double contact_b, double facing) {
    record_integers.insert(record_integers.end(), {int64_t(kind), int64_t(attack), int64_t(target),
                                                   int64_t(source), amount, flags});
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
    record(kind, attack, t, s, amount, flags, positions[t], present ? source_at(s) : Vec2{}, contact_a, contact_b,
           r(R_FACING, t));
  }
};
} // namespace iron::battle
