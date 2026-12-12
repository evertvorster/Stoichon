extends RefCounted
## **The local cloud volume: the slab it stands for, the slot it takes, and the reach it is bounded by.**
##
## All arithmetic and scene-building, no picture. Three things can go wrong here and none of them is visible
## without a frame, so all three are asserted from the data instead:
##
##   * the volume takes a band slot of its own, above the stack — two transparent layers at one priority are ordered
##     by nothing, which is the fault the ring's dust sheet had until 2026-12-12;
##   * the volume's slab AND its reach are the deck's own derived numbers, so the medium and the shell cannot stand
##     for different clouds and the prism covers the ground the shell's near fade gave up;
##   * the gate is off away from the slab.
##
## **What is deliberately NOT asserted, because it is not a property of this code**: the deck's fade. It is
## per-fragment inside `body_deck.gdshader` and it is the ONLY fade — the volume takes no part in it. A first version
## shared a global `tau_share` with the deck to crossfade the two, and a material is one object for the whole sphere,
## so flying into a cloud faded the entire layer out. Evert flew it: *"its only the local part that should fade out,
## like before, and then volumetric shader should be drawn last, ie: over the far clouds."*
##
## What it cannot check is the march itself — a headless run has no renderer, and `shader_check.sh` compiles a
## shader without drawing it. The look is a flight.


## **Every transparent layer of a body gets its own slot, and that now includes the volume.**
##
## `band_layout` is where the slots are decided, and the volume sits directly above the deck stack in both cases —
## it draws the same cloud the decks do and replaces them as they fade, so nothing may be interleaved.
func _test_the_band_reserves_the_volumes_slot(h) -> void:
	var cases := 0
	var ties := 0
	var out_of_band := 0
	for inside in [false, true]:
		for volumes in [0, 1, 2]:
			# **Up to the clamp and not past it**: a band is sixteen slots and each volume spends one, so a body with
			# volumes carries fewer decks before two of them must tie. That limit is stated in `band_layout`, not hidden.
			for decks in (14 - volumes):
				cases += 1
				var layout: Dictionary = StoichonSystemScene.band_layout(inside, decks, volumes)
				var ring: int = int(layout["ring"])
				# Every kind of layer a body can wear: the air, each deck, each volume, and the ring's pair.
				var taken: Array[int] = [int(layout["air"]), ring, ring - 1]
				taken.append_array(layout["decks"])
				taken.append_array(layout["volumes"])
				var seen := {}
				for slot in taken:
					if slot < 0 or slot >= StoichonSystemScene.BAND_SLOTS:
						out_of_band += 1
					if seen.has(slot):
						ties += 1
					seen[slot] = true
	h.check(ties == 0, "no two transparent layers of a body share a priority (%d cases)" % cases)
	h.check(out_of_band == 0, "and every slot is inside the band, including the volumes' and the ring's pair")
	# The volumes are the LAST layers of the body, in both cases, and each has its own slot.
	for inside in [false, true]:
		var layout: Dictionary = StoichonSystemScene.band_layout(inside, 3, 2)
		var volumes: Array = layout["volumes"]
		h.check(volumes.size() == 2, "two volumes take two slots")
		var highest := int(layout["ring"])
		for slot in layout["decks"]:
			highest = maxi(highest, int(slot))
		h.check(int(volumes[0]) > highest and int(volumes[1]) > int(volumes[0]),
			"both above every deck and the ring, and in order after each other (%s)" % str(volumes))


## **The volume's slab is the deck's slab.** Both come from `radius + height` and `+ thickness` — the same two
## numbers, published from the same deck — so the medium and the shell cannot come to stand for different clouds.
##
## Titan is the interesting case and it is here because of what it proved on 2026-12-12: its deck was a zero-thickness
## shell until content named the methane layer, and a volume with no slab to fill is not built at all.
func _test_the_volume_stands_for_the_decks_own_slab(h, root: Node) -> void:
	var scene := StoichonSystemScene.from_content(load("res://systems/sol.tres"))
	if scene == null or scene.build(root) == null:
		return
	for id in ["planet:earth", "moon:titan"]:
		var body: StoichonSceneBody = scene.body_by_id(id)
		h.check(body != null and not body.decks.is_empty(), "%s has a stack" % id)
		if body == null or body.decks.is_empty():
			continue
		# **Every deck that is a SLAB has its own volume.** Evert, 2026-12-12: *"there should be one volume in each
		# cloud deck."* A haze states `thickness` 0 by design, so it has nothing for a medium to fill.
		for deck in body.decks:
			if deck.haze or deck.thickness <= 0.0:
				h.check(deck.volume == null, "no volume for a deck with no slab (%s#%d)" % [id, deck.index])
				continue
			var volume: StoichonCloudVolume = deck.volume
			h.check(volume != null, "and deck %d of %s has a volume" % [deck.index, id])
			if volume == null:
				continue
			# **One deck, one slab**: the deck's own derived numbers, and not a second set that could drift.
			h.check_near(float(volume.material.get_shader_parameter("base_radius")),
				body.radius + deck.height,
				"the volume's base is the deck's base (%s#%d)" % [id, deck.index], 0.5)
			h.check_near(float(volume.material.get_shader_parameter("top_radius")),
				body.radius + deck.height + deck.thickness,
				"and its top is the deck's top (%s#%d)" % [id, deck.index], 0.5)
			# **Twice the deck's near range.** The ball is a plateau over the whole hollowed region and a second
			# `near_range` of falloff beyond it, so the medium covers MORE than the hole rather than exactly it —
			# which is what keeps the handover from leaving a thin band. Evert, 2026-12-12.
			h.check_near(float(volume.material.get_shader_parameter("window_radius")),
				4.0 * StoichonDeckStack.fade_range(deck.thickness, deck.tau),
				"and its radius is FOUR near ranges — four optical depths (%s#%d)" % [id, deck.index], 0.5)
			h.check(not volume.visible,
				"and it starts off, because nothing is near it yet (%s#%d)" % [id, deck.index])
	# **A haze has no slab to fill** and states `thickness` 0 by design, so it gets no volume — Jupiter's white zones
	# are the case in this system.
	var hazy := false
	for body in scene.bodies:
		for deck in body.decks:
			if deck.haze and deck.volume != null:
				hazy = true
	h.check(not hazy, "no haze layer gets a volume, because it has no thickness to march")
	root.remove_child(scene.container)
	scene.container.free()


## **The gate, end to end, with the eye actually inside the slab — and then outside it.**
##
## Every one of these has to hold before the volume can draw anything at all, and each is a publish somebody has to
## make: a closed gate is invisible, and an invisible volume looks exactly like a shader that does not work.
## Evert, 2026-12-12: *"cloud decks are back as they were, but I see no sign of the volumetric cloud."* The cause was
## here — `apply_cloud_map` carries the map, the threshold, the gain and the optical depth, and nothing else, so the
## hue and the softness had to come from the deck's own build or the volume drew white and hard-edged.
##
## **And the gate is on or off, never faded.** Evert: *"the volumetric is not supposed to be faded in and out, its
## supposed to be in the right position."*
func _test_the_volume_is_visible_inside_its_slab(h, root: Node) -> void:
	var scene := StoichonSystemScene.from_content(load("res://systems/sol.tres"))
	if scene == null or scene.build(root) == null:
		return
	var titan: StoichonSceneBody = scene.body_by_id("moon:titan")
	if titan == null or titan.decks.is_empty():
		h.check(false, "Titan has a deck to stand in")
		return
	var deck: StoichonSceneBody.Deck = titan.decks[0]
	var volume: StoichonCloudVolume = deck.volume
	h.check(volume != null, "Titan's deck has a volume")
	if volume == null:
		return
	# **THE WHITE-OUT GUARD.** The volume's coverage ramp must SATURATE at the threshold, not above it: a symmetric ramp
	# whose width is widened moves its saturation point outward, every sample there carries less than full density, and
	# a thick cumulus stops blocking the horizon. That has now been broken once, by exactly that change, so the form is
	# pinned in the source rather than left to a comment: `smoothstep(threshold - feather, threshold, field)`.
	var source := FileAccess.get_file_as_string(
		"res://addons/stoichon/atmosphere/cloud_volume.gdshader"
	)
	h.check(source.contains("smoothstep(cover_threshold - feather, cover_threshold, field)"),
		"the volume's coverage ramp saturates AT the threshold, which is the white-out")
	h.check(not source.contains("float density = cloud_covered("),
		"and the density does not go through the deck's symmetric ramp")
	# **THE GAP GUARD.** The ramp's LOWER edge is the cloud's silhouette — `threshold - softness` — so the volume must not
	# use a wider one than the deck's. It did, at 0.2, and Evert flew through the clear patches it invented: *"Now I am
	# getting volumetric clouds when flying through clear patches in between clouds on both layers."* The white-out is
	# the ramp's upper edge, which `volume_covered` puts at the threshold; the width itself stays the deck's.
	var softness := float(volume.material.get_shader_parameter("softness"))
	h.check_near(softness, StoichonBodyRenderer.DECK_SOFTNESS,
		"the volume's coverage width is the deck's, so its silhouette is not widened (%.2f)" % softness, 1.0e-6)
	h.check(source.contains("smoothstep(cover_threshold - feather, cover_threshold, field)"),
		"and only the ramp's FORM differs — it saturates at the threshold")
	# **The five things that make a `MeshInstance3D` not draw at all**, none of which the other checks touch. A node
	# that is out of the tree, on no layer, or carrying an empty mesh submits nothing — and nothing is exactly what a
	# red diagnostic showed, so these are the suspects that remain.
	h.check(volume.is_inside_tree(), "it is in the tree")
	h.check(volume.get_parent() == titan.node, "parented to the body it belongs to")
	h.check(volume.layers != 0, "and on a layer (0 is how this project hides a mesh, so it is never drawn)")
	var mesh: Mesh = volume.mesh
	h.check(mesh != null, "with a mesh")
	if mesh != null:
		h.check(mesh.get_surface_count() > 0, "that has a surface to draw (%d)" % mesh.get_surface_count())
		var bounds := mesh.get_aabb()
		h.check(bounds.size.x > 0.0 and bounds.size.y > 0.0 and bounds.size.z > 0.0,
			"whose own bounds are not degenerate (%s)" % str(bounds))
	# **The bound the engine culls by.** The unit mesh is expanded kilometres wide by the vertex shader, so this is what
	# has to cover the prism; a two-metre box at the eye is culled against the camera's near plane.
	var cull := volume.custom_aabb
	h.check(cull.size.x > 0.0 and cull.size.y > 0.0 and cull.size.z > 0.0,
		"and a custom bound that covers the prism, not the unit mesh (%s)" % str(cull))
	h.check(cull.size.x >= float(volume.material.get_shader_parameter("window_radius")) * 1.9,
		"wide enough for the window it is scaled to")
	var camera := Camera3D.new()
	root.add_child(camera)
	# **A test that depends on a player setting must set it.** `test_cloud_decks` toggles `render.cloud_decks` off and the
	# suite keeps that value, so without this the deck stack returns before it publishes anything — and a volume with no
	# map draws nothing, which is indistinguishable from a volume that does not work. Restored afterwards; the rig may
	# change the world for one frame, it may not change the player's settings.
	var was_on: bool = StoichonSettings.get_value("render.cloud_decks")
	StoichonSettings.set_value("render.cloud_decks", true)
	var up := titan.node.global_transform.basis.y.normalized()
	var across := titan.node.global_transform.basis.x.normalized()
	# Inside the slab.
	var observer := titan.position + up * (titan.radius + deck.height + deck.thickness * 0.5)
	camera.global_position = observer
	camera.look_at(titan.position, across)
	scene.update_lod(camera, observer)
	h.check(volume.visible, "the volume draws with the eye inside its slab")
	# **The approach band, not a gate.** Evert, 2026-12-12: *"there should be a fade in band for the volume effect
	# itself too."* Inside the slab it is 1; the point of it is what happens either side of that.
	h.check_near(float(volume.material.get_shader_parameter("approach")), 1.0,
		"at full presence, because the eye's radius is inside the slab", 1.0e-6)
	# **The same map, or it draws a different cloud from the one the deck draws.**
	var volume_cover: Variant = volume.material.get_shader_parameter("cover")
	var deck_cover: Variant = deck.material.get_shader_parameter("cover")
	h.check(volume_cover != null and volume_cover == deck_cover,
		"and it samples the map the deck samples, not a second one (volume %s / deck %s)" % [
			str(volume_cover), str(deck_cover)])
	# **And the optical depth, which is the one input that would make it draw NOTHING while costing nothing**: a zero
	# extinction leaves every step's transmittance at 1, so the alpha is 0 and the march early-outs on nothing.
	var volume_tau: Variant = volume.material.get_shader_parameter("tau_full")
	var deck_tau: Variant = deck.material.get_shader_parameter("tau_full")
	h.check(volume_tau != null and volume_tau == deck_tau,
		"with the deck's own optical depth (volume %s / deck %s)" % [str(volume_tau), str(deck_tau)])
	if volume_tau != null:
		h.check(float(volume_tau) > 0.0, "which is a real depth and not zero (%.3f)" % float(volume_tau))
	var volume_threshold: Variant = volume.material.get_shader_parameter("threshold")
	h.check(volume_threshold != null and volume_threshold == deck.material.get_shader_parameter("threshold"),
		"and the deck's own coverage threshold (%s)" % str(volume_threshold))
	var radius := float(volume.material.get_shader_parameter("window_radius"))
	h.check(radius > 0.0, "and a ball to march (%.0f m)" % radius)
	# **The proxy is on the eye and the density is not.** The ball travels with the camera, because it stands for the
	# region the deck has faded out of; the field inside it is sampled at the sample's place in the BODY's frame, so
	# the cloud stays put and new cloud arrives from the direction of travel.
	# **In the BODY node's own frame**, which carries the axial tilt: `position` is local to it, so comparing against a
	# world-space difference would be off by the tilt's rotation and look like a bug in the publish.
	var eye_local: Vector3 = titan.node.to_local(observer)
	h.check_vector_near(volume.position, eye_local, "the ball is centred on the eye", 1.0)
	h.check_vector_near(volume.material.get_shader_parameter("volume_centre") as Vector3,
		eye_local, "and the sample frame is the body's, which is what keeps the cloud still", 1.0)
	var volume_steps := int(volume.material.get_shader_parameter("steps"))
	h.check(volume_steps > 0, "and a step count (%d)" % volume_steps)
	# Outside the air entirely — `sky_top` is what the gate reads now, so the test has to clear it rather than clear
	# the slab. Titan's air is taller than a naive 200 km above the deck.
	var away := titan.position + up * (
		titan.radius + maxf(titan.sky_top, 100_000.0) * 2.0 + deck.height + deck.thickness
	)
	camera.global_position = away
	camera.look_at(titan.position, across)
	scene.update_lod(camera, away)
	h.check(not volume.visible, "and it is off, not faint, once the eye leaves its reach")
	StoichonSettings.set_value("render.cloud_decks", was_on)
	root.remove_child(camera)
	camera.free()
	root.remove_child(scene.container)
	scene.container.free()


## **The volume draws where the deck has given up, and nowhere else.**
##
## Evert, 2026-12-12: *"it reads as a flat disk, and has the artifacts of something being drawn at exactly the same
## height as something else."* That was this gate, set to the body's whole air: twelve kilometres up, the deck is
## drawing that cloud correctly and the volume drew a second copy of it in the same place — one lit, one not. Above
## its `near_range` the deck has it, and the volume stays off.
##
## **And the third axis is present.** `detail_scale` and `detail_strength` are what make the density a function of a
## point rather than of a direction and a height; with strength at zero the picture is exactly the disc it replaced.
func _test_the_volume_draws_where_the_deck_has_given_up(h, root: Node) -> void:
	var scene := StoichonSystemScene.from_content(load("res://systems/sol.tres"))
	if scene == null or scene.build(root) == null:
		return
	var earth: StoichonSceneBody = scene.body_by_id("planet:earth")
	if earth == null or earth.decks.is_empty():
		h.check(false, "Earth has decks")
		return
	var was_on: bool = StoichonSettings.get_value("render.cloud_decks")
	StoichonSettings.set_value("render.cloud_decks", true)
	var camera := Camera3D.new()
	root.add_child(camera)
	var up := earth.node.global_transform.basis.y.normalized()
	var across := earth.node.global_transform.basis.x.normalized()

	# Twelve kilometres up: above both decks, and the deck's frame. Nothing of the volume belongs here.
	var high := earth.position + up * (earth.radius + 12_000.0)
	camera.global_position = high
	camera.look_at(earth.position, across)
	scene.update_lod(camera, high)
	var showing := 0
	for deck in earth.decks:
		if deck.volume != null and deck.volume.visible:
			showing += 1
	h.check(showing == 0, "12 km up, no volume draws — the deck is drawing that cloud (%d of %d)"
		% [showing, earth.decks.size()])

	# In the top deck's own slab: there, and with a colour and a gain, because a black cloud is worse than none.
	var ice: StoichonSceneBody.Deck = earth.decks[0]
	var inside := earth.position + up * (earth.radius + ice.height + ice.thickness * 0.5)
	camera.global_position = inside
	camera.look_at(earth.position, across)
	scene.update_lod(camera, inside)
	var volume: StoichonCloudVolume = ice.volume
	h.check(volume != null and volume.visible, "inside the slab the volume draws")
	if volume != null:
		# **The volume's colour is a RADIANCE now** — `cloud_color` and `ramp_gain` are the deck's reflectance and the
		# volume reads neither, so a black cloud here would be a zero radiance.
		var radiance: Variant = volume.material.get_shader_parameter("cloud_radiance")
		h.check(radiance is Vector3 and (radiance as Vector3).length() > 0.01,
			"with a lit radiance that is not black (%s)" % str(radiance))
		# The third axis: a billow size in metres and a strength that is on — both derived from THIS deck.
		var scale_m := float(volume.material.get_shader_parameter("detail_scale"))
		h.check_near(scale_m, StoichonCloudVolume.detail_scale_for(ice.thickness),
			"and a billow size taken from the deck's own depth (%.0f m)" % scale_m, 0.5)
		var strength := float(volume.material.get_shader_parameter("detail_strength"))
		h.check_near(strength, StoichonCloudVolume.detail_strength_for(ice.tau),
			"with an erode strength taken from how opaque it is (%.2f)" % strength, 1.0e-6)
		h.check(strength > 0.0 and strength <= 1.0, "and inside a usable range")
		# **And the star**, published by the same call that publishes it to the ground and the decks — a volume that
		# missed it would be lit by the shader's default instead of by the light the rest of the body has.
		# **A radiance and not a reflectance.** `ALBEDO = radiance · lit`, and a reflectance there can only darken a
		# frame that is already lit — the fault the deleted fog recorded and this volume repeated.
		var in_scatter: Variant = volume.material.get_shader_parameter("cloud_radiance")
		h.check(in_scatter is Vector3 and (in_scatter as Vector3).length() > 0.001,
			"and its LIT RADIANCE, not a reflectance (%s)" % str(in_scatter))
		# **The star's colour, which the engine never exposes** — it applies the temperature to everything it lights and
		# gives nothing back, so an `unshaded` medium beside a lit deck draws neutral-white where the deck is warm.
		var star: Variant = volume.material.get_shader_parameter("star_colour")
		h.check(star is Vector3, "and the star's own colour (%s)" % str(star))
		if star is Vector3:
			var star_rgb := star as Vector3
			# A blackbody is not grey: red and blue differ. (A `Vector3` has `.x/.y/.z` — there is no colour accessor.)
			h.check(not is_equal_approx(star_rgb.x, star_rgb.z),
				"which is a blackbody and not a neutral grey (%s)" % str(star_rgb))
		# **The air's optics, from the same publisher the decks get** — the air between the star and a LOW cloud is what
		# reddens its light, and it is the reason a cumulus is creamy where a cirrus is white. Same star, different
		# column.
		h.check(volume.material.get_shader_parameter("air_rayleigh") != null,
			"and the air's own optics, so its light is scattered on the way in")
		h.check(float(volume.material.get_shader_parameter("planet_radius")) > 0.0,
			"and the radius a sample's altitude is measured from")
		var sun: Variant = volume.material.get_shader_parameter("body_sun")
		h.check(sun is Vector3 and (sun as Vector3).length() > 0.5,
			"and the star's own direction (%s)" % str(sun))
	StoichonSettings.set_value("render.cloud_decks", was_on)
	root.remove_child(camera)
	camera.free()
	root.remove_child(scene.container)
	scene.container.free()


func run(h, root: Node) -> void:
	_test_the_band_reserves_the_volumes_slot(h)
	_test_the_volume_stands_for_the_decks_own_slab(h, root)
	_test_the_volume_is_visible_inside_its_slab(h, root)
	_test_the_volume_draws_where_the_deck_has_given_up(h, root)
	_test_the_scales_a_billow_could_come_from(h, root)


## **The scales a billow could be derived from, printed per layer** — the instrument for choosing item 2.
##
## The 3D detail is one global 300 m today, which is why every cloud's lumps are the same size on every body. Three
## candidates already exist in the model and all three differ per body and per material:
##
##   * the deck's own `thickness` — the condensate scale height, `(R/L)·T_base²/Γ`, capped by the tropopause;
##   * the **eddy scale in metres** — `eddy_angular_scale × radius`, the size of the structures the weather map draws;
##   * the **band scale in metres** — one circulation cell, `(π/2)/cells × radius`.
##
## Printed rather than asserted because it is a measurement, not a contract: the choice needs the numbers on every body
## in Sol first, and the assertion that follows will pin whichever one is chosen.
func _test_the_scales_a_billow_could_come_from(h, root: Node) -> void:
	var scene := StoichonSystemScene.from_content(load("res://systems/sol.tres"))
	if scene == null or scene.build(root) == null:
		return
	print("    ---   billow candidates, per body layer")
	print("    ---   %-16s %6s %10s   %-28s %14s" % ["body", "deck", "thick m", "derived", "vs the march"])
	for body in scene.bodies:
		for deck in body.decks:
			if deck.haze or deck.thickness <= 0.0 or deck.morphology == null:
				continue
			var eddy := StoichonCloudField.feature_angle(deck.morphology) * body.radius
			var band := 0.0
			if deck.morphology.cells > 0.0:
				band = (PI * 0.5) / deck.morphology.cells * body.radius
			h.check(deck.thickness > 0.0 and eddy > 0.0,
				"%s#%d has a thickness and an eddy scale" % [body.id, deck.index])
			# **The march's own sampling rate against the billow it must show**, which is the state of review item 2.
			# `dt` is the ball's diameter over the step count, and a billow needs about four samples across to be drawn
			# rather than aliased. Below 4 the structure on screen is aliased noise that the dither hides.
			var billow := StoichonCloudVolume.detail_scale_for(deck.thickness)
			var near := StoichonDeckStack.fade_range(deck.thickness, deck.tau)
			var dt := (8.0 * near) / float(StoichonCloudVolume.DEFAULT_STEPS)
			print("    ---   %-16s %6d %10.0f   billow %6.0f m   erode %.2f   dt %6.0f m   billow/dt %5.2f" % [
				body.id, deck.index, deck.thickness, billow,
				StoichonCloudVolume.detail_strength_for(deck.tau), dt, billow / dt
			])
	root.remove_child(scene.container)
	scene.container.free()
