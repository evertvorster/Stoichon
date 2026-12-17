extends RefCounted
## **The surface field's plan** — the numbers the shader is given, and the only part of the field a run with no
## GPU can assert.
##
## The field itself is GLSL and GLSL only: its CPU twin was retired on 2026-10-19 (Evert: *"the CPU version of
## the shader is only to design the shader, and then it gets retired"*), so there is nothing headless to compare
## the shape against — `tests/shader_check.sh` proves it compiles, a throwaway probe under `xvfb-run` measures it
## when a question needs a number, and the picture is the flight. **What is left here is the contract**: the plan
## is deterministic per body, differs between bodies, and is in ranges the shader can use.


func run(h, _root: Node) -> void:
	print("  surface field")
	_test_plan(h)


func _test_plan(h) -> void:
	var earth := StoichonSurfaceField.plan("planet:earth", 6.371e6)
	var again := StoichonSurfaceField.plan("planet:earth", 6.371e6)
	h.check(earth.seed == again.seed and earth.plate_phase == again.plate_phase,
		"a body's plan is the same twice (%d)" % earth.seed)

	# **The address, not a counter**: two bodies in one system must not be one continent repeated.
	var luna := StoichonSurfaceField.plan("moon:luna", 1.7374e6)
	h.check(earth.seed != luna.seed, "and another body gets another seed")
	h.check(absf(earth.plate_phase - luna.plate_phase) > 1.0e-6,
		"with its plate lattice turned elsewhere (%.3f against %.3f)" % [earth.plate_phase, luna.plate_phase])

	# **Metres per FIELD UNIT**, derived rather than authored — and re-derived on 2026-11-02 when the field became two
	# crust populations. It used to be 0.14 % of the radius because the field's unit was a half-range about a mean; with
	# the whole range now spanned by real crust levels, one unit of field covers the same 8.9 km of land that it used to
	# cover in 1.55. What matters is not the constant but the product: the land's measured span times this.
	h.check_near(earth.amplitude, 6.371e6 * StoichonSurfaceField.RELIEF_FRACTION,
		"Earth's scale is %.0f m per field unit, %.2f %% of its radius"
			% [earth.amplitude, StoichonSurfaceField.RELIEF_FRACTION * 100.0], 1.0)
	h.check(earth.amplitude > 5000.0 and earth.amplitude < 8000.0,
		"which puts nine kilometres of land inside the field's own span")

	# Everything the shader reads has to be a number rather than a zero: a frequency of 0 would make a
	# mechanism constant, and a belt width of 0 a field with no boundaries.
	for value in [earth.continent_frequency, earth.ridge_frequency, earth.warp_frequency,
			earth.region_frequency, earth.belt_width, earth.gain, earth.lacunarity]:
		h.check(value > 0.0, "no mechanism is switched off by a zero (%.3f)" % value)
	for octaves in [earth.continent_octaves, earth.ridge_octaves, earth.warp_octaves,
			earth.region_octaves]:
		h.check(octaves >= 1, "and every octave count is at least one (%d)" % octaves)

	# **The region is slower than a plate, and that is the whole point of it**: a plate is about 1/14 of the
	# sphere, so a frequency at or above the continental one would be texture rather than regions.
	h.check(earth.region_frequency < earth.continent_frequency,
		"the region is slower than the within-plate structure (%.2f against %.2f)" % [
			earth.region_frequency, earth.continent_frequency
		])
	# **A share of 0 would make the term a constant and a share of 1 a level that can invert sign**, and either
	# is the mechanism removed by a wrong number rather than by a decision.
	h.check(earth.region_share > 0.0 and earth.region_share < 1.0,
		"the region scales the level by up to %.2fx" % (1.0 + earth.region_share))
	# **The mottling is thinned over low ground, never removed and never amplified**: 0 would make a plain a
	# painted surface with no grain at all, 1 would make the attenuation a no-op.
	h.check(earth.mottle_plain_gain > 0.0 and earth.mottle_plain_gain < 1.0,
		"a sagging plate keeps %.0f %% of the texture" % (earth.mottle_plain_gain * 100.0))
	h.check(earth.gain < 1.0 and earth.lacunarity > 1.0,
		"the spectrum falls off: gain %.2f, lacunarity %.2f" % [earth.gain, earth.lacunarity])
	# The normalisers are the FBM's own, so a sum of octaves comes back on ±1 rather than growing with the
	# octave count — which is what stops a five-octave mechanism outweighing a three-octave one.
	h.check(earth.continent_bounding < 1.0 and earth.continent_bounding > 0.1,
		"and the continental normaliser is %s" % earth.continent_bounding)
	h.check(earth.continent_bounding < earth.warp_bounding,
		"smaller for five octaves (%.4f) than for three (%.4f)" % [
			earth.continent_bounding, earth.warp_bounding
		])

	# ===== THE AIR'S NUMBERS ==================================================================
	#
	# **Three of the four floats free in the push-constant block are spent here** (`Surface — atmosphere
	# effects`): wear, the crater density and the floor the air puts on the smallest crater. An airless body is
	# the default: zero of each, and a field with no craters.
	var airless := StoichonSurfaceField.plan("moon:luna", 1.7374e6)
	h.check(airless.wear == 0.0 and airless.crater_density == 0.0 and airless.crater_floor == 0.0,
		"a body with no air given to the plan carries no wear, no craters and no floor")
	# **The driver is in metres and the plan in radians of arc** — half a crater's diameter over the body's
	# radius, so the shader can compare it with a crater's own angular radius.
	var earth_air := StoichonSurfaceField.plan("planet:earth", 6.371e6, 1.0, 0.632, 77.0, 1.0)
	h.check_near(earth_air.wear, 1.0, "the plan carries the wear it is given", 0.0)
	h.check_near(earth_air.crater_density, 0.632, "and the crater density", 0.0)
	h.check_near(earth_air.crater_floor, 0.5 * 77.0 / 6.371e6,
		"and the smallest crater as an angle (77 m of diameter on Earth = %s rad of radius)"
			% str(earth_air.crater_floor), 1.0e-12)
	h.check_near(earth_air.channel, 1.0, "and the liquid verdict, which gates the channels", 0.0)
	h.check(airless.channel == 0.0, "with no liquid, no channel")
	# **The block is handed to the driver whole**, and it is 128 bytes — the most Vulkan guarantees, and full.
	var packed := StoichonSurfaceField.push_constants(earth_air, 0, 0)
	h.check(packed.size() == StoichonSurfaceField.PUSH_CONSTANT_BYTES,
		"the push-constant block is %d bytes, written at exactly its own size" % packed.size())
	h.check(StoichonSurfaceField.PUSH_CONSTANT_BYTES == 128,
		"which is 128 — the plan plus four, exactly the Vulkan floor, with nothing left")
	h.check_near(packed.decode_float(112), 1.0, "with the wear at the block's first free offset", 0.0)
	h.check_near(packed.decode_float(124), 1.0, "and the channel gate at the last four bytes", 0.0)

	# ===== THE TWO KERNELS ARE ONE FIELD ======================================================
	#
	# **The compute sources are assembled by the field, and the two kernels must read the same plan block.** Nothing
	# headless can compile a shader, so what is asserted here is the ASSEMBLY: the shared block is placed before either
	# kernel, both kernels use it, and each carries its own bindings and nothing of the other's. The behaviour — that a
	# heights dispatch agrees with a baked texel — is `tests/test_surface_gpu.gd`'s, where a device exists.
	var bake_source := StoichonSurfaceField.source()
	var heights_source := StoichonSurfaceField.source_for_heights()
	h.check(
		bake_source.begins_with("#version 450")
			and heights_source.begins_with("#version 450"),
		"both compute sources start with `#version`, because a source string is not preprocessed")
	# **The block before the kernel, or `SurfacePlan` does not exist where it is assembled.** The order is the
	# assembler's, and a reorder would fail to compile rather than silently — but only in the run that compiles it,
	# which is the GPU one.
	for pair in [["the bake", bake_source], ["the heights", heights_source]]:
		var source: String = pair[1]
		h.check(
			source.find("layout(push_constant") >= 0
				and source.find("layout(push_constant") < source.find("layout(local_size"),
			"%s source places the plan's block before its kernel" % pair[0])
		h.check(source.contains("surface_plan_params()"),
			"and the kernel reads the plan through the shared assembly, not a copy of it")
	# **The heights kernel is band-limited by the vertex's own footprint**, carried in the `w` of its direction
	# vec4 — the shortest edge at that vertex. Full detail put the geometry on a knife edge and made the ground
	# jump on every rebuild (2026-12-16).
	h.check(heights_source.contains("surface_height(unit, surface_plan_params(), input_dirs.dirs[index].w)"),
		"the heights kernel evaluates the field at the vertex's own footprint (the w of its direction)")
	h.check(heights_source.contains("vec4 dirs[]"),
		"with the fourth slot of the direction vec4 carrying it")
	h.check(not heights_source.contains("imageStore"),
		"and it writes a buffer, not an image — no raster anywhere in the geometry's path")
	# **The launch shapes, by name** — an `xy` image launch against an `x`-only buffer launch. Writing this as "the
	# bake does not mention `.x`" was wrong: `gl_GlobalInvocationID.xy` contains that substring.
	h.check(bake_source.contains("imageStore") and bake_source.contains("local_size_x = 8"),
		"while the bake keeps its storage image and its 8x8 image launch")
	h.check(heights_source.contains("local_size_x = 64, local_size_y = 1"),
		"and the heights kernel is a flat 64-wide launch over a buffer, one dimension")

	# ===== THE CRATERS ========================================================================
	#
	# **Amplitude proportional to the crater's own diameter** is the property that makes the field zoomable
	# (the abandoned craters branch's note), and the level sequence must be built downward from the largest
	# scale. What can be proved headless is that the source carries both, and that the depth constant agrees
	# with the two GDScript numbers it is computed from.
	var field_source := FileAccess.get_file_as_string(StoichonSurfaceField.FIELD_PATH)
	var depth := 2.0 * StoichonSurfaceField.CRATER_DEPTH_RATIO / StoichonSurfaceField.RELIEF_FRACTION
	h.check(field_source.contains("const float CRATER_DEPTH_PER_RADIAN = %s;" % str(depth)),
		"the shader's crater depth per radian is 2·CRATER_DEPTH_RATIO/RELIEF_FRACTION (%.1f)" % depth)
	h.check(field_source.contains(
		"+ surface_craters(unit, plan.seed, plan.wear, plan.crater_density, plan.crater_floor, footprint)"),
		"the craters are part of the field, asked at the pixel's own footprint")
	h.check(field_source.contains("if (CRATER_RADIUS_MAX / cells < max(floor_radius_eff, footprint))"),
		"with the level sequence built downward from the largest scale and cut at the floor and the pixel")
	h.check(field_source.contains("float floor_radius_eff = max(floor_radius, CRATER_FLOOR_SHARE * wear)"),
		"and the floor is the larger of the air's own and the wear's linear share of the largest crater")
	# **The crater's fade reaches zero exactly where the level break cuts** (the flight's ring of craters
	# vanishing at full strength around the sub-eye point, as the footprint crossed a level's largest radius).
	h.check(field_source.contains("float fade = 1.0 - smoothstep(radius * 0.5, radius, footprint);"),
		"a crater fades by the field's own octave law — gone at footprint = its own radius")
	h.check(field_source.contains("const int CRATER_MAX_LEVELS = 17;"),
		"and the lattice stops at level 16, where float32 still resolves the cell (~0.008) rather than quantising it")
	h.check(field_source.contains("if (CRATER_RADIUS_MAX / cells < max(floor_radius_eff, footprint)) {"),
		"and the level break cuts at the footprint, not at twice it, so it cuts nothing still drawn")

	# ===== CHANNELS ===========================================================================
	#
	# **A canyon network gated on the liquid verdict**: the zero contour of a slow noise, carved into the upland,
	# band-limited by its own width. No liquid, no channel — the plan's gate comes from the body's own phase test.
	h.check(field_source.contains("- surface_channels(q, plan.seed, plan.channel, footprint, geology)"),
		"the channels are subtracted from the field, gated on the liquid verdict")
	h.check(field_source.contains("float band = 1.0 - smoothstep(0.0, width, abs(n));"),
		"the network is the zero contour of a noise — a maze of canyons, not a drainage tree")
	h.check(field_source.contains("float upland = smoothstep(0.0, 0.4, relief);"),
		"carved only where the ground stands (the geology so far), not in the ocean basins")
	h.check(field_source.contains("float pixel_noise = footprint * CHANNEL_FREQUENCY * CHANNEL_GRADIENT;"),
		"and band-limited by its own width against the pixel")
	h.check(field_source.contains("if (strength <= 0.0) {"),
		"with an early out on an airless, liquid-free body")
	# **No field the struct carries is left unset in either assembly**: a missing assignment is a field that
	# silently reads a zero in one of the two paths.
	for field_name in ["wear", "crater_density", "crater_floor", "channel"]:
		h.check(
			bake_source.contains("plan.%s = params.%s;" % [field_name, field_name])
				and FileAccess.get_file_as_string(StoichonSurfaceField.PARAMS_PATH).contains(
					"plan.%s = params.%s;" % [field_name, field_name])
				and FileAccess.get_file_as_string("res://addons/stoichon/system/model/surface_plan.gdshaderinc").contains(
					"plan.%s = field_%s;" % [field_name, field_name]),
			"`%s` is assembled in the bake, the heights and the draw alike" % field_name)

	# ===== WEATHERING THE WHOLE RELIEF ========================================================
	#
	# **`exp(−wear·(cycles/W)²)` on the region, the interior variation and the mountain crests** — not on the
	# warp (it moves detail, it is not relief) and not on the plate levels (a continent is not eroded away).
	# Fine detail goes first, so the damping is a function of each octave's own wavenumber.
	h.check(field_source.contains("float damping = plan.wear / (WEAR_DAMPING_CYCLES * WEAR_DAMPING_CYCLES)"),
		"the field turns the wear into one damping coefficient, wear/W²")
	h.check(field_source.contains("float damp = damping > 0.0 ? exp(-damping * frequency * frequency) : 1.0;"),
		"the ridge sum damps each octave by exp(−damping·cycles²)")
	h.check(field_source.contains("sum += amplitude * ridge * ridge * fade * damp;"),
		"and the wear lowers the mountains — the damped term is NOT renormalised by the weight")
	var noise_source := FileAccess.get_file_as_string(
		"res://addons/stoichon/system/model/noise.gdshaderinc"
	)
	h.check(noise_source.contains("float damp = damping > 0.0 ? exp(-damping * cycles * cycles) : 1.0;"),
		"the fbm's banded sum takes the same law on its own octave wavenumber")
	h.check(field_source.count("plan.warp_bounding, footprint, 0.0)") == 3,
		"while the warp is not damped — a warp moves detail, it is not relief")
	h.check(field_source.contains("plan.region_bounding, footprint, damping")
			and field_source.contains("plan.continent_bounding, footprint, damping"),
		"and the region and the interior variation are damped")
	h.check(field_source.contains("damping * plan.ridge_frequency * plan.ridge_frequency"),
		"with the ridge sum's damping scaled by its own base frequency")

	# ===== THE TRANSLATION'S ARITHMETIC =========================================================
	#
	# **What a vertex does when the geometry carries the terrain**, tested without a rendering device: the field's
	# heights are the dispatch's, but the offset applied to a point is plain arithmetic and it is where a wrong datum
	# or a wrong axis would show. Two requirements, and both have flown as faults before: the move is RADIAL, and it
	# measures from the sea level, so a point at the datum does not move.
	var points := PackedVector3Array()
	var directions := PackedVector3Array()
	for index in 5:
		# Index 4 is the antipode of index 3, at the same height: a raised point and the point exactly opposite it are
		# the pair that pins "a radial offset moves them apart", which a sign taken from the wrong place would not.
		var unit := Vector3(0.0, 1.0, 0.0) if index == 0 else Vector3(
			1.0, 0.0, 0.0
		).rotated(Vector3.UP, TAU * float(index) / 3.0).normalized()
		if index == 4:
			unit = -directions[3]
		directions.append(unit)
		points.append(unit * 6.371e6)
	# **One scale, and the datum.** The field now carries the land/ocean asymmetry itself (two crust populations), so
	# the translation is one number per field unit either side of the sea — which is the whole point of the redesign.
	var sea := 0.0
	var amplitude := 8919.0
	var heights := PackedFloat32Array([sea, sea, -1.0, 1.0, 1.0])
	var before := points.duplicate()
	StoichonScenePatches.offset_vertices(points, directions, heights, sea, amplitude)
	# **A centimetre, not a micron**: the heights are a `PackedFloat32Array` — the kernel writes floats — so 0.825
	# arrives as 0.82499998 and an 8.9 km amplitude turns that into 1e-4 m. The law is exact; the input is float32.
	h.check_near(points[0].length(), 6.371e6,
		"a vertex whose height IS the sea level does not move at all — the coast is exact by construction", 0.01)
	h.check(points[0].is_equal_approx(before[0]),
		"which is the datum doing its job, not an accident of the numbers")
	h.check_near(points[1].distance_to(before[1]), 0.0,
		"and neither does a second one at the same height", 0.01)
	# **Radial**: the offset is along the direction and nothing else, so a point's angle is unchanged and its radius
	# alone moves. A lateral component would shear the mesh and move a shared point's neighbours with it.
	h.check_near(points[2].normalized().dot(directions[2]), 1.0,
		"a raised point stays on its own radial line", 1.0e-9)
	# **Both directions, one scale**, because a planet's asymmetry is the FIELD's job now and not the translation's.
	h.check_near(points[2].length(), 6.371e6 - amplitude,
		"the field's floor sinks one amplitude below the datum (%.0f m)" % amplitude, 0.01)
	h.check_near(points[3].length(), 6.371e6 + amplitude,
		"and its ceiling stands one amplitude above it (%.0f m)" % amplitude, 0.01)
	h.check(points[3].length() > 6.371e6 and points[2].length() < 6.371e6,
		"so the surface spans both sides of the datum on the same scale: up through the decks, down into the basins")
	# **Two points exactly opposite each other, raised alike, move apart.** Displacements, not lengths: the pair shares
	# a radius, so only the direction distinguishes them — and an offset measured from a world axis rather than from the
	# point's own direction would have moved both the same way.
	var raised := points[3] - before[3]
	var antipodal := points[4] - before[4]
	h.check_near(raised.normalized().dot(antipodal.normalized()), -1.0,
		"an antipodal pair raised alike moves in opposite directions", 1.0e-6)
	h.check_near(raised.length(), antipodal.length(),
		"by the same distance, because one amplitude serves both sides (%.1f m against %.1f m)"
			% [raised.length(), antipodal.length()], 0.01)

	# **And on a BARREN body the clamp does nothing, which is the case this surface is for.** `sea_level_percentile`
	# returns the LIQUID fraction of a body's coverage, so a world with no liquid gets 0 and its datum resolves to
	# `value_at(0)` — the field's own floor. Every point is then at or above the datum, so the surface keeps all of its
	# relief and the lowest ground touches the sphere. A clamp that "flattened the low ground" on an airless world would
	# be the sea mechanism leaking into a surface that has none.
	var barren := before.duplicate()
	var floor := -1.0
	var field_heights := PackedFloat32Array([floor, floor, -0.5, 0.5, 0.5])
	StoichonScenePatches.offset_vertices(barren, directions, field_heights, floor, amplitude)
	h.check_near(barren[0].length(), 6.371e6,
		"on a barren body the lowest ground sits ON the datum, unclamped", 0.01)
	h.check_near(barren[2].length(), 6.371e6 + 0.5 * amplitude,
		"and every point keeps its own relief above it (%.0f m)" % (0.5 * amplitude), 0.01)
	h.check(barren[2].length() > before[2].length() and barren[3].length() > before[3].length(),
		"which is the whole point: no ground is flattened away on a world with no sea")
