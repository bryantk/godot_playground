class_name InputModifier extends AreaComponent

## Rewrites the player's input while they stand in an [AreaZone] - a side-on staircase,
## where pressing right has to carry the actor up (or down) the steps as well as along,
## and the sprite has to keep facing the way it walks rather than turning to the
## diagonal.
##
## [b]Pulled, not pushed.[/b] [PlayerController] asks the zones its actor is in for
## [method modify] after it has read the keyboard, so the rewrite reaches both the
## step it takes now and the standing intent [GridMotion] takes at the next cell
## boundary, and an [InputReplay] replay re-runs it from the recorded raw input.
##
## A grid actor needs [member GridMotion.direction_count] at 8, or the diagonal step is
## snapped back to a cardinal. Author the zone's shape along the diagonal band of the
## stairs: the rewrite stops on the step that leaves it.
##
## [b]Facing.[/b] A diagonal step would turn a 4-way sprite to face north or south, so
## the actor's facing is locked from the step in until it is wholly out, and set here
## to the horizontal half of the input. Whatever [member Actor.facing_locked] was before
## is put back on exit.

enum Ascends {
	RIGHT,  ## A "/" staircase: east climbs, west descends.
	LEFT,   ## A "\" staircase: west climbs, east descends.
}

@export var ascends: Ascends = Ascends.RIGHT


## Actor -> its [member Actor.facing_locked] before it came in.
var _saved_lock: Dictionary[Actor, bool] = {}


## [member AreaComponent.applies_on] defaults to DESTINATION here: walking off the side of
## a flight is a level step, judged on the step about to be taken.
func _init() -> void:
	applies_on = On.DESTINATION


## Rewrite [param intent] in place for [param actor].
##
## Only input with a horizontal part is touched; straight up or down is left alone, so
## the zone's shape and the map's own passability decide whether that is allowed.
##
## A grid step keeps its diagonal only if the map allows it and it is in scope per
## [member applies_on]; otherwise it stays level - the top or bottom of the flight, a
## wall over the stairs, or a step off the side. Free motion has no destination cell to
## judge, so it is rewritten while the actor is in the zone and its slide handles
## whatever blocks the diagonal.
func modify(actor: Actor, intent: InputIntent) -> void:
	if not applies_to(actor) or _zone == null:
		return

	var x := signi(intent.step.x)
	if x == 0:
		x = signi(intent.turn.x)
	if x == 0:
		x = int(signf(intent.move.x))
	if x == 0:
		return

	# The actor's committed cell; mid-step that is already where the step lands, which
	# is where the next one starts.
	var inside := _zone.step_enters(actor)
	var climbed := false

	# North is -z, which is screen up in 2D. Climbing a "/" going east is +x, -z.
	var rise := -1 if ascends == Ascends.RIGHT else 1
	if intent.step.x != 0:
		var diagonal := Vector3i(intent.step.x, intent.step.y, rise * intent.step.x)
		if _diagonal_ok(actor, inside, diagonal):
			intent.step = diagonal
			climbed = true
		else:
			intent.step.z = 0
	if inside and not is_zero_approx(intent.move.x):
		intent.move.z = rise * intent.move.x

	if not (inside or climbed):
		return
	if intent.turn.x != 0:
		intent.turn = Vector3i(x, 0, 0)
	# Through the lock _on_entered holds, and back to whatever it was.
	var was := actor.facing_locked
	actor.facing_locked = false
	actor.set_facing(Vector3i(x, 0, 0))
	actor.facing_locked = was


func _diagonal_ok(actor: Actor, inside: bool, diagonal: Vector3i) -> bool:
	var grid := actor.motion() as GridMotion
	if grid == null:
		return inside
	var to: Variant = grid.plan_step(actor.cell(), diagonal)
	if to == null:
		return false
	return planned_step_in_scope(actor, actor.cell(), to)


func _on_entered(actor: Actor) -> void:
	if not _saved_lock.has(actor):
		_saved_lock[actor] = actor.facing_locked
	actor.facing_locked = true


## Connected unfiltered by the base, so it only undoes what [method _on_entered] did.
func _on_exited(actor: Actor) -> void:
	if _saved_lock.has(actor):
		actor.facing_locked = _saved_lock[actor]
		_saved_lock.erase(actor)
