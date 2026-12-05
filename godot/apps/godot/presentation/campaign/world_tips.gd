extends RefCounted
## Text of the map tooltip for a party or a settlement under the mouse (worldTip in src/07_main.js).
const Rules = preload("res://core/campaign/world/party_rules.gd")
const WorldSiege = preload("res://core/campaign/world/world_siege.gd")
const AutoBattle = preload("res://core/campaign/world/auto_battle.gd")
const SettlementLayer = preload("res://apps/godot/presentation/campaign/settlement_layer.gd")
const TravelPace = preload("res://core/campaign/world/travel_pace.gd")

## Speed lines of a party tooltip (#349): whole phrases with placeholders, so a translation can reorder them (#110).
const SPEED_LINE := "Ход: ≈ %s лиги в день"
const PACE_NAMES := {"forest": "лес", "hills": "холмы", "snow": "снега", "road": "дорога", "bandit": "разбойничья сноровка"}
const PACE_FACTOR := "%s %s%d%%"
const PARTY_FOOT := "Идёт шагом пехоты"
const PARTY_MOUNTED := "Весь отряд верхом"
const GROUND_PLAIN := "Ровная местность без дороги"
const PLAYER_TITLE := "Твой отряд"
const PLAYER_TROOPS := "%d бойцов"

static func rel_name(v: float) -> String:
	if v < -20.0:
		return "Враждебные"
	if v < -5.0:
		return "Недружелюбные"
	if v < 20.0:
		return "Нейтральные"
	if v < 50.0:
		return "Дружелюбные"
	return "Союзные"

static func party_tip(state: RefCounted, p: Dictionary, factions) -> String:
	var undead: bool = p.fac == "undead"
	var what: String
	if undead:
		what = "Армия мертвецов" if p.kind == "dead" else ("Разъезд мертвецов" if p.kind == "raid" else "Стража кургана")
	elif p.kind == "cvass":
		what = "Твой вассал"
	else:
		what = factions.get_faction(p.fac).get("name", p.fac)
	var title: String = ("Крупная банда" if p.get("big", false) else "Разбойники") if p.kind == "bandit" else p.name
	var lines := [title, "%s · %d %s" % [what, Rules.troop_count(p.troops), "мертвецов" if undead else "бойцов"]]
	var house: Dictionary = state.clans.clan_of(p) if state.clans != null else {}
	if not house.is_empty():
		lines.append(house.name)
	var power: Array = AutoBattle.relative_power(state.player.troops, p.troops, state.roster.info)
	lines.append(power[0] + ("  ·  враг" if Rules.hostile_to_player(p, state.player.rel) else ""))
	var terrain = state.map.terrain
	var pace := TravelPace.factors(terrain, state.map.paths.road, terrain.cell_of(p.x, p.y), p.kind == "bandit")
	lines.append_array(speed_lines(state.roster.speed_of(p), pace, PARTY_MOUNTED if state.roster.mounted_only(p) else PARTY_FOOT))
	return "\n".join(lines)

## The player's own party under the mouse.
static func player_tip(state: RefCounted) -> String:
	var player = state.player
	var terrain = state.map.terrain
	var pace := TravelPace.factors(terrain, state.map.paths.road, terrain.cell_of(player.x, player.y), false)
	var lines := [PLAYER_TITLE, PLAYER_TROOPS % Rules.troop_count(player.troops)]
	lines.append_array(speed_lines(player.speed_of(state.map.paths), pace, ""))
	return "\n".join(lines)

## Two lines: the speed in leagues a day, then what makes it so (`lead` goes first: walking with foot troops or all mounted).
## `speed` is the party's speed_of in map units per hour, `pace` is TravelPace.factors() at its cell.
static func speed_lines(speed: float, pace: Array, lead: String) -> Array:
	var parts := []
	if lead != "":
		parts.append(lead)
	for f in pace:
		var pct := roundi((float(f[1]) - 1.0) * 100.0)
		parts.append(PACE_FACTOR % [PACE_NAMES[f[0]], "+" if pct > 0 else "−", absi(pct)])
	if parts.is_empty():
		parts.append(GROUND_PLAIN)
	var reasons := " · ".join(parts)
	reasons = reasons.left(1).to_upper() + reasons.substr(1)
	return [SPEED_LINE % String.num(TravelPace.leagues_per_day(speed), 1).replace(".", ","), reasons]

static func settlement_tip(state: RefCounted, s: Dictionary, factions) -> String:
	var lines := [s.name]
	var kind: String = SettlementLayer.KIND_NAMES.get(s.kind, "")
	if s.fac == "player":
		lines.append("%s · твоё владение · гарнизон %d" % [kind, Rules.troop_count(state.wars.garrison_of(s))])
	else:
		lines.append("%s · %s" % [kind, factions.get_faction(s.fac).get("gen", s.fac)])
	if WorldSiege.hostile(s, state.player.rel):
		lines.append("враждебен · " + ("ворота закрыты" if s.kind == "village" else "клик — осада, гарнизон %d" % Rules.troop_count(state.wars.garrison_of(s))))
	if s.kind == "camp":
		var c: Dictionary = state.roster.party_by_id(s.camp) if s.get("camp") != null else {}
		lines.append(("Охраняет %d головорезов" % Rules.troop_count(c.troops)) if not c.is_empty() else "Опустошено")
	elif s.fac != "player" and s.fac in Rules.REAL_FACTIONS:
		lines.append("Отношение: " + rel_name(float(state.player.rel.get(s.fac, 0))))
	if int(s.get("burnt", 0)) > 0:
		lines.append("Сожжена, отстраивается")
	if int(s.get("ruin", 0)) > 0 and s.fac != "undead":
		lines.append("Восстанавливается после руин")
	return "\n".join(lines)
