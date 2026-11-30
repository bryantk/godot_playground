class_name AreaComponent extends Node

## Something an [AreaZone] does to the actors crossing it. A child of the zone, one per
## behaviour, so that a tile which slows you down, plays a sound and fires an event is
## three components on one shape rather than one script that does three things.
##
## The zone reports crossings and decides nothing; this decides. In particular
## [b]the direction rules and the speed number live here, not on the zone[/b] - they are
## what one component means by a crossing, and another component on the same shape has no
## use for them.
##
## Subclasses override the four handlers they care about. The base connects all four and
## applies [member affects] first, so no subclass repeats the filter.

## Which actors this component acts on. Every actor gets the zone's signals regardless;
## this is only about who is affected by what the component does, which is why it is here
## and not on [AreaZone].
enum Affects {
	ALL,     ## Every actor that crosses.
	PLAYER,  ## The player only - a [PlayerController], or failing that the id "player".
	TARGET,  ## The one actor or event named by [member target_id].
}

@export var affects: Affects = Affects.ALL

## The actor id or event id [constant Affects.TARGET] means. Ignored otherwise.
@export var target_id: StringName = &""

## Which step a component applies to, relative to the zone. Shared so every component
## that cares about the direction of a crossing means the same thing by it.
enum On {
	BOTH,         ## The step in, the steps within, and the step out.
	DESTINATION,  ## Only steps that end inside the zone.
	ORIGIN,       ## Only steps that begin inside the zone.
}

## Which steps this component acts on. "Inside" is the footprint: a step lands in the zone
## if any cell of the actor's footprint does, and begins in it if any cell did - so a big
## actor half on the zone that steps wholly off it is not landing in it.
@export var applies_on: On = On.BOTH

var _zone: AreaZone = null


func _ready() -> void:
	_zone = _resolve_zone()
	if _zone == null:
		push_warning("AreaComponent('%s'): no AreaZone on or beside its parent." % name)
		return

	_zone.actor_entered.connect(func (a: Actor) -> void: _dispatch(a, _on_entered))
	_zone.actor_arrived.connect(func (a: Actor) -> void: _dispatch(a, _on_arrived))
	_zone.actor_leaving.connect(func (a: Actor) -> void: _dispatch(a, _on_leaving))
	# Unfiltered, deliberately - see _on_exited.
	_zone.actor_exited.connect(_on_exited)


func zone() -> AreaZone:
	return _zone


## The zone this component belongs to: its parent, or a sibling under the same area.
##
## Both layouts are accepted because both are what someone actually builds. Nesting the
## component under the zone says "this belongs to that" and is the arrangement to prefer;
## dropping the zone and the component side by side under the [Area2D] is what dragging
## two nodes onto a shape in the editor produces, and it is not worth a silent no-op.
func _resolve_zone() -> AreaZone:
	var parent := get_parent()
	if parent is AreaZone:
		return parent as AreaZone
	if parent == null:
		return null
	for sibling in parent.get_children():
		if sibling is AreaZone:
			return sibling as AreaZone
	return null


## Is this component switched on? Follows the zone's own collider: active while any
## [CollisionShape2D]/[CollisionPolygon2D] (or 3D) under the area is enabled, so turning
## the shape off - in the editor or from an event - switches off everything on it.
func is_active() -> bool:
	var area := _zone.area() if _zone != null else null
	if area == null:
		return false
	for child in area.get_children():
		if (child is CollisionShape2D or child is CollisionPolygon2D
				or child is CollisionShape3D or child is CollisionPolygon3D) \
				and not child.disabled:
			return true
	return false


## Does this component act on [param actor]? Never while [method is_active] is false.
func applies_to(actor: Actor) -> bool:
	if actor == null or not is_active():
		return false
	match affects:
		Affects.PLAYER:
			return actor.is_player()
		Affects.TARGET:
			return actor.actor_id == target_id
		_:
			return true


## Is the step [param actor] is part-way through in scope, per [member applies_on]? Asked
## of the zone, which already knows whether that step came in or is going out. Only
## meaningful for an actor the zone holds.
func step_in_scope(actor: Actor) -> bool:
	match applies_on:
		On.DESTINATION:
			return _zone.step_enters(actor)
		On.ORIGIN:
			return _zone.step_leaves(actor)
		_:
			return true


## [method step_in_scope] for a step not taken yet, anchor [param from] to anchor
## [param to].
func planned_step_in_scope(actor: Actor, from: Vector3i, to: Vector3i) -> bool:
	match applies_on:
		On.DESTINATION:
			return _zone.covers(actor, to)
		On.ORIGIN:
			return _zone.covers(actor, from)
		_:
			return _zone.covers(actor, from) or _zone.covers(actor, to)


## Does this component's zone shape cover [param cell]'s centre on [param ctx]'s map? A point
## query against its own area only, so it needs no actor and works in either space.
func covers_cell(ctx: MapContext, cell: Vector3i) -> bool:
	var area := _zone.area() if _zone != null else null
	if area == null or not area.is_inside_tree():
		return false

	var point := ctx.cell_centre(cell)
	var hits: Array[Dictionary] = []
	if area is Area2D:
		var params := PhysicsPointQueryParameters2D.new()
		params.position = Space.as_v2(point)
		params.collide_with_areas = true
		params.collide_with_bodies = false
		params.collision_mask = AreaZone.LAYER
		hits = (area as Area2D).get_world_2d().direct_space_state.intersect_point(params, 32)
	else:
		var params := PhysicsPointQueryParameters3D.new()
		params.position = point
		params.collide_with_areas = true
		params.collide_with_bodies = false
		params.collision_mask = AreaZone.LAYER
		hits = (area as Area3D).get_world_3d().direct_space_state.intersect_point(params, 32)

	for hit in hits:
		if hit.get("collider") == area:
			return true
	return false


func _dispatch(actor: Actor, handler: Callable) -> void:
	if applies_to(actor):
		handler.call(actor)


# -- To implement -------------------------------------------------------------

func _on_entered(_actor: Actor) -> void:
	pass


func _on_arrived(_actor: Actor) -> void:
	pass


func _on_leaving(_actor: Actor) -> void:
	pass


func _on_exited(_actor: Actor) -> void:
	pass
