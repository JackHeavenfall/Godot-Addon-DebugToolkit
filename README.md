# Toolkit Debug

A portable debug toolkit for Godot 4.8+. Drop the folder into any project,
enable the plugin, and get property watchers, a HUD overlay, hotkeys, an
inspector toggle, a dock panel, and automatic discovery of Resources — with
no code changes required in the scripts being debugged.

**Status: early version (0.1.0).** Tested on Godot 4.8 on Linux with a small
demo. Parts of the code and documentation were written with AI (Claude).

Not built yet: state snapshots, error capture, UI state capture, the in-game
window and a simpler dock.

![HUD over the demo game](screenshots/hud.png)

## Try the demo

Open this repository as a Godot project, press **F5** and tick **Autoplay**.

A sample log line:

```json
{"v":1,"seq":10,"frame":3,"event":"change","source":"/root/Main","prop":"inventory","old":[],"new":["key"]}
```

(Shortened. Real lines also carry `session`, `t_ms`, `level`, `category` and `msg`.)

---

## Features

- **Property watchers** — one-line `Debug.attach(self)` and every script variable on that object logs when it changes.
- **Auto-discovery of Resources** — Resources referenced by any Node are found through the scene tree every half second and watched automatically. No attach code needed in `Resource` scripts.
- **Inspector checkbox** — "Debug Watch" checkbox at the top of every Node's inspector. Stored as metadata in the `.tscn`.
- **Dock panel** — bottom panel with global, per-scene, and per-script toggles. Persisted to `user://toolkit_debug.cfg`.
- **HUD overlay** — FPS, memory, node count, watcher count, last 5 log lines, and per-category toggle buttons.
- **Hotkeys** — F1 through F6, rebindable by editing one dict.
- **Categories** — bitflags in an `enum`. The HUD builds its buttons from `Category.keys()`, so adding one is a one-line edit.
- **Logging API** — `Debug.log("message", category)` from anywhere.
- **Zero game-specific code** — no hardcoded resource names, scene paths, or project layout assumptions.

---

## Installation

1. Copy `addons/toolkit_debug/` into your project.
2. **Project → Project Settings → Plugins → Toolkit Debug → Enable.**
3. If `Debug` does not resolve, use **Project → Reload Current Project**.

The project must not already have another autoload named `Debug`.

## Uninstall

Disable the plugin (this removes the `Debug` autoload), then delete the folder.
Remove your `Debug.` calls, or those scripts will no longer compile.

---

## Quick start

```gdscript
extends Node

func _ready() -> void:
    Debug.attach(self)
```

Every script variable on that node now logs when it changes. No other
changes are needed.

Resources referenced by any Node (through `@export`, `Array`, `Dictionary`,
or recursion into nested Resources) are discovered automatically and
watched with no code in those Resource scripts.

To attach a specific Resource explicitly, call:

```gdscript
Debug.attach(my_resource)
```

---

## How discovery works

Every `0.5` seconds the autoload walks the live scene tree from
`get_tree().root`. For each Node it inspects every script variable whose
value is a Resource, an Array, or a Dictionary, and recurses into the
contents. Each distinct custom-script Resource it finds is added to the
watcher list.

Consequences:

- A Resource assigned to a Node after `_ready()` is picked up on the next
  scan.
- A Resource referenced only by another Resource is picked up if the outer
  Resource is reachable from a Node.
- A Resource stored only in a non-Node autoload is not discovered. Use
  `Debug.attach(resource)` for those.
- Toggle **Auto-watch Resources** in the dock to turn the scan off.

The autoload does not watch itself. This guard prevents a feedback loop
where logging changes the log buffer, which would otherwise trigger a new
log entry on the next tick.

---

## API

### Watch management

| Method | Description |
|---|---|
| `Debug.attach(obj, props?, category?)` | Shorthand for `watch()` with no signals. `props` empty = all script variables. |
| `Debug.watch(obj, props?, signals?, category?)` | Watch `obj`. Empty `props` = all script variables. Each signal in `signals` prints when fired. |
| `Debug.unwatch(obj)` | Stop watching. |
| `Debug.dump_watchers()` | Print every watched object. |
| `Debug.snapshot_scene()` | Print every watched object in the current scene. |

### Logging

| Method | Description |
|---|---|
| `Debug.log(msg, category?)` | Print a categorized message. |
| `Debug.clear_log()` | Wipe the log buffer. |

### Settings

| Method | Description |
|---|---|
| `Debug.set_enabled(v)` | Master switch. |
| `Debug.set_hud_visible(v)` | Show or hide the HUD. |
| `Debug.set_category(bit, on)` | Toggle a category. |

### Example

```gdscript
extends Node

func _ready() -> void:
    Debug.attach(self, [], Debug.Category.UI)
    Debug.watch($Player, ["health", "position"], ["died"], Debug.Category.GAMEPLAY)

func _on_button_pressed() -> void:
    Debug.log("button pressed", Debug.Category.UI)
```

---

## Categories

Default categories:

| Name | Bit |
|---|---|
| `GENERAL` | `1 << 0` |
| `SYSTEM` | `1 << 1` |
| `UI` | `1 << 2` |
| `GAMEPLAY` | `1 << 3` |
| `AUDIO` | `1 << 4` |
| `NETWORK` | `1 << 5` |
| `SAVE` | `1 << 6` |
| `PERF` | `1 << 7` |
| `INPUT` | `1 << 8` |

Messages with category `GENERAL` always print regardless of the active
category mask. All other categories respect the mask.

Add a category by editing the `Category` enum in `debug.gd`:

```gdscript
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
    MAGIC    = 1 << 9,
}
```

The HUD rebuilds its checkbox row from `Category.keys()` on the next run.

---

## Hotkeys

| Key | Action |
|---|---|
| F1 | Toggle master enable |
| F2 | Toggle HUD |
| F3 | Dump watcher list |
| F4 | Clear log |
| F5 | Pause or resume watcher ticking |
| F6 | Snapshot current scene |

Remap by editing `HOTKEYS` at the top of `debug.gd`:

```gdscript
const HOTKEYS := {
    "debug_toggle_all": KEY_F1,
    "debug_toggle_hud": KEY_F2,
    "debug_dump_watchers": KEY_F3,
    "debug_clear_log": KEY_F4,
    "debug_pause": KEY_F5,
    "debug_snapshot_scene": KEY_F6,
}
```

Each entry is an `InputMap` action created automatically at startup with the
given key bound.

---

## Log files

Debug builds write one JSON Lines file per run to `user://debug_logs/` and keep
the last 5. In the editor, **Project → Open User Data Folder** leads there.

Events: `session_start`, `watch_start`, `initial`, `change`, `message`,
`signal`, `watch_end`, `session_end`. Every line has `v`, `session`, `seq`, `t_ms`,
`frame`, `level`, `category` and `event`. The category mask filters only the
console and HUD, not the file. The master switch stops both.

---

## Configuration

Settings live at `user://toolkit_debug.cfg`. The dock edits it; the game
reads it on startup.

| Key | Type | Description |
|---|---|---|
| `global/enabled` | bool | Master switch. |
| `global/categories` | int | Category bitmask. |
| `global/hud` | bool | HUD visibility. |
| `global/verbose` | bool | Log watcher registration details. |
| `global/watch_by_default` | bool | Watch every Node automatically. |
| `global/watch_resources` | bool | Auto-discover Resources through the scene tree. |
| `scenes/<path>` | bool | Watch all Nodes in that `.tscn`. |
| `scripts/<path>` | bool | Watch all Nodes using that `.gd` script. |
| `props/<path>` | Array | Property filter for that script. |

---

## Three ways to enable watching

| Surface | Where | Persists to | Applies to |
|---|---|---|---|
| `Debug.attach(self)` | one line in any script | nothing | that object |
| Inspector checkbox | top of every Node inspector | `.tscn` metadata | that node |
| Dock checkboxes | bottom "Debug" panel | `user://toolkit_debug.cfg` | scene file or script file |
| F1 | at any time | nothing | everything globally |

All four surfaces feed the same `watch()` call. Mods and plugins can call
it directly.

---

## Extending

### Add a category

Add an entry to the `Category` enum in `debug.gd`. The HUD picks it up on
the next run.

### Add a hotkey

Add an entry to `HOTKEYS` in `debug.gd`, then handle it in
`_unhandled_input`:

```gdscript
elif event.is_action_pressed("debug_my_action"):
    # do the thing
```

### Add a dock toggle

In `dock.gd`'s `refresh()`:

```gdscript
_add_toggle(vbox, "My feature", "global", "my_feature", false)
```

Read it back in `debug.gd`'s `_load_config()` and expose it as a variable.

### Add a signal watcher

`Debug.watch(node, [], ["my_signal"])` prints whenever `my_signal` fires.
Signals are connected with weak references so freeing the watched object
does not leave dangling connections.

### Custom property filters

Add a script path and property list to `props/<path>` in the config file,
or programmatically:

```gdscript
Debug._prop_filters["res://scripts/player.gd"] = ["health", "mana"]
```

Properties in the list are watched instead of all script variables when
`Debug.attach(obj)` is called with no explicit `props` argument.

---

## Files

| File | Purpose |
|---|---|
| `plugin.gd` | `EditorPlugin` — registers the autoload, adds the dock and inspector plugin. |
| `inspector_plugin.gd` | Adds the "Debug Watch" checkbox to every Node inspector. |
| `dock.gd` | Bottom panel with all toggles. |
| `debug.gd` | The autoload — runtime engine. |
| `plugin.cfg` | Plugin metadata. |
| `README.md` | This file. |
| `LICENSE` | MIT license text. |

---

## Requirements

- Godot 4.8 or later.
- No external dependencies.

---

## Known limitations

- **Property watchers detect value changes only.** GDScript cannot intercept
  method calls, so method entry and exit are not logged automatically. Use
  `Debug.log()` inside the method if a trace is needed.
- **Resource discovery is tree-based.** Resources not reachable from any
  Node in the current scene are not found. Call `Debug.attach(resource)`
  for those.
- **The log ring buffer is 4096 entries.** Older entries are dropped once
  the buffer is full.
- **Watchers hold weak references to the watched object.** Freeing the
  object cleans itself up on the next tick without any explicit call.
- **Config is per-project.** `user://` is separate for each project name.
- **Calls made while the master switch is off are ignored**, including `attach()`.
- **The HUD can block clicks** on the game UI beneath it.
- **Changes that revert within one frame are missed.** Use `Debug.log()` for those.

---

## License

MIT. See `addons/toolkit_debug/LICENSE`.