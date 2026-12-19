class_name StoichonMapScreen
extends StoichonScreen
## The map — the solar system seen from above the ecliptic, and one level down a planet with its
## moons.
##
## Reached from the Map button on the personal-data screen. **2D and top-down** for the inside-system
## map: the star at the centre, the planets' orbits as their true ellipses in the X–Z plane, the
## planets scaled up to a visible few pixels, their moons as small nameless dots. Selecting a planet
## zooms in on it — its moons' orbits and their names. **The star-system (interstellar) map will be
## 3D**, and the Up button is its way in from the fully zoomed-out system view when it exists.
##
## ## What the map draws is the content's own arithmetic
##
## Positions are the scene's (`StoichonSceneBody.position`, X–Z) and orbit shapes are sampled from
## `StoichonKepler.position_at` — the same call the scene places bodies with, so the map cannot
## disagree with the game. Nothing is authored for the map but the pixel minima and colours.

## Target: the body the player wants to fly to. Whoever hosts the map points the ship at it.
signal target_requested(node: Node3D)
## Target: the catalogue star the player wants to jump to, as the dictionary loaded by
## [StarMapCatalogue]. Whoever hosts the map puts it in the target queue.
signal star_target_requested(star: Dictionary)

## Pixel minima so a body is visible at any zoom — a planet is a sub-pixel dot at system scale otherwise.
const MIN_STAR_PX := 7.0
const MIN_PLANET_PX := 5.0
const MIN_MOON_PX := 2.5
## How close to a body a click counts as hitting it, beyond its drawn radius.
const HIT_SLOP_PX := 6.0
## More than this and a press-and-release is a drag (pan), not a click (select).
const CLICK_SLOP_PX := 5.0
const ORBIT_SAMPLES := 96
const INFO_WIDTH := 300.0
const ZOOM_STEP := 1.15
const FIT_MARGIN := 0.9
const LABEL_SIZE := 13
## Moons are drawn as dots on a symbol ring round their planet while the whole system is on screen:
## at that scale a moon is a hundredth of a pixel from its planet and would be inside the planet's own
## dot. Their true positions return when the map is zoomed to the planet.
const MOON_SYMBOL_GAP := 3.0

const ORBIT_COLOUR := Color(0.36, 0.44, 0.56, 0.8)
const LABEL_COLOUR := Color(0.88, 0.92, 0.97)
const STAR_COLOUR := Color(1.0, 0.9, 0.62)
## The player's marker: a small arrow pointing the way the ship is flying, in a colour nothing else on
## the map uses.
const PLAYER_PX := 7.0
const PLAYER_COLOUR := Color(0.45, 1.0, 0.78)
## **A population of small bodies — the asteroid belt, a planet's rings — is a distribution, not a
## body** (`StoichonPopulation`): it has no radius and no orbit, only an annulus of semi-major axes. The
## map draws a seeded scatter of dots in that annulus (uniform in area) and the population's name at
## its outer edge. The dot count is a drawing budget, not a count — the main belt has 1.1 million
## members — and the seed is the population's own, so the same belt draws the same dots every open.
const POPULATION_DOTS := 240
const POPULATION_DOT_PX := 1.2
const POPULATION_COLOUR := Color(0.66, 0.62, 0.56, 0.8)

const StarMapCatalogue := preload("res://addons/stoichon/navigation/star_map_catalogue.gd")
const STAR_MAP_DUST_SHADER := preload("res://addons/stoichon/navigation/star_map_dust.gdshader")
const DEFAULT_STAR_MAP_PATH := "res://addons/stoichon/sky/hyg_v44.map"
const STAR_MAP_FOV_DEG := 70.0
const STAR_MAP_MIN_ZOOM := 0.25
const STAR_MAP_MAX_ZOOM := 32.0
const STAR_MAP_MIN_PX := 1.2
const STAR_MAP_MAX_PX := 5.0
const STAR_MAP_RING_PAD := 4.0
## How many of the nearest visible in-range stars get a label. Every in-range star gets its
## dotted line; only the text is capped so a high range does not fill the map with labels.
const STAR_MAP_LABEL_BUDGET := 32
const STAR_MAP_LABEL_SIZE := 12
const STAR_MAP_LINE_COLOUR := Color(0.55, 0.75, 0.95, 0.30)
const STAR_MAP_BACKGROUND := Color(0.008, 0.010, 0.022)
## A GUESS: the dust extinction scale and the halo magnitude falloff are visual tuning; settle
## them in flight.
const STAR_MAP_EXTINCTION_LY := 80.0
const STAR_MAP_HALO_TEXTURE_SIZE := 64

var _system: StoichonSystemScene
## Where the player is — the ship's node, read on every draw so a moving ship's marker moves.
var _ship: Node3D
var _canvas: Control
var _info: VBoxContainer
var _up_button: Button
var _centre_button: Button
var _target_button: Button
var _highlight := Color(1.0, 0.9, 0.3)
var _dust: ColorRect
var _dust_material: ShaderMaterial
var _halo: Texture2D

## The planet the view is zoomed in on, or null for the whole-system view.
var _focus: StoichonSceneBody
## The body the information panel and Target are about — null means the system itself (or a
## population, see `_selected_pop`).
var _selected: StoichonSceneBody
## The population the information panel is about, if a belt or ring was clicked instead of a body —
## a population has no node, so Target is disabled while one is selected.
var _selected_pop: StoichonPopulation
var _scale := 1.0 ## pixels per metre
var _centre := Vector2.ZERO ## the world point (X–Z, metres) under the canvas centre
var _needs_fit := true
var _pressing := false
var _moved := 0.0
## The star map: first person, from the ship, looking along [_look_basis].
var _stars: Array[Dictionary] = []
var _star_view := false
var _selected_star: Dictionary = {}
var _look_basis := Basis.IDENTITY
var _star_zoom := 1.0


func configure(
	system: StoichonSystemScene, ship: Node3D = null, star_map_path := DEFAULT_STAR_MAP_PATH
) -> void:
	_system = system
	_ship = ship
	var catalogue := StarMapCatalogue.new()
	if catalogue.load_file(star_map_path):
		_stars = catalogue.stars
	else:
		_stars = []
	var chosen: Variant = StoichonSettings.get_value("markers.selected_color")
	if chosen is Color:
		_highlight = chosen as Color
	panel_size = Vector2(1120.0, 640.0)
	build_screen("Map", true)

	var row := HBoxContainer.new()
	row.name = "MapRow"
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.size_flags_vertical = Control.SIZE_EXPAND_FILL
	row.add_theme_constant_override("separation", 12)
	content.add_child(row)

	_canvas = Control.new()
	_canvas.name = "Canvas"
	_canvas.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_canvas.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_canvas.custom_minimum_size = Vector2(420.0, 300.0)
	_canvas.clip_contents = true
	_canvas.mouse_filter = Control.MOUSE_FILTER_STOP
	_canvas.draw.connect(_draw_map)
	_canvas.gui_input.connect(_on_map_input)
	row.add_child(_canvas)
	_build_star_map_dust()

	var side := PanelContainer.new()
	side.name = "Info"
	side.custom_minimum_size = Vector2(INFO_WIDTH, 0.0)
	row.add_child(side)
	var margin := MarginContainer.new()
	for edge in ["left", "top", "right", "bottom"]:
		margin.add_theme_constant_override("margin_%s" % edge, 12)
	side.add_child(margin)
	_info = VBoxContainer.new()
	_info.name = "Contents"
	_info.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_info.add_theme_constant_override("separation", 8)
	margin.add_child(_info)

	_up_button = add_button("Up", _go_up)
	_centre_button = add_button("Centre", _centre_on_player)
	_target_button = add_button("Target", _target_selected)
	add_button("Exit", func() -> void: closed.emit())


func opened() -> void:
	_focus = null
	_selected = null
	_selected_pop = null
	_star_view = false
	_selected_star = {}
	_look_basis = Basis.IDENTITY
	_star_zoom = 1.0
	if _dust != null:
		_dust.visible = false
	_needs_fit = true
	_update_buttons()
	_rebuild_info()
	_canvas.queue_redraw()


# --- the bodies and their relations ---------------------------------------------------------------

func _star() -> StoichonSceneBody:
	if _system == null:
		return null
	return _system.star()


func _planets() -> Array:
	var list: Array = []
	if _system == null:
		return list
	var star_body := _star()
	for body in _system.bodies:
		if body == null or body.content == null or body == star_body:
			continue
		if body.content.kind == StoichonSystemBody.Kind.PLANET \
				or body.content.kind == StoichonSystemBody.Kind.DWARF_PLANET:
			list.append(body)
	return list


func _moons_of(planet: StoichonSceneBody) -> Array:
	var list: Array = []
	if _system == null or planet == null:
		return list
	for body in _system.bodies:
		if body == null or body.content == null:
			continue
		if body.content.kind == StoichonSystemBody.Kind.MOON and body.parent_id == planet.id:
			list.append(body)
	return list


func _parent_of(body: StoichonSceneBody) -> StoichonSceneBody:
	if body == null or body.parent_id.is_empty() or _system == null:
		return null
	return _system.body_by_id(body.parent_id)


## Everything the current view draws: the star, the planets and their moons in the system view;
## the planet and its moons in the planet view.
func _visible_bodies() -> Array:
	var list: Array = []
	if _focus != null:
		list.append(_focus)
		list.append_array(_moons_of(_focus))
		return list
	var star_body := _star()
	if star_body != null:
		list.append(star_body)
	var planets := _planets()
	list.append_array(planets)
	for planet in planets:
		list.append_array(_moons_of(planet))
	return list


## In the system view the moons are nameless dots; the planet view names everything about the planet.
func _labelled(body: StoichonSceneBody) -> bool:
	if _focus != null:
		return true
	return body.content != null and body.content.kind != StoichonSystemBody.Kind.MOON


## **The populations this view draws** — belts round the star in the system view (the main belt), a
## planet's rings in the planet view (Saturn's C, B and A bands). A population's `parent_id` is the
## body it orbits; empty means the primary star, exactly as for a body.
func _populations() -> Array:
	var list: Array = []
	if _system == null or _system.content == null:
		return list
	var star_body := _star()
	var parent_id := ""
	if _focus == null:
		if star_body == null:
			return list
		parent_id = star_body.id
	else:
		parent_id = _focus.id
	for population in _system.content.populations:
		if population == null:
			continue
		if population.semi_major_axis.x <= 0.0 or population.semi_major_axis.y < population.semi_major_axis.x:
			continue
		var owner_id: String = population.parent_id
		if owner_id.is_empty():
			if star_body == null:
				continue
			owner_id = star_body.id
		if owner_id == parent_id:
			list.append(population)
	return list


## Where a population's annulus is centred on the plane — its parent body's position.
func _population_origin(population: StoichonPopulation) -> Vector2:
	if population == null:
		return Vector2.ZERO
	if population.parent_id.is_empty():
		var star_body := _star()
		return plane_of(star_body.position) if star_body != null else Vector2.ZERO
	var parent := _system.body_by_id(population.parent_id)
	return plane_of(parent.position) if parent != null else Vector2.ZERO


## **A population's drawn scatter**: `count` points uniform in area over its annulus, seeded from the
## population's own `seed_value` (its id when it has none) — the same belt draws the same dots every
## open.
static func population_points(
	population: StoichonPopulation, origin: Vector2, count := POPULATION_DOTS
) -> PackedVector2Array:
	var points := PackedVector2Array()
	if population == null or count <= 0:
		return points
	var inner: float = population.semi_major_axis.x
	var outer: float = population.semi_major_axis.y
	if inner <= 0.0 or outer < inner:
		return points
	var rng := RandomNumberGenerator.new()
	rng.seed = population.seed_value if population.seed_value != 0 else hash(population.id)
	for index in count:
		# **Area-uniform**: r drawn as sqrt(U(inner², outer²)) — the number per unit area is even.
		var radius := sqrt(lerpf(inner * inner, outer * outer, rng.randf()))
		var angle := rng.randf() * TAU
		points.append(origin + Vector2(cos(angle), sin(angle)) * radius)
	return points


# --- the plane, the orbit outlines, the fit -------------------------------------------------------

## The ecliptic plane seen from above: the engine's X–Z with X to the right and Z down the screen.
## (`StoichonKepler.position_at` puts ecliptic north on +Y, so this is the top-down view.)
static func plane_of(position: Vector3) -> Vector2:
	return Vector2(position.x, position.z)


## The pixels per metre that fit `reach` metres of world into half the canvas, with a margin.
static func fit_scale(reach: float, canvas_size: Vector2) -> float:
	if reach <= 0.0 or canvas_size.x <= 0.0 or canvas_size.y <= 0.0:
		return 1.0
	return minf(canvas_size.x, canvas_size.y) * 0.5 * FIT_MARGIN / reach


## **An orbit's outline in the plane**, relative to its parent's world position: the field at
## `samples` points round one period, through the same `position_at` the scene places bodies with.
## The period only sets the spacing of the samples — every point lies on the orbit's ellipse.
static func orbit_points(
	orbit: StoichonOrbit, mu: float, origin: Vector2, samples := ORBIT_SAMPLES
) -> PackedVector2Array:
	var points := PackedVector2Array()
	if orbit == null or samples < 2:
		return points
	var period := StoichonKepler.period(orbit, mu)
	if period <= 0.0:
		return points
	for index in samples + 1:
		var at := StoichonKepler.position_at(orbit, mu, period * float(index) / float(samples), 0.0)
		points.append(origin + Vector2(at.x, at.z))
	return points


func _mu(body: StoichonSceneBody) -> float:
	var parent := _parent_of(body)
	var parent_mass := 0.0
	if parent != null and parent.content != null:
		parent_mass = parent.content.mass
	var mass := 0.0
	if body != null and body.content != null:
		mass = body.content.mass
	return StoichonKepler.mu_of(parent_mass + mass)


func _view_origin() -> Vector2:
	if _focus != null:
		return plane_of(_focus.position)
	var star_body := _star()
	if star_body != null:
		return plane_of(star_body.position)
	return Vector2.ZERO


## How far out the current view reaches — the outermost member's apoapsis, or the body's own radius
## when it has no orbiting members at all.
func _view_reach() -> float:
	var members: Array = _planets() if _focus == null else _moons_of(_focus)
	var reach := 0.0
	for body in members:
		if body.content != null and body.content.orbit != null:
			var orbit: StoichonOrbit = body.content.orbit
			reach = maxf(reach, orbit.semi_major_axis * (1.0 + orbit.eccentricity))
	if reach > 0.0:
		return reach
	if _focus != null:
		return _focus.radius * 10.0
	var star_body := _star()
	return star_body.radius * 10.0 if star_body != null else 0.0


func _fit(canvas_size: Vector2) -> void:
	_centre = _view_origin()
	_scale = fit_scale(_view_reach(), canvas_size)


# --- drawing --------------------------------------------------------------------------------------

func _radius_px(body: StoichonSceneBody) -> float:
	var kind := StoichonSystemBody.Kind.MOON
	if body.content != null:
		kind = body.content.kind
	if kind == StoichonSystemBody.Kind.STAR:
		return maxf(MIN_STAR_PX, body.radius * _scale)
	if kind == StoichonSystemBody.Kind.PLANET or kind == StoichonSystemBody.Kind.DWARF_PLANET:
		return maxf(MIN_PLANET_PX, body.radius * _scale)
	return maxf(MIN_MOON_PX, body.radius * _scale)


## Where a body is drawn — its true position, except that in the system view a moon too close to its
## planet's drawn dot is pushed out to the dot's edge, so the moons are seen as dots around a planet.
func _body_point(body: StoichonSceneBody, half: Vector2) -> Vector2:
	var where := half + (plane_of(body.position) - _centre) * _scale
	if _focus == null and body.content != null \
			and body.content.kind == StoichonSystemBody.Kind.MOON:
		var parent := _parent_of(body)
		if parent != null:
			var planet := half + (plane_of(parent.position) - _centre) * _scale
			var slack := _radius_px(parent) + MOON_SYMBOL_GAP
			var offset := where - planet
			if offset.length() < slack:
				where = planet + (offset.normalized() if offset.length() > 1.0e-3 else Vector2.RIGHT) * slack
	return where


func _colour_of(body: StoichonSceneBody) -> Color:
	if body.content != null and body.content.kind == StoichonSystemBody.Kind.STAR:
		return STAR_COLOUR
	return body.color


func _draw_orbit(body: StoichonSceneBody, half: Vector2) -> void:
	if body == null or body.content == null or body.content.orbit == null:
		return
	var parent := _parent_of(body)
	var origin := plane_of(parent.position) if parent != null else Vector2.ZERO
	var world := orbit_points(body.content.orbit, _mu(body), origin)
	if world.size() < 2:
		return
	var screen := PackedVector2Array()
	screen.resize(world.size())
	for index in world.size():
		screen[index] = half + (world[index] - _centre) * _scale
	_canvas.draw_polyline(screen, ORBIT_COLOUR, 1.0, true)


func _draw_body(body: StoichonSceneBody, half: Vector2, font: Font) -> void:
	if body == null or body.content == null:
		return
	var where := _body_point(body, half)
	var radius := _radius_px(body)
	var selected := body == _selected
	if selected:
		_canvas.draw_arc(where, radius + 4.0, 0.0, TAU, 32, _highlight, 1.5, true)
	_canvas.draw_circle(where, radius, _colour_of(body))
	if _labelled(body) and font != null:
		var colour := _highlight if selected else LABEL_COLOUR
		_canvas.draw_string(
			font, where + Vector2(radius + 4.0, 4.0), body.name,
			HORIZONTAL_ALIGNMENT_LEFT, -1, LABEL_SIZE, colour
		)


func _draw_population(population: StoichonPopulation, half: Vector2, font: Font) -> void:
	var origin := _population_origin(population)
	var selected := population == _selected_pop
	var colour := _highlight if selected else POPULATION_COLOUR
	for point in population_points(population, origin):
		_canvas.draw_circle(half + (point - _centre) * _scale, POPULATION_DOT_PX, colour)
	if font == null:
		return
	# The name sits at the annulus's outer edge on the right, like a body's label beside its dot.
	var outer: float = population.semi_major_axis.y
	var label_at := half + (origin + Vector2(outer, 0.0) - _centre) * _scale + Vector2(4.0, 4.0)
	_canvas.draw_string(
		font, label_at, population.display_name, HORIZONTAL_ALIGNMENT_LEFT, -1, LABEL_SIZE,
		_highlight if selected else LABEL_COLOUR
	)


func _draw_map() -> void:
	var size := _canvas.size
	if size.x <= 0.0 or size.y <= 0.0:
		return
	if _star_view:
		_draw_star_map(size * 0.5)
		return
	if _needs_fit:
		_needs_fit = false
		_fit(size)
	var half := size * 0.5

	if _focus == null:
		for planet in _planets():
			_draw_orbit(planet, half)
	else:
		for moon in _moons_of(_focus):
			_draw_orbit(moon, half)

	var font := _canvas.get_theme_default_font()
	for population in _populations():
		_draw_population(population, half, font)
	for body in _visible_bodies():
		_draw_body(body, half, font)
	_draw_player(half)


# --- input: select, zoom, pan ---------------------------------------------------------------------

func _on_map_input(event: InputEvent) -> void:
	if _star_view:
		_on_star_input(event)
		return
	if event is InputEventMouseButton:
		var button := event as InputEventMouseButton
		if button.button_index == MOUSE_BUTTON_WHEEL_UP and button.pressed:
			_zoom_at(button.position, ZOOM_STEP)
			_canvas.accept_event()
		elif button.button_index == MOUSE_BUTTON_WHEEL_DOWN and button.pressed:
			_zoom_at(button.position, 1.0 / ZOOM_STEP)
			_canvas.accept_event()
		elif button.button_index == MOUSE_BUTTON_LEFT:
			if button.pressed:
				_pressing = true
				_moved = 0.0
			else:
				var clicked := _pressing and _moved < CLICK_SLOP_PX
				_pressing = false
				if clicked:
					_click_at(button.position)
			_canvas.accept_event()
	elif event is InputEventMouseMotion and _pressing:
		var motion := event as InputEventMouseMotion
		_moved += motion.relative.length()
		if _moved >= CLICK_SLOP_PX:
			_centre -= motion.relative / maxf(_scale, 1.0e-18)
			_canvas.queue_redraw()
		_canvas.accept_event()


## The star map's own input: wheel zooms, a click selects a star; no panning and no translation.
func _on_star_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var button := event as InputEventMouseButton
		if button.button_index == MOUSE_BUTTON_WHEEL_UP and button.pressed:
			_star_zoom = clampf(_star_zoom * ZOOM_STEP, STAR_MAP_MIN_ZOOM, STAR_MAP_MAX_ZOOM)
			_canvas.queue_redraw()
			_canvas.accept_event()
		elif button.button_index == MOUSE_BUTTON_WHEEL_DOWN and button.pressed:
			_star_zoom = clampf(_star_zoom / ZOOM_STEP, STAR_MAP_MIN_ZOOM, STAR_MAP_MAX_ZOOM)
			_canvas.queue_redraw()
			_canvas.accept_event()
		elif button.button_index == MOUSE_BUTTON_LEFT:
			if button.pressed:
				_pressing = true
				_moved = 0.0
			else:
				var clicked := _pressing and _moved < CLICK_SLOP_PX
				_pressing = false
				if clicked:
					_click_at(button.position)
			_canvas.accept_event()
	elif event is InputEventMouseMotion and _pressing:
		_moved += (event as InputEventMouseMotion).relative.length()
		_canvas.accept_event()


## Zoom about the cursor: the world point under it stays where it is.
func _zoom_at(position: Vector2, factor: float) -> void:
	var half := _canvas.size * 0.5
	var before := _centre + (position - half) / maxf(_scale, 1.0e-18)
	_scale = maxf(_scale * factor, 1.0e-18)
	_centre = before - (position - half) / _scale
	_canvas.queue_redraw()


## The body nearest the click, within its drawn radius plus the slop; null for empty space.
##
## **In the system view the moons are dots, not choices.** They sit on a symbol ring round their planet,
## so a click anywhere on that cluster is the planet — which zooms to the planet view, where the moons
## are named and selectable. Letting a dot steal the click cost Evert the Earth: the ship was near it,
## a moon dot sat over the planet's own, and the click selected the moon instead (2026-12-18).
func _body_at(position: Vector2) -> StoichonSceneBody:
	var half := _canvas.size * 0.5
	var best: StoichonSceneBody = null
	var best_distance := INF
	for body in _visible_bodies():
		if _focus == null and body.content != null \
				and body.content.kind == StoichonSystemBody.Kind.MOON:
			continue
		var where := _body_point(body, half)
		var reach := _radius_px(body) + HIT_SLOP_PX
		var distance := where.distance_to(position)
		if distance <= reach and distance < best_distance:
			best_distance = distance
			best = body
	return best


## **The population whose annulus the click falls in**, if any — the belt is a ring of space, so a
## click anywhere between its inner and outer semi-major axis is the belt. A body under the click wins
## (see `_click_at`), so a planet in the middle of its rings is still the planet.
func _population_at(position: Vector2) -> StoichonPopulation:
	var half := _canvas.size * 0.5
	var world := _centre + (position - half) / maxf(_scale, 1.0e-18)
	for population in _populations():
		var offset := world - _population_origin(population)
		var radius := offset.length()
		if radius >= population.semi_major_axis.x and radius <= population.semi_major_axis.y:
			return population
	return null


func _click_at(position: Vector2) -> void:
	if _star_view:
		var star := _star_at(position)
		if star.is_empty():
			_leave_star_view()
			return
		_selected_star = star
		_selected = null
		_selected_pop = null
		_update_buttons()
		_rebuild_info()
		_canvas.queue_redraw()
		return
	var body := _body_at(position)
	if body == null:
		var population := _population_at(position)
		if population != null:
			_selected = null
			_selected_pop = population
			_update_buttons()
			_rebuild_info()
			_canvas.queue_redraw()
			return
		if _focus != null:
			_go_up()
		else:
			_selected = null
			_selected_pop = null
			_update_buttons()
			_rebuild_info()
			_canvas.queue_redraw()
		return
	_selected = body
	_selected_pop = null
	if _focus == null and body.content != null \
			and (body.content.kind == StoichonSystemBody.Kind.PLANET
				or body.content.kind == StoichonSystemBody.Kind.DWARF_PLANET):
		_focus = body
		_needs_fit = true
	_update_buttons()
	_rebuild_info()
	_canvas.queue_redraw()


## Up one level: planet view → system view → the star map. The star map is the top level.
func _go_up() -> void:
	if _star_view:
		return
	if _focus != null:
		_focus = null
		_selected = null
		_selected_pop = null
		_needs_fit = true
		_update_buttons()
		_rebuild_info()
		_canvas.queue_redraw()
		return
	_star_view = true
	_focus = null
	_selected = null
	_selected_pop = null
	_selected_star = {}
	_needs_fit = false
	_look_basis = (
		_ship.global_transform.basis.orthonormalized() if _ship != null else Basis.IDENTITY
	)
	_star_zoom = 1.0
	if _dust != null:
		_dust.visible = true
	_sync_star_dust()
	_update_buttons()
	_rebuild_info()
	_canvas.queue_redraw()


## Leave the star map for the system view — an empty click in the star map.
func _leave_star_view() -> void:
	_star_view = false
	_pressing = false
	if _dust != null:
		_dust.visible = false
	_selected_star = {}
	_selected = null
	_selected_pop = null
	_focus = null
	_needs_fit = true
	_update_buttons()
	_rebuild_info()
	_canvas.queue_redraw()


## **The player's place on the plane**, in the system frame — the frame `body.position` is in, so
## the marker and the bodies it is drawn among cannot be a frame apart.
func _player_plane() -> Vector2:
	if _ship == null:
		return Vector2.ZERO
	var where: Vector3 = _ship.global_position
	if _system != null and _system.system_frame != null:
		where = _system.system_frame.to_local(where)
	return plane_of(where)


## The way the ship is pointing, projected on the plane — the marker's own arrow direction.
func _player_heading() -> Vector2:
	if _ship == null:
		return Vector2(0.0, -1.0)
	var forward: Vector3 = -(_ship.global_transform.basis.z)
	if _system != null and _system.system_frame != null:
		forward = _system.system_frame.global_transform.basis.inverse() * forward
	var heading := Vector2(forward.x, forward.z)
	if heading.length() < 1.0e-6:
		return Vector2(0.0, -1.0)
	return heading.normalized()


## **Centre on the player** at the current zoom — the view pans to where the ship is and the scale
## is left alone; the level does not change.
func _centre_on_player() -> void:
	if _ship == null:
		return
	if _star_view:
		_look_basis = _ship.global_transform.basis.orthonormalized()
		_sync_star_dust()
		_canvas.queue_redraw()
		return
	_centre = _player_plane()
	_canvas.queue_redraw()


## The arrow for the player's marker: the triangle at `where` pointing along `heading`.
static func marker_points(where: Vector2, heading: Vector2, size := PLAYER_PX) -> PackedVector2Array:
	var forward := heading.normalized() if heading.length() > 1.0e-6 else Vector2(0.0, -1.0)
	var side := Vector2(-forward.y, forward.x)
	return PackedVector2Array([
		where + forward * size,
		where - forward * size * 0.7 + side * size * 0.7,
		where - forward * size * 0.7 - side * size * 0.7,
	])


func _draw_player(half: Vector2) -> void:
	if _ship == null:
		return
	var where := half + (_player_plane() - _centre) * _scale
	_canvas.draw_colored_polygon(marker_points(where, _player_heading()), PLAYER_COLOUR)


## --- the star map: first-person, from the ship ------------------------------------------------

func in_star_view() -> bool:
	return _star_view


## Whether the pointer is dragging the star view with the left button. A click that never passes
## the slop stays a click, and bare pointer movement over the map does nothing.
func is_star_dragging() -> bool:
	return _star_view and _pressing and _moved >= CLICK_SLOP_PX


## Rotate the map view with the ship's own look controls. The ship is paused and does not move.
func look(pitch: float, yaw: float, roll: float) -> void:
	if not _star_view or (pitch == 0.0 and yaw == 0.0 and roll == 0.0):
		return
	if pitch != 0.0:
		_look_basis = _look_basis * Basis(Vector3.RIGHT, pitch)
	if yaw != 0.0:
		_look_basis = _look_basis * Basis(Vector3.UP, -yaw)
	if roll != 0.0:
		_look_basis = _look_basis * Basis(Vector3.BACK, -roll)
	_look_basis = _look_basis.orthonormalized()
	_sync_star_dust()
	_canvas.queue_redraw()


func _build_star_map_dust() -> void:
	_dust = ColorRect.new()
	_dust.name = "Dust"
	_dust.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_dust.show_behind_parent = true
	_dust.visible = false
	_canvas.add_child(_dust)
	_dust.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_dust_material = ShaderMaterial.new()
	_dust_material.shader = STAR_MAP_DUST_SHADER
	_dust_material.set_shader_parameter(
		"base_colour",
		Vector3(STAR_MAP_BACKGROUND.r, STAR_MAP_BACKGROUND.g, STAR_MAP_BACKGROUND.b)
	)
	_dust.material = _dust_material

	var gradient := Gradient.new()
	gradient.offsets = PackedFloat32Array([0.0, 1.0])
	gradient.colors = PackedColorArray([Color(1.0, 1.0, 1.0, 1.0), Color(1.0, 1.0, 1.0, 0.0)])
	var halo := GradientTexture2D.new()
	halo.gradient = gradient
	halo.fill = GradientTexture2D.FILL_RADIAL
	halo.fill_from = Vector2(0.5, 0.5)
	halo.fill_to = Vector2(1.0, 0.5)
	halo.width = STAR_MAP_HALO_TEXTURE_SIZE
	halo.height = STAR_MAP_HALO_TEXTURE_SIZE
	_halo = halo


func _sync_star_dust() -> void:
	if _dust_material == null or _canvas == null:
		return
	_dust_material.set_shader_parameter("view_right", _look_basis.x)
	_dust_material.set_shader_parameter("view_up", _look_basis.y)
	_dust_material.set_shader_parameter("view_forward", -_look_basis.z)
	_dust_material.set_shader_parameter(
		"aspect", _canvas.size.x / maxf(_canvas.size.y, 1.0)
	)
	_dust_material.set_shader_parameter(
		"tan_half_fov", tan(deg_to_rad(STAR_MAP_FOV_DEG * 0.5))
	)
	_dust_material.set_shader_parameter("zoom", _star_zoom)


func _jump_range_ly() -> float:
	var value: Variant = StoichonSettings.get_value("navigation.jump_range_ly")
	return float(value) if value != null else 7.0


static func star_in_range(star: Dictionary, range_ly: float) -> bool:
	return float(star.get("distance_ly", INF)) <= range_ly


static func format_light_years(ly: float) -> String:
	return StoichonMarkers.format_light_years(ly)


static func star_colour(colour_index: float) -> Color:
	if colour_index < 0.3:
		return Color(0.78, 0.86, 1.0)
	if colour_index > 0.9:
		return Color(1.0, 0.80, 0.58)
	return Color(1.0, 0.95, 0.86)


static func star_radius(magnitude: float) -> float:
	return clampf(3.2 - magnitude * 0.45, STAR_MAP_MIN_PX, STAR_MAP_MAX_PX)


static func star_extinction(distance_ly: float) -> float:
	return exp(-maxf(distance_ly, 0.0) / STAR_MAP_EXTINCTION_LY)


static func star_halo(magnitude: float) -> float:
	return clampf((4.5 - magnitude) / 5.0, 0.0, 1.0)


func _ship_position_ly() -> Vector3:
	if _ship == null:
		return Vector3.ZERO
	return _ship.global_position / StoichonMarkers.LIGHT_YEAR_METRES


## Where a star projects on the canvas, or `Vector2.INF` when it is behind the ship.
func _star_screen_point(star: Dictionary, half: Vector2) -> Vector2:
	var focal := half.y / tan(deg_to_rad(STAR_MAP_FOV_DEG * 0.5)) * _star_zoom
	return _project_star(star, half, _look_basis.inverse(), focal, _ship_position_ly())


static func _star_local(star: Dictionary, inverse_basis: Basis, ship_ly: Vector3) -> Vector3:
	var direction: Vector3 = star["direction"]
	return inverse_basis * (direction * float(star["distance_ly"]) - ship_ly)


static func _project_local(local: Vector3, half: Vector2, focal: float) -> Vector2:
	if local.z >= -1.0e-9:
		return Vector2.INF
	return half + Vector2(local.x / -local.z, -local.y / -local.z) * focal


static func _project_star(
	star: Dictionary, half: Vector2, inverse_basis: Basis, focal: float, ship_ly: Vector3
) -> Vector2:
	return _project_local(_star_local(star, inverse_basis, ship_ly), half, focal)


static func _screen_direction_of(local: Vector3) -> Vector2:
	var direction := Vector2(local.x, -local.y)
	if direction.length_squared() < 1.0e-12:
		return Vector2(0.0, -1.0)
	return direction.normalized()


## The end of an in-range star's dotted line: the star itself when it is on the canvas, otherwise
## the point where that direction leaves the canvas. A star behind the camera still points the
## way to turn.
static func _line_endpoint(local: Vector3, half: Vector2, size: Vector2, focal: float) -> Vector2:
	var point := _project_local(local, half, focal)
	if point != Vector2.INF and Rect2(Vector2.ZERO, size).has_point(point):
		return point
	var far := half + _screen_direction_of(local) * 1.0e6
	return StoichonMarkers.clamp_to_edge(far, size, 0.0)


func _star_entries(half: Vector2) -> Array:
	var entries: Array = []
	var range_ly := _jump_range_ly()
	var inverse_basis := _look_basis.inverse()
	var focal := half.y / tan(deg_to_rad(STAR_MAP_FOV_DEG * 0.5)) * _star_zoom
	var ship_ly := _ship_position_ly()
	for star in _stars:
		var point := _project_star(star, half, inverse_basis, focal, ship_ly)
		if point == Vector2.INF:
			continue
		entries.append({
			"star": star,
			"point": point,
			"in_range": star_in_range(star, range_ly),
		})
	return entries


func _star_at(position: Vector2) -> Dictionary:
	var half := _canvas.size * 0.5
	var best: Dictionary = {}
	var best_distance := INF
	for entry in _star_entries(half):
		var point: Vector2 = entry["point"]
		var star: Dictionary = entry["star"]
		var reach := star_radius(float(star["magnitude"])) + HIT_SLOP_PX
		var distance := point.distance_to(position)
		if distance <= reach and distance < best_distance:
			best_distance = distance
			best = star
	return best


func _draw_star_map(half: Vector2) -> void:
	_sync_star_dust()
	var size := _canvas.size
	var font := _canvas.get_theme_default_font()
	var selected_id := int(_selected_star.get("id", -1))
	var bounds := Rect2(Vector2.ZERO, size)
	var range_ly := _jump_range_ly()
	var inverse_basis := _look_basis.inverse()
	var focal := half.y / tan(deg_to_rad(STAR_MAP_FOV_DEG * 0.5)) * _star_zoom
	var ship_ly := _ship_position_ly()
	var labels_used := 0
	for star in _stars:
		var local := _star_local(star, inverse_basis, ship_ly)
		var in_range := star_in_range(star, range_ly)
		if in_range:
			_canvas.draw_dashed_line(
				half, _line_endpoint(local, half, size, focal),
				STAR_MAP_LINE_COLOUR, 1.0, 4.0, true, true
			)
		var point := _project_local(local, half, focal)
		if point == Vector2.INF or not bounds.has_point(point):
			continue
		var colour := star_colour(float(star["colour_index"]))
		var extinction := star_extinction(float(star["distance_ly"]))
		var bright := Color(
			colour.r * extinction, colour.g * extinction, colour.b * extinction, 1.0
		)
		var radius := star_radius(float(star["magnitude"]))
		var halo := star_halo(float(star["magnitude"]))
		if halo > 0.0 and _halo != null:
			var halo_radius := radius * (2.0 + 3.0 * halo)
			_canvas.draw_texture_rect(
				_halo,
				Rect2(
					point - Vector2(halo_radius, halo_radius),
					Vector2(halo_radius * 2.0, halo_radius * 2.0)
				),
				false,
				Color(colour.r, colour.g, colour.b, 0.28 * halo * extinction)
			)
		var selected := int(star.get("id", -1)) == selected_id
		if selected:
			_canvas.draw_arc(
				point, radius + STAR_MAP_RING_PAD, 0.0, TAU, 24, _highlight, 1.5, true
			)
		_canvas.draw_circle(point, radius, bright)
		var labelled := selected or (in_range and labels_used < STAR_MAP_LABEL_BUDGET)
		if labelled and not selected:
			labels_used += 1
		if font != null and labelled:
			var label_colour := _highlight if selected else LABEL_COLOUR
			var text := "%s  %s" % [
				String(star["name"]), format_light_years(float(star["distance_ly"]))
			]
			_canvas.draw_string(
				font, point + Vector2(radius + 4.0, 4.0), text,
				HORIZONTAL_ALIGNMENT_LEFT, -1, STAR_MAP_LABEL_SIZE, label_colour
			)
	_canvas.draw_arc(half, 6.0, 0.0, TAU, 24, PLAYER_COLOUR, 1.5, true)


func _target_selected() -> void:
	if not _selected_star.is_empty():
		star_target_requested.emit(_selected_star)
		return
	if _selected == null or _selected.node == null:
		return
	target_requested.emit(_selected.node)


func _update_buttons() -> void:
	if _up_button != null:
		_up_button.disabled = _star_view
	if _centre_button != null:
		_centre_button.disabled = _ship == null
	if _target_button != null:
		_target_button.disabled = _selected == null and _selected_star.is_empty()


# --- the information panel ------------------------------------------------------------------------

func _rebuild_info() -> void:
	if _info == null:
		return
	for child in _info.get_children():
		child.free()
	var heading := Label.new()
	heading.name = "Heading"
	heading.add_theme_font_size_override("font_size", 18)
	heading.text = _info_title()
	_info.add_child(heading)

	var grid := GridContainer.new()
	grid.name = "Rows"
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 12)
	grid.add_theme_constant_override("v_separation", 6)
	_info.add_child(grid)
	for row in _info_rows():
		var key := Label.new()
		key.text = String(row[0])
		key.modulate = Color(0.72, 0.78, 0.86)
		grid.add_child(key)
		var value := Label.new()
		value.text = String(row[1])
		value.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		value.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		grid.add_child(value)


func _info_title() -> String:
	if _star_view:
		if not _selected_star.is_empty():
			return String(_selected_star["name"])
		return "Star Map"
	if _selected_pop != null:
		return _selected_pop.display_name
	if _selected != null:
		return _selected.name
	if _system != null and _system.content != null:
		return _system.content.system_name()
	return "System"


func _info_rows() -> Array:
	if _star_view:
		if not _selected_star.is_empty():
			return _star_rows(_selected_star)
		return _star_map_rows()
	if _selected_pop != null:
		return _population_rows(_selected_pop)
	if _selected != null:
		return _body_rows(_selected)
	return _system_rows()


func _star_map_rows() -> Array:
	var rows: Array = [
		["Jump range", format_light_years(_jump_range_ly())],
		["Stars", StoichonWorldTime.grouped(_stars.size())],
	]
	if _stars.is_empty():
		rows.append(["Catalogue", "not built — run tools/build_star_catalogue.py"])
	return rows


func _star_rows(star: Dictionary) -> Array:
	var range_ly := _jump_range_ly()
	var rows: Array = [
		["Kind", "Star"],
		["Distance", format_light_years(float(star["distance_ly"]))],
		["Magnitude", "%.2f" % float(star["magnitude"])],
		["Colour index", "%.2f" % float(star["colour_index"])],
		["Jump range", "in range" if star_in_range(star, range_ly) else "out of range"],
	]
	return rows


func _population_rows(population: StoichonPopulation) -> Array:
	var rows: Array = []
	rows.append(["Kind", "Ring" if population.particle_count > 0 else "Asteroid belt"])
	var inner: float = population.semi_major_axis.x
	var outer: float = population.semi_major_axis.y
	if outer >= 1.0e10:
		rows.append(["Extent", "%.2f – %.2f AU" % [
			inner / 1.495978707e11, outer / 1.495978707e11
		]])
	else:
		rows.append(["Extent", "%s – %s" % [format_kilometres(inner), format_kilometres(outer)]])
	rows.append(["Objects", "%s at ≥ %s" % [
		StoichonWorldTime.grouped(population.count), format_length(population.reference_size)
	]])
	rows.append(["Inclination", "%.1f°" % population.inclination])
	rows.append(["Composition", shares_text(population.composition)])
	return rows


func _system_rows() -> Array:
	var rows: Array = []
	if _system == null or _system.content == null:
		return rows
	var content := _system.content
	rows.append(["Age", format_age(content.age)])
	var star_body := _star()
	if star_body != null and star_body.content != null:
		var star := star_body.content
		rows.append(["Most common", composition_text(star)])
		rows.append(["Star radius", format_kilometres(star.radius)])
		rows.append(["Star mass", format_mass(star.mass)])
	return rows


func _body_rows(body: StoichonSceneBody) -> Array:
	var rows: Array = []
	if body == null or body.content == null:
		return rows
	var content := body.content
	rows.append(["Kind", content.kind_name().capitalize()])
	rows.append(["Radius", format_kilometres(content.radius)])
	rows.append(["Mass", format_mass(content.mass)])
	rows.append(["Surface gravity", "%.2f m/s²" % StoichonAtmosphereModel.surface_gravity(content)])
	if content.orbit != null:
		rows.append(["Distance", format_distance(content.orbit.semi_major_axis)])
		rows.append(["Orbital period", format_period(StoichonKepler.period(content.orbit, _mu(body)))])
	if content.atmosphere != null:
		rows.append(["Atmosphere", format_pressure(content.atmosphere.surface_pressure)])
	else:
		rows.append(["Atmosphere", "none"])
	return rows


# --- formatting -----------------------------------------------------------------------------------

## A body's most common constituents, from its layers' own compositions: its three largest entries.
## The star's composition is what the system view shows, because it is 99.87 % of Sol's mass.
static func composition_text(content: StoichonSystemBody, count := 3) -> String:
	if content == null:
		return "--"
	var shares: Dictionary = {}
	for layer in content.layers:
		for name in layer.composition:
			shares[name] = float(shares.get(name, 0.0)) + float(layer.composition[name])
	return shares_text(shares, count)


## The same text from a bare composition dictionary — a population has no layers, its composition IS
## the dictionary.
static func shares_text(shares: Dictionary, count := 3) -> String:
	var names: Array = shares.keys()
	names.sort_custom(func(a, b): return float(shares[a]) > float(shares[b]))
	var parts: Array = []
	for index in mini(count, names.size()):
		var share: float = shares[names[index]]
		var percent := ("%.0f%%" % (share * 100.0)) if share >= 0.1 else ("%.1f%%" % (share * 100.0))
		parts.append("%s %s" % [String(names[index]).capitalize(), percent])
	return ", ".join(parts)


static func format_age(years: float) -> String:
	if years <= 0.0:
		return "unknown"
	if years >= 1.0e9:
		return "%.2f Gyr" % (years / 1.0e9)
	if years >= 1.0e6:
		return "%.0f Myr" % (years / 1.0e6)
	return "%.0f years" % years


static func format_period(seconds: float) -> String:
	if seconds <= 0.0:
		return "--"
	if seconds >= 3.15576e7:
		return "%.2f years" % (seconds / 3.15576e7)
	if seconds >= 86400.0:
		return "%.2f days" % (seconds / 86400.0)
	return "%.1f hours" % (seconds / 3600.0)


static func format_pressure(pascals: float) -> String:
	if pascals >= 1.0e3:
		return "%.1f kPa" % (pascals / 1.0e3)
	return "%.1f Pa" % pascals


static func format_kilometres(metres: float) -> String:
	return "%s km" % StoichonWorldTime.grouped(roundi(metres / 1000.0))


## A length in metres or kilometres — a fragment's reference size is 100 m for Saturn's rings and 1 km
## for the main belt, and "0 km" would be a lie about the first.
static func format_length(metres: float) -> String:
	if metres >= 1000.0:
		return format_kilometres(metres)
	return "%.0f m" % metres


## Scientific, because a moon and a star differ by thirty orders. `%e` is not GDScript's format
## character — a runtime error rather than a surprise — so the mantissa and exponent are scaled here.
static func format_mass(kg: float) -> String:
	if kg <= 0.0:
		return "--"
	var exponent := int(floor(log(kg) / log(10.0)))
	var mantissa := kg / pow(10.0, float(exponent))
	return "%.2f × 10^%d kg" % [mantissa, exponent]


## AU for a planet's orbit, kilometres for a moon's.
static func format_distance(metres: float) -> String:
	if metres >= 1.0e10:
		return "%.2f AU" % (metres / 1.495978707e11)
	return format_kilometres(metres)
