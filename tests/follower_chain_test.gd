extends Node

## Headless assertions over the party caterpillar: [Occupancy]'s follower pass-through rules
## and [FollowerChain] building, trailing, grouping and saving its followers.
##
##     godot --headless --path . res://tests/follower_chain_test.tscn

var _passed := 0
var _failed := 0


func _ready() -> void:
	print("")
	print("party -- FollowerChain")
	print("")

	_test_occupancy_pass_through()
	await _test_chain()
	await _test_spacing()
	await _test_diagonal()
	await _test_trail_and_catch_up()
	await _test_jump()

	print("")
	print("  %d passed, %d failed" % [_passed, _failed])
	print("")
	get_tree().quit(1 if _failed > 0 else 0)


func _test_occupancy_pass_through() -> void:
	_section("Occupancy -- followers pass the leader and each other, nobody else")
	var occ := Occupancy.new()
	occ.set_leader(&"hero", true)
	occ.set_follower(&"f1", true)
	occ.set_follower(&"f2", true)
	var cell := Vector3i(4, 0, 4)

	occ.place(&"f1", cell)
	_ok(occ.is_free_for(cell, &"hero"), "the leader may step onto a follower")
	_ok(occ.is_free_for(cell, &"f2"), "a follower may step onto another follower")
	_ok(not occ.is_free_for(cell, &"npc"), "any other actor is blocked by a follower")

	occ.place(&"hero", Vector3i(5, 0, 4))
	_ok(occ.is_free_for(Vector3i(5, 0, 4), &"f1"), "a follower may step onto the leader")
	_ok(not occ.is_free_for(Vector3i(5, 0, 4), &"npc"), "but the leader still blocks everyone else")

	occ.place(&"npc", Vector3i(6, 0, 4))
	_ok(not occ.is_free_for(Vector3i(6, 0, 4), &"f1"), "a follower is blocked by an ordinary actor")
	_ok(not occ.is_free_for(Vector3i(6, 0, 4), &"hero"), "and so is the leader")

	var changes: Dictionary[Vector3i, StringName] = {cell: &"hero"}
	_ok(occ.commit(changes), "a committed step onto a follower goes through")


func _test_chain() -> void:
	_section("FollowerChain -- a follower per sheeted party member, trailing the player")

	var root := Node3D.new()
	add_child(root)
	var ctx := MapContext.new()
	ctx.map_id = &"follower_test_map"
	ctx.cell_size = Vector3.ONE
	ctx.default_motion = Actor.MotionMode.GRID
	root.add_child(ctx)
	var player := _build_actor(root, &"player", Vector3i(5, 0, 5), ctx)

	var member := PartyMember.new()
	member.id = &"melina"
	member.follower_sheet = ImageTexture.create_from_image(Image.create(4, 4, false, Image.FORMAT_RGBA8))
	var plain := PartyMember.new()
	plain.id = &"no_sheet"
	var active: Array[PartyMember] = [member, plain]
	Party.active = active
	Party.changed.emit()

	await _frames(4)
	var follower := ctx.actor(&"melina")
	_ok(follower != null, "a follower was built for the member with a sheet")
	_ok(ctx.actor(&"no_sheet") == null, "and none for the member without one")
	_eq(follower.cell() if follower != null else Vector3i.ZERO, player.cell(),
		"it starts on the player's cell")

	for i in 3:
		player.motion().step(Vector3i(1, 0, 0))
		await _frames(3)
	_eq(player.cell(), Vector3i(8, 0, 5), "the player walked three cells east")
	_eq(follower.cell(), Vector3i(7, 0, 5), "the follower stands on the player's last footprint")
	_ok(ctx.occupancy.is_free_for(follower.cell(), &"player"), "the player can walk onto it")
	_ok(not ctx.occupancy.is_free_for(follower.cell(), &"someone_else"),
		"another actor cannot")
	_section("FollowerChain -- @follower_N names them, and break/regroup hand them to events")
	var event_ctx := EventContext.for_event(ctx, &"follower_test_map", &"cutscene", null)
	_eq(event_ctx.resolve("@follower_1"), follower, "@follower_1 is the first in the chain")
	_ok(event_ctx.resolve("@follower_2") == null, "and @follower_2 is nothing with one follower")
	_eq(event_ctx.resolve("@melina"), follower, "the member's own id still works")

	FollowerChain.break_follow()
	_ok(FollowerChain.is_broken(follower), "break_follow stops it following")
	var parked := follower.cell()
	player.motion().step(Vector3i(1, 0, 0))
	await _frames(4)
	_eq(follower.cell(), parked, "so it stays put while the player walks on")
	follower.motion().move_to(Vector3i(parked.x, 0, parked.z + 2))
	await _frames(20)
	_eq(follower.cell(), Vector3i(parked.x, 0, parked.z + 2), "and a move command can walk it elsewhere")

	FollowerChain.regroup("player")
	_ok(FollowerChain.is_regrouping(), "regroup is in progress")
	await _frames(60)
	_ok(not FollowerChain.is_regrouping(), "and finishes once it has stopped")
	_eq(follower.cell(), player.cell(), "mode player puts it on the player's cell")
	_ok(not FollowerChain.is_broken(follower), "and it follows again")

	player.motion().step(Vector3i(1, 0, 0))
	await _frames(3)
	FollowerChain.break_follow()
	follower.motion().move_to(Vector3i(0, 0, 0), {"path": "raw"})
	FollowerChain.regroup("line")
	await _frames(60)
	_ok(not FollowerChain.is_regrouping(), "regroup line finishes too")
	_eq(follower.cell(), FollowerChain.slot_for(0), "and leaves it on its slot behind the player")

	_section("FollowerChain -- remove, add back, and save")
	FollowerChain.remove_member(&"melina")
	await _frames(3)
	_ok(ctx.actor(&"melina") == null, "remove_member takes the follower off the map")
	var saved := FollowerChain.to_save()
	_eq((saved["excluded"] as Array).size(), 1, "and the removal is saved")
	FollowerChain.from_save({})
	await _frames(4)
	_ok(ctx.actor(&"melina") != null, "an empty save brings the member back")

	FollowerChain.show_followers(false)
	_ok(true, "hiding with no view to hide does not error")

	FollowerChain.reset()
	root.queue_free()
	await _frames(2)


func _test_spacing() -> void:
	_section("FollowerChain -- follow_distance and a 2x2 leader")

	var root := Node3D.new()
	add_child(root)
	var ctx := MapContext.new()
	ctx.map_id = &"follower_spacing_map"
	ctx.cell_size = Vector3.ONE
	ctx.default_motion = Actor.MotionMode.GRID
	root.add_child(ctx)
	var player := _build_actor(root, &"player", Vector3i(5, 0, 5), ctx)
	player.footprint = Vector3i(2, 1, 2)
	(player.motion() as GridMotion).direction_count = 8
	var pc := PlayerController.new()
	pc.follow_distance = 2
	player.add_child(pc)

	var member := PartyMember.new()
	member.id = &"tall"
	member.follower_sheet = ImageTexture.create_from_image(Image.create(4, 4, false, Image.FORMAT_RGBA8))
	var active: Array[PartyMember] = [member]
	Party.active = active
	Party.changed.emit()
	await _frames(4)

	var follower := ctx.actor(&"tall")
	_eq(follower.footprint, player.footprint, "the follower takes the leader's footprint")
	for i in 4:
		player.motion().step(Vector3i(1, 0, 0))
		await _frames(3)
	await _frames(6)
	_eq(follower.cell(), Vector3i(7, 0, 5), "two cells back: its footprint ends where the player's starts")

	player.motion().step(Vector3i(1, 0, -1))
	await _frames(10)
	_ok(follower.cell() != player.cell(), "a diagonal step is not taken for a teleport")
	_eq(follower.cell(), Vector3i(8, 0, 5), "and the follower moves up one slot")

	# Running: the controller would reset the scale from (no) input, so hold it off.
	pc.set_process(false)
	pc.set_physics_process(false)
	var lead := player.motion() as GridMotion
	var fol := follower.motion() as GridMotion
	await _frames(10)
	# The follower is two trail cells back (follow_distance 2), so it replays each of the
	# player's steps two player steps later.
	lead.set_run_scale(1.75)
	lead.step(Vector3i(1, 0, 0))                 # a running step east...
	lead.set_run_scale(1.0)                      # ...released before anyone else moves
	_eq(lead.last_step_pace().y, 1.75, "the running step is stamped at its commit")
	await _frames(20)
	lead.step(Vector3i(1, 0, 0))
	await _frames(20)
	_eq(fol.run_scale(), 1.0, "the follower is still replaying the walk before it")
	lead.step(Vector3i(1, 0, 0))
	await _frames(20)
	_eq(fol.run_scale(), 1.75, "then takes the running step at the running pace")
	lead.step(Vector3i(1, 0, 0))
	await _frames(20)
	_eq(fol.run_scale(), 1.0, "and the walk after it at a walk")

	pc.set_process(true)
	pc.set_physics_process(true)

	# queue_step held during a step commits with its own pace as that step lands. Needs a
	# view: a viewless actor settles inside step() itself, so nothing is ever in flight.
	var pacer := _build_actor(root, &"pacer", Vector3i(5, 0, 12), ctx)
	var view := ActorView.new()
	view.name = "View"
	pacer.add_child(view)
	await _frames(2)
	var pm := pacer.motion() as GridMotion
	pm.speed = 4.0
	pm.step(Vector3i(1, 0, 0))
	pm.queue_step(Vector3i(1, 0, 0), 6.0, 1.5)
	_eq(pm.speed, 4.0, "a queued pace waits for the step in flight")
	var guard := 0
	while pacer.cell() != Vector3i(7, 0, 12) and guard < 600:
		guard += 1
		await get_tree().process_frame
	_eq([pm.speed, pm.run_scale(), pacer.cell()], [6.0, 1.5, Vector3i(7, 0, 12)],
		"and is applied as the queued step commits")

	FollowerChain.reset()
	root.queue_free()
	await _frames(2)


func _test_diagonal() -> void:
	_section("FollowerChain -- diagonal steps are copied as diagonal steps")

	var root := Node3D.new()
	add_child(root)
	var ctx := MapContext.new()
	ctx.map_id = &"follower_diagonal_map"
	ctx.cell_size = Vector3.ONE
	ctx.default_motion = Actor.MotionMode.GRID
	root.add_child(ctx)
	var player := _build_actor(root, &"player", Vector3i(5, 0, 5), ctx)
	(player.motion() as GridMotion).direction_count = 8

	var member := PartyMember.new()
	member.id = &"diag"
	member.follower_sheet = ImageTexture.create_from_image(Image.create(4, 4, false, Image.FORMAT_RGBA8))
	var active: Array[PartyMember] = [member]
	Party.active = active
	Party.changed.emit()
	await _frames(4)
	var follower := ctx.actor(&"diag")

	var seen: Array[Vector3i] = []
	for dir in [Vector3i(1, 0, -1), Vector3i(1, 0, -1), Vector3i(1, 0, -1)]:
		player.motion().step(dir)
		for i in 20:
			await get_tree().physics_frame
			if seen.is_empty() or seen.back() != follower.cell():
				seen.append(follower.cell())
	print("    follower path ", seen)
	_eq(follower.cell(), Vector3i(7, 0, 3), "the follower is one diagonal behind")
	_ok(not seen.has(Vector3i(6, 0, 5)) and not seen.has(Vector3i(5, 0, 4)),
		"and got there diagonally, not round two sides")

	# A move command (move_by, what an event's "move" node calls) up-right, on the
	# follower itself the way @follower_1 addresses it.
	FollowerChain.break_follow()
	var from := follower.cell()
	var walked: Array[Vector3i] = [from]
	var record := func(id: StringName, _from: Vector3i, to: Vector3i) -> void:
		if id == &"diag":
			walked.append(to)
	EventBus.actor_stepped.connect(record)
	follower.motion().move_by(Vector3i(2, 0, -2))
	await _frames(60)
	EventBus.actor_stepped.disconnect(record)
	_eq(walked, [from, from + Vector3i(1, 0, -1), from + Vector3i(2, 0, -2)] as Array[Vector3i],
		"a diagonal move command on an 8-way follower walks the diagonal")

	FollowerChain.reset()
	root.queue_free()
	await _frames(2)


func _test_trail_and_catch_up() -> void:
	_section("FollowerChain -- walking the trail, and the catch-up failsafe")

	var root := Node3D.new()
	add_child(root)
	var ctx := MapContext.new()
	ctx.map_id = &"follower_catch_up_map"
	ctx.cell_size = Vector3.ONE
	ctx.default_motion = Actor.MotionMode.GRID
	root.add_child(ctx)
	var player := _build_actor(root, &"player", Vector3i(5, 0, 5), ctx)
	(player.motion() as GridMotion).direction_count = 8
	var pc := PlayerController.new()
	pc.follower_catch_up_distance = 4
	player.add_child(pc)

	var member := PartyMember.new()
	member.id = &"laggard"
	member.follower_sheet = ImageTexture.create_from_image(Image.create(4, 4, false, Image.FORMAT_RGBA8))
	var active: Array[PartyMember] = [member]
	Party.active = active
	Party.changed.emit()
	await _frames(4)
	var follower := ctx.actor(&"laggard")

	# Held back while the player walks north, up-right, east: the trail is
	# (6,3) (5,4) (5,5). The straight-line step from (5,5) toward its slot (6,3) is
	# up-right onto (6,4) - blocked here, as a staircase corner would be.
	var blocker := _build_actor(root, &"blocker", Vector3i(6, 0, 4), ctx)
	await _frames(2)
	FollowerChain.break_follow()
	for dir in [Vector3i(0, 0, -1), Vector3i(1, 0, -1), Vector3i(1, 0, 0)]:
		player.motion().step(dir)
		await _frames(3)
	FollowerChain._broken.clear()
	await _frames(20)
	_eq(follower.cell(), Vector3i(6, 0, 3), "a lagging follower walks the trail round a blocked shortcut")

	# Far off and walled in by other actors: it comes back through them, then has its
	# own collision back.
	blocker.get_parent().queue_free()
	for x in range(8, 12):
		_build_actor(root, StringName("wall_%d" % x), Vector3i(x, 0, 3), ctx)
	await _frames(2)
	follower.motion().move_to(Vector3i(20, 0, 3), {"path": "raw"})
	_eq(follower.cell(), Vector3i(20, 0, 3), "the follower was put 13 cells away")
	# A viewless actor walks a whole route inside one frame, so one is enough to see
	# it come back - and still be flagged, since the flags drop on the next frame.
	await _frames(1)
	_ok(follower.through_terrain and ctx.occupancy.phases(&"laggard"),
		"past the distance it ignores terrain and actors on the way back")
	_eq(follower.cell(), FollowerChain.slot_for(0), "and reaches its slot through the wall of actors")
	await _frames(2)
	_ok(not follower.through_terrain and not ctx.occupancy.phases(&"laggard"),
		"then collides normally again")

	FollowerChain.reset()
	root.queue_free()
	await _frames(2)


func _test_jump() -> void:
	_section("FollowerChain -- a gap the leader jumped is jumped, not teleported")

	var root := Node3D.new()
	add_child(root)
	var ctx := MapContext.new()
	ctx.map_id = &"follower_jump_map"
	ctx.cell_size = Vector3.ONE
	ctx.default_motion = Actor.MotionMode.GRID
	root.add_child(ctx)
	var player := _build_actor(root, &"player", Vector3i(5, 0, 5), ctx)
	player.add_child(PlayerController.new())

	var member := PartyMember.new()
	member.id = &"jumper"
	member.follower_sheet = ImageTexture.create_from_image(Image.create(4, 4, false, Image.FORMAT_RGBA8))
	var active: Array[PartyMember] = [member]
	Party.active = active
	Party.changed.emit()
	await _frames(4)
	var follower := ctx.actor(&"jumper")
	var motion := player.motion() as GridMotion

	motion.step(Vector3i(0, 0, -1))           # (5,5) -> (5,4)
	await _frames(20)
	motion.jump_to(Vector3i(5, 0, 2), 0.5)    # (5,4) -> (5,2), over (5,3)
	while motion.is_busy():
		await _frames(1)
	await _frames(20)
	_eq(follower.cell(), Vector3i(5, 0, 4), "the follower waits on the take-off cell, not snapped to the leader")

	motion.step(Vector3i(0, 0, -1))           # (5,2) -> (5,1)
	await _frames(2)
	_ok((follower.motion() as GridMotion).is_jumping(), "it jumps the gap itself")
	await _frames(60)
	_eq(follower.cell(), Vector3i(5, 0, 2), "and lands on the leader's landing cell")

	FollowerChain.reset()
	root.queue_free()
	await _frames(2)


func _build_actor(root: Node, id: StringName, cell: Vector3i, ctx: MapContext) -> Actor:
	var body := Node3D.new()
	body.name = str(id)
	body.position = ctx.cell_centre(cell)
	root.add_child(body)

	var actor := Actor.new()
	actor.name = "Actor"
	actor.actor_id = id
	actor.facing_count = 4
	body.add_child(actor)

	var adapter := Space3D.new()
	adapter.name = "Space"
	actor.add_child(adapter)

	var motion := GridMotion.new()
	motion.name = "Motion"
	motion.direction_count = 4
	actor.add_child(motion)
	return actor


func _frames(count: int) -> void:
	for i in count:
		await get_tree().physics_frame


func _section(title: String) -> void:
	print("  %s" % title)


func _ok(condition: bool, what: String) -> void:
	print(("    ok    " if condition else "    FAIL  ") + what)
	if condition:
		_passed += 1
	else:
		_failed += 1


func _eq(got: Variant, want: Variant, what: String) -> void:
	_ok(got == want, what if got == want else "%s (got %s, want %s)" % [what, str(got), str(want)])
