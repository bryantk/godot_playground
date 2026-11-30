class_name HeightRegion extends AreaComponent

## Mock height for a 2D map: every cell an active zone's shape covers stands at
## [member height]. Walking ignores it - cliff edges stay painted in the pathing layer -
## and [method GridMotion.plan_jump] is what reads it: a jump lands on the nearest cell at
## the jumper's own height and passes over anything at that height or lower.
##
## [b]A region, so it moves with what it sits under.[/b] Put one under a pushable
## pillar's body and the pillar's top carries its height wherever it is shoved - from
## the next physics frame, since [method AreaComponent.covers_cell] is a physics query
## and the server only sees a moved area after it steps.
##
## Separate from [PathabilityModifier] on purpose: that one replaces the paint under its
## shape, and a plateau's height has to cover the whole plateau without opening or
## closing anything inside it. Map-wide like the paint, so [member affects] and
## [member applies_on] are ignored.

const GROUP := &"height_region"

@export var height: int = 1


func _ready() -> void:
	super()
	add_to_group(GROUP)


## The height of [param cell]: the highest active region covering it, or 0 where none
## does. Free on a map with no regions - an empty group is checked before any query.
static func height_at(ctx: MapContext, cell: Vector3i) -> int:
	if ctx == null or not ctx.is_inside_tree():
		return 0
	var result := 0
	var found := false
	for node in ctx.get_tree().get_nodes_in_group(GROUP):
		var region := node as HeightRegion
		if region == null or not region.is_active() or not region.covers_cell(ctx, cell):
			continue
		result = region.height if not found else maxi(result, region.height)
		found = true
	return result
