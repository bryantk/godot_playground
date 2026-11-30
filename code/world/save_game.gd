extends Node

## One save slot, on top of the hooks stage C's segment 5 built. Autoloaded as
## [code]SaveGame[/code].
##
## [b]The envelope[/b] is [code]{format, scene_path, game_state, scheduler, actors,
## party}[/code]: [member Party.to_save] composes straight in alongside the rest.
## [member GameState.to_save]/[method EventScheduler.to_save] compose straight in, and
## [code]scene_path[/code] is read off [member SceneTree.current_scene] rather than a
## separate map-id-to-scene registry - there is nothing else to keep in sync as maps are
## added. [code]actors[/code] is [code]actor_id -> [method Actor.to_save][/code] for every
## actor the current map has registered.
##
## [b]Restore order is deliberate[/b]: change scene, wait for the new map to actually
## register itself (reusing [code]&"map_context"[/code], the same group
## [DebugPassabilityView] already finds the current map by), [GameState] (a restored
## runner's doc reload or a page's own conditions may read a flag - [i]and[/i] which
## actors this map's own [method GameState.is_erased] now says are gone, see below),
## then every actor's position and facing, and only then [EventScheduler] - which leases
## actors and can push [constant ModeStack.Mode.CUTSCENE], and should only do either once
## everyone involved is standing where they belong rather than mid-teleport.
##
## [b]`erase_event` survives this reload[/b]: the scene comes back fresh off its
## [code].tscn[/code], erased placement and all, so before any actor's own state is
## restored this re-removes whichever ones [method GameState.is_erased] still names for
## this map - the load-time equivalent of the command itself (actor_execs.gd's own
## [code]EraseEvent[/code]).
##
## [b]Known gap:[/b] a [FreeMotion] actor's own mid-flight state (velocity, an
## in-progress jump) is not captured - [method Actor.to_save] restores position only, the
## same "restart is a legal downgrade" (question 39) segments 5a/5b already lean on.

const FORMAT := 1
const SLOT_PATH := "user://save_slot_1.json"


func can_load() -> bool:
	return FileAccess.file_exists(SLOT_PATH)


## False if the save was refused outright - during BATTLE, or with no current map to
## save from at all - rather than silently writing an empty or partial slot.
func save() -> bool:
	var scene := get_tree().current_scene
	if scene == null or scene.scene_file_path == "":
		push_error("SaveGame: no current scene to save.")
		return false

	var scheduler_state := EventScheduler.to_save()
	if scheduler_state.is_empty():
		# EventScheduler already logged why (BATTLE) - nothing more to add.
		return false

	var actors := {}
	# Not MapContext.of(scene): that walks scene's own children then upward, which
	# never finds a MapContext sitting *below* the scene root (Upscale/World/Map/
	# MapContext, three levels down here) - the same group DebugPassabilityView and
	# this file's own load() already use is what actually answers "the current map".
	var ctx: MapContext = get_tree().get_first_node_in_group(&"map_context")
	if ctx != null:
		for a in ctx.actors():
			if a.has_meta(&"party_follower"):
				continue  # rebuilt from Party + FollowerChain on load, not restored by id
			actors[str(a.actor_id)] = a.to_save()

	var envelope := {
		"format": FORMAT,
		"scene_path": scene.scene_file_path,
		"game_state": GameState.to_save(),
		"scheduler": scheduler_state,
		"actors": actors,
		"party": Party.to_save(),
		"followers": FollowerChain.to_save(),
		"camera": ctx.camera_rig().to_save() if ctx != null and ctx.camera_rig() != null else {},
		"halts": ModeStack.halts,
	}

	var f := FileAccess.open(SLOT_PATH, FileAccess.WRITE)
	if f == null:
		push_error("SaveGame: could not open '%s' for writing." % SLOT_PATH)
		return false
	f.store_string(JSON.stringify(envelope))
	f.close()
	return true


## Awaitable - the scene change it starts is deferred by Godot itself, so the caller
## has to wait for the new map before anything here can touch it.
func load() -> bool:
	if not can_load():
		return false

	var envelope: Variant = JSON.parse_string(FileAccess.get_file_as_string(SLOT_PATH))
	if not (envelope is Dictionary):
		push_error("SaveGame: '%s' is not valid JSON." % SLOT_PATH)
		return false
	var data: Dictionary = envelope

	# Drop whatever the map being left behind was doing before abandoning it - the same
	# reasoning EventScheduler.reset's own doc gives for calling it here.
	EventScheduler.reset()
	ModeStack.reset()

	get_tree().change_scene_to_file(str(data.get("scene_path", "")))

	var ctx: MapContext = null
	var guard := 0
	while ctx == null and guard < 600:
		await get_tree().process_frame
		ctx = get_tree().get_first_node_in_group(&"map_context")
		guard += 1
	if ctx == null:
		push_error("SaveGame: the loaded scene never registered a MapContext.")
		return false

	GameState.from_save(data.get("game_state", {}))
	Party.from_save(data.get("party", {}))
	FollowerChain.from_save(data.get("followers", {}))

	var actor_states: Dictionary = data.get("actors", {})
	for a in ctx.actors():
		if GameState.is_erased(ctx.map_id, a.actor_id):
			var root := a.get_parent()
			if root != null:
				root.queue_free()
			continue
		var saved: Variant = actor_states.get(str(a.actor_id))
		if saved is Dictionary:
			a.from_save(saved as Dictionary)

	var zones := GameState.zones_on(ctx.map_id)
	for path: String in zones:
		var zone := ctx.get_parent().get_node_or_null(path) as AreaZone
		if zone != null:
			zone.set_enabled(zones[path])

	var rig := ctx.camera_rig()
	if rig != null:
		rig.from_save(data.get("camera", {}))

	EventScheduler.from_save(data.get("scheduler", {}), ctx)
	# After the scheduler, which pushes CUTSCENE for its own exclusive runner.
	for i in int(data.get("halts", 0)):
		ModeStack.halts += 1
		ModeStack.push(ModeStack.Mode.CUTSCENE)
	return true
