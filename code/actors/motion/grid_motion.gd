class_name GridMotion extends MotionController

## Cell-to-cell stepping. Works in either space - which is what makes grid movement
## in a 3D town a change of one field rather than a new controller.
##
## The body is authoritative and always exactly on a cell; the sprite is a lie that
## catches up. Physics queries, occupancy and event triggers therefore never see a
## half-cell state, and a cutscene that teleports an actor mid-step just cancels the
## tween.
##
## Everything happens at commit: the occupancy commit and [signal EventBus.actor_stepped],
## fired unconditionally for every grid actor. One moment when a step happened, so
## monsters and traps observe identical state - there is no per-actor flag or mode that
## silences it; a listener that only wants some actors' steps filters them itself. The
## land-on-it feel is [signal EventBus.actor_settled] / [code]wait_settle[/code] joining
## the key this returns, not a flag on the trigger.
##
## [b]Height, on a 3D map that declares a floor [GridMap].[/b] [Terrain] decides where a
## step in a direction actually lands - up a ramp, onto a ladder, off a ledge - so [code]
## Y[/code] stops being something the caller supplies and becomes something the map
## answers. A fall is then a chain of ordinary one-cell steps downward, paid out from
## [method _settle], with its depth fixed before the step off the ledge committed.
## [b]None of it reaches a flat map or [FreeMotion][/b]: without a floor GridMap
## [method Terrain.resolve_step] returns [code]from + dir[/code] and every expression
## here collapses to the one it was before height existed.

## How many world directions a step may take. 4 for game 1.
@export_range(4, 8, 4) var direction_count: int = 4

## How much slower a step climbs a ramp or stairs cell, as a multiplier on [member speed]
## - 1.0 leaves climbing at the same rate as flat ground, lower makes the crossing take
## longer. Never applies downhill or on the level; see [method _slope_scale].
@export_range(0.1, 1.0, 0.01) var slope_up_speed_scale: float = 0.6

## Like [member slope_up_speed_scale], but for a step whose surface drops - a ramp or
## stairs is easier going down than up, so this is closer to 1.0 rather than mirroring the
## climb's own number.
@export_range(0.1, 1.0, 0.01) var slope_down_speed_scale: float = 0.8

## A further multiplier on top of [member slope_up_speed_scale], scaled in by how closely
## the climb lines up with the camera's own depth axis (see [method Space.depth_axis]) -
## full strength climbing straight toward or away from the eye, none climbing across the
## screen. [member MotionController.depth_compensation] stretches that same axis to keep
## screen speed uniform; this is the opposite move for the one direction a slope is meant
## to read as harder, not merely foreshortened. Uphill only, same as the scale it rides on.
@export_range(0.1, 1.0, 0.01) var slope_camera_align_scale: float = 0.75

## Seconds this actor hangs in the air before a fall starts.
##
## [b]Per actor, because it is characterisation rather than physics.[/b] How far anything
## may fall is the map's business ([member MapContext.max_fall_cells]); how long *this*
## actor dangles first is a property of the actor - a heavy thing drops at once, a light
## one hovers, and the player probably wants a beat the monsters do not get.
##
## [b]It is also the choreography window.[/b] [signal Actor.falling] fires when the fall
## is announced, [i]before[/i] this is waited out, so a listener is told where the actor
## is, where it will land and how long it has to do something about it. At the default of
## zero the fall starts in the same frame the step off the ledge settles, which is what it
## did before this existed.
##
## Counted in [method _process] rather than by a [Timer] so it pauses with the rest of
## physics and dies with [method cancel].
@export_range(0.0, 2.0, 0.05, "or_greater") var fall_delay: float = 0.0

## The farthest a player's jump ([method jump] off a ladder-free cell) may reach, in
## cells. 2 clears a one-cell gap. See [method plan_jump].
@export_range(1, 8, 1, "or_greater") var max_jump_cells: int = 2

## How high a player's jump arcs the sprite, in world units - pixels on a 2D map, whose
## [member MapContext.cell_size] has no Y. Characterisation only, like [member fall_delay].
@export var jump_arc: float = 8.0

var _moving: bool = false
var _step_key: String = ""
var _queue: Array[Vector3i] = []
var _route_key: String = ""
var _step_intent: Vector3i = Vector3i.ZERO
## The speed and run scale [member _step_intent] is to be taken at, or x < 0 for "as
## the actor is" - see [method queue_step].
var _intent_pace := Vector2(-1.0, -1.0)
## [code]Vector2(speed, run scale)[/code] of the last step committed - see
## [method last_step_pace].
var _last_step_pace := Vector2(0.0, 1.0)
var _run_scale: float = 1.0

## The key minted for the step [method step] just committed, if any - kept past the
## point [member _step_key] itself is cleared. A viewless actor settles synchronously
## inside [method _commit_step], which clears [member _step_key] before [method step]
## returns, so that field alone cannot be read by a caller. This one is not cleared on
## settle, only re-armed at the start of the next [method step_keyed] call, so it
## survives exactly the window a caller needs it for.
var _last_step_key: String = ""

## The key for a fall started by [method jump] releasing a ladder - "" for a fall paid
## out from an ordinary step off a ledge, which nothing awaits.
var _fall_key: String = ""

## The step in flight, and how much of it is left, in cells: 1 at commit, 0 at settle.
## The sprite's offset is this fraction of [member _step_back], so the remaining distance
## is the state and the elapsed time is not - which is what lets the speed change mid-cell.
var _step_from: Vector3i = Vector3i.ZERO
var _step_to: Vector3i = Vector3i.ZERO
var _step_back: Vector3 = Vector3.ZERO
var _step_left: float = 0.0

## Whether the step in flight touches a ramp or stairs cell at either end, and so needs
## [method _ground_clearance] read every frame instead of the plain straight line. Decided
## once at commit; false on every step that is not, which is what makes this invisible
## everywhere else - a flat map never sets it and never pays for the raycast.
var _step_over_terrain: bool = false

## Where the sprite sits when it has caught up, which is the cell centre for everything
## except a ramp - a ramp's logical cell is its lower end, so standing on one leaves the
## body half a cell below the surface the eye can see (see [constant Terrain.RAMP_RISE]).
##
## Zero on every flat map, which is what makes this invisible to game 1: the offset walks
## from [member _step_back] to this rather than to zero, and on a flat map the two
## expressions are the same one.
var _rest: Vector3 = Vector3.ZERO

## A jump in flight - see [method jump_to]. Distinct from an ordinary step's [member
## _step_back]/[member _step_left]: the body already committed to the destination the
## instant the jump started, and this only shapes the sprite's own catch-up into an arc
## instead of the straight line an ordinary step eases back through.
var _jumping: bool = false
var _jump_back: Vector3 = Vector3.ZERO
var _jump_height: float = 0.0
var _jump_left: float = 0.0
var _jump_key: String = ""
## Cells the jump in flight crosses - [member speed] is cells per second, so the arc is
## paced against this, not against [member _jump_back]'s world units.
var _jump_cells: float = 1.0

## Cells still to fall, paid out one step at a time from [method _settle]
## (open-questions 37). The depth was measured before the step that started the fall
## committed, so this only ever counts down.
var _falling: int = 0

## Seconds left of [member fall_delay] before the drop begins, and whether this fall has
## already been announced. The flag is what keeps [signal Actor.falling] and the hang to
## the *start* of a fall rather than repeating them for every cell of it.
var _fall_wait: float = 0.0
var _fall_begun: bool = false


func _ready() -> void:
	super()
	# Only while a step is in flight. A map of standing NPCs should cost nothing.
	set_process(false)


## A falling actor is busy, and so is one still hanging before a fall. Without this the
## round would close mid-drop and a brain could steer an actor through the air, which is
## neither what a round means nor what falling looks like.
func is_busy() -> bool:
	return _moving or _jumping or _falling > 0 or _fall_wait > 0.0 or not _queue.is_empty()


## The direction to take the instant the current step settles, or ZERO for none.
##
## Set every frame by whatever is driving the actor, and set back to ZERO the moment it
## stops asking. This is what makes a held direction continuous: the next step commits
## inside [method _settle], in the same frame the tween ended, rather than a frame later
## when the driver's [method Node._process] next runs. A single dropped frame per cell
## is a visible hitch at these durations.
##
## It is an intent rather than a queue on purpose - a queue would let a released key buy
## one more step, and would replay a stale direction after a cutscene took control.
func set_step_intent(dir: Vector3i) -> void:
	_step_intent = dir
	_intent_pace = Vector2(-1.0, -1.0)


## One step at a given pace: [param step_speed] as [member MotionController.speed] and
## [param run] as the run scale. Taken now if the actor is idle; otherwise held like
## [method set_step_intent] and committed with its pace in the same frame the current step
## settles - so a driver replaying someone else's steps (a party follower) chains them
## without a dropped frame per cell, each at the speed it was first taken. Call again each
## frame to keep it; [method set_step_intent] or [method cancel] drops it.
func queue_step(dir: Vector3i, step_speed: float, run: float) -> bool:
	if not is_busy():
		speed = step_speed
		set_run_scale(run)
		return step(dir)
	_step_intent = dir
	_intent_pace = Vector2(step_speed, run)
	return true


## A run, as a multiplier on this actor's speed. Set per frame by [PlayerController]
## from [member InputIntent.run]; 1.0 is a walk.
##
## [b]A grid run is a shorter step, not a longer one.[/b] A step always crosses exactly
## one cell - that is the invariant the whole controller is built on - so the only thing
## a run can change is how long the crossing takes. It therefore goes in beside
## [member MotionController.speed] and the zone modifiers rather than anywhere near the
## distance, and [method step_duration] answers with it included.
##
## [b]It applies to the player's own steps, not to a commanded route.[/b] A [code]
## move_to[/code] in flight runs at the command's speed whatever the player is leaning
## on - see [method _process].
##
## Read fresh every frame like everything else here, so letting go of the key halfway
## across a cell slows the rest of that cell rather than the next one. Same reason the
## remaining distance is the state and the elapsed time is not.
func set_run_scale(scale: float) -> void:
	_run_scale = maxf(0.0, scale)


func run_scale() -> float:
	return _run_scale


## The pace the last committed step was started at, as [code]Vector2(speed, run
## scale)[/code] - stamped at commit, so it is that step's pace even if the run key was
## released a frame later. What [FollowerChain] replays each step at.
func last_step_pace() -> Vector2:
	return _last_step_pace


## How long one step takes. A step always crosses exactly one cell, so compensation
## cannot change the distance - it shortens the [i]time[/i] instead, which comes to the
## same screen pixels per second. At pitch 30 with full compensation a north step takes
## half as long as an east one and both advance the image 16 px per step duration.
##
## [param dir] of ZERO asks for the uncompensated duration, which is what a caller that
## just wants the nominal cadence means.
##
## Speed modifiers are included, so this is what a step in [param dir] would take right
## now rather than what it would take on open ground. It is a prediction either way: the
## step in flight is advanced frame by frame in [method _process] and re-reads the scale
## every frame, so a modifier that arrives mid-cell changes the step this returned a
## duration for.
## The run multiplier, or 1.0 while a commanded route is in flight - a [code]move_to[/code]
## crosses its cells at the speed the command asked for, not at the speed the player
## happens to be holding down.
##
## [b]Known limit:[/b] a single scripted [method step] carries no route key, so a cutscene
## that nudges the player one cell while they lean on the run key crosses that one cell
## fast. One cell, once, and the alternative is [PlayerController] having to know
## whether anything else is driving its actor - which is the coupling this exists to
## avoid.
func _step_rate_scale() -> float:
	return 1.0 if _route_key != "" else _run_scale


func step_duration(dir: Vector3i = Vector3i.ZERO) -> float:
	var d := Vector3(dir)
	var slope := 1.0 if dir == Vector3i.ZERO or _actor == null else \
		_slope_scale(_slope_rise(context(), _actor.cell(), dir), d)
	var base := 1.0 / maxf(0.01, speed * _step_rate_scale() * speed_scale(d) * slope)
	if dir == Vector3i.ZERO:
		return base
	return base * d.length() / maxf(0.01, compensate(d).length())


## One cell in [param dir]. Returns false if the destination is not enterable, having
## changed nothing but the actor's facing.
##
## Facing changes even on a blocked step, deliberately: turning to look at the wall
## you walked into is what every game of this kind does, and turning changes no cell
## so it opens no round.
##
## Neither half of a refused step is silent, though: the turn publishes
## [signal EventBus.actor_turned] and the refusal [signal EventBus.actor_blocked]
## (open-questions 6 and 7). Published, not pulsed - they drive nothing.
func step(dir: Vector3i) -> bool:
	if _actor == null or dir == Vector3i.ZERO:
		return false

	var d := Space.quantise(Vector3(dir), direction_count)
	face(d)

	if _moving:
		return false

	var ctx := context()
	if ctx == null:
		return false

	var from := _actor.cell()

	# Where a step in this direction actually lands. On a flat map that is from + d and
	# always has been; on a height map [Terrain] resolves ramps, ladders and ledges, and
	# tells us how far the actor falls afterwards.
	#
	# A through-terrain actor is the exception and owns its own Y (open-questions 35), so
	# it neither climbs nor falls and its step is the flat one.
	var plan: Dictionary
	if _actor.through_terrain:
		plan = {"ok": true, "cell": from + d, "fall": 0, "on_ladder": false}
	else:
		plan = Terrain.resolve_step(ctx, from, d, ctx.max_fall_cells)

	var to: Vector3i = plan["cell"]
	var from_cells: Array[Vector3i] = _actor.footprint_cells()
	var to_cells := _shift_cells(from_cells, to - from)
	if not plan["ok"] or not Passability.can_enter_footprint(ctx, from_cells, to_cells, _actor) \
			or not step_allowed(to_cells):
		_actor.report_blocked(to)
		return false

	# Set before committing, not after: a viewless actor settles synchronously inside
	# _commit_step, and _settle is where the fall is paid out.
	_falling = int(plan["fall"])
	_fall_begun = false
	_last_step_pace = Vector2(speed, _step_rate_scale())
	_commit_step(ctx, from, to)
	return true


## [param cells] shifted by [param delta] - the footprint version of "from + d".
## Its own tiny helper because both [method step] (checking passability) and
## [method _commit_step] (committing occupancy) need the same shift, and repeating a
## one-line map() lambda twice invites the two drifting apart.
func _shift_cells(cells: Array[Vector3i], delta: Vector3i) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	for cell: Vector3i in cells:
		out.append(cell + delta)
	return out


## Where a step from [param from] in [param dir] would land, or null if it would be
## refused - [method step]'s own checks (terrain, occupancy, footprint, restrictors)
## without committing anything or turning the actor. [param from] need not be where the
## actor stands: the footprint is shifted to it, so this can be asked of every cell of a
## hypothetical path. Cardinal only, which is all [method find_path] walks.
func plan_step(from: Vector3i, dir: Vector3i) -> Variant:
	var ctx := context()
	if _actor == null or ctx == null or dir == Vector3i.ZERO:
		return null

	var plan: Dictionary
	if _actor.through_terrain:
		plan = {"ok": true, "cell": from + dir, "fall": 0, "on_ladder": false}
	else:
		plan = Terrain.resolve_step(ctx, from, dir, ctx.max_fall_cells)
	if not plan["ok"]:
		return null

	var to: Vector3i = plan["cell"]
	var from_cells := _shift_cells(_actor.footprint_cells(), from - _actor.cell())
	var to_cells := _shift_cells(from_cells, to - from)
	if not Passability.can_enter_footprint(ctx, from_cells, to_cells, _actor) \
			or not step_allowed(to_cells):
		return null
	return to


## Is a [method jump_to] arc in flight?
func is_jumping() -> bool:
	return _jumping


## Where a jump in [param dir] from the actor's cell would land, or null if it is
## refused. Mock height ([HeightRegion]): the landing is the [b]farthest[/b] cell within
## [member max_jump_cells] where the whole footprint is at the jumper's own height, on
## paint with any open side, and free in occupancy. Anything at that height or lower is
## passed over, gaps and fences included; a higher cell ends the reach there.
func plan_jump(dir: Vector3i) -> Variant:
	var ctx := context()
	if _actor == null or ctx == null or dir == Vector3i.ZERO:
		return null
	# Mock height is 2D only. A 3D map has real height and walls this would hop over.
	var adapt := adapter()
	if adapt == null or adapt.supports_height():
		return null
	var from := _actor.cell()
	var h := HeightRegion.height_at(ctx, from)
	var best: Variant = null
	for k in range(1, max_jump_cells + 1):
		var anchor := from + dir * k
		var cells := _actor.footprint_cells_at(anchor)
		var lands := true
		var wall := false
		for cell in cells:
			var ch := HeightRegion.height_at(ctx, cell)
			if ch > h:
				wall = true
				break
			if ch < h or Passability.directions(ctx, cell) == 0:
				lands = false
		if wall:
			break
		if lands and ctx.occupancy.is_free_for_cells(cells, _actor.actor_id):
			best = anchor
	return best


## A* from the actor's cell toward [param target] over [method plan_step], four
## directions. Gives up after expanding [param max_nodes] cells, so a walled-off or
## far-off target costs a bounded amount rather than flooding the map.
##
## Returns [code]{path: Array[Vector3i], complete: bool}[/code]: [code]path[/code] is the
## cells to walk in order (start excluded), [code]complete[/code] whether it ends on
## [param target]. When the search exhausts or hits the cap without reaching it, the
## path is the best attempt - the way to whichever explored cell was closest to the
## target - and [code]complete[/code] is false. Deterministic: ties break by insertion
## order, so the same map and the same call always give the same route.
func find_path(target: Vector3i, max_nodes: int = 2000) -> Dictionary:
	var out := {"path": [] as Array[Vector3i], "complete": false}
	if _actor == null or context() == null:
		return out

	var start := _actor.cell()
	if start == target:
		out["complete"] = true
		return out

	# Open set as a binary-free list scanned for its minimum: maps here are small and the
	# cap bounds it, so the simple structure keeps tie-breaking (first inserted wins)
	# obvious. f = g + manhattan distance on the ground plane.
	var g_cost := {start: 0}
	var came_from := {}
	var open: Array[Vector3i] = [start]
	var closed := {}
	var best := start
	var best_h := _path_heuristic(start, target)
	var expanded := 0

	while not open.is_empty() and expanded < max_nodes:
		var at_index := 0
		var at_f := int(g_cost[open[0]]) + _path_heuristic(open[0], target)
		for i in range(1, open.size()):
			var f := int(g_cost[open[i]]) + _path_heuristic(open[i], target)
			if f < at_f:
				at_f = f
				at_index = i
		var at: Vector3i = open[at_index]
		open.remove_at(at_index)
		closed[at] = true
		expanded += 1

		if at == target:
			out["path"] = _path_to(came_from, at)
			out["complete"] = true
			return out

		var h := _path_heuristic(at, target)
		if h < best_h:
			best = at
			best_h = h

		for dir in Passability.STEPS:
			var landed: Variant = plan_step(at, dir)
			if landed == null:
				continue
			var next: Vector3i = landed
			if closed.has(next):
				continue
			var tentative := int(g_cost[at]) + 1
			if not g_cost.has(next) or tentative < int(g_cost[next]):
				g_cost[next] = tentative
				came_from[next] = at
				if not open.has(next):
					open.append(next)

	out["path"] = _path_to(came_from, best)
	return out


static func _path_heuristic(a: Vector3i, b: Vector3i) -> int:
	return absi(a.x - b.x) + absi(a.z - b.z) + absi(a.y - b.y)


static func _path_to(came_from: Dictionary, end: Vector3i) -> Array[Vector3i]:
	var cells: Array[Vector3i] = []
	var at := end
	while came_from.has(at):
		cells.push_front(at)
		at = came_from[at]
	return cells


## Like [method step], but returns the key for the step just taken instead of a bare
## bool - "" if it was refused. What makes a stepped route joinable: [method step]'s own
## key is unobtainable once a viewless actor has already settled synchronously inside
## this call, and a route compiles to exactly this call per cell (segment 7).
func step_keyed(dir: Vector3i) -> String:
	_last_step_key = ""
	if not step(dir):
		return ""
	return _last_step_key


## Walk to [param cell]. Straight-line-then-stop: the actor takes single steps toward
## the target and stops when one is refused. [code]path: "astar"[/code] is accepted in
## the schema and not yet implemented, so adding it later is not a format change.
func move_to(cell: Vector3i, opts: Dictionary = {}) -> String:
	if _actor == null:
		return ""

	if opts.has("speed"):
		speed = float(opts["speed"])

	if str(opts.get("path", "line")) == "raw":
		# Teleport-like: no passability, no pulse. teleport() is the command that
		# wants this; keeping it here means one code path sets position.
		var ctx := context()
		if ctx != null:
			# place(), not commit_step(): a teleport is a statement, so it lands on an
			# occupied cell rather than silently failing to move (open-questions 34).
			ctx.occupancy.place_many(_actor.actor_id, _actor.footprint_cells_at(cell))
			adapter().set_world_position(ctx.cell_centre(cell))
			_cancel_visual()
		return ""

	_queue = _line_to(cell)
	_route_key = _next_key("move")
	if _queue.is_empty():
		# Deferred, not emitted here: a caller that does `key = move_to(...); await
		# wait_for_command(key)` has not connected to the key yet at the point this
		# returns it, so emitting inline would resolve a key nothing is listening for
		# yet and the await would hang forever.
		var done := _route_key
		_route_key = ""
		EventBus.command_finished.emit.call_deferred(done)
		return done

	# Read before _advance(), not after: a viewless actor can walk the whole queue to
	# completion synchronously inside this one call, and that path clears _route_key
	# itself once it emits - reading the field afterward would return "" for a route
	# that in fact already resolved a real key, the same class of bug as jump's fall
	# key returning the wrong thing to its own caller.
	var key := _route_key
	_advance()
	return key


func cancel() -> void:
	_queue.clear()
	# Dropped too, or a cutscene that cancels the player's movement would immediately
	# take one more step in whatever direction was last held.
	_step_intent = Vector3i.ZERO
	_intent_pace = Vector2(-1.0, -1.0)
	_moving = false
	# A cancelled fall stops where it is, hang included. A cutscene that seizes an actor
	# mid-drop has said where it wants that actor, and finishing the fall underneath it
	# would move the actor out from under the thing that just took control.
	_falling = 0
	_fall_wait = 0.0
	_fall_begun = false
	if _jumping:
		_jumping = false
		if _jump_key != "":
			var jkey := _jump_key
			_jump_key = ""
			EventBus.command_finished.emit(jkey)
	_cancel_visual()
	if _route_key != "":
		var key := _route_key
		_route_key = ""
		EventBus.command_finished.emit(key)
	# Orphaned otherwise: a step in flight has a key of its own, distinct from the
	# route's, and a cutscene seizing the actor mid-step used to leave it outstanding
	# forever - a permanently unresolved join for whatever was waiting on it.
	if _step_key != "":
		var skey := _step_key
		_step_key = ""
		EventBus.command_finished.emit(skey)
	if _fall_key != "":
		var fkey := _fall_key
		_fall_key = ""
		EventBus.command_finished.emit(fkey)


## The player's jump button. [b]On a ladder it is the release[/b] (open-questions 38);
## anywhere else it is a mock-height hop the way the actor faces, landing where
## [method plan_jump] says, or a bump when it says nowhere. On a ladder: The actor lets go and falls the whole way,
## [member MapContext.max_fall_cells] notwithstanding - the limit is there so a player
## does not walk off a lethal ledge by accident, and letting go of a ladder is the
## opposite of an accident. [param _strength] is unused - a grid release has only one
## speed - and kept only so this matches [method MotionController.jump]'s own signature.
## The graph-authored [code]jump[/code] command wants [method jump_to] instead, an aimed
## toss at a cell rather than a button press with no target.
func jump(_strength: float = -1.0) -> String:
	var ctx := context()
	if ctx != null and _actor != null and not is_busy() \
			and Terrain.has_ladder(ctx, _actor.cell()):
		var drop := Terrain.drop_from_ladder(ctx, _actor.cell())
		if drop > 0:
			_falling = drop
			_fall_begun = false
			var key := _next_key("fall")
			_fall_key = key
			# Announced like any other fall, but never delayed. fall_delay is the hang
			# an actor does after walking off something by accident; letting go of a
			# ladder is the one fall that was asked for, and it drops at once. For a
			# viewless actor this settles synchronously and may already have resolved
			# and cleared _fall_key before this returns - key is read from the local,
			# not the field, so the caller gets it either way.
			_begin_fall(ctx, false)
			return key
		return ""

	# Otherwise a mock-height jump the way the actor faces - see [method plan_jump].
	if _actor == null or is_busy():
		return ""
	var landing: Variant = plan_jump(_actor.facing())
	if landing == null:
		_actor.report_blocked(_actor.cell() + _actor.facing())
		return ""
	return jump_to(landing, jump_arc)


## Jumps in a straight line to [param cell], however many cells away, landing exactly on
## it - unlike an ordinary [method step]/[method move_to], passability is never consulted
## (a jump's whole point is clearing whatever lies between) and the body commits to the
## destination the instant this is called, the same "authoritative the moment it commits"
## contract every other grid move already keeps (see this class's own doc). [param height]
## shapes the sprite's own catch-up into an arc instead of the straight line-back-to-rest
## an ordinary step eases through - characterisation, like [member fall_delay], not real
## physics: [FreeMotion]'s own [method FreeMotion.jump_to] is the one that actually
## simulates gravity.
func jump_to(cell: Vector3i, height: float) -> String:
	if _actor == null or is_busy():
		return ""
	var ctx := context()
	if ctx == null or cell == _actor.cell():
		return ""

	var from_cell := _actor.cell()
	var from_world := adapter().world_position()
	ctx.occupancy.place_many(_actor.actor_id, _actor.footprint_cells_at(cell))
	var to_world := ctx.cell_centre(cell)
	adapter().set_world_position(to_world)
	var dir := Space.flatten(to_world - from_world)
	if dir.length_squared() > 0.0001:
		face(Space.quantise(dir, direction_count))

	_jump_back = from_world - to_world
	_jump_height = maxf(0.0, height)
	_jump_cells = Vector3(cell - from_cell).length()
	_jump_left = 1.0
	_jump_key = _next_key("jump")
	_jumping = true
	set_process(true)
	# Pushed back now, in the frame the body snaps - as _commit_step does for a step.
	# Left to the next _process_jump, the sprite draws one frame at the landing first.
	var view := _actor.view()
	if view != null:
		view.set_step_offset(_jump_back)

	# Published at commit like a step, so the jumper's own event re-registers at the
	# landing cell and touch triggers there fire.
	EventBus.actor_stepped.emit(_actor.actor_id, from_cell, cell)
	if _actor.is_player():
		EventBus.player_stepped.emit(from_cell, cell)
	_actor.step_committed.emit(from_cell, cell)
	return _jump_key


# -- Save/restore (segment 5b, question 39: mid-command resume) ---------------
#
# The body needs nothing captured - it is already sitting exactly on _step_to, and
# Occupancy already agrees, because "the body snaps, it is authoritative from here on"
# (the class doc) is true from the instant of commit, not just at settle. What a
# restore actually needs is the sprite's own remainder, the queue behind it, and the
# fall counters - everything else here is either derived (recomputed fresh in
# from_save, never trusted from a frozen number a repainted ramp or a retuned
# cell_size would make stale) or per-frame (_step_intent, _run_scale - PlayerController
# rewrites both every frame, and restoring _step_intent would take a phantom step the instant
# _process next ran).

## What [method from_save] needs to pick the step in flight, the queue behind it and
## any fall back up exactly where they were.
func to_save() -> Dictionary:
	var queue: Array = []
	for c in _queue:
		queue.append([c.x, c.y, c.z])
	return {
		"moving": _moving,
		"step_from": [_step_from.x, _step_from.y, _step_from.z],
		"step_to": [_step_to.x, _step_to.y, _step_to.z],
		"step_left": _step_left,
		"queue": queue,
		# Keys name an in-flight await, and nothing survives a load still awaiting the
		# one that was current before - only whether one was outstanding is captured;
		# method from_save mints the fresh replacement.
		"route_pending": _route_key != "",
		"step_pending": _step_key != "",
		"fall_pending": _fall_key != "",
		"falling": _falling,
		"fall_wait": _fall_wait,
		"fall_begun": _fall_begun,
	}


## The inverse of [method to_save]. Returns the fresh keys minted for whichever of a
## route/step/fall was outstanding at capture ("" for one that was not) - the caller
## (an [EventCommandExec]'s own [method EventCommandExec.restore]) re-arms itself
## against whichever key matches what it was originally awaiting, exactly as if this
## controller had just minted it for a brand new call.
##
## Deliberately re-uses the ordinary step/fall machinery rather than re-implementing
## completion: once the fields below are back in place, [method _process],
## [method _settle] and [method _advance] carry on precisely as they would have if
## nothing had ever paused - a multi-cell [member _queue] behind the restored step
## commits each remaining cell for real, with its own [signal EventBus.actor_stepped]
## and [Occupancy] update, because those steps genuinely have not happened yet.
func from_save(state: Dictionary) -> Dictionary:
	var ctx := context()

	_queue.clear()
	for c: Variant in state.get("queue", []) as Array:
		_queue.append(_cell_of(c))

	var route_key := ""
	if bool(state.get("route_pending", false)):
		route_key = _next_key("move")
		_route_key = route_key

	var step_key := ""
	if bool(state.get("step_pending", false)):
		step_key = _next_key("step")
		_step_key = step_key
		_last_step_key = step_key

	var fall_key := ""
	if bool(state.get("fall_pending", false)):
		fall_key = _next_key("fall")
		_fall_key = fall_key

	_falling = int(state.get("falling", 0))
	_fall_wait = float(state.get("fall_wait", 0.0))
	_fall_begun = bool(state.get("fall_begun", false))

	if bool(state.get("moving", false)) and ctx != null:
		_step_from = _cell_of(state.get("step_from", [0, 0, 0]))
		_step_to = _cell_of(state.get("step_to", [0, 0, 0]))
		_step_left = float(state.get("step_left", 0.0))
		_step_back = _surface_of(ctx, _step_from) - _surface_of(ctx, _step_to)
		_rest = Vector3(0.0, Terrain.surface_offset(ctx, _step_to), 0.0)
		_step_over_terrain = not (_actor != null and _actor.through_terrain) \
			and Terrain.governs(ctx) \
			and (Terrain.kind_at(ctx, _step_from) == Terrain.Kind.RAMP
				or Terrain.kind_at(ctx, _step_to) == Terrain.Kind.RAMP)
		_moving = true
		var view := _actor.view() if _actor != null else null
		if view != null:
			var offset := _rest + _step_back * _step_left
			offset.y += _ground_clearance()
			view.set_step_offset(offset)
		set_process(true)
	elif _falling > 0 or _fall_wait > 0.0:
		set_process(true)
	elif not _queue.is_empty():
		# Vanishingly unlikely to be captured (move_to calls _advance() synchronously,
		# so "queued but not yet stepping" exists for less than a function call) but
		# cheap to make correct rather than assumed away.
		_advance()

	return {"route_key": route_key, "step_key": step_key, "fall_key": fall_key}


## A saved cell - a 3-element array, the same shape [RouteBrain]/[EventCommand] already
## read a cell out of JSON with - back to a [Vector3i].
func _cell_of(raw: Variant) -> Vector3i:
	if raw is Array and (raw as Array).size() >= 3:
		var a := raw as Array
		return Vector3i(int(a[0]), int(a[1]), int(a[2]))
	return Vector3i.ZERO


# -- Internals ----------------------------------------------------------------

## The single moment a step happens.
func _commit_step(ctx: MapContext, from: Vector3i, to: Vector3i) -> void:
	# 1. Occupancy, transactionally - even though this is two changes and could have
	#    been two writes. Push needs the multi-cell form, and if the ordinary step did
	#    not already use it, push would be a rewrite.
	# Every grid actor commits, through or not - the table records presence, and a
	# phasing actor's claim is simply never refused. Gating the call on the flag would
	# lose the through actor from the cell it is standing on.
	#
	# commit_step_footprint over the whole footprint shifted by to-from, not
	# commit_step(from, to) alone - identical to the old call for the default 1x1x1
	# footprint (footprint_cells() is just [from]), and what claims every cell a
	# bigger one covers.
	var to_cells := _shift_cells(_actor.footprint_cells(), to - from)
	if not ctx.occupancy.commit_step_footprint(_actor.actor_id, to_cells):
		# A fall whose landing cell is taken stops in the air above it rather than
		# continuing into someone. Clearing the remaining depth is what makes that a
		# stop and not a hang: a pending fall counts as busy (see is_busy), and nothing
		# would ever pay it out from here, so a round joining on this actor would never
		# close. The actor is left standing on air, which is visible and recoverable -
		# an unclosable round is neither.
		_falling = 0
		_actor.report_blocked(to)
		return

	# 2. The body snaps. It is authoritative from here on.
	var adapt := adapter()
	if adapt != null:
		adapt.set_world_position(ctx.cell_centre(to))

	_moving = true
	_step_key = _next_key("step")
	_last_step_key = _step_key

	# 3. actor_stepped, at commit rather than at settle, so monsters move *with* the
	#    player rather than a beat behind - for whichever listener chooses to act on it.
	#    Unconditional: no per-actor flag, no mode-stack check. Anything that must not
	#    react during a cutscene (a future StepResponder) asks ModeStack itself; the bus
	#    does not decide that on every listener's behalf.
	EventBus.actor_stepped.emit(_actor.actor_id, from, to)
	if _actor.is_player():
		EventBus.player_stepped.emit(from, to)
	_actor.step_committed.emit(from, to)

	# 4. Zones, asked of the physics server now that the body is where it is going.
	#    Synchronous on purpose: an overlap signal would arrive next physics frame,
	#    which is after this step has already been given its speed. A SpeedModifier
	#    registering here is registered before the first frame of the step is advanced,
	#    so the step that enters the mud is itself slow.
	_actor.update_areas(AreaZone.zones_under(_actor, to))

	# 5. The visual is pushed back and walks to its resting offset under _process. This
	#    is the only thing that takes time, and its key is what wait_settle joins.
	#    Started last so that a viewless actor - a headless test, or a settled teleport -
	#    cannot settle the step before actor_stepped above has been published.
	_rest = Vector3(0.0, Terrain.surface_offset(ctx, to), 0.0)

	var view := _actor.view()
	if view == null:
		_settle()
		return

	_step_from = from
	_step_to = to
	# Between the two *surfaces*, not the two cell centres. They are the same thing
	# everywhere except a ramp, whose cell is its lower end - so on a ramp this is what
	# makes the sprite travel up the slope instead of along the floor under it and then
	# pop.
	_step_back = _surface_of(ctx, from) - _surface_of(ctx, to)
	_step_over_terrain = not _actor.through_terrain and Terrain.governs(ctx) \
		and (Terrain.kind_at(ctx, from) == Terrain.Kind.RAMP
			or Terrain.kind_at(ctx, to) == Terrain.Kind.RAMP)
	_step_left = 1.0
	view.set_step_offset(_rest + _step_back)
	set_process(true)


## Where the sprite stands on [param cell], in world units - the cell centre plus
## whatever the terrain there lifts it by. One expression for flat ground and ramps,
## because on flat ground the lift is zero.
func _surface_of(ctx: MapContext, cell: Vector3i) -> Vector3:
	return ctx.cell_centre(cell) + Vector3(0.0, Terrain.surface_offset(ctx, cell), 0.0)


## How far a step in [param dir] from [param from] would actually rise (positive) or drop
## (negative), in world units - [method Terrain.surface_offset] included, so a stairs
## tile's height fraction counts the same as a ramp's. Zero on flat ground, through a
## ladder, off a ledge, or when nothing governs height at all.
##
## A query, not a commit: safe to call ahead of [method _commit_step] for [method
## step_duration]'s prediction, which is the only reason this exists separately from just
## reading [member _step_back] - the step in flight already has its real rise sitting
## right there.
func _slope_rise(ctx: MapContext, from: Vector3i, dir: Vector3i) -> float:
	if ctx == null or _actor == null or _actor.through_terrain or not Terrain.governs(ctx):
		return 0.0
	var plan := Terrain.resolve_step(ctx, from, dir, ctx.max_fall_cells)
	if not plan.get("ok", false):
		return 0.0
	return _surface_of(ctx, plan["cell"]).y - _surface_of(ctx, from).y


## The rate multiplier for a step whose surface rises (or drops) by [param rise] world
## units in [param dir] - [member slope_up_speed_scale] or [member slope_down_speed_scale]
## depending on the sign, 1.0 untouched on the level. The camera-alignment extra (see
## [member slope_camera_align_scale]) only ever sharpens the climb, not the descent.
func _slope_scale(rise: float, dir: Vector3) -> float:
	if rise == 0.0:
		return 1.0
	if rise < 0.0:
		return slope_down_speed_scale
	var scale := slope_up_speed_scale
	var axis := Space.depth_axis(_view_basis)
	if axis.length() > 0.01 and dir.length_squared() > 0.0:
		var align := absf(dir.normalized().dot(axis.normalized()))
		scale *= lerpf(1.0, slope_camera_align_scale, align)
	return scale


## How far above [member _step_back]'s straight line the sprite has to stand right now
## to clear the real ground mesh at its current horizontal position - zero unless
## [member _step_over_terrain] says this step touches a ramp or stairs cell.
##
## [b]Why a raycast at all[/b], when [Terrain] already resolved the step: [method
## Terrain.surface_offset] gives every [constant Terrain.Kind.RAMP] cell one number for
## its whole tile - the height at its centre - because that is all the cell data can
## express. A smooth ramp's surface is that same straight line everywhere, so the two
## agree throughout the tile; a [code]stairs[/code] item modelled as blocky treads is not
## a straight line at all, and only touches it once, so the naive path can duck under a
## riser between the two ends even though it lands exactly right at both of them. Sampling
## the real collision mesh - now an exact trimesh, see [code]tools/make_height_items.gd[/code] -
## at wherever the sprite actually is this frame is the only way to catch that a cell
## number cannot.
func _ground_clearance() -> float:
	if not _step_over_terrain:
		return 0.0

	var ctx := context()
	var adapt := adapter()
	if ctx == null or adapt == null:
		return 0.0

	var t := 1.0 - _step_left
	var xz := ctx.cell_centre(_step_from).lerp(ctx.cell_centre(_step_to), t)
	var naive := _surface_of(ctx, _step_from).lerp(_surface_of(ctx, _step_to), t).y
	# naive, not the plain cell-centre height, is the probe's own Y - so a ray that finds
	# nothing returns this same value unchanged (see ground_height_near) and the
	# subtraction below reads as the explicit no-op it is meant to be, rather than
	# whatever the cell-centre and the idealised surface happen to differ by.
	var here := Vector3(xz.x, naive, xz.z)

	# One cell of headroom either way is generous against anything this project builds a
	# ramp or stairs out of; a real mesh taller than that is a wall, not ground, and
	# would have refused the step long before this ever asked.
	#
	# Signed, not clamped to a lift: a smooth ramp approached from flat ground is a flat
	# run and then a rise, and the straight line between the two idealised endpoints sits
	# *above* the true surface for the flat half of that - the naive path floats before
	# the real slope catches up to it. Only a stairs riser sticking up into the line needs
	# lifting; the ramp's flat approach needs pulling back down to the true floor.
	var actual := adapt.ground_height_near(here, ctx.cell_size.y)
	return actual - naive


## Announces a fall and starts it, after [member fall_delay] if this actor has one.
##
## Called once per fall rather than once per cell: the announcement and the hang belong
## to the fall, and repeating them every cell would turn a long drop into a stutter.
##
## [param delayed] false skips [member fall_delay] and drops immediately. That is what
## letting go of a ladder does - the hang is for an actor that walked off something
## without meaning to, and a release is the one fall nobody is surprised by.
func _begin_fall(ctx: MapContext, delayed: bool = true) -> void:
	_fall_begun = true
	_actor.report_falling(_actor.cell() - Vector3i(0, _falling, 0))

	if delayed and fall_delay > 0.0:
		_fall_wait = fall_delay
		set_process(true)
		return

	_fall_one(ctx)


## One cell of a fall, as an ordinary step straight down. Ordinary on purpose: it goes
## through [method _commit_step] like every other step, so it commits occupancy, moves
## the body, publishes the same signals and takes the same time to look at. "Falling is
## repeated one-cell steps" (open-questions 37) is meant literally.
func _fall_one(ctx: MapContext) -> void:
	_falling -= 1
	var at := _actor.cell()
	_commit_step(ctx, at, at - Vector3i(0, 1, 0))


## The step in flight, advanced by distance rather than by elapsed time.
##
## [b]Why distance.[/b] The remaining fraction of a cell is the state; the speed is read
## fresh every frame and only decides how much of it is spent this frame. A duration fixed
## at commit - which is what a [Tween] is - cannot express an actor that slows down
## halfway across a tile, so an actor stepping into mud would have finished that step at
## its old speed and only slowed on the next one. This is also why [ActorView] no longer
## owns the interpolation.
func _process(delta: float) -> void:
	# Checked before anything else, so a paused game pauses the hang before a fall as
	# well as the step in flight.
	if ModeStack.pauses_physics():
		return

	# The hang. Counted here rather than with a Timer for the same reason the step is:
	# one clock, which pauses and cancels with everything else this controller owns.
	if _fall_wait > 0.0:
		_fall_wait -= delta
		if _fall_wait > 0.0:
			return
		_fall_wait = 0.0
		var falling_ctx := context()
		if falling_ctx == null:
			_falling = 0
			set_process(false)
			return
		_fall_one(falling_ctx)
		return

	if _jumping:
		_process_jump(delta)
		return

	if not _moving:
		set_process(false)
		return

	# Flattened, because a step crosses exactly one cell horizontally whatever it does
	# vertically. Without this a climb reads as sqrt(2) cells and takes half again as
	# long as the flat step beside it, and a fall - which is horizontally zero - would
	# divide by zero in the compensation below.
	var d := Space.flatten(Vector3(_step_to - _step_from))
	var rate := maxf(0.0, speed) * _step_rate_scale() * speed_scale(d) \
		* _slope_scale(-_step_back.y, d)
	if d.length_squared() > 0.0:
		# The same depth compensation the nominal duration uses, re-read each frame
		# because the camera's yaw stop can change mid-step.
		rate *= compensate(d).length() / d.length()
	if rate <= 0.0:
		# A scale of zero is an actor held in place mid-cell. Deliberate, and it stops
		# here rather than being clamped to a crawl, because a zone that means "you
		# cannot move" should mean it.
		return

	_step_left -= rate * delta
	var view := _actor.view() if _actor != null else null

	if _step_left <= 0.0:
		_step_left = 0.0
		if view != null:
			# The stance nudge only ever applies here, at rest - not blended through the
			# tween above it, which stays purely geometric so the clearance check it feeds
			# is comparing against real ground and nothing else.
			var settle_ctx := context()
			var stance := Terrain.stance_offset(settle_ctx, _step_to) if settle_ctx != null \
				else Vector3.ZERO
			view.set_step_offset(_rest + stance)
		_settle()
		return

	if view != null:
		var offset := _rest + _step_back * _step_left
		offset.y += _ground_clearance()
		view.set_step_offset(offset)


## Advances a jump in flight - see [method jump_to]. Paced by [member speed] the same
## way an ordinary step is (flattened, depth-compensated), but against the jump's own
## straight-line distance in cells instead of one cell, since a jump may cross several.
func _process_jump(delta: float) -> void:
	var flat := Space.flatten(_jump_back)
	var rate := maxf(0.0, speed) * speed_scale(flat)
	if flat.length_squared() > 0.0:
		rate *= compensate(flat).length() / flat.length()
	if rate <= 0.0:
		return

	var total := maxf(0.0001, _jump_cells)
	_jump_left -= (rate * delta) / total
	var view := _actor.view() if _actor != null else null

	if _jump_left <= 0.0:
		_jump_left = 0.0
		_jumping = false
		if view != null:
			view.cancel_step_offset()
			var ctx := context()
			if ctx != null and _actor != null:
				var cell := _actor.cell()
				_rest = Vector3(0.0, Terrain.surface_offset(ctx, cell), 0.0)
				view.set_step_offset(_rest + Terrain.stance_offset(ctx, cell))
		set_process(false)
		if _actor != null:
			_actor.update_areas(AreaZone.zones_under(_actor, _actor.cell()))
		var key := _jump_key
		_jump_key = ""
		if key != "":
			EventBus.command_finished.emit(key)
		return

	if view != null:
		var offset := _jump_back * _jump_left
		# A parabola in [param _jump_left] - zero at both ends (0 and 1), peaking at
		# [member _jump_height] halfway - laid on top of the straight-line ease-back so
		# a multi-cell jump still visually clears whatever lies between start and landing.
		offset.y += 4.0 * _jump_height * (1.0 - _jump_left) * _jump_left
		view.set_step_offset(offset)


func _settle() -> void:
	_moving = false
	set_process(false)

	# The sprite is where the body is, so the zones the body left a step ago are now
	# also visually left. This is the moment "completely exited" means.
	if _actor != null:
		_actor.settle_areas()

	if _step_key != "":
		var key := _step_key
		_step_key = ""
		EventBus.command_finished.emit(key)
	# actor_settled after command_finished resolves: wait_settle joins the step key
	# above, and a listener reacting to the signal should see that join already able
	# to have happened rather than racing it.
	if _actor != null:
		_actor.report_settled(_actor.cell())

	# The next cell of a fall, before anything else may act. A fall is a chain of
	# ordinary one-cell steps (open-questions 37), so each drop publishes its own
	# actor_stepped and actor_settled and a monster watching the player fall sees every
	# cell of it - but nothing else gets a turn until the actor is on the ground, which
	# is what is_busy() reporting a fall as busy is for.
	#
	# The depth was fixed before the step off the ledge committed, so this only counts
	# down: it cannot discover a deeper hole partway and strand the actor mid-air.
	if _falling > 0 and _actor != null:
		var ctx := context()
		if ctx != null:
			if _fall_begun:
				_fall_one(ctx)
			else:
				_begin_fall(ctx)
			return
		_falling = 0

	# The fall is over - resolved here rather than where it started, because a fall is
	# paid out one settle at a time and this is the settle that did not find another
	# cell to drop. A jump-started fall is the only kind with a key to resolve.
	if _fall_key != "":
		var fkey := _fall_key
		_fall_key = ""
		EventBus.command_finished.emit(fkey)

	# A route in progress owns the actor, so it wins over whatever is holding a
	# direction - otherwise player input would steer an actor mid-cutscene.
	_advance()

	# Consumed rather than left standing, which also bounds this: a zero-duration view
	# settles synchronously, so an intent that survived being taken would recurse until
	# the actor hit a wall. The driver re-asserts it next frame if the key is still down.
	if not _moving and _step_intent != Vector3i.ZERO:
		var again := _step_intent
		_step_intent = Vector3i.ZERO
		if _intent_pace.x >= 0.0:
			speed = _intent_pace.x
			set_run_scale(_intent_pace.y)
		_intent_pace = Vector2(-1.0, -1.0)
		step(again)


func _advance() -> void:
	if _queue.is_empty():
		if _route_key != "":
			var key := _route_key
			_route_key = ""
			EventBus.command_finished.emit(key)
		return

	var next := _queue.pop_front() as Vector3i
	if not step(next):
		# Blocked mid-route. Stop rather than retry - on_blocked policy belongs to the
		# route that issued this, not here.
		_queue.clear()
		if _route_key != "":
			var key := _route_key
			_route_key = ""
			EventBus.command_finished.emit(key)


## Single steps from the actor's cell toward [param target]: the larger axis first,
## so the path reads as a walk rather than a stair - or, for an 8-way actor, diagonals
## until one axis is done, then straight.
func _line_to(target: Vector3i) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	var at := _actor.cell()
	var guard := 0
	while at != target and guard < 512:
		guard += 1
		var delta := target - at
		var d: Vector3i
		# An 8-way actor cuts the corner while both axes still have distance to cover -
		# a move command up-right is a diagonal, not right-then-up.
		if direction_count == 8 and delta.x != 0 and delta.z != 0:
			d = Vector3i(signi(delta.x), 0, signi(delta.z))
		elif absi(delta.x) >= absi(delta.z) and delta.x != 0:
			d = Vector3i(signi(delta.x), 0, 0)
		elif delta.z != 0:
			d = Vector3i(0, 0, signi(delta.z))
		else:
			break
		out.append(d)
		at += d
	return out


## Drop the step in flight and put the sprite on the body. The zones are re-asked rather
## than carried over: a teleport can land anywhere, so the membership a half-finished step
## was building is not evidence of anything.
func _cancel_visual() -> void:
	set_process(false)
	_step_left = 0.0
	var view := _actor.view() if _actor != null else null
	if view != null:
		# Cleared and then re-seated, rather than simply cleared. On a ramp the resting
		# offset is not zero, so a teleport onto one that left the offset at zero would
		# drop the sprite through the slope it is standing on.
		view.cancel_step_offset()
		var ctx := context()
		if ctx != null and _actor != null:
			var cell := _actor.cell()
			_rest = Vector3(0.0, Terrain.surface_offset(ctx, cell), 0.0)
			var stance := Terrain.stance_offset(ctx, cell)
			if _rest != Vector3.ZERO or stance != Vector3.ZERO:
				view.set_step_offset(_rest + stance)
	if _actor != null:
		_actor.update_areas(AreaZone.zones_under(_actor, _actor.cell()))
		_actor.settle_areas()
