@tool
extends VBoxContainer

const CONFIG_PATH := "user://toolkit_debug.cfg"

var _cfg := ConfigFile.new()

func _ready() -> void:
	custom_minimum_size.y = 220 * EditorInterface.get_editor_scale()
	refresh()

func refresh() -> void:
	for c in get_children():
		c.queue_free()
	_cfg.load(CONFIG_PATH)

	var scroll := ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(scroll)

	var vbox := VBoxContainer.new()
	vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(vbox)

	_add_section(vbox, "Global")
	_add_toggle(vbox, "Enabled (F1)", "global", "enabled", true)
	_add_toggle(vbox, "HUD (F2)", "global", "hud", false)
	_add_toggle(vbox, "Verbose", "global", "verbose", false)
	_add_toggle(vbox, "Watch all nodes by default", "global", "watch_by_default", false)
	_add_toggle(vbox, "Auto-watch Resources", "global", "watch_resources", true)

	_add_section(vbox, "Scenes (.tscn)")
	var scenes: Array[String] = []
	_collect_files("res://", ".tscn", scenes)
	scenes.sort()
	for s in scenes:
		_add_toggle(vbox, s.trim_prefix("res://"), "scenes", s, false)

	_add_section(vbox, "Node scripts (.gd)")
	var scripts: Array[String] = []
	_collect_node_scripts("res://", scripts)
	scripts.sort()
	for s in scripts:
		_add_toggle(vbox, s.trim_prefix("res://"), "scripts", s, false)

func _add_section(parent: Control, label: String) -> void:
	var l := Label.new()
	l.text = "── %s ──" % label
	l.add_theme_font_size_override("font_size", 14)
	parent.add_child(l)

func _add_toggle(parent: Control, label: String, section: String, key: String, default: bool) -> void:
	var cb := CheckBox.new()
	cb.text = label
	cb.button_pressed = _cfg.get_value(section, key, default)
	cb.toggled.connect(func(v: bool) -> void:
		_cfg.set_value(section, key, v)
		_cfg.save(CONFIG_PATH)
	)
	parent.add_child(cb)

func _collect_files(path: String, ext: String, out: Array[String]) -> void:
	if _is_excluded(path):
		return
	var dir := DirAccess.open(path)
	if dir == null:
		return
	dir.list_dir_begin()
	var n := dir.get_next()
	while n != "":
		if dir.current_is_dir():
			_collect_files(path.path_join(n), ext, out)
		elif n.ends_with(ext):
			out.append(path.path_join(n))
		n = dir.get_next()
	dir.list_dir_end()

func _collect_node_scripts(path: String, out: Array[String]) -> void:
	if _is_excluded(path):
		return
	var dir := DirAccess.open(path)
	if dir == null:
		return
	dir.list_dir_begin()
	var n := dir.get_next()
	while n != "":
		if dir.current_is_dir():
			_collect_node_scripts(path.path_join(n), out)
		elif n.ends_with(".gd"):
			var p := path.path_join(n)
			var scr: Script = load(p)
			if scr and ClassDB.is_parent_class(scr.get_instance_base_type(), "Node"):
				out.append(p)
		n = dir.get_next()
	dir.list_dir_end()

func _is_excluded(path: String) -> bool:
	var own: String = get_script().resource_path.get_base_dir()
	return path == own or path.begins_with("res://addons") or path.begins_with("res://.godot")
