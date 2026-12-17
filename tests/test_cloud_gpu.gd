extends RefCounted
## **The GPU bake against the CPU bake.** Not a look: a byte comparison, with a declared tolerance.
##
## The GLSL in `cloud_field.gdshaderinc` is a transcription of `StoichonCloudField.intensity_at()`, and a
## transcription is a second copy — the one thing this project keeps punishing. So the claim "the two
## paths bake the same field" is asserted rather than believed, at the only place it can be: on the same
## map, texel by texel.
##
## ## Why the tolerance is one level and not zero
##
## The CPU runs the field in `double` (this build is `precision=double`) and the GPU in `float`. A
## value that sits a hair from a `1/255` boundary lands on the other side of it, so a texel flips by one
## level. **What must not happen is a texel flipping by more**: a wrong hash, a wrong gradient table, a
## mis-ported mask or a drifted constant moves the field, not the rounding. The measured counts are
## printed beside the bound, so a drift from ~1% to ~40% is visible even while the bound holds.
##
## ## This suite needs a real rendering device, and that is the point
##
## `create_local_rendering_device()` returns `null` in headless mode, so in the ordinary suite run this
## suite checks the *reported absence* and stops. Run it where the comparison is real:
##
##     tests/gpu_check.sh          (xvfb-run, the project's own test runner, this suite only)
##
## That is the same split as `tests/shader_check.sh`: headless Godot neither compiles shaders nor draws,
## and a green headless run says nothing about either.

const SIZE := 64
const HEIGHT := 32

## The device both bakes share — the RID rule this suite pins is the class's now, not the cloud bake's.
const Compute := preload("res://addons/stoichon/system/model/compute_device.gd")
## How far a texel may differ from the CPU's. See the class comment: one level is float32 against double.
const TOLERANCE := 1
## And how much of the map may differ. Measured 0.4-1.9% when this was written; a real divergence is not
## subtle, so the bound is loose in levels and tight in intent.
const MAX_DIFFERING_PERCENT := 5.0


func run(h, _root: Node) -> void:
	print("  cloud field on the GPU")
	_test_the_rid_count_only_counts_real_rids(h)
	var gpu := StoichonCloudGpu.new()
	if not gpu.open():
		# Headless, or an OpenGL run. The absence must be *reported*, not silent: a bake that quietly
		# falls back is a bake whose GPU path is never exercised.
		h.check(not gpu.error().is_empty(),
			"without a local rendering device the reason is reported: " + gpu.error())
		print("    (skipped the comparison: no rendering device — run tests/gpu_check.sh)")
		return

	_test_a_failed_compile_leaves_nothing(h)
	_test_a_featureless_body_is_exact(h, gpu)
	_test_a_baked_field_agrees(h, gpu)
	_test_a_window_agrees(h, gpu)
	_test_the_flow_agrees(h, gpu)
	_test_the_fbm_normaliser(h)
	gpu.close()
	_test_the_cache_bakes_on_the_gpu(h)


## **The RID count is an instrument, so it must not be able to describe something that is not there.** A site
## that incremented the count *before* asking whether the RID existed left a phantom behind on a failed create,
## and `close()` then reported a leak that was an arithmetic error — after which the zero-between-bakes
## assertion meant nothing. [code]take[/code] asks first and [code]release[/code] does both halves, and this is
## the rule they keep. No device needed, which is why it runs before the open() attempt.
func _test_the_rid_count_only_counts_real_rids(h) -> void:
	var compute := Compute.new("the count test")
	h.check(not compute.take(RID()), "an invalid RID is not taken")
	h.check(compute.live_rids() == 0, "so the count does not move for something the device never made")
	compute.release(RID())
	h.check(compute.live_rids() == 0, "and giving back nothing changes nothing")
	compute.close()
	h.check(compute.live_rids() == 0, "with nothing to report at teardown")


## **A compile that fails takes the device's whole life with it.** `StoichonSurfaceGpu._open_heights` used to
## raise its count only after both checks passed, so a shader whose `compute_pipeline_create` failed was
## uncounted, freed by `close()`, and decremented — and the "zero live" instrument printed a leak of **-1**: a
## leak that could not exist, which is worse than no instrument at all.
##
## A pipeline create cannot be made to fail on a working device, but the state a failure leaves can: this
## compiles a real kernel, breaks the next one, and asks what the device still holds.
func _test_a_failed_compile_leaves_nothing(h) -> void:
	var compute := Compute.new("the compile test")
	if not compute.open():
		h.check(false, "a device opens for the failed-compile test (%s)" % compute.error())
		return
	h.check(compute.compile(
		"#version 450\nlayout(local_size_x = 1, local_size_y = 1, local_size_z = 1) in;\nvoid main() {}\n",
		"a good kernel").is_valid(), "a real kernel compiles")
	h.check(compute.live_rids() == 2,
		"and its shader and its pipeline are both counted (%d live)" % compute.live_rids())
	var broken := compute.compile("#version 450\nthis is not GLSL\n", "a broken kernel")
	h.check(not broken.is_valid(), "a kernel that will not compile answers no pipeline")
	# **Only the first line**, because the rest is glslang's own log and it is full of `ERROR:` lines — which
	# `gpu_check.sh` refuses anywhere in the run, and it is right to: its job is to tell a failed run from a
	# passing one, and a check message is not the place to argue with it.
	h.check(not compute.error().is_empty(),
		"and says why: %s" % compute.error().get_slice("\n", 0))
	h.check(compute.live_rids() == 0,
		"and the device takes the good kernel with it rather than leaving it counted (%d live)"
			% compute.live_rids())
	h.check(not compute.open(),
		"and it does not reopen, so a scene never retries a compile that cannot start working")
	compute.close()
	h.check(compute.live_rids() == 0, "with nothing to report at teardown")


## **A uniform field has no arithmetic in it**, so there is nothing to round: both paths must agree to the
## byte. It is the cheapest way to tell "the paths agree" from "the tolerance covers a difference".
func _test_a_featureless_body_is_exact(h, gpu: StoichonCloudGpu) -> void:
	var morphology := _morphology(StoichonCloudModel.Banding.FEATURELESS, 0.104)
	var cpu := StoichonCloudField.bake(4242, morphology, SIZE, HEIGHT)
	var gpu_image := gpu.bake(4242, morphology, SIZE, HEIGHT)
	h.check(gpu_image != null, "a featureless body bakes on the GPU (%s)" % gpu.error())
	if gpu_image == null:
		return
	h.check(cpu.get_data() == gpu_image.get_data(),
		"and to the same bytes, because a uniform field is arithmetic-free")
	h.check(gpu_image.get_data()[0] == 255, "which is full coverage, not a zero-filled image")


## The field proper: noise, bands, meander, the vortex stack and the soft ceiling, all of it.
func _test_a_baked_field_agrees(h, gpu: StoichonCloudGpu) -> void:
	for banding in [StoichonCloudModel.Banding.SHREDDED, StoichonCloudModel.Banding.BANDED]:
		# Three ratios: a derived wavenumber, a different one, and none at all — which is the branch where
		# the bands stop meandering.
		for ratio in [0.104, 0.045, 0.0]:
			var morphology := _morphology(banding, ratio)
			var cpu := StoichonCloudField.bake(12345, morphology, SIZE, HEIGHT).get_data()
			var gpu_image := gpu.bake(12345, morphology, SIZE, HEIGHT)
			h.check(gpu_image != null, "banding %d ratio %f bakes (%s)" % [banding, ratio, gpu.error()])
			if gpu_image == null:
				continue
			var gpu_bytes := gpu_image.get_data()
			var worst := 0
			var differing := 0
			var total := 0
			for index in cpu.size():
				total += int(cpu[index])
				var delta := absi(int(gpu_bytes[index]) - int(cpu[index]))
				worst = maxi(worst, delta)
				if delta != 0:
					differing += 1
			var percent := 100.0 * float(differing) / float(cpu.size())
			print("      banding %d ratio %f: %d of %d texels differ (%.2f%%), worst %d level(s)" % [
				banding, ratio, differing, cpu.size(), percent, worst
			])
			h.check(worst <= TOLERANCE,
				"banding %d ratio %f: no texel is more than %d level(s) out (worst %d)" % [
					banding, ratio, TOLERANCE, worst
				])
			h.check(percent <= MAX_DIFFERING_PERCENT,
				"banding %d ratio %f: and %.2f%% of them differ at all, against a %.1f%% bound" % [
					banding, ratio, percent, MAX_DIFFERING_PERCENT
				])
			# The field itself must still be the field: a map that agreed on the mean but lost its
			# structure would pass the two checks above.
			h.check(total > 0, "banding %d ratio %f: and the map is not empty" % [banding, ratio])


## **A window is a second copy of the `(u, v)` mapping**, and the two copies live in different languages —
## the kernel's own line for it, and `bake()`'s `uv_origin`/`uv_size`. A window baked by the GPU is
## therefore compared against the CPU's window, not against the CPU's whole map.
func _test_a_window_agrees(h, gpu: StoichonCloudGpu) -> void:
	var morphology := _morphology(StoichonCloudModel.Banding.SHREDDED, 0.104)
	var origin := Vector2(0.25, 0.5)
	var size := Vector2(0.125, 0.25)
	var cpu := StoichonCloudField.bake(999, morphology, 16, 16, null, origin, size).get_data()
	var gpu_image := gpu.bake(999, morphology, 16, 16, origin, size)
	h.check(gpu_image != null, "a window bakes on the GPU (%s)" % gpu.error())
	if gpu_image == null:
		return
	var worst := 0
	for index in cpu.size():
		worst = maxi(worst, absi(int(gpu_image.get_data()[index]) - int(cpu[index])))
	h.check(worst <= TOLERANCE, "and lands on the same window (worst %d level(s))" % worst)


## **The FLOW map against the CPU's advection** — the half of the field that is baked and *sampled*, so it is the half
## where a transcription could drift unnoticed.
##
## `bake_flow()` writes the carried direction at each texel; `StoichonCloudField.advect()` computes the same thing in
## GDScript, exactly. What is asserted is the **angle** between them, because a direction's error is an angle and
## nothing else — and the tolerance is the half-float one, since the map is `rgba16f` (10 bits of mantissa, ~0.06°).
##
## **The second check matters as much as the first**: a map that returned its input direction would pass nothing here —
## but only if the stack were empty, and the stack is not. So the twist is measured too, and a flow map that had
## somehow baked the *identity* would fail on it rather than sail through the comparison.
func _test_the_flow_agrees(h, gpu: StoichonCloudGpu) -> void:
	var morphology := _morphology(StoichonCloudModel.Banding.SHREDDED, 0.104)
	var width := 64
	var height := 32
	var image := gpu.bake_flow(999, morphology, width, height)
	h.check(image != null, "the flow bakes on the GPU (%s)" % gpu.error())
	if image == null:
		return
	var planned := StoichonCloudField.plan(999, morphology)
	var worst := 0.0
	var twist := 0.0
	var turned := 0
	for row in height:
		var v := (float(row) + 0.5) / float(height)
		var latitude := PI * 0.5 - v * PI
		for column in width:
			var u := (float(column) + 0.5) / float(width)
			var longitude := (u - 0.5) * TAU
			var direction := Vector3(
				cos(latitude) * cos(longitude), sin(latitude), cos(latitude) * sin(longitude)
			)
			var exact := StoichonCloudField.advect(direction, planned.stack)
			var pixel := image.get_pixel(column, row)
			var carried := Vector3(pixel.r, pixel.g, pixel.b)
			worst = maxf(worst, rad_to_deg(exact.angle_to(carried.normalized())))
			# **The MAP's twist, not the CPU stack's.** The old check measured `direction.angle_to(exact)` — the CPU's
			# own advection — so it said the stack turns something and never looked at the bake: an identity bake passed
			# it, and only the angle comparison above caught that. `carried` is the map's answer.
			var degrees := rad_to_deg(direction.angle_to(carried.normalized()))
			twist = maxf(twist, degrees)
			# **The map's own resolution, not a chosen floor.** `rgba16f` carries a component of magnitude about one
			# to `2^-11`, so a direction is resolved to about `0.04 deg` and anything under that is the format, not the
			# stack. Counting the texels above it asks the direct question — did the stack move the field here — where
			# "the largest twist is over 0.1 deg" was passed by one weak vortex anywhere in the map.
			if degrees > 0.04:
				turned += 1
	# **`0.05 deg`, derived rather than chosen.** The map is `rgba16f`: a component of magnitude about one is held
	# to `2^-11`, which is `0.049 deg` of a unit vector, and the angle between two such directions can see twice
	# that from two components in quadrature per vector — `0.04 deg` each side, which is what the count above uses.
	# The measured worst is `0.021 deg` (`runs 2026-12-08`), so this is twice the observed error and a fifth of the
	# old bound of `0.25`, which was four times the precision the doc named.
	h.check(worst < 0.05,
		"and its direction matches the CPU advection (worst %.3f deg over %d texels)" % [
			worst, width * height
		])
	# **The measured twist is well under a degree**, and that is the field being described rather than a defect: the
	# stack's job is to *deform* the sampling domain, and a fraction of a degree is a large fraction of an eddy's
	# 3.6° feature. So the check counts the texels the stack actually turned, by more than the map can resolve — a
	# hard threshold on the maximum would be a claim about the look that this test has no business making, and would
	# be satisfied by one weak vortex anywhere in the map.
	# **One texel in a hundred**, against 39 of 2048 (1.9 %) measured: the stack turns a small, localised part of the
	# map, so a bound at the measured fraction would fail on any legitimate edit to the stack. A hundredth still
	# rejects an emptied stack, and rejects one weak vortex, which `twist > 0.1` could not.
	h.check(turned >= (width * height) / 100,
		"and the stack turns %d of %d texels by more than the map resolves (max %.2f deg), so an identity bake could not pass" % [
			turned, width * height, twist
		])


## `fractal_bounding()` is FastNoiseLite's `CalculateFractalBounding()`: `1 / (1 + g + g² + …)`. It is
## derived here rather than typed into the shader, so it is worth knowing that it *is* the generator's
## normaliser: at gain 0 and 1 the sum is 1 and `octaves`, and the octave's own noise is bounded by 1.
func _test_the_fbm_normaliser(h) -> void:
	h.check_near(StoichonCloudField.fractal_bounding(1, 0.5), 1.0,
		"one octave is not normalised at all", 1.0e-12)
	h.check_near(StoichonCloudField.fractal_bounding(4, 1.0), 0.25,
		"four octaves at unit gain divide by four", 1.0e-12)
	h.check_near(StoichonCloudField.fractal_bounding(4, 0.8), 1.0 / 2.952,
		"and at the field's own gain by the sum of the geometric series", 1.0e-12)


func _morphology(banding: int, ratio: float) -> StoichonCloudModel.Morphology:
	var morphology := StoichonCloudModel.Morphology.new()
	morphology.banding = banding
	morphology.cells = 6.0
	morphology.ratio = ratio
	morphology.eddy_angular_scale = 0.021
	return morphology


## **The cache actually uses it**, driven through its own entry point rather than through the GPU helper:
## a substitution that is wired in but unreachable reads exactly like one that works, which is the shape of
## every "the path is dead" bug this project has had.
func _test_the_cache_bakes_on_the_gpu(h) -> void:
	var maps := StoichonCloudMaps.new()
	# **The GPU is what a cache bakes on by default**, because 47 ms against 26.8 s at 8192x4096 is the
	# difference between a refinement that arrives while it is wanted and one that lands below the altitude it
	# was baked for. Headless runs fall back to the CPU by construction — `create_local_rendering_device()` is
	# null there — and this suite is what keeps the GPU path from rotting while a headless run never takes it.
	h.check(maps.gpu_allowed and maps.gpu_available(),
		"a cache bakes on the GPU by default, and this is the run that proves the path works")
	maps.gpu_allowed = false
	h.check(not maps.gpu_available(), "and keeps to the CPU when told to, which is how the two are compared")
	maps.gpu_allowed = true
	maps.map("planet:earth", 0, 6.371e6, 0.6, 20000.0e3,
		_morphology(StoichonCloudModel.Banding.SHREDDED, 0.104))
	h.check(maps.bakes() >= 1, "the cache baked a floor (%d bakes)" % maps.bakes())
	h.check(maps.gpu_bakes() >= 1,
		"and it came off the GPU (%d of %d)" % [maps.gpu_bakes(), maps.bakes()])
	# The map has to be usable, not merely produced: a blank image would satisfy the counts above.
	var threshold := maps.threshold_of("planet:earth", 0)
	h.check(threshold > 0.0 and threshold < 1.0,
		"with a threshold the statistics could measure from it (%.3f)" % threshold)
	maps.close()
	# **And nothing leaked**, which is what the counter is for: the allocator exhaustion that cost two flights
	# in this project was allocations that were never given back, and it was found in a pass that was reading
	# someone else's error rather than in the one that was leaking.
	h.check(_gpu_live_rids(maps) == 0, "and every RID the bake created came back (%d live)" % _gpu_live_rids(maps))


# The cache's device is private, so the check reads the count through the cache's own GPU handle.
func _gpu_live_rids(maps: StoichonCloudMaps) -> int:
	return maps.gpu_live_rids()
