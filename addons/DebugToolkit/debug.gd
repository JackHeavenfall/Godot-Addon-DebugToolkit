extends Node
# Autoload name: Debug
# No class_name — the autoload key is the global name.

signal log_added(entry: Dictionary)
signal watch_started(obj: Object)
signal watch_ended(obj: Object)
signal category_changed(mask: int)
signal enabled_changed(value: bool)

# ---- categories (extend this enum to add more) ----
enum Category {
	GENERAL  = 1 << 0,
	SYSTEM   = 1 << 1,
	UI       = 1 << 2,
	GAMEPLAY = 1 << 3,
	AUDIO    = 1 << 4,
	NETWORK  = 1 << 5,
	SAVE     = 1 << 6,
	PERF     = 1 << 7,
	INPUT    = 1 << 8,
}
const CAT_ALL := 0xFFFF

const CONFIG_PATH := "user://toolkit_debug.cfg"
const LOG_RING := 4096
const RESOURCE_SCAN_INTERVAL := 0.5

const HOTKEYS := {
	"debug_toggle_all": KEY_F1,
	"debug_toggle_hud": KEY_F2,
	"debug_dump_watchers": KEY_F3,
	"debug_clear_log": KEY_F4,
	"debug_pause": KEY_F5,
	"debug_snapshot_scene": KEY_F6,
}

# ---- settings ----
var enabled: bool = true
var categories: int = CAT_ALL
var hud_visible: bool = false
var watch_by_default: bool = false
var verbose: bool = false
var paused: bool = false
var watch_resources: bool = true

# ---- config ----
var _scene_watches: Dictionary = {}
var _script_watches: Dictionary = {}
var _prop_filters: Dictionary = {}

# ---- runtime ----
var _watchers: Dictionary = {}      # instance_id -> entry
var _watcher_order: Array[int] = []
var _log_entries: Array = []
var _log_count: int = 0

var _hud_layer: CanvasLayer
var _hud_panel: PanelContainer
var _hud_label: RichTextLabel
var _hud_buttons: HBoxContainer

var _fps: float = 0.0
var _frame_accum: float = 0.0
var _frame_count: int = 0
var _resource_scan_accum: float = 0.0

# =====================================================================
# Lifecycle
# =====================================================================

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	process_priority = -1000
	_load_config()
	_register_hotkeys()
	_build_hud()
	_update_hud_visibility()
	if get_tree():
		get_tree().node_added.connect(_on_node_added)
		call_deferred("_scan_tree", get_tree().root)

func _process(delta: float) -> void:
	_frame_accum += delta
	_frame_count += 1
	if _frame_accum >= 0.5:
		_fps = _frame_count / _frame_accum
		_frame_accum = 0.0
		_frame_count = 0
	if enabled and not paused:
		_tick_watchers()
	_resource_scan_accum += delta
	if _resource_scan_accum >= RESOURCE_SCAN_INTERVAL:
		_resource_scan_accum = 0.0
		_scan_resources()
	_refresh_hud()

func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey) or not event.pressed or event.echo:
		return
	if event.is_action_pressed("debug_toggle_all"):
		set_enabled(not enabled)
	elif event.is_action_pressed("debug_toggle_hud"):
		set_hud_visible(not hud_visible)
	elif event.is_action_pressed("debug_dump_watchers"):
		dump_watchers()
	elif event.is_action_pressed("debug_clear_log"):
		clear_log()
	elif event.is_action_pressed("debug_pause"):
		paused = not paused
		_log("[Debug] paused=%s" % paused)
	elif event.is_action_pressed("debug_snapshot_scene"):
		snapshot_scene()

# =====================================================================
# Public API
# =====================================================================

func attach(obj: Object, props: Array = [], category: int = Category.GENERAL) -> void:
	"""One-liner: Debug.attach(self) from any script."""
	watch(obj, props, [], category)

func watch(obj: Object, props: Array = [], signals: Array = [], category: int = Category.GENERAL) -> void:
	if not enabled or obj == null:
		return
	var id := obj.get_instance_id()
	if _watchers.has(id):
		return

	var watch_props := props.duplicate()
	if watch_props.is_empty():
		var scr = obj.get_script()
		if scr and scr.resource_path != "" and _prop_filters.has(scr.resource_path):
			watch_props = _prop_filters[scr.resource_path].duplicate()

	var entry := {
		"obj": weakref(obj),
		"props": watch_props,
		"snapshot": {},
		"ready": false,
		"signals": signals.duplicate(),
		"conns": {},
		"category": category,
	}
	_watchers[id] = entry
	_watcher_order.append(id)

	for sig in signals:
		if obj.has_signal(sig):
			_connect_signal(obj, entry, sig)

	watch_started.emit(obj)
	if verbose:
		_log("[Debug] watch %s  props=%s  signals=%s" % [_label(obj), watch_props, signals], category)

func unwatch(obj: Object) -> void:
	if obj == null:
		return
	var id := obj.get_instance_id()
	if not _watchers.has(id):
		return
	var entry = _watchers[id]
	var o = entry.obj.get_ref()
	if o != null:
		for sig in entry.conns:
			var c = entry.conns[sig]
			if o.is_connected(sig, c):
				o.disconnect(sig, c)
	_watchers.erase(id)
	_watcher_order.erase(id)
	watch_ended.emit(obj)

func set_enabled(v: bool) -> void:
	if enabled == v:
		return
	enabled = v
	enabled_changed.emit(v)
	_log("[Debug] enabled=%s" % v)
	if v:
		_scan_tree(get_tree().root)
		_scan_resources()

func set_hud_visible(v: bool) -> void:
	if hud_visible == v:
		return
	hud_visible = v
	_update_hud_visibility()

func set_category(bit: int, on: bool) -> void:
	if on:
		categories |= bit
	else:
		categories &= ~bit
	category_changed.emit(categories)

func log(msg: String, category: int = Category.GENERAL) -> void:
	_log(msg, category)

func clear_log() -> void:
	_log_entries.clear()
	_log_count = 0
	_log("[Debug] log cleared")

# =====================================================================
# Logging
# =====================================================================

func _log(msg: String, category: int = Category.GENERAL) -> void:
	if not enabled:
		return
	if category != Category.GENERAL and (categories & category) == 0:
		return
	var entry := {
		"msg": msg,
		"category": category,
		"time": Time.get_ticks_msec(),
	}
	_log_entries.append(entry)
	_log_count += 1
	if _log_entries.size() > LOG_RING:
		_log_entries.pop_front()
	log_added.emit(entry)
	print("[%7.2f] %s" % [entry.time / 1000.0, msg])

func _label(obj: Object) -> String:
	if obj is Node and (obj as Node).is_inside_tree():
		return str((obj as Node).get_path())
	return str(obj)

# =====================================================================
# Watchers
# =====================================================================

func _tick_watchers() -> void:
	for i in range(_watcher_order.size() - 1, -1, -1):
		var id: int = _watcher_order[i]
		var entry = _watchers.get(id)
		if entry == null:
			_watcher_order.remove_at(i)
			continue
		var obj = entry.obj.get_ref()
		if obj == null:
			_watchers.erase(id)
			_watcher_order.remove_at(i)
			continue

		var current := _capture(obj, entry.props)
		if not entry.ready:
			entry.snapshot = current
			entry.ready = true
			continue

		for k in current:
			if not entry.snapshot.has(k):
				_log("[Debug] %s.%s = %s" % [_label(obj), k, current[k]], entry.category)
			elif not _deep_equal(entry.snapshot[k], current[k]):
				_log("[Debug] %s.%s: %s -> %s" % [_label(obj), k, entry.snapshot[k], current[k]], entry.category)
		entry.snapshot = current

func _capture(obj: Object, props: Array) -> Dictionary:
	var out := {}
	if props.is_empty():
		for p in obj.get_property_list():
			if p.usage & PROPERTY_USAGE_SCRIPT_VARIABLE:
				var v = obj.get(p.name)
				out[p.name] = null if (v is Object and not is_instance_valid(v)) else v
	else:
		for p in props:
			out[p] = obj.get(p)
	return out

func _deep_equal(a, b) -> bool:
	if typeof(a) != typeof(b):
		return false
	if a is Array:
		if a.size() != b.size():
			return false
		for i in a.size():
			if not _deep_equal(a[i], b[i]):
				return false
		return true
	if a is Dictionary:
		if a.size() != b.size():
			return false
		for k in a:
			if not b.has(k) or not _deep_equal(a[k], b[k]):
				return false
		return true
	return a == b

func _connect_signal(obj: Object, entry: Dictionary, sig: String) -> void:
	var wr = weakref(obj)
	var cat: int = entry.category
	var c := func():
		var o = wr.get_ref()
		if o == null:
			return
		_log("[Debug] %s.%s fired" % [_label(o), sig], cat)
	obj.connect(sig, c)
	entry.conns[sig] = c

func dump_watchers() -> void:
	_log("[Debug] === %d watchers ===" % _watcher_order.size())
	for id in _watcher_order:
		var entry = _watchers.get(id)
		if entry == null:
			continue
		var obj = entry.obj.get_ref()
		if obj == null:
			continue
		_log("[Debug]   %s" % _label(obj))

func snapshot_scene() -> void:
	var scene := get_tree().current_scene
	if scene == null:
		return
	_log("[Debug] === scene snapshot: %s ===" % scene.scene_file_path)
	_snapshot_node(scene)

func _snapshot_node(node: Node) -> void:
	if _watchers.has(node.get_instance_id()):
		var entry = _watchers[node.get_instance_id()]
		var cur := _capture(node, entry.props)
		_log("[Debug] %s: %s" % [_label(node), cur])
	for child in node.get_children():
		_snapshot_node(child)

# =====================================================================
# Tree discovery
# =====================================================================

func _on_node_added(node: Node) -> void:
	if enabled:
		_maybe_watch(node)

func _scan_tree(node: Node) -> void:
	if node == null:
		return
	if node != self:
		_maybe_watch(node)
	for child in node.get_children():
		_scan_tree(child)

func _maybe_watch(node: Node) -> void:
	if node == self:
		return
	if not enabled or _watchers.has(node.get_instance_id()):
		return

	if node.has_meta("debug_enabled"):
		if node.get_meta("debug_enabled"):
			watch(node)
		return

	var sp := _scene_path_of(node)
	if sp != "" and _scene_watches.get(sp, false):
		watch(node)
		return

	var scr = node.get_script()
	if scr and scr.resource_path != "" and _script_watches.get(scr.resource_path, false):
		watch(node)
		return

	if watch_by_default:
		watch(node)

func _scene_path_of(node: Node) -> String:
	var n: Node = node
	while n != null:
		if n.scene_file_path != "":
			return n.scene_file_path
		n = n.get_parent()
	return ""

# =====================================================================
# Resource discovery
# =====================================================================

func _scan_resources() -> void:
	if not enabled or not watch_resources:
		return
	var root := get_tree().root
	var visited := {}
	_scan_node_for_resources(root, visited)

func _scan_node_for_resources(node: Node, visited: Dictionary) -> void:
	if node != self:
		for p in node.get_property_list():
			if p.usage & PROPERTY_USAGE_SCRIPT_VARIABLE:
				_discover_value(node.get(p.name), visited)
	for child in node.get_children():
		_scan_node_for_resources(child, visited)

func _discover_value(value, visited: Dictionary) -> void:
	if value is Resource:
		_discover_resource(value, visited)
	elif value is Array:
		for item in value:
			_discover_value(item, visited)
	elif value is Dictionary:
		for key in value:
			_discover_value(key, visited)
			_discover_value(value[key], visited)

func _discover_resource(res: Resource, visited: Dictionary) -> void:
	var id: int = res.get_instance_id()
	if visited.has(id):
		return
	visited[id] = true
	if res.get_script() == null:
		return
	watch(res)
	for p in res.get_property_list():
		if p.usage & PROPERTY_USAGE_SCRIPT_VARIABLE:
			_discover_value(res.get(p.name), visited)

# =====================================================================
# HUD
# =====================================================================

func _build_hud() -> void:
	_hud_layer = CanvasLayer.new()
	_hud_layer.layer = 128
	_hud_layer.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(_hud_layer)

	_hud_panel = PanelContainer.new()
	_hud_panel.position = Vector2(10, 10)
	_hud_layer.add_child(_hud_panel)

	var vbox := VBoxContainer.new()
	_hud_panel.add_child(vbox)

	_hud_label = RichTextLabel.new()
	_hud_label.bbcode_enabled = true
	_hud_label.fit_content = true
	_hud_label.scroll_active = false
	_hud_label.custom_minimum_size = Vector2(380, 0)
	vbox.add_child(_hud_label)

	_hud_buttons = HBoxContainer.new()
	vbox.add_child(_hud_buttons)

	for cat_name in Category.keys():
		var value: int = Category[cat_name]
		var cb := CheckBox.new()
		cb.text = cat_name.substr(0, 4)
		cb.button_pressed = (categories & value) != 0
		cb.toggled.connect(func(v: bool): set_category(value, v))
		_hud_buttons.add_child(cb)

func _update_hud_visibility() -> void:
	if _hud_layer:
		_hud_layer.visible = hud_visible

func _refresh_hud() -> void:
	if not _hud_layer or not _hud_layer.visible:
		return
	var mem: float = Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0
	var nodes: int = Performance.get_monitor(Performance.OBJECT_NODE_COUNT)
	var state_txt := "PAUSED" if paused else ("ON" if enabled else "OFF")
	var txt := "[b]Debug[/b] [%s]\n" % state_txt
	txt += "FPS: %.0f  Mem: %.1fMB  Nodes: %d\n" % [_fps, mem, nodes]
	txt += "Watchers: %d  Log: %d  Cat: 0x%04X\n" % [_watcher_order.size(), _log_count, categories]
	var start = max(0, _log_entries.size() - 5)
	for i in range(start, _log_entries.size()):
		txt += "> %s\n" % _log_entries[i].msg
	_hud_label.text = txt

# =====================================================================
# Hotkeys
# =====================================================================

func _register_hotkeys() -> void:
	for action in HOTKEYS:
		if not InputMap.has_action(action):
			InputMap.add_action(action)
		var ev := InputEventKey.new()
		ev.keycode = HOTKEYS[action]
		if not InputMap.action_has_event(action, ev):
			InputMap.action_add_event(action, ev)

# =====================================================================
# Config
# =====================================================================

func _load_config() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(CONFIG_PATH) != OK:
		return
	enabled = cfg.get_value("global", "enabled", enabled)
	categories = cfg.get_value("global", "categories", categories)
	hud_visible = cfg.get_value("global", "hud", hud_visible)
	verbose = cfg.get_value("global", "verbose", verbose)
	watch_by_default = cfg.get_value("global", "watch_by_default", watch_by_default)
	watch_resources = cfg.get_value("global", "watch_resources", watch_resources)
	if cfg.has_section("scenes"):
		for k in cfg.get_section_keys("scenes"):
			_scene_watches[k] = cfg.get_value("scenes", k)
	if cfg.has_section("scripts"):
		for k in cfg.get_section_keys("scripts"):
			_script_watches[k] = cfg.get_value("scripts", k)
	if cfg.has_section("props"):
		for k in cfg.get_section_keys("props"):
			_prop_filters[k] = cfg.get_value("props", k)

func save_config() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("global", "enabled", enabled)
	cfg.set_value("global", "categories", categories)
	cfg.set_value("global", "hud", hud_visible)
	cfg.set_value("global", "verbose", verbose)
	cfg.set_value("global", "watch_by_default", watch_by_default)
	cfg.set_value("global", "watch_resources", watch_resources)
	for k in _scene_watches:
		cfg.set_value("scenes", k, _scene_watches[k])
	for k in _script_watches:
		cfg.set_value("scripts", k, _script_watches[k])
	for k in _prop_filters:
		cfg.set_value("props", k, _prop_filters[k])
	cfg.save(CONFIG_PATH)
