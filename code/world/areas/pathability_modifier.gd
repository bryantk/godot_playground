class_name PathabilityModifier extends AreaComponent

## Overrides the pathing tiles under an [AreaZone]'s shape: while active, every
## cell the shape covers reads its four sides from here instead of from the painted
## pathing layer - a drawbridge that lowers, a door that opens, a ledge closed off by a
## cutscene, without repainting tiles.
##
## [b]Same meaning as a painted tile.[/b] A checked side may be crossed, and
## [method Passability.allows_step]'s both-cells-agree rule still applies: stepping from an
## open region cell onto a painted wall is still blocked by the wall's own mask. All four
## checked (the default) is open ground; none checked is a solid wall.
##
## [b]Map-wide, not per actor.[/b] Pathing is a fact about a cell, so [member affects] and
## [member applies_on] are ignored here - every grid actor reads the same override. Actors
## with [member Actor.through_terrain] ignore it, as they ignore the paint.
##
## Several active regions on one cell combine by AND: each one's closed sides stay
## closed. 2D pathing-tile maps only; a 3D [GridMap] wall layer is not overridden.

const GROUP := &"pathability_modifier"

## Active while the zone's collision shape is enabled ([method AreaComponent.is_active]):
## disable the shape and the cells read their painted tiles again.

@export_group("Directions")
@export var north: bool = true
@export var east: bool = true
@export var south: bool = true
@export var west: bool = true
@export_group("")


func _ready() -> void:
	super()
	add_to_group(GROUP)


## The pathing mask this region gives [param cell], as [constant Passability.NORTH] etc.
## combined.
func mask() -> int:
	var m := 0
	if north:
		m |= Passability.NORTH
	if east:
		m |= Passability.EAST
	if south:
		m |= Passability.SOUTH
	if west:
		m |= Passability.WEST
	return m


## Does this region's shape cover [param cell]'s centre on [param ctx]'s map? A point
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


## The combined mask of every active region covering [param cell], or -1 when none does
## and the painted tile should answer. Free on a map with no regions: an empty group is
## checked before any physics query.
static func mask_at(ctx: MapContext, cell: Vector3i) -> int:
	if ctx == null or not ctx.is_inside_tree():
		return -1
	var result := -1
	for node in ctx.get_tree().get_nodes_in_group(GROUP):
		var region := node as PathabilityModifier
		if region == null or not region.is_active() or not region.covers_cell(ctx, cell):
			continue
		result = region.mask() if result < 0 else result & region.mask()
	return result
