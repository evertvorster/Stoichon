class_name StoichonActions
extends RefCounted
## Every action a player can take, declared once.
##
## **An action is what a player can do; a binding is one way to do it.** They used to be the same
## identifier — the settings key *was* the action, one key each. Separating them is what lets an action
## have several bindings, on several devices, and what lets the settings screen show "Throttle up"
## instead of `bindings.throttle_up`.
##
## ## Why there is no `throttle_up` action
##
## Throttle is a **degree of freedom**, not an action: `controls.gd`'s `throttle` field, integrated in
## `FlightController`. A degree of freedom is signed and continuous, an action is an event, and one axis feeding a
## pair of digital actions is exactly what the binding layer refused to express — `controls.gd`'s header carries the
## "one source claimed twice" failure that forced the split. `throttle_stop` is here because *stopping* is an event.
##
## **A pad's absolute stick would want a level** instead: a value that persists and is set by its input. That is a
## field the registry does not have and does not need until a control produces a value rather than an event, and it
## is one field per entry when it comes — not a taxonomy to keep in the meantime. `kind` was that taxonomy for four
## months, every action a `trigger`, and nothing in the engine ever read it.
##
## ## `category` — where it is shown
##
## Groups the rows on the settings screen's Bindings tab. It is presentation, not behaviour.

## The actions, in the order the settings screen shows them. **The ids are the old settings keys with
## `bindings.` dropped**, so an existing `settings.cfg` migrates by removing five characters.
const REGISTRY := {
	"settings_screen": {
		"label": "Settings",
		"category": "Interface",
		"defaults": ["Alt+C"],
	},
	"player_screen": {
		"label": "Personal data",
		"category": "Interface",
		# **Escape rather than Tab**: Escape is where a player's hand already goes for a menu, and the mouse
		# is released by opening any screen, which is what the key used to do on its own.
		"defaults": ["Escape"],
	},
	"throttle_stop": {
		"label": "Throttle stop",
		"category": "Flight",
		"defaults": ["Backspace"],
	},
	"view_forward": {
		"label": "View forward",
		"category": "Camera",
		"defaults": ["1"],
	},
	"view_back": {
		"label": "View aft",
		"category": "Camera",
		"defaults": ["2"],
	},
	"view_left": {
		"label": "View left",
		"category": "Camera",
		"defaults": ["3"],
	},
	"view_right": {
		"label": "View right",
		"category": "Camera",
		"defaults": ["4"],
	},
	"view_up": {
		"label": "View up",
		"category": "Camera",
		"defaults": ["5"],
	},
	"view_down": {
		"label": "View down",
		"category": "Camera",
		"defaults": ["6"],
	},
	# **The one key that gives the pointer back, as a toggle.** Flying needs the mouse captured — mouse look
	# reads relative motion, and a free pointer hits edges and sits over the view — so there has to be a way
	# out that is not a whole screen. Press to free it, press it again (or click in the view) to take it
	# back. **F10** because it is on every laptop's top row with no Fn combination, and nothing in this game
	# or in Godot's own `ui_*` defaults wants it.
	"mouse_release": {
		"label": "Free the mouse",
		"category": "Interface",
		"defaults": ["F10"],
	},
	"cycle_target": {
		"label": "Cycle target",
		"category": "Interface",
		"defaults": ["T"],
	},
	"cycle_target_back": {
		"label": "Cycle target back",
		"category": "Interface",
		"defaults": ["Shift+T"],
	},
	"bodies_toggle": {
		"label": "Bodies on/off",
		"category": "Interface",
		"defaults": ["P"],
	},
	"wireframe_toggle": {
		"label": "Wireframe",
		"category": "Interface",
		"defaults": ["L"],
	},
}

## The categories, in the order the Bindings tab shows them.
const CATEGORIES := ["Flight", "Camera", "Interface"]


static func ids() -> Array:
	return REGISTRY.keys()


static func has(id: String) -> bool:
	return REGISTRY.has(id)


static func row(id: String) -> Dictionary:
	return REGISTRY.get(id, {})


static func label_of(id: String) -> String:
	return String(row(id).get("label", id))


static func category_of(id: String) -> String:
	return String(row(id).get("category", ""))


## The texts an action is bound to when the player has not changed anything.
static func defaults_of(id: String) -> Array:
	return row(id).get("defaults", [])


## The ids in one category, in registry order.
static func in_category(category: String) -> Array:
	var found: Array = []
	for id in REGISTRY:
		if category_of(id) == category:
			found.append(id)
	return found
