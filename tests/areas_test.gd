extends Node

## Headless assertions over the area system - [AreaZone], [AreaComponent] and
## [SpeedModifier].
##
##     godot --headless --path . res://tests/areas_test.tscn
##
## What is worth asserting here is [b]when[/b] things happen, not that they happen: the
## whole design turns on a zone being known at step commit rather than a physics frame
## later, and on an exit landing at the visual settle rather than at the commit that left.
## Both are invisible in a screenshot and obvious in a cell-by-cell trace, which is what
## this is. How the mud actually feels is a thing to be played, not asserted.

var _passed := 0
var _failed := 0

## Zone signals, in the order they arrived: ["entered", &"slow"] and so on.
var _log: Array = []


func _ready() -> void:
	print("")
	print("areas -- zones, components and speed")
	print("")

	_test_cardinals()
	await _test_zone_crossings()
	await _test_zone_collision_polygon()
	await _test_input_modifier()
	await _test_footprint()
	await _test_pathability_modifier()
	await _test_height_jump()
	await _test_shadow_2d()

	print("")
	print("  %d passed, %d failed" % [_passed, _failed])
	print("")
	get_tree().quit(1 if _failed > 0 else 0)


# -- Directions ---------------------------------------------------------------

func _test_cardinals() -> void:
	_section("Passability.cardinals -- a heading as flags")

	_eq(Passability.cardinals(Vector3(0, 0, -1)), Passability.NORTH, "north is north")
	_eq(Passability.cardinals(Vector3(1, 0, 0)), Passability.EAST, "east is east")
	_eq(Passability.cardinals(Vector3(0, 0, 1)), Passability.SOUTH, "south is south")
	_eq(Passability.cardinals(Vector3(-1, 0, 0)), Passability.WEST, "west is west")

	# The 8-way answer: a diagonal is both of the cardinals it lies between, which is
	# what lets one rule serve a grid step and an analog heading.
	_eq(Passability.cardinals(Vector3(1, 0, -1)), Passability.NORTH | Passability.EAST,
		"north-east is both")
	_eq(Passability.cardinals(Vector3(-0.3, 0, 0.9)), Passability.SOUTH | Passability.WEST,
		"an analog heading resolves the same way")
	_eq(Passability.cardinals(Vector3.ZERO), 0, "standing still is no direction")
	_eq(Passability.cardinals(Vector3(0, 1, 0)), 0, "a purely vertical move is no direction")


# -- Crossings ----------------------------------------------------------------

func _test_zone_crossings() -> void:
	_section("AreaZone -- a grid actor crossing a 2D zone")

	var map := _build_map()
	var root: Node2D = map["root"]
	add_child(root)

	# Cells 2..4 on row z=0, slowing eastward movement by half.
	var slow := _build_zone(root, &"slow", Rect2i(Vector2i(2, 0), Vector2i(3, 1)))
	var mud: SpeedModifier = slow["modifier"]
	mud.scale = 0.5
	mud.east = true

	# Overlapping it at cells 4..5, slowing everything, to prove the two multiply.
	var tar := _build_zone(root, &"tar", Rect2i(Vector2i(4, 0), Vector2i(2, 1)))
	(tar["modifier"] as SpeedModifier).scale = 0.5

	var actor: Actor = map["actor"]
	var motion := actor.motion() as GridMotion
	_watch(slow["zone"])
	_watch(tar["zone"])

	# Shapes reach the physics server on the next physics tick, not when they are added.
	await get_tree().physics_frame
	await get_tree().physics_frame

	# -- The query itself
	_eq(AreaZone.zones_at(actor, Vector3i(3, 0, 0)).size(), 1, "one zone covers cell 3")
	_eq(AreaZone.zones_at(actor, Vector3i(4, 0, 0)).size(), 2, "two zones cover cell 4")
	_ok(AreaZone.zones_at(actor, Vector3i(0, 0, 0)).is_empty(), "no zone covers cell 0")

	# -- Walking in
	var open := motion.step_duration(Vector3i(1, 0, 0))
	await _step(actor, Vector3i(1, 0, 0))          # 0 -> 1, still outside
	_ok(_log.is_empty(), "crossing no boundary fires nothing")

	# Synchronously after step() returns, which is the commit: the zone is already known
	# and the modifier is already registered. This is the assertion the whole design is
	# for - a physics overlap signal would still be a frame away here.
	motion.step(Vector3i(1, 0, 0))                 # 1 -> 2, enters
	_eq(_log, [["entered", &"slow"]], "entering fires at commit, and only entering")
	_near(motion.speed_scale(Vector3(1, 0, 0)), 0.5, "eastward speed is halved at commit")
	_near(motion.speed_scale(Vector3(0, 0, -1)), 1.0, "northward speed is untouched")
	_near(motion.step_duration(Vector3i(1, 0, 0)), open * 2.0,
		"so the step that is entering takes twice as long")

	await _settled(actor)
	_eq(_log, [["entered", &"slow"], ["arrived", &"slow"]],
		"arriving fires when the sprite catches up")

	# -- Overlapping zones
	_log.clear()
	await _step(actor, Vector3i(1, 0, 0))          # 2 -> 3
	await _step(actor, Vector3i(1, 0, 0))          # 3 -> 4, enters the second zone
	_near(motion.speed_scale(Vector3(1, 0, 0)), 0.25, "two zones multiply, not maximise")
	_near(motion.speed_scale(Vector3(0, 0, 1)), 0.5,
		"and only the one without a direction rule applies going south")

	# -- Walking out
	_log.clear()
	motion.step(Vector3i(1, 0, 0))                 # 4 -> 5, leaves the first zone
	_eq(_log, [["leaving", &"slow"]], "leaving fires at commit, with no exit yet")
	_near(motion.speed_scale(Vector3(1, 0, 0)), 0.25,
		"the step out of the mud is still a step out of mud")

	await _settled(actor)
	_eq(_log, [["leaving", &"slow"], ["exited", &"slow"], ["arrived", &"tar"]],
		"the exit lands when the sprite is wholly out")

	_log.clear()
	await _step(actor, Vector3i(1, 0, 0))          # 5 -> 6, leaves the second
	_eq(_log, [["leaving", &"tar"], ["exited", &"tar"]], "and the last zone lets go")
	_near(motion.speed_scale(Vector3(1, 0, 0)), 1.0, "speed is its own again")
	_ok(actor.areas().is_empty(), "the actor is in no zones")

	# -- Several components on one zone
	#
	# One shape, one crossing, any number of things acting on it - a zone that speeds you
	# one way and slows you the other is two modifiers, not one with a sign. Each is asked
	# separately and each answers for its own directions.
	_section("AreaZone -- any number of components")

	var twin := _build_zone(root, &"twin", Rect2i(Vector2i(8, 0), Vector2i(2, 1)))
	var quick: SpeedModifier = twin["modifier"]
	quick.scale = 2.0
	quick.north = true

	var sticky := SpeedModifier.new()
	sticky.name = "Speed2"
	sticky.scale = 0.5
	sticky.south = true
	(twin["zone"] as AreaZone).add_child(sticky)

	await get_tree().physics_frame
	await _step(actor, Vector3i(1, 0, 0))          # 6 -> 7
	await _step(actor, Vector3i(1, 0, 0))          # 7 -> 8, into the twin

	_near(motion.speed_scale(Vector3(0, 0, -1)), 2.0, "the first component speeds north up")
	_near(motion.speed_scale(Vector3(0, 0, 1)), 0.5, "the second slows south down")
	_near(motion.speed_scale(Vector3(1, 0, 0)), 1.0, "and neither touches east")

	# The failure this guards against is one component silently winning: two that share a
	# direction have to compound, or "any number" is a fiction.
	sticky.north = true
	_near(motion.speed_scale(Vector3(0, 0, -1)), 1.0,
		"two components on one direction multiply (2.0 x 0.5)")

	# -- The filter
	_section("AreaComponent -- who is affected")

	var npc: Actor = map["npc"]
	mud.affects = AreaComponent.Affects.PLAYER
	npc.motion().step(Vector3i(0, 0, -1))          # (2, 0, 1) -> (2, 0, 0), into the mud
	_ok((slow["zone"] as AreaZone).has_actor(npc), "an unaffected actor still enters the zone")
	_near(npc.motion().speed_scale(Vector3(1, 0, 0)), 1.0,
		"but a player-only modifier does not slow it")
	await _settled(npc)

	root.queue_free()


## [AreaZone] does no shape reading of its own - it only sets up the [Area2D]/[Area3D]
## it sits under and reacts to signals/point queries the physics server resolves - so a
## [CollisionPolygon2D] sibling works exactly like a [CollisionShape2D] one. This is
## the one place that irregular shape is actually exercised end to end, since every
## other zone in this file is built from a rectangle.
func _test_zone_collision_polygon() -> void:
	_section("AreaZone -- a CollisionPolygon2D collider works the same as a CollisionShape2D")

	var map := _build_map()
	var root: Node2D = map["root"]
	add_child(root)

	var area := Area2D.new()
	area.name = "notch"
	root.add_child(area)

	var poly := CollisionPolygon2D.new()
	# Cells 2..4 on row z=0, same footprint _build_zone's rectangle covers elsewhere -
	# only the collider shape differs.
	poly.polygon = PackedVector2Array([
		Vector2(2, 0) * 16.0, Vector2(5, 0) * 16.0, Vector2(5, 1) * 16.0, Vector2(2, 1) * 16.0,
	])
	area.add_child(poly)

	var zone := AreaZone.new()
	zone.name = "Zone"
	area.add_child(zone)

	var actor: Actor = map["actor"]
	_watch(zone)

	await get_tree().physics_frame
	await get_tree().physics_frame

	_eq(AreaZone.zones_at(actor, Vector3i(3, 0, 0)).size(), 1, "the polygon's own cell is covered")
	_ok(AreaZone.zones_at(actor, Vector3i(0, 0, 0)).is_empty(), "cell 0 is outside the polygon")

	# The previous test's root is only queue_free()'d, not freed outright, so its own
	# zones can still deliver a deferred exit signal into this shared log during the
	# physics_frame awaits above. Clear once more right before the assertions that
	# actually care what is in it.
	_log.clear()

	await _step(actor, Vector3i(1, 0, 0))          # 0 -> 1, still outside
	await _step(actor, Vector3i(1, 0, 0))          # 1 -> 2, enters
	_eq(_log, [["entered", &"notch"], ["arrived", &"notch"]],
		"body_entered/exited fire the same way for a polygon as for a rectangle shape")

	root.queue_free()


# -- Input modifier -----------------------------------------------------------

func _test_input_modifier() -> void:
	_section("InputModifier -- a '/' staircase turns right into up-right")

	var map := _build_map()
	var root: Node2D = map["root"]
	add_child(root)
	var player := _build_actor(root, map["ctx"], &"player", Vector3i(1, 0, 0))
	(player.motion() as GridMotion).direction_count = 8

	var stairs := _build_zone(root, &"stairs", Rect2i(Vector2i(2, -3), Vector2i(4, 4)))
	var mod := InputModifier.new()
	stairs["zone"].add_child(mod)

	await _step(player, Vector3i(1, 0, 0))          # (1,0) -> (2,0), onto the stairs
	_ok(player.facing_locked, "facing locks on the way in")

	var intent := InputIntent.new()
	intent.step = Vector3i(1, 0, 0)
	mod.modify(player, intent)
	_eq(intent.step, Vector3i(1, 0, -1), "right climbs")
	await _step(player, intent.step)
	_eq(player.cell(), Vector3i(3, 0, -1), "and the actor goes up-right")
	_eq(player.facing(), Vector3i(1, 0, 0), "still facing right")

	intent.step = Vector3i(-1, 0, 0)
	mod.modify(player, intent)
	_eq(intent.step, Vector3i(-1, 0, 1), "left descends")
	_eq(player.facing(), Vector3i(-1, 0, 0), "facing left, not down")

	intent.step = Vector3i(0, 0, -1)
	mod.modify(player, intent)
	_eq(intent.step, Vector3i(0, 0, -1), "straight up is left alone")

	# A zone one cell big: standing in it, the up-right diagonal lands outside, the same
	# as stepping off the side of a flight wider than the actor.
	var narrow := _build_zone(root, &"narrow", Rect2i(Vector2i(10, 0), Vector2i(1, 1)))
	var side := InputModifier.new()
	narrow["zone"].add_child(side)
	var hiker := _build_actor(root, map["ctx"], &"hiker", Vector3i(9, 0, 0))
	(hiker.motion() as GridMotion).direction_count = 8
	await _step(hiker, Vector3i(1, 0, 0))           # onto (10,0)
	intent.step = Vector3i(1, 0, 0)
	side.modify(hiker, intent)
	_eq(intent.step, Vector3i(1, 0, 0), "a step whose diagonal lands off the zone stays level")
	side.applies_on = AreaComponent.On.ORIGIN
	intent.step = Vector3i(1, 0, 0)
	side.modify(hiker, intent)
	_eq(intent.step, Vector3i(1, 0, -1), "unless applies_on says the origin is enough")
	_eq(hiker.facing(), Vector3i(1, 0, 0), "facing follows the horizontal either way")

	# Wall off the next diagonal up: the step keeps its horizontal half.
	var wall := _build_actor(root, map["ctx"], &"wall", Vector3i(4, 0, -2))
	await get_tree().process_frame
	intent.step = Vector3i(1, 0, 0)
	mod.modify(player, intent)
	_eq(intent.step, Vector3i(1, 0, 0), "a blocked climb drops its vertical part")
	wall.get_parent().queue_free()
	await get_tree().process_frame

	await _step(player, Vector3i(-1, 0, 1))         # (3,-1) -> (2,0)
	await _step(player, Vector3i(-1, 0, 1))         # (2,0) -> (1,1), off the stairs
	_ok(not player.facing_locked, "facing lock is put back on the way out")

	root.queue_free()
	await get_tree().process_frame


# -- Footprints ---------------------------------------------------------------

func _test_footprint() -> void:
	_section("AreaComponent -- applies_on with a 2x2 footprint")

	var map := _build_map()
	var root: Node2D = map["root"]
	add_child(root)
	# Zone is the single column x = 4. A 2x2 anchored at (2,5) covers x 2..3: off it.
	var strip := _build_zone(root, &"strip", Rect2i(Vector2i(4, 4), Vector2i(1, 4)))
	var zone: AreaZone = strip["zone"]
	var mod: SpeedModifier = strip["modifier"]
	mod.applies_on = AreaComponent.On.DESTINATION
	var big := _build_actor(root, map["ctx"], &"big", Vector3i(2, 0, 5))
	big.footprint = Vector3i(2, 1, 2)
	await get_tree().physics_frame
	await get_tree().physics_frame

	_ok(not zone.covers(big, Vector3i(2, 0, 5)), "anchor (2,5): no part on the zone")
	_ok(zone.covers(big, Vector3i(3, 0, 5)), "anchor (3,5): the right half is on it")

	await _step(big, Vector3i(1, 0, 0))             # anchor 2 -> 3, right half onto x = 4
	_ok(big.in_area(zone), "in the zone though the anchor cell is not")
	_ok(mod.planned_step_in_scope(big, Vector3i(3, 0, 5), Vector3i(3, 0, 6)),
		"DESTINATION: moving along with part still on it counts")
	_ok(not mod.planned_step_in_scope(big, Vector3i(3, 0, 5), Vector3i(2, 0, 5)),
		"DESTINATION: stepping wholly off does not")
	mod.applies_on = AreaComponent.On.ORIGIN
	_ok(mod.planned_step_in_scope(big, Vector3i(3, 0, 5), Vector3i(2, 0, 5)),
		"ORIGIN: the same step off counts, it began on the zone")

	await _step(big, Vector3i(-1, 0, 0))            # anchor 3 -> 2, wholly off
	_ok(not big.in_area(zone), "and is out once no part is on it")

	root.queue_free()
	await get_tree().process_frame


# -- Pathability -------------------------------------------------------------

func _test_pathability_modifier() -> void:
	_section("PathabilityModifier -- a region overrides the painted pathing")
	const N := Passability.NORTH
	const E := Passability.EAST
	const S := Passability.SOUTH
	const W := Passability.WEST

	var map := _build_map()
	var root: Node2D = map["root"]
	var ctx: MapContext = map["ctx"]
	var layer := TileMapLayer.new()
	layer.name = "Pathing"
	layer.tile_set = load("res://games/jrpg/jrpg_pathing.tres")
	root.add_child(layer)
	ctx.collision_node = ^"../Pathing"
	# (3,0) painted as a solid wall (mask 0 is atlas (0,0)).
	layer.set_cell(Vector2i(3, 0), 0, Vector2i(0, 0))
	add_child(root)

	var bridge := _build_zone(root, &"bridge", Rect2i(Vector2i(3, 0), Vector2i(1, 1)))
	bridge["modifier"].queue_free()
	var region := PathabilityModifier.new()
	region.name = "Pathability"
	bridge["zone"].add_child(region)
	await get_tree().physics_frame
	await get_tree().physics_frame

	var wall := Vector3i(3, 0, 0)
	_eq(Passability.directions(ctx, wall), Passability.OPEN, "an all-open region opens a painted wall")
	_eq(Passability.directions(ctx, Vector3i(2, 0, 0)), Passability.OPEN, "a cell beside it is untouched")

	var shape: CollisionShape2D = bridge["area"].get_child(0)
	shape.disabled = true
	_eq(Passability.directions(ctx, wall), 0, "shape disabled, the painted wall answers again")
	_ok(not region.is_active() and not region.applies_to(map["actor"]),
		"the AreaComponent base reads the disabled shape as inactive for everyone")
	shape.disabled = false
	await get_tree().physics_frame
	await get_tree().physics_frame

	region.north = false
	region.south = false
	_eq(Passability.directions(ctx, wall), E | W, "unchecked sides are closed")
	_ok(Passability.allows_step(ctx, Vector3i(2, 0, 0), wall), "east-west across it is allowed")
	_ok(not Passability.allows_step(ctx, Vector3i(3, 0, 1), wall), "north into it from below is not")

	region.east = false
	var walker: Actor = map["actor"]          # at (0,0)
	await _step(walker, Vector3i(1, 0, 0))    # 0 -> 1
	await _step(walker, Vector3i(1, 0, 0))    # 1 -> 2
	_ok(await _step(walker, Vector3i(1, 0, 0)), "a walker steps onto the region by its open west side")
	_ok(not await _step(walker, Vector3i(1, 0, 0)), "and cannot leave by its closed east side")
	_eq(walker.cell(), wall, "it stays on the region")

	root.queue_free()
	await get_tree().process_frame


# -- Mock height --------------------------------------------------------------

func _height_zone(root: Node2D, id: StringName, cells: Rect2i, height: int) -> Dictionary:
	var built := _build_zone(root, id, cells)
	built["modifier"].queue_free()
	var region := HeightRegion.new()
	region.name = "Height"
	region.height = height
	built["zone"].add_child(region)
	built["region"] = region
	return built


func _test_height_jump() -> void:
	_section("HeightRegion -- mock height and grid jumps")
	const E := Vector3i(1, 0, 0)
	const W := Vector3i(-1, 0, 0)

	var map := _build_map()
	var root: Node2D = map["root"]
	var ctx: MapContext = map["ctx"]
	var walker: Actor = map["actor"]          # at (0,0)
	add_child(root)
	_height_zone(root, &"ledge_a", Rect2i(0, 0, 1, 1), 1)
	var ledge_b := _height_zone(root, &"ledge_b", Rect2i(2, 0, 1, 1), 1)
	await get_tree().physics_frame
	await get_tree().physics_frame

	_eq(HeightRegion.height_at(ctx, Vector3i(0, 0, 0)), 1, "a region gives its cells its height")
	_eq(HeightRegion.height_at(ctx, Vector3i(1, 0, 0)), 0, "an uncovered cell is height 0")
	_eq(walker.motion().plan_jump(E), Vector3i(2, 0, 0), "a jump clears a lower gap to the same height")
	_eq(walker.motion().plan_jump(W), null, "no same-height cell in range: refused")

	var stepped: Array = []
	var on_stepped := func (id: StringName, from: Vector3i, to: Vector3i) -> void:
		if id == walker.actor_id:
			stepped.append([from, to])
	EventBus.actor_stepped.connect(on_stepped)
	walker.set_facing(E)
	_ok(walker.motion().jump() != "", "jump() takes the planned jump the way the actor faces")
	EventBus.actor_stepped.disconnect(on_stepped)
	_eq(walker.cell(), Vector3i(2, 0, 0), "the body commits to the landing at once")
	_eq(stepped, [[Vector3i(0, 0, 0), Vector3i(2, 0, 0)]], "and actor_stepped is published for it")
	var frames := 0
	while walker.motion().is_busy() and frames < 600:
		frames += 1
		await get_tree().process_frame
	_ok(not walker.motion().is_busy(), "the arc lands")


	var wall := _height_zone(root, &"wall", Rect2i(1, 0, 1, 1), 2)
	await get_tree().physics_frame
	await get_tree().physics_frame
	_eq(walker.motion().plan_jump(W), null, "a higher cell on the way refuses the jump")
	wall["area"].queue_free()
	await get_tree().physics_frame
	await get_tree().physics_frame
	_eq(walker.motion().plan_jump(W), Vector3i(0, 0, 0), "with it gone the jump back is open")

	var npc: Actor = map["npc"]
	ctx.occupancy.place(npc.actor_id, Vector3i(0, 0, 0))
	_eq(walker.motion().plan_jump(W), null, "an occupied landing refuses the jump")
	ctx.occupancy.place(npc.actor_id, Vector3i(2, 0, 1))

	# Flat ground is all height 0: the jump reaches its full range, not the next cell.
	var flat := _build_actor(root, ctx, &"flat", Vector3i(0, 0, 5))
	await get_tree().process_frame
	_eq(flat.motion().plan_jump(E), Vector3i(2, 0, 5), "on flat ground a jump goes max_jump_cells")
	flat.motion().max_jump_cells = 4
	_eq(flat.motion().plan_jump(E), Vector3i(4, 0, 5), "and follows max_jump_cells when it changes")
	flat.footprint = Vector3i(2, 1, 2)
	flat.motion().jump_to(Vector3i(4, 0, 5), 4.0)
	_eq(ctx.occupancy.cells_of(flat.actor_id).size(), 4, "a jump claims the whole footprint at the landing")


	# A region under something pushed moves with it - from the next physics frame, when
	# the server sees the area's new transform.
	ledge_b["area"].position.x += 16.0
	await get_tree().physics_frame
	_eq(HeightRegion.height_at(ctx, Vector3i(3, 0, 0)), 1, "a moved region answers at its new cell")
	_eq(HeightRegion.height_at(ctx, Vector3i(2, 0, 0)), 0, "and no longer at its old one")

	root.queue_free()
	await get_tree().process_frame


func _test_shadow_2d() -> void:
	_section("ActorShadow2D -- shrinks, fades and drops to the ground below a cliff face")
	var map := _build_map()
	var root: Node2D = map["root"]
	var ctx: MapContext = map["ctx"]
	var layer := TileMapLayer.new()
	layer.name = "Pathing"
	layer.tile_set = load("res://games/jrpg/jrpg_pathing.tres")
	root.add_child(layer)
	ctx.collision_node = ^"../Pathing"
	# Column x=5: a two-tile cliff face (mask 0) with open ground under it at z=2.
	layer.set_cell(Vector2i(5, 0), 0, Vector2i(0, 0))
	layer.set_cell(Vector2i(5, 1), 0, Vector2i(0, 0))
	add_child(root)
	var walker: Actor = map["actor"]          # at (0,0), open ground
	walker.get_parent().position = Space.as_v2(ctx.cell_centre(Vector3i(6, 0, 0)))
	ctx.occupancy.place(walker.actor_id, Vector3i(6, 0, 0))
	var shadow := ActorShadow2D.new()
	walker.get_parent().add_child(shadow)
	await get_tree().physics_frame
	await get_tree().process_frame

	var view := walker.view()
	var feet := view.visual_offset + shadow.foot_offset
	shadow._physics_process(0.0)
	shadow._process(0.0)
	_eq(shadow.position, feet, "standing on open ground it sits at the feet")
	_near(shadow.modulate.a, shadow.opacity, "full opacity")
	_near(shadow.scale.x, 1.0, "full size")

	view.set_step_offset(Vector3(-12.0, 6.0, 0.0))   # over the cliff face at (5,0), 6 px up
	shadow._physics_process(0.0)
	shadow._process(0.0)
	_near(shadow.position.y, feet.y + 32.0, "over a cliff face it marches down two tiles to the ground")
	var t := (6.0 + 32.0) / shadow.max_height
	_near(shadow.scale.x, lerpf(1.0, shadow.min_scale, t), "smaller with the drop and the arc")
	_near(shadow.modulate.a, shadow.opacity * (1.0 - t), "and lighter")
	_ok(shadow.visible, "still shown")

	for z in range(2, 5):
		layer.set_cell(Vector2i(5, z), 0, Vector2i(0, 0))
	shadow._physics_process(0.0)
	shadow._process(0.0)
	_ok(not shadow.visible, "no ground within four tiles: hidden")

	root.queue_free()
	await get_tree().process_frame


# -- Building -----------------------------------------------------------------

func _build_map() -> Dictionary:
	var root := Node2D.new()
	root.name = "Map2D"

	var ctx := MapContext.new()
	ctx.name = "MapContext"
	ctx.map_id = &"areas"
	ctx.cell_size = Vector3(16, 0, 16)
	ctx.supports_height = false
	ctx.default_motion = Actor.MotionMode.GRID
	root.add_child(ctx)

	return {
		"root": root,
		"ctx": ctx,
		"actor": _build_actor(root, ctx, &"walker", Vector3i(0, 0, 0)),
		"npc": _build_actor(root, ctx, &"npc", Vector3i(2, 0, 1)),
	}


func _build_actor(root: Node, ctx: MapContext, id: StringName, cell: Vector3i) -> Actor:
	var body := Node2D.new()
	body.name = str(id)
	body.position = Space.as_v2(ctx.cell_centre(cell))
	root.add_child(body)

	var actor := Actor.new()
	actor.name = "Actor"
	actor.actor_id = id
	body.add_child(actor)

	var adapter := Space2D.new()
	adapter.name = "Space"
	actor.add_child(adapter)

	var motion := GridMotion.new()
	motion.name = "Motion"
	actor.add_child(motion)

	var view := ActorView.new()
	view.name = "View"
	actor.add_child(view)

	return actor


## An [Area2D] over the cell rectangle [param cells], carrying a zone and one modifier.
func _build_zone(root: Node2D, id: StringName, cells: Rect2i) -> Dictionary:
	var area := Area2D.new()
	area.name = str(id)
	area.position = Vector2(
		(float(cells.position.x) + cells.size.x * 0.5) * 16.0,
		(float(cells.position.y) + cells.size.y * 0.5) * 16.0)

	var shape := CollisionShape2D.new()
	var rect := RectangleShape2D.new()
	# A hair under the cells it covers, so a query at the centre of a neighbouring cell
	# cannot catch the edge.
	rect.size = Vector2(cells.size) * 16.0 - Vector2(0.1, 0.1)
	shape.shape = rect
	area.add_child(shape)

	var zone := AreaZone.new()
	zone.name = "Zone"
	area.add_child(zone)

	var modifier := SpeedModifier.new()
	modifier.name = "Speed"
	zone.add_child(modifier)

	root.add_child(area)
	return {"area": area, "zone": zone, "modifier": modifier}


func _watch(zone: AreaZone) -> void:
	var id := zone.area().name
	zone.actor_entered.connect(func (_a: Actor) -> void: _log.append(["entered", id]))
	zone.actor_arrived.connect(func (_a: Actor) -> void: _log.append(["arrived", id]))
	zone.actor_leaving.connect(func (_a: Actor) -> void: _log.append(["leaving", id]))
	zone.actor_exited.connect(func (_a: Actor) -> void: _log.append(["exited", id]))


# -- Awaiting a step ----------------------------------------------------------

func _step(a: Actor, dir: Vector3i) -> bool:
	if not a.motion().step(dir):
		return false
	await _settled(a)
	return true


func _settled(a: Actor) -> void:
	var frames := 0
	while a.is_moving() and frames < 600:
		frames += 1
		await get_tree().process_frame
	if a.is_moving():
		_failed += 1
		print("    FAIL  '%s' never settled" % a.actor_id)


# -- Harness ------------------------------------------------------------------

func _section(title: String) -> void:
	print("  %s" % title)


func _ok(condition: bool, what: String) -> void:
	if condition:
		_passed += 1
		print("    ok    %s" % what)
	else:
		_failed += 1
		print("    FAIL  %s" % what)


func _eq(got: Variant, want: Variant, what: String) -> void:
	if got == want:
		_passed += 1
		print("    ok    %s" % what)
	else:
		_failed += 1
		print("    FAIL  %s  (got %s, want %s)" % [what, got, want])


func _near(got: float, want: float, what: String) -> void:
	if absf(got - want) < 0.001:
		_passed += 1
		print("    ok    %s" % what)
	else:
		_failed += 1
		print("    FAIL  %s  (got %0.4f, want %0.4f)" % [what, got, want])
