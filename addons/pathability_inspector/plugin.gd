@tool
extends EditorPlugin

## Replaces [PathabilityModifier]'s four direction bools in the Inspector with one
## cross-shaped control: N on top, W/E either side, S below - the sides of the cell as
## they sit on the map.

var _inspector: EditorInspectorPlugin = null


func _enter_tree() -> void:
	_inspector = CrossInspector.new()
	add_inspector_plugin(_inspector)


func _exit_tree() -> void:
	if _inspector != null:
		remove_inspector_plugin(_inspector)
		_inspector = null


class CrossInspector extends EditorInspectorPlugin:
	## Property -> [row, column] in the 3x3 grid.
	const CELLS := {
		"north": Vector2i(0, 1),
		"west": Vector2i(1, 0),
		"east": Vector2i(1, 2),
		"south": Vector2i(2, 1),
	}

	func _can_handle(object: Object) -> bool:
		return object is PathabilityModifier

	func _parse_property(object: Object, _type: Variant.Type, name: String, _hint: PropertyHint,
			_hint_string: String, _usage: int, _wide: bool) -> bool:
		if not CELLS.has(name):
			return false
		# The cross goes where "north" would have been; the four defaults are hidden.
		if name == "north":
			add_custom_control(_build_cross(object))
		return true

	func _build_cross(object: Object) -> Control:
		var grid := GridContainer.new()
		grid.columns = 3
		grid.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		var by_slot := {}
		for prop: String in CELLS:
			by_slot[CELLS[prop]] = prop

		for row in 3:
			for col in 3:
				var slot := Vector2i(row, col)
				if by_slot.has(slot):
					grid.add_child(_check(object, by_slot[slot]))
				elif slot == Vector2i(1, 1):
					var centre := Label.new()
					centre.text = "+"
					centre.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
					grid.add_child(centre)
				else:
					grid.add_child(Control.new())
		return grid

	func _check(object: Object, prop: String) -> CheckBox:
		var box := CheckBox.new()
		box.text = prop.substr(0, 1).to_upper()
		box.tooltip_text = "%s side may be crossed" % prop.capitalize()
		box.button_pressed = bool(object.get(prop))
		box.toggled.connect(func(on: bool) -> void:
			var ur := EditorInterface.get_editor_undo_redo()
			ur.create_action("Set pathability %s" % prop)
			ur.add_do_property(object, prop, on)
			ur.add_undo_property(object, prop, object.get(prop))
			# Rebuilds the Inspector, so the cross shows an undone value too.
			ur.add_do_method(object, "notify_property_list_changed")
			ur.add_undo_method(object, "notify_property_list_changed")
			ur.commit_action())
		return box
