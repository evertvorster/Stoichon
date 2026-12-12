class_name StoichonDeckStack
extends RefCounted
## **How far from the eye a deck stops being a wall** — the near fade's range, in metres, derived rather than
## authored.
##
## **One e-folding of optical depth along the ray**: a slab of vertical depth `tau` over a thickness `T` costs
## `tau / T` per metre, so a path of `T / tau` metres carries one unit and is where the cloud visibly lets go of
## what is behind it. Both terms are already per deck — `T` is the derived condensate scale height and `tau` the
## layer's own stated depth (or `−ln(1 − opacity)`) — which is what makes this right on every body rather than an
## Earth number written into a shader. Earth's water deck, 1 604 m at tau 2.30, comes to about 700 m: Evert's own
## guess was *"hundreds of metres to a kilometre or so"*.
##
## **Bounded, because the ratio alone is not always sane.** A nearly transparent sheet (4 km at tau 0.2) would
## stay see-through from twenty kilometres away and read as a hole, and a very thick one (tau 5) would flick out
## within a few hundred metres of its own surface. So the fade lives between a quarter of the slab and four
## slabs: wide enough never to bite a deck it describes, narrow enough to keep a paper-thin one a cloud.
##
## **Zero means no fade at all**, and that is the haze's case: a veil has no thickness, so there is no interior to
## be inside of. The shader's own `max(near_range, 1.0)` makes that come out as a cap of 1.
const NEAR_RANGE_MIN := 0.25
const NEAR_RANGE_MAX := 4.0


static func fade_range(thickness: float, tau: float) -> float:
	if thickness <= 0.0:
		return 0.0
	var path := thickness
	if tau > 0.0:
		path = thickness / tau
	return clampf(path, thickness * NEAR_RANGE_MIN, thickness * NEAR_RANGE_MAX)


## **The cloud decks, as one feature**: the stack a body's air condenses into, the maps those decks are made
## of, and the per-frame publish.
##
## **What it owns:** the stack's build (`build`, from a body's air and its content layers), the system-wide
## baked-map cache (`maps`), the shadow one deck casts on the ground and the light each deck's base receives
## (`update`).
##
## **What it does not own, and must not take:**
##
## - **The deck's GEOMETRY.** A deck IS the ground's own patch array scaled to its level — the same lattice,
##   the same chunks, the same index array — so it is built and published by `StoichonScenePatches` and never
##   here. That identity is deliberate (Evert, 2026-11-01: *"the mesh that has been created by the walks shall be
##   copied, and each vertex translated. _nothing else_"*), and a deck that built its own sphere could disagree
##   with the ground about which triangles exist.
## - **The deck OBJECTS.** A body's cloud stack is a property of the body, like its air: `StoichonSceneBody.decks`
##   stays where it is, and this is the machine that fills and publishes it. The pipeline keeps reading
##   `body.decks`; this is the sole writer.
## - **The derivation.** The levels, scales and morphology are `StoichonAtmosphereModel` and `StoichonCloudModel`,
##   in `system/model/`, where the tests and the surface can reach them.
##
## `docs/API.md` § Where a feature lives is the map this belongs to.

## **The baked cloud maps, one cache for the whole system** — keyed `(body, layer)`, so a stack is entries
## rather than a second cache. It stays open: it has no local `RenderingDevice` of its own beyond the one
## `StoichonCloudGpu` opens for a bake, and a deck refines on approach like the ground.
var maps := StoichonCloudMaps.new()

## What the last operation did, in words — the cheap way to tell a stack that is working from one that is
## silently skipping, which is the failure a cloud deck actually has.
var status := "idle"


## The maps' main-thread step, once a frame: a finished `Image` becomes an `ImageTexture` here, because the
## texture is the `RenderingServer`'s.
func poll() -> void:
	maps.poll()


## **Let the cache go**, with its own reason: a refinement is a pool task (or a local device's dispatch), and
## the pool will not let a task outlive the engine. The bail goes up first so a 27 s bake stops at its next row
## rather than trading a crash for a hung exit.
func close() -> void:
	maps.close()


## **The cloud stack: one deck per layer the model places a level for.**
##
## **A loop, not a field.** Earth happens to author one deck and Jupiter two, and the code does not know the
## difference — a stack is what the next step asks for anyway and a loop costs a `for`. Evert, 2026-10-20.
##
## **A layer is paired to its level by SPECIES**, which is the only thing tying the two together: the level's
## altitude is derived from the air and the species' own condensation temperature, and the layer states what
## it is made of. A layer that names no species — the flat shorthand every body but Jupiter and Saturn
## authors — takes the highest unclaimed level, which is the deck seen from outside.
##
## A body with no air, no authored deck, or no condensable that forms a `LEVEL` gets no deck at all, which is
## three different reasons for the same empty answer and none of them a zero-height shell.
func build(body: StoichonSceneBody, materials: StoichonMaterialTable, light: Vector2) -> void:
	if body.content == null or body.content.atmosphere == null or body.content.clouds == null:
		return
	var clouds := body.content.clouds
	if clouds.layer_count() <= 0:
		return
	var gravity := StoichonAtmosphereModel.surface_gravity(body.content)
	# **`equilibrium_temperature`, never `reference_temperature`** — see `condensation_levels`. The latter
	# returns what content *pinned* as a mean surface temperature, and the tropopause is the equilibrium's
	# skin temperature: passed the pinned one, Venus's ceiling rises to 620 K and its deck disappears.
	var equilibrium := StoichonAtmosphereModel.equilibrium_temperature(
		body.content, materials, light.x, light.y
	)
	var morphology := StoichonCloudModel.morphology(body.content, materials, light.x, light.y)
	# **A FEATURELESS body draws no cloud BAND at all.** Evert, 2026-11-03: *"There still seems to be a band for the
	# atmosphere on Venus. That needs to be removed, as if it had no cloud band."* The verdict already says the band
	# scale is the planet — one cell, no structure — and a shell at one altitude is exactly the thing that verdict
	# denies: an unbroken shroud has no base, no top and no edge to see. So nothing is built, and what draws Venus is
	# its air (`air_shell.gdshader`), the same as any other body's.
	#
	# **The consequence, stated rather than discovered**: the deck was also where the shroud's brightness came from,
	# and a 92-bar CO2 atmosphere is known to render far too dark under single scattering (`Atmospheres` §13, Venus
	# at tau 16.6). If Venus comes out black, the fix is in the air's scattering, not a band put back.
	if morphology.banding == StoichonCloudModel.Banding.FEATURELESS:
		return
	var unclaimed := StoichonCloudModel.layers(
		body.content.atmosphere, materials, gravity, equilibrium, body.content
	)
	# **Two passes: the condensations first, then the veils.** A haze has no level the model can derive — it is a
	# thin sheet above the deck it belongs to — so its height is the TOP of the stack, and there is no "top" until
	# every ordinary layer has claimed its level.
	for haze_pass in [false, true]:
		for index in clouds.layer_count():
			if clouds.is_haze(index) != haze_pass:
				continue
			var level: StoichonAtmosphereModel.Condensation = null
			if haze_pass:
				level = _haze_level(body)
			else:
				level = _claim_level(unclaimed, clouds.species_at(index))
			if level == null:
				continue
			var deck := StoichonSceneBody.Deck.new()
			deck.index = index
			deck.haze = haze_pass
			deck.level = level
			deck.height = level.height
			deck.thickness = level.thickness
			deck.coverage = clouds.coverage_at(index)
			deck.albedo = clouds.albedo_at(index)
			deck.palette = _cloud_palette(clouds, index, materials)
			deck.optical_depth = clouds.optical_depth_at(index)
			# **The layer's ONE optical depth.** A layer that states none gets `−ln(1 − opacity)` — "how opaque it is
			# where it covers" already means `α = 1 − e^{−τ}` at a full column. The alpha, the base's light and the
			# shadow all read this; they used to read two numbers that no law related (3.07x apart on Earth).
			deck.tau = deck.optical_depth
			if deck.tau <= 0.0:
				deck.tau = -log(maxf(1.0 - clouds.opacity_at(index), 1.0e-3))
			deck.morphology = morphology
			deck.material = StoichonBodyRenderer.deck_material(body, deck.palette, index)
			# **How near this layer stops being a wall**, in metres — see `fade_range`. Per deck, because it is
			# the layer's own thickness against its own optical depth: Earth's water deck comes to ~700 m and its
			# ice sheet to ~3 km, and no constant could be right for both.
			deck.material.set_shader_parameter(
				"near_range", fade_range(deck.thickness, deck.tau)
			)
			# The edge detail's seed, per layer, so a stack does not fray the same edge twice.
			deck.material.set_shader_parameter("edge_seed", index * 7919 + 13)
			# **A haze gets the SECOND band scale and nothing else does** — see `body_deck.gdshader`'s
			# `envelope_*` uniforms. `cells / BROAD_DIVISOR` broad cells a hemisphere, the floor from the same
			# guess, and the phase from the body's own seed so two worlds' zones are not in the same places.
			if haze_pass:
				deck.material.set_shader_parameter(
					"envelope_lobes", maxf(morphology.cells / StoichonCloudField.BROAD_DIVISOR, 1.0)
				)
				deck.material.set_shader_parameter("envelope_floor", StoichonCloudField.BROAD_FLOOR)
				deck.material.set_shader_parameter(
					"envelope_phase",
					StoichonCloudField.meander_phase(StoichonCloudField.seed_for(body.id, index))
				)
			# **An empty node, because the geometry comes from the GROUND's walk.** A deck is the same triangles as the
			# surface under it, translated to this level's radius — see
			# `StoichonScenePatches._build_patch_arrays`. It has no sphere of its
			# own any more, and with none to pad there is no sagitta to reconcile: the walk refines until a facet's
			# sagitta is under the error budget in pixels, so a deck built on those triangles cannot dip into the ground.
			#
			# Evert, 2026-11-01: *"We need to use that for the basis of each deck... EVERYTHING that is on the planet that
			# the user can see."* The 2026-10-30 flight had the two intersecting, which is what `shell_scale` was padding
			# for; the fixed arrangement has one mesh to be right about instead of two to reconcile.
			deck.node = StoichonBodyRenderer.mesh_node(
				body.node, deck.material, "%sDeck%d" % [body.name, index]
			)
			body.decks.append(deck)
	# **Highest first, because that is the order every reader assumes**: the stack is drawn top-down, and a haze
	# is built AFTER the stack it sits on, so the append order is not that order.
	body.decks.sort_custom(func(a: StoichonSceneBody.Deck, b: StoichonSceneBody.Deck) -> bool:
		return a.height > b.height)
	# **The lowest deck gets the volume**, and only if it is a slab at all. A haze states `thickness` 0 by design
	# (`_haze_level`), so there is nothing for a medium to fill; and the lowest deck is the one a landing passes
	# through, which is the case the volume exists for. `shortcut: one volume per body, on the lowest deck — a
	# second one for an upper deck costs another march and can wait for a flight that needs it`.
	if not body.decks.is_empty():
		var lowest: StoichonSceneBody.Deck = body.decks[body.decks.size() - 1]
		if not lowest.haze and lowest.thickness > 0.0:
			lowest.volume = StoichonCloudVolume.of(lowest)
			# **The prism's reach is the deck's own `near_range`** — the distance over which a ray through this slab
			# accumulates one optical depth, which is exactly the distance at which the shell has stopped being a
			# surface. Derived rather than picked, and the same number the handover ramps over, so the volume covers
			# precisely the ground the shell gave up. Whether it is *affordable* is what the sweep is for.
			lowest.volume.set_slab(
				body.radius, lowest, StoichonDeckStack.fade_range(lowest.thickness, lowest.tau)
			)
			body.node.add_child(lowest.volume)


## **Where a HAZE sits: the top of the highest deck in the stack.**
##
## A veil has no condensation level — there is no temperature it is the crossing of; it is a thin sheet of the
## same stuff as the deck under it, above it. So its height is derived from the stack instead of claimed from
## `condensation_levels`, and `build` places the ordinary layers first so there IS a top to measure.
##
## Its `thickness` is **zero** and that is honest rather than lazy: a veil has no depth to state, and the
## shader's alpha for it comes from `1 - e^-tau` on the white texel rather than from a map's thickness. Its
## species is `"haze"`, which is how a test can tell it from a condensation without a second field.
func _haze_level(body: StoichonSceneBody) -> StoichonAtmosphereModel.Condensation:
	if body.decks.is_empty():
		return null
	var top := 0.0
	for deck in body.decks:
		top = maxf(top, deck.height + deck.thickness)
	var level := StoichonAtmosphereModel.Condensation.new()
	level.species = "haze"
	level.regime = StoichonAtmosphereModel.Condensation.Regime.LEVEL
	level.formation = StoichonAtmosphereModel.Condensation.Formation.CONDENSATION
	level.height = top
	return level


## **The level a content layer is made of**, taken out of the unclaimed pool so two layers cannot land on
## the same altitude — which on a body with one level would otherwise draw the same deck twice.
func _claim_level(
	unclaimed: Array, species: String
) -> StoichonAtmosphereModel.Condensation:
	if unclaimed.is_empty():
		return null
	var chosen := -1
	if species.is_empty():
		chosen = 0
	else:
		for index in unclaimed.size():
			if (unclaimed[index] as StoichonAtmosphereModel.Condensation).species == species:
				chosen = index
				break
	if chosen < 0:
		return null
	var level: StoichonAtmosphereModel.Condensation = unclaimed[chosen]
	unclaimed.remove_at(chosen)
	return level


## **What colour a deck is** — stated beats derived, the rule the whole table runs on: `Color(0, 0, 0, 0)`
## means "not stated", and then the species' own scattering colour is used, so water is white because water
## is white. A giant's tint is a chromophore that no species carries yet, which is why content states it.
func _cloud_palette(
	clouds: StoichonClouds, index: int, materials: StoichonMaterialTable
) -> Color:
	var stated := clouds.color_at(index)
	if stated.a > 0.0:
		return stated
	var material := materials.by_name(clouds.species_at(index))
	if material != null and material.color.a > 0.0:
		return material.color
	return Color.WHITE


## **The veil's colour: what the cloud at the eye actually REFLECTS, in the frame's own currency.**
##
## A reflectance is a FRACTION of a light, and the frame the veil is mixed into is already lit. `cloud_color ·
## ramp_gain` — 0.419 mean, 0.746 at the tops — is at most three quarters of a sunlit surface and usually less, so
## a veil painted with it can only **darken** what it covers. That is what Evert flew on 2026-12-10: *"It seems to
## trigger at the right points, but just darkens, rather than act like fog, which would de-saturate the screen, hide
## further details, and have the average colour of the cloud you are in."* It is also the lesson the *stripped* fog
## left behind — "its colour from LIGHT (albedo × illuminance), not from the deck's albedo" — recorded on 2026-12-02
## and not carried across into this rebuild.
##
## **A Lambertian surface of albedo `A` under illuminance `E` has radiance `A · E / π`**, and
## `StoichonAtmosphereModel.sky_scale(E)` — `body.air["sun_intensity"]` — is **π times** that surface's value in the
## frame's currency, because it converts an illuminance into the SKY's in-scatter radiance: a white Lambertian under
## `E` has `E/π`, and the sky's own scale is `E·π/REFERENCE_LUX`. So the divisor carries the whole conversion, the
## illuminance is derived from the body rather than authored, and no constant is introduced.
##
## `cos_elevation` is NOT here and that is deliberate: it would scale the HUE away, and the eye's cosine is the
## kernel's own (`params.palette.w`) where it can scale the *brightness* and leave the colour. Evert, 2026-12-10,
## flying the version that did scale it: *"The cumulus clouds at the terminator are orange, but when I fly through them
## the fog is white/grey."*
static func fog_palette(albedo: Vector3, gain: float, sun_intensity: float) -> Vector3:
	return albedo * gain * (maxf(sun_intensity, 0.0) / PI)


## **The fog's numbers for this frame** — the paint, how much of the frame it covers, and the air it is seen
## through — or an empty dictionary when the eye is in clear air.
##
## Evert, 2026-12-04: *"at the bottom of the decks the translucency begins before you are at the cloud. I would like
## the fog to be beginning earlier than crossing the bottom of the cloud deck, and was thinking that we could somehow
## use this radius to make that happen."*
##
## So `near_range` — the length over which a ray through this slab accumulates one optical depth, `thickness / tau`
## bounded to 0.25–4 thicknesses — is used twice: by the deck's own near fade, and here as the **anticipation
## distance**. The fog starts a whole `near_range` outside the slab in either direction and reaches full at the
## middle of it:
##
##     below the base   alpha = (altitude - (base - near_range)) / near_range,  clamped 0..1
##     base .. middle   alpha = 1
##     middle .. top    alpha = (top - altitude) / (top - middle)
##
## **The colour is the cloud's own LIT radiance**, which is a different number from its reflectance and is the
## whole of why the first rebuild only darkened the screen — see `fog_palette`, where the derivation is.
##
## `density_at_eye` is the deck's authored coverage for now; sampling the map's own texel at the eye is the next
## refinement, not this one.
func fog_for(body: StoichonSceneBody) -> Dictionary:
	if body.decks.is_empty() or body.decks[0].material == null:
		return {}
	var eye: Variant = body.decks[0].material.get_shader_parameter("eye_local")
	if not (eye is Vector3):
		return {}
	# The eye is published divided by `body.radius + height`, so it comes back by the same factor (see `deck_at`).
	var altitude: float = (eye as Vector3).length() * (body.radius + body.decks[0].height) - body.radius
	for deck in body.decks:
		if deck.haze or deck.thickness <= 0.0:
			continue
		var base := deck.height
		var top := base + deck.thickness
		var middle := base + deck.thickness * 0.5
		var near: float = fade_range(deck.thickness, deck.tau)
		if near <= 0.0:
			continue
		# **Ramp in over the radius, hold through the lower half, fade out to the top.** Evert, 2026-12-04: *"from
		# the bottom, the fog should increase in strength as before with the radius, but reach full strength at the
		# bottom of the cloud shell. It should then keep that until the middle of the shell, and fade to nothing as
		# you exit."*
		var share := 0.0
		if altitude <= base:
			share = clampf((altitude - (base - near)) / near, 0.0, 1.0)
		elif altitude <= middle:
			share = 1.0
		else:
			share = clampf((top - altitude) / maxf(top - middle, 1.0), 0.0, 1.0)
		if share <= 0.0:
			continue
		var threshold := float(deck.material.get_shader_parameter("threshold"))
		var softness := float(deck.material.get_shader_parameter("softness"))
		var colour: Variant = deck.material.get_shader_parameter("cloud_color")
		var gain: float = float(deck.material.get_shader_parameter("ramp_gain"))
		var sun: Variant = deck.material.get_shader_parameter("body_sun")
		var up := (eye as Vector3).normalized()
		# **The veil is the cloud's RADIANCE and not its reflectance** — `fog_palette` carries the derivation and
		# the measurement that made it a bug.
		#
		# **The air's transmittance at the eye is still the KERNEL's**, from `air_optics.gdshaderinc`: the same law
		# the deck, the shell and the surface compile, so the fog's colour and the sky over it cannot disagree.
		# Evert, 2026-12-04: *"Seems silly that we can't just read what the shader already compiles?"*
		var palette: Vector3 = fog_palette(
			(colour as Vector3) if colour is Vector3 else Vector3.ONE,
			gain,
			float(body.air.get("sun_intensity", 0.0))
		)
		return {
			"palette": palette,
			# **The density at the camera is the FIELD's, not the map's** — one evaluation of the function the map is a
			# sample of, through the same `covered` ramp the deck draws with. Evert, 2026-12-05: *"the shader knows how
			# deep the cloud is at the camera… why are we sampling the texel?"*
			"alpha": share * smoothstep(
				threshold - softness, threshold + softness,
				maps.field_at(body.id, deck.index, (eye as Vector3).normalized())
			),
			"air": {
				"rayleigh": deck.material.get_shader_parameter("air_rayleigh") if deck.material.get_shader_parameter("air_rayleigh") != null else Vector3.ZERO,
				"rayleigh_height": float(deck.material.get_shader_parameter("air_rayleigh_height")),
				"absorption": deck.material.get_shader_parameter("air_absorption") if deck.material.get_shader_parameter("air_absorption") != null else Vector3.ZERO,
				"mie": float(deck.material.get_shader_parameter("air_mie")),
				"mie_height": float(deck.material.get_shader_parameter("air_mie_height")),
				"cos_elevation": clampf(up.dot(sun as Vector3), 0.0, 1.0) if sun is Vector3 else 0.0,
				"altitude": altitude,
				"radius": float(deck.material.get_shader_parameter("planet_radius")),
			},
		}
	return {}


## **A deck, per frame, per layer**: the eye in the deck's own frame, and the map it should be sampling.
##
## **Not the star** — that is `_face_bodies_at_star`'s, because it is a surface fact and every body needs it,
## deck or no deck.
##
## **Publishing happens when a map lands, not every frame.** The threshold, the ramp gain and the detail
## ladder's first octave are all measured off the map in hand, so they must move together and only when it
## moves — the same rule the ground's materials follow. What changes every frame is the eye's position, which
## is two uniform writes and no measurement at all.
##
## **The eye is handed over in the deck's model space**, divided by the top radius here, in double precision:
## a deck node's model space is a unit sphere, so nothing astronomical ever reaches a `float`.
func update(
	body: StoichonSceneBody, distance: float, show_decks: bool
) -> void:
	if body.decks.is_empty():
		return
	# **One switch for this mechanism, and it reads no other one** — `show_decks = render.cloud_decks and not volume`
	# made "turn the decks on" a lie. **Read by the caller and handed in**, because this runs once per body and the
	# value cannot change within the frame.
	if not show_decks:
		for deck in body.decks:
			deck.node.visible = false
		return
	# **No level to pick any more**: the deck's sphere IS the ground's mesh, so it is refined by the same walk that
	# refines the surface under it, and there is no second tessellation to size (see `build`).
	# **In the BODY's frame**, not the world's: `face_deck` compares this against model-space directions, so a body
	# that is ever rotated (an axial tilt — see `StoichonSystemScene._build_rings`) would sample its own map from
	# the wrong direction and its coverage would land where the planet is not.
	for deck in body.decks:
		# **Divided by the radius the deck's OWN points sit at**, because `eye_local` is compared against
		# `length(p)` where `p` is a direction: `eye_radius < 1` is the test for being inside the deck's sphere. That
		# radius is now exactly `radius + height` — the walk's own subdivision is under the error budget in pixels,
		# so there is no sagitta to pad and no `shell_scale` to undo.
		# **The base's light, every frame**, because the star's direction and the sky above the deck are what
		# it is made of. Six uniform writes, and there is nothing to measure before doing them.
		# The size law takes the distance to the CENTRE, because it subtracts the radius itself.
		var texture := maps.map(
			body.id, deck.index, body.radius, deck.coverage, distance, deck.morphology,
			deck.tau
		)
		var width := maps.width_of(body.id, deck.index)
		if width == deck.published_width:
			continue
		deck.published_width = width
		# **A haze is drawn from the white texel, never from a map.** It has no field of its own to bake, and a
		# baked one would give it the cream and brown fine bands it exists to span. Its structure is the latitude
		# envelope published on its material; its opacity is `1 - e^-tau` on a uniform sheet.
		if deck.haze:
			var haze_gain := StoichonBodyRenderer.cloud_gain(deck.albedo, deck.palette, 1.0)
			StoichonBodyRenderer.apply_cloud_map(
				deck.material, StoichonBodyRenderer.white_texel(), 0, 0.0, haze_gain.value, 1.0, deck.tau
			)
			_publish_deck_shadow(body, deck, StoichonBodyRenderer.white_texel(), 0.0, 0)
			continue
		if texture == null or width <= 0:
			# **A `FEATURELESS` body has no map to threshold**, so its coverage goes in as a veil with
			# `threshold = 0` and the whole disc is cloud — the recipe's rule, and the reason a hazy world
			# reads as a shroud rather than as an absent deck.
			var veil := StoichonBodyRenderer.cloud_gain(deck.albedo, deck.palette, 1.0)
			StoichonBodyRenderer.apply_cloud_map(
				deck.material, StoichonBodyRenderer.white_texel(), 0, 0.0, veil.value, deck.coverage,
				deck.tau
			)
			# **A uniform veil casts a uniform shadow**: a one-texel white map with `threshold = 0` is a single
			# thickness everywhere, which is what a deck the model calls FEATURELESS actually is.
			_publish_deck_shadow(body, deck, StoichonBodyRenderer.white_texel(), 0.0, 0)
			continue
		# **One mean for every layer**: the gain is fitted to the mean of what the deck actually draws, `R(tau)`.
		# There used to be two paths — a tau layer fitted to its mean opacity and a ramp layer to its mean
		# thickness — and two laws for one quantity is how the top ended up opaque while the base transmitted.
		var mean := maps.opacity_mean_of(body.id, deck.index)
		var gain := StoichonBodyRenderer.cloud_gain(deck.albedo, deck.palette, mean)
		var threshold := maps.threshold_of(body.id, deck.index)
		StoichonBodyRenderer.apply_cloud_map(
			deck.material, texture, width, threshold, gain.value, 1.0, deck.tau
		)
		# **The volume is handed the same map, through the same publisher** — one call, so the two cannot come to
		# disagree about the threshold, the gain or the optical depth. It also gets `veil`, which it has no uniform
		# for: a parameter with no consumer is a no-op, and naming it here would be a second place to keep in step.
		if deck.volume != null:
			StoichonBodyRenderer.apply_cloud_map(
				deck.volume.material, texture, width, threshold, gain.value, 1.0, deck.tau
			)
		_publish_deck_shadow(body, deck, texture, threshold, width)


## **The deck nearest the ground is the one that shadows it** — the LOWEST layer, not the highest.
##
## Evert, 2026-10-20: *"only the lowest deck should be casting shadows… the deck closest to the planet will
## have the sharpest defined shadows."* A star is not a point: it subtends an angle, so a shadow's edge is a
## penumbra that widens with the distance between the casting layer and the ground. The lever arm is
## `height · tan(zenith)`, so a deck a few kilometres up smears every edge by a few kilometres while the deck
## just overhead barely smears it at all. On Earth, with one deck, this changes nothing; it is the multi-deck
## case it is written for.
##
## **Chosen by radius rather than by position in the stack**, because the rule is "closest to the planet" and
## saying that directly cannot drift from how the stack happens to be ordered.
func _shadowing_deck(body: StoichonSceneBody) -> StoichonSceneBody.Deck:
	var lowest: StoichonSceneBody.Deck = null
	var lowest_top := INF
	for deck in body.decks:
		var top := deck.height + deck.thickness
		if top < lowest_top:
			lowest_top = top
			lowest = deck
	return lowest


## **One deck's own light, and — for the deck nearest the ground — the surface's shadow.**
##
## Two targets and two currencies, and which deck they belong to is the whole of it:
##
## - **the deck itself**, always, lit by its own slab: its own map, its own `deck.tau`;
## - **the ground and the sea**, from the SHADOWING deck only.
##
## The lever arm is the deck's **top** above the surface: a shadow's offset is `height · tan(zenith)`, and
## using the base would put every shadow a slab's thickness too close to its cloud.
func _publish_deck_shadow(
	body: StoichonSceneBody, deck: StoichonSceneBody.Deck, texture: Texture2D, threshold: float,
	width: int
) -> void:
	# **No seed and no feature any more**: they existed for the shadow's own noise ladder, which is deleted — the
	# shadow now thresholds the same map the deck draws, so it cannot be a different cloud from the one overhead.
	#
	# **EVERY deck is lit by ITS OWN slab** (2026-11-03), with its own map and its own column depth. This used to
	# hand the shadowing deck's numbers to every deck material, which was invisible while a body had one deck and
	# wrong the moment it had two: Earth's ice sheet — its own tau 0.2, 82% of the star transmitted — was darkened by
	# the WATER deck's 2.30 and read as a heavy shadow it was not casting. Jupiter's and Saturn's ammonia decks were
	# lit at their water decks' tau for the same reason, from the day their stacks existed.
	#
	# **Both targets take `deck.tau`**, the one number the deck's alpha is drawn with, so a base transmits exactly
	# what the top's opacity withholds.
	StoichonBodyRenderer.apply_deck_shadow(
		deck.material, texture, width, threshold, deck.tau,
		deck.height + deck.thickness, deck.height
	)
	# **The ground and the sea take the deck NEAREST THE GROUND, and only that one** — see `_shadowing_deck`. One
	# shadow for the surface, because a star's penumbra widens with the lever arm and the deck overhead casts it.
	if deck != _shadowing_deck(body):
		return
	# **Every material that draws this body's surface, not just the land.** Evert, 2026-11-03: *"Cloud decks are
	# casting shadows on land, but not on the ocean."* The include is in both shaders and both compute
	# `deck_shadow_present()`, but this publish handed the map to `body.mesh_material` alone — so the sea asked a
	# question whose answer was never set, and drew in full sun under the same cloud as the shore beside it.
	for material in [body.mesh_material, body.ocean_material]:
		if material == null:
			continue
		StoichonBodyRenderer.apply_deck_shadow(
			material, texture, width, threshold, deck.tau,
			deck.height + deck.thickness, deck.height
		)


