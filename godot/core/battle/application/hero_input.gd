extends RefCounted
## Value object owned by the caller. Session copies values when input is submitted.
var move := Vector2.ZERO
var face := 0.0
var sprint := false
var block := false
var attack := false
var swap := false
var reach := -1.0 # Distance from the hero to the cursor; below 0 as far as the bow goes.
var lower := false # Let the bowstring go without a shot.

func to_dictionary() -> Dictionary:
	return {"move": move.limit_length(), "face": face, "sprint": sprint, "block": block, "attack": attack, "swap": swap, "reach": reach, "lower": lower}
