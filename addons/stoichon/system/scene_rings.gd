class_name StoichonSceneRings
extends RefCounted
## **The rings and the belts, as one machine**: the bands a system's content draws as sheets, the rock
## managers their spots become, and the sets of rocks that are populations rather than bodies.
##
## **What it owns:** one view per band plus the parent it hangs on, the probe each band's colour is derived
## from, the fragment-body managers for the spots that resolve into rocks, and the belt populations with their
## parents. Everything is built once, because **a ring is one object seen from every angle** — its particles are
## generated in the planet's frame at build and never touched again, which is the opposite of the belt: a belt is
## a density and can only be seen where the observer is.
##
## **What it does not own, and it is left where it is on purpose:** the derivation (`StoichonRingModel`, whose
## band laws and shadow are computed headlessly), a population's rocks (`StoichonParticleCloud`,
## `StoichonPopulationRocks`), and the view that draws a band (`StoichonRingView`, in `render/`). Those are four
## more files, and moving them apart from this one would be a `rings/` directory that lies about where the
## feature lives. When the ring is next touched, they move together.
##
## **`scene` is untyped and passed in** for exactly one thing: `StoichonFragmentBodies` keeps the scene it
## belongs to, so a rock's extraction and its frames come from the system that made both. Typing it
## `StoichonSystemScene` here would make the two classes depend on each other at parse time.
##
## `docs/API.md` § Where a feature lives is the map this belongs to.

## **How many spots a ring offers as bodies at once** — Evert, 2026-11-15: *"when the nearest spot on the ring is
## nearer than any of the other bodies, you can then check for and mark the next 24 rocks on the HUD."* Each one
## is a rock: a node, a marker, a splat, and a scale body; the ones that resolve become geometry, and the rest
## stay dots with names until they do.
const ROCK_CANDIDATES := 24

## The bands, in content order — one view each, drawn as a sheet at `RING_PRIORITY`.
var views: Array[StoichonRingView] = []
## The body manager for each band's spots: the same lifecycle a moon has, so a nearest rock can be marked and
## then drawn.
var bodies: Array[StoichonFragmentBodies] = []
## **Every population that is a set of rocks rather than a sheet** — the belt. Parallel arrays, as the rings'
## are, plus the probe a rock's colour comes from if it is ever drawn.
##
## **A belt is not drawn.** Its rocks are 2.7 million km apart and a kilometre across, which is a thousandth of
## a pixel at every distance the eye can be from one — and a `MultiMesh` position is `float32`, so a splat at
## 3 x 10^11 m is quantised to 32 km and cannot line up with the body it stands in for. The HUD marker is how a
## rock is found; a body is what is drawn when you arrive. Evert, 2026-11-23: *"I don't think we need to display
## the splats at all, and just a marker on the HUD could be enough."*
var belts: Array[StoichonPopulationRocks] = []
var belt_populations: Array[StoichonPopulation] = []
var belt_parents: Array[StoichonSceneBody] = []

## The body each band hangs on, and the probe its colour is derived from — parallel to `views`.
var _parents: Array[StoichonSceneBody] = []
var _probes: Array[StoichonSystemBody] = []

## What the last build did, in words.
var status := "idle"


## **Every band whose content says it is a sheet**: a particle cloud, a view that draws it, and a body manager
## for the spots that resolve into rocks. Then **every population that is a set of rocks**: placed once from the
## population's own floor.
##
## `star_body` is the system's primary, used only to resolve a population whose `parent_id` is empty — that is
## the star, so a belt around it needs no authored parent.
func build(
	content: StoichonSolarSystem,
	bodies_list: Array[StoichonSceneBody],
	star_body: StoichonSceneBody,
	scene
) -> void:
	for population in content.populations:
		if population.particle_count <= 0:
			continue
		var parent := _body_by_id(bodies_list, population.parent_id)
		if parent == null or parent.node == null:
			push_warning("%s orbits '%s', which has no node" % [population.id, population.parent_id])
			continue
		# **A ring lies in its planet's equator**, which is now a derived thing: the parent is rotated to its
		# pole, so the sheet is `UP` in the parent's own frame and a ring needs no axis of its own.
		var cloud := StoichonParticleCloud.of(population)
		var view := StoichonRingView.of(population, cloud, Vector3.UP)
		parent.node.add_child(view)
		views.append(view)
		var manager := StoichonFragmentBodies.new(population, scene)
		manager.name = "RingRocks_%s" % population.id.replace(":", "_")
		parent.node.add_child(manager)
		bodies.append(manager)
		_parents.append(parent)
		# **The particles are made of something**, and its bond albedo is what makes a ring of ice brighter than
		# one of rock. A probe carries the composition to the same derivation a moon's colour takes, so there is
		# no second palette. It needs a SURFACE and not just a layer: `bond_albedo` reads the coverage, and a body
		# with none has an albedo of zero — which drew every ring black once.
		var probe := StoichonFragmentBodies.content_for(population, "%s/particle" % population.id, 1.0)
		var surface := StoichonSurface.new()
		surface.coverage = population.composition.duplicate()
		probe.surface = surface
		_probes.append(probe)
	for population in content.populations:
		if population.particle_count > 0:
			continue
		var parent_id := population.parent_id
		if parent_id.is_empty():
			parent_id = star_body.id if star_body != null else ""
		var parent := _body_by_id(bodies_list, parent_id)
		if parent == null or parent.node == null:
			push_warning("%s orbits '%s', which has no node" % [population.id, parent_id])
			continue
		belts.append(StoichonPopulationRocks.of(population))
		belt_populations.append(population)
		belt_parents.append(parent)
	status = "%d bands, %d belts" % [views.size(), belts.size()]


## **Bake each band's shadow from its planet**, after the lighting exists so the star has a position. A ring's
## shadow is static — the particles and the star do not move — so it is computed once with the engine's own
## two-circle law rather than drawn with a shadow map. Evert, 2026-11-15: *"Saturn itself casts shadows on the
## rings."*
func bake_shadows(star_body: StoichonSceneBody) -> void:
	if star_body == null or star_body.node == null:
		return
	var star_position := star_body.node.global_position
	for index in views.size():
		var parent := _parents[index]
		if parent == null or parent.node == null:
			continue
		views[index].bake_shadow(
			star_position, parent.node.global_position, parent.radius, star_body.radius
		)


## **The rings, once a drawn frame**: the eye's angle, the band's own radiance, and the few uniforms the shader
## needs. Everything else was baked.
func update(
	pixel: float, observer: Vector3, camera: Camera3D, star_body: StoichonSceneBody,
	star_light: StoichonStarLight, materials: StoichonMaterialTable
) -> void:
	if views.is_empty() or star_light == null:
		return
	if star_body == null or star_body.node == null:
		return
	var star_position := star_body.node.global_position
	for index in views.size():
		var parent := _parents[index]
		if parent == null or parent.node == null:
			continue
		var centre := parent.node.global_position
		var albedo := StoichonSurfaceModel.bond_albedo(_probes[index], materials)
		# **The band's colour, derived like every other colour in the game**: the same material blend the surface
		# uses, linearised, and scaled so its luminance is the bond albedo — so the tint carries the *hue* and the
		# albedo carries the *level*, and neither can drift from the composition in `sol.tres`. A ring of ice is
		# pale and warm because ice is; a ring of rock would be browner for the same reason.
		var hue := StoichonSurfaceModel.color(_probes[index], materials).srgb_to_linear()
		var tint := hue * (albedo / maxf(hue.get_luminance(), 1.0e-4))
		# **The same illuminance the light itself carries.** `light_intensity_lux` has been through
		# `StoichonRadiance.light_lux` since the frame's radiance gain went in; the ring was still being handed the
		# raw figure, so it sat 2048x below everything lit by that light — Saturn blazing while its rings were a
		# scatter of grey points. Evert, 2026-11-21: *"Saturn itself is way brighter than its rings... the rings
		# might have been left behind."*
		#
		# **The rings stay short of their calculated brightness on purpose**, and it is the dust that is missing
		# rather than the arithmetic: the drawn particles carry ~2e-7 of a band's optical depth, so most of the
		# reflected light has no rock to come from yet.
		var illuminance := StoichonRadiance.light_lux(star_light.lux_at((centre - star_position).length()))
		views[index].planet_radius = parent.radius
		views[index].update(pixel, illuminance, tint, centre, star_position, observer, camera)


## The same lookup the scene makes, done here so a band's parent is found from the body list this was handed
## rather than from a scene reference. Five lines of linear search, and there is one id per body.
static func _body_by_id(bodies_list: Array[StoichonSceneBody], id: String) -> StoichonSceneBody:
	for body in bodies_list:
		if body.id == id:
			return body
	return null
