extends SceneTree
## The hero's drawn bow in the view (#114): the session's detached state, the aim mark and the full-draw signal.
const Bow = preload("res://apps/godot/presentation/battle/hero_bow.gd")
const Config = preload("res://core/battle/config.gd")
const HeroInput = preload("res://core/battle/application/hero_input.gd")
const Session = preload("res://core/battle/application/session.gd")
const Simulation = preload("res://core/battle/api/battle_simulation.gd")
const State = preload("res://core/battle/model/state.gd")
const Unit = preload("res://core/battle/model/unit.gd")

func _initialize() -> void:
	var state := State.new()
	var hero := Unit.new(0, 0, Vector2(100, 200), 100, 0, 1)
	hero.hero = true
	hero.attack_range = 500.0
	hero.attack_interval = 1.0
	hero.accuracy = 0.1
	hero.weapon_kind = Config.HERO_BOW_WEAPON
	state.add_unit(hero)
	var session := Session.new(state, hero, RandomNumberGenerator.new())
	assert(session.hero_bow_state().is_empty() and Bow.pose({}).is_empty(), "a lowered bow shows nothing")
	var input := HeroInput.new()
	input.reach = 300.0
	assert(session.set_hero_input(input))
	hero.bow_draw = Config.HERO_BOW_DRAW_SHARE * 0.5
	var half := session.hero_bow_state()
	assert(is_equal_approx(half.tension, 0.5) and is_equal_approx(half.distance, 300.0))
	assert(is_equal_approx(half.spread, Config.SHOT_BASE_SCATTER + 30.0), "the ring is the arrow's real spread")
	var mark := Bow.pose(half)
	assert(mark.target.is_equal_approx(Vector2(400, 200)) and mark.flare == 0.0 and mark.color == Bow.DRAWING)
	hero.bow_draw = Config.HERO_BOW_DRAW_SHARE + 0.01
	mark = Bow.pose(session.hero_bow_state())
	assert(mark.color == Bow.READY and mark.flare > 0.9, "the full draw is signalled")
	hero.bow_draw += Bow.FLARE_SECONDS
	mark = Bow.pose(session.hero_bow_state())
	assert(mark.color == Bow.READY and mark.flare == 0.0, "the flare passes, the gold stays")
	input.reach = NAN
	assert(not session.set_hero_input(input))
	assert(not Simulation.commands_valid([{"kind": "hero_input", "move": Vector2.ZERO, "face": 0.0, "reach": INF}]))
	hero.dead = true
	assert(session.hero_bow_state().is_empty())
	print("Hero bow tests passed")
	quit()
