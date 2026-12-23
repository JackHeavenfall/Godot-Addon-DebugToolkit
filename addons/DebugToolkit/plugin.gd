@tool
extends EditorPlugin

const InspectorPlugin := preload("res://DebugToolkit/inspector_plugin.gd")
const Dock := preload("res://DebugToolkit/dock.gd")

var _inspector: EditorInspectorPlugin
var _dock_new: EditorDock
var _dock_legacy: Control
var _dock_content: Control
var _fs: EditorFileSystem

func _enter_tree() -> void:
	_register_autoload()
	_inspector = InspectorPlugin.new()
	add_inspector_plugin(_inspector)
	_dock_content = Dock.new()
	_add_dock(_dock_content)
	_fs = EditorInterface.get_resource_filesystem()
	if _fs:
		_fs.filesystem_changed.connect(_on_fs_changed)

func _exit_tree() -> void:
	if _inspector:
		remove_inspector_plugin(_inspector)
	_remove_dock()
	if _fs and _fs.filesystem_changed.is_connected(_on_fs_changed):
		_fs.filesystem_changed.disconnect(_on_fs_changed)

func _register_autoload() -> void:
	var scr = get_script()
	if scr == null:
		return
	var base = scr.resource_path.get_base_dir()
	if base == "":
		return
	var debug_script = base.path_join("debug.gd")
	var key := "autoload/Debug"
	var value = "*" + debug_script
	if not ProjectSettings.has_setting(key):
		ProjectSettings.set_setting(key, value)
		ProjectSettings.save()
		print("[Toolkit Debug] Autoload registered. Reload the project if Debug is not available.")

func _add_dock(control: Control) -> void:
	if _supports_new_dock_api():
		_dock_new = EditorDock.new()
		_dock_new.title = "Debug"
		_dock_new.default_slot = EditorDock.DOCK_SLOT_BOTTOM
		_dock_new.add_child(control)
		add_dock(_dock_new)
	else:
		add_control_to_bottom_panel(control, "Debug")
		_dock_legacy = control

func _remove_dock() -> void:
	if _dock_new:
		remove_dock(_dock_new)
		_dock_new.queue_free()
		_dock_new = null
	if _dock_legacy:
		remove_control_from_bottom_panel(_dock_legacy)
		_dock_legacy.queue_free()
		_dock_legacy = null

func _supports_new_dock_api() -> bool:
	return ClassDB.class_exists("EditorDock") and has_method("add_dock")

func _on_fs_changed() -> void:
	if _dock_content and _dock_content.has_method("refresh"):
		_dock_content.refresh()
