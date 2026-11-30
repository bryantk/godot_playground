@tool
class_name Actor extends Node

## The identity every system talks to. A [Node], not a body subclass - that is what
## lets the identical script sit under a [CharacterBody2D] in a town and a
## [CharacterBody3D] in a field.
##
## Registers itself with its map's [MapContext] on ready and deregisters on exit.
##
## [b]It decides nothing.[/b] An actor is an id, a facing and a handful of axis children
## - a [SpaceAdapter], a [MotionController], an [ActorView] - none of which choose where
## to go. Choosing is a [PlayerController]'s job for the player, or a [GameEvent]'s for
## an NPC (its own page graph and route), and either is a child added per placement
## rather than baked into the scene. That is what lets the player and every NPC on a map
## be the same prefab: what differs is which of those, if any, is attached.

enum MotionMode { INHERIT, GRID, FREE }

## Map-unique: "player", "npc_guard". Two actors answering to one id makes every
## event that names it ambiguous, so [MapContext] refuses the second.
##
## [b]Not authored - read straight off the placement's own node name[/b], the moment
## this actor enters the tree (see [method _id_from_parent_name]), and never exported:
## the scene tree already has to carry a unique, readable name for every placement (an
## author looks at the Scene dock, not the inspector, to tell two guards apart), so a
## second, independently hand-typed id living beside it was only ever a second place for
## the two to quietly disagree. Renaming the placement's own node is what changes this
## now, not an inspector field - there is nothing here to type into any more.
##
## Still an ordinary settable field beneath that: [GameEvent] pushes its own
## authored id onto this at init when it has one, and nothing stops other code (a test
## building an [Actor] with no scene around it at all) from assigning it directly. The
## derivation above only ever fills in a still-blank id - it never overwrites one
## something else already gave this actor.
var actor_id: StringName = &""

## Walks through other actors, and is walked through by them.
##
## [b]Symmetric on purpose[/b] (open-questions 35): one flag, both directions. It does
## not mean "absent from [Occupancy]" - a phasing actor is still recorded on its cell, or
## interact could not find it and a through NPC would be unaddressable.

@export var through_actors: bool = false

## Ignores terrain: the painted pathing mask in 2D, the colliders and [GridMap] in 3D.
##
## [b]Nothing moves this actor vertically.[/b] No floor holds it up and no ledge drops it,
## so it is the one actor whose [code]y[/code] is an input rather than a lookup, and the
## only way to change its height is an explicit command. See open-questions 35 and 36.
@export var through_terrain: bool = false

@export var motion_mode: MotionMode = MotionMode.INHERIT

## Cells wide/deep/tall, from this actor's own anchor cell - the same cell [method cell]
## already reports, which is this footprint's minimum corner, not its centre (an
## even-width footprint has no single centre cell). [code]y[/code] is reserved for a
## future 3D pass and stays [code]1[/code] on a flat/2D map: a 2D actor's height is a
## bigger sprite, not more occupancy, and a footprint spanning cells at different
## heights or ramp states is not attempted yet ([member through_terrain] is a flat
## footprint's own escape hatch on a height map, same as it always was).
@export var footprint: Vector3i = Vector3i.ONE

## How many directions this actor's facing quantises to. 4 for game 1, 8 for game 2.
@export_range(4, 8, 4) var facing_count: int = 4

## Ignores every facing command - [method set_facing] itself is the gate, so this holds
## regardless of who is asking: a graph's `face_direction`/`face_to`, a step's own
## implicit turn, a brain, a route. A page's `lock_facing` (event-pages.md) applies this
## to the actor GameEvent owns for as long as that page is active; a statue-like prop
## that must never visually reorient is the case it exists for.
@export var facing_locked: bool = false

## Forces [ActorShadow] to show even while this actor has no sprite assigned - see
## [member ActorView.visible]. Off by default: a bodiless actor mid-spawn or an
## intentionally invisible one should not cast a shadow with nothing above it. Set by
## `set_show_shadow_override` for the rare page that wants one anyway.
@export var show_shadow_override: bool = false

## A step has been committed: the body is already on [param to], the sprite is not yet.
## [signal arrived] is the other end of the same step.
##
## The pair exists because for the length of a step the body and the sprite disagree, and
## different things mean different halves of that: a trap fires when the body lands, a
## footfall sound when the sprite does. [AreaZone] is the same distinction with a shape
## around it.
signal step_committed(from: Vector3i, to: Vector3i)

signal arrived(cell: Vector3i)
signal blocked(cell: Vector3i)
signal facing_changed(dir: Vector3i)

## A fall is about to start: the actor is standing on nothing at [param from] and will
## come to rest on [param to]. The depth is [code]from.y - to.y[/code].
##
## [b]Fired before the drop, not during it[/b], and before
## [member GridMotion.fall_delay] is waited out - which is what makes that delay a window
## to do something in. A listener gets told where the actor is, where it is going and how
## long it has, and can play the hang, swing the camera or start a sound over the top of
## the default drop.
##
## It cannot yet [i]replace[/i] the fall - the actor still drops on its own afterwards.
## Taking it over is the next step, and this signature is the one that hook will use.
signal falling(from: Vector3i, to: Vector3i)

## A background route's own paused progress, question 52: written the moment a lease
## seizes this actor away from whatever [EventRunner] was driving its route (stage-c-
## plan.md segment 7), consumed and cleared the next time that route resumes. Carried
## here rather than on the runner or [EventScheduler] because a route's runner is
## discarded the instant it is preempted - there being nothing left to ask - and
## because whatever later drives this actor's route (a fresh [GameEvent] activation, a
## reload from disk) finds its resume point by reading the actor, with no back-channel
## to whoever used to own it. [code]{"hash": String, "frames": Array}[/code] - the same
## shape [method EventRunner.to_save]'s own [code]frames[/code] key already is, plus a
## [method EventCommand.doc_hash] of the route as newly recompiled, so a changed route
## restarts from its own beginning instead of resuming into a graph that no longer
## matches (segment 5a's "restart is always a legal downgrade", at route granularity).
var suspended_route: Dictionary = {}

## The path the [code]move_route[/code] command last computed for this actor, as JSON
## move commands - [code]{"command": "move_to", "args": {"cell": [x, y, z]}}[/code], one
## per step. Kept until the next [code]move_route[/code] on this actor replaces it, and
## written into saves ([method to_save]) so the most recent one survives a reload.
var move_route: Array = []

var _ctx: MapContext = null
var _adapter: SpaceAdapter = null
var _motion: MotionController = null
var _view: ActorView = null
var _player_controller: PlayerController = null
var _facing: Vector3i = Vector3i(0, 0, 1)

## The zones this actor is standing in, and the subset it has stepped out of but not yet
## visually left. The actor owns the list; each zone owns its own per-actor state, so
## neither is a copy of the other.
var _areas: Array[AreaZone] = []
var _areas_leaving: Array[AreaZone] = []


## Derives [member actor_id] the moment this actor has a parent to read - see [method
## _id_from_parent_name] - unless something already gave it one. Runs in the editor too
## (this is the one reason [Actor] stays [code]@tool[/code]): opening the inspector on a
## fresh placement should already show a real id, not blank until the game runs.
##
## [b]Before [signal Node.ready], not inside it[/b], and deliberately not gated on
## [method Engine.is_editor_hint] the way [method _ready] is - a scene-authored actor
## already has its parent by the time [method Node._enter_tree] cascades to it (this
## file's own [method GameEvent._push_init] leans on the identical ordering guarantee
## for the same reason), so whichever of the two - this, or a [GameEvent] sibling's own
## authored id - runs first, the other's own "still blank?" check already sees the
## answer and never clobbers it.
func _enter_tree() -> void:
	if actor_id == &"":
		actor_id = _id_from_parent_name()


## The id an actor gets by default: its own placement root's own node name - [method
## Node.get_parent], not a walk further up, since event-pages.md's two authored shapes
## both put this actor directly under the placement root, the same node [DebugArea2D]/
## [DebugArea3D] sit beside for the identical reason (see either class's own doc) -
## with any hand-added [code]"__something"[/code] suffix dropped: the descriptive half
## a placement's name sometimes carries (an event's own document name, say, as in
## [code]Npc_17_9__npc_greeting[/code] becoming [code]npc_17_9[/code]), never data this
## project reads back as an id.
##
## [b]Lower-cased[/b], matching every hand-typed id already in this project
## ([code]player[/code], [code]npc_guard[/code], [code]north_door[/code] - never a
## capital anywhere) - a node is named for the Scene dock, which reads fine in
## [code]PascalCase[/code] or [code]Capitalized_Words[/code], but the id it derives
## still has to be the same lowercase shape whether it came from
## [code]Player[/code]'s own node or a hand-typed [code]player[/code], since
## [method Actor.is_player]'s own id fallback (and every graph that writes
## [code]@player[/code]) compares it exactly.
func _id_from_parent_name() -> StringName:
	var parent := get_parent()
	if parent == null:
		return &""

	var parent_name := String(parent.name)
	var sep := parent_name.find(ActorNaming.SEPARATOR)
	var stripped := parent_name if sep < 0 else parent_name.substr(0, sep)
	return StringName(stripped.to_lower())


func _ready() -> void:
	# Registering with a MapContext, reserving a cell and querying zones are all
	# run-time acts, and doing them while a scene is merely open would put occupancy
	# and the registry into a state no game session produced.
	if Engine.is_editor_hint():
		return

	_ctx = MapContext.of(self)
	_resolve_parts()

	# A grid actor's authored placement is a hand-dragged pixel position, snapped to
	# whatever grid the editor happened to be showing at the time - the map's own
	# tile grid, most often, not necessarily this actor's cell_size. cell() (and
	# everything built on it: footprint_cells, footprint_visual_offset, the debug
	# boxes) all assume [method world_position] already sits exactly on [method
	# MapContext.cell_centre] of that cell - true of any actor a step has ever moved,
	# false of one merely dropped in the editor at a stale or off-grid spot. Snapping
	# once here, before anything reads the position, is what makes "wherever it was
	# authored" and "where it behaves as if it were" the same place from frame one.
	if _ctx != null and effective_motion() == MotionMode.GRID:
		var adapt := adapter()
		if adapt != null:
			adapt.set_world_position(_ctx.cell_centre(_ctx.cell_of(adapt.world_position())))

	# Every actor gets this, not just one with a GameEvent beside it - the player
	# most of all, since it is the one actor with no GameEvent to have pushed it
	# instead (that used to be where this lived; a footprint bigger than 1x1x1 on the
	# player read as "always in its own anchor corner" because nothing ever pushed
	# its correction).
	#
	# Only when the view's own [member ActorView.visual_offset] was left at zero: a value
	# authored on the placement (by hand, or by the editor's Snap to Grid, which writes
	# this same sum) is the whole offset and wins.
	var v := view()
	if v != null and _ctx != null and v.visual_offset == Vector2.ZERO:
		v.set_visual_offset(_ctx.actor_visual_offset + footprint_visual_offset())

	if _ctx != null and _ctx.register(self):
		# Deferred, because the parts may not exist yet. A scene-authored actor has
		# its children before _ready, but one built in code - by hand or by
		# [ActorFactory] - gets them added after it is already in the tree, and
		# reserving a cell before the adapter exists would claim the origin.
		_claim_spawn_cell.call_deferred()
		_claim_spawn_zones.call_deferred()


## Cache the axis children. Safe to call repeatedly; the getters call it when
## something is still missing, so the order children are added in does not matter.
func _resolve_parts() -> void:
	if _adapter == null:
		_adapter = _find_child_of_type("SpaceAdapter") as SpaceAdapter
	if _motion == null:
		_motion = _find_child_of_type("MotionController") as MotionController
	if _view == null:
		_view = _find_child_of_type("ActorView") as ActorView
	if _player_controller == null:
		_player_controller = _find_child_of_type("PlayerController") as PlayerController


## A grid actor takes its spawn cell, and declares how it blocks while it is there.
##
## Free actors own no cells, so they are absent from [Occupancy] entirely - that is what
## [member through_actors] is [i]not[/i] for, and why the flag is registered here rather
## than standing in for "is in the table".
##
## A spawn is a [method Occupancy.place_many]: it cannot fail. Two blockers authored onto
## one tile used to be an error, and is now presumed intentional (open-questions 34) - the
## same thing a teleport or an event placement produces, and they walk off normally
## because only a voluntary step is refused. [method Occupancy.place_many] over
## [method footprint_cells] rather than [method Occupancy.place] over [method cell]
## alone - identical for the default 1x1x1 footprint, and what claims every cell a
## bigger one covers.
func _claim_spawn_cell() -> void:
	if _ctx == null or effective_motion() != MotionMode.GRID:
		return
	_ctx.occupancy.set_phasing(actor_id, through_actors)
	_ctx.occupancy.place_many(actor_id, footprint_cells())


## The zones an actor is standing in the moment it spawns.
##
## Grid crossings are resolved at step commit, so an actor authored on top of a zone would
## not be in it until it stepped out and back again - it would start in the mud and not be
## slowed by it. Free motion needs none of this: an [Area3D] reports a body that appears
## inside it, so this is grid movement's gap alone.
##
## A further physics frame past [method _claim_spawn_cell], because a collider added in the
## same frame as the actor has not reached the physics server yet and the query would come
## back empty.
func _claim_spawn_zones() -> void:
	if effective_motion() != MotionMode.GRID or not is_inside_tree():
		return
	await get_tree().physics_frame
	if not is_inside_tree():
		return

	update_areas(AreaZone.zones_under(self, cell()))
	settle_areas()


func _exit_tree() -> void:
	# Nothing was claimed in the editor, so there is nothing to give back.
	if Engine.is_editor_hint():
		return

	clear_areas()
	if _ctx != null:
		_ctx.unregister(self)


# -- Identity -----------------------------------------------------------------

func context() -> MapContext:
	return _ctx


func adapter() -> SpaceAdapter:
	if _adapter == null:
		_resolve_parts()
	return _adapter


func motion() -> MotionController:
	if _motion == null:
		_resolve_parts()
	return _motion


func view() -> ActorView:
	if _view == null:
		_resolve_parts()
	return _view


## The [PlayerController] driving this actor, if any - null for an NPC (driven by a
## [GameEvent] instead, or nothing at all) - which is the difference between two
## placements of the same prefab.
func player_controller() -> PlayerController:
	if _player_controller == null:
		_resolve_parts()
	return _player_controller


## Is this the player? A [PlayerController] is the real test; the id is the fallback
## for a map where the player is placed without one (a cutscene-only scene, a test
## rig).
##
## [b]One definition, used everywhere[/b] - the [code]player_*[/code] signals on
## [EventBus] and [AreaComponent]'s PLAYER filter both ask here. Two copies of this test
## is how "the trap fires for the player but the music cue does not" happens.
func is_player() -> bool:
	return player_controller() != null or actor_id == &"player"


## [member motion_mode] with INHERIT resolved against the map's default.
func effective_motion() -> MotionMode:
	if motion_mode != MotionMode.INHERIT:
		return motion_mode
	if _ctx != null:
		return _ctx.default_motion
	return MotionMode.GRID


# -- Position -----------------------------------------------------------------

func world_position() -> Vector3:
	var adapt := adapter()
	return adapt.world_position() if adapt != null else Vector3.ZERO


## The cell this actor is in. A grid actor's body is always exactly on a cell - the
## sprite is the thing that lags - so this never reports a half-cell state.
##
## [b]This footprint's anchor corner, not its centre[/b], once [member footprint] is
## bigger than [code]Vector3i.ONE[/code] - see [method footprint_cells].
func cell() -> Vector3i:
	if _ctx == null:
		return Vector3i.ZERO
	return _ctx.cell_of(world_position())


## Every cell [member footprint] covers right now, anchored at [method cell]. Exactly
## [code][cell()][/code] for the default 1x1x1 footprint, which is what keeps every
## existing actor's own path through [Occupancy]/[Passability] identical to before this
## existed.
func footprint_cells() -> Array[Vector3i]:
	return footprint_cells_at(cell())


## [method footprint_cells] as if the actor stood with its anchor on [param anchor] - the
## cells a step would occupy before it is taken.
func footprint_cells_at(anchor: Vector3i) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	for x in footprint.x:
		for z in footprint.z:
			out.append(anchor + Vector3i(x, 0, z))
	return out


## Every cell one step past [method footprint_cells]'s own edge facing [method facing]
## reaches - what an interact check (or anything else asking "what is directly ahead")
## should test against, once [member footprint] is bigger than [code]Vector3i.ONE[/code].
## A 2-wide footprint facing a cardinal direction returns 2 cells, one per column along
## that edge, not just the single cell ahead of the anchor - "standing in front of a
## wide thing" reaches all of it, not only its near corner. Exactly
## [code][cell() + facing()][/code] for the default 1x1x1 footprint (or a diagonal
## facing on any footprint, which only ever has one true corner cell to be ahead of),
## which is every existing caller's own case from before this existed.
##
## Per-axis: an axis [method facing] does not move along keeps every value that axis'
## own width already covers (the footprint's whole span perpendicular to travel); an
## axis it does move along pins to whichever edge - far or near - that facing leaves,
## since a footprint can only be ahead of the edge it is walking away from.
func facing_cells() -> Array[Vector3i]:
	var dir := facing()
	var anchor := cell()
	var pinned_x: int = anchor.x + footprint.x - 1 if dir.x > 0 else (anchor.x if dir.x < 0 else -1)
	var pinned_z: int = anchor.z + footprint.z - 1 if dir.z > 0 else (anchor.z if dir.z < 0 else -1)

	var out: Array[Vector3i] = []
	for c in footprint_cells():
		if (dir.x == 0 or c.x == pinned_x) and (dir.z == 0 or c.z == pinned_z):
			out.append(c + dir)
	return out


## The correction a footprint bigger than 1x1x1 needs so its sprite reads as centred
## on the whole footprint rather than on just [method cell]'s own anchor corner.
## [method world_position] sits at the anchor cell's own centre ([method
## MapContext.cell_centre] never centres a footprint, only ever one cell), so a
## footprint wider than 1x1 needs pushing right/down by half of the *extra* cells'
## own width/depth to land back on the footprint's true centre. Zero with no
## [MapContext] to read [member MapContext.cell_size] off, or for the default 1x1x1
## footprint every actor before this existed has.
func footprint_visual_offset() -> Vector2:
	if _ctx == null:
		return Vector2.ZERO
	var extra := Vector2(footprint.x - 1, footprint.z - 1)
	return extra * Vector2(_ctx.cell_size.x, _ctx.cell_size.z) * 0.5


func facing() -> Vector3i:
	return _facing


## Segment E's own save/load action: enough to place this actor back where it was on a
## freshly reloaded map - cell and facing for a grid actor, world position for a free
## one (the same split [method effective_motion] already draws everywhere else).
## Deliberately not everything [GridMotion.to_save]/[method FreeMotion] might one day
## capture - a mid-command resume is [EventRunner]'s own business (segment 5b), reached
## through [EventScheduler]/[EventRunner]'s own save, not this. This is just "where was
## this actor standing".
func to_save() -> Dictionary:
	var c := cell()
	var w := world_position()
	var f := facing()
	var out := {
		"cell": [c.x, c.y, c.z],
		"world": [w.x, w.y, w.z],
		"facing": [f.x, f.y, f.z],
	}
	if not suspended_route.is_empty():
		out["suspended_route"] = suspended_route
	if not move_route.is_empty():
		out["move_route"] = move_route

	# Runtime overrides event commands set (set_through, set_visible, ...). Always
	# written: the authored value is not necessarily the default, so "absent" can't mean
	# "unchanged".
	out["facing_locked"] = facing_locked
	out["through_actors"] = through_actors
	out["through_terrain"] = through_terrain
	out["show_shadow_override"] = show_shadow_override
	var m := motion()
	if m != null:
		out["speed"] = m.speed
	var v := view()
	if v != null:
		if v.color != Color.WHITE:
			out["color"] = v.color.to_html()
		out["visible"] = v.visible
		out["y_level"] = v.y_level
		out["step_in_place"] = v.step_in_place
		out["lock_animation"] = v.lock_animation
		out["animation_speed"] = v.animation_speed_scale
		var vis := v.visual()
		var tex: Variant = vis.get("texture") if vis != null else null
		if tex is Texture2D and (tex as Texture2D).resource_path != "":
			out["sheet"] = (tex as Texture2D).resource_path
	return out


## The inverse of [method to_save]. Placed via [method Occupancy.place], never
## [method Occupancy.commit_step] - no step happened, so there is nothing to publish
## [signal EventBus.actor_stepped] for.
func from_save(state: Dictionary) -> void:
	set_facing(_v3i_of(state.get("facing", [0, 0, 0])))
	suspended_route = (state.get("suspended_route", {}) as Dictionary).duplicate(true)
	move_route = (state.get("move_route", []) as Array).duplicate(true)

	# Absent means white - a save taken while tinted and loaded after the tint was
	# cleared (or vice versa) must land on what the save says, not on what the map
	# happened to start as.
	# Each override only when present, so an older save leaves the authored value alone.
	facing_locked = bool(state.get("facing_locked", facing_locked))
	through_terrain = bool(state.get("through_terrain", through_terrain))
	show_shadow_override = bool(state.get("show_shadow_override", show_shadow_override))
	if state.has("through_actors"):
		through_actors = bool(state["through_actors"])
		if _ctx != null:
			_ctx.occupancy.set_phasing(actor_id, through_actors)
	var m := motion()
	if m != null and state.has("speed"):
		m.speed = float(state["speed"])

	var v := view()
	if v != null:
		var saved_color := str(state.get("color", ""))
		v.set_color(Color.html(saved_color) if Color.html_is_valid(saved_color) else Color.WHITE)
		# Sheet before visible: apply_art sets visibility itself.
		if state.has("sheet"):
			v.apply_art({"sheet": str(state["sheet"])})
		if state.has("visible"):
			v.set_visible(bool(state["visible"]))
		if state.has("y_level"):
			v.set_y_level(int(state["y_level"]))
		if state.has("step_in_place"):
			v.set_step_in_place(bool(state["step_in_place"]))
		if state.has("lock_animation"):
			v.set_lock_animation(bool(state["lock_animation"]))
		if state.has("animation_speed"):
			v.set_animation_speed_scale(float(state["animation_speed"]))

	var adapt := adapter()
	if adapt == null:
		return

	if effective_motion() == MotionMode.GRID and _ctx != null:
		var c := _v3i_of(state.get("cell", [0, 0, 0]))
		_ctx.occupancy.place(actor_id, c)
		adapt.set_world_position(_ctx.cell_centre(c))
	else:
		adapt.set_world_position(_v3_of(state.get("world", [0.0, 0.0, 0.0])))


static func _v3i_of(raw: Variant) -> Vector3i:
	if raw is Array and (raw as Array).size() >= 3:
		var a := raw as Array
		return Vector3i(int(a[0]), int(a[1]), int(a[2]))
	return Vector3i.ZERO


static func _v3_of(raw: Variant) -> Vector3:
	if raw is Array and (raw as Array).size() >= 3:
		var a := raw as Array
		return Vector3(float(a[0]), float(a[1]), float(a[2]))
	return Vector3.ZERO


func set_facing(dir: Vector3i) -> void:
	if facing_locked or dir == Vector3i.ZERO or dir == _facing:
		return
	var was := _facing
	_facing = Space.quantise(Vector3(dir), facing_count)
	if _facing == was:
		return
	var v := view()
	if v != null:
		v.set_facing(_facing)
	facing_changed.emit(_facing)
	# Actor is @tool but EventBus is not, so in the editor the autoload is a bare Node
	# with none of these signals.
	if Engine.is_editor_hint():
		return
	EventBus.actor_turned.emit(actor_id, was, _facing)
	if is_player():
		EventBus.player_turned.emit(was, _facing)


## A step was refused, on [param to]. The actor has not moved and is still on its own
## cell. Both refusals - terrain and occupancy - come through here so there is one
## place a bump is announced; see [signal EventBus.actor_blocked] for why a bump is
## published but opens no round.
func report_blocked(to: Vector3i) -> void:
	var from := cell()
	blocked.emit(to)
	EventBus.actor_blocked.emit(actor_id, from, to)
	if is_player():
		EventBus.player_blocked.emit(from, to)


## A step has settled: the sprite has caught up to the body on [param at]. The other
## half of [signal step_committed] - see [signal EventBus.actor_settled].
func report_settled(at: Vector3i) -> void:
	arrived.emit(at)
	EventBus.actor_settled.emit(actor_id, at)
	if is_player():
		EventBus.player_settled.emit(at)


## A fall is about to start, ending on [param to]. See [signal falling] for what a
## listener can do with it and when it arrives.
func report_falling(to: Vector3i) -> void:
	var from := cell()
	falling.emit(from, to)
	EventBus.actor_falling.emit(actor_id, from, to)
	if is_player():
		EventBus.player_falling.emit(from, to)


func is_moving() -> bool:
	var m := motion()
	return m != null and m.is_busy()


## Physically translating, as opposed to [method is_moving]'s "busy with a command".
## The distinction only bites for free motion, where steering with the stick moves the
## actor with nothing in flight - see [method MotionController.is_travelling].
func is_travelling() -> bool:
	var m := motion()
	return m != null and m.is_travelling()


# -- Areas --------------------------------------------------------------------
#
# Membership lives here rather than on the zones because it is the actor that carries it
# around: the zones an actor is in are the ones it has to be taken out of when it leaves
# the map, and keeping the list means the exit does not need a second query - the first
# one already said which zones stopped covering it.

func areas() -> Array[AreaZone]:
	return _areas


func in_area(zone: AreaZone) -> bool:
	return _areas.has(zone)


## Enter [param zone] now. The free-motion path, called by the zone's own overlap signal,
## where there is no lagging sprite - so the actor is in it and has arrived in it at the
## same moment.
func enter_area(zone: AreaZone) -> void:
	if zone == null or _areas.has(zone):
		return
	_areas.append(zone)
	zone.mark_entered(self)
	if effective_motion() == MotionMode.FREE:
		zone.mark_arrived(self)


## Leave [param zone] now, the other half of [method enter_area].
func exit_area(zone: AreaZone) -> void:
	if zone == null or not _areas.has(zone):
		return
	_areas.erase(zone)
	_areas_leaving.erase(zone)
	zone.mark_leaving(self)
	zone.mark_exited(self)


## The zones covering the cell just committed to, from [GridMotion].
##
## Entering is reported at once; leaving is only announced here and finished in
## [method settle_areas], because the body being out is not the same as being out - the
## sprite is still inside the shape for the length of the step. Keeping the zone in the
## list until then is also what lets a modifier apply to the step that is leaving.
func update_areas(found: Array[AreaZone]) -> void:
	_drop_invalid_areas()

	for zone in found:
		if _areas.has(zone):
			# Stepped out and back in before the exit landed - a cancelled step, or a
			# teleport that finished where it started.
			if _areas_leaving.has(zone):
				_areas_leaving.erase(zone)
				zone.mark_inside(self)
		else:
			_areas.append(zone)
			zone.mark_entered(self)

	for zone in _areas:
		if not found.has(zone) and not _areas_leaving.has(zone):
			_areas_leaving.append(zone)
			zone.mark_leaving(self)


## The sprite has caught up with the body, which is the moment an exit is complete and an
## arrival has happened. Called by [GridMotion] at settle.
func settle_areas() -> void:
	_drop_invalid_areas()

	for zone in _areas_leaving:
		_areas.erase(zone)
		zone.mark_exited(self)
	_areas_leaving.clear()

	for zone in _areas:
		zone.mark_arrived(self)


## Leave everything, without the zones being told twice. For teardown: an actor that is
## freed inside a zone must not leave itself in that zone's occupant table.
func clear_areas() -> void:
	for zone in _areas:
		if is_instance_valid(zone):
			zone.mark_exited(self)
	_areas.clear()
	_areas_leaving.clear()


## A zone can be freed - a map torn down, an event removing its own trigger - while an
## actor is standing in it.
func _drop_invalid_areas() -> void:
	_areas = _areas.filter(is_instance_valid)
	_areas_leaving = _areas_leaving.filter(is_instance_valid)


# -- Internals ----------------------------------------------------------------

## Children are found by class rather than by name so a scene author can name the
## nodes anything and the factory can add them without agreeing on a convention.
func _find_child_of_type(type_name: String) -> Node:
	for child in get_children():
		if child.is_class(type_name) or _script_is(child, type_name):
			return child
	return null


func _script_is(node: Node, type_name: String) -> bool:
	var script: Script = node.get_script()
	while script != null:
		if script.get_global_name() == StringName(type_name):
			return true
		script = script.get_base_script()
	return false
