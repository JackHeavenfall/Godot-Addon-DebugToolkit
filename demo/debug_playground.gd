extends Control
## Attach to a Control node and run. A tiny text adventure that keeps changing state.

class Lantern extends Resource:
	@export var fuel := 100
	@export var lit := false

const ROOMS := {
	"hall": {"text": "A draughty hall. Portraits pretend not to watch you.", "exits": ["library", "garden"], "item": "coin"},
	"library": {"text": "Books everywhere. One is quietly humming.", "exits": ["hall", "cellar"], "item": "page"},
	"garden": {"text": "Overgrown hedges and a dry fountain.", "exits": ["hall"], "item": "key"},
	"cellar": {"text": "Dark and damp. Something drips.", "exits": ["library"], "item": "gem"},
}

var room := "hall"
var turns := 0
var health := 10
var gold := 0
var mood := "curious"
var inventory: Array[String] = []
var flags := {"met_cat": false, "door": {"locked": true, "knocks": 0}}
var visits := {}
var lantern := Lantern.new()
var autoplay := false

var _debug: Node
var _story: RichTextLabel
var _status: Label
var _choices: VBoxContainer
var _timer: Timer

func _ready() -> void:
	_build_ui()
	_debug = get_node_or_null("/root/Debug")
	if _debug:
		_debug.attach(self)
	enter("hall")

func _build_ui() -> void:
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 24)
	add_child(margin)
	var box := VBoxContainer.new()
	margin.add_child(box)
	_status = Label.new()
	box.add_child(_status)
	_story = RichTextLabel.new()
	_story.size_flags_vertical = SIZE_EXPAND_FILL
	_story.scroll_following = true
	box.add_child(_story)
	_choices = VBoxContainer.new()
	box.add_child(_choices)
	_timer = Timer.new()
	_timer.wait_time = 0.8
	_timer.timeout.connect(_auto_step)
	add_child(_timer)

func say(line: String) -> void:
	_story.add_text(line + "\n")
	if _debug:
		_debug.log(line)

func enter(next: String) -> void:
	room = next
	turns += 1
	visits[room] = visits.get(room, 0) + 1
	say("\n" + ROOMS[room].text)
	_random_event()
	if lantern.lit:
		lantern.fuel = maxi(0, lantern.fuel - 7)
		if lantern.fuel == 0:
			lantern.lit = false
			say("Your lantern gives up.")
	_refresh()

func _random_event() -> void:
	match randi() % 6:
		0:
			health = maxi(1, health - 2)
			mood = "annoyed"
			say("You stub your toe. It is deeply personal.")
		1:
			gold += randi_range(1, 5)
			say("You find loose change.")
		2:
			flags.met_cat = true
			mood = "delighted"
			say("A cat allows you to exist near it.")
		3:
			health = mini(10, health + 1)
			say("You take a moment to breathe.")

func take() -> void:
	var item: String = ROOMS[room].item
	if item in inventory:
		say("You already have the %s." % item)
	else:
		inventory.append(item)
		say("You take the %s." % item)
	_refresh()

func knock() -> void:
	flags.door.knocks += 1
	if "key" in inventory:
		flags.door.locked = false
		say("The key fits. A door swings open onto a broom cupboard.")
	else:
		say("Knock number %d. Nobody answers." % flags.door.knocks)
	_refresh()

func toggle_lantern() -> void:
	lantern.lit = not lantern.lit and lantern.fuel > 0
	say("Lantern on." if lantern.lit else "Lantern off.")
	_refresh()

func drop_something() -> void:
	if not inventory.is_empty():
		say("You drop the %s." % inventory.pop_at(randi() % inventory.size()))
	_refresh()

func _auto_step() -> void:
	var buttons := _choices.get_children().filter(func(b): return not b.disabled and not b.toggle_mode)
	buttons.pick_random().pressed.emit()

func _set_autoplay(on: bool) -> void:
	autoplay = on
	if on:
		_timer.start()
	else:
		_timer.stop()

func _button(text: String, action: Callable, disabled := false) -> void:
	var b := Button.new()
	b.text = text
	b.disabled = disabled
	b.pressed.connect(action)
	_choices.add_child(b)

func _refresh() -> void:
	_status.text = "Room: %s | HP: %d | Gold: %d | Mood: %s | Lantern: %d%%\nInventory: %s" % [
		room, health, gold, mood, lantern.fuel, ", ".join(inventory)]
	for child in _choices.get_children():
		_choices.remove_child(child)
		child.queue_free()
	for exit in ROOMS[room].exits:
		_button("Go to the " + exit, enter.bind(exit), exit == "cellar" and not lantern.lit)
	_button("Take what's here", take)
	_button("Knock on the odd door", knock)
	_button("Toggle lantern", toggle_lantern)
	_button("Drop something", drop_something, inventory.is_empty())
	var auto := CheckButton.new()
	auto.text = "Autoplay"
	auto.button_pressed = autoplay
	auto.toggled.connect(_set_autoplay)
	_choices.add_child(auto)
