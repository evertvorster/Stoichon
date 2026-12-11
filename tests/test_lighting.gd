extends RefCounted
## The star as a light source, and the window the frame's metre clamps into.
## The physics here is checkable against measured values, and that is the point: the solar constant
## and the Sun's effective temperature are two independently measured numbers the model has to land
## on. Whether it *looks* right, and whether exposure pumps while flying, are not checkable and are
## not claimed to be.

const Settings := preload("res://addons/stoichon/settings/settings.gd")
const AU := 1.495978707e11
const SOLAR_CONSTANT := 1361.0 ## W/m² at 1 au, measured
const SUN_EFFECTIVE_TEMPERATURE := 5772.0 ## K, measured


## **The exposure's approach is exponential in STOPS**, so the same rate closes a large change quickly and
## settles a small one finely. Evert, 2026-10-21: *"if there is a large difference between the current EV and
## the demanded EV it should close in on it quickly, and then fine tune."*
##
## The shader does `exp2(mix(log2(current), log2(target), 1 - exp(-rate*delta)))`; this is that arithmetic, so
## the claim "halves every ln2/rate seconds" is a test rather than a comment. The GPU side is the same formula
## with the same numbers, and the setting is what feeds `rate`.
func _test_adaptation_halves(h) -> void:
	var rate: float = StoichonExposure.ADAPTATION_RATE
	var half_life := log(2.0) / rate
	h.check(half_life > 0.05 and half_life < 2.0,
		"the default rate halves the gap every %.2f s" % half_life)

	# A twenty-stop jump, stepped at 60 Hz: the gap must halve on schedule, and never overshoot.
	var target_ev := 20.0
	var current_ev := 0.0
	var steps := int(round(10.0 * 60.0))
	var halved_on_time := true
	# **Whether the window was ever entered.** The comparison only runs within half a step of the half-life, so a
	# rate whose half-life falls outside the ten seconds walked here left the flag at its initial `true` and the
	# check green without having looked at anything.
	var sampled := false
	for i in steps:
		var delta := 1.0 / 60.0
		var t := clampf(1.0 - exp(-rate * delta), 0.0, 1.0)
		current_ev = lerpf(current_ev, target_ev, t)
		var elapsed := float(i + 1) * delta
		# Half a second past the half-life, the gap must be under half what it was at the half-life.
		if absf(elapsed - half_life) < delta * 0.5:
			sampled = true
			var gap_at_half_life := absf(target_ev - current_ev)
			if gap_at_half_life > 20.0 * 0.55:
				halved_on_time = false
	h.check(sampled,
		"the half-life is inside the ten seconds this steps through, so the comparison below is real")
	h.check(sampled and halved_on_time,
		"and a large gap is down to about half of itself one half-life later")
	h.check(absf(target_ev - current_ev) < 0.01,
		"while ten seconds of it settles within a hundredth of a stop (%.4f)" % absf(target_ev - current_ev))
	h.check(current_ev <= target_ev + 1.0e-9, "and it never overshoots")

	# **And the shader is the same law, checked from the other side.** Everything above is a transcription of
	# the GPU's arithmetic, so on its own it can only fail if someone edits *this file*: the shader could stop
	# halving tomorrow and these checks would stay green. `--headless` cannot run the pass (no
	# `RenderingDevice`), so the strongest headless claim available is on the SOURCE — the ease, the log2
	# space, the mix, and the rate arriving as a push constant rather than a literal.
	var source: String = StoichonExposurePass.FINALIZE_SOURCE
	h.check(source.contains("exp2(mix("),
		"the finalize shader eases in log2 space with exp2(mix(...)), which is the law asserted above")
	h.check(source.contains("1.0 - exp(-params.rate * params.delta)"),
		"and takes its rate from the uniform block rather than a literal")
	h.check(not source.contains("0.35"),
		"so the half-life is a setting, not a number baked into the shader")
	# **What this cannot see**, said rather than implied: the behaviour needs a render, and
	# `tests/probe_frame_exposure.gd` is that instrument.


func run(h, root: Node) -> void:
	print("  light")
	_test_adaptation_halves(h)

	# Without this project setting Godot ignores light_intensity_lux entirely, and every number below
	# would be correct and invisible.
	if not bool(ProjectSettings.get_setting("rendering/lights_and_shadows/use_physical_light_units", false)):
		h.check(false, "physical light units are ON — with them off Godot ignores light_intensity_lux")
		return
	# The check above fails the suite when the setting is off, so there is nothing to assert here: a `check(true)`
	# after a guard is a count that cannot fail.

	var sol: StoichonSolarSystem = h.sol()
	h.check(sol != null, "Sol loads")
	if sol == null:
		return
	var star := sol.star()

	_test_the_star(h, star)
	_test_the_star_light(h, sol, root)
	_test_the_planetshine(h, sol, root)
	_test_the_frame_exposure(h)
	_test_the_shadow_law(h)


## **The night side's light, held against the two figures the project already measured.** A full Luna delivers ~0.22 lux
## to Earth (against a measured 0.25) and a full Earth delivers **10.62 lux** to Luna — that second is `Lighting Plan`'s
## planetshine note, computed from this project's own content, and it lands on the literature figure. The number was
## never the problem with moonlight; three *deliveries* were rolled back in 2026-11-03 and the law was right all along.
##
## The geometry here is stated rather than read from the content, because a moon's phase at the scene's epoch is a
## coincidence and a test that depends on it fails on the day the orbits are re-authored. What is read from the content
## is Luna's own bond albedo and radius, so a wrong one there fails here.
func _test_the_planetshine(h, sol: StoichonSolarSystem, root: Node) -> void:
	var materials := StoichonMaterialTable.engine_table()
	var luna := sol.body_by_id("moon:luna")
	h.check(luna != null, "Sol authors Luna")
	if luna == null:
		return

	# **Earth seen from Luna, at full phase.** The record's own inputs: Earth's bond albedo 0.3022, 127,949 lux of
	# daylight, and the exact cap's 8.63e-4 sr — which comes to 10.62 lux. The star is placed BEHIND the observer, or
	# the phase reads new and the answer is zero for the wrong reason.
	var earth_position := Vector3(3.844e8, 0.0, 0.0)
	var origin := Vector3.ZERO
	var behind := Vector3(-1.5e11, 0.0, 0.0)
	h.check_near(
		StoichonLuminance.disc_solid_angle(6.371e6, 3.844e8), 8.63e-4,
		"Earth's exact spherical cap from Luna is the recorded 8.63e-4 sr", 1.0e-6
	)
	h.check_near(
		StoichonLuminance.irradiance(127949.0, 0.3022, 6.371e6, earth_position, origin, behind),
		10.62, "so a full Earth delivers the recorded 10.62 lux to Luna", 0.11
	)
	# **And Luna onto Earth**, with Luna's own albedo from the content. The band is wide on purpose: 0.22 lux on 0.25
	# measured is the *record's* agreement and this law's is not the same arithmetic, so the claim is the magnitude.
	var moon_lux := StoichonLuminance.irradiance(
		128000.0, StoichonSurfaceModel.bond_albedo(luna, materials), luna.radius,
		origin, earth_position, Vector3(1.5e11, 0.0, 0.0)
	)
	h.check(moon_lux > 0.1 and moon_lux < 0.5,
		"and a full Luna delivers ~0.22 lux to Earth (%.3f lux, measured 0.25)" % moon_lux)
	# **A new moon lights nothing** — and it is the same law, not a special case: the phase term is zero.
	h.check_near(
		StoichonLuminance.irradiance(
			128000.0, StoichonSurfaceModel.bond_albedo(luna, materials), luna.radius,
			origin, earth_position, Vector3(-1.5e11, 0.0, 0.0)
		),
		0.0, "while a new moon delivers nothing at all", 1.0e-12
	)
	# A point at or inside the body has no disc above it, and that guard is what keeps a division out of `acos`.
	h.check(StoichonLuminance.disc_solid_angle(6.371e6, 6.0e6) == 0.0,
		"and an observer inside a body is not lit by its disc")

	# **The plumbing carries that answer**, and the arguments are what is checked: the scene's own positions, Luna's
	# radius as the source and Earth as the observer — swap the last two and the phase inverts, so this cannot pass by
	# calling the same law twice at random.
	var scene := StoichonSystemScene.from_content(sol)
	h.check(scene != null, "a scene wraps Sol")
	if scene == null:
		return
	scene.build(root)
	var earth := scene.body_by_id("planet:earth")
	var moon := scene.body_by_id("moon:luna")
	var star_position := scene.body_by_id("star:sol").position
	var answer := scene._planetshine(earth)
	var expected := StoichonLuminance.irradiance(
		StoichonStarLight.illuminance(
			StoichonStarModel.luminosity(sol.star()), moon.position.distance_to(star_position)
		),
		StoichonSurfaceModel.bond_albedo(luna, materials), moon.radius,
		moon.position, earth.position, star_position
	)
	h.check_near(float(answer.get("light", 0.0)), expected,
		"the scene's moonlight is the law's, at the scene's own positions", 1.0e-9)
	# **Unconditional, deliberately.** These were guarded on the epoch giving a lit moon, which means a silent skip the day
	# the orbits are re-authored — the "test that cannot fail" shape. An empty answer now fails the first check loudly
	# (a zero-length direction is not normalised), which is the report worth having.
	h.check(not answer.is_empty() and float(answer.get("light", 0.0)) > 0.0,
		"the scene's epoch gives Earth a lit moon, so the direction below has something to point with")
	var direction: Vector3 = answer.get("direction", Vector3.ZERO)
	h.check(direction.is_normalized(), "and points at the moon")
	h.check(direction.dot((moon.position - earth.position).normalized()) > 0.999,
		"which is the direction to it from the body, in world space")

	# **The other direction of the same law**: a moon's night side is lit by its planet, which is `earthshine` — 10.62 lux
	# from a full Earth, the figure the record already has. Asserted against the law with the roles swapped, so this cannot
	# pass by calling the same expression twice at random: the illuminator is Earth, the observer is Luna.
	var luna_answer := scene._planetshine(moon)
	var earth_on_luna := StoichonLuminance.irradiance(
		StoichonStarLight.illuminance(
			StoichonStarModel.luminosity(sol.star()), earth.position.distance_to(star_position)
		),
		StoichonSurfaceModel.bond_albedo(earth.content, materials), earth.radius,
		earth.position, moon.position, star_position
	)
	h.check_near(float(luna_answer.get("light", 0.0)), earth_on_luna,
		"and a moon's own night side is lit by its planet, which is the same law with the roles swapped", 1.0e-9)
	h.check(not luna_answer.is_empty() and float(luna_answer.get("light", 0.0)) > 0.0,
		"and the epoch gives Luna a lit planet, for the same reason")
	h.check((luna_answer.get("direction", Vector3.ZERO) as Vector3).dot(
		(earth.position - moon.position).normalized()
	) > 0.999, "pointing at the planet it orbits")

	# **Nothing else in the system, and that is measured rather than assumed.** Mars at its closest approach is the
	# brightest neighbour the inner system has, and a full moon is what it is being compared with.
	var mars := scene.body_by_id("planet:mars")
	var mars_lux := 0.0
	if mars != null and mars.content != null:
		mars_lux = StoichonLuminance.irradiance(
			StoichonStarLight.illuminance(StoichonStarModel.luminosity(sol.star()), 0.524 * 1.495978707e11),
			StoichonSurfaceModel.bond_albedo(mars.content, materials), mars.radius,
			Vector3(7.84e10, 0.0, 0.0), Vector3.ZERO, Vector3(-1.5e11, 0.0, 0.0)
		)
	# **No `%e` in this suite** — GDScript has no such format character, and the third time it bit it was a `%.4g`.
	var neighbour := mars_lux / maxf(moon_lux, 1.0e-12)
	h.check(moon_lux > 0.0 and neighbour < 0.01,
		"while a neighbouring planet at its closest delivers %s of a moon's light, so the search stops at children and "
			% [String.num(neighbour, 6)] + "the parent")

	# **The nearest omission is a SIBLING**, which the planet case above does not cover and the code does omit: Io delivers
	# 0.158 lux to Europa at their closest, 0.6 % of Jupiter's 26.9 there. Same law, content radii and albedos, full phases.
	var io := sol.body_by_id("moon:io")
	var europa := sol.body_by_id("moon:europa")
	var jupiter := sol.body_by_id("planet:jupiter")
	var sibling := 0.0
	var parent := 0.0
	if io != null and europa != null and jupiter != null:
		var at_jupiter := StoichonStarLight.illuminance(
			StoichonStarModel.luminosity(sol.star()), jupiter.orbit.semi_major_axis
		)
		sibling = StoichonLuminance.irradiance(
			at_jupiter, StoichonSurfaceModel.bond_albedo(io, materials), io.radius,
			Vector3(2.5e8, 0.0, 0.0), Vector3.ZERO, Vector3(-1.5e11, 0.0, 0.0)
		)
		parent = StoichonLuminance.irradiance(
			at_jupiter, StoichonSurfaceModel.bond_albedo(jupiter, materials), jupiter.radius,
			Vector3(6.711e8, 0.0, 0.0), Vector3.ZERO, Vector3(-1.5e11, 0.0, 0.0)
		)
	h.check(parent > 0.0 and sibling / maxf(parent, 1.0e-12) < 0.01,
		"and a sibling moon, the nearest omission, delivers %s lux against the parent's %s — a ratio of %s"
			% [String.num(sibling, 3), String.num(parent, 2),
				String.num(sibling / maxf(parent, 1.0e-12), 6)])

	# **A star is lit by nothing** — it emits — so the one body `_planetshine` answers nothing for is the star itself.
	h.check(scene._planetshine(scene.body_by_id("star:sol")).is_empty(),
		"and the star is lit by nothing, so its planets are not published as its moonshine")

	# **A body whose light is zero is PUBLISHED as zero**, not left at whatever the last frame wrote — the stale-uniform
	# fault this project has already paid for once, with `tau_full`. The publish is unconditionally called, which is a
	# source check because no compiler can see it, and the end-to-end check below is what proves the write lands.
	var scene_code := FileAccess.get_file_as_string("res://addons/stoichon/system/system_scene.gd")
	h.check(scene_code.contains("if _planetshine_published.get(body.id) != pair:")
			and scene_code.contains("StoichonBodyRenderer.face_planetshine(material, shine_model, planetshine_light)"),
		"the per-body publish writes the moon's light when it CHANGES, a zero included")

	# **END TO END, through a real frame.** The materials are published from `_publish_body_frame`, which runs *after* a
	# body has a mesh — so a check that reads a material on a freshly built scene reads `null` and asserts nothing. The
	# wait is the scene's own join (`await_patch_builds`), not a guessed number of frames; and the camera's basis is
	# assigned directly because `look_at` fails silently at the origin.
	var camera := Camera3D.new()
	root.add_child(camera)
	camera.global_position = earth.node.global_position + Vector3(0.0, 0.0, earth.radius * 3.0)
	camera.basis = Basis.looking_at(
		(earth.node.global_position - camera.global_position).normalized(), Vector3.UP
	)
	camera.current = true
	scene.update_lod(camera)
	scene.await_patch_builds()
	var wants := {"the ground": earth.mesh_material}
	if not earth.decks.is_empty():
		wants["a deck"] = earth.decks[0].material
	var from_scene := float(scene._planetshine(earth).get("light", 0.0))
	var expected_uniform := StoichonRadiance.frame(from_scene / PI)
	for named in wants:
		var material: ShaderMaterial = wants[named]
		var published: Variant = material.get_shader_parameter("planetshine_light")
		h.check(published != null and float(published) > 0.0,
			"%s is handed the moon's light by a real frame" % named)
		h.check_near(float(published if published != null else -1.0), expected_uniform,
			"which is the scene's own derivation, in the frame's currency", 1.0e-9)
	camera.queue_free()

	# **`face_planetshine` writes an ILLUMINANCE as the frame's radiance**, which is the one conversion between the derivation
	# and the shaders: a white Lambertian under `E` has radiance `E/pi`, and that is what a reflectance is multiplied by.
	StoichonBodyRenderer.face_planetshine(earth.mesh_material, Vector3.RIGHT, 0.5)
	h.check_near(float(earth.mesh_material.get_shader_parameter("planetshine_light")),
		StoichonRadiance.frame(0.5 / PI),
		"and the material is handed the irradiance in the frame's currency", 1.0e-6)
	h.check((earth.mesh_material.get_shader_parameter("planetshine_direction") as Vector3).is_equal_approx(Vector3.RIGHT),
		"with the direction as it was given")

	# **The law has ONE home and both surfaces spend it** — a uniform nothing multiplies is a night side lit by nothing,
	# which this project has paid for twice, and two copies of the same expression drift the moment one is edited.
	var lens := FileAccess.get_file_as_string("res://addons/stoichon/render/star_transmission.gdshaderinc")
	h.check(lens.contains("vec3 planetshine_radiance(") and lens.contains("star_transmission(up, planetshine_direction"),
		"the moon's light has one home, with the moon's own horizon and its own air in it")
	for path in ["res://addons/stoichon/atmosphere/body_deck.gdshader",
			"res://addons/stoichon/render/body_surface.gdshader"]:
		h.check(FileAccess.get_file_as_string(path).contains("planetshine_radiance("),
			"%s spends it, from that one place" % String(path).get_file())


## The frame-wide pass's two preconditions, both of which are traps that cost a measurement each.
##
## Marked 2026-10-15: `identity()` must keep the camera attributes **attached**, and the reason is not
## cosmetic — with `attributes = null` the engine skips the factor that implements Godot's lux convention
## (`light_storage.cpp:764` applies it only `if camera_attributes.is_valid()`) and a scene renders about
## **95x too bright**. The second is that the pass owns the exposure now, so the camera's own multiplier
## must be 1.0 or the two multiply.
func _test_the_frame_exposure(h) -> void:
	var exposure := StoichonExposure.new()
	h.check(exposure.attributes != null, "the camera's attributes always exist")
	h.check(
		not exposure.attributes.auto_exposure_enabled,
		"and Godot's own auto-exposure is off: the frame average is not allowed to set this"
	)
	exposure.identity()
	h.check(
		exposure.attributes != null,
		"identity KEEPS the camera attributes — `null` skips Godot's lux convention and is 95x bright"
	)
	h.check_near(
		exposure.attributes.exposure_multiplier, 1.0,
		"and puts the multiplier at 1.0, so the frame-wide pass owns the exposure alone", 1e-12
	)


func _test_the_star(h, star: StoichonSystemBody) -> void:
	var luminosity := StoichonStarModel.luminosity(star)
	h.check_near(luminosity, 3.828e26, "the Sun's pinned luminosity is 3.828e26 W", 1.0e24)

	# L and R are measured independently, so this checks the data rather than restating it.
	var temperature := StoichonStarModel.effective_temperature(luminosity, star.radius)
	h.check_near(temperature, SUN_EFFECTIVE_TEMPERATURE,
		"Stefan-Boltzmann gives 5772 K from L and R (%.1f)" % temperature, 5.0)

	# The colour follows the temperature, by the blackbody fit the Shaders project already uses —
	# taken rather than invented, and linearised on the way out.
	var sun_color := StoichonStarModel.color(temperature)
	h.check(sun_color.r >= sun_color.g and sun_color.g >= sun_color.b,
		"so the Sun is warm white (%.3f, %.3f, %.3f)" % [sun_color.r, sun_color.g, sun_color.b])
	h.check(sun_color.r > 0.9 and sun_color.b > 0.6, "and near-white rather than strongly tinted")

	# A cooler star is markedly redder and a hotter one bluer — the point of deriving it at all, since
	# it means every stellar class is free.
	var cool := StoichonStarModel.color(3000.0)
	var hot := StoichonStarModel.color(15000.0)
	h.check(cool.r > cool.b * 3.0,
		"a 3000 K star is markedly redder (%.3f red against %.3f blue)" % [cool.r, cool.b])
	h.check(hot.b > hot.r, "and a 15000 K star is bluer than it is red")


func _test_the_star_light(h, sol: StoichonSolarSystem, root: Node) -> void:
	var luminosity := StoichonStarModel.luminosity(sol.star())

	h.check_near(StoichonStarLight.irradiance(luminosity, AU), SOLAR_CONSTANT,
		"one au receives the solar constant, 1361 W/m²", 2.0)
	h.check_near(StoichonStarLight.illuminance(luminosity, AU), 128000.0,
		"which is 128,000 lux of daylight", 2000.0)

	var earth := sol.body_by_id("planet:earth")
	h.check_near(StoichonStarLight.irradiance(luminosity, earth.orbit.semi_major_axis), SOLAR_CONSTANT,
		"and Earth's own orbit gives the same number", 10.0)

	var neptune := sol.body_by_id("planet:neptune")
	var dim := StoichonStarLight.illuminance(luminosity, neptune.orbit.semi_major_axis)
	h.check(dim > 100.0 and dim < 200.0,
		"Neptune gets about 140 lux — dim, and not black (%s lux)" % String.num(dim))

	# --- the star's angular size, which is derived rather than stated -------------------------------
	# `asin(R/d)`, against the three distances the LOD plan's phase 1b names. The constant this replaced
	# was the Sun's disk at one au: right there, and wrong everywhere else — 2.6x too small at Mercury,
	# 30x too large at Neptune. The star's radius is read from the content rather than restated, so a
	# wrong radius in `sol.tres` fails here too.
	var sun_radius: float = sol.star().radius
	h.check_near(rad_to_deg(StoichonLod.angular_radius(sun_radius, AU)), 0.266,
		"the Sun's angular radius at one au is the 0.533-degree disk halved", 0.001)
	h.check_near(rad_to_deg(StoichonLod.angular_radius(sun_radius, 0.39 * AU)), 0.683,
		"at Mercury it is 2.6x that, which a constant fixed at 1 au could not have carried", 0.002)
	h.check_near(rad_to_deg(StoichonLod.angular_radius(sun_radius, 30.07 * AU)), 0.0089,
		"and at Neptune it is 30x the other way (%.4f degrees)"
			% rad_to_deg(StoichonLod.angular_radius(sun_radius, 30.07 * AU)), 0.0005)
	h.check(StoichonLod.angular_radius(0.0, AU) == 0.0,
		"and a body with no radius has no angular size, rather than a division by nothing")

	# **The camera's own multiplier is identity**, because `StoichonExposurePass` applies the exposure
	# frame-wide; anything else here would be applied twice. Godot's auto-exposure stays off, so the frame
	# average is not allowed to set it either.
	var attributes := StoichonExposure.new().attributes
	h.check(not attributes.auto_exposure_enabled,
		"auto-exposure is off: the frame average is not allowed to set this")
	h.check_near(attributes.exposure_multiplier, 1.0, "and starts at Godot's own reference", 1.0e-9)

	# **The metre's arithmetic and the adaptation are not checked here.** `StoichonExposurePass` does both
	# against the rendered frame, and **the suite cannot see it**: `tests/run.sh` runs `--headless`, where
	# there is no `RenderingDevice` and nothing is drawn. What is checkable headlessly is the arithmetic
	# (`tests/test_meter.gd`) and the wiring below; the *behaviour* needs a render, and
	# `tests/probe_frame_exposure.gd` is that instrument.

	# **The range is 32 stops, and both ends of it are states of the eye** — the floor is fully
	# light-adapted, the ceiling is how far a dark-adapted eye opens. Evert, 2026-10-15: *"open the
	# EV range to 32."* The floor being below 1.0 is the check that it is a *state* and not a guess: a
	# sunlit surface at middle grey is 1.0, and "as bright as the eye still adapts to" is a sunlit
	# surface that is BRIGHTER than middle grey, so the multiplier is smaller.
	var range_stops := log(StoichonExposure.MAX_MULTIPLIER / StoichonExposure.MIN_MULTIPLIER) / log(2.0)
	h.check_near(range_stops, 32.0, "the exposure can swing 32 stops (%.2f)" % range_stops, 0.01)
	h.check(StoichonExposure.MIN_MULTIPLIER < 1.0 and StoichonExposure.MIN_MULTIPLIER > 0.0,
		"with the floor under middle grey and above zero (%.4f)" % StoichonExposure.MIN_MULTIPLIER)

	# **The ceiling is a setting now** — `exposure.range_stops`, in stops above the floor — because a
	# frame of nothing but stars has no mean luminance to answer with and the metre asks for the top of
	# the window. The declared default has to reproduce the derived `MAX_MULTIPLIER` exactly, or the
	# window moves the day someone edits the registry, so the two are tied here rather than trusted.
	h.check_near(StoichonExposure.max_multiplier_for_stops(range_stops),
		StoichonExposure.MAX_MULTIPLIER, "the ceiling formula reproduces the derived window",
		StoichonExposure.MAX_MULTIPLIER * 1.0e-9)
	var declared_stops := float(Settings.default_of("exposure.range_stops"))
	h.check_near(declared_stops, range_stops,
		"and the setting's declared default is that same window (%.2f stops)" % declared_stops, 1.0e-6)
	h.check(StoichonExposure.max_multiplier_for_stops(16.0) < StoichonExposure.MAX_MULTIPLIER,
		"a smaller window caps the gain, which is what the setting is for")

	# **AgX ignores `tonemap_white`**, and the engine says so outright: *"tonemap_agx_white will be
	# used instead when using the TONE_MAPPER_AGX tonemapper"*. The derivation this file is built on
	# is done against a white point of **6.0**, so setting only `tonemap_white` left the curve running
	# at its own default of 16.29 — a curve the exposure's arithmetic was never written against.
	# Checked as an equality between the two rather than against a second constant, so they cannot
	# drift apart again. (The magnitude of the fix is small — the white parameter shapes the shoulder
	# only, and Sirius moves about 4% — but a constant and a curve that disagree about white is a trap
	# for the next person either way.)
	var environment := Environment.new()
	StoichonExposure.configure(environment)
	h.check(environment.tonemap_mode == Environment.TONE_MAPPER_AGX,
		"the tone curve is AgX, the one built for a wide range without ACES' highlight colour shifts")
	h.check_near(environment.tonemap_agx_white, environment.tonemap_white,
		"and the white point actually in force is the one the arithmetic uses (%.2f)"
			% environment.tonemap_agx_white, 1.0e-6)
	# **The glow has to be able to light a SINGLE pixel**, and Godot's default cannot. `glow_levels/1` is
	# the most local level and it defaults to 0.0, so the glow starts at a mip whose downsample has already
	# averaged a lone pixel away: a cluster of bright pixels survives that and blooms, an isolated one does
	# not, and the asymmetry hides. Evert, 2026-10-15, of the point of light a sub-pixel body becomes:
	# *"I see Venus as a solid white pixel."*
	h.check(float(environment.get("glow_levels/1")) > 0.0,
		"the most LOCAL glow level is on, so a single bright pixel can glare (%.2f)"
			% float(environment.get("glow_levels/1")))
	# The relations, rather than the numbers: the threshold has to be under the star's own emission or a
	# star cannot glare, and the cap has to be above it or the brightest thing in the frame glares exactly
	# as much as a merely bright one.
	h.check(environment.glow_hdr_threshold < StoichonBodyRenderer.STAR_INTENSITY,
		"with the glow threshold under the star's emission, so a star glares at all")
	h.check(environment.glow_hdr_luminance_cap > StoichonBodyRenderer.STAR_INTENSITY,
		"and the cap above it, so a glare can be brighter than a glimmer")
	h.check(environment.ambient_light_source == Environment.AMBIENT_SOURCE_COLOR,
		"with the ambient set from the catalogue's starlight rather than from the sky's radiance cubemap "
			+ "— a point-source sky cannot be represented in one")

	# And the light is aimed from the star through the observer, with the strength for that distance.
	var scene := StoichonSystemScene.from_content(sol)
	h.check(scene != null, "a scene wraps Sol")
	if scene == null:
		return
	scene.build(root)
	var lit_earth := scene.body_by_id("planet:earth")
	var star_node := scene.body_by_id("star:sol")
	scene.aim_sun_at(lit_earth.node.global_position)

	h.check(scene.star_light != null, "and makes a star light")
	if scene.star_light != null:
		var distance := lit_earth.node.global_position.distance_to(star_node.node.global_position)
		# **Times the frame's radiance gain**, because the light is lifted with every other radiance path so that
		# a lit surface and a splat of the same body stay in step — see `StoichonRadiance`.
		h.check_near(scene.star_light.light.light_intensity_lux,
			StoichonStarLight.illuminance(luminosity, distance) * StoichonRadiance.GAIN,
			"whose strength is the illuminance at the observer, lifted into the frame's currency", 10.0)
		# A DirectionalLight3D shines along its -Z, so its +Z points back at the star.
		var to_star := (star_node.node.global_position - lit_earth.node.global_position).normalized()
		h.check(scene.star_light.light.global_transform.basis.z.dot(to_star) > 0.99,
			"and it shines from the star toward the observer")
		# The disk's size is a fact about that same distance, so it is set from it rather than being a
		# constant. Godot's `light_angular_distance` is an angular DIAMETER in degrees, and the Sun from
		# Earth spans 0.524 to 0.542 degrees over the year — which is the window this has to land in, and
		# is what makes the old 0.533 legible as "this value, at one au".
		var diameter: float = scene.star_light.light.light_angular_distance
		h.check(diameter > 0.52 and diameter < 0.55,
			"and its angular size comes from the star's own radius at that distance (%.4f degrees)"
				% diameter)

	# **Evert's test of the dark end**, 2026-10-15: *"the shadow side of earth, with no moonlight or
	# other source of light but starlight should be barely visible, a little above black."*
	#
	# **The ratio it was written as is gone with the dark-adapted multiplier**, which was a compensation
	# dressed as a constant and was removed on 2026-10-16. What a night side renders at is
	# `StoichonExposurePass`'s answer for that frame, which is as invisible to this suite as the rest of
	# the pass's behaviour. What is still checkable is the light that does it.
	# **Asserted, not merely guarded.** `if scene.star_sky != null:` skipped the check on the very object whose
	# absence is worth knowing about, so a scene that stopped making a star sky reported nothing at all.
	h.check(scene.star_sky != null, "the scene has a star sky to light a shadowed surface")
	if scene.star_sky != null:
		var sky_lux := scene.star_sky.illuminance(6.5)
		h.check(sky_lux > 1.0e-4,
			"the whole naked-eye star field is what lights a shadowed surface (%.2f e-4 lux)"
				% (sky_lux * 1.0e4))

	scene.container.free()


## **The shadow law's two edges.** The review named both and one of them was real: a point at the caster's CENTRE was
## reported fully lit — the guard that keeps `angle_to` off a zero vector returned 1.0 — while the code's own comment
## calls a point inside the caster umbra. The other, the `alpha <= 0` special case, is not a second rule against the
## general law: it is that law's limit, and the two are compared here so a drift in either shows up.
func _test_the_shadow_law(h) -> void:
	var caster := Vector3.ZERO
	var radius := 1.0e8
	var star := Vector3(0.0, 0.0, -1.0e9)
	h.check(StoichonLuminance.shadow_fraction(caster, star, caster, radius, 1.0) == 0.0,
		"a point at the caster's centre is in its umbra, not in full light")

	# A zero-radius star takes the special case; a star of radius 1 at 1e9 radii takes the general one, and the
	# difference is far below any tolerance the picture would notice.
	var worst := 0.0
	for step in 2001:
		var phi := lerpf(0.0, PI, float(step) / 2000.0)
		var point := Vector3(sin(phi), 0.0, cos(phi)) * (radius * 0.5)
		var point_star := StoichonLuminance.shadow_fraction(point, star, caster, radius, 0.0)
		var real_star := StoichonLuminance.shadow_fraction(point, star, caster, radius, 1.0)
		worst = maxf(worst, absf(point_star - real_star))
	h.check(worst < 0.001,
		"the point-star rule is the general law's limit, not a second rule (worst gap %.6f)" % worst)
