class_name StoichonSystemScene
extends RefCounted
## A solar system's **built scene**: the coordinate frames, geometry, scale bodies and transition
## rules, and the content they were built from.
##
## The content is authored ([StoichonSolarSystem], a `Resource`); this half owns the nodes, because a
## resource is cached and shared and must not reference them. Bodies are placed by solving their
## orbits at the system's start time, or at their fixed position.
##
## A body that is not `landable` gets geometry and a scale body but no frames — it is something
## to fly past or into, not somewhere to go.

const Frame := preload("res://addons/stoichon/coordinate/frame.gd")
## **How much further out the exit threshold sits than the entry**, so a crossing has hysteresis rather
## than flickering. The band's ceiling is the exit threshold, so the local unit has no step either side.
const ORBITAL_EXIT_FACTOR := 1.2
const FrameTree := preload("res://addons/stoichon/coordinate/frame_tree.gd")
const TransitionRule := preload("res://addons/stoichon/coordinate/transition_rule.gd")
const ScaleBody := preload("res://addons/stoichon/travel/scale_body.gd")
const Proximity := preload("res://addons/stoichon/travel/proximity.gd")

## Frame ids an asset owns, so the player can be *inside* something they own. Nothing can be entered
## yet; the ids exist so a location can name one when it can.
const ASSET_FRAME_PREFIX := "asset:"


## The authored content this scene was built from.
var content: StoichonSolarSystem

var name: String ## read from the primary star
var bodies: Array[StoichonSceneBody] = []

## Built by build().
var container: Node3D
var system_frame: StoichonFrame
var frame_tree: StoichonFrameTree

var start_body_id: String
var start_altitude: float
## Which side of the start body to begin on; zero means the side facing the star.
var start_direction: Vector3 = Vector3.ZERO

## The world's clock at the beginning of a story that has not been played yet.
var start_time: float = 0.0

## The environment the scene built — its tonemap, its background and its ambient. **Not Godot's volumetric fog**: the
## air was that once, and it was removed on 2026-10-13 because a FogVolume cannot render a sky. Nothing here touches
## `environment.volumetric_fog_enabled`, and a comment that said it did outlived the mechanism by two months.
var environment: Environment
## The background sky: the real star field. Null when the catalogue did not load, in which case the
## environment keeps a flat background colour rather than rendering a black sky that reads as a bug.
var star_sky: StoichonStarSky
var celestial: StoichonCelestialDome
var _framing: StoichonFraming
## The baked surface maps, one cache for the whole system.
var _distributions := StoichonSurfaceDistribution.new()
## **The patch pipeline** — the walk, the rebuild and the publish, and the numbers the tree's counts come from.
## One call in per frame and one report out; the bodies are handed to it rather than reached for. See
## `StoichonScenePatches` for why it is a file of its own.
var patches := StoichonScenePatches.new()
## **The air** — derived, built as a shell, published once and then per frame, and gated by its own
## resolution. One call in per body per frame and nothing read back. See `StoichonAir`.
var air := StoichonAir.new()
## **The rings and the belts** — the bands a system's content draws as sheets, the rock managers their
## spots become, and the populations that are rocks rather than bodies. See `StoichonSceneRings`.
var rings := StoichonSceneRings.new()
## **The cloud decks** — the stack a body's air condenses into, and the one cache of their baked maps. One
## call in per body per frame and one report out. See `StoichonDeckStack`.
var deck_stack := StoichonDeckStack.new()
## **Draw the bodies' tessellation instead of the bodies.** Set by the game's wireframe toggle; read by
## `update_lod`, which swaps the line meshes and an unshaded white material in and out. Off, and nothing
## changes — it is a debug view, not a mode the renderer has to reason about.
var wireframe := false
## **`render.mode` is `rendered`**: the ground is drawn from its surface stack. **`rendered` is the mode that draws
## the real surface, so nothing here hides a body for it** — the branch this platform came from had no texture at all and
## used a flag to draw nothing; there is a map on every body now, so the only thing the mode decides is whether the
## fragment reads it.
var flat_shaded := true
## The frame the last `update_lod` ran in, so a change of frame can be seen and paid for.
var _last_frame_id := ""
## **A child's bond albedo, derived once and held** — it is a constant of the content, and the moonlight that reads it
## is per frame. Keyed by body id; the standing policy is to hold what cannot change while playing.
var _planetshine_albedo := {}
## **The moon's pair as it was last published**, per body — `(direction.xyz, light)`. **This is what keeps the per-frame
## derivation cheap**: the orbital positions do not move today, so the pair is constant and the uniform writes are
## skipped; and the comparison is what makes it publish again by itself the day the clock starts placing bodies, which is
## why this is a cache of the VALUE and not a "published once" flag.
var _planetshine_published := {}
## The star's colour last written, per body — see the volume's `star_colour` publish.
var _star_colour_published := {}
## The star depth the ambient was last summed to. The ambient is the star field's own illuminance, and
## summing it walks the whole catalogue, so it is recomputed when this changes rather than every frame.
var _ambient_depth := -1.0
## World-clock seconds at which the orbital elements are stated — the content's `epoch`.
var _epoch_time: float = 0.0
## The star as a light source; null until build(). The node is `star_light.light`.
var star_light: StoichonStarLight


static func from_file(path: String) -> StoichonSystemScene:
	var loaded: Variant = load(path)
	if loaded == null or not (loaded is StoichonSolarSystem):
		push_error("StoichonSystemScene: '%s' is not a solar system" % path)
		return null
	# A resource is shared, and building hangs nodes off what it is given: work on a copy, so two
	# scenes cannot fight over one authored system.
	var copy: StoichonSolarSystem = loaded.duplicate(true)
	return from_content(copy)


static func from_content(content: StoichonSolarSystem) -> StoichonSystemScene:
	if content == null:
		return null
	var scene := StoichonSystemScene.new()
	scene.content = content
	scene.name = content.system_name()
	scene._framing = content.framing if content.framing != null else StoichonFraming.new()
	scene._epoch_time = StoichonWorldTime.clock_at_epoch(content.epoch)
	scene.start_body_id = content.start_body_id
	scene.start_altitude = content.start_altitude
	scene.start_direction = content.start_direction
	scene.start_time = content.start_world_time
	for entry in content.bodies:
		scene.bodies.append(StoichonSceneBody.from_content(entry, _materials()))
	return scene


## The material table a scene derives from: the one the engine ships. Held so one load serves every
## body rather than one per body.
static func _materials() -> StoichonMaterialTable:
	return StoichonMaterialTable.engine_table()


## **The content revision this scene came from, DERIVED rather than authored.** A save records it so a
## mismatch is visible rather than silent — and it was silent for months, because `content_version` was
## a constant `1` in the content and nothing bumped it when twenty moons were added. A save could not
## tell that a body it named had gone, so the loader placed the player at the origin of a frame that no
## longer existed.
##
## The authored number stays as a floor an author can raise by hand, for a change the identity below
## cannot see; what actually moves it is every body's and population's `id`, with a body's radius and a
## population's count beside them. Deterministic across runs and machines, so two builds of one content
## agree.
func content_version() -> int:
	if content == null:
		return 0
	var shape := PackedStringArray([str(content.content_version)])
	for body in content.bodies:
		if body == null:
			continue
		shape.append("%s/%.3f" % [body.id, body.radius])
	for population in content.populations:
		if population == null:
			continue
		shape.append("%s/%d" % [population.id, population.count])
	return hash(shape)


## **Let a body go that was built for a moment** — a rock that has left the field. Its frame goes first,
## so the observer is never left standing in a coordinate space that is about to be freed, and
## [method FrameTree.discard] puts them back in the enclosing one if they were.
func discard_body(body: StoichonSceneBody) -> void:
	if body == null:
		return
	if body.orbital != null:
		frame_tree.discard(body.orbital)
		body.orbital = null
	if is_instance_valid(body.node):
		# **`free`, not `queue_free`.** A discarded body is one whose spot stopped being offered, and `queue_free`
		# leaves the node in the tree until the end of the frame — so a body that no longer exists still draws for
		# the rest of the frame it died in, and a leak test cannot tell a pending free from a leak. Nothing here
		# runs inside the node's own callback, so freeing it now is safe.
		body.node.free()
		# **And the field goes with it.** A freed instance is not null, so every `body.node != null` guard in this
		# file answered *yes* to a corpse — which is a use-after-free the moment anything iterates `bodies` after a
		# discard, and a `parents[body.node] = parent` that keys a dictionary by freed memory.
		body.node = null


## Build the solar system's scene under `parent`. The observer is the caller's business: set
## `frame_tree.observer` and call `enter_frame()` afterwards.
func build(parent: Node) -> StoichonSystemScene:
	container = Node3D.new()
	container.name = "SolarSystem"
	parent.add_child(container)

	_add_lighting()

	system_frame = Frame.new()
	system_frame.name = "System"
	system_frame.kind = Frame.Kind.SPACE
	system_frame.frame_id = Frame.SYSTEM_ID
	system_frame.travel_length_min = _framing.system_band.x
	system_frame.travel_length_max = _framing.system_band.y
	container.add_child(system_frame)

	frame_tree = FrameTree.new()
	frame_tree.name = "FrameTree"
	frame_tree.automatic = false # stepped explicitly, so the order with the observer's own step
	container.add_child(frame_tree)
	frame_tree.register(system_frame)

	_place_bodies()
	for body in bodies:
		_build_body(body)
	# **Every map is baked, so let go of the device.** Nothing bakes during flight by design, and a local
	# `RenderingDevice` alive for the length of a session is both the teardown segfault and the risk
	# `StoichonSurfaceDistribution.prepare()` exists to remove.
	_distributions.close()
	# **The rings and the belts, and then their shadows** — after the lighting, because a shadow is cast by the
	# star. One call in: the content, the bodies, the primary and the scene whose body lifecycle a ring rock joins.
	rings.build(content, bodies, star(), self)
	rings.bake_shadows(star())
	# **Every task added must be awaited before the engine goes away**, or the exit segfaults with no
	# output at all — the pool has to free what the task allocated. A rebuild is milliseconds, so the join
	# is one poll long.
	container.tree_exiting.connect(await_patch_builds)
	# **And the bake device, on the same signal.** A local `RenderingDevice` left alive to be destroyed at
	# teardown segfaults the process on exit, and the exit that matters here is not the player's: the engine's
	# own `--quit-after` tears the tree down without going anywhere near `main.gd`'s exit button.
	container.tree_exiting.connect(close)
	return self


## **The rings, once a drawn frame** — the eye's angle, the band's own radiance, and the few uniforms the shader
## needs. The machine is `StoichonSceneRings`; this supplies the three things it may not go and find.

## **The transparent stack, ordered per body.** Evert, 2026-12-07: *"I think that is the proper way, we draw per body."*
##
## One static list served "order the layers of one planet" and was asked to also serve "order the layers of several
## bodies at different distances", and it cannot. Standing on Titan, Titan's air (a shell at priority 0, centred a few
## thousand kilometres away) tied with Saturn's air (also 0, centred 1.2 million kilometres away) — and Saturn's decks
## and rings, at 1 and 100, drew **after** every body's air, so the cloud cover of a distant planet ignored the haze
## in front of it while that planet's own atmosphere did not.
##
## So each body that wears anything transparent gets its own **band**, assigned from its distance to the eye: the
## farthest band first, the nearest last, which is the back-to-front order a single stack would have had.
##
## Inside a band, the order is the one the layers already had, with one flip. **`band_layout()` below is the record of
## it** — a second copy of the table here is the copy that went stale.
##
## Sixteen slots a band, eight bands; bodies wearing transparent layers are a handful at once, and the clamp is named
## rather than silent.
const BAND_SLOTS := 16
const BAND_MAX := 7


## **One body's share of a band, in slots** — the deck stack, the air, and the ring, in the only orders this
## project allows. Two cases, and each satisfies Evert's rule for the rings (a shell between the eye and a ring
## draws over it, a ring between the eye and a shell draws over that):
##
##     eye outside the air:  air 0 · decks 1 … n · sheet n+1 · rocks n+2 · volumes n+3 …
##     eye inside the air:   sheet 0 · rocks 1 · air 2 · decks 3 … n+2 · volumes n+3 …
##
## **A RING IS TWO SLOTS.** `StoichonRingView.set_priority` writes the dust sheet one below its rocks, so a band
## that reserved one slot put the sheet on the slot underneath the ring — the planet's topmost cloud deck — and two
## materials at one priority are ordered by nothing (Godot's alpha sort is an introsort, not a stable sort). The
## clouds then composited over the sheet, and the rocks were the only half of the ring left on top. Evert,
## 2026-12-12: *"its the cloud layer that is drawn over the rings."*
##
## **The stack's height is derived, not clamped to a literal.** `mini(rank, 3)` tied the fifth deck onward on one
## priority, and their draw order was whatever the sort happened to be; the ring was then placed at a fixed +5 that
## the stack could overtake. Here the ring is placed *after* the stack it belongs to, so both the tie and the
## overtake need the band to run out — which is `BAND_SLOTS` 16 against a body with thirteen decks, and content
## decides that, so it is bounded rather than impossible.
static func band_layout(inside: bool, decks: int, volumes := 0) -> Dictionary:
	# What a band spends besides its decks: the air, the ring's sheet and rocks, and **one slot per volume**. A body
	# with two cloud layers has two volumes, and giving them one slot between them is the tie this project has paid for
	# three times — equal priorities are ordered by nothing and the sort is not stable.
	var count := clampi(volumes, 0, BAND_SLOTS - 3)
	var first := 3 if inside else 1
	var stack := clampi(decks, 0, BAND_SLOTS - 3 - count)
	var slots: Array[int] = []
	for rank in decks:
		slots.append(first + mini(rank, stack - 1))
	var volume_slots: Array[int] = []
	for index in count:
		volume_slots.append(first + stack + (0 if inside else 2) + index)
	return {
		"decks": slots,
		"air": 2 if inside else 0,
		# **The volumes draw LAST, on top of every other layer of the body.** Evert, 2026-12-12: *"the volumetric
		# shader needs to draw last, on top of all the other shaders."* The medium the eye is inside is nearer than
		# anything behind it, and the deck writes depth at the same distance as the prism's far wall, so anything
		# earlier would reject it. One slot EACH, ordered by the deck's own altitude order.
		"volumes": volume_slots,
		"ring": 1 if inside else first + stack + 1,
	}


func _assign_transparent_bands(bodies: Array, observer: Vector3) -> void:
	var carried: Array = []
	for body in bodies:
		if not is_instance_valid(body.node):
			continue
		# **Only what is actually DRAWN takes a band.** A body whose shell and decks are switched off — too far to
		# resolve, or culled — must not consume one: Sol has forty significant bodies and eight bands, so counting them
		# all clamped the nearest and the farthest onto the same band and left Saturn and Titan sharing one, which is
		# the very tie the bands exist to break.
		var air_drawn: bool = body.air_shell != null and body.air_shell.visible
		var deck_drawn := false
		for deck in body.decks:
			if is_instance_valid(deck.node) and deck.node.visible:
				deck_drawn = true
				break
		var ring_drawn := false
		for view: Node3D in rings.views:
			if view.get_parent() == body.node and view.visible:
				ring_drawn = true
				break
		if not (air_drawn or deck_drawn or ring_drawn):
			continue
		carried.append([observer.distance_to(body.node.global_position), body])
	# **Farthest first**, so band 0 is the most distant body and its whole stack is drawn before anything nearer.
	carried.sort_custom(func(a, b): return a[0] > b[0])
	for index in carried.size():
		var body: StoichonSceneBody = carried[index][1]
		var base: int = mini(index, BAND_MAX) * BAND_SLOTS
		# **The decks keep the order the eye gave them, and are only REBASED into the band.** Their stack is flipped
		# per frame by `_publish_body_frame` — from below the top deck draws first, from above the bottom one does — so
		# re-deriving the order here from `index` would undo that and put the far deck in front.
		# **Is the eye inside this body's air?** The same comparison `air.gd`'s band uses, and it decides where the
		# shell and the rings sit relative to each other.
		var inside := (
			body.sky_top > 0.0
			and observer.distance_to(body.node.global_position) < body.radius + body.sky_top
		)
		# **THE DECKS DRAW AFTER THE AIR, ALWAYS.** That is a settled order — see `body_renderer.gd`'s note: with the
		# deck below the air, Saturn's thick atmosphere composites over it and buries it, which is a blue ball. My first
		# band put the decks *under* the shell and did exactly that again, which is why the cloud structure washed out
		# as the air in front of it thickened with distance, leaving the atmosphere and no dimming.
		var ordered: Array = body.decks.duplicate()
		ordered.sort_custom(func(a, b): return a.material.render_priority < b.material.render_priority)
		var volume_count := 0
		for deck in body.decks:
			if deck.volume != null:
				volume_count += 1
		var layout := band_layout(inside, ordered.size(), volume_count)
		var deck_slots: Array[int] = layout["decks"]
		for rank in ordered.size():
			ordered[rank].material.render_priority = base + deck_slots[rank]
		if body.air_shell != null and body.air_shell.material_override != null:
			(body.air_shell.material_override as ShaderMaterial).render_priority = base + int(layout["air"])
		for view in rings.views:
			if view.get_parent() == body.node:
				view.set_priority(base + int(layout["ring"]))
		# **One slot per volume**, because a body with two cloud layers has two of them and they are nested balls at
		# different altitudes — the one the eye is inside must draw over the one beyond it, and at equal priority that
		# is decided by nothing. `ordered` is the decks in the eye's own order, so the volumes follow the same order.
		var volume_slots: Array[int] = layout["volumes"]
		var placed := 0
		for deck in body.decks:
			if deck.volume == null:
				continue
			deck.volume.set_priority(base + volume_slots[mini(placed, volume_slots.size() - 1)])
			placed += 1


## The ring views the system built, for tests and for anything that needs to see what a ring is drawn as.
func ring_views() -> Array[StoichonRingView]:
	return rings.views


## **The rings, once a drawn frame** — the eye's angle, the band's own radiance, and the few uniforms the shader
## needs. The machine is `StoichonSceneRings`; this supplies the three things it may not go and find.
func update_rings(pixel: float, observer: Vector3, camera: Camera3D = null) -> void:
	rings.update(pixel, observer, camera, star(), star_light, _materials())


## **A ring is one object seen from every angle, so it is built whole** — its particles are generated in the
## planet's frame at build and never touched again. That is the opposite of the belt, which is a density and
## can only be seen where the observer is.
##
## Every ring also owns a body manager, so its spots become rocks through the same lifecycle a moon has.










func body_by_id(id: String) -> StoichonSceneBody:
	for body in bodies:
		if body.id == id:
			return body
	return null


func scale_bodies() -> Array[StoichonScaleBody]:
	var list: Array[StoichonScaleBody] = []
	for body in bodies:
		if body.scale_body != null:
			list.append(body.scale_body)
	return list


## **What it is like where the observer is**, for the body nearest to them — the HUD's sensor column, and
## anything else that wants conditions rather than the model's parts.
##
## **One call rather than four.** Pressure and temperature come from
## `StoichonAtmosphereModel.conditions_at`, which derives the surface temperature, the lapse rate and the
## scale height from the two inputs this scene can be trusted with, and `equilibrium_temperature` is not
## `reference_temperature` — the 518 K Venus behind that sentence is in `condensation_levels`.
##
## **Gravity is at the EYE**: `GM/r²` with `r` the distance from the body's centre, so a thousand kilometres
## up reads 7.3 m/s² on Earth against 9.8 on the ground. The air's own laws keep the SURFACE gravity
## because they are the body's, and do not move with the observer.
##
## Returns `{body, altitude, gravity, pressure, temperature}` — body null when nothing is near, and an
## airless body answering pressure 0 rather than dropping the reading. Metres, m/s², pascals and kelvin.
func conditions_at(position: Vector3) -> Dictionary:
	var body := _nearest_body_to(position)
	if body == null or body.content == null:
		return {"body": null, "altitude": INF, "gravity": 0.0, "pressure": 0.0, "temperature": 0.0}
	var centre: Vector3 = body.position
	if is_instance_valid(body.node):
		centre = body.node.global_position
	var from_centre := maxf(centre.distance_to(position), 1.0)
	var altitude := maxf(from_centre - body.radius, 0.0)
	var gravity := StoichonAtmosphereModel.GRAVITATION * body.content.mass / (from_centre * from_centre)
	var light := _light_at(body)
	var materials := _materials()
	var equilibrium := 0.0
	if light.x > 0.0 and light.y > 0.0:
		equilibrium = StoichonAtmosphereModel.equilibrium_temperature(
			body.content, materials, light.x, light.y
		)
	if body.content.atmosphere == null:
		return {
			"body": body, "altitude": altitude, "gravity": gravity,
			"pressure": 0.0, "temperature": equilibrium,
		}
	var air := StoichonAtmosphereModel.conditions_at(
		body.content.atmosphere,
		materials,
		StoichonAtmosphereModel.surface_gravity(body.content),
		equilibrium,
		altitude,
		body.content
	)
	return {
		"body": body,
		"altitude": altitude,
		"gravity": gravity,
		"pressure": air["pressure"],
		"temperature": air["temperature"],
	}


## The body whose SURFACE is nearest to a point — the same question `Proximity` answers for the flight
## controller, asked of the scene's own bodies so their content comes with them.
func _nearest_body_to(position: Vector3) -> StoichonSceneBody:
	var nearest: StoichonSceneBody = null
	var best := INF
	for body in bodies:
		if body == null:
			continue
		var centre: Vector3 = body.position
		if is_instance_valid(body.node):
			centre = body.node.global_position
		var distance := maxf(centre.distance_to(position) - body.radius, 0.0)
		if distance < best:
			best = distance
			nearest = body
	return nearest


## Every mesh in the system, so a debug key can hide or re-tessellate all of it.
func meshes() -> Array[MeshInstance3D]:
	var list: Array[MeshInstance3D] = []
	for body in bodies:
		if body.mesh != null:
			list.append(body.mesh)
	return list


## The bodies worth marking, in file order. Content decides which those are.
## For every **moon**, the body it orbits — keyed by the moon's node, so the navigation overlay can
## tell a moon's marker from a planet's without knowing anything about the system's structure.
##
## **Moons only.** A planet's own `parent_id` is its star, and "hidden by the thing you orbit" is not
## the same claim at all there: a star's disc is a fraction of a pixel from any distance, so the rule
## would hide planets for being roughly in the Sun's direction — which is where they spend half of
## every orbit. A moon is the case where the parent really does dominate what you can see.
##
## A fact about the system rather than about a frame, so it is built once.
func orbit_parents() -> Dictionary:
	var parents := {}
	for body in bodies:
		if body.kind != "moon" or not is_instance_valid(body.node):
			continue
		var parent := body_by_id(body.parent_id)
		if parent != null and is_instance_valid(parent.node):
			parents[body.node] = parent
	return parents


func significant_nodes() -> Array[Node3D]:
	var list: Array[Node3D] = []
	for body in bodies:
		if body.significant and is_instance_valid(body.node):
			list.append(body.node)
	return list


## Where a fresh story puts the ship: above the start body, **on the side facing the star** unless
## content says otherwise.
##
## The default matters. A fixed +X put the ship on whichever side of the body happened to face *away*
## from the star — Earth sits at +X and the star is at the origin, so +X is night — and every fresh
## story began in the dark. That read as two unrelated faults: *"the scene looks too dark"* and *"I
## don't see the air at all"*, because volumetric fog needs light to be seen.
func ship_start() -> Vector3:
	var body := body_by_id(start_body_id)
	if body == null:
		return Vector3.ZERO
	var outward := start_direction
	if outward.length() < 0.5:
		outward = -body.node.global_position.normalized()
		if outward.length() < 0.5:
			outward = Vector3.RIGHT # the start body is the star itself
	return body.node.global_position + outward.normalized() * (body.radius + start_altitude)


## How far the camera must be able to see to draw this system: the outer edge of the system frame's
## band. **A body beyond the far plane is not drawn at all**, which reads as a missing body rather
## than a clipped one — Sol sat 0.67 au away from a camera whose far plane was 1e11 m, which is less
## than one au, so pointing at it drew nothing.
func view_distance() -> float:
	if system_frame == null:
		return 1.0e11
	return system_frame.travel_length_max


## Point the star's light correctly for something at `position`, and set its strength for that
## distance. A single directional light cannot light a whole system from a star, so it lights
## wherever the player is: the planet you are at is lit from the right side, and a planet on the far
## side of the star is lit from its own side rather than the near one. That is also the only distance
## whose illuminance is worth computing, because it is the only one the player can see.
func aim_sun_at(position: Vector3) -> void:
	if star_light == null:
		return
	var star_body := star()
	var origin := Vector3.ZERO
	if star_body != null and is_instance_valid(star_body.node):
		origin = star_body.node.global_position
	star_light.aim_at(position, origin)


func star() -> StoichonSceneBody:
	for body in bodies:
		if body.kind == "star":
			return body
	return null


func body_for_surface_frame(frame: StoichonFrame) -> StoichonSceneBody:
	for body in bodies:
		if body.surface == frame:
			return body
	return null


## **The body whose air this frame is inside** — its atmosphere or surface frame, and null in space.
##
## Both are inside the body's air and the system frame is not, so this is the containment the frames
## already express rather than a second opinion about altitude.
func air_body(frame: StoichonFrame) -> StoichonSceneBody:
	for body in bodies:
		if body.atmosphere == frame or body.surface == frame:
			return body
	return null


## **How far the nearest air shell's far side is**, from an arbitrary position — the far plane must reach it, or
## the shell is cut by the plane and a plane through a sphere is a CIRCLE.
##
## Evert, 2026-11-22: *"When I get near a ring rock, the atmosphere stops rendering in a circle on Saturn. It
## happens when I enter the frame of the rock."* A rock's frame is `Frame.Kind.ORBITAL`, whose far plane is
## `camera.range_orbital` — 1e8 m — and the ship out in the rings is further than that from Saturn's outer air, so
## the plane crossed the shell. Every other frame either is SPACE or stands in a body's own air, and both raise the
## plane past the sky; a rock's neighbourhood had nothing to raise it.
##
## Zero when no body near enough has air.
func air_reach_from(position: Vector3) -> float:
	var nearest := INF
	for body in bodies:
		if body.air_shell == null:
			continue
		var reach := position.distance_to(body.node.global_position) + body.radius + body.sky_top
		nearest = minf(nearest, reach)
	return 0.0 if nearest == INF else nearest


## How far away the sky can be, from an observer inside this frame. Zero in space, where there is
## none.
##
## **The camera's far plane has to reach this or the sky is simply not drawn**, and the number is much
## larger than it looks. The air is a *thin skin* — 100 km over a 6,371 km planet — so the distance
## out to it is ~100 km straight up and ~1,130 km at the horizon. A far plane of 200 km, which is what
## `camera.range_surface` defaulted to, therefore drew the sky above 29° elevation and left everything
## from there down to the horizon beyond the plane: a black ring around the observer. It read as
## *"something black surrounding you"* at the surface, and vanished at 2 km because that is where the
## frame changes to the atmosphere frame and its 10,000 km range.
##
## **And the longest ray is not the horizontal one.** For an observer at radius `r`,
##
##     t(elevation) = -r sin(elevation) + sqrt((r sin(elevation))^2 + outer^2 - r^2)
##
## and `dt/d elevation` is negative everywhere — so `t` is *maximised* by the most negative elevation
## that still misses the planet, which is the ray that **grazes the limb and then climbs out**:
##
##     t_max = sqrt(r^2 - planet^2) + sqrt(outer^2 - r^2)
##             the horizon distance     the horizon exit
##
## At 1.5 km that is 138 km + 1,133 km = **1,272 km**, and the first version of this returned only the
## second term — 138 km short, which clipped a 1,460-pixel arc of haze exactly where the sky is
## brightest. Evert: *"the atmosphere that you look through is still much bigger radius."*
##
## Maximised over every altitude inside the air the two terms are equal, so the worst case is neat:
## `sqrt(2) * sqrt(outer^2 - planet^2)`. Earth derives 1,603 km — and this is a floor on `far`, so it
## is the cheap side to be generous on.
func sky_reach(frame: StoichonFrame) -> float:
	var body := air_body(frame)
	if body == null:
		return 0.0
	# **The body's own air top**, not the framing's altitude: a giant's air is worth reaching far
	# higher than 100 km, and the far plane has to reach wherever the air actually ends.
	var outer := body.radius + body.sky_top
	return sqrt(2.0 * (outer * outer - body.radius * body.radius))


## Put a body's landing zone on the surface directly under `point`, with local up pointing away
## from the body's centre.
##
## The Coordinate doc's surface frame is "relative to landing zone", so the zone sits wherever
## the ship came down rather than at one fixed site — otherwise landing anywhere but that site
## would put the ship millions of metres from its frame's origin, which defeats the frame.
## **The SURFACE FRAME's origin, put on the ground under a point** — and nothing else.
##
## **There is no landing-zone quad and there has not been one since 2026-10-28.** It was a dark 4 km
## `PlaneMesh` with five amber boxes round it at a 600 m radius, a scale reference from before the ground
## subdivided; Evert, flying it: *"there is a box that pops up on the surface of the planet once you are close
## enough… It has some yellow pillars standing on it, all of that must go."* It went, `StoichonFraming.pad_size`
## went with it, and **nothing replaced it** — the subdivision is the instrument now.
##
## What this function moves is a `StoichonFrame` of kind `SURFACE`: the coordinate space that makes "landed on
## Nix" a frame and gives the last metre of travel its own band. The name says `surface_frame` because the old
## one said `landing_zone` and misled a reader into hunting for the quad that no longer exists.
func place_surface_frame(body: StoichonSceneBody, point: Vector3) -> void:
	if body.surface == null or not is_instance_valid(body.node):
		return
	var outward := (point - body.node.global_position).normalized()
	if outward.length() < 0.5:
		outward = Vector3.RIGHT
	var reference := Vector3.BACK
	if absf(outward.dot(reference)) > 0.999:
		reference = Vector3.RIGHT
	var tangent := (reference - outward * outward.dot(reference)).normalized()
	var basis := Basis(tangent, outward, tangent.cross(outward))
	body.surface.global_transform = Transform3D(basis, body.node.global_position + outward * body.radius)


## Landing: the zone moves under the ship, and then the ship is put back where it was. The
## frame moved; the ship did not.
func _on_frame_changed(observer: Node3D, _from: StoichonFrame, to: StoichonFrame) -> void:
	if observer == null or to == null or to.kind != StoichonFrame.Kind.SURFACE:
		return
	_aim_zone_under(observer, to)


## Put the landing zone under whatever is standing on it, without moving that thing.
func _aim_zone_under(subject: Node3D, frame: StoichonFrame) -> void:
	var body := body_for_surface_frame(frame)
	if body == null:
		return
	var keep := subject.global_transform
	place_surface_frame(body, keep.origin)
	subject.global_transform = keep
	# **And reset the interpolator AGAIN, because the subject's PARENT moved — not the subject.**
	#
	# This is the same trap `StoichonFrameTree.enter_frame` documents, one step further on: it resets the
	# interpolation when the observer is reparented, and then this function moves the frame the observer is
	# now a child of. The pose is written back so nothing has moved, but the *interpolator* was reset
	# against the frame's old transform, so the pose it holds is the one from before the move. With physics
	# interpolation on, the renderer then draws the ship — and the camera hanging off it — **gliding** from
	# where the frame used to be, which on the first landing is the build-time landing zone, a hemisphere
	# away. A frame rendered from there has no ground in it at all: the metre's mean collapses, it clamps to
	# `MAX_MULTIPLIER`, and a 32-stop correction in one frame is the white flash Evert sees at 1.7 km, at
	# exactly the moment the frame changes to `surface` — and only the first time, because afterwards the
	# zone is already under the ship and the move is nothing.
	subject.reset_physics_interpolation()


## Put the observer where a save says it was, and answer whether the system still had the frame that
## save named. A frame that is gone means the thing stands at the frame that remains, at its origin
## — the stored position would mean something else there.
##
## Note what is *not* restored: a surface frame's placement is the system's business (the zone moves
## under you as you land), so the saved position is where you were **in your locale**, not a point on
## a globe. Nothing here changes when terrain arrives; a surface will need its own placement.
func place_observer(location: StoichonLocation) -> bool:
	if frame_tree.observer == null or location == null or not location.is_set():
		return false
	var exact := frame_tree.frame_by_id(location.frame_id)
	if exact == null:
		# **A save that names a frame the system no longer has goes to the system's START, not to that
		# frame's origin.** The fallback used to resolve a surviving frame and place the observer at
		# `Vector3.ZERO` in it — which for the system frame is the centre of the star and for a surface
		# frame the centre of its body. Evert saw the result once: *"on the surface of Sol"*. The start
		# position is the one placement in the system somebody chose, and `ship_start()` answers it for a
		# system with no `start_body_id` too.
		if system_frame == null:
			return false
		frame_tree.place_in_frame(frame_tree.observer, system_frame, ship_start())
		frame_tree.enter_frame(system_frame)
		return false
	frame_tree.place_in_frame(frame_tree.observer, exact, location.position)
	frame_tree.enter_frame(exact)
	if exact.kind == Frame.Kind.SURFACE:
		_aim_zone_under(frame_tree.observer, exact)
	return true


func _parent_id_of(body: StoichonSceneBody) -> String:
	if body.content != null and body.content.primary:
		return ""
	if not body.parent_id.is_empty():
		return body.parent_id
	return _primary_id()


func _primary_id() -> String:
	var primary := content.star() if content != null else null
	return primary.id if primary != null else ""


## Place every body in the system frame: the primary where it stands, everything else by solving
## its orbit at the start time, relative to whatever it orbits.
##
## Order is dependency, not file order — a moon is placed relative to its planet — and a body whose
## parent is not in the system says so instead of quietly landing at the origin, which is inside
## the star.
func _place_bodies() -> void:
	var placed := {}
	var pending: Array[StoichonSceneBody] = bodies.duplicate()

	for _pass in bodies.size() + 1:
		if pending.is_empty():
			break
		var progressed := false
		for body in pending.duplicate():
			var parent_id := _parent_id_of(body)
			if not parent_id.is_empty() and not placed.has(parent_id):
				continue
			var origin: Vector3 = placed.get(parent_id, Vector3.ZERO)
			body.position = _position_of(body, origin, parent_id)
			placed[body.id] = body.position
			pending.erase(body)
			progressed = true
		if not progressed:
			break

	for body in pending:
		push_warning(
			"StoichonSystemScene: '%s' orbits '%s', which is not in this system" % [body.id, body.parent_id]
		)
		body.position = body.fixed_position


## Where a body sits, given where its parent sits. A body with no orbit does not move; one with an
## orbit is solved, and does not move either when its parent's mass is not known — a body whose
## mass has not been derived yet should stand still rather than drift wrongly.
func _position_of(body: StoichonSceneBody, origin: Vector3, parent_id: String) -> Vector3:
	if body.orbit == null:
		return body.fixed_position
	var parent := body_by_id(parent_id)
	var parent_mass := 0.0
	if parent != null and parent.content != null:
		parent_mass = parent.content.mass
	var body_mass := 0.0
	if body.content != null:
		body_mass = body.content.mass
	# Two bodies, so G(M + m) — a giant's own mass measurably shortens its own orbit.
	var mu := StoichonKepler.mu_of(parent_mass + body_mass)
	return origin + StoichonKepler.position_at(body.orbit, mu, start_time + _phase_offset(body, mu), _epoch_time)


## **Where in its orbit a body is, when the content does not say.**
##
## Every moon in `sol.tres` carries `mean_anomaly_at_epoch = 0.0`, which is not a measurement — it is the field left
## alone — and a system where every moon of a planet shares one anomaly puts them all on **one straight line out of
## the planet**, at different distances. Evert, 2026-11-12: *"All the moons are placed in straight lines, which is
## highly unlikely and looks wrong."* Correct, and it was the data being trusted rather than derived.
##
## **Zero means "derive it"**, the same convention `mass = 0.0` already uses, and the phase comes from the body's own
## address: the same body is in the same place every load, two bodies are not in the same place, and nothing is
## authored. A shift of *time* rather than of angle, so exactly one turn of the orbit moves the body once round and
## nothing else about the solve changes.
##
## The planets are untouched: their anomalies are real J2000 values from JPL, and a time shift would move Earth off
## the perihelion distance the calibration asserts.
func _phase_offset(body: StoichonSceneBody, mu: float) -> float:
	if body.orbit == null or body.orbit.mean_anomaly_at_epoch != 0.0:
		return 0.0
	var period := StoichonKepler.period(body.orbit, mu)
	if period <= 0.0:
		return 0.0
	return period * float(absi(hash(body.id)) % 100000) / 100000.0


## **Build one more body into the scene, outside the system's own list.**
##
## A population's fragments are bodies and are built by [method _build_body] — the same node, the same
## frame, the same dispatch, the same placement Evert, 2026-11-14: *"We wrote the irregular body
## function to be re-used, not copied."* The first version of the fragment path copied the node creation
## and the builder call into a second class instead.
##
## **They are not places**, which is why they are not appended to [member bodies]: markers,
## `significant_nodes()` and the save all read that list, and 24 transient rocks in it would be wrong.
func add_body(content: StoichonSystemBody, where: Vector3) -> StoichonSceneBody:
	if content == null:
		return null
	var body := StoichonSceneBody.from_content(content, _materials())
	body.position = where
	_build_body(body)
	return body


## **A rock's neighbourhood: the frame entered `orbital_radii` radii above its surface.** Only bodies that
## have nothing else get one — see the call site. Sized by the body, so a 28 m rock's is 560 m wide, which
## is what lets a population of two dozen each have one: **two of them can never both contain the ship**. The band's ceiling is the exit threshold, so the unit never has a step at a
## crossing, and its floor is the surface band's, which is where the crawl comes from.
func _add_orbital_frame(body: StoichonSceneBody) -> void:
	var altitude := body.radius * _framing.orbital_radii
	if altitude <= 0.0:
		return
	body.orbital = Frame.new()
	body.orbital.name = "Orbital"
	body.orbital.kind = Frame.Kind.ORBITAL
	body.orbital.frame_id = "%s/orbital" % body.id
	body.orbital.travel_length_min = _framing.surface_band.x
	body.orbital.travel_length_max = altitude * ORBITAL_EXIT_FACTOR
	body.node.add_child(body.orbital)
	frame_tree.register(body.orbital)
	frame_tree.add_rule(
		TransitionRule.new(
			system_frame, body.orbital, body.node, body.radius, altitude, TransitionRule.Direction.ENTER
		)
	)
	frame_tree.add_rule(
		TransitionRule.new(
			body.orbital,
			system_frame,
			body.node,
			body.radius,
			altitude * ORBITAL_EXIT_FACTOR,
			TransitionRule.Direction.EXIT
		)
	)


func _build_body(body: StoichonSceneBody) -> void:
	body.node = Node3D.new()
	# **A node with no name is `@Node3D@1201` on the HUD**, because the markers draw the node's own name and the
	# readout does too. A body always has an id, so that is the fallback — a labelled body names itself.
	body.node.name = body.name if not body.name.is_empty() else body.id
	body.node.position = body.position
	body.node.set_meta("stoichon_body", body.id)
	# **A body's pole is its orbit's normal tilted by its `axial_tilt`** — the content format's own definition,
	# read for the first time here. Nothing is "up" in space: a planet's equator is perpendicular to its axis,
	# and its axis is perpendicular to the orbital plane unless its obliquity says otherwise. So the MESH, whose
	# model-space +Y is its pole, is rotated to the body's real axis, and everything that hangs off the node —
	# bands, decks, air, a ring — inherits it. Evert, 2026-11-16: *"I want the planets to have their proper
	# tilts. If it breaks stuff, we fix the broken stuff. No shortcuts."*
	body.node.basis = Basis(Quaternion(Vector3.UP, StoichonKepler.pole(
		body.content.orbit if body.content != null else null,
		body.content.axial_tilt if body.content != null else 0.0
	)))
	system_frame.add_child(body.node)

	# **A non-planet is not a small planet.** Below the potato radius a body's own gravity never rounded it, and
	# it gets its own builder, its own mesh and its own material — a second mechanism rather than a branch in this
	# one. Evert, 2026-11-08: *"I think what went wrong is that we tried to re-use planets mechanism, and these
	# smaller bodies are something fundamentally different."* Nothing below this line runs for one, so there is no
	# walk to lose its vertices in, no field to displace it, and no switch for any of the code further down to read.
	if StoichonIrregularBody.is_irregular(body, _materials()):
		# **The one frame a rock gets, and the only bodies that need it.** Evert, 2026-11-14: *"units that
		# already had atmospheres ... does not need this; it's only for small things in orbit."* A planet or
		# a round moon has its atmosphere and surface frames, and the crawl at its surface; a rock has
		# nothing, so without this it left the ship on the system frame's 10 km floor and the throttle could
		# not go slow enough to stop beside it — 1,000 m/s against a moon's 10.
		_add_orbital_frame(body)
		StoichonIrregularBody.build(body.node, body, _materials())
		return

	# **The map is baked here, and here only** — `build()` runs inside `_ready`, so this is before the first frame
	# and outside the frame loop. `StoichonSurfaceDistribution.prepare()` records what happens when it is moved into
	# `_process`: the engine's RID pools are exhausted in a few minutes of flight, because a local
	# `RenderingDevice`'s calls are render-thread-only and the device shares the driver with the frame's own.
	#
	# The ramp is then built from the *measured* quantiles, so the picture's band edges are the ones the map
	# actually has. A body with no bands at all — a gas giant, whose visible surface is its deck — keeps its
	# derived colour flat, which is what it was drawn in before.
	var light := _light_at(body)
	var materials := _materials()
	var bands: Array = []
	var entry: StoichonSurfaceDistribution.Entry = null
	# **The field's plan, built once and before anything reads it.** The air's numbers come from the body's own
	# derived state (`Surface — atmosphere effects` in the vault): wear from the surface pressure, the crater
	# density from the system's age, and the smallest crater the air lets through from `p/g`. **The measurement
	# below and the material both take this one object** — a second `plan()` call would be a second chance for
	# the bake and the draw to be told different numbers.
	var wear := 0.0
	var crater_density := 0.0
	var crater_floor := 0.0
	var channel := 0.0
	if body.content != null and body.content.surface != null:
		var pressure := 0.0
		if body.content.atmosphere != null:
			pressure = body.content.atmosphere.surface_pressure
		wear = StoichonSurfaceModel.weathering(pressure)
		crater_density = StoichonSurfaceModel.crater_density(content.age)
		crater_floor = StoichonSurfaceModel.impact_floor(
			pressure, StoichonAtmosphereModel.surface_gravity(body.content)
		)
		# **The liquid verdict, and the canyon gate** — the body's own phase test, not a flag in content.
		channel = StoichonSurfaceModel.channel_strength(body.content, materials, light.x, light.y)
	body.surface_plan = StoichonSurfaceField.plan(
		body.id, body.radius, wear, crater_density, crater_floor, channel
	)
	# **A body with no surface content has no field to displace.** The vertex sphere is still built, because the
	# cloud decks are drawn on copies of it — but nothing moves it, and `amplitude` is the one scale both the
	# translation and `StoichonScenePatches.cover_angle`'s basin term read. Without this a gas giant got Earth's relief law on a ball
	# that is really the top of its atmosphere. Evert, 2026-11-02: *"we don't need to draw the displacement map on
	# to it when the planet has no surface."*
	if body.content == null or body.content.surface == null:
		body.surface_plan.amplitude = 0.0
	# **A star has no field**, so it gets no measurement: `material_for` picks the material by kind, and a star's is
	# `body_star.gdshader`, which reads no `field_*` uniform at all — so a bake would measure a planet's field for a
	# body that draws its own photosphere.
	# The test is on the kind because the kind is what chooses the material (`a star emits, everything else
	# reflects`, the distinction that has been needed twice here), and naming the question is what stopped the
	# last version of this bug (`d57eb39`).
	if body.content != null and body.content.kind != StoichonSystemBody.Kind.STAR:
		body.surface_ocean_fraction = StoichonSurfaceModel.sea_level_percentile(
			body.content, materials, light.x, light.y
		)
		bands = StoichonSurfaceModel.bands(body.content, materials, light.x, light.y)
		entry = _distributions.prepare(body.id, body.surface_plan)
	var quantiles := StoichonSurfaceDistribution.linear_quantiles()
	if entry != null and not entry.quantiles.is_empty():
		quantiles = entry.quantiles
	# **One material per body, and it draws the whole sphere.** There is no sea layer: a liquid is a level, and the
	# layer that drew it assumed the ground's node was a unit sphere, which this lattice's metres-from-an-origin mesh
	# is not. The sea comes back as its own mechanism (a volume, or a level lifted from the sphere) — see the branch's
	# note in `Roadmap`.
	body.mesh_material = StoichonBodyRenderer.material_for(
		body, StoichonBodyRenderer.surface_ramp(bands, quantiles, body.color)
	)
	# **The sea level is `sea_level`: the datum, not a threshold** — the field value the liquid band's own area share
	# implies, measured off this body's own distribution. Nothing culls on it; a translated vertex measures
	# `height - sea_level` from it, and a body's altitude, the framings' bands and a deck's condensation level all
	# measure from the same sphere.
	#
	# **Kept on the body as well as on the material**, because two consumers need the same number now: the shader colours
	# the coast from it and the translation stands the land up from it. A second reading would be a second chance for
	# them to disagree, and the fault when they do is a coastline that fights itself.
	if entry != null and not entry.quantiles.is_empty():
		body.sea_level = entry.value_at(body.surface_ocean_fraction)
		# **The field's real extremes, not the ±1 it is nominally bounded by.** Measured on Earth: **-1.139 to +1.516**,
		# because the shares are summed and the warp pushes past the normaliser — so a translation that divided by the
		# nominal span put the highest ground at 35 km instead of 8.9. Any range that has to be normalised has to be
		# the MEASURED one; `tests/probe_surface_distribution.gd` prints the table.
		body.field_min = entry.quantiles[0]
		body.field_max = entry.quantiles[entry.quantiles.size() - 1]
		# **The colour ramp spans the same measured range** — the shader indexes it over `field_min..field_max`,
		# which is what `ramp_image` built its texels across.
		(body.mesh_material as ShaderMaterial).set_shader_parameter("field_min", body.field_min)
		(body.mesh_material as ShaderMaterial).set_shader_parameter("field_max", body.field_max)
	(body.mesh_material as ShaderMaterial).set_shader_parameter("sea_level", body.sea_level)
	# The mesh itself is built by the first `update_lod`, from the patch tree — there is no whole-sphere
	# level to start from any more.
	body.mesh = _add_body_mesh(body.node, body.mesh_material, "%sSurface" % body.name)
	# **The sea, when this body has a liquid on it.** Evert, 2026-11-01: *"lets do the ocean. We can use the sphere
	# that we subdivide so we know we are lined up on the triangle faces."* Its node wears the GROUND's array at ratio
	# 1.0 — the sea's surface is the sphere the land is displaced FROM, so the two are the same triangles by
	# construction and cannot fight about where the waterline is. Which parts are water is decided per pixel in the
	# shader, from the same field the land uses.
	# **Its own mesh, at the DATUM**: the sea is the sphere the land is displaced from, so it takes the walk's lattice
	# *before* the publish moves the ground's copy, and the two cannot disagree about where the surface is.
	# Which parts are water is decided per pixel, and **how deep it is comes from the frame's own depth** — the planet
	# is drawn below the sea and shows through where the water is thin (Evert, 2026-11-02), so the sea publishes no
	# terrain numbers at all: `sea_level` and `field_amplitude` had no reader left and are gone.
	var liquid := _liquid_material(body, light.x, light.y)
	if liquid != null:
		body.ocean_material = StoichonBodyRenderer.ocean_material(liquid)
		body.ocean_material.set_shader_parameter("planet_radius", body.radius)
		body.ocean_material.set_shader_parameter(
			"sky_reflection", StoichonBodyRenderer.sky_reflection(body.air)
		)
		body.ocean = _add_body_mesh(body.node, body.ocean_material, "%sOcean" % body.name)
	# **The datum lattice's own node**, wearing the wireframe material for its whole life: it is a debug view and never
	# anything else (see `sphere`). Built with no mesh, like the surface, and published by the same poll from the same
	# walk — so the three consumers cannot end up on different tessellations.
	body.sphere = _add_body_mesh(
		body.node, StoichonBodyRenderer.wireframe_material(), "%sSphere" % body.name
	)
	body.point = StoichonBodyRenderer.add_point(body.node, body.name)
	body.scale_body = ScaleBody.new(body.node, body.radius)
	air.derive(body, _materials(), _framing.atmosphere_altitude, _light_at(body))
	deck_stack.build(body, _materials(), _light_at(body))
	_build_interior(body)
	air.publish(body)
	air.build(body)

	if not body.landable:
		return

	var atmosphere_altitude := _framing.atmosphere_altitude
	var surface_altitude := _framing.surface_altitude

	body.atmosphere = Frame.new()
	body.atmosphere.name = "Atmosphere"
	body.atmosphere.kind = Frame.Kind.ATMOSPHERE
	body.atmosphere.frame_id = "%s/atmosphere" % body.id
	body.atmosphere.travel_length_min = _framing.atmosphere_band.x
	body.atmosphere.travel_length_max = _framing.atmosphere_band.y
	body.node.add_child(body.atmosphere)
	frame_tree.register(body.atmosphere)

	body.surface = Frame.new()
	body.surface.name = "Surface"
	body.surface.kind = Frame.Kind.SURFACE
	body.surface.frame_id = "%s/surface" % body.id
	body.surface.travel_length_min = _framing.surface_band.x
	body.surface.travel_length_max = _framing.surface_band.y
	body.node.add_child(body.surface)
	frame_tree.register(body.surface)
	place_surface_frame(body, body.node.global_position + Vector3(body.radius, 0.0, 0.0))

	frame_tree.add_rule(
		TransitionRule.new(
			system_frame, body.atmosphere, body.node, body.radius, atmosphere_altitude, TransitionRule.Direction.ENTER
		)
	)
	frame_tree.add_rule(
		TransitionRule.new(
			body.atmosphere,
			system_frame,
			body.node,
			body.radius,
			atmosphere_altitude * 1.2,
			TransitionRule.Direction.EXIT
		)
	)
	frame_tree.add_rule(
		TransitionRule.new(
			body.atmosphere, body.surface, body.node, body.radius, surface_altitude, TransitionRule.Direction.ENTER
		)
	)
	frame_tree.add_rule(
		TransitionRule.new(
			body.surface,
			body.atmosphere,
			body.node,
			body.radius,
			surface_altitude * 1.5,
			TransitionRule.Direction.EXIT
		)
	)


func _add_lighting() -> void:
	# The star is a real light source: its luminosity and the distance to the observer give an
	# illuminance in lux, and the camera exposes for that. Nothing is hand-tuned per location, so the
	# same code lights Mercury and Neptune correctly — which a fixed energy cannot, since they differ
	# by 6,000:1.
	var luminosity := 0.0
	var temperature := 0.0
	var star_radius := 0.0
	var star_body := star()
	if star_body != null and star_body.content != null:
		luminosity = StoichonStarModel.luminosity(star_body.content)
		temperature = StoichonStarModel.effective_temperature(luminosity, star_body.radius)
		star_radius = star_body.radius
	star_light = StoichonStarLight.new()
	star_light.create(container, luminosity, temperature, star_radius)

	var environment := Environment.new()
	# **The background is the real sky.** It used to be `BG_COLOR` with `Color(0.01, 0.012, 0.02)` — a
	# *look* value, and the exposure multiplier scaled it like everything else, so empty space
	# rendered bright blue at outer-system distances (measured 0.655, 0.733, 0.890 at Saturn) and
	# outshone every atmospheric limb. A star field is black where there are no stars, so multiplying
	# it by the exposure is *correct* — that is what dark adaptation is, and it needs no carve-out.
	star_sky = StoichonStarSky.new()
	if star_sky.create():
		environment.background_mode = Environment.BG_SKY
		environment.sky = star_sky.sky
	else:
		# Said out loud, because a missing catalogue would otherwise look like a broken shader.
		push_warning("the star catalogue did not load; the sky is a flat colour")
		star_sky = null
		environment.background_mode = Environment.BG_COLOR
		environment.background_color = Color(0.01, 0.012, 0.02)
	StoichonExposure.configure(environment)
	# **The ambient is the star field's own light, and it is set here as well as once a frame.** Here, so
	# that a night side is lit before the first frame and a scene built by a test is complete; once a
	# frame, so it follows `sky.star_depth` — see `update_sky`.
	if star_sky != null:
		_ambient_depth = float(StoichonSettings.get_value("sky.star_depth"))
		StoichonExposure.set_ambient_illuminance(environment, star_sky.illuminance(_ambient_depth))
	self.environment = environment
	var world_environment := WorldEnvironment.new()
	world_environment.name = "Environment"
	world_environment.environment = environment
	container.add_child(world_environment)

	# **The celestial background as objects** — the catalogue's stars, the deep-sky objects and the galactic
	# band — and Layer 1's faint field in the sky slot the environment just took. Nothing in it depends on the
	# ship, the physics or a body; it takes a camera and the catalogue.
	if star_sky != null:
		celestial = StoichonCelestialDome.new()
		celestial.name = "CelestialDome"
		if celestial.build(star_sky.catalogue):
			container.add_child(celestial)
			environment.sky = celestial.sky
		else:
			# **"Empty", not "only its air"**: the far half of the atmosphere left the sky slot on 2026-11-02, and this
			# warning went on naming it until 2026-12-09 — a message about a mechanism that was no longer there, in the
			# one place a reader would look to find out why the background is black.
			push_warning("the celestial background could not be built; the sky is empty")
			celestial = null


## **Which body's air the frame is looking through** — the nearest one that has any, from the observer, with
## everything the march needs. Empty when there is nothing to draw.
##
## **A star is not one of these.** A star's register is a photosphere, not an atmosphere this pass can march:
## treating the space around a star as air would extinguish its own disc. That is the accurate test; a distance
## limit is not.
func air_for_eye(observer: Vector3) -> Dictionary:
	var best := {}
	var best_distance := INF
	for body in bodies:
		if body.air.is_empty():
			continue
		if body.content != null and body.content.kind == StoichonSystemBody.Kind.STAR:
			continue
		var distance := observer.distance_to(body.position)
		if distance >= best_distance:
			continue
		var sun := Vector3.UP
		var star_body := star()
		if star_body != null:
			sun = (star_body.position - body.position).normalized()
		best_distance = distance
		best = {
			"body": body,
			"centre": body.position,
			"planet_radius": body.radius,
			"atmosphere_radius": body.radius + body.sky_top,
			"sun_direction": sun,
			"air": body.air,
		}
	return best


##







## **An opaque interior, so a body with no surface cannot be seen through.**
##
## Evert, 2026-11-03: *"the planet does not have any core, so the see-through parts of the cloud deck you can see
## right through the planet. We need something to be opaque there under the clouds, even if it's a shell deep in
## the planet or something."*
##
## **A giant's interior IS opaque**, so this is not a patch over a hole in the geometry — it is the fact that the
## hole was showing. The deep envelope is optically thick long before anything anyone would call a surface, so a
## gap between two decks should show DARKNESS and never stars. (This is also what the old hidden reference sphere
## was doing by accident: `update_lod`'s note records it filling the gaps "in a colour derived from the body's own
## gases", which on Saturn made a pale blue faceted ball. The note's own prescribed fallback — "put it back at the
## DEEPEST deck's radius in that deck's own `cloud_color` — an interior, not a surface" — is what this is, with
## the depth derived rather than borrowed.)
##
## **Its radius is DERIVED, and below every deck by construction.** The model stops claiming to know the
## troposphere at `MODELLED_PRESSURE_MULTIPLE` bars (`Condensation.Regime.DEEP` is defined as below that depth), so
## that is where the floor goes: `-H * ln(20)`, which is −65 km on Jupiter against its water deck's −43 km. A deck
## can therefore never z-fight with it, and the body below that depth is exactly what this model does not model.
##
## **Only for a body with no surface content.** A body with a ground has its ground; a floor under it would be
## geometry nothing can ever see.
func _build_interior(body: StoichonSceneBody) -> void:
	if body.content == null or body.content.surface != null or body.decks.is_empty():
		return
	if body.air.is_empty():
		return
	var scale_height: float = body.air.get("rayleigh_scale_height", 0.0)
	if scale_height <= 0.0:
		return
	body.interior_depth = -scale_height * log(StoichonAtmosphereModel.MODELLED_PRESSURE_MULTIPLE)
	# **The DEEPEST deck's colour**, because that is the layer this floor is seen *through* — the brown of a
	# belt is the deep cloud, and the interior is the same substance further down.
	var deepest: StoichonSceneBody.Deck = body.decks[0]
	for deck in body.decks:
		if deck.height < deepest.height:
			deepest = deck
	body.interior_material = StoichonBodyRenderer.interior_material(body, deepest.palette)
	body.interior = _add_body_mesh(body.node, body.interior_material, "%sInterior" % body.name)




## The star's luminosity and this body's distance from it — the pair every per-body derivation needs and
## none of them can work out for itself. Distance rather than position, because a GLSL float's seven
## significant digits at 1.5e11 m are worth about 16 km — coarser than an air column is deep — so a
## subtraction done in the shader would lose the answer.
func _light_at(body: StoichonSceneBody) -> Vector2:
	var star_body := star()
	if star_body == null or star_body.content == null:
		return Vector2.ZERO
	return Vector2(
		StoichonStarModel.luminosity(star_body.content),
		body.position.distance_to(star_body.position)
	)


## Point the sky at the camera and set how deep it is drawn.
##
## Called once a frame: the sky follows the **camera**, not the ship, because it is the eye that sees it
## and nothing about it depends on which body the player is attached to. The depth is read from settings every frame rather than cached, so it is hot by
## construction like every other setting.
func update_sky(camera: Camera3D) -> void:
	if star_sky == null or camera == null:
		return
	# The celestial background: the same camera, the same depth and gain, every frame.
	if celestial != null:
		celestial.set_limit_magnitude(float(StoichonSettings.get_value("sky.star_depth")))
		celestial.set_gain(pow(10.0, float(StoichonSettings.get_value("sky.star_gain"))))
		celestial.update(camera)

	# **The ambient is that same star field, summed from the catalogue.** Recomputed only when the depth
	# changes, because the sum walks all 119,613 stars and this runs every frame — a float compare once
	# a frame is the price of the depth being hot. Nothing else can make it disagree with the sky above
	# it, which is the whole reason the ambient is taken from the sky rather than authored.
	var depth := float(StoichonSettings.get_value("sky.star_depth"))
	if not is_equal_approx(depth, _ambient_depth):
		_ambient_depth = depth
		StoichonExposure.set_ambient_illuminance(environment, star_sky.illuminance(depth))


## **The node a body's geometry lives on** — an empty `MeshInstance3D` carrying a material, and nothing else.
##
## **No mesh and no radius, on purpose.** The geometry arrives from the patch walk
## (`StoichonScenePatches.poll_patch_builds`), where it is
## **metres measured from a near-eye origin**: the origin goes on the node's POSITION and its scale stays 1, because a
## basis holding a planetary radius is what rounded every vertex at 0.76 m and made the surface wave (see
## `StoichonPatches.rebase`). Both consumers — a body's surface and each of its cloud decks — are the same lattice
## translated, so neither has a mesh of its own to hand in here.
func _add_body_mesh(
	parent: Node3D, material: Material, mesh_name: String
) -> MeshInstance3D:
	return StoichonBodyRenderer.mesh_node(parent, material, mesh_name)


## Hand every body the tessellation its angular size has earned, once a frame.
##
## **The surface is a patch tree, not one level per body.** `StoichonPatches` selects which chunks to
## subdivide from the same pixel budget, and the walk re-runs only when the eye has moved
## logarithmically far enough to matter — `StoichonPatches.walk_is_due`.
##
## **And a body too small to be a disc stops being geometry at all**: its mesh goes, and its point of
## light appears in its place, coloured by `body_luminance`. A body that stops being drawn is still lit
## by, still marked, and still an effect on everything else: this reads `bodies`.
##
## **No body is exempt, the star included.** A star's disc is a fraction of a pixel from any distance,
## so it spends almost all of its time as a point of light — and that is right: what it puts on the
## screen is its own emission, over the same area, so its glare survives the handoff exactly as a
## planet's brightness does. See `StoichonBodyRenderer.point_colour` for the one by-kind difference
## that remains, which is that a star **emits** and everything else reflects.
## `eye` is where the level is decided, and it defaults to the camera's own origin for a rig that has no ship.
##
## **It must be the OBSERVER, not the camera's offset.** The camera sits `(0, 5, 32)` in the ship's frame, so when the
## ship rotates its origin swings on a 32 m arm — and at low altitude that is a large fraction of the altitude, so the
## walk's gate re-opened on every rotation and the mesh was re-cut underneath a still view. Evert, 2026-10-28: *"when I
## rotate the camera, there is some vertical jiggling of the vertexes."* The vertices never moved; the triangulation did.
func update_lod(camera: Camera3D, eye: Variant = null) -> void:
	if camera == null:
		return
	var viewport := camera.get_viewport()
	if viewport == null:
		return
	# The **render target's** height, not the canvas rect's — see `StoichonLod.pixel_angle`.
	var pixel := StoichonLod.pixel_angle(camera.fov, float(viewport.size.y))
	if pixel <= 0.0:
		return
	var epsilon := float(StoichonSettings.get_value("lod.error_budget"))
	# **The subdivision's own angle**, in degrees in the registry because that is what a person reads, and in radians
	# here because every law below is in radians. Read through `get_value` every frame so it is hot, and handed down as
	# an argument — a pool thread may not read settings.
	var facet_angle := deg_to_rad(float(StoichonSettings.get_value("lod.facet_angle")))
	# **The three switches the loop below reads per body**, read once here instead. They are hot — the settings
	# change is seen on the next frame — and loop-invariant, so reading them inside the loop was a string split
	# and two dictionary lookups per body per frame (Sol has forty significant bodies) for an answer that
	# cannot change within the frame.
	var wire_sphere := bool(StoichonSettings.get_value("render.wireframe_sphere"))
	var wire_surface := bool(StoichonSettings.get_value("render.wireframe_surface"))
	var air_on := bool(StoichonSettings.get_value("render.atmosphere_volume"))
	var show_decks := bool(StoichonSettings.get_value("render.cloud_decks"))
	# **The interpolated eye**, because this runs once a drawn frame and `get_global_transform()` is
	# only accurate to the most recent physics tick. It is the same transform the camera is drawn with,
	# so the level chosen belongs to the frame on screen — see `game/main.gd::_update_view`.
	#
	# Typed explicitly: `get_global_transform_interpolated()` has no inferable return type, so `:=`
	# here is the `INFERENCE_ON_VARIANT` error, and everything derived from the result with it.
	var observer: Vector3 = (
		camera.get_global_transform_interpolated().origin if not (eye is Vector3) else eye
	)
	# **Publish whatever landed since the last frame**, before any of it is counted: a rebuild is a mesh
	# that appears a frame or two after it was asked for, never a stall in the frame that asked.
	# **The maps are collected before the bodies are walked**, so a bake that landed this frame is drawn this frame:
	# the surface's, because the ground reads it, and a deck's, which lands the same way. The cloud cache has no bake
	# pass of its own — a floor bake is synchronous and a refinement is a pool task (or a main-thread dispatch), so
	# there is nothing to attach.
	deck_stack.poll()
	# **And the walks next**, so a selection that lands this frame asks its rebuild in this frame rather than the next.
	patches.poll_walks(bodies)
	patches.poll_publishes(bodies)
	patches.poll_patch_builds(bodies)
	for body in bodies:
		if not is_instance_valid(body.node):
			continue
		var distance := observer.distance_to(body.node.global_position)
		var energy := StoichonLod.angular_radius(body.radius, distance)
		var screen := StoichonLod.screen_radius_pixels(energy, pixel)
		var is_point: bool = screen < StoichonLod.POINT_TIER_SCREEN_RADIUS
		# **An irregular body has no level to choose.** Its mesh is generated once and is the same mesh at every
		# distance, so the only things a distance can change are whether it is a disc and whether its shape has been
		# extracted yet. There is no walk to gate, no decks, no air, no field and no star-facing uniform — the
		# engine's own light does the shading — so it leaves here rather than being switched off piece by piece.
		if body.irregular:
			# **The whole lifecycle is one method**, because a population's fragments are bodies too and they
			# must take the same steps — extraction, the splat that stands in while it runs, and the wireframe.
			advance_irregular(body, observer, camera, pixel, wireframe)
			continue
		# How much of the air this body's shell draws — the air's own resolution gate, which also decides
		# whether the shell is drawn at all.
		var air_strength := air.gate(body, distance, pixel, air_on, is_point)
		# **Five things a body may draw, and each has its own switch**, all four read at the top of this function: the
		# surface, the datum lattice it is built on, each cloud deck (whose switch `StoichonDeckStack.update` is handed, because it
		# owns the maps too), the air's shell, and the point of light. **The sphere is a wireframe's subject only** —
		# outside one the surface is the visible thing and a ball under it would only hide it.
		# **A body with no surface draws no ground, because it has none.** Evert, 2026-11-02: *"You can hide it on
		# planets with no surface."* The vertex sphere still EXISTS and is still built — the decks and the sea are
		# copies of its ARRAYS, not of this node, so hiding it costs them nothing — and the wireframe view still
		# shows it, because there the lattice is the thing being looked at rather than a picture.
		#
		# What it was doing until now: filling the gaps where a deck's coverage is below 100%, in a colour derived
		# from the body's own gases. On Saturn that is H2/He, so a pale blue ball with a faceted silhouette sat just
		# under the clouds. If the gaps read badly with it gone, the fallback is to put it back at the DEEPEST deck's
		# radius in that deck's own `cloud_color` — an interior, not a surface.
		var has_surface: bool = body.content != null and body.content.surface != null
		# **A star's mesh is not a surface: it is the photosphere, and hiding it erases the Sun.** The distinction is
		# the one `material_for` already makes — a star is a SOURCE and everything else is a reflector — and this rule
		# was written for the reflector case only, which is how Sol stopped drawing on 2026-11-03.
		var is_star: bool = body.content != null and body.content.kind == StoichonSystemBody.Kind.STAR
		if body.mesh != null:
			body.mesh.visible = not is_point and (
				(wireframe and wire_surface) or (not wireframe and (has_surface or is_star))
			)
		if body.sphere != null:
			body.sphere.visible = not is_point and wireframe and wire_sphere
		if body.ocean != null:
			body.ocean.visible = not is_point
		if body.interior != null:
			body.interior.visible = not is_point
		for deck in body.decks:
			deck.node.visible = not is_point
		# **A body too small to be a disc is its own light, and nothing else is drawn for it**: the surface,
		# the sea, the decks and the air are all switched off above, and the point of light is what is left.
		if body.point != null:
			body.point.visible = is_point
		if is_point:
			_place_point(body, observer, energy, distance, pixel, screen, camera)
			continue
		if body.mesh == null:
			continue
		_publish_body_frame(body, camera, observer, pixel, air_strength)
		deck_stack.update(body, distance, show_decks)
		# **The surface is a PATCH TREE, not a sphere at one level.** Evert, 2026-10-17: *"it suddenly
		# switches to a higher density of triangles, but once only, and for the whole sphere"* — which is
		# what one level per body is. `StoichonPatches` refines where the eye is and culls over the limb,
		# so the triangle count is now a consequence of what is visible rather than of the body's size.
		#
		# **The walk is gated**, because it is a pure function of (distance, direction, ε) and only has to
		# run when one of those has changed its answer. That replaced a brittle rebuild *key* — the selection
		# count plus a quantised altitude and direction — which took two faults to get right (a packed int
		# that collided, then a bucket on `log(d/R)` that went flat near the ground and stopped refining).
		# A gate on what the law actually depends on cannot go stale in either of those ways.
		# **In the body's own frame**, because every patch lives there and the walk measures the eye's direction
		# against patch directions on the model's sphere. Evert, 2026-11-16: *"The subdivision code for the LOD
		# meshes don't seem to subdivide exactly below my ship anymore."* It was the last place still subtracting
		# the body's centre in world space and handing the answer to model-space code — so the refinement followed
		# the ship round a sphere that is tilted by the body's own obliquity (26.7 degrees on Saturn, 23.4 on
		# Earth): an edge of detail offset from the ship by an eighth of a radius.
		var to_eye := (
			_body_basis(body).inverse() * (observer - body.node.global_position)
		).normalized()
		var cover := patches.cover_angle(body, distance)
		if StoichonPatches.walk_is_due(
			body.patch_walk_distance, body.patch_walk_direction, distance, to_eye,
			pixel, epsilon, body.radius, body.patch_walk_epsilon, cover, body.patch_walk_cover,
			facet_angle, body.patch_walk_facet
		) or wireframe != body.patch_walk_wireframe or patches.depth_tint != body.patch_walk_tinted:
			# **The walk goes to a pool thread.** It measured 11-17 ms of pure recursion on the main thread at the
			# selections a low flight asks for — a whole frame, on every tangential frame, because that is exactly
			# when patches cross the threshold. Evert, 2026-10-28: *"flying along it there is a drop in performance."*
			patches.request_walk(body, distance, to_eye, pixel, epsilon, wireframe, cover, facet_angle)
	# **A frame change is a synchronous rebuild.** A mesh belongs to a viewpoint, and a transition is a
	# discrete event — the near and far planes change, the observer is moved, and the frame that follows is a
	# different scene. Drawing it with the geometry selected for the previous one is wrong however it looks,
	# and a frame carrying the previous regime's surface is a large change of luminance to the exposure metre:
	# from orbit, the selection's facets sag up to half a kilometre, so from 1.5 km up you are looking at a
	# surface built for a viewpoint 100 km away. Paying the build here is a few milliseconds at a moment that
	# already costs a teleport; a frame of the wrong geometry is not.
	var frame_id := frame_tree.active_frame.frame_id if frame_tree.active_frame != null else ""
	if frame_id != _last_frame_id:
		_last_frame_id = frame_id
		await_patch_builds()
	# **Counted once, from what is visible**, rather than accumulated as the loop goes: the HUD's number and
	# an instrument's independent count then cannot disagree about a body that landed or was culled
	# mid-frame.
	patches.count_drawn_triangles(bodies)
	patches.publish_surface_flags(bodies, flat_shaded)
	# **The frame's transparent order, once, after every body has had its say** — the same rule the veil's own update
	# follows: ordering is a property of the frame, not of one body, and a per-body loop that decides it would leave the
	# last body walked in charge of the whole picture.
	_assign_transparent_bands(bodies, observer)




## The surface map cache, for the probes that drive it and for anything that wants to ask what was measured.
## Read-only in practice: the cache owns its entries.
func surface_distribution() -> StoichonSurfaceDistribution:
	return _distributions


## **Let go of the GPU bake's device.** A local `RenderingDevice` left alive to be destroyed at process
## teardown segfaults the process on exit, and the cache owns the only one the scene has. `main.gd` calls this
## on the way out.
## **Drain the pool's patch work**, and kept on the scene because it is the scene being torn down: `build` connects
## it to `tree_exiting`, and a test with no frames calls it to settle. The loop itself is the pipeline's.
func await_patch_builds(rounds: int = 8) -> void:
	patches.await_builds(bodies, rounds)


func close() -> void:
	_distributions.close()
	# **The heights device goes with the pipeline.** A local `RenderingDevice` left alive for the process to destroy
	# at teardown segfaults on exit (exit 139), and this one lives the whole session — so it is the one most likely to
	# be left behind.
	patches.close()
	# **The deck's cache goes the same way, and for its own reason**: a refinement is a pool task (or a local
	# device's dispatch), and the pool will not let a task outlive the engine. The bail goes up first so a 27 s
	# bake stops at its next row rather than trading a crash for a hung exit.
	deck_stack.close()
	# **And every `static var` cache holding a `RenderingServer` resource.** A static outlives the renderer at
	# shutdown, so a cached mesh, material or texture is one the engine reports as leaked — `4 shaders never
	# freed, 5 materials, 3 textures` was Evert's exit log on 2026-12-02 — and the RID finalise that follows is
	# the signal 11. Dropped here because this is the one teardown hook the scene already owns, and it costs
	# nothing to rebuild a cache that is only built on demand anyway.
	StoichonIcosphere.clear_caches()
	StoichonPatches.clear_caches()
	StoichonBodyRenderer.clear_caches()


## **Hand the surface maps a render-thread bake pass** — from `main.gd`, which owns the camera's compositor.
## Without one, every body keeps the map baked at scene build.
## **The body's liquid, if it has one** — the material the sea is made of. `phase_of` is the derivation's own
## answer about the phase at this body's temperature and pressure, so Earth's water and Titan's methane are found by
## the same question rather than by a name.
func _liquid_material(body: StoichonSceneBody, luminosity: float, distance: float) -> StoichonSpecies:
	if body == null or body.content == null or body.content.surface == null:
		return null
	var table := _materials()
	var temperature := StoichonAtmosphereModel.reference_temperature(
		body.content, table, luminosity, distance
	)
	var pressure := 0.0
	if body.content.atmosphere != null:
		pressure = body.content.atmosphere.surface_pressure
	for key in body.content.surface.coverage:
		var material: StoichonSpecies = table.by_name(String(key))
		if material == null:
			continue
		if StoichonSurfaceModel.phase_of(material, temperature, pressure) == StoichonSurfaceModel.Phase.LIQUID:
			return material
	return null



## **The air's shell, per frame: where the eye is, where the star is, and how the frame is turned.**
##
## All three are in the BODY's own frame, because a GLSL float has ~7 digits and a body centre sits at 1.5e11 m;
## the subtraction happens in double here, and the shader only ever sees small numbers. `u_to_local` maps a
## fragment's VIEW space into that frame, which is what turns `normalize(VERTEX)` into the pixel's own ray —
## `body⁻¹ · camera` — the composition the fog's preparation used to do for a deck's map, before the fog was
## stripped on 2026-12-02.
##
## **The uniforms are the air's and are written by `StoichonAir.frame`; what is computed here is the SUN**, and
## that is deliberate — see the next comment. One writer for one sun, or the air and the surface disagree.
## **The frame a body's own geometry is in** — its node's basis, which since the tilts is the body's real pole, not
## the engine's +Y. Any quantity handed to model-space code (a patch direction, a vertex bin, a shader uniform)
## goes through here first, and so does anything coming back out.
func _body_basis(body: StoichonSceneBody) -> Basis:
	if body == null or not is_instance_valid(body.node):
		return Basis.IDENTITY
	return (body.node.global_transform.basis as Basis).orthonormalized()


## **ONE sun, ONE frame, ONE writer.**
##
## Every shader of a body that reasons about light — the ground, the sea, the inside of a planet, each cloud deck
## and the air — needs the same three things: **where the star is, how wide it looks, and where the eye is**, all
## in the body's **model** space, because that is the space their geometry lives in and the space their own
## occlusion maths measures along.
##
## **They used to be computed twice, by two functions, each doing its own inverse.** While every body pointed
## along the engine's +Y both frames were identical and the duplication was invisible; the moment bodies took
## their real poles the air was handed the sun in the body's frame and the surface was handed it in the world's,
## and the two drew their terminators a tilt apart. Evert, 2026-11-16: *"there seems to be two shadows, as if the
## air shader and the body shader disagree where the light is coming from... They are off by about 20 ish
## degrees"* — Saturn's axial tilt. And then the right question: *"Why do they get different suns? Would it not
## be more robust to just have one actual sun?"* Yes: one computation, written to every consumer below.
##
## The star's DIRECTION is taken from the star body's position, not from the engine's `DirectionalLight` — the
## light is a rasteriser input for the BRDF, while these shaders compute shadows analytically against their own
## geometry and need a number they can multiply. `star_angle` is the same `asin(R_star / d)` the light's own
## `light_angular_distance` uses, so a penumbra and the light's softness cannot disagree either.
func _publish_body_frame(
	body: StoichonSceneBody, camera: Camera3D, observer: Vector3, pixel_angle: float, air_strength: float
) -> void:
	if not is_instance_valid(body.node):
		return
	# **Interpolated**, or the shell turns one tick behind the frame it is drawn in: `u_to_local` is what turns a
	# fragment into the ray that decides both the chord and the sun angle, and a rotating camera read a tick stale
	# gave a brightness that flickered. Same trap, same fix, as every other transform in a drawn frame.
	var body_basis: Basis = _body_basis(body)
	var camera_basis: Basis = (
		camera.get_global_transform_interpolated().basis as Basis
	).orthonormalized() if camera != null else Basis.IDENTITY
	var to_local := body_basis.inverse()
	var sun := Vector3.UP
	var star_angle := 0.0
	var star_body := star()
	if star_body != null:
		var to_star: Vector3 = star_body.position - body.position
		sun = to_star.normalized()
		star_angle = StoichonLod.angular_radius(star_body.radius, to_star.length())
	var sun_model := to_local * sun
	var offset := observer - body.node.global_position
	var eye_model := to_local * offset

	# The eye in body radii, because the upward ray needs a position and not a direction: the camera is a few
	# radii away, which is what makes a glint sit under its own cloud rather than over the body's zenith.
	var eye_radii := eye_model / maxf(body.radius, 1.0)
	var materials: Array = [body.mesh_material]
	if body.ocean_material != null:
		materials.append(body.ocean_material)
	if body.interior_material != null:
		materials.append(body.interior_material)
	for deck in body.decks:
		materials.append(deck.material)
		# **And its volume**, so the star reaches the medium inside the cloud through the same call that reaches the
		# cloud. A volume that missed this would be lit from a default rather than from the star.
		if deck.volume != null:
			materials.append(deck.volume.material)
	for material in materials:
		StoichonBodyRenderer.face_surface_star(material, sun_model, star_angle, eye_radii, pixel_angle)
	# **Each deck's eye is divided by ITS OWN radius** — `eye_radius < 1` is the test for being inside that
	# deck's sphere, and the deck's points sit at `radius + height`, not at the body's radius.
	# **The STAR's colour to the volumes**, which are the only thing here that lights itself: everything else is lit by
	# the engine's light, and the engine applies the temperature without exposing it. Same star, same hue.
	#
	# **Written when it CHANGES**, the rule `_planetshine` already follows in this function: a star's colour moves only
	# when the body's distance to it does, and this is a per-frame path.
	if star_light != null:
		var star_rgb := Vector3(star_light.colour.r, star_light.colour.g, star_light.colour.b)
		if _star_colour_published.get(body.id) != star_rgb:
			_star_colour_published[body.id] = star_rgb
			for deck in body.decks:
				if deck.volume != null:
					deck.volume.material.set_shader_parameter("star_colour", star_rgb)
	for deck in body.decks:
		StoichonBodyRenderer.face_deck(
			deck.material, eye_model / maxf(body.radius + deck.height, 1.0)
		)
		# **The near fade's eye, in metres** — the same offset `eye_local` carries in radii, and the reason for a
		# second copy is precision: near the eye the radii form is a difference of two numbers agreeing to six
		# digits, where the metres form resolves the fade's own hundreds of metres to about a metre.
		deck.material.set_shader_parameter("u_eye_metres", eye_model)
	# **The stack's order is the EYE's, and it has to be restated every frame because it flips.**
	#
	# A deck is `blend_mix` and writes depth, so whichever deck is drawn *later* wins where the two overlap —
	# and every deck is centred on the same body, so a distance sort cannot separate them (`StoichonBodyRenderer`
	# says why). Until 2026-12-02 the order was stated as "the deepest first, the highest left over the top",
	# which is right from above and **wrong from below**: looking up through a half-transparent cumulus, the
	# water deck drew first and wrote solid depth, and the ice sheet above it was depth-rejected — a plain blue
	# patch where the two overlapped, clear sky where the water had no cloud. Evert flew it: *"in the areas where
	# the bottom layers of clouds needs to be translucent, you can't see the layer of clouds above them."*
	#
	# So the order is by **distance from the eye in radii**, farthest first: from above the lowest deck is the
	# far one and draws first, from below it is the top deck — the two cases that matter — and an eye between
	# them gets the same rule, which is the best a static depth sort can do. The decks' order against the AIR is
	# untouched: this only ever ranges inside the band `DECK_PRIORITY_BASE - n … DECK_PRIORITY_BASE`.
	var eye_radius := eye_model.length()
	# **The volume, when the eye is in reach of its slab** — and only there. Evert, 2026-12-12: *"it reads as a flat disk,
	# and has the artifacts of something being drawn at exactly the same height as something else."* That was the gate:
	# with the volume drawn anywhere in the AIR, it drew a second copy of a cloud the deck was already drawing correctly
	# — the same cloud, twice, at the same height, one lit and one not. Above its `near_range` the deck has it.
	#
	# Drawn AFTER every other layer of the body (`depth_test_disabled`, top band slot) and entirely local: the prism's
	# own geometry, its own radial window and its own vertical profile bound it to a few kilometres around the eye.
	# **The deck takes no part in the handover** — its near fade is per-fragment and already local.
	for deck in body.decks:
		if deck.volume == null:
			continue
		var deck_base := body.radius + deck.height
		var outside := maxf(maxf(deck_base - eye_radius, eye_radius - (deck_base + deck.thickness)), 0.0)
		# **A BAND, not a gate.** Approaching the slab from above or below used to switch the volume on between one
		# frame and the next. Evert, 2026-12-12: *"there should be a fade in band for the volume effect itself too."*
		var near := StoichonDeckStack.fade_range(deck.thickness, deck.tau)
		var approach := 1.0 - clampf(outside / maxf(near, 1.0), 0.0, 1.0)
		var reachable := approach > 0.01
		deck.volume.visible = reachable
		if reachable:
			# **The ball goes on the EYE**, because that is where the deck's near fade has hollowed it out — its fade
			# is a function of the distance from the eye, so the hole is a ball around the eye and nothing else fits.
			deck.volume.publish(eye_model, approach)
	for deck in body.decks:
		var reach := absf(body.radius + deck.height - eye_radius)
		var rank := 0
		for other in body.decks:
			if absf(body.radius + other.height - eye_radius) > reach:
				rank += 1
		# **Farthest first means farthest gets the LOWER priority** — drawn earlier — and the deck nearest the
		# eye is left on top. `rank` counts how many decks are farther away.
		deck.material.render_priority = (
			StoichonBodyRenderer.DECK_PRIORITY_BASE - (body.decks.size() - 1 - rank)
		)
	# **The night side's own light, every frame** — the brightest child's direction and irradiance, on every material a
	# body wears. `to_local *` because the shaders measure every direction in the body's own frame, exactly as
	# `body_sun` is measured; the light itself is a scalar because the hue is the albedo's and the sunset's.
	#
	# **Written even when there is no moon**, with a zero: a body whose last child has set would otherwise keep the
	# previous frame's value in a uniform nothing rewrites, and a stale light is the fault this project has paid for at
	# every publish it has (`tau_full` took the whole deck with it). `_planetshine` returns an empty dictionary for a body
	# with no children *and* for one whose only child is new, and both mean the same thing here.
	var moon := _planetshine(body)
	var shine_model: Vector3 = to_local * (moon.get("direction", Vector3.UP) as Vector3)
	var planetshine_light := float(moon.get("light", 0.0))
	# **Written when it CHANGES, not every frame** — the rule the deck's maps and the air's own uniforms already follow,
	# and here it is worth about 480 `set_shader_parameter` calls a frame in Sol. A body's rotation still enters through
	# `to_local`, so a spinning planet republishes; and a body with no moon publishes its zero once rather than never,
	# which is what keeps the uniform from going stale.
	var pair := Vector4(shine_model.x, shine_model.y, shine_model.z, planetshine_light)
	if _planetshine_published.get(body.id) != pair:
		_planetshine_published[body.id] = pair
		for material in materials:
			StoichonBodyRenderer.face_planetshine(material, shine_model, planetshine_light)
	# **The air's own uniforms**, in the same frame as everything else here: the eye, the star and the
	# rotation, all in the body's model space, plus the gate's strength.
	air.frame(body, to_local * camera_basis, eye_model, sun_model, air_strength)


## **The light another body puts on this one's night side** — `planetshine`, of which the record's `moonlight` and
## `earthshine` are the two directions: a moon's light on its planet, and its planet's light back on the moon.
##
## **The candidates are the body's own children and, for a moon, its parent** — nothing else in the system, and that is a
## measurement rather than a shortcut, because `StoichonLuminance.irradiance` falls as the distance squared:
##
##   * a neighbouring **planet** at its closest delivers **0.000694** of a full moon's light to Earth;
##   * a **sibling moon** is the nearest omission and the bigger one — Io delivers **0.027 lux to Europa** at their closest
##     approach against Jupiter's **26.01 lux** there, a ratio of **0.001023**: one and a half times the planet figure and
##     still a tenth of a percent.
##
## `tests/test_lighting.gd` holds both numbers. **The brightest candidate wins**, because two moons' light is a *sum* and a
## sum that is not modelled is better approximated by the one that matters.
##
## **A star is lit by nothing** — it emits — so it is the one body this answers nothing for.
##
## The answer is a direction in WORLD space and an illuminance at the body.
##
## **Per frame, and today that changes nothing — deliberately.** A child's phase IS a function of the clock, but nothing
## places a body after the scene is built: `StoichonSession.advance()` moves the two clocks and not the positions, so the
## answer here is the scene's own epoch and is the same on every frame. It is derived per frame so that it is already
## right the day the orbits are propagated — and because the body's own rotation does move, through `to_local` — at the
## cost of a handful of dots and one square root. The child's bond albedo is a constant of the content and is held after
## its first derivation (`_planetshine_albedo`): the standing policy, not an optimisation.
##
## **The brightest child only.** Two moons' light is a *sum*, and a sum that is not modelled is better approximated by
## the one that matters; `Night Side Light Plan` §6 names that as the limit rather than hiding it. A moon below the
## horizon is not filtered here: that is the shader's `star_transmission` on the moon's own ray, which is the same law
## the star's uses and therefore the same altitude dip.
##
## Empty for a body with no children — the star, a moon, a planet without moons.
func _planetshine(body: StoichonSceneBody) -> Dictionary:
	var star_body := star()
	# **An id-less body names nothing and is named by nothing** — and `"" == ""` is a match, so two of them would light each
	# other as parent and child. `StoichonSolarSystem.validate()` reports a missing id but nothing enforces it at load, which
	# makes this the procedural-content case: an id forgotten in generated content is a stranger lighting a stranger.
	if star_body == null or body.content == null or body.kind == "star" or body.id.is_empty():
		return {}
	var materials := _materials()
	var brightest := 0.0
	var answer := {}
	for other in bodies:
		if other == body or other.content == null or other.id.is_empty():
			continue
		# **A child lights its parent, and a parent lights its moon** — the two directions of one law. The star is
		# excluded as a parent because it is the direct light, not a reflection, and it is already in `body_sun`.
		var lights_me := other.parent_id == body.id \
			or (body.parent_id == other.id and other.kind != "star")
		if not lights_me:
			continue
		if not _planetshine_albedo.has(other.id):
			_planetshine_albedo[other.id] = StoichonSurfaceModel.bond_albedo(other.content, materials)
		var star_light := _light_at(other)
		var lux := StoichonLuminance.irradiance(
			StoichonStarLight.illuminance(star_light.x, star_light.y),
			float(_planetshine_albedo[other.id]),
			other.radius, other.position, body.position, star_body.position
		)
		if lux > brightest:
			brightest = lux
			answer = {
				"direction": (other.position - body.position).normalized(),
				"light": lux,
			}
	return answer






## **The whole irregular-body lifecycle, for one body of this scene** — and the one entry point, because a
## population's fragments are bodies too. Evert, 2026-11-14: *"We wrote the irregular body function to be
## re-used, not copied."*
##
## The thresholds and the order are [method StoichonIrregularBody.advance]'s; what belongs here is the
## splat, because placing one needs the camera and this scene's star. **The splat stands in for the
## geometry until there is some**, so a body — or a rock — is never a hole while it is being extracted:
## the same publish-over rule the patch walk and the cloud maps follow.
##
## A rock's splat is naturally far fainter than a planet's, by construction: the quad is sized to the disc
## the body would have, so a 10 m fragment is a fraction of a pixel at any distance it is worth drawing,
## and [method _place_point] fades it by its own area below 0.56 px of radius.
func advance_irregular(
	body: StoichonSceneBody, observer: Vector3, camera: Camera3D, pixel: float, wireframe: bool
) -> void:
	if body == null or body.mesh == null:
		return
	var distance := observer.distance_to(body.position)
	var angular := StoichonLod.angular_radius(body.radius, distance)
	var screen := StoichonLod.screen_radius_pixels(angular, pixel)
	StoichonIrregularBody.advance(body, screen, wireframe)
	if body.point != null:
		body.point.visible = not body.mesh.visible
		if body.point.visible:
			_place_point(body, observer, angular, distance, pixel, screen, camera)


## Size and colour a body's point of light.
##
## **Sized to the disc, floored at one pixel** — not pinned at one pixel — so a body is one continuous
## object from a distant dot, through a two-pixel disc, to the handover to a mesh. Below a pixel it
## cannot shrink further, which is what stops a receding body flickering out.
##
## The colour is the body's mean radiance in the engine's units, **tinted by the body's own colour**.
## **No exposure is applied here**: `StoichonExposurePass` scales the finished frame, which covers this and
## every disc together, by construction. It used to be applied by hand because an `unshaded` material
## receives none of Godot's per-path baking — the flight test that found that is in
## `Lighting and Exposure`.
##
## **The flux term is applied, and floored.** Below one pixel the disc cannot shrink, so the splat carries
## the disc's share of the pixel's solid angle — `π · r_px²` — and dims as `1/d²`. That is the correct law
## and it makes anything small invisible long before it resolves, so
## [method StoichonBodyRenderer.splat_fade] floors it at `render.splat_floor`: a dot of the body's own
## colour that can be found before its shape can be seen. Evert, 2026-11-14: *"The eye can resolve light
## long before shape, you know."*
func _place_point(
	body: StoichonSceneBody, observer: Vector3, angular: float, distance: float, pixel: float,
	screen: float, camera: Camera3D
) -> void:
	# **The quad is oriented here rather than by the material, and that is deliberate** — a billboarded
	# material rewrites `MODELVIEW_MATRIX` with `INV_VIEW_MATRIX`, which is the transform chain the
	# double-precision emulation cannot follow. See `StoichonBodyRenderer.point_material`. Copying the
	# camera's basis onto the node *is* a billboard, in a place the emulation can see: the quad's +Z then
	# points back at the eye, and its own scale sizes it, so nothing has to be kept by hand.
	var size := 2.0 * distance * tan(maxf(pixel, angular))
	body.point.global_transform = Transform3D(
		camera.get_global_transform_interpolated().basis.scaled(Vector3.ONE * size), body.node.global_position
	)
	var material := body.point.material_override as StandardMaterial3D
	if material == null:
		return
	var star_body := star()
	if star_body == null or not is_instance_valid(star_body.node):
		return
	# **Its WHOLE FLUX into one pixel, once the disc is smaller than one.** Below the floor the body's
	# flux falls as `1/d^2` while its pixel does not grow, so what is drawn is the radiance times the
	# disc's share of the pixel's solid angle — `omega_disc / omega_px = pi * r_px^2` — capped at 1 once
	# the splat covers the disc, which it does from about 0.56 px of radius. This is the same term the
	# star field carries as `lux / d_omega`, and it is what makes a distant body *faint* rather than a
	# full-brightness dot: without it a body at 0.077 px is some 170x brighter than the law says.
	var fade := StoichonBodyRenderer.splat_fade(
		screen, float(StoichonSettings.get_value("render.splat_floor"))
	)
	var radiance := body_luminance(body, observer, star_body.node.global_position) * fade
	# **No exposure here.** This used to be the one place in the 3D pass that applied the camera's exposure
	# by hand, because an `unshaded` material receives none of Godot's per-path baking and a splat is the
	# only such thing that is not the star's own disc. `StoichonExposurePass` scales the *finished frame*
	# now, which covers this and the disc together and by construction — applying it here as well would be
	# a second application, and the two together are why the splat's brightness used to need reconciling
	# against everything else.
	material.albedo_color = StoichonBodyRenderer.point_colour(body, radiance)


## **What the eye sees of a body**, in lux/sr: the light falling on it, the fraction it reflects, and the
## disc-averaged lit fraction.
##
##     L = illuminance_at_body * albedo * lambert_phase(phase) / pi
##
## **One expression, and one consumer** — the point of light a body becomes when it is too small to be a
## disc. It was the exposure's sum too, until the pass began metering the frame; with that gone it is the
## statement of what a body is worth at a distance, and the splat is what draws it.
func body_luminance(body: StoichonSceneBody, observer: Vector3, star_position: Vector3) -> float:
	if body.content == null or not is_instance_valid(body.node) or star_light == null:
		return 0.0
	var to_body := body.node.global_position - observer
	if to_body.length_squared() <= 0.0:
		return 0.0
	var to_body_star := star_position - body.node.global_position
	if to_body_star.length_squared() <= 0.0:
		return 0.0
	# The phase, the albedo and the light are gathered here; the expression itself is
	# `StoichonLuminance.disc_luminance`, because the exposure and the point of light must be **the same
	# number** and a second copy of the arithmetic is how they would drift.
	var phase := StoichonLuminance.phase_angle(body.node.global_position, observer, star_position)
	var albedo := StoichonSurfaceModel.bond_albedo(body.content, _materials())
	return StoichonLuminance.disc_luminance(
		star_light.lux_at(to_body_star.length()), albedo, phase
	)


## Triangles the bodies are currently drawn with, summed over the patches in use.
##
## **The chunks and the deepest level beside it** are the subdivision's own numbers: a count of what the walk drew, so
## the HUD, an instrument, and the picture cannot disagree about a body that landed or was culled mid-frame.
func chunks() -> int:
	return patches.chunks


func deepest_level() -> int:
	return patches.deepest


func triangles() -> int:
	return patches.triangles


## **The landing site is gone (2026-10-28).** It was a dark 4 km plane called `LandingPad` with five amber
## 20 x 40 x 20 m boxes standing round it at a 600 m radius — scale references for the landing zone. Evert, flying the
## subdivision branch: *"there is a box that pops up on the surface of the planet once you are close enough… It has some
## yellow pillars standing on it, all of that must go."* Nothing replaced it: it was a measurement aid from before the
## ground subdivided, and the subdivision is now its own instrument.
##
## `StoichonFraming.pad_size` went with it, and the two `.tres` lines that set it. **What stays is
## `place_surface_frame`**, which puts the *frame* on the surface — coordinate machinery, not scenery.


## How a system frame reads: "landed on Nix", "above Nix". Empty for a frame this system does not
## have — and empty for open space, which reads by what is nearby instead.
func frame_phrase(frame_id: String) -> String:
	var parts := frame_id.split("/", false)
	if parts.size() != 2:
		return ""
	var body := body_by_id(parts[0])
	if body == null:
		return ""
	match parts[1]:
		"surface":
			return "landed on %s" % body.name
		"atmosphere":
			return "above %s" % body.name
	return ""


func nearest_body_name(position: Vector3) -> String:
	var body := Proximity.nearest_body(position, scale_bodies())
	return body.node.name if body != null and is_instance_valid(body.node) else ""


## How a location reads to a player: "in space, near Terra", "landed on Nix", "in Base Foo, landed
## on Bar". No coordinate numbers — see `Save and Load Plan` §3.
##
## Containment is frame membership, so this walks outward: an asset frame recurses into where that
## asset is, and a system frame reads from its own id. **The whole chain is named, innermost first** —
## being in a vehicle is worth saying, because it is where the player left it.
func describe(location: StoichonLocation, assets: Array) -> String:
	if location == null or not location.is_set():
		return "somewhere"

	if location.frame_id.begins_with(ASSET_FRAME_PREFIX):
		var asset := _asset_at(assets, location.frame_id)
		if asset.is_empty():
			return "somewhere"
		var inner := describe(StoichonLocation.from_dictionary(asset.get("location", {})), assets)
		return "in %s, %s" % [String(asset.get("name", "?")), inner]

	if location.frame_id == Frame.SYSTEM_ID:
		var near := nearest_body_name(location.position)
		return "in space, near %s" % near if not near.is_empty() else "in space"

	var phrase := frame_phrase(location.frame_id)
	return phrase if not phrase.is_empty() else "somewhere"


static func _asset_at(assets: Array, frame_id: String) -> Dictionary:
	var parts := frame_id.split("/", false)
	if parts.is_empty():
		return {}
	var id := parts[0].substr(ASSET_FRAME_PREFIX.length())
	for asset in assets:
		if String(asset.get("id", "")) == id:
			return asset
	return {}
