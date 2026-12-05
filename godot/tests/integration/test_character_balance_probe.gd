extends SceneTree
## A short run of the character balance probe (#308, #350), so it keeps working while the rules change: the heroes
## and companions it builds follow the game's rules, one battle of each kind runs on a fixed seed and repeats itself,
## and every section of the report comes out.
const Probe = preload("res://tests/performance/character_balance.gd")
const Loader = preload("res://adapters/content/catalog_loader.gd")
const HeroOrigin = preload("res://core/campaign/world/hero_origin.gd")
const BattleConfig = preload("res://core/battle/config.gd")
const CampaignConfig = preload("res://core/campaign/config.gd")

func _initialize() -> void:
	var defs := Loader.registry()
	assert(not defs.is_empty())
	_check_profiles(defs)
	_check_fight(defs)
	_check_report(defs)
	print("Character balance probe tests passed")
	quit(0)

static func _sum(profile: Dictionary) -> int:
	var total := 0
	for key in ["str", "vit", "agi", "int", "cha"]:
		total += int(profile[key])
	return total

func _check_profiles(defs: Dictionary) -> void:
	for origin in HeroOrigin.ORDER:
		var start := Probe.hero_profile(origin, "start")
		assert(start.origin == origin and start.pts == 0 and start.lvl == 1 and _sum(start) == 5 + HeroOrigin.START_POINTS)
		var late := Probe.hero_profile(origin, "late")
		assert(late.lvl == 10 and late.pts == 0 and _sum(late) == _sum(start) + 9 * 2 and late.eq.melee == "sword_master")
	var smith := Probe.card(Probe.hero_profile("smith", "start"), defs)
	assert(smith.hp == BattleConfig.HERO_BASE_HEALTH + BattleConfig.HERO_HEALTH_PER_VITALITY)
	assert(is_equal_approx(smith.damage, 20.0 + 3.0 * BattleConfig.HERO_MELEE_DAMAGE_PER_STRENGTH) and smith.weapon == "sword_old")
	var anselm := Probe.companion_profile("anselm", 4, defs)
	assert(anselm.lvl == 4 and _sum(anselm) == 12 + 3 and anselm.int == 5) # grow: int, vit, str.
	assert(Probe.xp_to_level(1) == 0 and Probe.xp_to_level(2) == 180)

func _check_fight(defs: Dictionary) -> void:
	var options := Probe.default_options()
	options.max_seconds = 60.0
	var spec := Probe.duel_spec(Probe.DUELS[0])
	spec.hero = Probe.hero_profile("smith", "start")
	var first := Probe.fight(spec, 11, options, defs)
	assert(not first.has("error") and first.soldiers == [0, 6] and first.has("hero"))
	assert(first == Probe.fight(spec, 11, options, defs), "The same seed gives the same battle")
	var line := Probe.line_spec("start")
	line.companions = [Probe.companion_profile("ingrid", 1, defs)]
	var alone := Probe.fight(line, 11, options, defs)
	assert(not alone.has("hero") and alone.comps.has("ingrid") and alone.soldiers[0] == 10)

func _check_report(defs: Dictionary) -> void:
	var options := Probe.default_options()
	options.seeds = 1
	options.max_seconds = 60.0
	options.origins = ["smith"]
	options.companions = ["anselm"]
	options.stages = ["start"]
	options.duels = ["recruits"]
	var report := Probe.run(options, defs)
	assert(not report.has("error"), str(report.get("error", "")))
	assert(report.hero.duels.smith.start.has("recruits") and not report.hero.duels.smith.start.has("lord"))
	assert(report.hero.lines.smith.start.runs == 1 and report.hero.baseline.has("start"))
	assert(report.companions.duels.anselm.has("recruits") and report.companions.lines.anselm.has("start"))
	assert(report.companions.cards.anselm.levels["10"].skills.heal == 0.8)
	assert(report.auto.stages.start.hero == 10.0 and report.auto.outcomes.loss.lost > report.auto.outcomes.win.lost)
	assert(report.healing.hours.down.town.none.fit > 0 and report.healing.from.down == CampaignConfig.COMPANION_MIN_RECOVERY_HEALTH)
	var text := Probe.markdown(report)
	for heading in ["### Герой один против отряда", "### Спутник в строю", "### Автобой карты", "### Лечение на карте"]:
		assert(text.contains(heading), heading)
	options.origins = ["nobody"]
	assert(Probe.run(options, defs).has("error"))
