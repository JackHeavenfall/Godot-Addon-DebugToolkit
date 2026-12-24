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
const LOG_DIR := "user://debug_logs"
const LOG_KEEP := 5
const LOG_FLUSH_INTERVAL := 1.0
const SCHEMA_VERSION := 1
const MAX_DEPTH := 16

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

var _file: FileAccess
var _file_failed: bool = false
var _session: String = ""
var _seq: int = 0
var _flush_accum: float = 0.0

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
	_flush_accum += delta
	if _flush_accum >= LOG_FLUSH_INTERVAL:
		_flush_accum = 0.0
		if _file:
			_file.flush()
	_refresh_hud()

func _exit_tree() -> void:
	if _file:
		_write("session_end", {})
		_file.close()
		_file = null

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

## One-liner: Debug.attach(self) from any script.
func attach(obj: Object, props: Array = [], category: int = Category.GENERAL) -> void:
	watch(obj, props, [], category)

func watch(obj: Object, props: Array = [], signals: Array = [], category: int = Category.GENERAL) -> void:
	if not enabled or obj == null:
		return
	var id := obj.get_instance_id()
	if _watchers.has(id):
		# Already watched (for example by auto-discovery): still add new signals.
		var existing: Dictionary = _watchers[id]
		for sig in signals:
			if obj.has_signal(sig) and not existing.conns.has(sig):
				_connect_signal(obj, existing, sig)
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
		"label": _label(obj),
	}
	_watchers[id] = entry
	_watcher_order.append(id)

	for sig in signals:
		if obj.has_signal(sig):
			_connect_signal(obj, entry, sig)

	watch_started.emit(obj)
	_write("watch_start", {"source": _label(obj)}, category)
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
	_write("watch_end", {"source": _label(obj)})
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

func _log(msg: String, category: int = Category.GENERAL, event: String = "message", data: Dictionary = {}) -> void:
	if not enabled:
		return
	# The file keeps every category. The mask only filters the console and HUD.
	var fields := data.duplicate()
	fields["msg"] = msg
	_write(event, fields, category)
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

# =====================================================================
# Log file (JSON Lines, one file per run, debug builds only)
# =====================================================================

func _open_log() -> void:
	if _file or _file_failed or not OS.is_debug_build():
		return
	DirAccess.make_dir_recursive_absolute(LOG_DIR)
	_session = "%s_%d" % [Time.get_datetime_string_from_system().replace(":", "-"), OS.get_process_id()]
	_file = FileAccess.open(LOG_DIR.path_join("run_%s.jsonl" % _session), FileAccess.WRITE)
	if _file == null:
		_file_failed = true
		push_warning("[Toolkit Debug] Could not open the log file.")
		return
	_prune_logs()
	_write("session_start", {
		"engine": Engine.get_version_info().string,
		"game": ProjectSettings.get_setting("application/config/name", ""),
		"game_version": ProjectSettings.get_setting("application/config/version", ""),
		"settings": {
			"watch_by_default": watch_by_default,
			"watch_resources": watch_resources,
			"categories": categories,
		},
	})

func _prune_logs() -> void:
	var runs: Array[String] = []
	for f in DirAccess.get_files_at(LOG_DIR):
		if f.begins_with("run_") and f.ends_with(".jsonl"):
			runs.append(f)
	runs.sort()
	for i in maxi(0, runs.size() - LOG_KEEP):
		DirAccess.remove_absolute(LOG_DIR.path_join(runs[i]))

func _write(event: String, fields: Dictionary, category: int = Category.GENERAL) -> void:
	if not enabled:
		return
	_open_log()
	if _file == null:
		return
	_seq += 1
	var cat_name = Category.find_key(category)
	var line := {
		"v": SCHEMA_VERSION,
		"session": _session,
		"seq": _seq,
		"t_ms": Time.get_ticks_msec(),
		"frame": Engine.get_process_frames(),
		"level": "info",
		"category": cat_name if cat_name != null else category,
		"event": event,
	}
	line.merge(fields)
	_file.store_line(JSON.stringify(line, "", false))

func _jsonable(v, depth: int = 0):
	if depth > MAX_DEPTH:
		return "<too deep>"
	match typeof(v):
		TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_STRING:
			return v
		TYPE_FLOAT:
			if is_finite(v):
				return v
			return str(v)
		TYPE_STRING_NAME, TYPE_NODE_PATH:
			return str(v)
		TYPE_OBJECT:
			if not is_instance_valid(v):
				if str(v) == "<Freed Object>":
					return "<freed>"
				return null
			return _label(v)
		TYPE_DICTIONARY:
			var d := {}
			for k in v:
				d[str(_jsonable(k, depth + 1))] = _jsonable(v[k], depth + 1)
			return d
	if typeof(v) >= TYPE_ARRAY:
		var a := []
		for item in v:
			a.append(_jsonable(item, depth + 1))
		return a
	return str(v)

# Containers are shared by reference, so keep a real copy to compare against.
func _copy(v, depth: int = 0):
	if depth > MAX_DEPTH:
		return null
	if typeof(v) == TYPE_ARRAY or typeof(v) == TYPE_DICTIONARY:
		var out = v.duplicate()
		var keys = range(out.size()) if typeof(v) == TYPE_ARRAY else out.keys()
		for k in keys:
			if typeof(v[k]) >= TYPE_DICTIONARY:
				out[k] = _copy(v[k], depth + 1)
		return out
	if typeof(v) > TYPE_ARRAY:
		return v.duplicate()
	return v

func _label(obj: Object) -> String:
	if obj is Node and (obj as Node).is_inside_tree():
		return str((obj as Node).get_path())
	if obj is Resource and obj.resource_path != "":
		return obj.resource_path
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
			_write("watch_end", {"source": entry.label})
			continue

		var current := _capture(obj, entry.props)
		entry.label = _label(obj)
		for k in current:
			var value = current[k]
			if not entry.ready:
				_write("initial", {"source": entry.label, "prop": k, "new": _jsonable(value)}, entry.category)
			elif not entry.snapshot.has(k) or not _deep_equal(entry.snapshot[k], value):
				var old = entry.snapshot.get(k)
				var before = _jsonable(old)
				if typeof(old) == TYPE_OBJECT and str(old) == "<Freed Object>":
					before = "<object>"
				var after = _jsonable(value)
				_log("[Debug] %s.%s: %s -> %s" % [entry.label, k, before, after], entry.category,
					"change", {"source": entry.label, "prop": k, "old": before, "new": after})
		entry.snapshot = _copy(current)
		entry.ready = true

func _capture(obj: Object, props: Array) -> Dictionary:
	var names := props
	if names.is_empty():
		names = []
		for p in obj.get_property_list():
			if p.usage & PROPERTY_USAGE_SCRIPT_VARIABLE:
				names.append(p.name)
	var out := {}
	for p in names:
		var v = obj.get(p)
		out[p] = "<freed>" if (typeof(v) == TYPE_OBJECT and str(v) == "<Freed Object>") else v
	return out

func _deep_equal(a, b, depth: int = 0) -> bool:
	if typeof(a) != typeof(b):
		return false
	if depth > MAX_DEPTH:
		return true
	if a is Array:
		if a.size() != b.size():
			return false
		for i in a.size():
			if not _deep_equal(a[i], b[i], depth + 1):
				return false
		return true
	if a is Dictionary:
		if a.size() != b.size():
			return false
		for k in a:
			if not b.has(k) or not _deep_equal(a[k], b[k], depth + 1):
				return false
		return true
	return a == b

func _connect_signal(obj: Object, entry: Dictionary, sig: String) -> void:
	var wr = weakref(obj)
	var cat: int = entry.category
	var c := func(...args: Array):
		var o = wr.get_ref()
		if o == null:
			return
		_log("[Debug] %s.%s fired %s" % [_label(o), sig, _jsonable(args)], cat,
			"signal", {"source": _label(o), "signal": sig, "args": _jsonable(args)})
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
	if typeof(value) == TYPE_OBJECT and not is_instance_valid(value):
		return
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
	var back := StyleBoxFlat.new()
	back.bg_color = Color(0.05, 0.05, 0.07, 0.96)
	back.set_content_margin_all(8)
	_hud_panel.add_theme_stylebox_override("panel", back)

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
	var nodes := int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT))
	var state_txt := "PAUSED" if paused else ("ON" if enabled else "OFF")
	var txt := "[b]Debug[/b] [%s]\n" % state_txt
	txt += "FPS: %.0f  Mem: %.1fMB  Nodes: %d\n" % [_fps, mem, nodes]
	txt += "Watchers: %d  Log: %d  Cat: 0x%04X\n" % [_watcher_order.size(), _log_count, categories]
	var start = max(0, _log_entries.size() - 5)
	for i in range(start, _log_entries.size()):
		txt += "> %s\n" % str(_log_entries[i].msg).replace("[", "[lb]")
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
