extends RefCounted
## **What the air does to the ground** — the headless drivers the surface field's craters, weathering and
## channels spend, checked against the falsifier set (`Surface — atmosphere effects`, vault).
##
## The field's mechanisms are GLSL and their shape is the flight; what is checked here is the arithmetic that
## decides *how much* each mechanism gets, on the real bodies. A body that should be peppered is one with no
## air; a body under thick air has its small craters blocked and its relief worn.

## The falsifier table, per body: the wear band and the smallest-crater band (metres). Wide enough that a
## wrong mechanism fails and a wrong constant does not.
const EXPECTED := {
	"moon:luna": {"wear": [0.0, 0.0], "floor": [0.0, 0.0]},
	"planet:mars": {"wear": [0.12, 0.25], "floor": [0.5, 3.0]},
	"planet:earth": {"wear": [0.99, 1.0], "floor": [30.0, 150.0]},
	"planet:venus": {"wear": [0.99, 1.0], "floor": [3000.0, 12000.0]},
	"moon:titan": {"wear": [0.99, 1.0], "floor": [400.0, 2000.0]},
}

## The bodies that carry a liquid at their own surface, and those that do not.
const CHANNELS := {
	"planet:earth": 1.0,
	"moon:titan": 1.0,
	"moon:luna": 0.0,
	"planet:mars": 0.0,
	"planet:venus": 0.0,
	"moon:europa": 0.0,
}


func run(h, _root: Node) -> void:
	print("  surface atmosphere")
	var sol: StoichonSolarSystem = h.sol()
	h.check(sol != null, "Sol loads")
	if sol == null:
		return
	var materials := StoichonMaterialTable.engine_table()
	h.check(materials != null, "and the engine material table loads with it")
	if materials == null:
		return

	# **One age for the whole system**, authored for Sol and shared by every body.
	h.check_near(sol.age, 4.6e9,
		"Sol's age is authored once for the whole system (%.2f Gyr)" % (sol.age / 1.0e9), 1.0e6)

	# ===== THE FALSIFIER TABLE =================================================================
	for id in EXPECTED:
		var body := sol.body_by_id(id)
		if body == null:
			h.check(false, "%s is present" % id)
			continue
		var pressure := 0.0 if body.atmosphere == null else body.atmosphere.surface_pressure
		var gravity := StoichonAtmosphereModel.surface_gravity(body)
		var wear := StoichonSurfaceModel.weathering(pressure)
		var floor_metres := StoichonSurfaceModel.impact_floor(pressure, gravity)
		var band: Dictionary = EXPECTED[id]
		h.check(wear >= float(band["wear"][0]) and wear <= float(band["wear"][1]),
			"%s wears %.3f under %.0f Pa" % [body.display_name, wear, pressure])
		h.check(floor_metres >= float(band["floor"][0]) and floor_metres <= float(band["floor"][1]),
			"%s's smallest crater is %.0f m (g %.2f m/s²)" % [body.display_name, floor_metres, gravity])

	# ===== THE LAWS THEMSELVES =================================================================
	h.check_near(StoichonSurfaceModel.weathering(0.0), 0.0,
		"an airless body has no weathering at all", 0.0)
	h.check_near(StoichonSurfaceModel.impact_floor(0.0, 9.81), 0.0,
		"and no shielding — its craters run down to the field's own floor", 0.0)
	# The floor is linear in the column mass and inverse in gravity: the pancake criterion's own shape.
	h.check_near(
		StoichonSurfaceModel.impact_floor(2.0 * 101325.0, 9.81),
		2.0 * StoichonSurfaceModel.impact_floor(101325.0, 9.81),
		"the smallest crater scales with the column mass", 1.0e-9)
	h.check_near(
		StoichonSurfaceModel.impact_floor(101325.0, 2.0 * 9.81),
		0.5 * StoichonSurfaceModel.impact_floor(101325.0, 9.81),
		"and falls with gravity", 1.0e-9)
	# Weathering reaches nothing only for finite pressure: Earth's 101 kPa is worn to one.
	h.check(StoichonSurfaceModel.weathering(101325.0) > 0.9999,
		"a thick atmosphere wears the relief away")

	# ===== AGE → CRATER DENSITY ================================================================
	h.check_near(StoichonSurfaceModel.crater_density(0.0), 0.0,
		"an unknown age leaves no crater record", 0.0)
	var young := StoichonSurfaceModel.crater_density(0.5e9)
	var old := StoichonSurfaceModel.crater_density(sol.age)
	h.check(young > 0.0 and young < old,
		"the record thickens with age (%.2f at 0.5 Gyr, %.2f at Sol's age)" % [young, old])
	h.check(old > 0.5 and old < 1.0, "and saturates below 1 (%.3f)" % old)

	# ===== LIQUID → CHANNELS ===================================================================
	var luminosity := StoichonStarModel.luminosity(sol.star())
	for id in CHANNELS:
		var body := sol.body_by_id(id)
		if body == null:
			h.check(false, "%s is present" % id)
			continue
		var strength := StoichonSurfaceModel.channel_strength(
			body, materials, luminosity, _star_distance(sol, body)
		)
		h.check_near(strength, float(CHANNELS[id]),
			"%s %s" % [body.display_name, "carries channels" if strength > 0.0 else "carries no channel"],
			0.0)


func _star_distance(sol: StoichonSolarSystem, body: StoichonSystemBody) -> float:
	var distance := 0.0
	var current := body
	while current != null and current.orbit != null:
		distance += current.orbit.semi_major_axis
		if current.parent_id.is_empty():
			return distance
		current = sol.body_by_id(current.parent_id)
	return distance
