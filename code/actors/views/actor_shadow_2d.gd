class_name ActorShadow2D extends Node2D

## A blob shadow for a 2D actor: a black circle under the sprite's feet that shrinks and
## fades with height - a jump's arc, plus how far down the screen the ground under it is.
##
## [b]Ground[/b] is found by marching down the screen from the cell the sprite is over,
## one map tile at a time, up to [member max_drop_tiles]: the first tile whose paint has
## any open side ([method Passability.directions]) is where the shadow lands. In
## top-down tile art a cliff face is unpathable and the lower ground is drawn below it,
## so jumping over a gap drops the shadow onto that ground. None within reach: hidden.
## The 2D counterpart of [ActorShadow].
##
## A direct child of the body, a sibling of [Actor] and the sprite, like [ActorShadow].
## Moved to the body's first child so it draws under the sprite at the same z.
##
## Follows the sprite, not the body: under [GridMotion] the body snaps a cell ahead at
## commit and the sprite catches up, so the shadow reads [method ActorView.offset] and
## takes its X/Z only. Its Y is the jump's height, which is what the shadow shows.

## Circle radius in pixels, standing on the ground.
@export var radius: float = 5.0:
	set(value):
		radius = value
		queue_redraw()

## Opacity standing on the ground. Fades to zero at [member max_height].
@export_range(0.0, 1.0, 0.01) var opacity: float = 0.5

## Pixels above the ground at which the shadow is at [member min_scale] and invisible.
## Counts the drop to lower ground too, so keep it above [member max_drop_tiles] tiles.
@export var max_height: float = 96.0

## How many map tiles down the screen to look for ground before giving up.
@export var max_drop_tiles: int = 4

## Size at [member max_height], as a fraction of [member radius].
@export_range(0.05, 1.0, 0.01) var min_scale: float = 0.4

## Where the feet are, relative to the sprite's own resting offset, in pixels.
@export var foot_offset: Vector2 = Vector2(0, 8)

var _actor: Actor = null
## Pixels down the screen to the ground, or -1 with none in reach - refreshed on the
## physics step, since [method Passability.directions] can be a physics query.
var _drop: float = 0.0


func _ready() -> void:
	for sibling in get_parent().get_children():
		if sibling is Actor:
			_actor = sibling
			break
	get_parent().move_child.call_deferred(self, 0)
	# After everything that moves the actor this frame. Run earlier, the body has
	# already snapped to a step's or jump's destination while the shadow still holds
	# last frame's offset, and it draws one frame there.
	process_priority = 100


func _physics_process(_delta: float) -> void:
	var ctx := _actor.context() if _actor != null else null
	if ctx == null:
		_drop = 0.0
		return
	# The anchor cell the sprite is crossing - not the foot point, which on a plateau's
	# edge can sit over the cell below and drop the shadow while standing still.
	var view := _actor.view()
	var off := view.offset() if view != null else Vector3.ZERO
	var start := ctx.cell_of(_actor.world_position() + Vector3(off.x, 0.0, off.z))
	var tile := ctx.effective_map_cell_size().z
	var per_tile := maxi(1, roundi(tile / ctx.cell_size.z))
	_drop = -1.0
	for k in max_drop_tiles + 1:
		if Passability.directions(ctx, start + Vector3i(0, 0, k * per_tile)) != 0:
			_drop = k * tile
			break


func _process(_delta: float) -> void:
	var view := _actor.view() if _actor != null else null
	if view == null:
		return
	visible = (view.visible or _actor.show_shadow_override) and _drop >= 0.0
	var drop := maxf(0.0, _drop)
	position = _ground_point() + Vector2(0.0, drop)

	var t := clampf((view.offset().y + drop) / maxf(0.001, max_height), 0.0, 1.0)
	scale = Vector2.ONE * lerpf(1.0, min_scale, t)
	modulate.a = opacity * (1.0 - t)


## The feet on the ground plane, relative to the body: the sprite's step offset in X/Z
## (never its height), its resting offset, and [member foot_offset].
func _ground_point() -> Vector2:
	var view := _actor.view() if _actor != null else null
	if view == null:
		return foot_offset
	var off := view.offset()
	return Vector2(off.x, off.z) + view.visual_offset + foot_offset


func _draw() -> void:
	draw_circle(Vector2.ZERO, radius, Color.BLACK)
