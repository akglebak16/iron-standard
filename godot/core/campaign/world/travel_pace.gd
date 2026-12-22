extends RefCounted
## How the ground under a party changes its walking speed on the world map: the forest, hills, snow, road and bandit
## factors that `speed_of` (party_roster.gd for the AI, player_party.gd for the player) multiplies in, and the same
## factors listed for the map tooltip, so the tooltip never disagrees with the movement (#349).
## factor() multiplies in the order speed_of always used: the speed stays bit for bit the old one.

const TerrainGenerator = preload("res://core/campaign/world/terrain_generator.gd")

const FOREST := 0.72
const HILLS := 0.78
const SNOW := 0.85
const ROAD := 1.3
const BANDIT := 1.04

const CELL_FOREST := 2   # terrain_generator.gd cell types
const CELL_HILLS := 3
const BIO_SNOW := 1      # terrain_generator.gd BIOME_NAMES

## Map units in one league (quest distances: world_quests.gd) and walking hours in a day (the clock never stops).
const UNITS_PER_LEAGUE := 100.0
const HOURS_PER_DAY := 24.0

## Product of the factors at cell `k` of `world`; `road` is Pathfinder.road.
static func factor(world: TerrainGenerator, road: PackedByteArray, k: int, bandit: bool) -> float:
	var t: int = world.cells[k]
	var m := FOREST if t == CELL_FOREST else HILLS if t == CELL_HILLS else 1.0
	if world.bio[k] == BIO_SNOW:
		m *= SNOW
	if road[k] != 0:
		m *= ROAD
	if bandit:
		m *= BANDIT
	return m

## The factors that apply at cell `k`, in the order factor() multiplies them: [[kind, value], ...] with kind one of
## "forest", "hills", "snow", "road", "bandit". Called on hover only, never in the movement step.
static func factors(world: TerrainGenerator, road: PackedByteArray, k: int, bandit: bool) -> Array:
	var out := []
	var t: int = world.cells[k]
	if t == CELL_FOREST:
		out.append(["forest", FOREST])
	elif t == CELL_HILLS:
		out.append(["hills", HILLS])
	if world.bio[k] == BIO_SNOW:
		out.append(["snow", SNOW])
	if road[k] != 0:
		out.append(["road", ROAD])
	if bandit:
		out.append(["bandit", BANDIT])
	return out

## Map units per hour -> leagues per day.
static func leagues_per_day(speed: float) -> float:
	return speed * HOURS_PER_DAY / UNITS_PER_LEAGUE
