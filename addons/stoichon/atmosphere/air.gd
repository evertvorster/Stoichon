class_name StoichonAir
extends RefCounted
## **The air, as one feature.** Everything a body's atmosphere needs to be drawn: the marshalling of its
## derivation, the shell it wears, the band's two radii, the per-frame uniforms, and the resolution gate that
## decides whether a shell is worth drawing at all.
##
## **What it owns, and what it must not.** It owns the shell node and its material and the numbers published to
## them. It does **not** own the derivation — `StoichonAtmosphereModel` is the law, it stays in `system/model/`
## where the surface, the lighting, the framing and the tests can all reach it, and this class only fills a
## dictionary from it. It does not own the sun either: `StoichonSystemScene._publish_body_frame` computes **one
## sun, one frame, one writer** for every material a body wears, and hands the result here. A second inverse of
## the body's basis is how the air and the surface came to draw their terminators 20 degrees apart.
##
## **Why it is a file of its own.** The air was built by `system_scene`, given its uniforms per frame by
## `system_scene`, gated on the LOD ring in `system_scene`, and had its material made in `body_renderer` — four
## files knew about it, which is why the last replacement of it touched 45 files. `docs/API.md` § Where a
## feature lives is the map this belongs to, and the test of the boundary is that deleting `atmosphere/` leaves
## the game compiling and flying with no sky.
##
## **What it reads off a body**: `content` (the authored atmosphere), `radius`, `sky_top`, `position`, `decks`
## (for the band's floor only) and the four fields it writes — `air`, `sky_top`, `air_shell`,
## `air_shell_material`. Those survive every rewrite of the drawing, which is why they live on the body rather
## than in here: a body's air is a property of the body, and this is the machine that derives and draws it.

## **How finely the shell is tessellated.** Its own icosphere at a fixed level, because a shell is a sphere of
## constant radius and its only silhouette is the one at the limb: level 5 is 20,480 triangles and a facet dips
## 1 km below the band's outer radius between vertices, which at 100 km is a density change of one part in a
## thousand — invisible, where the patch walk's own selection was not.
const SHELL_LEVEL := 5

## What the last build did, in words — the cheap way to tell a module that is working from one that is silently
## skipping. A shell that quietly draws nothing looks exactly like a correct one.
var status := "idle"


## **The air's numbers, derived once per body**: its scattering coefficients, its heights, and the dictionary
## every consumer of the air reads — the shells, the ocean's sky tint, and the decks' light path.
##
## **How tall it is, and why that is derived.** `SHELL_SCALE_HEIGHTS` scale heights, floored by the framing's own
## atmosphere altitude — one authored altitude for the whole system is right for exactly one body: 100 km is
## twelve scale heights over Earth and four over Jupiter, where the air is still 2% of surface density at the
## top. `StoichonSystemScene.sky_reach()` then reads it, because the camera's far plane has to reach the sky.
##
## `materials` is the scene's one loaded material table, `atmosphere_altitude` the framing's floor, and `light`
## is `(the star's luminosity, this body's distance from it)` — the two things `equilibrium_temperature` and
## `sky_scale` want, handed over rather than re-found.
##
## **Nothing here draws anything.** The shells that draw the air and every material that applies it on the
## light's path are given these numbers, so there is one derivation and no second sky.
func derive(
	body: StoichonSceneBody, materials: StoichonMaterialTable, atmosphere_altitude: float, light: Vector2
) -> void:
	if body.content == null or body.content.atmosphere == null:
		status = "no air: %s authors no atmosphere" % body.name
		return
	# The coefficients are evaluated at the body's equilibrium temperature, which is §3.6's first row
	# and the only temperature there is. Named in StoichonAtmosphereModel, not guessed here.
	var temperature := StoichonAtmosphereModel.reference_temperature(
		body.content, materials, light.x, light.y
	)
	var gravity := StoichonAtmosphereModel.surface_gravity(body.content)
	var air_reach := StoichonAtmosphereModel.shell_reach(
		body.content.atmosphere, materials, temperature, gravity
	)
	body.sky_top = maxf(air_reach, atmosphere_altitude)
	# **The air's scattering numbers, derived once**, in the one dictionary the shells and the materials read. A
	# second derivation on the draw side would be a second sky, and it is the numbers rather than the shader
	# that decide what colour the air is. `sun_intensity` is `sky_scale(illuminance)` — the frame's own
	# currency (`radiance / UNIT_LUX_PER_SR`), not lux.
	body.air = {
		"rayleigh": StoichonAtmosphereModel.rayleigh_coefficient(
			body.content.atmosphere, materials, temperature
		),
		"rayleigh_scale_height": StoichonAtmosphereModel.scale_height(
			body.content.atmosphere, materials, temperature, gravity
		),
		"absorption": StoichonAtmosphereModel.absorption_coefficient(
			body.content.atmosphere, materials, temperature
		),
		# **The body's own aerosol**, scaled from Earth's — see `aerosol_coefficient`. The single number the
		# shell marches and every material applies to the star's path, so the shroud and the light on the ground
		# agree by construction.
		"mie": StoichonAtmosphereModel.aerosol_coefficient(
			body.content.clouds if body.content != null else null
		),
		"mie_scale_height": StoichonAtmosphereModel.MIE_SCALE_HEIGHT,
		"mie_anisotropy": StoichonAtmosphereModel.MIE_ANISOTROPY,
		"sun_intensity": StoichonAtmosphereModel.sky_scale(
			StoichonStarLight.illuminance(light.x, light.y)
		),
		"temperature": temperature,
	}
	status = "derived: %s, %.1f m of air" % [body.name, body.sky_top]


## **The air, as a shell at the top of its own band.** Evert, 2026-11-02: *"If a planet has an atmosphere, it
## gets at least one air volumetric shader."* One band today — ground to the atmosphere's top — with the deck's
## base as the next boundary to split on.
##
## **Its own icosphere, at level `SHELL_LEVEL`, never the patch walk.** A surface that must be visible
## everywhere cannot borrow a mesh whose coverage was selected for something else — the deleted shell rode the
## patch mesh and its horizon ended where the walk's selection did.
##
## The node's scale IS the band's outer radius, because the mesh is a unit sphere; nothing else about the node
## moves, and the shader works in the body's frame rather than in model space.
##
## **After [method derive], because the shell is made of what that derives** — its optics and the band's outer
## radius (`sky_top`). Before it, `body.air` is empty and this silently builds nothing, which is a picture with
## no air rather than an error. That is the failure this `status` exists to make visible.
func build(body: StoichonSceneBody) -> void:
	if body.air.is_empty() or body.sky_top <= 0.0:
		status = "no shell: %s has no derived air" % body.name
		return
	var outer := body.radius + body.sky_top
	body.air_shell_material = StoichonBodyRenderer.air_shell_material(
		body.air, body.radius, outer, band_inner(body)
	)
	body.air_shell = StoichonBodyRenderer.mesh_node(
		body.node, body.air_shell_material, "%sAir" % body.name
	)
	body.air_shell.mesh = StoichonIcosphere.mesh_at(SHELL_LEVEL)
	body.air_shell.scale = Vector3.ONE * outer
	status = "shell: %s, band %.1f-%.1f m" % [body.name, band_inner(body), outer]


## **The band's floor**: the ground for a body that has one, and the **lowest cloud bottom** for one that does
## not. Evert, 2026-11-02: *"I want to see the lowest cloud bottom on planets with no surface."* So the band
## reaches down THROUGH the stack rather than stopping at the top deck — every layer is then looked at through
## the same air, and the deck below a gap has air in front of it like the one above.
##
## A giant's deck bases are NEGATIVE altitudes (Saturn measures -5 km and -138 km), so neither the datum nor a
## clamp against it will do: clamping to `max(datum, cloud)` keeps the datum in exactly the case being fixed,
## and stopping at the highest cloud top leaves the lower decks with no air in front of them.
func band_inner(body: StoichonSceneBody) -> float:
	var inner := body.radius
	if body.content == null or body.content.surface == null:
		if not body.decks.is_empty():
			inner = INF
			for deck in body.decks:
				inner = minf(inner, body.radius + deck.height)
	return inner


## **What does not change, published once**: the air applied on each material's own light path, at that
## material's altitude.
##
## **A deck is published at its own height, and that is the point of the altitude argument**: a tangent clears
## the ground for a point above it, so a cloud at 1.4 km is still lit after the ground beside it has gone dark,
## and is dim and orange while it is. Publishing zero to every layer would put a cloud's sunset at the same
## instant as the ground's and take the geometry out of it.
##
## **The interior takes the whole column** — it is the deepest thing on the body.
func publish(body: StoichonSceneBody) -> void:
	StoichonBodyRenderer.apply_air(body.mesh_material, body.air, 0.0)
	if body.ocean_material != null:
		StoichonBodyRenderer.apply_air(body.ocean_material, body.air, 0.0)
	for deck in body.decks:
		StoichonBodyRenderer.apply_air(deck.material, body.air, deck.height)
	if body.interior_material != null:
		StoichonBodyRenderer.apply_air(body.interior_material, body.air, body.interior_depth)


## **The air is drawn with the body, not on a threshold of its own** — from the splat→mesh handover
## (`is_point` false) inward, whenever the atmosphere switch is on. Until 2026-12-18 it was gated on its own limb
## ring reaching 2 px (Evert, 2026-10-25: *"we are drawing the atmosphere from way too far away, as it changes
## the albedo"*), which left the planet a bare disc from the handover at 4 px of screen radius until the ring
## was 2 px wide — 32× closer for Earth, disc radius 4 px against 127 px. **The sub-pixel ring is band-limited
## in the shell instead** (`StoichonLod.air_limb_taps` → `u_limb_taps`: the pixel's rays are spread across the
## limb), so nothing is point-sampled and the air still appears with the body. Sets `body.air_shell.visible`
## too, so a strength of zero and a hidden shell cannot disagree.
func gate(body: StoichonSceneBody, enabled: bool, is_point: bool) -> float:
	if body.air_shell == null:
		return 0.0
	var strength := 0.0 if not enabled else 1.0
	body.air_shell.visible = not is_point and strength > 0.0
	return strength


## **The air's shell, per frame: where the eye is, where the star is, and how the frame is turned.**
##
## All three are in the BODY's own frame, because a GLSL float has ~7 digits and a body centre sits at 1.5e11 m;
## the subtraction happens in double in `_publish_body_frame`, and the shader only ever sees small numbers.
## `to_local` maps a fragment's VIEW space into that frame, which is what turns `normalize(VERTEX)` into the
## pixel's own ray.
##
## **This is not [method publish]'s job.** That one publishes what does not change — the optics, the band's
## radii — once, at build. These change whenever the eye moves: the four directions and the gate's strength,
## plus `u_limb_taps`, how many rays across the pixel the sub-pixel limb is averaged over.
func frame(
	body: StoichonSceneBody, to_local: Transform3D, eye_model: Vector3, sun_model: Vector3,
	strength: float, pixel_angle: float
) -> void:
	if body.air_shell_material == null:
		return
	body.air_shell_material.set_shader_parameter("u_to_local", to_local)
	body.air_shell_material.set_shader_parameter("u_eye_local", eye_model)
	body.air_shell_material.set_shader_parameter("u_sun_local", sun_model)
	body.air_shell_material.set_shader_parameter("u_strength", strength)
	# **How finely the limb is sampled** — 1 ray per pixel where the ring resolves, more across the pixel where
	# it is sub-pixel (`StoichonLod.air_limb_taps`), so the shell's own loop bound is the model's answer.
	body.air_shell_material.set_shader_parameter(
		"u_limb_taps", float(StoichonLod.air_limb_taps(body.sky_top, eye_model.length(), pixel_angle))
	)
