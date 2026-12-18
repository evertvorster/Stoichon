extends RefCounted
## **The conditions where the observer is** — `StoichonAtmosphereModel.conditions_at` and the scene's
## `conditions_at`, which is what the HUD's sensor column reads.
##
## Headless, so what is checked is the arithmetic against the model's own derived numbers, never a picture.
## The bands are wide enough that a wrong mechanism fails them and a wrong constant does not: Earth's
## pressure at sea level is a *derived* quantity here, not a literal, and one scale height up must divide
## it by e by construction.


const PlayerShip := preload("res://game/player_ship.gd")


func run(h, root: Node) -> void:
	print("  conditions at the observer")
	var sol: StoichonSolarSystem = h.sol()
	h.check(sol != null, "Sol loads")
	if sol == null:
		return
	var materials := StoichonMaterialTable.engine_table()
	var earth := _body(sol, "planet:earth")
	h.check(earth != null, "Earth is authored")
	if earth == null:
		return

	_test_the_ground(h, earth, materials)
	_test_one_scale_height(h, earth, materials)
	_test_thin_air(h, earth, materials)
	_test_airless(h, sol, materials)
	_test_the_scene(h, root)


func _body(sol: StoichonSolarSystem, id: String) -> StoichonSystemBody:
	for body in sol.bodies:
		if body.id == id:
			return body
	return null


## **At the surface the air is the surface.** The pressure is what content states, and the temperature lands
## inside the band a body with air has to be in — a wrong profile puts Venus or Mars outside it immediately.
func _test_the_ground(h, earth: StoichonSystemBody, materials: StoichonMaterialTable) -> void:
	var gravity := StoichonAtmosphereModel.surface_gravity(earth)
	var equilibrium := StoichonAtmosphereModel.equilibrium_temperature(
		earth, materials, _luminosity(), _distance()
	)
	h.check(gravity > 9.0 and gravity < 10.0, "Earth's surface gravity is about 9.8 m/s² (%.3f)" % gravity)

	var air := StoichonAtmosphereModel.conditions_at(
		earth.atmosphere, materials, gravity, equilibrium, 0.0, earth
	)
	var surface: float = earth.atmosphere.surface_pressure
	h.check(
		air["pressure"] > surface * 0.99 and air["pressure"] <= surface * 1.01,
		"at the surface the pressure is the stated column (%.0f against %.0f Pa)"
			% [air["pressure"], surface]
	)
	h.check(
		air["temperature"] > 200.0 and air["temperature"] < 350.0,
		"and the temperature is one a body with air can hold (%.0f K)" % air["temperature"]
	)
	h.check(air["scale_height"] > 5000.0, "with a scale height in kilometres (%.1f km)" % (air["scale_height"] / 1000.0))


## **One scale height up is one e-fold**, which is the law and not a fit — so it is the check that says
## pressure is being computed from the scale height rather than from something that merely resembles it.
func _test_one_scale_height(h, earth: StoichonSystemBody, materials: StoichonMaterialTable) -> void:
	var gravity := StoichonAtmosphereModel.surface_gravity(earth)
	var equilibrium := StoichonAtmosphereModel.equilibrium_temperature(
		earth, materials, _luminosity(), _distance()
	)
	var ground := StoichonAtmosphereModel.conditions_at(
		earth.atmosphere, materials, gravity, equilibrium, 0.0, earth
	)
	var up := StoichonAtmosphereModel.conditions_at(
		earth.atmosphere, materials, gravity, equilibrium, float(ground["scale_height"]), earth
	)
	var ratio: float = up["pressure"] / ground["pressure"]
	h.check_near(ratio, 1.0 / exp(1.0), "a scale height up divides the pressure by e", 0.001)
	# **The air also cools with height**, which is the lapse rate being applied rather than a constant.
	h.check(
		up["temperature"] < ground["temperature"],
		"and it is colder there (%.0f against %.0f K)" % [up["temperature"], ground["temperature"]]
	)


## Far above the air there is effectively none, and the model must say so rather than crossing zero.
func _test_thin_air(h, earth: StoichonSystemBody, materials: StoichonMaterialTable) -> void:
	var gravity := StoichonAtmosphereModel.surface_gravity(earth)
	var equilibrium := StoichonAtmosphereModel.equilibrium_temperature(
		earth, materials, _luminosity(), _distance()
	)
	var high := StoichonAtmosphereModel.conditions_at(
		earth.atmosphere, materials, gravity, equilibrium, 200000.0, earth
	)
	h.check(high["pressure"] >= 0.0, "200 km up the pressure is not negative (%.6f Pa)" % high["pressure"])
	h.check(high["pressure"] < 1.0, "and it is under a pascal (%.6f Pa)" % high["pressure"])


## **An airless body answers zero, not nothing**: the sensor column has to keep its shape, and a moon's
## surface is a real place to be standing.
func _test_airless(h, sol: StoichonSolarSystem, materials: StoichonMaterialTable) -> void:
	var moon := _body(sol, "moon:luna")
	if moon == null:
		h.check(false, "Luna is authored")
		return
	h.check(moon.atmosphere == null, "Luna has no air")
	var gravity := StoichonAtmosphereModel.surface_gravity(moon)
	var air := StoichonAtmosphereModel.conditions_at(null, materials, gravity, 250.0, 0.0, moon)
	h.check(air["pressure"] == 0.0, "with no air the pressure is zero (%s)" % str(air["pressure"]))
	h.check(air["temperature"] > 0.0, "and the temperature is still the body's (%.0f K)" % air["temperature"])


## **The scene answers for the body nearest the observer**, and its gravity is the EYE's — the whole reason
## this is not the surface figure.
func _test_the_scene(h, root: Node) -> void:
	var sol: StoichonSolarSystem = h.sol()
	var scene := StoichonSystemScene.from_content(sol)
	h.check(scene != null, "a scene wraps Sol")
	if scene == null:
		return
	scene.build(root)
	var earth := scene.body_by_id("planet:earth")
	h.check(earth != null, "the scene has Earth")
	if earth == null:
		scene.container.free()
		return

	# A thousand kilometres over the surface — far enough that gravity must have fallen.
	var above := earth.position + Vector3(0.0, earth.radius + 1000000.0, 0.0)
	var air := scene.conditions_at(above)
	h.check(air["body"] == earth, "the nearest body is Earth (%s)" % str(air["body"]))
	h.check(
		absf(float(air["altitude"]) - 1000000.0) < 1000.0,
		"a thousand kilometres up reads as a thousand kilometres (%.0f km)" % (air["altitude"] / 1000.0)
	)
	h.check(
		air["gravity"] < 9.0 and air["gravity"] > 6.0,
		"and gravity has fallen from its surface value (%.2f m/s²)" % air["gravity"]
	)
	_test_star_and_ship(h, scene)
	_test_the_giant_floor(h, scene)
	scene.container.free()


## **A star's surface is its photosphere**, from luminosity and radius — the star's distance from
## itself is zero, so the equilibrium path would answer 0 K. And **in vacuum the ship derives its own
## temperature** from the star's flux at its position: `((1−A)·E·aspect / σ)^¼`, falling as `1/√d`.
func _test_star_and_ship(h, scene: StoichonSystemScene) -> void:
	var star := scene.star()
	h.check(star != null, "the scene has its star")
	if star == null:
		return
	var centre := star.position
	if is_instance_valid(star.node):
		centre = star.node.global_position
	var surface := scene.conditions_at(centre + Vector3(star.radius, 0.0, 0.0))
	h.check(surface["body"] == star, "the star is its own nearest body at its surface (%s)" % str(surface["body"]))
	h.check(
		float(surface["temperature"]) > 5500.0 and float(surface["temperature"]) < 6000.0,
		"and its surface is the 5772 K photosphere, not 0 K (%.0f K)" % float(surface["temperature"])
	)
	var au := 1.495978707e11
	var here: float = PlayerShip.temperature(scene, centre + Vector3(au, 0.0, 0.0))
	h.check(
		here > 250.0 and here < 285.0,
		"at one au the ship's own temperature is a dark hull in sunlight (%.0f K)" % here
	)
	var far: float = PlayerShip.temperature(scene, centre + Vector3(4.0 * au, 0.0, 0.0))
	h.check_near(far, here * 0.5, "and four au out it is half as warm, since T ∝ 1/√d", here * 0.01)


## **A body with no ground stops at its deepest modelled cloud deck** — the 1-bar datum is a reporting level,
## not a floor. Jupiter's water deck sits below its datum, so the ship descends to that deck's base, the
## altitude reads negative there, and the sensors report the deck's own pressure instead of the datum's.
func _test_the_giant_floor(h, scene: StoichonSystemScene) -> void:
	var jupiter := scene.body_by_id("planet:jupiter")
	h.check(jupiter != null and jupiter.scale_body != null and not jupiter.decks.is_empty(),
		"Jupiter is a giant with decks")
	if jupiter == null or jupiter.scale_body == null or jupiter.decks.is_empty():
		return
	var deepest: StoichonSceneBody.Deck = jupiter.decks[0]
	for deck in jupiter.decks:
		if deck.height < deepest.height:
			deepest = deck
	h.check_near(jupiter.scale_body.floor_radius, jupiter.radius + deepest.height,
		"its floor is the base of its deepest modelled deck (%.1f km below the datum)"
			% ((jupiter.scale_body.floor_radius - jupiter.radius) / 1000.0), 1.0)
	h.check(jupiter.scale_body.floor_radius < jupiter.radius,
		"which is below the 1-bar datum, not at it")
	var earth := scene.body_by_id("planet:earth")
	if earth != null and earth.scale_body != null:
		h.check_near(earth.scale_body.floor_radius, earth.radius,
			"a body with a ground keeps its surface as the floor", 1.0e-6)

	# **Fly the ship down onto it.** Near a giant the local travel unit is the system band's floor, so a few
	# hundred steps cover the last few kilometres.
	var ship := PlayerShip.create()
	PlayerShip.place(scene, ship)
	ship.global_position = jupiter.node.global_position + Vector3(
		jupiter.scale_body.floor_radius + 5000.0, 0.0, 0.0
	)
	var steps := 0
	while steps < 600 and not ship.landed:
		ship.step(1.0 / 60.0, {"throttle": 1.0, "aim": jupiter.node.global_position})
		scene.frame_tree.evaluate()
		steps += 1
	h.check(ship.landed, "the ship descends to the floor and is stopped there (%d steps)" % steps)
	h.check_near(ship.global_position.distance_to(jupiter.node.global_position),
		jupiter.scale_body.floor_radius,
		"at the floor radius (%.1f km below the datum)"
			% ((jupiter.scale_body.floor_radius - jupiter.radius) / 1000.0), 1.0)
	h.check(ship.on_cloud_floor(), "and the HUD calls it the cloud floor, not a surface")
	h.check(ship.altitude() < 0.0,
		"the altitude reads below the datum (%.1f km)" % (ship.altitude() / 1000.0))
	var air := scene.conditions_at(ship.global_position)
	h.check_near(float(air["pressure"]), deepest.level.pressure,
		"the sensors show the deepest deck's own pressure (%.2f bar)"
			% (deepest.level.pressure / 1.0e5), 0.02 * deepest.level.pressure)


## The Sun's luminosity and Earth's distance — the two numbers `equilibrium_temperature` is the function
## of. **Not a made-up equilibrium**: the model insists that its input is the EQUILIBRIUM temperature and
## not a pinned mean surface one (the 518 K Venus in `condensation_levels`), so the test feeds it the
## light rather than the answer.
static func _luminosity() -> float:
	return 3.828e26


static func _distance() -> float:
	return 1.495978707e11
