## Map executors.
##
## The camera vocabulary ([code]shake[/code]/[code]camera_to[/code]/[code]camera_follow[/code]/
## [code]camera_move_by[/code]/[code]camera_bounds[/code]) lives in events/commands/
## camera_execs.gd.

## How long to wait for a freshly loaded scene to register its own [MapContext] before
## giving up - [code]core/save_game.gd[/code]'s own guard (600 ticks, ~10s at 60fps),
## mirrored here rather than shared: that file polls from a [Node]'s own [method
## Node._process] loop, this from a tick-driven executor with no [SceneTree] of its own
## to [code]await[/code] (event_command_exec.gd's "commands never await" rule).
const _MAP_WAIT_TICKS := 600


## Shared machinery for [code]change_map[/code]/[code]change_map_marker[/code]: fade out
## (if asked), swap the scene, wait for the new [MapContext] to register, place the
## player (each subclass's own [method _place]), fade in (if asked). Question 51's
## "next" port is what lets an exclusive runner ride this out and keep going on the far
## side - owned by [EventScheduler], not whatever [GameEvent]/[Actor] spawned it, since
## either may no longer exist once the old scene is gone.
##
## [b]Always the player, never [code]@self[/code][/b]: a map transfer's whole point is
## "where do I, the player, end up" - [code]@self[/code] might be a door or a bodiless
## trigger that has no equivalent, or any equivalent at all, on the destination map.
##
## [b]The three [EventBus] lifecycle signals[/b] this fires - [code]map_exiting[/code],
## [code]map_loaded[/code], [code]map_arrived[/code] - bracket the whole thing with
## [constant ModeStack.Mode.TRANSITION]: pushed the instant [method start] runs (before
## even the fade-out), popped once [method _place] has landed the player on the far
## side. Nothing needs to check it directly here - [EventScheduler]/[GridMotion]/
## [FreeMotion] already gate themselves on [method ModeStack.pauses_physics] - so a
## background route or a held-direction walk simply cannot advance while the map
## underneath it is being replaced.
##
## [b]Both fades collapse to one frame under [method DebugFlags.is_fast_forward][/b] -
## [method start]/[method _begin_fade_in] read [code]fade_out[/code]/[code]fade_in[/code]
## as 0 while it is held, same as an author leaving either unset. [_Phase.WAIT_MAP]
## is not sped up alongside them - it is waiting on a real scene load, not on elapsed
## time, so there is nothing fast-forward could skip there.
class ChangeMapBase extends EventCommandExec:
	enum _Phase { FADE_OUT, WAIT_MAP, FADE_IN, DONE }
	var _phase: int = _Phase.DONE
	var _guard := 0

	func survives_teardown() -> bool:
		return true

	func start() -> void:
		_guard = 0
		# "on map exit" - before even the fade-out, so a listener (ModeStack.Mode.
		# TRANSITION below, pushed for exactly this reason) has already taken effect by
		# the time anything else in this same tick could react to it.
		ModeStack.push(ModeStack.Mode.TRANSITION)
		EventBus.map_exiting.emit(ctx.map)

		var seconds := 0.0 if DebugFlags.is_fast_forward() else float(args.get("fade_out", 0.0))
		if seconds > 0.0:
			GameUI.fade_to(0.0, seconds, load_texture_arg(args.get("texture", "")))
			_phase = _Phase.FADE_OUT
		else:
			_swap_scene()

	func _swap_scene() -> void:
		var tree := Engine.get_main_loop() as SceneTree
		tree.change_scene_to_file(str(args.get("map", "")))
		_phase = _Phase.WAIT_MAP
		_guard = 0

	func _begin_fade_in() -> void:
		var seconds := 0.0 if DebugFlags.is_fast_forward() else float(args.get("fade_in", 0.0))
		if seconds > 0.0:
			GameUI.fade_to(1.0, seconds, load_texture_arg(args.get("texture", "")))
			_phase = _Phase.FADE_IN
		else:
			_phase = _Phase.DONE

	func tick(_delta: float) -> int:
		if _phase == _Phase.FADE_OUT:
			if GameUI.is_fading():
				return Status.RUNNING
			_swap_scene()

		if _phase == _Phase.WAIT_MAP:
			var tree := Engine.get_main_loop() as SceneTree
			var found: MapContext = tree.get_first_node_in_group(&"map_context")
			if found == null:
				_guard += 1
				if _guard > _MAP_WAIT_TICKS:
					push_warning(
						"EventRunner: change_map to \"%s\" - the new scene never registered a MapContext."
						% str(args.get("map", "")))
					_phase = _Phase.DONE
					return Status.DONE
				return Status.RUNNING
			# "on map load" - the scene exists and registered itself, nothing placed on
			# it yet. See EventBus.map_loaded's own doc for why this and "on map ready"
			# below are kept as two separate moments.
			EventBus.map_loaded.emit(found)
			# Identity (map_id/event_id) is untouched - only the live map reference moves
			# (question 51). @player below resolves fresh against it rather than a
			# pointer into whatever map just went away.
			ctx.rebind_map(found)
			# After _place(), not before - a listener asking "where is the player" (a
			# camera refocus, say) must see them already at the marker/cell this move
			# actually lands on, not wherever the destination scene's own authoring left
			# them standing before that.
			_place(found)
			# "on map ready" - background event processing and actor movement resume
			# (ModeStack.pauses_physics(), read by EventScheduler.tick/GridMotion/
			# FreeMotion) the same moment the fade-in that reveals this starts.
			ModeStack.pop()
			EventBus.map_arrived.emit(found)
			_begin_fade_in()

		if _phase == _Phase.FADE_IN:
			if GameUI.is_fading():
				return Status.RUNNING
			_phase = _Phase.DONE

		return Status.DONE if _phase == _Phase.DONE else Status.RUNNING

	## Places the player on the newly loaded, already-rebound map. The base does
	## nothing; each concrete command below reads its own args to find where.
	func _place(_map_ctx: MapContext) -> void:
		pass


## Leaves for another map (question 51), placing the player at an explicit cell/facing -
## the "just tell me where" half of map transfer. See [ChangeMapMarker] for the "a named
## point in the destination scene" half. Both cell and facing are optional: omitted,
## each is left exactly as the destination scene's own authored placement already has it.
class ChangeMap extends ChangeMapBase:
	func _place(_map_ctx: MapContext) -> void:
		var player := ctx.resolve("@player")
		if player == null:
			return
		if args.has("cell"):
			player.motion().move_to(Vector3i(args.get("cell", Vector3i.ZERO)), {"path": "raw"})
		if args.has("facing"):
			var dir := Vector3i(args.get("facing", Vector3i.ZERO))
			if dir != Vector3i.ZERO:
				player.motion().face(dir)


## Leaves for another map, placing the player at a named [MapMarker2D]/[MapMarker3D]
## nested somewhere under the destination scene - "a linked scene and a named teleport
## location" - instead of a hand-typed cell. This command's own [code]facing[/code]
## argument overrides the marker's; with neither set, the player's facing is left
## exactly as it was.
class ChangeMapMarker extends ChangeMapBase:
	func _place(map_ctx: MapContext) -> void:
		# TODO: Player should be a global level - how to do cross 2d/3d/grid?
		var player := ctx.resolve("@player")
		if player == null:
			return

		var marker_name := StringName(str(args.get("marker", "")))
		var marker := _find_marker(map_ctx.get_parent(), marker_name)
		if marker == null:
			push_warning("EventRunner: change_map_marker - no marker named \"%s\" under \"%s\"."
				% [str(marker_name), str(args.get("map", ""))])
			return

		var world: Vector3
		var marker_facing := Vector3i.ZERO
		if marker is MapMarker2D:
			var m2 := marker as MapMarker2D
			world = Space.as_v3(m2.global_position)
			marker_facing = m2.resolved_facing()
		elif marker is MapMarker3D:
			var m3 := marker as MapMarker3D
			world = m3.global_position
			marker_facing = m3.resolved_facing()
		else:
			return

		player.motion().move_to(map_ctx.cell_of(world), {"path": "raw"})

		var dir := Vector3i(args.get("facing", Vector3i.ZERO))
		if dir == Vector3i.ZERO:
			dir = marker_facing
		if dir != Vector3i.ZERO:
			player.motion().face(dir)

	## The [MapMarker2D]/[MapMarker3D] anywhere under [param root] named
	## [param marker_name], or null. Recursive rather than one fixed path: event-pages.md
	## leaves exactly where a marker sits under the map root up to the author, the same
	## "search, don't assume a path" reasoning [code]graph_editor_panel.gd[/code]'s own
	## actor/GameEvent lookups already follow.
	static func _find_marker(root: Node, marker_name: StringName) -> Node:
		if (root is MapMarker2D or root is MapMarker3D) and root.marker_name == marker_name:
			return root
		for child in root.get_children():
			var found := _find_marker(child, marker_name)
			if found != null:
				return found
		return null


## Enables or disables an [AreaZone] by name - the zone node's own name, or the
## Area2D/Area3D it sits under - searched anywhere under the current map.
class SetAreaEnabled extends EventCommandExec:
	func start() -> void:
		var zone_name := str(args.get("zone", ""))
		var root: Node = ctx.map.get_parent() if ctx.map != null else null
		var node: Node = root.find_child(zone_name, true, false) if root != null else null
		var zone := node as AreaZone if node is AreaZone else AreaZone.of(node)
		if zone == null:
			push_warning("EventRunner: set_area_enabled - no AreaZone named \"%s\"." % zone_name)
			return
		var on := bool(args.get("enabled", true))
		zone.set_enabled(on)
		# Recorded so a save/load of this map puts it back (SaveGame.load).
		GameState.set_zone_enabled(ctx.map_id, str(root.get_path_to(zone)), on)


static func table() -> Dictionary:
	return {
		"change_map": ChangeMap,
		"change_map_marker": ChangeMapMarker,
		"set_area_enabled": SetAreaEnabled,
	}
