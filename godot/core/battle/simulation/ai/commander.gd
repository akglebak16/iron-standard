extends RefCounted
## Army commander, stage 1g parts 1–6 (DESIGN.md 4.2, decisions 49–57, 66–71, 72–77, 86–91, 92–98 and 105–, #266–#271): the "commander" AI profile next to the
## frozen "reference" brain (rules/tactics.gd). The brain contract of profiles.gd: enemy_step(battle, command, elapsed,
## dt) for a field battle; siege_step is the reference siege brain until stage 1d.
##
## Decision and execution are apart (decision 50):
## - a decision, on the command's own tick of the decision schedule (every AI_COMMANDER_PERIOD_SECONDS, from
##   AI_GROUP_ADVANCE_DELAY_SECONDS on), scores the plans, keeps the best and gives every group a task: the point its
##   centre marches to, the speed, the point it faces and how close the enemy must be for it to charge;
## - the execution, every tick and O(groups), moves the group centre towards its task point and starts the charge
##   once the enemy is that close. So the battle does not depend on the decisions being rare (decision 10).
## Inputs are summaries only (decision 51): the field assessment the morale check keeps in State (at most 1 s old), the
## squad picture of the reference brain (stage K scan every AI_SQUAD_SCAN_SECONDS, sampled), the constant summary of a
## group (its range and mean speed, Group.enlist) and the waiting reserve. No pass over the fighters, no RNG.
##
## Plans (DESIGN.md 4.2.3), scored from the strength ratio R, the outshot F, the position P (0 until part 8), the
## patience T and whether the enemy comes:
## - attack (part 1): the infantry line marches at AI_INFANTRY_ADVANCE_SPEED while out of reach of the enemy shooters and
##   at AI_CMD_UNDER_FIRE_SPEED_SHARE of its own mean speed within their reach (or while the side loses men to
##   missiles), and charges the nearest squad at AI_INFANTRY_CHARGE_DISTANCE, with no timer; the archers follow and
##   stand at AI_CMD_ARCHER_RANGE_SHARE of their range from the nearest enemy squad, at most AI_CMD_ARCHER_LINE_GAP
##   behind their own line; the cavalry hunts the enemy shooters or rides round the weak edge of his line (part 4);
## - defence (part 2): the line holds where it stands (its deployment line at the start), the archers behind it, the
##   cavalry in reserve behind its deployment flank; the cavalry counter-charges once the enemy is bound by the line or rides
##   within its charge distance;
## - waiting (part 2): the own shooters are stronger; the line walks up only until its archers, behind it, reach the
##   nearest enemy squad, and stands; the cavalry in reserve.
## Cavalry roles (part 4, DESIGN.md 4.2.4), chosen on every decision and kept in Mind.role:
## - flank: round the weak edge of the enemy line (no enemy cavalry near it, room to the field edge, a short ride),
##   keeping AI_CMD_FLANK_CLEARANCE in front of the line while it crosses, then out and past the edge; the way is
##   worked out again on every decision, so it follows the enemy; the charge comes at the end of the way or once an
##   enemy fighter is within AI_CAVALRY_CHARGE_DISTANCE;
## - hunt: the enemy shooters are strong, the side is outshot or losing men to missiles, and the enemy cavalry near
##   the shooters is weak or bound by the fight: the same way round the weak edge, then in behind the shooters; the
##   charge comes once the shooters are within AI_CAVALRY_CHARGE_DISTANCE, whatever else is nearer;
## - counter: an enemy group threatens the own infantry or archers from a flank or the rear (field assessment
##   sectors) by more than AI_CMD_COUNTER_THREAT of their strength: the cavalry rides at it and charges it in reach;
## - reserve: in the defence and the waiting plans, AI_CMD_RESERVE_BEHIND behind the edge of the own line on the side it
##   deployed (part 2 kept it where it deployed); it counter-charges as in part 2 or takes the counter role.
## Shield wall (part 5, DESIGN.md 4.2.4), decided with the infantry task in every plan: an infantry group with at least
## AI_CMD_WALL_SHIELD_SHARE shield bearers raises a wall (Group.wall) under fire: closer slots, and its shields hold arrows
## better (block.gd); it marches as fast as without one. The wall stays in a charge while the line is formed and comes
## down once it goes loose or the group has been out of fire AI_CMD_WALL_CLEAR_SECONDS.
## The plan is kept AI_CMD_PLAN_HOLD_SECONDS and gives way only to one scored AI_CMD_SWITCH_MARGIN higher; a side with a
## group bound by the fight does not leave the attack. Patience grows while the side holds or waits and the enemy does
## not come; it weakens both and raises the attack of a side not weaker than AI_CMD_PATIENCE_RATIO. Leaving the attack
## calls off the charge of every group not yet bound by the fight: it re-forms where its men stand (the stage K call-off,
## generalised).
## Retreat (part 3, #268, DESIGN.md 4.2.3): once the side has lost more than half its strength (L) and the enemy is far
## stronger, or stronger with the own groups wavering (W), the army leaves the field for good, whatever the scores and
## the fight it is bound by: the archers first, the infantry backing in formation, the cavalry covering the line and
## going last. A man at the own field edge has left the field alive (State.mark_gone), not fled; the side's waiting
## reserve stays off the field. The battle ends once the side has no ready man, as with a rout.
##
## Support (part 6, DESIGN.md 4.2.9): the player's allies (#243) follow the enemy's profile, and the commander leads them
## beside the player's army instead of scoring plans of their own. They keep their place on its open flank (across its
## line as they deployed, abreast of it: the archers behind, the cavalry in reserve on the outer flank), attack once his
## army goes into battle (a group of it charges, is bound by the fight or its centre closes in on the enemy faster than
## AI_CMD_ADVANCING_SPEED), stand again once it has stood AI_CMD_PLAN_HOLD_SECONDS with no allied group bound by the
## fight, and fall back with it while it falls back (his retreat order). Without a ready player's army they lead
## themselves with the plans above.
##
## The command decides for itself which side it is on (State.side_of): the same code leads either side (4.2.9). It reads
## the field assessment by command ("commands": its own groups apart from the allied ones) and the enemy side as a whole
## ("sides"), so the allied commander sees his own men apart from the player's.
## Trace codes (ADR-022) are written only while State.ai_trace is set and are translated by presentation; the codes
## shared with the reference brain keep its values.
const Config = preload("res://core/battle/config.gd")
const State = preload("res://core/battle/model/state.gd")
const Group = preload("res://core/battle/model/group.gd")
const Unit = preload("res://core/battle/model/unit.gd")
const Event = preload("res://core/battle/combat_event.gd")
const Tactics = preload("res://core/battle/rules/tactics.gd")
const DecisionSchedule = preload("res://core/battle/simulation/ai/decision_schedule.gd")
const DecisionTrace = preload("res://core/battle/simulation/ai/decision_trace.gd")
const FieldAssessment = preload("res://core/battle/simulation/ai/field_assessment.gd")

const PLAN_DEPLOY := Tactics.PLAN_DEPLOY
const PLAN_ATTACK := "attack"
const PLAN_DEFENCE := "defence"
const PLAN_WAITING := "waiting"
const PLAN_SUPPORT := "support" # The allies (part 6): their place on the open flank of the player's army.
const PLAN_FALL_BACK := "fall_back" # The allies (part 6): they fall back with the player's army.
const PLANS: Array[String] = [PLAN_ATTACK, PLAN_DEFENCE, PLAN_WAITING]
const DECISION_WAIT := Tactics.DECISION_WAIT
const DECISION_ADVANCE := Tactics.DECISION_ADVANCE
const DECISION_STAND := Tactics.DECISION_STAND
const DECISION_CHARGE := Tactics.DECISION_CHARGE
const DECISION_FLANK := Tactics.DECISION_FLANK
const DECISION_STAND_DOWN := "stand_down" # A charging group not bound by the fight re-forms: the plan changed.
const REASON_DEPLOYING := Tactics.REASON_DEPLOYING
const REASON_SQUAD_IN_REACH := Tactics.REASON_SQUAD_IN_REACH
const REASON_FIGHTER_IN_REACH := Tactics.REASON_FIGHTER_IN_REACH
const REASON_CONTACT_AFTER_CALL_OFF := Tactics.REASON_CONTACT_AFTER_CALL_OFF
const REASON_ENEMY_CLOSE := Tactics.REASON_ENEMY_CLOSE
const REASON_NO_INFANTRY := Tactics.REASON_NO_INFANTRY
const REASON_IN_RANGE := Tactics.REASON_IN_RANGE
const REASON_WAYPOINT_REACHED := Tactics.REASON_WAYPOINT_REACHED
const REASON_OUT_OF_FIRE := "out_of_fire" # The line marches in formation, out of reach of the enemy shooters.
const REASON_UNDER_FIRE := "under_fire" # The line hurries through the reach of the enemy shooters.
const REASON_TO_RANGE := "to_range" # Archers walk up to their shooting distance.
const REASON_WITH_LINE := "with_line" # Archers keep up with their own line.
const REASON_OUTSHOT := "outshot" # Plan reason: the enemy shooters are stronger, walking in beats standing.
const REASON_STRONGER := "stronger" # Plan reason: the side is stronger.
const REASON_PATIENCE := "patience" # Plan reason: patience ran out, the attack outweighs standing.
const REASON_NOT_STRONGER := "not_stronger" # Plan reason: defence, the side is not stronger and not outshot.
const REASON_ENEMY_COMING := "enemy_coming" # Plan reason: defence, the enemy walks in himself.
const REASON_OUTSHOOTING := "outshooting" # Plan reason: waiting, the own shooters are stronger.
const REASON_ENGAGED := "engaged" # Plan reason: a better plan waits, a group is bound by the fight.
const REASON_PLAN_KEPT := "plan_kept" # Plan reason: a better plan waits, the plan is too young or not better enough.
const REASON_PLAN_CHANGED := "plan_changed" # Group: the charge is called off, the plan changed.
const REASON_HOLD_LINE := "hold_line" # Group: holds its place in the defence.
const REASON_ARCHERS_REACH := "archers_reach" # Infantry: waits where its archers reach the enemy.
const REASON_RESERVE := "reserve" # Cavalry: in reserve on the flank.
const REASON_COUNTER := "counter" # Cavalry: counter-charge, the enemy is bound by the own line.
# Cavalry roles (part 4): Mind.role, the trace decision of the role and its reasons.
const ROLE_RESERVE := "reserve"
const ROLE_FLANK := "flank"
const ROLE_HUNT := "hunt"
const ROLE_COUNTER := "counter"
const DECISION_HUNT := "hunt" # Cavalry rides at the enemy shooters.
const DECISION_COUNTER := "counter" # Cavalry rides at an enemy group threatening the own flank or rear.
const REASON_WEAK_EDGE := "weak_edge" # Flank: round the edge of the enemy line where his cavalry is not.
const REASON_SHOOTERS_BARE := "shooters_bare" # Hunt: the enemy shooters are strong and their cover is weak.
const REASON_FLANK_THREAT := "flank_threat" # Counter: an enemy group threatens a flank or the rear of the own line.
const REASON_SHOOTERS_CLOSE := "shooters_close" # Charge: the hunted shooters are within reach.
const REASON_TARGET_CLOSE := "target_close" # Charge: the group the cavalry rides at is within reach.
# Shield wall (part 5): the trace decisions when the wall goes up or comes down, and their reasons.
const DECISION_WALL_UP := "wall_up"
const DECISION_WALL_DOWN := "wall_down"
const REASON_SHIELD_WALL := "shield_wall" # Infantry: marches or stands in a shield wall under fire.
const REASON_WALL_OUT_OF_FIRE := "wall_out_of_fire" # Wall down: out of fire long enough.
const REASON_WALL_CHARGE := "wall_charge" # Wall down: the charging line went loose.
# Support (part 6): why the allies attack, stand or fall back (Mind.reason; the allies are not traced).
const REASON_FRIEND_GOES := "friend_goes" # Plan: the player's army goes into battle or is bound by it.
const REASON_FRIEND_STANDS := "friend_stands" # Plan: the player's army stands.
const REASON_FRIEND_BACKS := "friend_backs" # Plan: the player's army falls back.
# General retreat (part 3): the plan, why it was taken, what the groups do in it and the cavalry's covering role.
const PLAN_RETREAT := "retreat" # Not in PLANS: no score, it overrides them and is never left (DESIGN.md 4.2.3).
const REASON_BEATEN := "beaten" # Plan: heavy losses and the enemy far stronger.
const REASON_SHAKEN := "shaken" # Plan: heavy losses, the enemy stronger and the own groups wavering or fleeing.
const DECISION_RETREAT := "retreat" # A group leaves the field.
const DECISION_COVER := "cover" # The cavalry covers the retreating foot.
const REASON_IN_LINE := "in_line" # Infantry: backs in formation, facing the enemy.
const REASON_FIRST := "first" # Archers: leave first, at their own speed.
const REASON_COVERING := "covering" # Cavalry: beside the retreating line, charging what comes close.
const REASON_LAST := "last" # Cavalry: the foot has left, the riders go last.
const ROLE_COVER := "cover"

## A group's task from the latest decision, executed every tick.
class Task:
	var active := false # False: the group is left alone (charging, no men, or before the first decision).
	var point := Vector2.INF # Where the centre marches; INF: it stays.
	var on_waypoint := false # March on Group.waypoint instead (the terrain doctrine may move it between decisions).
	var speed := 0.0
	var face := Vector2.INF # What the group faces; INF: the way it marches.
	var charge_within := INF # Charges once the enemy is closer than this...
	var fighters := false # ...measured to the nearest fighter (true) or to the nearest squad (the reference measure).
	var arrival := -1.0 # Also charges within this of its point (the cavalry at its flank waypoint).
	var target: Group = null # Also charges once this enemy squad (its sampled men) is within charge_within.

	func clear() -> void:
		active = false
		point = Vector2.INF
		on_waypoint = false
		speed = 0.0
		face = Vector2.INF
		charge_within = INF
		fighters = false
		arrival = -1.0
		target = null

## The commander's state for one command, kept in State.commanders.
class Mind:
	var schedule := DecisionSchedule.new()
	var steps := -1 # enemy_step calls so far: the commander's own tick count for the schedule.
	var plan := PLAN_DEPLOY
	var plan_since := 0.0
	var decisions := 0
	var best: Array[Dictionary] = [] # The two best plans of the latest decision: {"plan", "score"}.
	var reason := ""
	var ratio := 1.0 # Strength ratio R at the latest decision.
	var outshot := 0.0 # Outshot F at the latest decision.
	var squads := false # The enemy has squads (stage K): charges are measured to squads, not to single fighters.
	var tasks: Array[Task] = []
	var scores := {} # Plan code -> score at the latest decision.
	var reasons := {} # Plan code -> why it scored so.
	var position := 0.0 # Position P at the latest decision: 0 until part 8 (#273).
	var waited := 0.0 # Seconds of holding or waiting with the enemy not coming: the patience T, times AI_CMD_PATIENCE_SECONDS.
	var advancing := false # The enemy centre closed in faster than AI_CMD_ADVANCING_SPEED between the latest two assessments.
	var engaged := false # A group of the side is bound by the fight (field assessment).
	var homes := PackedVector2Array() # Group centres at the first decision: where the army deployed.
	var anchors := PackedVector2Array() # Where the groups stand in the defence and waiting plans.
	var role := "" # The cavalry role of the latest decision (ROLE_*); "" without cavalry or while it charges.
	var fire_at := -INF # The decision time the infantry was last under fire (the shield wall, part 5).
	var edge := 0 # The edge of the enemy line the cavalry rides round: +1 or -1 along Front.lateral, 0 not chosen yet.
	var way := Vector2.INF # The latest way point given to the cavalry (before the terrain doctrine moves it).
	# Support (part 6): the player's army as the allies see it at the latest decision.
	var friend_going := false # A group of it charges, is bound by the fight, or its centre closes in on the enemy.
	var friend_going_at := -INF # The decision time it was last seen going.
	var friend_backing := false # It falls back (his retreat order).
	var across := NAN # The allied line's place across the player's line, as they deployed (support).
	# Retreat (part 3): L and W of the latest decision, the side's strength at its first assessment and the men who left.
	var held := 1.0 # L: the side's strength now over start_strength, the waiting reserve counted in full.
	var shaken := 0.0 # W: share of the command's strength in its wavering or fleeing groups.
	var start_strength := -1.0 # -1 before the first assessment.
	var left := 0 # Men of the command who left the field alive in the retreat.
	var _decided_at := -1.0
	var _foe_center := Vector2.INF
	var _foe_serial := -1
	var _foe_seen_at := -1.0 # The decision time the latest assessment was first seen at.
	var _friend_center := Vector2.INF
	var _friend_serial := -1
	var _friend_seen_at := -1.0
	var _friend_advancing := false
	var _reserve_sizes := PackedInt32Array([-1, -1])
	var _reserve_strength := PackedFloat64Array([0.0, 0.0])

	func _init() -> void:
		for kind in Config.GROUP_KINDS:
			tasks.append(Task.new())
		homes.resize(Config.GROUP_KINDS)
		anchors.resize(Config.GROUP_KINDS)

	## Patience T: 0..1.
	func patience() -> float:
		return minf(waited / Config.AI_CMD_PATIENCE_SECONDS, 1.0)

	## Strength of the figures still waiting off the field: weight 1, full health, by tier (FieldAssessment), counted
	## again only when a wave has taken some of them.
	func reserve_strength(battle: State, side: int) -> float:
		var waiting: Array = battle.reserve[side]
		if waiting.size() != _reserve_sizes[side]:
			var total := 0.0
			for troop_id in waiting:
				var troop: Dictionary = battle.reserve_definitions.get(troop_id, {})
				total += 1.0 + Config.AI_FIELD_TIER_POWER * int(troop.get("tier", 0))
			_reserve_sizes[side] = waiting.size()
			_reserve_strength[side] = total
		return _reserve_strength[side]

## The enemy line the cavalry rides round (part 4), from the squad picture: his infantry squad (else his largest squad on
## foot), its centre, the way from it towards the own side and the lateral extent of its sampled men across that way.
class Front:
	var center := Vector2.INF # INF: no enemy line.
	var forward := Vector2.RIGHT # From the enemy line towards the own side.
	var lateral := Vector2.DOWN
	var low := 0.0 # Lateral coordinates of the line's edges: edge(-1) and edge(+1).
	var high := 0.0

	func valid() -> bool:
		return center.is_finite()

	func edge(side: int) -> float:
		return high if side > 0 else low

	## Along the way towards the own side (positive: in front of the line).
	func ahead(point: Vector2) -> float:
		return (point - center).dot(forward)

	func across(point: Vector2) -> float:
		return (point - center).dot(lateral)

	func at(ahead_of: float, across_of: float) -> Vector2:
		return center + forward * ahead_of + lateral * across_of

	## The lane of riders going round edge `side`: AI_CMD_FLANK_OUTWARD out of it.
	func lane(side: int) -> float:
		return edge(side) + side * Config.AI_CMD_FLANK_OUTWARD

static func mind_of(battle: State, command: int) -> Mind:
	var mind: Mind = battle.commanders[command]
	if mind == null:
		mind = Mind.new()
		battle.commanders[command] = mind
	return mind

static func enemy_step(battle: State, command: int, elapsed: float, dt: float) -> void:
	var mind := mind_of(battle, command)
	mind.steps += 1
	battle.ai_scan_timers[command] -= dt
	if battle.ai_scan_timers[command] <= 0.0:
		battle.ai_scan_timers[command] = Config.AI_SQUAD_SCAN_SECONDS
		Tactics._scan(battle, command) # The reference brain's squad picture and kite check (stage K), shared.
	if elapsed <= Config.AI_GROUP_ADVANCE_DELAY_SECONDS:
		var trace := _trace(battle, command)
		if trace != null:
			var side := State.side_of(command)
			trace.set_plan(side, PLAN_DEPLOY)
			for kind in Config.GROUP_KINDS:
				trace.record(side, kind, DECISION_WAIT, REASON_DEPLOYING)
		return
	if mind.decisions == 0 or mind.schedule.commander_due(command, mind.steps):
		decide(battle, command, elapsed)
	execute(battle, command, dt)

## The reference siege brain until stage 1d.
static func siege_step(battle: State, elapsed: float, dt: float = 0.0) -> void:
	Tactics.siege_step(battle, elapsed, dt)

## One decision: plan scores, the best plan and the tasks of the groups.
static func decide(battle: State, command: int, elapsed: float) -> void:
	var mind := mind_of(battle, command)
	var side := State.side_of(command)
	var foe := battle.centroid(1 - side)
	if foe == Vector2.INF:
		return
	mind.decisions += 1
	var groups: Array = battle.groups[command]
	if mind.plan == PLAN_DEPLOY:
		for kind in Config.GROUP_KINDS:
			mind.homes[kind] = groups[kind].center
	_observe(battle, command, mind, elapsed)
	_score(battle, side, mind)
	_weigh_retreat(battle, command, mind)
	var friend := friend_of(battle, command)
	var plan := ""
	if mind.plan == PLAN_RETREAT:
		plan = PLAN_RETREAT # For good, even if the player's army comes back with a wave.
	elif friend >= 0:
		_observe_friend(battle, command, friend, mind, elapsed)
		plan = _choose_support(mind, elapsed)
	else:
		plan = _choose(mind, elapsed)
	var foe_groups: Array = battle.foe_groups(command)
	mind.squads = Tactics._has_squads(foe_groups)
	if plan != mind.plan:
		var was := mind.plan
		mind.plan = plan
		mind.plan_since = elapsed
		if was == PLAN_FALL_BACK:
			_stop_falling_back(battle, command)
		if plan == PLAN_RETREAT:
			_begin_retreat(battle, command, mind, foe, foe_groups)
		elif plan == PLAN_FALL_BACK:
			_fall_back(battle, command, mind, foe)
		elif plan != PLAN_ATTACK:
			_hold_ground(battle, command, mind, foe, foe_groups)
	var infantry: Group = groups[Config.GROUP_INFANTRY]
	if infantry.has_active_units():
		shield_wall(battle, command, mind, infantry, under_fire(battle, side, infantry.center, foe_groups), elapsed)
	match mind.plan:
		PLAN_DEFENCE: _defend(battle, command, mind, foe, foe_groups, elapsed)
		PLAN_WAITING: _wait(battle, command, mind, foe, foe_groups, elapsed)
		PLAN_SUPPORT: _support(battle, command, friend, mind, foe, foe_groups)
		PLAN_FALL_BACK:
			for task: Task in mind.tasks:
				task.clear()
		PLAN_RETREAT: _retreat(battle, command, mind, foe, foe_groups)
		_: _attack(battle, command, mind, foe, foe_groups, elapsed)
	var trace := _trace(battle, command)
	if trace != null:
		trace.set_plan(side, mind.plan, {"best": mind.best.duplicate(true), "reason": mind.reason, "ratio": mind.ratio,
			"outshot": mind.outshot, "patience": mind.patience(), "advancing": mind.advancing, "engaged": mind.engaged,
			"since": mind.plan_since, "decisions": mind.decisions, "held": mind.held, "shaken": mind.shaken, "left": mind.left})

## Every tick, O(groups): the centres march on their task points, a group charges once the enemy is close enough.
static func execute(battle: State, command: int, dt: float) -> void:
	var mind := mind_of(battle, command)
	for kind in Config.GROUP_KINDS:
		var task: Task = mind.tasks[kind]
		if not task.active:
			continue
		var group: Group = battle.groups[command][kind]
		if group.order == Config.ORDER_CHARGE:
			task.active = false
			continue
		var point := group.waypoint if task.on_waypoint else task.point
		if point.is_finite():
			var offset := point - group.center
			var remaining := offset.length()
			var stride := task.speed * dt
			if remaining <= stride:
				group.center = point
			elif remaining > 0.0:
				group.center += offset / remaining * stride
		var face := task.face if task.face.is_finite() else point
		if face.is_finite() and face != group.center:
			group.direction = (face - group.center).angle()
		var reason := _charge_reason(battle, command, group, task, point, mind.squads)
		if not reason.is_empty():
			_charge(battle, command, group, reason)
			task.active = false

## What the side sees between two decisions: whether a group of it is bound by the fight, whether the enemy comes (his
## centre closing in faster than AI_CMD_ADVANCING_SPEED between the latest two assessments, timed by the decision clock:
## the commander reads the result of the morale check, not its numbers, ADR-026), and the patience: the time it held or
## waited since the previous decision, the enemy not coming and nothing bound by the fight.
static func _observe(battle: State, command: int, mind: Mind, elapsed: float) -> void:
	var side := State.side_of(command)
	var since := elapsed - mind._decided_at if mind._decided_at >= 0.0 else 0.0
	mind._decided_at = elapsed
	var sides: Array = battle.assessment.get("sides", [])
	var summary := own_summary(battle, command)
	mind.engaged = false
	if sides.size() >= 2 and not summary.is_empty():
		for group: Dictionary in summary.groups:
			if group.engaged:
				mind.engaged = true
		if battle.assessment_serial != mind._foe_serial:
			var center: Vector2 = sides[1 - side].center
			var own: Vector2 = summary.center
			var seconds := elapsed - mind._foe_seen_at
			if mind._foe_serial >= 0 and seconds > 0.0 and mind._foe_center.is_finite() and center.is_finite() and own.is_finite() and own != center:
				mind.advancing = (center - mind._foe_center).dot((own - center).normalized()) / seconds > Config.AI_CMD_ADVANCING_SPEED
			mind._foe_center = center
			mind._foe_serial = battle.assessment_serial
			mind._foe_seen_at = elapsed
	if (mind.plan == PLAN_DEFENCE or mind.plan == PLAN_WAITING) and not mind.advancing and not mind.engaged:
		mind.waited += since

## Plan scores (DESIGN.md 4.2.3) from the field assessment of the latest morale check, with ramp(x; a, b) below:
##   attack = ramp(R; AI_CMD_ATTACK_RATIO) x (1 - AI_CMD_ATTACK_POSITION x max(P, 0)), raised under fire (F above the
##     first AI_CMD_OUTSHOT value, R at least AI_CMD_OUTSHOT_MIN_RATIO) to AI_CMD_OUTSHOT_FLOOR x ramp(F; AI_CMD_OUTSHOT),
##     plus AI_CMD_PATIENCE_ATTACK x T for R of at least AI_CMD_PATIENCE_RATIO;
##   defence = ramp(R; AI_CMD_DEFENCE_RATIO) x (1 - ramp(F; AI_CMD_OUTSHOT)) x (AI_CMD_DEFENCE_FLOOR + the rest x
##     max(P, 0)), times (1 - AI_CMD_PATIENCE_DEFENCE x T) while the enemy does not come;
##   waiting = ramp(-F; AI_CMD_WAIT_OUTSHOOT) x (1 - T).
## The position P is 0 until part 8 (#273); the retreat (part 3) is no score: _weigh_retreat and retreat_cause.
static func _score(battle: State, side: int, mind: Mind) -> void:
	mind.ratio = strength_ratio(battle, side, mind)
	mind.outshot = outshot(battle.assessment, side)
	var patience := mind.patience()
	var good_ground := maxf(mind.position, 0.0)
	var attack := ramp(mind.ratio, Config.AI_CMD_ATTACK_RATIO[0], Config.AI_CMD_ATTACK_RATIO[1]) * (1.0 - Config.AI_CMD_ATTACK_POSITION * good_ground)
	var attack_reason := REASON_STRONGER
	if mind.outshot > Config.AI_CMD_OUTSHOT[0] and mind.ratio >= Config.AI_CMD_OUTSHOT_MIN_RATIO:
		var floor_value: float = Config.AI_CMD_OUTSHOT_FLOOR * ramp(mind.outshot, Config.AI_CMD_OUTSHOT[0], Config.AI_CMD_OUTSHOT[1])
		if floor_value > attack:
			attack = floor_value
			attack_reason = REASON_OUTSHOT
	var eager := 0.0
	if mind.ratio >= Config.AI_CMD_PATIENCE_RATIO:
		eager = Config.AI_CMD_PATIENCE_ATTACK * patience
	var outshot_share := ramp(mind.outshot, Config.AI_CMD_OUTSHOT[0], Config.AI_CMD_OUTSHOT[1])
	var steady_defence := ramp(mind.ratio, Config.AI_CMD_DEFENCE_RATIO[0], Config.AI_CMD_DEFENCE_RATIO[1]) * (1.0 - outshot_share) \
		* (Config.AI_CMD_DEFENCE_FLOOR + (1.0 - Config.AI_CMD_DEFENCE_FLOOR) * good_ground)
	var defence := steady_defence
	if not mind.advancing:
		defence *= 1.0 - Config.AI_CMD_PATIENCE_DEFENCE * patience
	var steady_waiting := ramp(-mind.outshot, Config.AI_CMD_WAIT_OUTSHOOT[0], Config.AI_CMD_WAIT_OUTSHOOT[1])
	var waiting := steady_waiting * (1.0 - patience)
	mind.scores = {PLAN_ATTACK: attack + eager, PLAN_DEFENCE: defence, PLAN_WAITING: waiting}
	# Patience is the reason of an attack that would lose to standing without it.
	if patience > 0.0 and attack < maxf(steady_defence, steady_waiting):
		attack_reason = REASON_PATIENCE
	mind.reasons = {PLAN_ATTACK: attack_reason, PLAN_DEFENCE: REASON_ENEMY_COMING if mind.advancing else REASON_NOT_STRONGER,
		PLAN_WAITING: REASON_OUTSHOOTING}
	var scores: Array[Dictionary] = []
	for plan in PLANS:
		scores.append({"plan": plan, "score": mind.scores[plan]})
	# Ties go to the earlier plan of PLANS (the sort is not stable by itself).
	scores.sort_custom(func(a: Dictionary, b: Dictionary): return a.score > b.score or a.score == b.score and PLANS.find(a.plan) < PLANS.find(b.plan))
	mind.best.assign(scores.slice(0, 2))

## L and W of the retreat (part 3, DESIGN.md 4.2.3) from the field assessment of the latest morale check:
##   L = (the side's strength + its waiting reserve in full) / the same at the first assessment the command saw;
##   W = the strength of the command's groups wavering or fleeing (Group.morale_state, kept by the morale check) over
##     the command's strength.
## The reserve counts in full here, not by AI_CMD_RESERVE_WEIGHT as in R: men coming in later are not lost men.
static func _weigh_retreat(battle: State, command: int, mind: Mind) -> void:
	var side := State.side_of(command)
	var sides: Array = battle.assessment.get("sides", [])
	var summary := own_summary(battle, command)
	if sides.size() < 2 or summary.is_empty():
		return
	var now: float = sides[side].strength + mind.reserve_strength(battle, side)
	if mind.start_strength < 0.0:
		mind.start_strength = now
	mind.held = now / mind.start_strength if mind.start_strength > 0.0 else 1.0
	var total: float = summary.strength
	var shaken := 0.0
	for kind in Config.GROUP_KINDS:
		if battle.groups[command][kind].morale_state != Config.MORALE_GROUP_STEADY:
			shaken += float(summary.groups[kind].strength)
	mind.shaken = shaken / total if total > 0.0 else 0.0

## Why the side retreats now (REASON_BEATEN or REASON_SHAKEN), or "": it holds less than AI_CMD_RETREAT_HELD of its
## strength and the enemy is stronger by a quarter and more (R below AI_CMD_RETREAT_RATIO), or stronger (R below
## AI_CMD_RETREAT_SHAKEN_RATIO) with at least AI_CMD_RETREAT_WAVERING of the command wavering or fleeing. Losses come
## first: a side outnumbered from the start does not retreat, the odds are the morale check's own cause (#251).
static func retreat_cause(mind: Mind) -> String:
	if mind.held >= Config.AI_CMD_RETREAT_HELD:
		return ""
	if mind.ratio < Config.AI_CMD_RETREAT_RATIO:
		return REASON_BEATEN
	if mind.ratio < Config.AI_CMD_RETREAT_SHAKEN_RATIO and mind.shaken >= Config.AI_CMD_RETREAT_WAVERING:
		return REASON_SHAKEN
	return ""

## The plan to follow (hysteresis, DESIGN.md 4.2.3): the best one at the first decision; later a plan is kept at least
## AI_CMD_PLAN_HOLD_SECONDS and gives way only to one scored AI_CMD_SWITCH_MARGIN higher, and the attack is not left
## while a group is bound by the fight. Sets the reason of the decision.
static func _choose(mind: Mind, elapsed: float) -> String:
	# The retreat (part 3) overrides the scores, the hysteresis and a fight the side is bound by.
	var cause := retreat_cause(mind)
	if not cause.is_empty():
		mind.reason = cause
		return PLAN_RETREAT
	var best: String = mind.best[0].plan
	# The allies' support plans are not scored: once the player's army is gone they take the best plan at once.
	if mind.plan == PLAN_DEPLOY or best == mind.plan or not mind.scores.has(mind.plan):
		mind.reason = mind.reasons[best]
		return best
	if mind.plan == PLAN_ATTACK and mind.engaged:
		mind.reason = REASON_ENGAGED
		return mind.plan
	if elapsed - mind.plan_since < Config.AI_CMD_PLAN_HOLD_SECONDS or mind.scores[best] < mind.scores[mind.plan] + Config.AI_CMD_SWITCH_MARGIN:
		mind.reason = REASON_PLAN_KEPT
		return mind.plan
	mind.reason = mind.reasons[best]
	return best

## The command the allied commander supports (part 6): the player's, while his army has a ready man; -1 for any other
## command, or for the allies once his army is gone (they lead themselves then).
static func friend_of(battle: State, command: int) -> int:
	if command != Config.COMMAND_ALLY or battle.groups.size() <= Config.COMMAND_ALLY:
		return -1
	for group: Group in battle.groups[Config.COMMAND_PLAYER]:
		if group.has_active_units():
			return Config.COMMAND_PLAYER
	return -1

## What the allies see of the player's army (part 6): whether it goes into battle (a group of it charges, a group is bound
## by the fight, or its centre closes in on the enemy centre faster than AI_CMD_ADVANCING_SPEED between the latest two
## assessments, on the decision clock as in _observe) and whether it falls back (a group of it backs, his retreat order).
static func _observe_friend(battle: State, command: int, friend: int, mind: Mind, elapsed: float) -> void:
	var side := State.side_of(command)
	var charging := false
	mind.friend_backing = false
	for group: Group in battle.groups[friend]:
		if not group.has_active_units():
			continue
		charging = charging or group.order == Config.ORDER_CHARGE
		mind.friend_backing = mind.friend_backing or group.backing
	var engaged := false
	var summary := own_summary(battle, friend)
	var sides: Array = battle.assessment.get("sides", [])
	if not summary.is_empty() and sides.size() >= 2:
		for group: Dictionary in summary.groups:
			engaged = engaged or group.engaged
		if battle.assessment_serial != mind._friend_serial:
			var center: Vector2 = summary.center
			var foe: Vector2 = sides[1 - side].center
			var seconds := elapsed - mind._friend_seen_at
			mind._friend_advancing = false
			if mind._friend_serial >= 0 and seconds > 0.0 and mind._friend_center.is_finite() and center.is_finite() and foe.is_finite() and foe != center:
				mind._friend_advancing = (center - mind._friend_center).dot((foe - center).normalized()) / seconds > Config.AI_CMD_ADVANCING_SPEED
			mind._friend_center = center
			mind._friend_serial = battle.assessment_serial
			mind._friend_seen_at = elapsed
	mind.friend_going = not mind.friend_backing and (charging or engaged or mind._friend_advancing)
	if mind.friend_going:
		mind.friend_going_at = elapsed

## The allies' plan (part 6): fall back while the player's army falls back; attack while it goes into battle, and keep
## attacking while an allied group is bound by the fight or for AI_CMD_PLAN_HOLD_SECONDS after it last went; else support.
static func _choose_support(mind: Mind, elapsed: float) -> String:
	if mind.friend_backing:
		mind.reason = REASON_FRIEND_BACKS
		return PLAN_FALL_BACK
	if mind.friend_going:
		mind.reason = REASON_FRIEND_GOES
		return PLAN_ATTACK
	if mind.plan == PLAN_ATTACK:
		if mind.engaged:
			mind.reason = REASON_ENGAGED
			return PLAN_ATTACK
		if elapsed - mind.friend_going_at < Config.AI_CMD_PLAN_HOLD_SECONDS:
			mind.reason = REASON_PLAN_KEPT
			return PLAN_ATTACK
	mind.reason = REASON_FRIEND_STANDS
	return PLAN_SUPPORT

## The support plan (part 6): the infantry keeps its place across the player's line, as the allies deployed, abreast of
## it and facing the enemy, fighting there by the "hold" rule; the archers stand ARCHER_REAR_OFFSET behind that place;
## the cavalry waits in reserve behind the outer edge of the allied line (its deployment flank), as in the defence.
static func _support(battle: State, command: int, friend: int, mind: Mind, foe: Vector2, foe_groups: Array) -> void:
	var side := State.side_of(command)
	var groups: Array = battle.groups[command]
	var infantry: Group = groups[Config.GROUP_INFANTRY]
	var archers: Group = groups[Config.GROUP_ARCHERS]
	var line := friend_line(battle, friend)
	var forward := (foe - line).normalized() if line.is_finite() and foe.distance_squared_to(line) >= 1.0 else Vector2.ZERO
	var lateral := Vector2(-forward.y, forward.x)
	if is_nan(mind.across) and forward != Vector2.ZERO:
		mind.across = (mind.homes[Config.GROUP_INFANTRY] - line).dot(lateral)
	var station: Vector2 = line + lateral * mind.across if forward != Vector2.ZERO and not is_nan(mind.across) else mind.homes[Config.GROUP_INFANTRY]
	var has_infantry := infantry.has_active_units()
	mind.anchors[Config.GROUP_INFANTRY] = station
	var objective := Tactics._objective(infantry, foe_groups, foe)
	var task: Task = mind.tasks[Config.GROUP_INFANTRY]
	task.clear()
	if has_infantry and infantry.order != Config.ORDER_CHARGE:
		task.active = true
		task.point = station
		task.face = objective
		task.speed = march_speed(infantry, under_fire(battle, side, infantry.center, foe_groups), Config.AI_INFANTRY_ADVANCE_SPEED)
	task = mind.tasks[Config.GROUP_ARCHERS]
	task.clear()
	if archers.order != Config.ORDER_CHARGE and archers.has_active_units():
		var near := nearest_squad_point(foe_groups, archers.center)
		task.active = true
		task.point = station - forward * Config.ARCHER_REAR_OFFSET if has_infantry else station
		# Stage Р3: archers on the high ground or a forest edge the doctrine chose stay there.
		if archers.post.is_finite() and archers.center == archers.post:
			task.point = Vector2.INF
		task.face = near if near.is_finite() else foe
		task.speed = march_speed(archers, under_fire(battle, side, archers.center, foe_groups), Config.AI_ARCHER_ADVANCE_WITH_INFANTRY_SPEED)
		task.charge_within = Config.AI_ARCHER_CHARGE_DISTANCE if has_infantry else Config.AI_ARCHER_NO_INFANTRY_CHARGE_DISTANCE
	_reserve(battle, command, mind, foe, foe_groups)

## Where the player's line stands (part 6): the centre of his infantry group (the front of its formation), else the
## centre of his ready men at the latest assessment, else INF.
static func friend_line(battle: State, friend: int) -> Vector2:
	var infantry: Group = battle.groups[friend][Config.GROUP_INFANTRY]
	if infantry.has_active_units():
		return infantry.center
	var summary := own_summary(battle, friend)
	return summary.center if not summary.is_empty() else Vector2.INF

## The allies fall back with the player's army (part 6), as his retreat order moves his groups: every group with ready
## men stops, re-forms RETREAT_DISTANCE back from where its men stand, away from the enemy, and backs there.
static func _fall_back(battle: State, command: int, mind: Mind, foe: Vector2) -> void:
	var edge := Vector2.ONE * Config.RETREAT_EDGE
	for group: Group in battle.groups[command]:
		if not group.has_active_units():
			continue
		var face: float = (foe - group.center).angle() if foe.is_finite() else 0.0
		group.order = Config.ORDER_HOLD
		group.backing = true
		group.rally = false
		group.contact_seconds = 0.0
		group.kite_seconds = 0.0
		group.kite_gap = INF
		if group.kind == Config.GROUP_CAVALRY:
			group.tactic_state = Config.AI_TACTIC_WAIT
		group.center = (group.centroid() - Vector2(cos(face), sin(face)) * Config.RETREAT_DISTANCE).clamp(edge, battle.arena_size - edge)
		group.layout()
	for task: Task in mind.tasks:
		task.clear()
	mind.role = ""

## The player's army stopped falling back: the allied groups stop backing and hold where they stand.
static func _stop_falling_back(battle: State, command: int) -> void:
	for group: Group in battle.groups[command]:
		group.backing = false

## The general retreat begins (part 3, DESIGN.md 4.2.3): the infantry and the archers stop whatever they do, bound by
## the fight or not, re-form where their men stand and back (the "back" order: a man away from his slot walks to it
## and does not stop to fight); the cavalry still charging in a fight it is bound by stays in it, else it re-forms. The
## waiting reserve of the side does not come in: it stays with the army on the map. The allies' reserve is the
## player's, so only the side's own command keeps it back.
static func _begin_retreat(battle: State, command: int, mind: Mind, foe: Vector2, foe_groups: Array) -> void:
	var side := State.side_of(command)
	var summary := own_summary(battle, command)
	for group: Group in battle.groups[command]:
		group.rally = false
		group.contact_seconds = 0.0
		group.kite_seconds = 0.0
		group.kite_gap = INF
		if group.kind == Config.GROUP_CAVALRY:
			var bound: bool = not summary.is_empty() and summary.groups[Config.GROUP_CAVALRY].engaged
			if group.order == Config.ORDER_CHARGE and not bound and group.has_active_units():
				_stand_down(battle, command, group, foe, foe_groups)
			if group.order != Config.ORDER_CHARGE:
				group.tactic_state = Config.AI_TACTIC_WAIT
			continue
		group.order = Config.ORDER_HOLD
		group.backing = true
		if group.has_active_units():
			group.center = group.centroid()
			var aim := Tactics._objective(group, foe_groups, foe) if group.kind == Config.GROUP_INFANTRY else own_exit(battle, side, group.center)
			if aim.is_finite() and aim != group.center:
				group.direction = (aim - group.center).angle()
			group.layout()
	if command == side:
		battle.reserve_caps[side] = 0
	for task: Task in mind.tasks:
		task.clear()
	mind.role = ""

## The retreat, on every decision: the men at the own field edge leave the field; the archers go straight back to it at
## their own speed, the infantry backs to it in formation facing the enemy (as the attack marches: AI_INFANTRY_ADVANCE_SPEED
## out of fire, quicker under it), the cavalry covers them (_cover). Nobody charges but the covering riders.
static func _retreat(battle: State, command: int, mind: Mind, foe: Vector2, foe_groups: Array) -> void:
	var side := State.side_of(command)
	var trace := _trace(battle, command)
	mind.left += leave_field(battle, command)
	var groups: Array = battle.groups[command]
	var infantry: Group = groups[Config.GROUP_INFANTRY]
	var archers: Group = groups[Config.GROUP_ARCHERS]
	var task: Task = mind.tasks[Config.GROUP_INFANTRY]
	task.clear()
	if infantry.has_active_units():
		infantry.order = Config.ORDER_HOLD
		infantry.backing = true
		task.active = true
		task.point = own_exit(battle, side, infantry.center)
		task.face = Tactics._objective(infantry, foe_groups, foe)
		task.speed = march_speed(infantry, under_fire(battle, side, infantry.center, foe_groups), Config.AI_INFANTRY_ADVANCE_SPEED)
		if trace != null:
			trace.record(side, Config.GROUP_INFANTRY, DECISION_RETREAT, REASON_IN_LINE, {"speed": task.speed})
	task = mind.tasks[Config.GROUP_ARCHERS]
	task.clear()
	if archers.has_active_units():
		archers.order = Config.ORDER_HOLD
		archers.backing = true
		task.active = true
		task.point = own_exit(battle, side, archers.center)
		task.speed = maxf(archers.mean_speed(), Config.AI_ARCHER_ADVANCE_ALONE_SPEED)
		if trace != null:
			trace.record(side, Config.GROUP_ARCHERS, DECISION_RETREAT, REASON_FIRST, {"speed": task.speed})
	_cover(battle, command, mind, foe, foe_groups)

## The cavalry in the retreat: while the foot is on the field it stands AI_CMD_RETREAT_COVER beyond the edge of the
## retreating line (the infantry, else the archers) on the flank it deployed on, level with its front, and charges an
## enemy fighter within AI_CAVALRY_CHARGE_DISTANCE or, as a counter-strike, a group threatening the foot from a flank
## or the rear; a charge not bound by the fight is called off on the next decision. Once the foot has left, the riders go.
static func _cover(battle: State, command: int, mind: Mind, foe: Vector2, foe_groups: Array) -> void:
	var side := State.side_of(command)
	var trace := _trace(battle, command)
	var groups: Array = battle.groups[command]
	var cavalry: Group = groups[Config.GROUP_CAVALRY]
	var task: Task = mind.tasks[Config.GROUP_CAVALRY]
	task.clear()
	mind.role = ""
	if not cavalry.has_active_units():
		return
	var summary := own_summary(battle, command)
	if cavalry.order == Config.ORDER_CHARGE:
		if not summary.is_empty() and summary.groups[Config.GROUP_CAVALRY].engaged:
			return
		_stand_down(battle, command, cavalry, foe, foe_groups)
	var line: Group = null
	for kind in [Config.GROUP_INFANTRY, Config.GROUP_ARCHERS]:
		if line == null and groups[kind].has_active_units():
			line = groups[kind]
	if line == null:
		cavalry.backing = true
		cavalry.tactic_state = Config.AI_TACTIC_WAIT
		task.active = true
		task.point = own_exit(battle, side, cavalry.center)
		task.speed = Config.AI_CAVALRY_FLANK_SPEED
		if trace != null:
			trace.record(side, Config.GROUP_CAVALRY, DECISION_RETREAT, REASON_LAST, {"speed": task.speed})
		return
	var threat := counter_target(battle, command, foe_groups)
	if threat != null:
		_counter(battle, command, mind, threat)
		return
	cavalry.tactic_state = Config.AI_TACTIC_WAIT
	mind.role = ROLE_COVER
	var near := nearest_squad_point(foe_groups, cavalry.center)
	var forward := (foe - line.center).normalized() if foe.is_finite() and foe.distance_squared_to(line.center) >= 1.0 else Vector2.ZERO
	var lateral := Vector2(-forward.y, forward.x)
	var flank := 1.0 if (mind.homes[Config.GROUP_CAVALRY] - line.center).dot(lateral) >= 0.0 else -1.0
	var half := 0.0
	if not summary.is_empty():
		half = 0.5 * float(summary.groups[line.kind].front_width)
	task.active = true
	task.point = line.center + lateral * flank * (half + Config.AI_CMD_RETREAT_COVER)
	task.face = near if near.is_finite() else foe
	task.speed = Config.AI_CAVALRY_FLANK_SPEED
	task.charge_within = Config.AI_CAVALRY_CHARGE_DISTANCE
	task.fighters = true
	if trace != null:
		trace.record(side, Config.GROUP_CAVALRY, DECISION_COVER, REASON_COVERING)

## Where a group of `side` at `from` leaves the field: straight across to the own field edge, the edge its fleeing men
## run to (movement.gd, movement_kernel.hpp).
static func own_exit(battle: State, side: int, from: Vector2) -> Vector2:
	return Vector2(battle.arena_size.x if side == 1 else 0.0, from.y)

## The ready men of the command within AI_CMD_RETREAT_EXIT of the own field edge leave it (State.mark_gone): alive and
## not fleeing, so no panic for their friends; the battle result sends them back to their army on the map like those who
## fled. Read from the columns, as the squad picture is (Tactics._sample_squad). Returns how many left.
static func leave_field(battle: State, command: int) -> int:
	var side := State.side_of(command)
	var flags := battle.motion.integer_fields
	var positions := battle.motion.positions
	var capacity := battle.motion.capacity
	var fields = battle.motion.I
	var right := side == 1
	var limit := battle.arena_size.x - Config.AI_CMD_RETREAT_EXIT if right else Config.AI_CMD_RETREAT_EXIT
	var count := 0
	for group: Group in battle.groups[command]:
		for unit: Unit in group.units:
			var row: int = unit.battle_index
			if row < 0 or flags[fields.DEAD * capacity + row] or flags[fields.GONE * capacity + row] or flags[fields.FLEEING * capacity + row] or flags[fields.HERO * capacity + row]:
				continue
			var x: float = positions[row].x
			if (x >= limit) if right else (x <= limit):
				battle.mark_gone(unit)
				count += 1
	return count

## The summary of the command's own groups (field assessment "commands"); {} before the first assessment.
static func own_summary(battle: State, command: int) -> Dictionary:
	var commands: Array = battle.assessment.get("commands", [])
	return commands[command] if command < commands.size() else {}

## The summaries of the groups the command fights (field assessment "commands"), in the order of State.foe_groups:
## the enemy sees the player's groups and then the allied ones. Empty before the first assessment.
static func foe_summaries(battle: State, command: int) -> Array:
	var commands: Array = battle.assessment.get("commands", [])
	if commands.size() < 2:
		return []
	if command != Config.COMMAND_ENEMY:
		return commands[Config.COMMAND_ENEMY].groups
	var summaries: Array = commands[Config.COMMAND_PLAYER].groups
	if battle.has_allies() and commands.size() > Config.COMMAND_ALLY:
		return summaries + commands[Config.COMMAND_ALLY].groups
	return summaries

## R: own strength over the enemy's (field assessment: weight x health x tier), each with AI_CMD_RESERVE_WEIGHT of its
## waiting reserve; 1 before the first assessment.
static func strength_ratio(battle: State, side: int, mind: Mind) -> float:
	var sides: Array = battle.assessment.get("sides", [])
	if sides.size() < 2:
		return 1.0
	var own: float = sides[side].strength + Config.AI_CMD_RESERVE_WEIGHT * mind.reserve_strength(battle, side)
	var enemy: float = sides[1 - side].strength + Config.AI_CMD_RESERVE_WEIGHT * mind.reserve_strength(battle, 1 - side)
	if enemy <= 0.0:
		return INF if own > 0.0 else 1.0
	return own / enemy

## F: (enemy shooters' strength - own) / the larger of the two, from -1 to 1; above 0 the side is outshot.
static func outshot(assessment: Dictionary, side: int) -> float:
	var sides: Array = assessment.get("sides", [])
	if sides.size() < 2:
		return 0.0
	var own := _shooters(sides[side])
	var enemy := _shooters(sides[1 - side])
	var larger := maxf(own, enemy)
	return (enemy - own) / larger if larger > 0.0 else 0.0

static func _shooters(side_summary: Dictionary) -> float:
	var total := 0.0
	for group: Dictionary in side_summary.groups:
		var strength: PackedFloat64Array = group.class_strength
		total += strength[Config.AI_CLASS_ARCHER] + strength[Config.AI_CLASS_HORSE_ARCHER]
	return total

## 0 at `from`, 1 at `to`, linear in between and clipped; `from` may be above `to` (a falling ramp).
static func ramp(value: float, from: float, to: float) -> float:
	if from == to:
		return 1.0 if value >= to else 0.0
	return clampf((value - from) / (to - from), 0.0, 1.0)

## The attack plan: tasks of the three groups.
static func _attack(battle: State, command: int, mind: Mind, foe: Vector2, foe_groups: Array, elapsed: float) -> void:
	var side := State.side_of(command)
	var trace := _trace(battle, command)
	var groups: Array = battle.groups[command]
	var infantry: Group = groups[Config.GROUP_INFANTRY]
	var cavalry: Group = groups[Config.GROUP_CAVALRY]
	var has_infantry := infantry.has_active_units()
	var objective := Tactics._objective(infantry, foe_groups, foe)
	# Infantry: a line on the nearest squad (or its focus after a hopeless chase), quick under fire, charging in reach.
	var task: Task = mind.tasks[Config.GROUP_INFANTRY]
	task.clear()
	if has_infantry and infantry.order != Config.ORDER_CHARGE:
		var fire := under_fire(battle, side, infantry.center, foe_groups)
		task.active = true
		task.point = objective
		task.face = objective
		task.speed = march_speed(infantry, fire, Config.AI_INFANTRY_ADVANCE_SPEED)
		task.charge_within = Config.AI_KITE_RECHARGE_DISTANCE if infantry.kited else Config.AI_INFANTRY_CHARGE_DISTANCE
		if trace != null:
			var reason := REASON_SHIELD_WALL if infantry.wall and fire else REASON_UNDER_FIRE if fire else REASON_OUT_OF_FIRE
			trace.record(side, Config.GROUP_INFANTRY, DECISION_ADVANCE, reason,
				{"speed": task.speed, "focus_kind": infantry.focus_kind, "wall": infantry.wall})
	_archers_to_range(battle, command, mind, foe, foe_groups, objective)
	_cavalry_attack(battle, command, mind, foe_groups, elapsed)

## Cavalry in the attack (part 4): a counter-strike on a group threatening the own flank or rear, else the hunt for the
## enemy shooters, else the way round the weak edge of the enemy line; a hunt already close to its shooters goes on.
static func _cavalry_attack(battle: State, command: int, mind: Mind, foe_groups: Array, elapsed: float) -> void:
	var side := State.side_of(command)
	var trace := _trace(battle, command)
	var cavalry: Group = battle.groups[command][Config.GROUP_CAVALRY]
	var task: Task = mind.tasks[Config.GROUP_CAVALRY]
	task.clear()
	mind.role = ""
	if cavalry.order == Config.ORDER_CHARGE or not cavalry.has_active_units():
		return
	if elapsed <= Config.AI_CAVALRY_FLANK_DELAY_SECONDS:
		if trace != null:
			trace.record(side, Config.GROUP_CAVALRY, DECISION_WAIT, REASON_DEPLOYING)
		return
	var riders := own_riders(battle, command, cavalry)
	var shooters := hunted_shooters(battle, command, mind, foe_groups, riders)
	var threat := counter_target(battle, command, foe_groups)
	if threat != null and not (shooters != null and squad_gap(cavalry.center, shooters) < 2.0 * Config.AI_CAVALRY_CHARGE_DISTANCE):
		_counter(battle, command, mind, threat)
		return
	var front := front_of(battle, side, foe_groups)
	if not front.valid():
		_counter(battle, command, mind, _nearest_squad(foe_groups, cavalry.center))
		return
	choose_edge(battle, mind, front, cavalry.center, foe_groups, riders)
	var past := front.ahead(cavalry.center) <= -0.5 * Config.AI_CMD_FLANK_BEHIND # Behind the enemy front already.
	var outside := mind.edge * front.across(cavalry.center) >= mind.edge * front.edge(mind.edge) + 0.5 * Config.AI_CMD_FLANK_OUTWARD
	var point := front.at(-Config.AI_CMD_FLANK_BEHIND, front.lane(mind.edge))
	if not (past or outside):
		point = front.at(maxf(front.ahead(cavalry.center), Config.AI_CMD_FLANK_CLEARANCE), front.lane(mind.edge)) # Cross out of reach.
	task.active = true
	task.on_waypoint = true
	task.speed = Config.AI_CAVALRY_FLANK_SPEED
	task.charge_within = Config.AI_CAVALRY_CHARGE_DISTANCE
	if shooters != null:
		mind.role = ROLE_HUNT
		task.target = shooters
		if past:
			var away := shooters.scan_center - front.center
			away = away.normalized() if away.length_squared() > 1.0 else -front.forward
			point = shooters.scan_center + away * Config.AI_CMD_HUNT_BEHIND
			task.arrival = Config.AI_CAVALRY_WAYPOINT_ARRIVAL
	else:
		mind.role = ROLE_FLANK
		task.fighters = true
		if past or outside:
			task.arrival = Config.AI_CAVALRY_WAYPOINT_ARRIVAL
	_send_cavalry(battle, mind, cavalry, point)
	if trace != null:
		trace.record(side, Config.GROUP_CAVALRY, DECISION_HUNT if shooters != null else DECISION_FLANK,
			REASON_SHOOTERS_BARE if shooters != null else REASON_WEAK_EDGE, {"edge": mind.edge, "waypoint": cavalry.waypoint})

## The cavalry rides at `target` and charges it within AI_CAVALRY_CHARGE_DISTANCE (a counter-strike); nothing to do
## without a target.
static func _counter(battle: State, command: int, mind: Mind, target: Group) -> void:
	var cavalry: Group = battle.groups[command][Config.GROUP_CAVALRY]
	var task: Task = mind.tasks[Config.GROUP_CAVALRY]
	task.clear()
	mind.role = ""
	if target == null:
		return
	mind.role = ROLE_COUNTER
	task.active = true
	task.on_waypoint = true
	task.speed = Config.AI_CAVALRY_FLANK_SPEED
	task.charge_within = Config.AI_CAVALRY_CHARGE_DISTANCE
	task.target = target
	_send_cavalry(battle, mind, cavalry, nearest_squad_point([target], cavalry.center))
	var trace := _trace(battle, command)
	if trace != null:
		trace.record(State.side_of(command), Config.GROUP_CAVALRY, DECISION_COUNTER, REASON_FLANK_THREAT, {"target_kind": target.kind, "waypoint": cavalry.waypoint})

## Sets the cavalry way point, kept within AI_CAVALRY_FLANK_EDGE of the field edge. A point within
## AI_CAVALRY_WAYPOINT_ARRIVAL of the latest one leaves the waypoint as it is, so the terrain doctrine (stage Р3, decision
## 45) does not have to move it to open ground again on every decision.
static func _send_cavalry(battle: State, mind: Mind, cavalry: Group, point: Vector2) -> void:
	var margin := Vector2.ONE * Config.AI_CAVALRY_FLANK_EDGE
	point = point.clamp(margin, battle.arena_size - margin)
	cavalry.tactic_state = Config.AI_TACTIC_FLANK
	if not mind.way.is_finite() or mind.way.distance_to(point) >= Config.AI_CAVALRY_WAYPOINT_ARRIVAL:
		mind.way = point
		cavalry.waypoint = point

## The enemy line (Front) from the squad picture; not valid without an enemy squad on foot.
static func front_of(battle: State, side: int, foe_groups: Array) -> Front:
	var front := Front.new()
	var line: Group = null
	for foe: Group in foe_groups:
		if not Tactics._is_squad(foe) or foe.kind == Config.GROUP_CAVALRY:
			continue
		var infantry := foe.kind == Config.GROUP_INFANTRY
		var line_infantry := line != null and line.kind == Config.GROUP_INFANTRY
		if line == null or (infantry and not line_infantry) or (infantry == line_infantry and foe.scan_count > line.scan_count):
			line = foe
	if line == null:
		return front
	var own := battle.centroid(side)
	if not own.is_finite() or own.distance_squared_to(line.scan_center) < 1.0:
		return front
	front.center = line.scan_center
	front.forward = (own - line.scan_center).normalized()
	front.lateral = Vector2(-front.forward.y, front.forward.x)
	front.low = INF
	front.high = -INF
	for point in line.scan_points:
		var across := front.across(point)
		front.low = minf(front.low, across)
		front.high = maxf(front.high, across)
	return front

## Picks the edge of the enemy line to ride round from `from`, keeping the chosen one unless the other is scored
## AI_CMD_FLANK_EDGE_MARGIN higher (DESIGN.md 4.2.4).
static func choose_edge(battle: State, mind: Mind, front: Front, from: Vector2, foe_groups: Array, riders: float) -> void:
	var low := edge_score(battle, front, -1, from, foe_groups, riders)
	var high := edge_score(battle, front, 1, from, foe_groups, riders)
	var best := 1 if high > low else -1
	var kept := high if mind.edge == 1 else low
	if mind.edge == 0 or maxf(low, high) > kept + Config.AI_CMD_FLANK_EDGE_MARGIN:
		mind.edge = best

## Score of riding round edge `edge` (+1 or -1) of the enemy line from `from`: minus the enemy riders within
## AI_CMD_FLANK_CAVALRY_RADIUS of the edge over the own `riders`, minus 1 with the field edge closer than
## AI_CMD_FLANK_FIELD_EDGE, minus AI_CMD_FLANK_PATH_WEIGHT per AI_CMD_FLANK_PATH_UNIT of the ride.
static func edge_score(battle: State, front: Front, edge: int, from: Vector2, foe_groups: Array, riders: float) -> float:
	var corner := front.at(0.0, front.edge(edge))
	var score := 0.0
	for foe: Group in foe_groups:
		if foe.kind == Config.GROUP_CAVALRY and Tactics._is_squad(foe):
			var near := 1.0 - foe.scan_center.distance_to(corner) / Config.AI_CMD_FLANK_CAVALRY_RADIUS
			if near > 0.0:
				score -= near * foe.scan_count / maxf(riders, 1.0)
	var room := minf(minf(corner.x, battle.arena_size.x - corner.x), minf(corner.y, battle.arena_size.y - corner.y))
	if room < Config.AI_CMD_FLANK_FIELD_EDGE:
		score -= 1.0
	var end := front.at(-Config.AI_CMD_FLANK_BEHIND, front.lane(edge))
	var cross := front.at(maxf(front.ahead(from), Config.AI_CMD_FLANK_CLEARANCE), front.lane(edge))
	var ride := from.distance_to(cross) + cross.distance_to(end)
	return score - Config.AI_CMD_FLANK_PATH_WEIGHT * ride / Config.AI_CMD_FLANK_PATH_UNIT

## The enemy shooters worth a hunt (DESIGN.md 4.2.4), or null: their strength is at least AI_CMD_HUNT_RANGED_SHARE of
## the enemy's, the side is outshot or losing men to missiles, and the enemy riders near them and not bound by the
## fight are fewer than AI_CMD_HUNT_ESCORT_SHARE of the own `riders`.
static func hunted_shooters(battle: State, command: int, mind: Mind, foe_groups: Array, riders: float) -> Group:
	var side := State.side_of(command)
	var sides: Array = battle.assessment.get("sides", [])
	var foes := foe_summaries(battle, command)
	if sides.size() < 2 or foe_groups.size() <= Config.GROUP_ARCHERS or foes.size() != foe_groups.size():
		return null
	var shooters: Group = foe_groups[Config.GROUP_ARCHERS]
	var enemy: Dictionary = sides[1 - side]
	if not Tactics._is_squad(shooters) or enemy.strength <= 0.0 or _shooters(enemy) < Config.AI_CMD_HUNT_RANGED_SHARE * enemy.strength:
		return null
	if mind.outshot <= 0.0 and battle.missile_losses[side] < Config.AI_MISSILE_PRESSURE_LOSSES:
		return null
	var escort := 0.0
	for index in foe_groups.size():
		var foe: Group = foe_groups[index]
		if foe.kind != Config.GROUP_CAVALRY or not Tactics._is_squad(foe) or foe.scan_center.distance_to(shooters.scan_center) >= Config.AI_CMD_HUNT_ESCORT_RADIUS:
			continue
		if foes[index].engaged:
			continue
		escort += foe.scan_count
	return shooters if escort < Config.AI_CMD_HUNT_ESCORT_SHARE * riders else null

## The enemy squad that threatens the own infantry or archers most from a flank or the rear (field assessment: its
## strength against theirs, fading to nothing at AI_FIELD_THREAT_RADIUS, the sectors of 4.1), when that threat is more
## than AI_CMD_COUNTER_THREAT of their strength; null otherwise or without an assessment.
static func counter_target(battle: State, command: int, foe_groups: Array) -> Group:
	var summary := own_summary(battle, command)
	var foes := foe_summaries(battle, command)
	if summary.is_empty() or foes.size() != foe_groups.size():
		return null
	var best := Config.AI_CMD_COUNTER_THREAT
	var target: Group = null
	for own_kind in [Config.GROUP_INFANTRY, Config.GROUP_ARCHERS]:
		var own: Dictionary = summary.groups[own_kind]
		if own.count == 0 or own.strength <= 0.0:
			continue
		for index in foe_groups.size():
			var foe: Dictionary = foes[index]
			if foe.count == 0 or not Tactics._is_squad(foe_groups[index]):
				continue
			var offset: Vector2 = foe.center - own.center
			var distance := offset.length()
			if distance >= Config.AI_FIELD_THREAT_RADIUS or distance <= 0.0:
				continue
			if absf(wrapf(offset.angle() - float(own.frame), -PI, PI)) <= Config.AI_FIELD_FRONT_ARC:
				continue
			var share: float = FieldAssessment.matchup_of(foe, own) * (1.0 - distance / Config.AI_FIELD_THREAT_RADIUS) / own.strength
			if share > best:
				best = share
				target = foe_groups[index]
	return target

## Ready riders of the own cavalry: the latest assessment, all its men without one.
static func own_riders(battle: State, command: int, cavalry: Group) -> float:
	var summary := own_summary(battle, command)
	if not summary.is_empty():
		return float(summary.groups[Config.GROUP_CAVALRY].count)
	return float(cavalry.units.size())

## From `point` to the nearest sampled man of the squad; INF when it is no squad.
static func squad_gap(point: Vector2, squad: Group) -> float:
	if not Tactics._is_squad(squad):
		return INF
	var best := INF
	for at in squad.scan_points:
		best = minf(best, point.distance_squared_to(at))
	return sqrt(best)

static func _nearest_squad(foe_groups: Array, point: Vector2) -> Group:
	var best: Group = null
	var best_gap := INF
	for foe: Group in foe_groups:
		var gap := squad_gap(point, foe)
		if gap < best_gap:
			best_gap = gap
			best = foe
	return best

## Archers (attack and waiting): up to AI_CMD_ARCHER_RANGE_SHARE of their range from the nearest enemy squad, not far
## behind their line: at most AI_CMD_ARCHER_LINE_GAP and, while the line has not charged, at least ARCHER_REAR_OFFSET
## (where they deploy), never stepping back for it.
static func _archers_to_range(battle: State, command: int, mind: Mind, foe: Vector2, foe_groups: Array, objective: Vector2) -> void:
	var side := State.side_of(command)
	var trace := _trace(battle, command)
	var infantry: Group = battle.groups[command][Config.GROUP_INFANTRY]
	var archers: Group = battle.groups[command][Config.GROUP_ARCHERS]
	var has_infantry := infantry.has_active_units()
	var task: Task = mind.tasks[Config.GROUP_ARCHERS]
	task.clear()
	if archers.order == Config.ORDER_CHARGE or not archers.has_active_units():
		return
	task.active = true
	task.charge_within = Config.AI_ARCHER_CHARGE_DISTANCE if has_infantry else Config.AI_ARCHER_NO_INFANTRY_CHARGE_DISTANCE
	var near := nearest_squad_point(foe_groups, archers.center)
	var aim := near if near.is_finite() else foe
	var reach := archers.reach if archers.reach > 0.0 else Config.AI_ARCHER_ADVANCE_DISTANCE
	var gap := archers.center.distance_to(aim)
	var point := archers.center
	var reason := REASON_IN_RANGE
	if gap > reach * Config.AI_CMD_ARCHER_RANGE_SHARE:
		point += (aim - archers.center) / gap * (gap - reach * Config.AI_CMD_ARCHER_RANGE_SHARE)
		reason = REASON_TO_RANGE
	if has_infantry:
		var line := _line_center(battle, command, infantry)
		var forward := (objective - line).normalized() if objective.is_finite() and objective != line else Vector2.ZERO
		var behind := (line - point).dot(forward)
		if behind > Config.AI_CMD_ARCHER_LINE_GAP and infantry.order != Config.ORDER_CHARGE:
			point += forward * (behind - Config.AI_CMD_ARCHER_LINE_GAP)
			reason = REASON_WITH_LINE
		elif behind < Config.ARCHER_REAR_OFFSET and infantry.order != Config.ORDER_CHARGE and point != archers.center:
			point -= forward * (Config.ARCHER_REAR_OFFSET - behind)
			if (point - archers.center).dot(forward) <= 0.0:
				point = archers.center
			reason = REASON_WITH_LINE
	# Stage Р3: archers on the high ground or a forest edge the doctrine chose stay there while in range.
	if archers.post.is_finite() and archers.center == archers.post and gap <= reach:
		point = archers.center
		reason = REASON_IN_RANGE
	var fire := under_fire(battle, side, archers.center, foe_groups)
	task.point = point if point != archers.center else Vector2.INF
	task.face = aim
	task.speed = march_speed(archers, fire, Config.AI_ARCHER_ADVANCE_WITH_INFANTRY_SPEED if has_infantry else Config.AI_ARCHER_ADVANCE_ALONE_SPEED)
	if trace != null:
		trace.record(side, Config.GROUP_ARCHERS, DECISION_ADVANCE if task.point.is_finite() else DECISION_STAND, reason,
			{"distance": gap, "speed": task.speed})

## Leaving the attack (DESIGN.md 4.2.3, the stage K call-off generalised): every charging group not bound by the fight
## re-forms where its men stand; the groups then hold or wait from where they are (the infantry and the archers) or
## from their deployment place (the cavalry, a reserve on its flank). A cavalry not yet charging leaves its flank way.
static func _hold_ground(battle: State, command: int, mind: Mind, foe: Vector2, foe_groups: Array) -> void:
	var summary := own_summary(battle, command)
	var groups: Array = battle.groups[command]
	for kind in Config.GROUP_KINDS:
		var group: Group = groups[kind]
		if group.order == Config.ORDER_CHARGE:
			var bound: bool = not summary.is_empty() and summary.groups[kind].engaged
			if not bound and group.has_active_units():
				_stand_down(battle, command, group, foe, foe_groups)
		mind.anchors[kind] = group.center
	var cavalry: Group = groups[Config.GROUP_CAVALRY]
	mind.anchors[Config.GROUP_CAVALRY] = mind.homes[Config.GROUP_CAVALRY]
	if cavalry.order != Config.ORDER_CHARGE:
		cavalry.tactic_state = Config.AI_TACTIC_WAIT

## A charge called off by the plan: back into formation where the men stand, facing the enemy squad to fight.
static func _stand_down(battle: State, command: int, group: Group, foe: Vector2, foe_groups: Array) -> void:
	group.order = Config.ORDER_HOLD
	group.kite_seconds = 0.0
	group.kite_gap = INF
	group.center = group.centroid()
	if group.kind == Config.GROUP_CAVALRY:
		group.tactic_state = Config.AI_TACTIC_WAIT
	var aim := Tactics._objective(group, foe_groups, foe)
	if aim.is_finite() and aim != group.center:
		group.direction = (aim - group.center).angle()
	group.squad_distance = Tactics._squad_distance(group.center, foe_groups)
	group.layout()
	var trace := _trace(battle, command)
	if trace != null:
		trace.record(State.side_of(command), group.kind, DECISION_STAND_DOWN, REASON_PLAN_CHANGED)

## The defence plan: the line holds its anchor facing the nearest squad and fights there by the "hold" rule (no charge
## of its own), the archers stand behind it and shoot, the cavalry waits in reserve.
static func _defend(battle: State, command: int, mind: Mind, foe: Vector2, foe_groups: Array, elapsed: float) -> void:
	var side := State.side_of(command)
	var trace := _trace(battle, command)
	var infantry: Group = battle.groups[command][Config.GROUP_INFANTRY]
	var archers: Group = battle.groups[command][Config.GROUP_ARCHERS]
	var has_infantry := infantry.has_active_units()
	var task: Task = mind.tasks[Config.GROUP_INFANTRY]
	task.clear()
	if has_infantry and infantry.order != Config.ORDER_CHARGE:
		var objective := Tactics._objective(infantry, foe_groups, foe)
		var fire := under_fire(battle, side, infantry.center, foe_groups)
		task.active = true
		task.point = mind.anchors[Config.GROUP_INFANTRY]
		task.face = objective
		task.speed = march_speed(infantry, fire, Config.AI_INFANTRY_ADVANCE_SPEED)
		if trace != null:
			trace.record(side, Config.GROUP_INFANTRY, DECISION_STAND, REASON_SHIELD_WALL if infantry.wall and fire else REASON_HOLD_LINE, {"wall": infantry.wall})
	task = mind.tasks[Config.GROUP_ARCHERS]
	task.clear()
	if archers.order != Config.ORDER_CHARGE and archers.has_active_units():
		var near := nearest_squad_point(foe_groups, archers.center)
		task.active = true
		task.point = mind.anchors[Config.GROUP_ARCHERS]
		# Stage Р3: archers on the high ground or a forest edge the doctrine chose stay there.
		if archers.post.is_finite() and archers.center == archers.post:
			task.point = Vector2.INF
		task.face = near if near.is_finite() else foe
		task.speed = march_speed(archers, under_fire(battle, side, archers.center, foe_groups), Config.AI_ARCHER_ADVANCE_WITH_INFANTRY_SPEED)
		task.charge_within = Config.AI_ARCHER_CHARGE_DISTANCE if has_infantry else Config.AI_ARCHER_NO_INFANTRY_CHARGE_DISTANCE
		if trace != null:
			trace.record(side, Config.GROUP_ARCHERS, DECISION_STAND, REASON_HOLD_LINE)
	_reserve(battle, command, mind, foe, foe_groups)

## The waiting plan: the own shooters are stronger. The line walks up (never back) until its archers, standing
## ARCHER_REAR_OFFSET behind it, are AI_CMD_ARCHER_RANGE_SHARE of their range from the nearest enemy squad, and holds
## there; the archers keep to the attack rule behind it; the cavalry waits in reserve.
static func _wait(battle: State, command: int, mind: Mind, foe: Vector2, foe_groups: Array, elapsed: float) -> void:
	var side := State.side_of(command)
	var trace := _trace(battle, command)
	var infantry: Group = battle.groups[command][Config.GROUP_INFANTRY]
	var archers: Group = battle.groups[command][Config.GROUP_ARCHERS]
	var objective := Tactics._objective(infantry, foe_groups, foe)
	var task: Task = mind.tasks[Config.GROUP_INFANTRY]
	task.clear()
	if infantry.has_active_units() and infantry.order != Config.ORDER_CHARGE:
		# Measured from the centre, not from the men's mean of the assessment: that one is up to a second old.
		var near := nearest_squad_point(foe_groups, infantry.center)
		var aim := near if near.is_finite() else objective
		var reach := archers.reach if archers.reach > 0.0 else Config.AI_ARCHER_ADVANCE_DISTANCE
		var wanted := maxf(reach * Config.AI_CMD_ARCHER_RANGE_SHARE - Config.ARCHER_REAR_OFFSET, Config.AI_INFANTRY_CHARGE_DISTANCE)
		var gap := infantry.center.distance_to(aim)
		var anchor := mind.anchors[Config.GROUP_INFANTRY]
		if gap > wanted and aim.is_finite():
			anchor = infantry.center + (aim - infantry.center) / gap * (gap - wanted)
			mind.anchors[Config.GROUP_INFANTRY] = anchor
		var fire := under_fire(battle, side, infantry.center, foe_groups)
		task.active = true
		task.point = anchor
		task.face = objective
		task.speed = march_speed(infantry, fire, Config.AI_INFANTRY_ADVANCE_SPEED)
		if trace != null:
			trace.record(side, Config.GROUP_INFANTRY, DECISION_ADVANCE if infantry.center.distance_to(anchor) > 1.0 else DECISION_STAND,
				REASON_SHIELD_WALL if infantry.wall and fire else REASON_ARCHERS_REACH, {"distance": gap, "wall": infantry.wall})
	_archers_to_range(battle, command, mind, foe, foe_groups, objective)
	_reserve(battle, command, mind, foe, foe_groups)

## Cavalry in reserve (defence and waiting): back to its deployment place on the flank, facing the nearest squad; it
## charges once an enemy fighter comes within AI_CAVALRY_CHARGE_DISTANCE or, as a counter-charge, once the own infantry
## or archers are bound by the fight.
static func _reserve(battle: State, command: int, mind: Mind, foe: Vector2, foe_groups: Array) -> void:
	var side := State.side_of(command)
	var trace := _trace(battle, command)
	var cavalry: Group = battle.groups[command][Config.GROUP_CAVALRY]
	var task: Task = mind.tasks[Config.GROUP_CAVALRY]
	task.clear()
	if cavalry.order == Config.ORDER_CHARGE or not cavalry.has_active_units():
		return
	var summary := own_summary(battle, command)
	mind.role = ""
	if not summary.is_empty() and (summary.groups[Config.GROUP_INFANTRY].engaged or summary.groups[Config.GROUP_ARCHERS].engaged):
		_charge(battle, command, cavalry, REASON_COUNTER)
		return
	var threat := counter_target(battle, command, foe_groups)
	if threat != null:
		_counter(battle, command, mind, threat)
		return
	cavalry.tactic_state = Config.AI_TACTIC_WAIT
	mind.role = ROLE_RESERVE
	var near := nearest_squad_point(foe_groups, cavalry.center)
	task.active = true
	task.point = reserve_point(battle, command, mind, foe)
	task.face = near if near.is_finite() else foe
	task.speed = Config.AI_CAVALRY_FLANK_SPEED
	task.charge_within = Config.AI_CAVALRY_CHARGE_DISTANCE
	task.fighters = true
	if trace != null:
		trace.record(side, Config.GROUP_CAVALRY, DECISION_STAND, REASON_RESERVE)

## Where the reserve stands (DESIGN.md 4.2.4): AI_CMD_RESERVE_BEHIND behind the edge of the own line on the side the
## cavalry deployed, facing the enemy; its deployment place without an infantry line.
static func reserve_point(battle: State, command: int, mind: Mind, foe: Vector2) -> Vector2:
	var home := mind.anchors[Config.GROUP_CAVALRY]
	var infantry: Group = battle.groups[command][Config.GROUP_INFANTRY]
	var line := mind.anchors[Config.GROUP_INFANTRY]
	if not infantry.has_active_units() or not line.is_finite() or not foe.is_finite() or foe.distance_squared_to(line) < 1.0:
		return home
	var forward := (foe - line).normalized()
	var lateral := Vector2(-forward.y, forward.x)
	var flank := signf((home - line).dot(lateral))
	var half := 0.0
	var summary := own_summary(battle, command)
	if not summary.is_empty():
		half = 0.5 * float(summary.groups[Config.GROUP_INFANTRY].front_width)
	return line + lateral * flank * half - forward * Config.AI_CMD_RESERVE_BEHIND

## Within reach of an enemy squad's shooters (its sampled fighters, the group's longest range), or losing men to missiles.
static func under_fire(battle: State, side: int, at: Vector2, foe_groups: Array) -> bool:
	if battle.missile_losses[side] >= Config.AI_MISSILE_PRESSURE_LOSSES:
		return true
	for foe: Group in foe_groups:
		if foe.reach <= 0.0 or foe.scan_count < Config.AI_SQUAD_MIN_UNITS:
			continue
		var reach_squared := foe.reach * foe.reach
		for point in foe.scan_points:
			if at.distance_squared_to(point) <= reach_squared:
				return true
	return false

## Marching speed of a group: `calm` out of fire, AI_CMD_UNDER_FIRE_SPEED_SHARE of its mean speed under fire (never slower),
## in a shield wall as well (part 5: a slower wall stood longer under the arrows and lost more men).
static func march_speed(group: Group, fire: bool, calm: float) -> float:
	return maxf(calm, Config.AI_CMD_UNDER_FIRE_SPEED_SHARE * group.mean_speed()) if fire else calm

## The shield wall of the infantry group (part 5, DESIGN.md 4.2.4), on every decision of the plan: it goes up under fire
## when at least AI_CMD_WALL_SHIELD_SHARE of the men who joined the group bear shields, and comes down once the group has
## been out of fire AI_CMD_WALL_CLEAR_SECONDS; in a charge it stays while the line is formed (the squad doctrine) and
## comes down once the line goes loose (mingled in a long melee, in a pursuit, in the forest). The slots close up or open
## again whenever the wall changes.
static func shield_wall(battle: State, command: int, mind: Mind, infantry: Group, fire: bool, elapsed: float) -> void:
	if fire:
		mind.fire_at = elapsed
	var charging := infantry.order == Config.ORDER_CHARGE
	var reason := ""
	if not infantry.wall and fire and not charging and infantry.shield_share() >= Config.AI_CMD_WALL_SHIELD_SHARE:
		reason = REASON_SHIELD_WALL
	elif infantry.wall and elapsed - mind.fire_at >= Config.AI_CMD_WALL_CLEAR_SECONDS:
		reason = REASON_WALL_OUT_OF_FIRE
	elif infantry.wall and charging and not infantry.formed:
		reason = REASON_WALL_CHARGE
	if not reason.is_empty():
		_set_wall(battle, command, infantry, not infantry.wall, reason)

## Raises or lowers the wall of `group`: its men take closer (or wider) slots round the same centre. The centre is the
## front of the formation, not the men's mean: moving it to their mean would throw the line back by half its depth, out
## of the enemy's reach again, and the wall would go up and down on the spot.
static func _set_wall(battle: State, command: int, group: Group, raised: bool, reason: String) -> void:
	group.wall = raised
	group.layout()
	var trace := _trace(battle, command)
	if trace != null:
		trace.record(State.side_of(command), group.kind, DECISION_WALL_UP if raised else DECISION_WALL_DOWN, reason)

## The enemy squads' sampled fighter nearest to `point` (stage K squad picture); INF without squads.
static func nearest_squad_point(foe_groups: Array, point: Vector2) -> Vector2:
	var best := Vector2.INF
	var best_distance := INF
	for foe: Group in foe_groups:
		if foe.scan_count < Config.AI_SQUAD_MIN_UNITS:
			continue
		for at in foe.scan_points:
			var distance := point.distance_squared_to(at)
			if distance < best_distance:
				best_distance = distance
				best = at
	return best

## Where the own infantry line stands: its men's mean position at the latest assessment, its centre without one.
static func _line_center(battle: State, command: int, infantry: Group) -> Vector2:
	var own := own_summary(battle, command)
	if not own.is_empty():
		var summary: Dictionary = own.groups[Config.GROUP_INFANTRY]
		if summary.count > 0 and Vector2(summary.center).is_finite():
			return summary.center
	return infantry.center

## The trace code of the charge that starts now, or "" while the enemy is not close enough.
static func _charge_reason(battle: State, command: int, group: Group, task: Task, point: Vector2, squads: bool) -> String:
	if task.arrival >= 0.0 and point.is_finite() and group.center.distance_to(point) < task.arrival:
		return REASON_WAYPOINT_REACHED
	if task.charge_within == INF:
		return ""
	var side := State.side_of(command)
	var distance: float
	if task.target != null:
		var gap := squad_gap(group.center, task.target)
		if gap < task.charge_within:
			return REASON_SHOOTERS_CLOSE if task.target.kind == Config.GROUP_ARCHERS and role_of(battle, command) == ROLE_HUNT else REASON_TARGET_CLOSE
		if not task.fighters:
			return ""
	if task.fighters:
		distance = Tactics._nearest_foe_distance(battle, group.center, 1 - side)
	else:
		distance = Tactics._charge_distance(battle, group, side, squads)
	if distance >= task.charge_within:
		return ""
	match group.kind:
		Config.GROUP_INFANTRY:
			return REASON_CONTACT_AFTER_CALL_OFF if group.kited else (REASON_SQUAD_IN_REACH if squads else REASON_FIGHTER_IN_REACH)
		Config.GROUP_ARCHERS:
			return REASON_ENEMY_CLOSE if distance < Config.AI_ARCHER_CHARGE_DISTANCE else REASON_NO_INFANTRY
	return REASON_ENEMY_CLOSE

static func _charge(battle: State, command: int, group: Group, reason: String) -> void:
	group.order = Config.ORDER_CHARGE
	if group.kind == Config.GROUP_INFANTRY and command == Config.COMMAND_ENEMY:
		battle.record_notice(Event.Kind.ENEMY_CHARGE)
	var trace := _trace(battle, command)
	if trace != null:
		trace.record(State.side_of(command), group.kind, DECISION_CHARGE, reason, {"distance": group.squad_distance})

## Where the commander of `command` sends the group of `kind` now (the debug overlay); INF without a commander or a task.
static func task_point(battle: State, command: int, kind: int) -> Vector2:
	var mind: Mind = battle.commanders[command] if command < battle.commanders.size() else null
	if mind == null or not mind.tasks[kind].active:
		return Vector2.INF
	var task: Task = mind.tasks[kind]
	return battle.groups[command][kind].waypoint if task.on_waypoint else task.point

## The cavalry role the commander of `command` gave at its latest decision (ROLE_*), "" without one (the overlay).
static func role_of(battle: State, command: int) -> String:
	var mind: Mind = battle.commanders[command] if command < battle.commanders.size() else null
	return mind.role if mind != null else ""

## The debug trace is kept per side; the allies (#243) are not traced, as with the reference brain.
static func _trace(battle: State, command: int) -> DecisionTrace:
	return battle.ai_trace if command != Config.COMMAND_ALLY else null
