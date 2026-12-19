extends RefCounted
## The map screen — the solar system from above the ecliptic, a planet with its moons, the
## information panel and the Target action.
##
## Headless: the plane arithmetic, the orbit outlines against their own orbital elements, the
## selection state machine and the text the panel shows. Never a picture.

const Map := preload("res://addons/stoichon/navigation/map_screen.gd")
const StarMapCatalogue := preload("res://addons/stoichon/navigation/star_map_catalogue.gd")
const MainGame := preload("res://game/main.gd")
const Ui := preload("res://tests/ui_fixture.gd")

const CANVAS := Vector2(600.0, 400.0)


func run(h, root: Node) -> void:
	print("  map")
	_test_the_plane_arithmetic(h)
	var sol: StoichonSolarSystem = h.sol()
	h.check(sol != null, "Sol loads")
	if sol == null:
		return
	_test_the_orbits(h, sol)
	_test_the_formatting(h, sol)
	_test_star_target_math(h)
	_test_star_map_catalogue(h)
	var scene := StoichonSystemScene.from_content(sol)
	scene.build(root)
	_test_the_screen(h, root, scene)
	_test_zoom_and_pan(h, root, scene)
	_test_target(h, root, scene)
	_test_the_player(h, root, scene)
	_test_the_belt(h, root, scene, sol)
	_test_star_map(h, root, scene)
	scene.container.free()


func _body(sol: StoichonSolarSystem, id: String) -> StoichonSystemBody:
	for body in sol.bodies:
		if body.id == id:
			return body
	return null


func _population(sol: StoichonSolarSystem, id: String) -> StoichonPopulation:
	for population in sol.populations:
		if population.id == id:
			return population
	return null


func _test_the_plane_arithmetic(h) -> void:
	h.check(Map.plane_of(Vector3(3.0, 7.0, -2.0)) == Vector2(3.0, -2.0),
		"the map is the X–Z plane from above: X right, Z down")
	var scale := Map.fit_scale(1000.0, CANVAS)
	h.check_near(scale * 1000.0, 200.0 * Map.FIT_MARGIN,
		"a reach of 1000 m fills the short side of a 600×400 canvas, less the margin", 1.0e-9)
	h.check(Map.fit_scale(0.0, CANVAS) == 1.0,
		"a zero reach is a safe 1 px/m rather than a division")


func _test_the_orbits(h, sol: StoichonSolarSystem) -> void:
	var earth := _body(sol, "planet:earth")
	var star := sol.star()
	h.check(earth != null and star != null and earth.orbit != null, "Earth orbits the star")
	if earth == null or star == null or earth.orbit == null:
		return
	var mu := StoichonKepler.mu_of(star.mass + earth.mass)
	var points := Map.orbit_points(earth.orbit, mu, Vector2.ZERO)
	h.check(points.size() > 2, "Earth's orbit is an outline of %d points" % points.size())
	h.check(points[0].distance_to(points[points.size() - 1]) < 1.0,
		"that closes on its own start (%.3f m)" % points[0].distance_to(points[points.size() - 1]))
	var near := INF
	var far := 0.0
	for point in points:
		near = minf(near, point.length())
		far = maxf(far, point.length())
	var a: float = earth.orbit.semi_major_axis
	var e: float = earth.orbit.eccentricity
	h.check_near(near, a * (1.0 - e), "nearest to the star is the periapsis a(1−e)", a * 1.0e-3)
	h.check_near(far, a * (1.0 + e), "and farthest the apoapsis a(1+e)", a * 1.0e-3)

	# An orbit is drawn around its PARENT's position, so a moon's ellipse is centred on the planet.
	var moon := _body(sol, "moon:luna")
	h.check(moon != null and moon.orbit != null, "Luna orbits Earth")
	if moon != null and moon.orbit != null:
		var moon_mu := StoichonKepler.mu_of(earth.mass + moon.mass)
		var origin := Vector2(123.0, -45.0)
		var moon_points := Map.orbit_points(moon.orbit, moon_mu, origin)
		var moon_near := INF
		var moon_far := 0.0
		for point in moon_points:
			moon_near = minf(moon_near, point.distance_to(origin))
			moon_far = maxf(moon_far, point.distance_to(origin))
		var ma: float = moon.orbit.semi_major_axis
		var me: float = moon.orbit.eccentricity
		h.check_near(moon_near, ma * (1.0 - me), "and Luna's ellipse is centred on Earth's position",
			ma * 1.0e-3)
		h.check_near(moon_far, ma * (1.0 + me), "reaching its own apoapsis from that origin",
			ma * 1.0e-3)


func _test_the_formatting(h, sol: StoichonSolarSystem) -> void:
	h.check(Map.format_age(4.6e9) == "4.60 Gyr", "an age reads in gigayears (%s)" % Map.format_age(4.6e9))
	h.check(Map.format_age(0.0) == "unknown", "a system with no age says unknown")
	h.check(Map.format_kilometres(6371000.0) == "6,371 km",
		"a radius reads in grouped kilometres (%s)" % Map.format_kilometres(6371000.0))
	h.check(Map.format_mass(5.9722e24) == "5.97 × 10^24 kg",
		"a mass reads in scientific notation, since GDScript has no %%e (%s)" % Map.format_mass(5.9722e24))
	h.check(Map.format_distance(1.495978707e11) == "1.00 AU",
		"a planet's distance reads in AU (%s)" % Map.format_distance(1.495978707e11))
	h.check(Map.format_distance(384400000.0) == "384,400 km",
		"and a moon's in kilometres (%s)" % Map.format_distance(384400000.0))
	var earth := _body(sol, "planet:earth")
	h.check(earth != null, "Earth is authored")
	if earth != null and earth.orbit != null:
		var mu := StoichonKepler.mu_of(sol.star().mass + earth.mass)
		var period := StoichonKepler.period(earth.orbit, mu)
		h.check(Map.format_period(period) == "1.00 years",
			"an orbital period reads in years (%s)" % Map.format_period(period))
	h.check(Map.format_pressure(101325.0) == "101.3 kPa",
		"surface pressure reads in kilopascals (%s)" % Map.format_pressure(101325.0))
	var star := sol.star()
	var elements := Map.composition_text(star)
	h.check(elements.contains("Hydrogen") and elements.contains("Helium"),
		"the star's most common elements come from its own layers (%s)" % elements)


func _map(
	layer: CanvasLayer, scene: StoichonSystemScene, ship: Node3D = null,
	star_map_path := ""
) -> StoichonMapScreen:
	var map := Map.new()
	if star_map_path.is_empty():
		map.configure(scene, ship)
	else:
		map.configure(scene, ship, star_map_path)
	layer.add_child(map)
	map.opened()
	# Layout has not run in the headless suite: give the canvas a size and fit by hand.
	map._canvas.size = CANVAS
	map._fit(CANVAS)
	return map


func _test_the_screen(h, root: Node, scene: StoichonSystemScene) -> void:
	var layer := CanvasLayer.new()
	root.add_child(layer)
	var map := _map(layer, scene)

	var panel := map.get_node("Panel") as Control
	h.check(
		panel != null and is_zero_approx(panel.anchor_left) and is_equal_approx(panel.anchor_right, 1.0)
			and is_zero_approx(panel.anchor_top) and is_equal_approx(panel.anchor_bottom, 1.0),
		"the map's panel fills the window, not a centred box"
	)
	var labels: Array = []
	for button in map.actions.get_children():
		labels.append(String(button.text))
	h.check(labels == ["Up", "Centre", "Target", "Exit"],
		"the map has Up, Centre, Target and Exit (%s)" % str(labels))
	var up: Button = Ui.buttons(map, "Up")[0]
	var target: Button = Ui.buttons(map, "Target")[0]
	h.check(not up.disabled, "Up at the system view enters the star map")
	h.check(Ui.buttons(map, "Centre")[0].disabled,
		"Centre is disabled when there is no ship to centre on")
	h.check(target.disabled, "Target is disabled with nothing selected")
	h.check(Ui.shows(map, "Sol"), "the system's name heads the information panel")
	h.check(Ui.shows(map, "4.60 Gyr"), "with its age")
	h.check(Ui.shows(map, "Hydrogen"), "and its most common elements")

	var earth := scene.body_by_id("planet:earth")
	var luna := scene.body_by_id("moon:luna")
	h.check(earth != null and luna != null, "the scene has Earth and Luna")
	if earth == null or luna == null:
		layer.free()
		return
	var half := CANVAS * 0.5
	h.check(not map._labelled(luna), "in the system view a moon is a nameless dot")
	h.check(map._labelled(earth), "while a planet is named")
	h.check(map._body_at(map._body_point(luna, half)) != luna,
		"and the moon's dot is not a click target there — a click on the cluster is the planet")

	map._click_at(map._body_point(earth, half))
	h.check(map._focus == earth and map._selected == earth,
		"clicking Earth zooms to it and selects it")
	h.check(not up.disabled and not target.disabled, "which enables Up and Target")
	h.check(Ui.shows(map, "Earth"), "and the panel swaps to the planet")
	h.check(Ui.shows(map, "6,371 km") and Ui.shows(map, "1.00 AU") and Ui.shows(map, "101.3 kPa"),
		"with its radius, distance and atmosphere")
	h.check(map._labelled(luna), "in the planet view Luna is named")

	map._fit(CANVAS)
	map._click_at(map._body_point(luna, half))
	h.check(map._selected == luna, "clicking Luna selects the moon")
	h.check(map._focus == earth, "while the view stays on Earth")
	h.check(Ui.shows(map, "Luna") and Ui.shows(map, "384,400 km"),
		"and the panel swaps to the moon, with its distance from Earth")

	up.pressed.emit()
	h.check(map._focus == null and map._selected == null,
		"Up goes back to the system view and clears the selection")
	h.check(Ui.shows(map, "4.60 Gyr"), "so the panel shows the system again")
	layer.free()


func _test_zoom_and_pan(h, root: Node, scene: StoichonSystemScene) -> void:
	var layer := CanvasLayer.new()
	root.add_child(layer)
	var map := _map(layer, scene)
	var half := CANVAS * 0.5
	var scale_before := map._scale

	# Zooming at the centre keeps the centre and doubles the scale.
	map._zoom_at(half, 2.0)
	h.check_near(map._scale, scale_before * 2.0, "zooming in doubles the scale at twice a step", scale_before * 0.001)
	h.check(map._centre.distance_to(map._view_origin()) < 1.0, "and the view's centre stays put")

	# Zooming at the cursor keeps the world point under it.
	var cursor := half + Vector2(80.0, 40.0)
	var under_before := map._centre + (cursor - half) / map._scale
	map._zoom_at(cursor, 2.0)
	var under_after := map._centre + (cursor - half) / map._scale
	h.check(under_before.distance_to(under_after) < 1.0,
		"zooming at the cursor keeps the world point under it (%.3f m off)" % under_before.distance_to(under_after))

	# The wheel goes through the same handler as a finger on the wheel.
	var wheel := InputEventMouseButton.new()
	wheel.button_index = MOUSE_BUTTON_WHEEL_UP
	wheel.pressed = true
	wheel.position = cursor
	var before_wheel := map._scale
	map._on_map_input(wheel)
	h.check_near(map._scale, before_wheel * Map.ZOOM_STEP, "a wheel notch zooms by the step", before_wheel * 0.001)

	# Press, drag and release: pans and does NOT select; a press and release without movement selects.
	map._fit(CANVAS)
	var earth := scene.body_by_id("planet:earth")
	var centre_before := map._centre
	var press := InputEventMouseButton.new()
	press.button_index = MOUSE_BUTTON_LEFT
	press.pressed = true
	press.position = Vector2(50.0, 50.0)
	map._on_map_input(press)
	var motion := InputEventMouseMotion.new()
	motion.relative = Vector2(30.0, 0.0)
	map._on_map_input(motion)
	var release := InputEventMouseButton.new()
	release.button_index = MOUSE_BUTTON_LEFT
	release.pressed = false
	release.position = Vector2(80.0, 50.0)
	map._on_map_input(release)
	h.check_near((centre_before - map._centre).x, 30.0 / map._scale, "a drag pans the map by the drag / scale",
		1.0e-6)
	h.check(map._selected == null, "and a drag is not a click — nothing is selected")

	map._fit(CANVAS)
	var where := map._body_point(earth, half)
	press.position = where
	map._on_map_input(press)
	release.position = where
	map._on_map_input(release)
	h.check(map._focus == earth and map._selected == earth, "a press and release without a drag selects the body")

	# Clicking empty space in the planet view goes up to the system view.
	map._fit(CANVAS)
	map._click_at(Vector2(2.0, 2.0))
	h.check(map._focus == null and map._selected == null, "clicking empty space goes up a level")
	layer.free()


func _test_target(h, root: Node, scene: StoichonSystemScene) -> void:
	var layer := CanvasLayer.new()
	root.add_child(layer)
	var map := _map(layer, scene)
	var asked: Array = []
	map.target_requested.connect(func(node: Node3D) -> void: asked.append(node))
	var target: Button = Ui.buttons(map, "Target")[0]
	target.pressed.emit()
	h.check(asked.is_empty(), "Target with nothing selected asks for nothing")

	var earth := scene.body_by_id("planet:earth")
	h.check(earth != null, "the scene has Earth")
	if earth == null:
		layer.free()
		return
	map._click_at(map._body_point(earth, CANVAS * 0.5))
	h.check(not target.disabled, "selecting Earth enables Target")
	target.pressed.emit()
	h.check(asked.size() == 1 and asked[0] == earth.node,
		"and it hands the selected body's node to whoever hosts the map")
	layer.free()


## **The player's marker and Centre.** The marker is the ship's own position on the plane, drawn as an
## arrow along its heading; Centre pans the view to it without touching the zoom.
func _test_the_player(h, root: Node, scene: StoichonSystemScene) -> void:
	h.check(Map.marker_points(Vector2.ZERO, Vector2(0.0, -1.0))[0].is_equal_approx(Vector2(0.0, -7.0)),
		"the player's marker points where the ship is heading (up for a heading of −y)")
	h.check(Map.marker_points(Vector2.ZERO, Vector2.ZERO)[0].is_equal_approx(Vector2(0.0, -7.0)),
		"and a zero heading falls back to up rather than a zero-length triangle")

	var layer := CanvasLayer.new()
	root.add_child(layer)
	var earth := scene.body_by_id("planet:earth")
	h.check(earth != null, "the scene has Earth")
	if earth == null:
		layer.free()
		return
	# A ship in the system frame where the game keeps it — `system_frame` is the frame `body.position` is in.
	var ship := Node3D.new()
	scene.system_frame.add_child(ship)
	ship.position = earth.position + Vector3(2.0e10, 0.0, -3.0e10)

	var map := _map(layer, scene, ship)
	var centre_button: Button = Ui.buttons(map, "Centre")[0]
	h.check(not centre_button.disabled, "Centre is enabled with a ship")
	var expected := Vector2(ship.position.x, ship.position.z)
	h.check(map._player_plane().distance_to(expected) < 1.0e-6,
		"the player's plane position is the ship's in the system frame (%s)" % str(map._player_plane()))

	# Centre the map on the player, after the map has moved away.
	map._centre += Vector2(1.0e11, -4.0e10)
	var scale_before := map._scale
	centre_button.pressed.emit()
	h.check(map._centre.distance_to(map._player_plane()) < 1.0e-6,
		"Centre moves the view's centre to the player")
	h.check_near(map._scale, scale_before, "and leaves the zoom alone", 1.0e-9)

	# The arrow points along the ship's forward (−Z in its own frame) projected on the plane.
	ship.rotation = Vector3(0.0, 0.0, 0.0)
	h.check(map._player_heading().distance_to(Vector2(0.0, -1.0)) < 1.0e-6,
		"the marker's heading is the ship's forward — up the screen for an unrotated ship")
	ship.rotation = Vector3(0.0, PI * 0.5, 0.0)
	h.check(map._player_heading().distance_to(Vector2(-1.0, 0.0)) < 1.0e-6,
		"and it turns with the ship (%s)" % str(map._player_heading()))

	# **The marker does not block selection**: placed over Earth, clicking there still selects Earth —
	# and zooms to it — rather than a dot or nothing (Evert, 2026-12-18).
	ship.position = earth.position + Vector3(1.0e9, 0.0, -1.0e9)
	map._fit(CANVAS)
	map._click_at(map._body_point(earth, CANVAS * 0.5))
	h.check(map._focus == earth, "the player's marker over Earth does not stop Earth being selected")

	ship.queue_free()
	layer.free()


## **The asteroid belt, and a planet's rings** — populations are distributions, not bodies: drawn as a
## seeded scatter of dots in their own annulus, named at its outer edge, and the belt is selectable for
## the information panel.
func _test_the_belt(
	h, root: Node, scene: StoichonSystemScene, sol: StoichonSolarSystem
) -> void:
	var belt := _population(sol, "population:main_belt")
	h.check(belt != null, "Sol has a main belt population")
	if belt == null:
		return
	var points := Map.population_points(belt, Vector2.ZERO)
	h.check(points.size() == Map.POPULATION_DOTS, "the belt draws %d dots" % points.size())
	var near := INF
	var far := 0.0
	for point in points:
		near = minf(near, point.length())
		far = maxf(far, point.length())
	h.check(near >= belt.semi_major_axis.x and far <= belt.semi_major_axis.y,
		"every dot lies between the belt's inner and outer semi-major axis (%.2f-%.2f AU)"
			% [near / 1.495978707e11, far / 1.495978707e11])
	h.check(Map.population_points(belt, Vector2.ZERO) == points,
		"the scatter is the same on every call — seeded from the population's own seed")
	h.check(Map.population_points(belt, Vector2(5.0, 0.0))[0] == points[0] + Vector2(5.0, 0.0),
		"with the origin shifting all of it")
	h.check(Map.format_length(1000.0) == "1 km" and Map.format_length(100.0) == "100 m",
		"a reference size reads in metres or kilometres")
	h.check(Map.shares_text({"carbonaceous": 0.75, "silicate": 0.17, "iron": 0.08})
		== "Carbonaceous 75%, Silicate 17%, Iron 8.0%",
		"a population's composition is its dictionary (%s)"
			% Map.shares_text({"carbonaceous": 0.75, "silicate": 0.17, "iron": 0.08}))

	var layer := CanvasLayer.new()
	root.add_child(layer)
	var map := _map(layer, scene)
	var half := CANVAS * 0.5
	h.check(map._populations().size() == 1 and map._populations()[0] == belt,
		"the system view draws the main belt — and no rings, which orbit a planet")

	# A point in the middle of the belt's annulus, clear of every planet's hit circle.
	var star_plane := Map.plane_of(scene.star().position)
	var mid := (belt.semi_major_axis.x + belt.semi_major_axis.y) * 0.5
	var probe := Vector2.INF
	for step in 36:
		var angle := TAU * float(step) / 36.0
		var screen := half + (star_plane + Vector2(cos(angle), sin(angle)) * mid - map._centre) * map._scale
		if map._body_at(screen) == null:
			probe = screen
			break
	h.check(probe != Vector2.INF, "there is a point in the belt clear of the planets")
	if probe != Vector2.INF:
		map._click_at(probe)
	h.check(map._selected_pop == belt and map._selected == null,
		"clicking the belt selects the population, not a body")
	h.check(Ui.shows(map, "Main Belt"), "the panel's heading is the belt's name")
	h.check(Ui.shows(map, "Asteroid belt"), "with its kind")
	h.check(Ui.shows(map, "2.10 – 3.30 AU"), "its radial extent in AU")
	h.check(Ui.shows(map, "1,100,000") and Ui.shows(map, "1 km"), "its count at the reference size")
	h.check(Ui.shows(map, "20.0°"), "its inclination")
	h.check(Ui.shows(map, "Carbonaceous"), "and its composition")
	h.check(Ui.buttons(map, "Target")[0].disabled,
		"Target is disabled for a population — it has no node to point the ship at")

	# A planet still wins over the belt when it is under the click, and clears the population.
	map._fit(CANVAS)
	var earth := scene.body_by_id("planet:earth")
	map._click_at(map._body_point(earth, half))
	h.check(map._selected_pop == null and map._focus == earth,
		"clicking Earth selects and zooms to Earth, clearing the population")

	# Saturn's view draws its three rings. Back to the system view first.
	map._go_up()
	map._fit(CANVAS)
	var saturn := scene.body_by_id("planet:saturn")
	map._click_at(map._body_point(saturn, half))
	h.check(map._focus == saturn, "clicking Saturn zooms to it")
	var names: Array = []
	for population in map._populations():
		names.append(population.display_name)
	h.check(names == ["C ring", "B ring", "A ring"],
		"and its view draws Saturn's three ring populations (%s)" % str(names))
	layer.free()


## **The first-person star map**: in-range stars dotted to the ship, out-of-range stars still
## selectable, the star target signal, first-person look, and the empty click that returns to the
## system view. The fixture is a tiny map catalogue so the test does not depend on HYG being rebuilt.
func _star_named(stars: Array[Dictionary], wanted: String) -> Dictionary:
	for star in stars:
		if String(star["name"]) == wanted:
			return star
	return {}


func _write_star_map_fixture(path: String) -> void:
	var entries: Array[Dictionary] = [
		{
			"name": "Behind Test", "direction": Vector3(0.0, 0.0, 1.0),
			"distance_ly": 3.0, "magnitude": 2.0, "colour_index": 0.5,
		},
		{
			"name": "Alpha Test", "direction": Vector3(0.0, 0.0, -1.0),
			"distance_ly": 5.0, "magnitude": 1.0, "colour_index": 0.5,
		},
		{
			"name": "Beta Test", "direction": Vector3(0.15, 0.0, -1.0).normalized(),
			"distance_ly": 20.0, "magnitude": 2.0, "colour_index": 0.7,
		},
	]
	var names := PackedByteArray()
	var offsets: Array = []
	for entry in entries:
		var encoded := String(entry["name"]).to_utf8_buffer()
		offsets.append([names.size(), encoded.size()])
		names.append_array(encoded)
	var blob := PackedByteArray()
	blob.append_array("SPSSMAP1".to_ascii_buffer())
	blob.resize(20)
	blob.encode_u32(8, 1)
	blob.encode_u32(12, entries.size())
	blob.encode_u32(16, names.size())
	for index in entries.size():
		var entry: Dictionary = entries[index]
		var direction: Vector3 = entry["direction"]
		var base := blob.size()
		blob.resize(base + 20)
		blob.encode_s16(base, int(round(direction.x * 32767.0)))
		blob.encode_s16(base + 2, int(round(direction.y * 32767.0)))
		blob.encode_s16(base + 4, int(round(direction.z * 32767.0)))
		blob.encode_float(base + 6, float(entry["distance_ly"]))
		blob.encode_s16(base + 10, int(round(float(entry["magnitude"]) * 1000.0)))
		blob.encode_s16(base + 12, int(round(float(entry["colour_index"]) * 1000.0)))
		blob.encode_u32(base + 14, int(offsets[index][0]))
		blob.encode_u16(base + 18, int(offsets[index][1]))
	blob.append_array(names)
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_buffer(blob)
	file.close()


func _test_star_map(h, root: Node, scene: StoichonSystemScene) -> void:
	var path := "user://test-star-map.map"
	_write_star_map_fixture(path)
	var layer := CanvasLayer.new()
	root.add_child(layer)
	var ship := Node3D.new()
	scene.system_frame.add_child(ship)
	ship.position = Vector3.ZERO
	ship.rotation = Vector3.ZERO

	var map := _map(layer, scene, ship, path)
	var up: Button = Ui.buttons(map, "Up")[0]
	var target: Button = Ui.buttons(map, "Target")[0]
	h.check(not up.disabled, "Up at the system view enters the star map")
	map._go_up()
	h.check(map.in_star_view(), "Up enters the first-person star map")
	h.check(up.disabled, "and Up is disabled at the star map — the top level")
	h.check(target.disabled, "with nothing selected")
	h.check(Ui.shows(map, "Star Map"), "the panel names the star map")
	h.check(Ui.shows(map, "7.00 ly"), "and shows the jump range")

	var alpha := _star_named(map._stars, "Alpha Test")
	var beta := _star_named(map._stars, "Beta Test")
	var behind := _star_named(map._stars, "Behind Test")
	h.check(not alpha.is_empty() and not beta.is_empty() and not behind.is_empty(),
		"the fixture catalogue loads all three stars (%d)" % map._stars.size())
	if alpha.is_empty() or beta.is_empty() or behind.is_empty():
		ship.queue_free()
		layer.free()
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
		return
	var half := CANVAS * 0.5
	h.check(map._star_screen_point(alpha, half).distance_to(half) < 1.0,
		"a star straight ahead projects at the centre")
	h.check(map._star_screen_point(behind, half) == Vector2.INF,
		"a star behind the ship is not projected as a dot")
	var focal := half.y / tan(deg_to_rad(Map.STAR_MAP_FOV_DEG * 0.5))
	var behind_local := Vector3(0.0, 0.0, 3.0)
	var behind_edge := Map._line_endpoint(
		behind_local, Map._project_local(behind_local, half, focal), half, CANVAS
	)
	h.check(Rect2(Vector2.ZERO, CANVAS).grow(0.01).has_point(behind_edge)
		and behind_edge.distance_to(half) > 1.0,
		"a star behind the camera still gets an in-range line to the canvas edge")
	var right_local := Vector3(1.0, 0.0, 1.0)
	var right_edge := Map._line_endpoint(
		right_local, Map._project_local(right_local, half, focal), half, CANVAS
	)
	h.check(right_edge.x > half.x,
		"and the edge is on the side to turn toward")
	var front_local := Vector3(0.0, 0.0, -1.0)
	h.check(Map._line_endpoint(
		front_local, Map._project_local(front_local, half, focal), half, CANVAS
	).distance_to(half) < 1.0,
		"an on-screen in-range star's line ends on the star")
	h.check(map._dust != null and map._dust.visible,
		"the dust layer is visible in the star map")
	h.check(Map.star_extinction(4.0) > Map.star_extinction(80.0),
		"farther stars are dimmer through the dust")
	h.check(is_equal_approx(Map.star_extinction(0.0), 1.0),
		"a zero distance keeps full brightness")
	h.check(Map.star_halo(-1.5) > Map.star_halo(6.0) and Map.star_halo(6.0) == 0.0,
		"brighter stars get halos and faint stars get none")
	h.check(Map.star_in_range(alpha, 7.0), "5 ly is inside the 7 ly jump range")
	h.check(not Map.star_in_range(beta, 7.0), "20 ly is outside it")
	h.check(Map.format_light_years(4.37) == "4.37 ly", "a star distance reads in light-years")

	map._click_at(map._star_screen_point(alpha, half))
	h.check(String(map._selected_star.get("name", "")) == "Alpha Test",
		"clicking an in-range star selects it")
	h.check(Ui.shows(map, "Alpha Test") and Ui.shows(map, "5.00 ly") and Ui.shows(map, "in range"),
		"the panel shows the star's name, distance and range status")
	h.check(not target.disabled, "Target is enabled for a selected star")
	var asked: Array = []
	map.star_target_requested.connect(func(star: Dictionary) -> void: asked.append(star))
	target.pressed.emit()
	h.check(asked.size() == 1 and String(asked[0]["name"]) == "Alpha Test",
		"Target emits the selected star to the host")

	map._click_at(map._star_screen_point(beta, half))
	h.check(String(map._selected_star.get("name", "")) == "Beta Test",
		"an out-of-range star is still clickable")
	h.check(Ui.shows(map, "Beta Test") and Ui.shows(map, "20.00 ly")
		and Ui.shows(map, "out of range"),
		"and the panel shows it is out of range")

	h.check(not map.is_star_dragging(), "the star map does not look on bare pointer movement")
	var press := InputEventMouseButton.new()
	press.button_index = MOUSE_BUTTON_LEFT
	press.pressed = true
	press.position = half
	map._on_star_input(press)
	h.check(not map.is_star_dragging(), "a left press alone is not a drag yet")
	var motion := InputEventMouseMotion.new()
	motion.relative = Vector2(10.0, 0.0)
	motion.position = half + motion.relative
	map._on_star_input(motion)
	h.check(map.is_star_dragging(), "moving with the left button held is a drag")
	var release := InputEventMouseButton.new()
	release.button_index = MOUSE_BUTTON_LEFT
	release.pressed = false
	release.position = half + motion.relative
	map._on_star_input(release)
	h.check(not map.is_star_dragging(), "releasing the left button ends the drag")
	h.check(map.in_star_view(), "and a drag does not select or leave the star map")

	map.look(0.0, PI, 0.0)
	h.check(map._star_screen_point(alpha, half) == Vector2.INF,
		"turning the map view around puts a star ahead behind the ship")
	map._click_at(Vector2(2.0, 2.0))
	h.check(not map.in_star_view(), "clicking empty space leaves the star map for the system view")
	h.check(not map._dust.visible, "and hides the dust layer with it")

	ship.queue_free()
	layer.free()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


func _test_star_target_math(h) -> void:
	h.check(MainGame.next_target_index(-1, 3, false, 1) == 0,
		"target cycling starts on the first body")
	h.check(MainGame.next_target_index(2, 3, false, 1) == 0,
		"and wraps from the last body to the first")
	h.check(MainGame.next_target_index(2, 3, true, 1) == 3,
		"a queued star sits after the bodies")
	h.check(MainGame.next_target_index(3, 3, true, 1) == 0,
		"and the cycle wraps from the star to the first body")
	h.check(MainGame.next_target_index(0, 3, true, -1) == 3,
		"cycling back from the first body reaches the star")
	h.check(MainGame.next_target_index(0, 0, false, 1) == -1,
		"and an empty target set answers -1")
	var position := MainGame.star_marker_position({
		"direction": Vector3(0.0, 0.0, -1.0), "distance_ly": 5.0,
	})
	var expected := Vector3(0.0, 0.0, -5.0) * StoichonMarkers.LIGHT_YEAR_METRES
	h.check(position.distance_to(expected) < 1.0e-3,
		"the star marker is placed at its direction times its distance in light-years")


func _test_star_map_catalogue(h) -> void:
	var path := "user://test-star-map-bad.map"
	_write_star_map_fixture(path)
	var file := FileAccess.open(path, FileAccess.READ)
	var good := file.get_buffer(file.get_length())
	file.close()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))

	var catalogue := StarMapCatalogue.new()
	h.check(catalogue.load_bytes(good) and catalogue.stars.size() == 3,
		"the fixture catalogue loads")
	var bad_magic := good.duplicate()
	bad_magic[0] = 0
	h.check(not catalogue.load_bytes(bad_magic), "a bad magic is refused")
	h.check(not catalogue.load_bytes(good.slice(0, good.size() - 1)),
		"a truncated catalogue is refused")
	var bad_distance := good.duplicate()
	bad_distance.encode_float(20 + 6, 0.0)
	h.check(not catalogue.load_bytes(bad_distance), "a zero star distance is refused")
	var bad_offset := good.duplicate()
	bad_offset.encode_u32(20 + 14, 0xFFFFFF)
	h.check(not catalogue.load_bytes(bad_offset), "a name offset outside the blob is refused")
	var committed := StarMapCatalogue.new()
	h.check(committed.load_file(Map.DEFAULT_STAR_MAP_PATH),
		"the committed star map catalogue loads")
	h.check(committed.stars.size() > 0, "and holds stars")
	h.check(not committed.stars.any(func(star: Dictionary) -> bool:
		var star_name := String(star["name"])
		return star_name.begins_with("Gliese Gl ") or star_name.begins_with("Gliese GJ ")),
		"no committed star name has a doubled Gliese prefix")
