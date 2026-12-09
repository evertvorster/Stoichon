extends RefCounted
## **The seam between the scene and the air**: which body's air the frame draws, and what it hands over.
##
## The drawing is `air_shell.gdshader`'s, worn by the body, compiled by `tests/shader_check.sh` and flown. (The
## march this file was written around — `StoichonAtmospherePass`'s — was deleted, first as dead code on
## 2026-11-30 and then whole with the fog on 2026-12-02.) What can be asserted here is the contract either side of
## it, and it has failed before in both directions: a shell given air for the wrong body, and a shell given *no*
## air by a scene that could not find one. Both look exactly like a working shell drawing nothing.

const AIR_SHELL_SHADER := preload("res://addons/stoichon/atmosphere/air_shell.gdshader")


func run(h, _root: Node) -> void:
	print("  air")
	_test_the_nearest_body_with_air_is_named(h)
	_test_a_star_is_never_the_subject(h)
	_test_the_dictionary_carries_everything_the_march_reads(h)
	_test_the_shader_carries_no_second_value(h)
	_test_the_sea_reflects_a_radiance(h)


## A body with no air is empty, so it is never named even when it is nearest.
func _test_the_nearest_body_with_air_is_named(h) -> void:
	var scene := StoichonSystemScene.new()
	var airless := StoichonSceneBody.new()
	airless.name = "Airless"
	airless.position = Vector3(1.0, 0.0, 0.0)
	var with_air := StoichonSceneBody.new()
	with_air.name = "WithAir"
	with_air.position = Vector3(100.0, 0.0, 0.0)
	with_air.radius = 6.371e6
	with_air.sky_top = 1.0e5
	with_air.air = {"rayleigh": Vector3.ONE}
	scene.bodies = [airless, with_air]
	var found := scene.air_for_eye(Vector3.ZERO)
	h.check(not found.is_empty(), "a body with air is found")
	h.check(found.get("body") == with_air, "and it is the one with air, not the nearest body")
	h.check_near(float(found.get("atmosphere_radius")), 6.471e6,
		"the air top is the radius plus `sky_top`", 1.0)
	scene.bodies = [airless]
	h.check(scene.air_for_eye(Vector3.ZERO).is_empty(),
		"and with no air in the system there is nothing to march")


## **A star is a photosphere, not an atmosphere the march can draw.** Marched as air, its own disc is
## extinguished — the one failure here that would be obvious and confusing at the same time.
func _test_a_star_is_never_the_subject(h) -> void:
	var scene := StoichonSystemScene.new()
	var sun := StoichonSceneBody.new()
	sun.name = "Sun"
	sun.position = Vector3.ZERO
	sun.radius = 6.957e8
	sun.sky_top = 1.0e6
	sun.air = {"rayleigh": Vector3.ONE}
	var content := StoichonSystemBody.new()
	content.kind = StoichonSystemBody.Kind.STAR
	sun.content = content
	scene.bodies = [sun]
	h.check(scene.air_for_eye(Vector3(1.0e11, 0.0, 0.0)).is_empty(),
		"a star with air-shaped numbers is still not the subject")


## Everything the shader reads must be present: a missing key reads as a zero, and a zero coefficient is a
## transparent sky that looks like a pass doing nothing.
func _test_the_dictionary_carries_everything_the_march_reads(h) -> void:
	var scene := StoichonSystemScene.new()
	var body := StoichonSceneBody.new()
	body.name = "Earth"
	body.position = Vector3(1.5e11, 0.0, 0.0)
	body.radius = 6.371e6
	body.sky_top = 1.0e5
	body.air = {
		"rayleigh": Vector3(4.8e-6, 1.1e-5, 2.8e-5),
		"rayleigh_scale_height": 8427.0,
		"absorption": Vector3.ZERO,
		"mie": StoichonAtmosphereModel.MIE_COEFFICIENT,
		"mie_scale_height": StoichonAtmosphereModel.MIE_SCALE_HEIGHT,
		"mie_anisotropy": StoichonAtmosphereModel.MIE_ANISOTROPY,
		"sun_intensity": 4.0,
	}
	scene.bodies = [body]
	var found := scene.air_for_eye(Vector3(1.5e11 + 2.1e7, 0.0, 0.0))
	for key in ["rayleigh", "rayleigh_scale_height", "absorption", "mie", "mie_scale_height",
			"mie_anisotropy", "sun_intensity"]:
		h.check((found["air"] as Dictionary).has(key), "the air dictionary carries %s" % key)
	h.check_near(float(found["planet_radius"]), 6.371e6, "the planet radius is the body's", 1.0)


## **The sea's reflection is a radiance in the frame's currency, and not a reflectance.** `D5`: the term was the
## Rayleigh coefficients normalised to **unit length** with a `reflection_gain` of 1.0 standing in for the level, which
## made it a constant — the night side of an ocean reflected the same sky the day side did, because nothing in it
## depended on the star. What is asserted here is the arithmetic the fix rests on: the level comes from the air
## (`sun_intensity`, already lifted by `StoichonRadiance.GAIN`) and the hue from the coefficients. **The day/night term
## itself is the shader's** (`smoothstep(-0.1, 0.1, dot(up, body_sun))`, civil twilight), and it is the flight's.
func _test_the_sea_reflects_a_radiance(h) -> void:
	var air := {
		"rayleigh": Vector3(5.8e-6, 1.35e-5, 3.1e-5),
		"rayleigh_scale_height": 8427.0,
		"mie": StoichonAtmosphereModel.MIE_COEFFICIENT,
		"mie_scale_height": StoichonAtmosphereModel.MIE_SCALE_HEIGHT,
		"mie_anisotropy": StoichonAtmosphereModel.MIE_ANISOTROPY,
		"sun_intensity": 8237.0,
	}
	var reflection := StoichonBodyRenderer.sky_reflection(air)
	h.check(reflection.length() > 2.0,
		"the sea reflects a radiance and not a unit-length colour (%.1f, %.1f, %.1f)"
			% [reflection.x, reflection.y, reflection.z])
	# The brightest channel is the coefficient's own, so the hue is the air's rather than a blue someone picked. The Mie
	# term is white, so the ratios are not exact — the ordering is the claim.
	var coefficient: Vector3 = air["rayleigh"]
	var brightest := 0
	if coefficient.y > coefficient.x and coefficient.y > coefficient.z:
		brightest = 1
	if coefficient.z > coefficient.x and coefficient.z > coefficient.y:
		brightest = 2
	h.check(reflection[brightest] >= maxf(reflection.x, maxf(reflection.y, reflection.z)),
		"and its brightest channel is the coefficient's own, so the sky's colour is derived")
	var brighter := air.duplicate()
	brighter["sun_intensity"] = 2.0 * float(air["sun_intensity"])
	h.check_near(StoichonBodyRenderer.sky_reflection(brighter).x, 2.0 * reflection.x,
		"and it follows the star's light, which is the thing the old constant could not do", 1.0e-3)
	h.check(StoichonBodyRenderer.sky_reflection({}).is_zero_approx(),
		"with no air it is nothing at all, rather than a default blue")


## **The shader carries no second copy of a number the derivation owns.** Every uniform in it has a writer before the
## first draw — `StoichonBodyRenderer.air_shell_material()` builds the material with the optics and the band's radii,
## and `StoichonAir` publishes the eye, the star, the rotation and the gate every frame — so a default that says
## "Earth" is a value nothing corrects and nothing reads. Six of them were typed in there once: 8 500 m of Rayleigh
## scale height, 1 200 m of Mie, the 0.758 anisotropy, and Earth's two radii. This is the check for that class.
##
## **Two exceptions, both forced**: `u_sun_local` needs a unit direction because zero is not one, and `u_to_local`
## needs the identity because a zero matrix normalises to NaN.
func _test_the_shader_carries_no_second_value(h) -> void:
	var offenders := ""
	for line in AIR_SHELL_SHADER.code.split("\n"):
		var text := line.strip_edges()
		if not text.begins_with("uniform ") or not text.contains(" = "):
			continue
		var parts := text.trim_suffix(";").split(" = ")
		var head := parts[0].strip_edges().split(" ", false)
		var name: String = head[head.size() - 1]
		if name == "u_sun_local" or name == "u_to_local":
			continue
		var value := parts[1].strip_edges()
		if value != "0.0" and value != "vec3(0.0)":
			offenders += " %s = %s;" % [name, value]
	h.check(offenders.is_empty(),
		"every uniform in the air shell defaults to a neutral value, so none can disagree with the model"
			+ (" — but:" + offenders if not offenders.is_empty() else ""))
