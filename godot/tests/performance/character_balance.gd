extends SceneTree
## Character balance probe (#308, step 1 #350): how strong the hero, the companions and the lords are, measured on the
## rules as they are. It only reads the rules and changes nothing in the game. Headless, fixed seeds (DESIGN.md 7.1).
##
##   godot --headless --path godot --script res://tests/performance/character_balance.gd -- \
##     --seeds=8 --seed=3080 --backend=native --out=balance.json --md=balance.md
##
## Sections of the report:
## - hero: the hero of every background (hero_origin.gd) at three stages of a campaign (level and kit), his figures,
##   his duels against typical squads and a lord, and the same battle of his army with him and without him;
## - companions: every companion of the catalogue, his figures, price and wage, duels and his share in a battle;
## - auto: the calculated battle of the map (auto_battle.gd, WorldCompanions.strength and auto_outcomes);
## - healing: hours a wounded companion and the hero need to be fit again (WorldCompanions.heal, world_state.gd).
## The hero is driven by a plain bot (he keeps among his men until the lines meet, then goes for the nearest enemy and
## strikes in reach, never blocks), his army and the companions by the reference AI of side 0: a player who orders a
## general charge and fights in the front line himself.
const Loader = preload("res://adapters/content/catalog_loader.gd")
const Factory = preload("res://core/battle/application/factory.gd")
const Setup = preload("res://core/battle/data/battle_setup.gd")
const HeroInput = preload("res://core/battle/application/hero_input.gd")
const BattleConfig = preload("res://core/battle/config.gd")
const BattleResult = preload("res://core/battle/rules/result.gd")
const Event = preload("res://core/battle/combat_event.gd")
const HeroStats = preload("res://core/battle/data/hero_stats.gd")
const HeroGear = preload("res://core/equipment/rules/hero_gear.gd")
const HeroOrigin = preload("res://core/campaign/world/hero_origin.gd")
const WorldCompanions = preload("res://core/campaign/world/world_companions.gd")
const AutoBattle = preload("res://core/campaign/world/auto_battle.gd")
const Rules = preload("res://core/campaign/world/party_rules.gd")
const CampaignConfig = preload("res://core/campaign/config.gd")
const CharacterConfig = preload("res://core/characters/config.gd")
const Progression = preload("res://core/characters/rules/progression.gd")
const PerkEffects = preload("res://core/characters/rules/perk_effects.gd")
const CompanionProfile = preload("res://core/characters/rules/companion_profile.gd")
const Columns = preload("res://adapters/godot/native/columns.gd")
const Contacts = preload("res://adapters/godot/native/contacts.gd")
const Movement = preload("res://adapters/godot/native/movement.gd")

const VERSION := 1
const TICK_SECONDS := 1.0 / 60.0
const HERO_CULTURE := "kin" # Foot culture: the backgrounds are compared on the same kit, without the steppe horse.
const ENEMY_CULTURE := "emp"
## Three stages of a campaign: the level the hero has reached and the kit he could have bought by then.
## Every level gives 2 attribute points (Progression.HERO_ATTRIBUTE_POINTS); the probe spends them on Strength and
## Vitality in turn, the plain fighting build. Perks stay unchosen: the probe measures attributes and kit.
const STAGES := {
	"start": {"name": "Старт", "lvl": 1, "kit": {}}, # A new hero: the legacy start kit of WorldState.create.
	"mid": {"name": "Середина", "lvl": 5, "kit": {"head": "head_nasal", "body": "body_mail", "hands": "hands_reinf",
		"legs": "legs_greaves", "melee": "sword_knight", "ranged": null, "shield": "shield_banded", "horse": null}},
	"late": {"name": "Поздно", "lvl": 10, "kit": {"head": "head_kettle", "body": "body_scale", "hands": "hands_mail",
		"legs": "legs_mail", "melee": "sword_master", "ranged": null, "shield": "shield_heraldic", "horse": null}},
}
const STAGE_ORDER := ["start", "mid", "late"]
## The hero or a companion alone against a typical squad. "leader": the strongest man is a named lord
## (army_builder.gd: health x1.9, damage x1.3, morale 200), as in a battle against a lord's army.
const DUELS := [
	{"id": "bandits", "name": "6 разбойников (b1)", "army": [{"type": "b1", "n": 6}], "faction": "bandit"},
	{"id": "recruits", "name": "6 новобранцев (e1)", "army": [{"type": "e1", "n": 6}], "faction": ENEMY_CULTURE},
	{"id": "veterans", "name": "3 бойца 2-го уровня (e2)", "army": [{"type": "e2", "n": 3}], "faction": ENEMY_CULTURE},
	{"id": "elite", "name": "2 бойца 3-го уровня (e3)", "army": [{"type": "e3", "n": 2}], "faction": ENEMY_CULTURE},
	{"id": "rider", "name": "1 всадник 3-го уровня (e3c)", "army": [{"type": "e3c", "n": 1}], "faction": ENEMY_CULTURE},
	{"id": "lord", "name": "Лорд один (e3, предводитель)", "army": [{"type": "e3", "n": 1}], "faction": ENEMY_CULTURE, "leader": true},
]
const COMPANION_DUELS := ["recruits", "elite", "lord"]
## Battles of the player's army against an army of about the same strength (party_rules.gd strength), one per stage.
const LINES := {
## The enemy is picked so that the army alone wins about half of the early and middle battles (6 seeds, 2026-12-05):
## 13 bandits beat the start army without the hero almost always, 10 about every other time; 30 men of the empire
## lose to the middle army every time, 33 win five times of six.
	"start": {"name": "Ранний бой: стартовый отряд (10) против 10 разбойников",
		"player": [{"type": "f1", "n": 6}, {"type": "f2a", "n": 3}, {"type": "f2s", "n": 1}],
		"enemy": [{"type": "b1", "n": 6}, {"type": "b1a", "n": 2}, {"type": "b2", "n": 2}], "enemy_faction": "bandit"},
	"mid": {"name": "Средний бой: 30 против 31",
		"player": [{"type": "f1", "n": 12}, {"type": "f2", "n": 6}, {"type": "f2a", "n": 6}, {"type": "f2s", "n": 4}, {"type": "f3", "n": 2}],
		"enemy": [{"type": "e1", "n": 12}, {"type": "e2", "n": 7}, {"type": "e2a", "n": 6}, {"type": "e2s", "n": 4}, {"type": "e3", "n": 2}], "enemy_faction": ENEMY_CULTURE},
	"late": {"name": "Поздний бой: 40 ветеранов против 40",
		"player": [{"type": "f2", "n": 14}, {"type": "f3", "n": 8}, {"type": "f2a", "n": 6}, {"type": "f3a", "n": 6}, {"type": "f3c", "n": 6}],
		"enemy": [{"type": "e2", "n": 14}, {"type": "e3", "n": 8}, {"type": "e2a", "n": 6}, {"type": "e3a", "n": 6}, {"type": "e3c", "n": 6}], "enemy_faction": ENEMY_CULTURE},
}
## The companion battles: a companion joins the hero of the "retainer" background at the stage, at this level.
const COMPANION_LINES := {"start": 1, "mid": 5}
const COMPANION_LEVELS := [1, 5, 10]
const BASE_ORIGIN := "retainer"
## Map healing per hour (world_state.gd hour_tick): in a town, on the march, standing in the field.
const HEAL_RATES := {"town": 0.035, "march": 0.006, "field": 0.014}
const AUTO_SAMPLES := 2000
const HERO_WAIT_SECONDS := 40.0 # The hero joins in after this even when the lines have not met (archers only).
const HERO_KEEP_DISTANCE := 50.0
const CONTACT_ATTACKS := [Event.Attack.MELEE, Event.Attack.CHARGE, Event.Attack.COUNTER]

static func default_options() -> Dictionary:
	return {"seeds": 8, "seed": 3080, "max_seconds": 150.0, "backend": "native", "sections": ["hero", "companions", "auto", "healing"],
		"origins": HeroOrigin.ORDER.duplicate(), "companions": [], "stages": STAGE_ORDER.duplicate(), "duels": duel_ids()}

static func duel_ids() -> Array:
	return DUELS.map(func(d): return d.id)

func _initialize() -> void:
	var options := default_options()
	var out := ""
	var md := ""
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--seeds="): options.seeds = int(arg.trim_prefix("--seeds="))
		elif arg.begins_with("--seed="): options.seed = int(arg.trim_prefix("--seed="))
		elif arg.begins_with("--max-seconds="): options.max_seconds = float(arg.trim_prefix("--max-seconds="))
		elif arg.begins_with("--backend="): options.backend = arg.trim_prefix("--backend=")
		elif arg.begins_with("--sections="): options.sections = Array(arg.trim_prefix("--sections=").split(","))
		elif arg.begins_with("--origins="): options.origins = Array(arg.trim_prefix("--origins=").split(","))
		elif arg.begins_with("--companions="): options.companions = Array(arg.trim_prefix("--companions=").split(","))
		elif arg.begins_with("--stages="): options.stages = Array(arg.trim_prefix("--stages=").split(","))
		elif arg.begins_with("--duels="): options.duels = Array(arg.trim_prefix("--duels=").split(","))
		elif arg.begins_with("--out="): out = arg.trim_prefix("--out=")
		elif arg.begins_with("--md="): md = arg.trim_prefix("--md=")
	var defs := Loader.registry()
	if defs.is_empty():
		push_error("Catalogs failed to load")
		quit(1)
		return
	var report := run(options, defs)
	if report.has("error"):
		push_error(report.error)
		quit(1)
		return
	var text := markdown(report)
	print(text)
	for pair in [[out, JSON.stringify(report, "  ") + "\n"], [md, text]]:
		if pair[0].is_empty(): continue
		var file := FileAccess.open(pair[0], FileAccess.WRITE)
		if file == null:
			push_error("Cannot write %s" % pair[0])
			quit(1)
			return
		file.store_string(pair[1])
	quit(0)

static func validate(options: Dictionary, defs: Dictionary) -> String:
	if int(options.seeds) < 1 or float(options.max_seconds) <= 0.0: return "Invalid seeds or max seconds"
	if options.backend not in ["native", "gdscript"]: return "Unknown backend: %s" % options.backend
	for origin in options.origins:
		if not HeroOrigin.ORIGINS.has(origin): return "Unknown background: %s" % origin
	for id in options.companions:
		if defs.companions.get_companion(id).is_empty(): return "Unknown companion: %s" % id
	for stage in options.stages:
		if not STAGES.has(stage): return "Unknown stage: %s" % stage
	for duel in options.duels:
		if duel not in duel_ids(): return "Unknown duel: %s" % duel
	for section in options.sections:
		if section not in ["hero", "companions", "auto", "healing"]: return "Unknown section: %s" % section
	return ""

static func run(options: Dictionary, defs: Dictionary) -> Dictionary:
	var problem := validate(options, defs)
	if not problem.is_empty(): return {"error": problem}
	var ids: Array = options.companions if not options.companions.is_empty() else companion_ids(defs)
	var report := {"version": VERSION, "engine": Engine.get_version_info().string, "options": options.duplicate(true),
		"troops": troop_cards(defs), "lord": lord_card(defs)}
	if "hero" in options.sections: report.hero = hero_section(options, defs)
	if "companions" in options.sections:
		report.companions = companion_section(options, defs, ids)
		if report.companions.has("error"): return {"error": report.companions.error}
	if "auto" in options.sections: report.auto = auto_section(options, defs, ids)
	if "healing" in options.sections: report.healing = healing_section(options, defs, report.get("companions", {}))
	if report.has("hero") and report.hero.has("error"): return {"error": report.hero.error}
	return report

## The catalogue order, so the tables read the same on every run.
static func companion_ids(defs: Dictionary) -> Array:
	var ids: Array = defs.companions.ids()
	return ids

# --- Profiles -----------------------------------------------------------------------------------------------------

## A new hero as WorldState.create makes him, his background applied, grown to the stage's level and kit.
static func hero_profile(origin: String, stage: String) -> Dictionary:
	var hero := {"name": "Герой", "lvl": 1, "xp": 0, "pts": HeroOrigin.START_POINTS, "pp": 1, "perks": [], "str": 1, "vit": 1,
		"agi": 1, "int": 1, "cha": 1, "armor": 0, "weapon": 0, "shield": 0, "horse": 0, "hp": 1.0, "seed": 1}
	if not HeroOrigin.apply(hero, origin): return {}
	Progression.gain_hero_xp(hero, xp_to_level(int(STAGES[stage].lvl)))
	var spend := ["str", "vit"]
	for i in int(hero.pts):
		hero[spend[i % spend.size()]] = int(hero[spend[i % spend.size()]]) + 1
	hero.pts = 0
	if not STAGES[stage].kit.is_empty():
		hero.eq = STAGES[stage].kit.duplicate()
		hero.sel = "melee"
	return hero

## Experience from level 1 to `level` (Progression._level_cost).
static func xp_to_level(level: int) -> int:
	var xp := 0
	for l in range(1, level):
		xp += Progression.BASE_LEVEL_XP + l * Progression.LEVEL_XP_STEP
	return xp

## A companion from the catalogue at `level`, grown by his own growth list (Progression.gain_companion_xp).
static func companion_profile(id: String, level: int, defs: Dictionary) -> Dictionary:
	var definition: Dictionary = defs.companions.get_companion(id)
	var resolved := CompanionProfile.resolve({"id": id}, defs.companions)
	if resolved.is_empty(): return {}
	var profile: Dictionary = resolved.profile.duplicate(true)
	profile.xp = 0
	Progression.gain_companion_xp(profile, xp_to_level(level), definition.grow)
	return profile

## Battle figures of a hero or companion profile with its gear: the same formulas as HeroStats.apply.
static func card(profile: Dictionary, defs: Dictionary) -> Dictionary:
	var gear := HeroGear.resolve(profile, defs.gear)
	var effects := PerkEffects.own(profile, defs.perks)
	var figures := HeroStats.preview(profile, gear, effects)
	var max_hp := roundf((BattleConfig.HERO_BASE_HEALTH + float(profile.get("vit", 0)) * BattleConfig.HERO_HEALTH_PER_VITALITY) * (1.0 + float(effects.get("hp", 0.0))))
	var weapon: Dictionary = gear.weapon
	return {"hp": max_hp, "armor": figures.armor, "damage": snappedf(figures.damage, 0.1), "interval": snappedf(figures.attack_interval_seconds, 0.01),
		"dps": snappedf(figures.damage / maxf(0.01, figures.attack_interval_seconds), 0.1), "speed": snappedf(figures.speed, 0.1),
		"block": figures.block, "weapon": str(weapon.get("id", "")), "ranged": weapon.get("slot") == "ranged", "mounted": bool(gear.mounted),
		"attrs": [int(profile.get("str", 0)), int(profile.get("vit", 0)), int(profile.get("agi", 0)), int(profile.get("int", 0)), int(profile.get("cha", 0))]}

static func troop_cards(defs: Dictionary) -> Array:
	var out: Array = []
	for id in ["b1", "b2", "e1", "e2", "e3", "e3c", "f1", "f2", "f3", "f3c"]:
		var t: Dictionary = defs.troops.get_troop(id)
		out.append({"id": id, "tier": int(t.tier), "hp": float(t.hp), "armor": float(t.arm), "damage": float(t.dmg), "interval": float(t.cd),
			"dps": snappedf(float(t.dmg) / float(t.cd), 0.1), "auto_strength": snappedf(Rules.strength([{"type": id, "n": 1}], troop_info(defs)), 0.01)})
	return out

## A named lord on the field: the strongest man of the army, lifted by the leader rule (army_builder.gd).
static func lord_card(defs: Dictionary) -> Dictionary:
	var t: Dictionary = defs.troops.get_troop("e3")
	return {"troop": "e3", "hp": float(t.hp) * BattleConfig.LEADER_HEALTH_MULTIPLIER, "armor": float(t.arm),
		"damage": float(t.dmg) * BattleConfig.LEADER_DAMAGE_MULTIPLIER, "interval": float(t.cd), "morale": BattleConfig.LEADER_BASE_MORALE,
		"auto_strength": 0.0}

static func troop_info(defs: Dictionary) -> Dictionary:
	var info := {}
	for faction in ["bandit", "kin", "emp"]:
		for t in defs.troops.for_faction(faction):
			info[t.id] = {"tier": t.tier, "mounted": t.mounted, "pw": t.get("pw", 1.0)}
	return info

# --- Battles ------------------------------------------------------------------------------------------------------

## One battle to the decision or max_seconds. spec: player (army), enemy, enemy_faction, leader, hero (profile; empty:
## the hero leaves before the battle), companions (profiles). Only reads the state.
static func fight(spec: Dictionary, seed: int, options: Dictionary, defs: Dictionary) -> Dictionary:
	var setup := Setup.new()
	setup.seed = seed
	setup.player_faction = HERO_CULTURE
	setup.enemy_faction = str(spec.enemy_faction)
	setup.player_army.assign(spec.get("player", []).duplicate(true))
	setup.enemy_army.assign(spec.enemy.duplicate(true))
	setup.enemy_leader_name = "Лорд" if spec.get("leader", false) else ""
	setup.hero_troop = "f3"
	var hero_profile: Dictionary = spec.get("hero", {})
	setup.hero_profile = hero_profile.duplicate(true) if not hero_profile.is_empty() else hero_profile_or_default()
	setup.companion_profiles.assign(spec.get("companions", []).duplicate(true))
	setup.hero_position = BattleConfig.HERO_START
	setup.player_ai_profile = BattleConfig.AI_PROFILE_REFERENCE
	setup.enemy_ai_profile = BattleConfig.AI_PROFILE_REFERENCE
	var native: bool = options.backend == "native"
	var session = Factory.create(setup, defs.troops, defs.gear, defs.perks, defs.companions, Contacts.create() if native else Callable(),
		Movement.create() if native else Callable(), Columns.create() if native else null)
	if session == null: return {"error": "cannot create battle"}
	var state = session._state
	var hero = session._hero
	var playing := not hero_profile.is_empty()
	if not playing: state.mark_gone(hero)
	var soldiers := [0, 0]
	for unit in state.units:
		if not unit.hero and not unit.companion: soldiers[unit.side] += 1
	var input := HeroInput.new()
	var max_ticks := ceili(float(options.max_seconds) / TICK_SECONDS)
	var tick := 0
	var hero_down_at := -1.0
	var contact: bool = soldiers[0] == 0 # Alone, the hero goes in at once; with an army he waits for the lines to meet.
	while tick < max_ticks:
		if playing and not hero.dead: drive(session, input, not contact and tick * TICK_SECONDS < HERO_WAIT_SECONDS)
		session.step()
		tick += 1
		if playing and hero.dead and hero_down_at < 0.0: hero_down_at = tick * TICK_SECONDS
		for event in session.take_events():
			if not contact and event.kind in [Event.Kind.HIT, Event.Kind.BLOCK] and event.attack in CONTACT_ATTACKS: contact = true
		if session._outcome in [session.Outcome.VICTORY, session.Outcome.DEFEAT]: break
	var dead := [0, 0]
	for unit in state.units:
		if not unit.hero and not unit.companion and unit.dead: dead[unit.side] += 1
	var result := {"win": session._outcome == session.Outcome.VICTORY, "decided": session._outcome in [session.Outcome.VICTORY, session.Outcome.DEFEAT],
		"seconds": snappedf(tick * TICK_SECONDS, 0.01), "soldiers": soldiers,
		"losses": [float(dead[0]) / maxi(1, soldiers[0]), float(dead[1]) / maxi(1, soldiers[1])], "comps": {}}
	if playing:
		var built := BattleResult.build(state, hero, RandomNumberGenerator.new(), tick * TICK_SECONDS, result.win)
		result.hero = {"kills": hero.kills, "down": hero.dead, "hp": snappedf(clampf(hero.hp / hero.max_hp, 0.0, 1.0), 0.001),
			"down_at": hero_down_at, "xp": float(built.xp)}
	for unit in state.units:
		if unit.companion and unit.side == 0:
			result.comps[unit.companion_id] = {"kills": unit.kills, "down": unit.dead, "hp": snappedf(clampf(unit.hp / unit.max_hp, 0.0, 1.0) if not unit.dead else 0.0, 0.001)}
	return result

## Factory needs a profile to build the hero's figures; a hero who leaves before the battle keeps the plain start one.
static func hero_profile_or_default() -> Dictionary:
	return hero_profile(BASE_ORIGIN, "start")

## The hero bot. Until his army meets the enemy in melee (`wait`) he keeps to the middle of his own men and strikes only
## who comes into reach; then he runs to the nearest enemy (the ones not running away first), faces him and strikes.
static func drive(session, input: HeroInput, wait := false) -> void:
	var hero = session._hero
	var best = null
	var best_score := INF
	for unit in session._state.active_units:
		if unit.side == hero.side or unit.dead or unit.gone: continue
		var score: float = hero.position.distance_squared_to(unit.position) * (9.0 if unit.fleeing else 1.0)
		if score < best_score:
			best = unit
			best_score = score
	if best == null:
		input.move = Vector2.ZERO
		input.attack = false
		session.set_hero_input(input)
		return
	var delta: Vector2 = best.position - hero.position
	var weapon: Dictionary = hero.hero_weapon
	var reach: float = BattleConfig.HERO_ATTACK_DISTANCE + BattleConfig.HERO_WEAPON_BASE_REACH + float(weapon.get("reach", 0.0)) 		+ (BattleConfig.HERO_MOUNTED_ATTACK_REACH if hero.mounted else 0.0) + float(best.collision_radius)
	var distance := delta.length()
	input.face = delta.angle()
	input.block = false
	input.attack = distance <= reach
	if wait and distance > reach:
		var home: Vector2 = session._state.centroid(0) - hero.position
		input.move = home.normalized() if home.is_finite() and home.length() > HERO_KEEP_DISTANCE else Vector2.ZERO
		input.sprint = false
	else:
		input.move = delta.normalized() if distance > reach * 0.7 or hero.mounted else Vector2.ZERO
		input.sprint = distance > 250.0
	session.set_hero_input(input)

## Mean of `key` over runs; nested keys by "a.b".
static func mean(runs: Array, key: String) -> float:
	if runs.is_empty(): return 0.0
	var total := 0.0
	for run in runs:
		var value: Variant = run
		for part in key.split("."):
			value = value.get(part, 0.0) if value is Dictionary else 0.0
		total += float(value) if not value is bool else (1.0 if value else 0.0)
	return total / runs.size()

static func summary(runs: Array, who := "hero", id := "") -> Dictionary:
	var out := {"runs": runs.size(), "win": snappedf(mean(runs, "win"), 0.001), "losses": snappedf(mean(runs, "losses_own"), 0.001),
		"enemy_losses": snappedf(mean(runs, "losses_enemy"), 0.001), "seconds": snappedf(mean(runs, "seconds"), 0.1)}
	var own: Array = []
	for run in runs:
		own.append(run.hero if who == "hero" and run.has("hero") else run.comps.get(id, {}))
	if who == "hero" and not runs.is_empty() and not runs[0].has("hero"): return out
	out.kills = snappedf(mean(own, "kills"), 0.01)
	out.down = snappedf(mean(own, "down"), 0.001)
	out.hp = snappedf(mean(own, "hp"), 0.001)
	if who == "hero": out.xp = snappedf(mean(own, "xp"), 0.1)
	return out

static func series(spec: Dictionary, options: Dictionary, defs: Dictionary) -> Array:
	var runs: Array = []
	for i in int(options.seeds):
		var r := fight(spec, int(options.seed) + i, options, defs)
		if r.has("error"): return [r]
		r.losses_own = r.losses[0]
		r.losses_enemy = r.losses[1]
		runs.append(r)
	return runs

static func duel_spec(duel: Dictionary) -> Dictionary:
	return {"enemy": duel.army, "enemy_faction": duel.faction, "leader": duel.get("leader", false)}

static func line_spec(stage: String) -> Dictionary:
	var line: Dictionary = LINES[stage]
	return {"player": line.player, "enemy": line.enemy, "enemy_faction": line.enemy_faction}

# --- Sections -----------------------------------------------------------------------------------------------------

static func hero_section(options: Dictionary, defs: Dictionary) -> Dictionary:
	var cards := {}
	var duels := {}
	var lines := {}
	var baseline := {}
	for stage in options.stages:
		var runs := series(line_spec(stage), options, defs)
		if not runs.is_empty() and runs[0].has("error"): return {"error": runs[0].error}
		baseline[stage] = summary(runs)
	for origin in options.origins:
		cards[origin] = {}
		duels[origin] = {}
		lines[origin] = {}
		for stage in options.stages:
			var profile := hero_profile(origin, stage)
			if profile.is_empty(): return {"error": "cannot build hero %s %s" % [origin, stage]}
			cards[origin][stage] = card(profile, defs)
			duels[origin][stage] = {}
			for duel in DUELS:
				if duel.id not in options.duels: continue
				var duel_fight := duel_spec(duel)
				duel_fight.hero = profile
				var duel_runs := series(duel_fight, options, defs)
				if not duel_runs.is_empty() and duel_runs[0].has("error"): return {"error": duel_runs[0].error}
				duels[origin][stage][duel.id] = summary(duel_runs)
			var spec := line_spec(stage)
			spec.hero = profile
			var runs := series(spec, options, defs)
			if not runs.is_empty() and runs[0].has("error"): return {"error": runs[0].error}
			lines[origin][stage] = summary(runs)
	return {"cards": cards, "duels": duels, "lines": lines, "baseline": baseline}

static func companion_section(options: Dictionary, defs: Dictionary, ids: Array) -> Dictionary:
	var cards := {}
	var duels := {}
	var lines := {}
	var baseline := {}
	var stages: Array = COMPANION_LINES.keys().filter(func(stage): return stage in options.stages)
	for stage in stages:
		var spec := line_spec(stage)
		spec.hero = hero_profile(BASE_ORIGIN, stage)
		var runs := series(spec, options, defs)
		if not runs.is_empty() and runs[0].has("error"): return {"error": runs[0].error}
		baseline[stage] = summary(runs)
	for id in ids:
		var definition: Dictionary = defs.companions.get_companion(id)
		cards[id] = {"name": definition.name, "role": definition.get("role", ""), "price": int(definition.price), "wage": int(definition.wage),
			"skills": definition.sk.duplicate(true), "perks": definition.perks.duplicate(), "fixed": definition.get("fixed", ""), "levels": {}}
		for level in COMPANION_LEVELS:
			var profile := companion_profile(id, level, defs)
			if profile.is_empty(): return {"error": "cannot build companion %s" % id}
			var c := card(profile, defs)
			c.auto_strength = snappedf(WorldCompanions.strength({"comps": [profile]}), 0.01)
			c.skills = CompanionProfile.resolve(profile, defs.companions).party_effects
			cards[id].levels[str(level)] = c
		duels[id] = {}
		for duel in DUELS:
			if duel.id not in COMPANION_DUELS or duel.id not in options.duels: continue
			var spec := duel_spec(duel)
			spec.companions = [companion_profile(id, 1, defs)]
			var runs := series(spec, options, defs)
			if not runs.is_empty() and runs[0].has("error"): return {"error": runs[0].error}
			duels[id][duel.id] = summary(runs, "companion", id)
		lines[id] = {}
		for stage in stages:
			var spec := line_spec(stage)
			spec.hero = hero_profile(BASE_ORIGIN, stage)
			spec.companions = [companion_profile(id, int(COMPANION_LINES[stage]), defs)]
			var runs := series(spec, options, defs)
			if not runs.is_empty() and runs[0].has("error"): return {"error": runs[0].error}
			var s := summary(runs, "companion", id)
			s.hero = summary(runs)
			lines[id][stage] = s
	return {"cards": cards, "duels": duels, "lines": lines, "baseline": baseline}

## The calculated battle of the map. The hero adds a flat 10 to the side (auto_battle.gd), the companions their
## compStr; the lord of a map party adds nothing (party_roster.gd strength_of counts the troops only).
static func auto_section(options: Dictionary, defs: Dictionary, ids: Array) -> Dictionary:
	var info := troop_info(defs)
	var rng := RandomNumberGenerator.new()
	rng.seed = int(options.seed)
	var stages := {}
	for stage in STAGE_ORDER:
		var line: Dictionary = LINES[stage]
		var mine := Rules.strength(line.player, info)
		var theirs := Rules.strength(line.enemy, info)
		var wins := 0
		var hp := 0.0
		for i in AUTO_SAMPLES:
			var res := AutoBattle.resolve(line.player, {"hp": 1.0}, line.enemy, info, rng)
			wins += 1 if res.win else 0
			hp += float(res.heroHp)
		stages[stage] = {"army": snappedf(mine, 0.1), "enemy": snappedf(theirs, 0.1), "hero": 10.0, "hero_share": snappedf(10.0 / (mine + 10.0), 0.001),
			"win": snappedf(float(wins) / AUTO_SAMPLES, 0.001), "hero_hp": snappedf(hp / AUTO_SAMPLES, 0.001),
			"win_without_hero": snappedf(win_chance(mine, theirs, rng), 0.001)}
	# Companions after a calculated battle: health lost from full health, wins and losses (auto_outcomes).
	var comps := WorldCompanions.new(null, defs.companions, rng)
	var party := {"comps": [{"id": "probe", "hp": 1.0, "lvl": 1, "eq": {}}]}
	var outcomes := {}
	for win in [true, false]:
		var lost := 0.0
		var low := 1.0
		for i in AUTO_SAMPLES:
			party.comps[0].hp = 1.0
			var o: Dictionary = comps.auto_outcomes(party, win)
			lost += 1.0 - float(o.probe.hp)
			low = minf(low, float(o.probe.hp))
		outcomes["win" if win else "loss"] = {"lost": snappedf(lost / AUTO_SAMPLES, 0.001), "lowest": snappedf(low, 0.001)}
	# How many calculated losses in a row a companion from full health stands before he is unfit (< 0.25).
	var streak := 0.0
	for i in AUTO_SAMPLES:
		party.comps[0].hp = 1.0
		var n := 0
		while WorldCompanions.fit(party.comps[0]) and n < 10:
			party.comps[0].hp = comps.auto_outcomes(party, false).probe.hp
			n += 1
		streak += n
	outcomes.losses_to_unfit = snappedf(streak / AUTO_SAMPLES, 0.01)
	var per_companion := {}
	for id in ids:
		var definition: Dictionary = defs.companions.get_companion(id)
		per_companion[id] = {}
		for level in COMPANION_LEVELS:
			var s := WorldCompanions.strength({"comps": [companion_profile(id, level, defs)]})
			per_companion[id][str(level)] = {"strength": snappedf(s, 0.01),
				"per_100_gold": snappedf(s * 100.0 / float(definition.price), 0.01) if int(definition.price) > 0 else -1.0,
				"per_wage": snappedf(s / float(definition.wage), 0.01) if int(definition.wage) > 0 else -1.0}
	return {"stages": stages, "outcomes": outcomes, "companions": per_companion}

## Chance to win a calculated battle with `mine` against `theirs` and no hero bonus: the same draw as auto_battle.gd.
static func win_chance(mine: float, theirs: float, rng: RandomNumberGenerator) -> float:
	var wins := 0
	for i in AUTO_SAMPLES:
		if mine * rng.randf_range(0.8, 1.25) >= theirs * rng.randf_range(0.8, 1.25): wins += 1
	return float(wins) / AUTO_SAMPLES

## Hours to be fit again (WorldCompanions.fit) and whole, from the health a battle leaves. The hourly rate is the one
## of world_state.gd hour_tick: base x (1 + (Intelligence - 1) x 0.04 + party "heal" effect).
static func healing_section(options: Dictionary, defs: Dictionary, companions: Dictionary) -> Dictionary:
	var healers := {"none": 0.0}
	for id in ["anselm", "vikenty"]:
		var definition: Dictionary = defs.companions.get_companion(id)
		if definition.is_empty() or not definition.sk.has("heal"): continue
		healers[id + "_1"] = float(definition.sk.heal[0])
		healers[id + "_3"] = float(definition.sk.heal[2])
	if healers.has("anselm_1") and healers.has("vikenty_1"): healers["anselm_3+vikenty_3"] = healers.anselm_3 + healers.vikenty_3
	var from := {"down": CampaignConfig.COMPANION_MIN_RECOVERY_HEALTH, "auto_loss": 0.4, "hero_down": CampaignConfig.HERO_MIN_RECOVERY_HEALTH}
	var hours := {}
	for start in from:
		hours[start] = {}
		for place in HEAL_RATES:
			hours[start][place] = {}
			for healer in healers:
				var rate: float = HEAL_RATES[place] * (1.0 + float(healers[healer]))
				hours[start][place][healer] = {"fit": hours_to(from[start], CharacterConfig.COMPANION_FIT_HEALTH, rate), "whole": hours_to(from[start], 1.0, rate)}
	var downs := {}
	for id in companions.get("lines", {}):
		downs[id] = {}
		for stage in companions.lines[id]:
			downs[id][stage] = {"down": companions.lines[id][stage].get("down", 0.0), "hp": companions.lines[id][stage].get("hp", 0.0)}
	return {"rates": HEAL_RATES.duplicate(), "healers": healers, "from": from, "hours": hours, "downs": downs}

## Whole hours of WorldCompanions.heal at `rate` from `from` to at least `to`.
static func hours_to(from: float, to: float, rate: float) -> int:
	var p := {"comps": [{"hp": from}]}
	var h := 0
	while float(p.comps[0].hp) < to - 0.000001 and h < 10000:
		WorldCompanions.heal(p, rate)
		h += 1
	return h

# --- Markdown -----------------------------------------------------------------------------------------------------

static func pct(v: Variant) -> String:
	return "%d%%" % roundi(float(v) * 100.0)

static func markdown(report: Dictionary) -> String:
	var lines: Array[String] = []
	var o: Dictionary = report.options
	lines.append("<!-- character_balance.gd v%d, %s, seeds %d from %d, backend %s -->" % [report.version, report.engine, o.seeds, o.seed, o.backend])
	lines.append("### Типовые бойцы и лорд")
	lines.append("| Боец | Ур. | Здоровье | Броня | Урон | Пауза, с | Урон/с | Сила в автобое |")
	lines.append("|---|---|---|---|---|---|---|---|")
	for t in report.troops:
		lines.append("| %s | %d | %d | %d | %d | %.2f | %.1f | %.2f |" % [t.id, t.tier, t.hp, t.armor, t.damage, t.interval, t.dps, t.auto_strength])
	var l: Dictionary = report.lord
	lines.append("| лорд (e3) | 3 | %d | %d | %.1f | %.2f | %.1f | 0 (не считается) |" % [l.hp, l.armor, l.damage, l.interval, l.damage / l.interval])
	if report.has("hero"): _hero_md(report.hero, lines)
	if report.has("companions"): _companions_md(report.companions, report.get("auto", {}), lines)
	if report.has("auto"): _auto_md(report.auto, lines)
	if report.has("healing"): _healing_md(report.healing, lines)
	return "\n".join(lines) + "\n"

static func _hero_md(hero: Dictionary, lines: Array[String]) -> void:
	lines.append("")
	lines.append("### Герой: характеристики (культура %s, пешком)" % HERO_CULTURE)
	lines.append("| Происхождение | Этап | Сил/Стк/Лов/Инт/Хар | Здоровье | Броня | Урон | Пауза, с | Урон/с | Скорость | Блок |")
	lines.append("|---|---|---|---|---|---|---|---|---|---|")
	for origin in hero.cards:
		for stage in hero.cards[origin]:
			var c: Dictionary = hero.cards[origin][stage]
			lines.append("| %s | %s | %s | %d | %d | %.1f | %.2f | %.1f | %.1f | %s |" % [HeroOrigin.ORIGINS[origin].name, STAGES[stage].name, "/".join(c.attrs.map(func(v): return str(v))), c.hp, c.armor, c.damage, c.interval, c.dps, c.speed, pct(c.block)])
	lines.append("")
	lines.append("### Герой один против отряда: победы / убито в среднем / герой пал")
	var header := "| Происхождение | Этап |"
	var rule := "|---|---|"
	var shown: Array = DUELS.filter(func(duel): return not hero.duels.is_empty() and hero.duels.values()[0].values()[0].has(duel.id))
	for duel in shown:
		header += " %s |" % duel.name
		rule += "---|"
	lines.append(header)
	lines.append(rule)
	for origin in hero.duels:
		for stage in hero.duels[origin]:
			var row := "| %s | %s |" % [HeroOrigin.ORIGINS[origin].name, STAGES[stage].name]
			for duel in shown:
				var d: Dictionary = hero.duels[origin][stage][duel.id]
				row += " %s / %.1f / %s |" % [pct(d.win), d.kills, pct(d.down)]
			lines.append(row)
	lines.append("")
	lines.append("### Герой в строю: тот же бой с героем и без него")
	lines.append("| Бой | Кто | Победы | Свои потери | Потери врага | Убил герой | Герой пал | Здоровье героя | Опыт за бой |")
	lines.append("|---|---|---|---|---|---|---|---|---|")
	for stage in hero.baseline:
		var b: Dictionary = hero.baseline[stage]
		lines.append("| %s | без героя | %s | %s | %s | — | — | — | — |" % [LINES[stage].name, pct(b.win), pct(b.losses), pct(b.enemy_losses)])
		for origin in hero.lines:
			var s: Dictionary = hero.lines[origin][stage]
			lines.append("| %s | %s, %s | %s | %s | %s | %.1f | %s | %s | %d |" % [LINES[stage].name, HeroOrigin.ORIGINS[origin].name, STAGES[stage].name, pct(s.win), pct(s.losses), pct(s.enemy_losses), s.kills, pct(s.down), pct(s.hp), roundi(s.xp)])

static func _companions_md(comps: Dictionary, auto: Dictionary, lines: Array[String]) -> void:
	lines.append("")
	lines.append("### Спутники: характеристики, цена и сила")
	lines.append("| Спутник | Цена | Жалованье | Ур. | Сил/Стк/Лов/Инт/Хар | Здоровье | Броня | Урон/с | Оружие | Конь | Сила в автобое | Сила на 100 золотых | Умения отряду |")
	lines.append("|---|---|---|---|---|---|---|---|---|---|---|---|---|")
	for id in comps.cards:
		var c: Dictionary = comps.cards[id]
		for level in c.levels:
			var x: Dictionary = c.levels[level]
			var per := "бесплатно" if c.price == 0 else "%.2f" % (x.auto_strength * 100.0 / c.price)
			var skills: Array[String] = []
			for k in x.skills: skills.append("%s %s" % [k, str(x.skills[k])])
			lines.append("| %s | %d | %d | %s | %s | %d | %d | %.1f | %s | %s | %.1f | %s | %s |" % [id, c.price, c.wage, level, "/".join(x.attrs.map(func(v): return str(v))), x.hp, x.armor, x.dps, x.weapon, "да" if x.mounted else "—", x.auto_strength, per, ", ".join(skills)])
	lines.append("")
	lines.append("### Спутник один (ур. 1): победы / убито / пал")
	lines.append("| Спутник | 6 новобранцев (e1) | 2 бойца 3-го уровня (e3) | Лорд один |")
	lines.append("|---|---|---|---|")
	for id in comps.duels:
		var row := "| %s |" % id
		for duel_id in COMPANION_DUELS:
			var d: Dictionary = comps.duels[id].get(duel_id, {})
			row += " %s / %.1f / %s |" % [pct(d.get("win", 0)), d.get("kills", 0), pct(d.get("down", 0))]
		lines.append(row)
	lines.append("")
	lines.append("### Спутник в строю: бой героя-дружинника с ним и без него")
	lines.append("| Бой | Спутник (ур.) | Победы | Свои потери | Убил спутник | Спутник пал | Здоровье спутника | Убил герой |")
	lines.append("|---|---|---|---|---|---|---|---|")
	for stage in comps.baseline:
		var b: Dictionary = comps.baseline[stage]
		lines.append("| %s | без спутника | %s | %s | — | — | — | %.1f |" % [LINES[stage].name, pct(b.win), pct(b.losses), b.get("kills", 0.0)])
		for id in comps.lines:
			var s: Dictionary = comps.lines[id][stage]
			lines.append("| %s | %s (%d) | %s | %s | %.1f | %s | %s | %.1f |" % [LINES[stage].name, id, COMPANION_LINES[stage], pct(s.win), pct(s.losses), s.kills, pct(s.down), pct(s.hp), s.hero.get("kills", 0.0)])

static func _auto_md(auto: Dictionary, lines: Array[String]) -> void:
	lines.append("")
	lines.append("### Автобой карты")
	lines.append("| Бой | Сила войска | Сила врага | Герой | Доля героя | Победы с героем | Победы без него | Здоровье героя после |")
	lines.append("|---|---|---|---|---|---|---|---|")
	for stage in auto.stages:
		var s: Dictionary = auto.stages[stage]
		lines.append("| %s | %.1f | %.1f | +%d | %s | %s | %s | %s |" % [LINES[stage].name, s.army, s.enemy, s.hero, pct(s.hero_share), pct(s.win), pct(s.win_without_hero), pct(s.hero_hp)])
	var o: Dictionary = auto.outcomes
	lines.append("")
	lines.append("Спутник в автобое теряет здоровья: при победе %s (меньше всего осталось %s), при поражении %s (меньше всего %s); от полного здоровья до «не в строю» — %.2f поражения подряд." % [pct(o.win.lost), pct(o.win.lowest), pct(o.loss.lost), pct(o.loss.lowest), o.losses_to_unfit])

static func _healing_md(healing: Dictionary, lines: Array[String]) -> void:
	lines.append("")
	lines.append("### Лечение на карте: часов до «в строю» (25%) / до полного здоровья")
	var header := "| С какого здоровья | Где |"
	var rule := "|---|---|"
	for healer in healing.healers:
		header += " %s |" % healer
		rule += "---|"
	lines.append(header)
	lines.append(rule)
	for start in healing.hours:
		for place in healing.hours[start]:
			var row := "| %s (%s) | %s |" % [start, pct(healing.from[start]), place]
			for healer in healing.healers:
				var h: Dictionary = healing.hours[start][place][healer]
				row += " %d / %d |" % [h.fit, h.whole]
			lines.append(row)
