extends RefCounted
## Fights between map parties that last for hours (warContact, skirmHour, skEnd, warAllyStr, warRally in src/05g_war.js)
## and allies of the enemy joining the player's battle (encHelpers, encMerge, encSplit).
## Since #312 (DESIGN.md §5.7) `battles` tells the AI which fights go on, how strong each side is and how long it may
## last: parties of the map come to help (party_goals.gd, goal "assist"); which side they join is still decided here,
## in hour_tick, once they are close. Since #313 the calls for help of parties in danger come from party_ai.gd.
## Since #314 one rule picks the side of a party everywhere (join_side): the neighbours a fight starts with (contact), those
## who join it later (hour_tick), and the parties of the map that ride to help it (party_goals.gd, assist and rescue) — the
## enemy of my enemy, whatever its faction.
const Rules = preload("res://core/campaign/world/party_rules.gd")
const Roster = preload("res://core/campaign/world/party_roster.gd")

const MK := 2.0
const CONTACT_JOIN := 70.0 # neighbours this close to a meeting take sides at once (contact)
const HOUR_JOIN := 90.0    # parties this close to a running fight join it every hour (hour_tick)
const LOSS := 0.06 # share a side loses per hour against equal strength
const HELP_RADIUS := 170.0
const WW := 5200.0
const WH := 3400.0

var roster: Roster
var clans: RefCounted = null  # rulers are carried off lost fields
var undead: RefCounted = null # the dead raise the fallen
var fights: Array = []        # {id, A: [ids], B: [ids], t0, x, y, a0, b0}
var next_id := 1
var hour_now := 0

func _init(party_roster: Roster) -> void:
	roster = party_roster

func _count(list: Array) -> int:
	var n := 0
	for p in list:
		n += Rules.troop_count(p.troops)
	return n

## Two hostile parties meet: small bands or caravans settle it at once, armies start a fight that lasts hours. Free
## parties within CONTACT_JOIN of the meeting take sides at once by join_side (#314), in roster order, each against the sides
## as they stand: an own lord as well as a lord of another faction at war with the enemy and at peace with this side.
func contact(a: Dictionary, b: Dictionary, auto_fight: Callable) -> void:
	var small := func(x): return Rules.troop_count(x.troops) < 12 * MK
	if a.kind == "caravan" or b.kind == "caravan" or (small.call(a) and small.call(b)):
		auto_fight.call(a, b)
		return
	var cx: float = (a.x + b.x) / 2.0
	var cy: float = (a.y + b.y) / 2.0
	var both := [[a], [b]]
	var hostile := roster.hostile
	for c in roster.parties:
		if absf(c.x - cx) >= CONTACT_JOIN or absf(c.y - cy) >= CONTACT_JOIN:
			continue
		if is_same(c, a) or is_same(c, b) or not can_join(c) or Vector2(c.x - cx, c.y - cy).length() >= CONTACT_JOIN:
			continue
		var side := join_side(c, both, hostile)
		if side >= 0:
			both[side].append(c)
	var sa: Array = both[0]
	var sb: Array = both[1]
	var sk := {"id": next_id, "A": sa.map(func(p): return p.id), "B": sb.map(func(p): return p.id), "t0": hour_now, "x": cx, "y": cy, "a0": _count(sa), "b0": _count(sb)}
	next_id += 1
	for p in sa + sb:
		p.fight = sk.id
		p.path = []
		p.pi = 0
		p.tid = null
		p.state = "idle"
	fights.append(sk)

## Whether a party may take a side in a fight on the map: not in a fight, hidden, locked, a camp or a caravan.
static func can_join(p: Dictionary) -> bool:
	return not p.get("fight") and not p.hide and p.kind != "camp" and p.kind != "caravan" and not p.get("lock", false)

## The side (0, 1) of a fight that `p` takes, or -1 (#314, DESIGN.md §5.7): it is hostile to someone on the other side and to
## no one on this one — the enemy of my enemy. One rule for the start of a fight (contact), for joining it (hour_tick) and for
## the AI that rides to help (party_goals.gd). `sides`: [[parties], [parties]]; `hostile`: (party, party) -> bool.
static func join_side(p: Dictionary, sides: Array, hostile: Callable) -> int:
	var ha := false
	for q in sides[0]:
		if hostile.call(p, q):
			ha = true
			break
	var hb := false
	for q in sides[1]:
		if hostile.call(p, q):
			hb = true
			break
	if hb and not ha:
		return 0
	if ha and not hb:
		return 1
	return -1

func _side(sk: Dictionary, ids: Array) -> Array:
	var out: Array = []
	for id in ids:
		var p := roster.party_by_id(int(id))
		if not p.is_empty() and p.get("fight") == sk.id:
			out.append(p)
	return out

func _cut(list: Array, l: float) -> void:
	for p in list:
		for t in p.troops.duplicate():
			var f: float = t.n * l
			var n := floori(f) + (1 if roster.rng.randf() < fmod(f, 1.0) else 0)
			if n > 0:
				Rules.remove_troops(p.troops, t.type, n)

func _spared(p: Dictionary) -> bool:
	return clans != null and clans.ruler_spared(p)

## Hourly: neighbours join by join_side, both sides lose men, a side that falls under a quarter breaks.
func hour_tick() -> void:
	var hostile := roster.hostile
	for sk in fights.duplicate():
		for p in roster.parties:
			if not can_join(p) or Vector2(p.x - sk.x, p.y - sk.y).length() > HOUR_JOIN:
				continue
			var a := _side(sk, sk.A)
			var b := _side(sk, sk.B)
			if a.is_empty() or b.is_empty():
				break
			var side := join_side(p, [a, b], hostile)
			if side == 0:
				sk.A.append(p.id)
				p.fight = sk.id
				sk.a0 += Rules.troop_count(p.troops)
			elif side == 1:
				sk.B.append(p.id)
				p.fight = sk.id
				sk.b0 += Rules.troop_count(p.troops)
			if p.get("fight"):
				p.path = []
				p.pi = 0
				p.tid = null
				p.state = "idle"
		var sa := _side(sk, sk.A)
		var sb := _side(sk, sk.B)
		if sa.is_empty() or sb.is_empty():
			_end(sk, sa, sb, 0 if not sa.is_empty() else 1)
			continue
		var stra := 0.0
		var strb := 0.0
		for p in sa:
			stra += roster.strength_of(p)
		for p in sb:
			strb += roster.strength_of(p)
		var la := clampf(LOSS * strb / maxf(1.0, stra), LOSS / 8.0, LOSS * 2.5) * roster.rnd(0.85, 1.15)
		var lb := clampf(LOSS * stra / maxf(1.0, strb), LOSS / 8.0, LOSS * 2.5) * roster.rnd(0.85, 1.15)
		_cut(sa, la)
		_cut(sb, lb)
		var a2 := sa.filter(func(p): return Rules.troop_count(p.troops) > 0)
		var b2 := sb.filter(func(p): return Rules.troop_count(p.troops) > 0)
		for p in sa + sb:
			if Rules.troop_count(p.troops) < 1 and not _spared(p):
				roster.remove(p)
		var ma := _count(a2)
		var mb := _count(b2)
		if a2.is_empty() or b2.is_empty() or ma < sk.a0 * 0.25 or mb < sk.b0 * 0.25:
			var winner := 1 if (a2.is_empty() or (not b2.is_empty() and float(ma) / maxf(1.0, sk.a0) < float(mb) / maxf(1.0, sk.b0))) else 0
			_end(sk, a2, b2, winner)

func _end(sk: Dictionary, a: Array, b: Array, winner: int) -> void:
	var w: Array = b if winner == 1 else a
	var l: Array = a if winner == 1 else b
	var lost_men: int = int(sk.a0 if winner == 1 else sk.b0) - _count(l)
	fights.erase(sk)
	for p in w:
		p.fight = null
		p.state = "idle"
		p.path = []
		p.pi = 0
		p.cd = 3.0
		p.gold += 20 + roundi(lost_men * 2)
		if p.fac == "undead" and undead != null:
			undead.raise(p, maxi(0, lost_men) * undead.RAISE)
	for p in l:
		p.fight = null
		p.cd = 6.0
		if (Rules.troop_count(p.troops) < 8 and not _spared(p)) or p.kind == "bandit":
			roster.remove(p)
		else:
			var ang := atan2(p.y - w[0].y, p.x - w[0].x) if not w.is_empty() else roster.rnd(0.0, TAU)
			p.state = "flee"
			roster.path_to(p, clampf(p.x + cos(ang) * 240.0, 60.0, WW - 60.0), clampf(p.y + sin(ang) * 240.0, 60.0, WH - 60.0))

## Running fights as the AI sees them (DESIGN.md §5.7, #312): [{id, x, y, sides: [[parties], [parties]],
## strength: [a, b], left: hours until a side breaks}]. One pass over the parties picks the fighters by their `fight`
## field; fights with an empty side are left out. Only reads. `fighters`: the parties to look at instead of the whole
## roster, when the caller has already picked those with a `fight` in its own pass (party_ai.gd, the beacons of a step).
func battles(fighters: Variant = null) -> Array:
	if fights.is_empty():
		return []
	var by_id := {}
	for sk in fights:
		by_id[sk.id] = {"sk": sk, "a": [], "b": []}
	for p in (roster.parties if fighters == null else fighters):
		var id = p.get("fight")
		if id == null or not by_id.has(id):
			continue
		var e: Dictionary = by_id[id]
		if p.id in e.sk.A:
			e.a.append(p)
		elif p.id in e.sk.B:
			e.b.append(p)
	var out: Array = []
	for sk in fights:
		var e: Dictionary = by_id[sk.id]
		if e.a.is_empty() or e.b.is_empty():
			continue
		var sa := 0.0
		var sb := 0.0
		for p in e.a:
			sa += roster.strength_of(p)
		for p in e.b:
			sb += roster.strength_of(p)
		var left := minf(hours_left(_count(e.a), float(sk.a0), sb / maxf(1.0, sa)), hours_left(_count(e.b), float(sk.b0), sa / maxf(1.0, sb)))
		out.append({"id": sk.id, "x": sk.x, "y": sk.y, "sides": [e.a, e.b], "strength": [sa, sb], "left": left})
	return out

## Hours until a side of `men` (of `men0` at the start) breaks at the loss rate of hour_tick against `odds` (enemy
## strength / own strength), without the random spread.
static func hours_left(men: int, men0: float, odds: float) -> float:
	var floor_men := men0 * 0.25
	if men <= 0 or float(men) <= floor_men:
		return 0.0
	if floor_men <= 0.0:
		return INF
	var l := clampf(LOSS * odds, LOSS / 8.0, LOSS * 2.5)
	return log(floor_men / men) / log(1.0 - l)

## Whether the fight `id` still goes on.
func has_fight(id: Variant) -> bool:
	for sk in fights:
		if sk.id == id:
			return true
	return false

## Friendly strength nearby, weighed when a party decides whether to attack.
func ally_strength(p: Dictionary) -> float:
	var s := 0.0
	var px: float = p.x
	var py: float = p.y
	for o in roster.parties:
		if absf(o.x - px) >= 150.0 or absf(o.y - py) >= 150.0:
			continue
		if not is_same(o, p) and o.fac == p.fac and not o.hide and not o.get("fight") and not o.get("army", false) and o.kind != "caravan" and o.kind != "camp" and Vector2(o.x - px, o.y - py).length() < 150.0:
			s += roster.strength_of(o) * 0.85
	return s

## Neighbours of the same side go after the same target.
func rally(p: Dictionary, tgt: Dictionary) -> void:
	for o in roster.parties:
		if o == p or o.fac != p.fac or o.hide or o.get("fight") or o.get("army", false) or o.kind == "caravan" or o.kind == "camp" or o.get("lock", false) or o.state == "hunt":
			continue
		if Vector2(o.x - p.x, o.y - p.y).length() > 160.0:
			continue
		o.state = "hunt"
		o.tid = tgt.id
		o.tpl = false
		o.goal = "hunt"  # the rallied party takes the same goal (party_goals.gd), its hold time starts now
		o.gid = tgt.id
		o.ga = 0.0
		roster.path_to(o, tgt.x, tgt.y)

# ---------- the player joins a fight between map parties ----------

## The running fight a party takes part in, or {}.
func fight_of(p: Dictionary) -> Dictionary:
	var id = p.get("fight")
	if id == null:
		return {}
	for sk in fights:
		if sk.id == id:
			return sk
	return {}

## Both sides of a fight as party lists: [A, B].
func sides(sk: Dictionary) -> Array:
	return [_side(sk, sk.A), _side(sk, sk.B)]

## The player sides with `side` (0 = A, 1 = B): the map fight ends and becomes the player's battle.
## Returns {"foe": the strongest party of the other side, "foes": the rest of it, "friends": the side the player helps}.
func join(sk: Dictionary, side: int) -> Dictionary:
	var both := sides(sk)
	var friends: Array = both[side]
	var other: Array = both[1 - side]
	if friends.is_empty() or other.is_empty():
		return {}
	fights.erase(sk)
	for p in friends + other:
		p.fight = null
		p.state = "idle"
		p.path = []
		p.pi = 0
		p.tid = null
	var foe: Dictionary = other[0]
	for p in other:
		if roster.strength_of(p) > roster.strength_of(foe):
			foe = p
	return {"foe": foe, "foes": other.filter(func(p): return not is_same(p, foe)), "friends": friends}

## One party per faction the player is at peace with: helping against them is an attack on that faction.
static func peaceful(parties: Array, rel: Dictionary) -> Array:
	var seen := {}
	var out: Array = []
	for p in parties:
		if not Rules.hostile_to_player(p, rel) and not seen.has(p.fac):
			seen[p.fac] = true
			out.append(p)
	return out

# ---------- the player's allies in his battle ----------

## Parties at peace with the player that are at war with his enemy join on his side (Bannerlord-style).
## Vassal retinues are gathered by WorldVassals.helpers.
func allies(player, enemy: Dictionary) -> Array:
	if enemy.kind in ["camp", "siege", "caravan"]:
		return []
	var out: Array = []
	for o in roster.parties:
		if is_same(o, enemy) or o.hide or o.get("fight") or o.get("lock", false) or o.kind in ["camp", "siege", "caravan", "cvass", "bandit"] or o.fac == "undead":
			continue
		if Rules.hostile_to_player(o, player.rel) or not roster.hostile(o, enemy) or Rules.troop_count(o.troops) < 1:
			continue
		if minf(Vector2(o.x - enemy.x, o.y - enemy.y).length(), Vector2(o.x - player.x, o.y - player.y).length()) < HELP_RADIUS:
			out.append(o)
	return out

# ---------- allies of the enemy in the player's battle ----------

func helpers(player, enemy: Dictionary) -> Array:
	if enemy.kind in ["camp", "siege", "caravan"]:
		return []
	var out: Array = []
	for o in roster.parties:
		if o == enemy or o.hide or o.get("fight") or o.get("lock", false) or o.kind in ["camp", "siege", "caravan"] or o.fac != enemy.fac:
			continue
		if not Rules.hostile_to_player(o, player.rel):
			continue
		if minf(Vector2(o.x - enemy.x, o.y - enemy.y).length(), Vector2(o.x - player.x, o.y - player.y).length()) < HELP_RADIUS:
			out.append(o)
	return out

## Before the battle the allies pour into the enemy party and leave the map (encMerge).
func merge(enemy: Dictionary, help: Array) -> void:
	help = help.filter(func(h): return h in roster.parties and not h.get("fight"))
	if help.is_empty():
		return
	enemy.help = [{"own": true, "n": Rules.troop_count(enemy.troops)}]
	for h in help:
		enemy.help.append({"h": h, "n": Rules.troop_count(h.troops)})
		for t in h.troops:
			Rules.add_troops(enemy.troops, t.type, int(t.n))
		roster.parties.erase(h)

## After the battle the survivors go back in proportion to what each brought (encSplit).
func split(enemy: Dictionary) -> void:
	if not enemy.has("help"):
		return
	var hp: Array = enemy.help
	enemy.erase("help")
	if not enemy in roster.parties:
		return # the enemy was routed: the allies fell with it
	var tot := 0
	for x in hp:
		tot += int(x.n)
	tot = maxi(1, tot)
	var left: Array = enemy.troops.duplicate(true)
	for x in hp:
		if x.get("own", false):
			continue
		var f := float(x.n) / tot
		var mine: Array = []
		for t in left:
			var k := mini(int(t.n), roundi(t.n * f))
			if k > 0:
				mine.append({"type": t.type, "n": k})
				Rules.remove_troops(enemy.troops, t.type, k)
		if Rules.troop_count(mine) > 0:
			var h: Dictionary = x.h
			h.troops = mine
			h.fight = null
			h.state = "idle"
			h.path = []
			h.pi = 0
			h.cd = 10.0
			h.lock = false
			roster.parties.append(h)
	if Rules.troop_count(enemy.troops) == 0:
		Rules.add_troops(enemy.troops, left[0].type if not left.is_empty() else "n1", 1)

func to_dict() -> Dictionary:
	return {"fights": fights.duplicate(true), "next_id": next_id}

func from_dict(d: Dictionary) -> void:
	fights = []
	for sk in d.get("fights", []):
		var x: Dictionary = sk.duplicate(true)
		for k in ["id", "t0", "a0", "b0"]:
			x[k] = int(x[k])
		x.A = x.A.map(func(i): return int(i))
		x.B = x.B.map(func(i): return int(i))
		fights.append(x)
	next_id = int(d.get("next_id", next_id))
