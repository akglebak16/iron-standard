extends RefCounted
## Port of src/03_battle.js chargeHit(), called from the melee movement mode.
const Config = preload("res://core/battle/config.gd")
const State = preload("res://core/battle/model/state.gd")
const Unit = preload("res://core/battle/model/unit.gd")
const Block = preload("res://core/battle/rules/block.gd")
const Event = preload("res://core/battle/combat_event.gd")
const TerrainRules = preload("res://core/battle/rules/terrain_rules.gd")

## `terrain` is State.terrain_rules: no charge from the forest, a ford or water (TERRAIN.md 4.4).
static func can_hit(attacker: Unit, target: Unit, terrain = null) -> bool:
	if not attacker.mounted or attacker.attack_range > 0.0 or attacker.charge_cooldown > 0.0 or attacker.velocity.length() <= Config.CHARGE_MIN_SPEED:
		return false
	if TerrainRules.no_charge(terrain, attacker.position):
		return false
	if target == null or target.side == attacker.side or target.dead or target.gone:
		return false
	return attacker.position.distance_to(target.position) < attacker.collision_radius + target.collision_radius + attacker.melee_reach + Config.CHARGE_EXTRA_REACH

## The reference of the charge; with the native combat kernel (ADR-027) the charge is the kernel's (State.native_charge).
static func hit(battle: State, attacker: Unit, target: Unit, rng: RandomNumberGenerator) -> int:
	if battle.native_combat():
		var dealt := battle.native_charge(attacker, target, rng)
		if dealt >= 0:
			return dealt
	var speed := attacker.velocity.length()
	attacker.charge_cooldown = Config.CHARGE_COOLDOWN
	var damage: float = attacker.damage * (Config.CHARGE_BASE_DAMAGE + speed / Config.CHARGE_SPEED_DAMAGE_DIVISOR)
	if attacker.wavering:
		damage *= Config.MORALE_WAVER_DAMAGE_MULTIPLIER
	if battle.terrain_rules != null:
		damage *= TerrainRules.strike_scale(battle.terrain_rules, attacker.position, target.position)
	var incoming := (attacker.position - target.position).angle()
	var front := absf(wrapf(incoming - target.facing, -PI, PI)) < Config.CHARGE_FRONT_ARC
	# Stage 1b: the charge shakes its victim, unless a spearman meets it face on.
	if not (target.anti_cavalry and front):
		target.morale -= Config.MORALE_CHARGE_SHOCK * battle.hit_morale_multiplier(target, attacker.position)
	if target.anti_cavalry and front and not target.fleeing:
		damage *= Config.CHARGE_ANTI_DAMAGE_MULTIPLIER
		battle.hurt(attacker, Config.CHARGE_COUNTER_DAMAGE * rng.randf_range(Config.CHARGE_COUNTER_RANDOM_MIN, Config.CHARGE_COUNTER_RANDOM_MAX), target, 0.0, rng, Event.Attack.COUNTER)
	elif front and Block.check(target, incoming, false, rng):
		damage *= Config.CHARGE_BLOCK_DAMAGE_MULTIPLIER
	target.position -= Vector2(cos(incoming), sin(incoming)) * (Config.CHARGE_KNOCKBACK / target.mass)
	attacker.velocity *= Config.CHARGE_ATTACKER_VELOCITY_MULTIPLIER
	attacker.attack_cooldown = maxf(attacker.attack_cooldown, Config.CHARGE_ATTACK_COOLDOWN)
	battle.record_event(Event.Kind.CHARGE, target, attacker, Event.Attack.CHARGE)
	return battle.hurt(target, damage, attacker, 0.0, rng, Event.Attack.CHARGE) if not target.dead and not target.gone else 0
