extends SceneTree
## Map tooltip speed lines (#349): the speed shown is the one the party walks with, the reasons are the factors under
## it, and speed_of is bit for bit the formula it had before the factors moved to TravelPace.
const ContentLoader = preload("res://adapters/content/catalog_loader.gd")
const WorldState = preload("res://core/campaign/world/world_state.gd")
const EuropeData = preload("res://core/campaign/data/europe_data.gd")
const FactionCatalog = preload("res://core/campaign/data/faction_catalog.gd")
const WorldTips = preload("res://apps/godot/presentation/campaign/world_tips.gd")
const WorldHud = preload("res://apps/godot/presentation/campaign/world_hud.gd")
const TravelPace = preload("res://core/campaign/world/travel_pace.gd")

## speed_of of party_roster.gd before #349, kept here verbatim as the reference.
static func _old_ai_speed(s, p: Dictionary) -> float:
	var base := 17.0
	var any := false
	var mounted := true
	for t in p.troops:
		any = true
		if not s.roster.info[t.type].mounted:
			mounted = false
	if any and mounted:
		base = 22.0
	var w = s.map.terrain
	var k: int = w.cell_of(p.x, p.y)
	var t: int = w.cells[k]
	var m := 0.72 if t == 2 else 0.78 if t == 3 else 1.0
	if w.bio[k] == 1:
		m *= 0.85
	if s.map.paths.road[k] != 0:
		m *= 1.3
	if p.kind == "bandit":
		m *= 1.04
	return base * m

## speed_of of player_party.gd before #349.
static func _old_player_speed(s) -> float:
	var world = s.map.paths.world
	var k: int = world.cell_of(s.player.x, s.player.y)
	var t: int = world.cells[k]
	var m := 0.72 if t == 2 else 0.78 if t == 3 else 1.0
	if world.bio[k] == 1:
		m *= 0.85
	if s.map.paths.road[k] != 0:
		m *= 1.3
	return 18.0 * m

## Centre of the first walkable cell that matches `want` (forest/hills/snow/road/plain), or Vector2.INF.
static func _find_cell(s, want: String) -> Vector2:
	var w = s.map.terrain
	var road: PackedByteArray = s.map.paths.road
	for k in w.cells.size():
		var t: int = w.cells[k]
		if t < 1 or t > 3:
			continue
		var ok := false
		match want:
			"forest": ok = t == 2 and w.bio[k] != 1 and road[k] == 0
			"hills": ok = t == 3 and w.bio[k] != 1 and road[k] == 0
			"snow": ok = w.bio[k] == 1 and t == 1 and road[k] == 0
			"road": ok = road[k] != 0 and t == 1 and w.bio[k] != 1
			"plain": ok = t == 1 and w.bio[k] != 1 and road[k] == 0
		if ok:
			return Vector2((k % w.GW) * w.GC + w.GC / 2.0, (k / w.GW) * w.GC + w.GC / 2.0)
	return Vector2.INF

static func _place(p, at: Vector2) -> void:
	p.x = at.x
	p.y = at.y

func _initialize() -> void:
	var data := EuropeData.new()
	assert(ContentLoader.populate(data))
	var s := WorldState.create(5, data, "emp", ContentLoader.registry())
	var factions := FactionCatalog.new()
	assert(ContentLoader.populate(factions))
	var w = s.map.terrain

	# speed_of is unchanged, bit for bit, for every party and on every kind of ground
	var lord: Dictionary = s.roster.parties.filter(func(q): return q.kind == "lord")[0].duplicate(true)
	var band := lord.duplicate(true)  # no bands roam on the first morning
	band.kind = "bandit"
	band.fac = "bandit"
	var rider := ""
	var footman := ""
	for id in s.roster.info:
		if s.roster.info[id].mounted and rider == "":
			rider = id
		elif not s.roster.info[id].mounted and footman == "":
			footman = id
	assert(rider != "" and footman != "", "some troops ride, some walk")
	var horse := lord.duplicate(true)
	horse.troops = [{"type": rider, "n": 12}]
	var empty := lord.duplicate(true)
	empty.troops = []
	for p in s.roster.parties:
		assert(s.roster.speed_of(p) == _old_ai_speed(s, p), "AI speed unchanged for %s" % p.name)
	for k in range(0, w.cells.size(), 37):
		var at := Vector2((k % w.GW) * w.GC + 7.0, (k / w.GW) * w.GC + 11.0)
		for p in [lord, band, horse, empty]:
			_place(p, at)
			assert(s.roster.speed_of(p) == _old_ai_speed(s, p), "AI speed unchanged at cell %d" % k)
		_place(s.player, at)
		assert(s.player.speed_of(s.map.paths) == _old_player_speed(s), "player speed unchanged at cell %d" % k)

	# the tooltip names what slows or speeds the party, with the same factors the movement uses
	var cells := {}
	for want in ["forest", "hills", "snow", "road", "plain"]:
		cells[want] = _find_cell(s, want)
		assert(cells[want] != Vector2.INF, "the map has %s" % want)
	lord.troops = [{"type": footman, "n": 40}, {"type": rider, "n": 10}]
	_place(lord, cells.forest)
	var tip := WorldTips.party_tip(s, lord, factions)
	assert(lord.name in tip and "Идёт шагом пехоты · лес −28%" in tip, tip)
	var shown := String.num(TravelPace.leagues_per_day(s.roster.speed_of(lord)), 1).replace(".", ",")
	assert(("Ход: ≈ %s лиги в день" % shown) in tip, "the speed shown is the one the party walks with: " + tip)
	assert(shown == "2,9", "17 units an hour in a forest is 2,9 leagues a day, not " + shown)
	_place(lord, cells.hills)
	assert("холмы −22%" in WorldTips.party_tip(s, lord, factions))
	_place(lord, cells.snow)
	assert("снега −15%" in WorldTips.party_tip(s, lord, factions))
	_place(horse, cells.road)
	tip = WorldTips.party_tip(s, horse, factions)
	assert("Весь отряд верхом · дорога +30%" in tip and "Ход: ≈ 6,9 лиги в день" in tip, tip)
	_place(band, cells.plain)
	tip = WorldTips.party_tip(s, band, factions)
	assert("Разбойники" in tip and "разбойничья сноровка +4%" in tip, tip)
	assert(tip.split("\n").size() >= 5, "speed lines come after the strength line")

	# the player's own party
	_place(s.player, cells.plain)
	tip = WorldTips.player_tip(s)
	assert(tip.begins_with("Твой отряд\n") and "Ровная местность без дороги" in tip and "Ход: ≈ 4,3 лиги в день" in tip, tip)
	_place(s.player, cells.road)
	assert("Дорога +30%" in WorldTips.player_tip(s))

	# the tooltip box fits its text and stays on screen in a corner
	var screen := SubViewport.new()  # a window-sized screen: the headless root is tiny
	screen.size = Vector2i(1366, 768)
	root.add_child(screen)
	var hud := WorldHud.new()
	screen.add_child(hud)
	await process_frame
	var view := Vector2(screen.size)
	var box: PanelContainer = hud._tip
	_place(lord, cells.forest)
	hud.show_tip({}, view - Vector2(4, 4), WorldTips.party_tip(s, lord, factions))
	var tall := box.size.y
	assert(box.position.y + tall <= view.y + 0.5 and box.position.x + box.size.x <= view.x + 0.5, "the long tip stays on screen")
	hud.show_tip({}, Vector2(100, 100), "Город\nгород · Империи")
	assert(box.size.y < tall, "a short tip shrinks the box back")
	assert(box.position == Vector2(118, 114), "away from the edge the tip sits next to the mouse as before")
	screen.queue_free()
	print("World tips speed tests passed")
	quit(0)
