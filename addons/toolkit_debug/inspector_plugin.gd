@tool
extends EditorInspectorPlugin

func _can_handle(object: Object) -> bool:
	return object is Node

func _parse_begin(object: Object) -> void:
	var box := VBoxContainer.new()
	var row := HBoxContainer.new()

	var cb := CheckBox.new()
	cb.text = "Debug Watch"
	cb.tooltip_text = "Watch this node's properties at runtime. Stored as metadata in the scene file."
	cb.button_pressed = object.get_meta("debug_enabled", false)
	cb.toggled.connect(func(v: bool) -> void:
		if v:
			object.set_meta("debug_enabled", true)
		else:
			object.remove_meta("debug_enabled")
		if EditorInterface.get_edited_scene_root() != null:
			EditorInterface.mark_scene_as_unsaved()
	)
	row.add_child(cb)

	var hint := Label.new()
	hint.text = "(runtime watch)"
	hint.modulate = Color(0.7, 0.7, 0.7)
	row.add_child(hint)

	box.add_child(row)
	box.add_child(HSeparator.new())
	add_custom_control(box)
