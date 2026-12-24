@tool
extends EditorPlugin

const InspectorPlugin := preload("inspector_plugin.gd")
const Dock := preload("dock.gd")

var _inspector: EditorInspectorPlugin
var _dock: EditorDock
var _dock_content: Control
var _fs: EditorFileSystem

func _enter_tree() -> void:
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

# Called only when the person enables or disables the plugin, not on editor start or quit.
func _enable_plugin() -> void:
	if not ProjectSettings.has_setting("autoload/Debug"):
		add_autoload_singleton("Debug", _debug_path())
	elif not _owns_autoload():
		push_warning("[Toolkit Debug] Another autoload is already named Debug. Remove it, then re-enable the plugin.")

func _disable_plugin() -> void:
	if _owns_autoload():
		remove_autoload_singleton("Debug")

func _debug_path() -> String:
	return get_script().resource_path.get_base_dir().path_join("debug.gd")

func _owns_autoload() -> bool:
	var value: String = ProjectSettings.get_setting("autoload/Debug", "")
	var path := value.trim_prefix("*")
	if path.begins_with("uid://"):
		path = ResourceUID.get_id_path(ResourceUID.text_to_id(path))
	return path == _debug_path()

func _add_dock(control: Control) -> void:
	_dock = EditorDock.new()
	_dock.title = "Debug"
	_dock.default_slot = EditorDock.DOCK_SLOT_BOTTOM
	_dock.add_child(control)
	add_dock(_dock)

func _remove_dock() -> void:
	if _dock:
		remove_dock(_dock)
		_dock.queue_free()
		_dock = null

func _on_fs_changed() -> void:
	if _dock_content and _dock_content.has_method("refresh"):
		_dock_content.refresh()
