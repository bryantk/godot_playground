@tool
extends EditorPlugin

## "Snap to Grid" on the 2D and 3D editor toolbars. Moves each grid [Actor]'s body onto
## the centre of the cell it is standing in - the same snap [method Actor._ready] does at
## run time, done at authoring time instead so the scene shows where the actor really
## starts. Acts on the selected actors (a placement root, or the Actor node under it), or
## on every grid actor in the scene when nothing selected is one. One undo step.
##
## The sprite is centred too, the way [ActorView] places it at run time: its position on
## the body, and its offset [member MapContext.actor_visual_offset] plus half the extra
## width of a footprint bigger than one cell - so a 2x2 actor's sprite sits over all four
## cells rather than its top-left one.

var _buttons: Array[Button] = []


func _enter_tree() -> void:
	for container in [CONTAINER_CANVAS_EDITOR_MENU, CONTAINER_SPATIAL_EDITOR_MENU]:
		var b := Button.new()
		b.text = "Snap to Grid"
		b.flat = true
		b.tooltip_text = "Snap the selected actors - or every grid actor in the scene - onto their cell centres, and centre their sprites on their footprints."
		b.pressed.connect(snap)
		add_control_to_container(container, b)
		_buttons.append(b)


func _exit_tree() -> void:
	for b in _buttons:
		remove_control_from_container(
			CONTAINER_CANVAS_EDITOR_MENU if b == _buttons[0] else CONTAINER_SPATIAL_EDITOR_MENU, b)
		b.queue_free()
	_buttons.clear()


func snap() -> void:
	var root := EditorInterface.get_edited_scene_root()
	if root == null:
		return

	var actors: Array[Actor] = []
	for node in EditorInterface.get_selection().get_selected_nodes():
		var a := _actor_of(node)
		if a != null and not actors.has(a):
			actors.append(a)
	if actors.is_empty():
		for node in root.find_children("*", "Actor", true, false):
			actors.append(node as Actor)

	var undo := get_undo_redo()
	undo.create_action("Snap actors to grid")
	var moved := 0
	for a in actors:
		var body := a.get_parent()
		var ctx := MapContext.of(a)
		if ctx == null or not (body is Node2D or body is Node3D) or not _is_grid(a, ctx):
			continue
		var was: Variant = body.get("position")
		var world := Space.as_v3(was) if body is Node2D else was as Vector3
		var centre := ctx.cell_centre(ctx.cell_of(world))
		var now: Variant = Space.as_v2(centre) if body is Node2D else centre
		var changed := _centre_sprite(undo, a, ctx)
		if now != was:
			undo.add_do_property(body, &"position", now)
			undo.add_undo_property(body, &"position", was)
			changed = true
		if changed:
			moved += 1
	undo.commit_action()
	print("Grid Snap: moved %d of %d actor(s)." % [moved, actors.size()])


## Queues the sprite's resting placement onto [param undo]; true if anything changes.
## [method Actor.footprint_visual_offset] needs a context the editor never gives the
## actor, so the same sum is made here from [param ctx].
static func _centre_sprite(undo: EditorUndoRedoManager, a: Actor, ctx: MapContext) -> bool:
	var view := a.view()
	if view == null or view.visual() == null:
		return false
	var changed := false

	var extra := Vector2(a.footprint.x - 1, a.footprint.z - 1)
	var want := ctx.actor_visual_offset + extra * Vector2(ctx.cell_size.x, ctx.cell_size.z) * 0.5
	if view.visual_offset != want:
		undo.add_do_property(view, &"visual_offset", want)
		undo.add_undo_property(view, &"visual_offset", view.visual_offset)
		changed = true

	# On the body, where the view puts it once the game runs. 2D only: a 3D visual's
	# resting position carries the terrain's surface height, which the view works out.
	var visual := view.visual()
	if visual is Node2D and (visual as Node2D).position != Vector2.ZERO:
		undo.add_do_property(visual, &"position", Vector2.ZERO)
		undo.add_undo_property(visual, &"position", (visual as Node2D).position)
		changed = true
	return changed


## The [Actor] [param node] is, or is the placement root of.
static func _actor_of(node: Node) -> Actor:
	if node is Actor:
		return node
	for child in node.get_children():
		if child is Actor:
			return child
	return null


## [method Actor.effective_motion] without a registered context - in the editor the
## actor never resolved one.
static func _is_grid(a: Actor, ctx: MapContext) -> bool:
	var mode := a.motion_mode
	if mode == Actor.MotionMode.INHERIT:
		mode = ctx.default_motion
	return mode == Actor.MotionMode.GRID
