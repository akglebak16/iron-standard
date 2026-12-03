extends SceneTree
## #251: the odds of the morale check weigh fighting power (men behind a figure x health x tier), not heads. Few strong
## men facing many weak ones do not lose heart from the odds; the same few against as many equal men still do. Both
## sides, the enemy far away (no threat, no pursuit), synthetic units with unrelated IDs.
const Config = preload("res://core/battle/config.gd")
const State = preload("res://core/battle/model/state.gd")
const Unit = preload("res://core/battle/model/unit.gd")
const Morale = preload("res://core/battle/rules/morale.gd")

const MIDDLE := Vector2(1300, 850)
const FAR := 1000.0
const MEN := 20.0 # Men behind every figure: 4 figures are 80 men, 10 figures 200.

func _initialize() -> void:
	for side in 2:
		_check(side)
	print("Morale odds tests passed")
	quit(0)

static func _army(state: State, side: int, figures: int, tier: int, first_id: int) -> Array[Unit]:
	var out: Array[Unit] = []
	var forward := Vector2.RIGHT if side == 0 else Vector2.LEFT
	var at := MIDDLE if side == 0 else MIDDLE + Vector2.RIGHT * FAR
	for n in figures:
		var unit := Unit.new(first_id + n * 37, side, at + Vector2(0, n * 30), 100, 0, tier)
		unit.speed = 50.0
		unit.weight = MEN
		unit.facing = forward.angle()
		state.add_grouped_unit(unit, Config.GROUP_INFANTRY)
		out.append(unit)
	return out

## 80 men of tier 5 against 200 of tier 1 hold (180 against 250 in power); 80 of tier 1 against 200 of tier 1 lose
## MORALE_BAD_ODDS_LOSS minus the weak recovery every check, as before.
func _check(side: int) -> void:
	assert(Config.MORALE_BAD_ODDS > 0.4 and Config.MORALE_BAD_ODDS < 0.72, "the example sits on both sides of the bad odds")
	for case in [[5, false], [1, true]]:
		var state := State.new()
		state.setup_groups()
		var few := _army(state, side, 4, case[0], 911)
		_army(state, 1 - side, 10, 1, 23)
		var before: float = few[0].morale
		Morale.tick(state)
		if case[1]:
			assert(is_equal_approx(few[0].morale, before - Config.MORALE_BAD_ODDS_LOSS + Config.MORALE_WEAK_RECOVERY), "equal men: 80 against 200 is bad odds")
		else:
			assert(few[0].morale >= before, "quality: 80 knights against 200 peasants are not outnumbered in power")
