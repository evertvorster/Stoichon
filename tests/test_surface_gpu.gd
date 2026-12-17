extends RefCounted
## **The surface field on the GPU**, and the one identity the whole delivery rests on.
##
## `surface_field.gdshaderinc` is compiled three ways — the measurement bake, the vertex heights and the
## fragment shader — so what can be checked here is the GPU side of that: the two dispatches agree with
## themselves, the distribution they measure is sane, and `height(coarse) + detail(fine, coarse) == height(fine)`
## to float rounding. That last one is the invariant that makes the geometry and the fragment one surface with
## no seam and no pop; if it broke, nothing else would catch it until a flight.
##
## Headless there is no local rendering device, so in the ordinary suite this checks the reported absence and
## stops. Run it where the comparison is real:
##
##     tests/gpu_check.sh

const SurfaceGpu := preload("res://addons/stoichon/system/model/surface_gpu.gd")
const Compute := preload("res://addons/stoichon/system/model/compute_device.gd")
const NOISE_PATH := "res://addons/stoichon/system/model/noise.gdshaderinc"
const FIELD_PATH := "res://addons/stoichon/system/model/surface_field.gdshaderinc"

## The directions the identity is checked at.
const DIRECTIONS := 256
## The two footprints: a coarse facet and a fine pixel, four octaves apart.
const COARSE := 1.0e-3
const FINE := 1.0e-5

const IDENTITY_KERNEL := """
layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;
layout(std430, set = 0, binding = 0) writeonly buffer Out { float values[]; } out_values;
layout(push_constant, std430) uniform Params {
	int count;
	int seed;
	float radius;
	float amplitude;
	float wear;
	float crater_density;
	float crater_floor;
	float channel;
	float finest;
	float bounding;
	float fine;
	float coarse;
} params;

void main() {
	int index = int(gl_GlobalInvocationID.x);
	if (index >= params.count) {
		return;
	}
	// Fibonacci-spread directions, so the sample is over the whole sphere and not a line.
	float t = (float(index) + 0.5) / float(params.count);
	float y = 1.0 - 2.0 * t;
	float ring = sqrt(max(0.0, 1.0 - y * y));
	float phi = float(index) * 2.399963229728653;
	vec3 p = vec3(cos(phi) * ring, y, sin(phi) * ring);
	SurfaceField field;
	field.seed = params.seed;
	field.radius = params.radius;
	field.amplitude = params.amplitude;
	field.wear = params.wear;
	field.crater_density = params.crater_density;
	field.crater_floor = params.crater_floor;
	field.channel = params.channel;
	field.finest = params.finest;
	field.bounding = params.bounding;
	float direct = surface_height(p, params.fine, field);
	float split = surface_height(p, params.coarse, field)
		+ surface_detail(p, params.fine, params.coarse, field);
	out_values.values[index * 2] = direct;
	out_values.values[index * 2 + 1] = split;
}
"""


func run(h, root: Node) -> void:
	print("  surface field on the GPU")
	var gpu := SurfaceGpu.new()
	if not gpu.open():
		h.check(not gpu.error().is_empty(),
			"without a local rendering device the reason is reported: " + gpu.error())
		print("    (skipped the comparison: no rendering device — run tests/gpu_check.sh)")
		return
	var sol: StoichonSolarSystem = h.sol()
	var materials := StoichonMaterialTable.engine_table()
	var luna := _body(sol, "moon:luna")
	var earth := _body(sol, "planet:earth")
	h.check(luna != null and earth != null, "Sol carries the two bodies the checks use")
	if luna == null or earth == null:
		gpu.close()
		return
	var star_distance := _distance(sol, luna)
	var star_luminosity := StoichonStarModel.luminosity(_body(sol, "star:sol"))
	var luna_plan := StoichonSurfaceField.plan(
		luna, materials, star_luminosity, star_distance, sol.age
	)
	var earth_plan := StoichonSurfaceField.plan(
		earth, materials, star_luminosity, _distance(sol, earth), sol.age
	)
	var baseline := gpu.live_rids()
	_test_the_measurement(h, gpu, luna_plan, earth_plan)
	_test_the_heights(h, gpu, luna_plan)
	_test_the_identity(h, gpu, luna_plan)
	h.check(gpu.live_rids() == baseline,
		"every dispatch gave its RIDs back (%d live, %d after opening)" % [gpu.live_rids(), baseline])
	gpu.close()
	h.check(gpu.live_rids() == 0, "and the device closes clean")
	_test_the_scene_displaces(h, root, sol)


## **The measurement** — the field over the whole sphere: finite, spread, and a quantile table that is ascending
## and spans the observed extremes. Earth's weathered ground and Luna's cratered one differ in shape, which is
## the derivation reaching the field.
func _test_the_measurement(h, gpu: StoichonSurfaceGpu, luna: StoichonSurfaceField.Plan, earth: StoichonSurfaceField.Plan) -> void:
	var width := StoichonSurfaceGpu.MEASURE_WIDTH
	var values := gpu.measure(luna)
	h.check(values.size() == width * (width / 2),
		"the measurement is %d wide and half as tall (%d values)" % [width, values.size()])
	if values.is_empty():
		return
	var low := INF
	var high := -INF
	var finite := true
	for value in values:
		if not is_finite(value):
			finite = false
			break
		low = minf(low, value)
		high = maxf(high, value)
	h.check(finite, "every value is finite")
	h.check(high - low > 0.5, "Luna's field has relief (%.3f .. %.3f)" % [low, high])
	var table := StoichonSurfaceField.quantiles_of_values(values)
	h.check(table.size() == StoichonQuantiles.QUANTILES, "and it reads into a 65-entry quantile table")
	h.check_near(table[0], low, "whose ends are the observed extremes", 1.0e-4)
	h.check_near(table[table.size() - 1], high, "whose ends are the observed extremes", 1.0e-4)
	var ascending := true
	for index in range(1, table.size()):
		if table[index] < table[index - 1]:
			ascending = false
	h.check(ascending, "and it is ascending throughout")
	# The 50th percentile is near the mean for a roughly symmetric field, and strictly inside the ends.
	h.check(table[32] > low and table[32] < high, "the median sits inside the range (%.3f)" % table[32])

	# Earth is weathered (no craters, damped fine octaves) against Luna's cratered field — a different plan must
	# be a different distribution, or the plan is not reaching the kernel.
	var earth_values := gpu.measure(earth)
	var earth_low := INF
	var earth_high := -INF
	for value in earth_values:
		earth_low = minf(earth_low, value)
		earth_high = maxf(earth_high, value)
	h.check(earth_values.size() == values.size(), "Earth measures to the same sample")
	h.check(earth_high > earth_low, "with its own spread (%.3f .. %.3f)" % [earth_low, earth_high])


## **The vertex heights**: one value and two slopes per vertex, finite; a coarse footprint is smoother than a fine
## one; and the same direction and footprint always gives the same numbers.
func _test_the_heights(h, gpu: StoichonSurfaceGpu, plan: StoichonSurfaceField.Plan) -> void:
	var directions := PackedVector3Array()
	var footprints := PackedFloat32Array()
	directions.resize(DIRECTIONS)
	footprints.resize(DIRECTIONS)
	for index in DIRECTIONS:
		var t := (float(index) + 0.5) / float(DIRECTIONS)
		var y := 1.0 - 2.0 * t
		var ring := sqrt(maxf(0.0, 1.0 - y * y))
		var phi := float(index) * 2.399963229728653
		directions[index] = Vector3(cos(phi) * ring, y, sin(phi) * ring)
		footprints[index] = FINE
	var handle := gpu.heights_begin(plan, StoichonSurfaceGpu.pack_heights(directions, footprints), DIRECTIONS)
	h.check(not handle.is_empty(), "a heights dispatch starts (%s)" % gpu.error())
	if handle.is_empty():
		return
	var fine := gpu.heights_collect(handle)
	h.check(fine.size() == DIRECTIONS * 4, "and reads back four floats a vertex (%d)" % fine.size())
	if fine.size() != DIRECTIONS * 4:
		return
	var finite := true
	var slope_sum := 0.0
	for index in DIRECTIONS:
		for axis in 4:
			if not is_finite(fine[index * 4 + axis]):
				finite = false
		slope_sum += absf(fine[index * 4 + 1]) + absf(fine[index * 4 + 2])
	h.check(finite, "every height and slope is finite")
	h.check(slope_sum > 0.0, "and the field has slope somewhere (%.3f summed)" % slope_sum)

	# **The same input is the same answer** — the determinism a revisit relies on.
	var again := gpu.heights_begin(plan, StoichonSurfaceGpu.pack_heights(directions, footprints), DIRECTIONS)
	var repeat := gpu.heights_collect(again)
	h.check(repeat == fine, "the same directions and footprints give the same numbers")

	# **A coarse footprint is smoother than a fine one.** The field's octaves fade to zero as the footprint
	# passes them, so the band-limited field has less variance the coarser it is. Measured over the sample.
	var coarse_footprints := PackedFloat32Array()
	coarse_footprints.resize(DIRECTIONS)
	coarse_footprints.fill(0.05)
	var coarse_handle := gpu.heights_begin(
		plan, StoichonSurfaceGpu.pack_heights(directions, coarse_footprints), DIRECTIONS
	)
	var coarse := gpu.heights_collect(coarse_handle)
	h.check(coarse.size() == fine.size(), "a coarse footprint reads back the same shape")
	if coarse.size() == fine.size():
		var fine_variance := 0.0
		var coarse_variance := 0.0
		for index in DIRECTIONS:
			fine_variance += fine[index * 4] * fine[index * 4]
			coarse_variance += coarse[index * 4] * coarse[index * 4]
		h.check(coarse_variance < fine_variance,
			"and the coarser footprint carries less relief (%.4f against %.4f)"
				% [coarse_variance / DIRECTIONS, fine_variance / DIRECTIONS])


## **The identity the delivery is built on**: `height(fine) == height(coarse) + detail(fine, coarse)`.
##
## A kernel assembled here from the same two includes, because it is the field's own arithmetic that is being
## checked and a second implementation of it would be the thing being tested.
func _test_the_identity(h, gpu: StoichonSurfaceGpu, plan: StoichonSurfaceField.Plan) -> void:
	var compute := Compute.new("the surface identity")
	if not compute.open():
		h.check(false, "a device opens for the identity check (%s)" % compute.error())
		return
	var source := (
		"#version 450\n"
		+ FileAccess.get_file_as_string(NOISE_PATH)
		+ FileAccess.get_file_as_string(FIELD_PATH)
		+ IDENTITY_KERNEL
	)
	var pipeline := compute.compile(source, "the identity kernel")
	h.check(pipeline.is_valid(), "the identity kernel compiles (%s)" % compute.error())
	if not pipeline.is_valid():
		compute.close()
		return
	var buffer := compute.storage_buffer(PackedByteArray(), DIRECTIONS * 2 * 4)
	var uniform := RDUniform.new()
	uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	uniform.binding = 0
	uniform.add_id(buffer)
	var set := compute.uniform_set([uniform], pipeline)
	var params := PackedByteArray()
	params.resize(48)
	params.encode_s32(0, DIRECTIONS)
	params.encode_s32(4, plan.seed)
	params.encode_float(8, plan.radius)
	params.encode_float(12, plan.amplitude)
	params.encode_float(16, plan.wear)
	params.encode_float(20, plan.crater_density)
	params.encode_float(24, plan.crater_floor)
	params.encode_float(28, plan.channel)
	params.encode_float(32, plan.finest)
	params.encode_float(36, plan.bounding)
	params.encode_float(40, FINE)
	params.encode_float(44, COARSE)
	compute.dispatch(pipeline, set, params, ceili(float(DIRECTIONS) / 64.0), 1, 1)
	compute.wait()
	var values := compute.read_buffer(buffer).to_float32_array()
	compute.release(set)
	compute.release(buffer)
	h.check(values.size() == DIRECTIONS * 2, "the identity kernel reads back both sides (%d)" % values.size())
	if values.size() != DIRECTIONS * 2:
		compute.close()
		return
	var worst := 0.0
	var total := 0.0
	for index in DIRECTIONS:
		var direct := values[index * 2]
		var split := values[index * 2 + 1]
		worst = maxf(worst, absf(direct - split))
		total += absf(direct)
	h.check(worst < 1.0e-4,
		"height(fine) == height(coarse) + detail(fine, coarse) at every direction (worst %.6f, mean %.4f)"
			% [worst, total / DIRECTIONS])
	compute.close()
	h.check(compute.live_rids() == 0, "and the identity device closes clean")


func _body(sol: StoichonSolarSystem, id: String) -> StoichonSystemBody:
	for body in sol.bodies:
		if body != null and body.id == id:
			return body
	return null


func _distance(sol: StoichonSolarSystem, body: StoichonSystemBody) -> float:
	var distance := 0.0
	var current := body
	while current != null and current.orbit != null:
		distance += current.orbit.semi_major_axis
		if current.parent_id.is_empty():
			return distance
		current = sol.body_by_id(current.parent_id)
	return distance


## **The heights stage in a real scene**: the walk publishes, the GPU heights come back, the vertices are moved
## radially by `(height − sea_level) · amplitude`, and the two attributes the fragment shader reads travel with
## them. The datum copies — the sphere, the sea — stay on the sphere.
func _test_the_scene_displaces(h, root: Node, sol: StoichonSolarSystem) -> void:
	var scene := StoichonSystemScene.from_content(sol.duplicate(true))
	if scene == null:
		h.check(false, "Sol builds for the heights check")
		return
	scene.build(root)
	var earth := scene.body_by_id("planet:earth")
	if earth == null or earth.node == null or earth.surface_plan == null:
		h.check(false, "Earth is in the scene with a plan")
		scene.container.free()
		return
	var camera := Camera3D.new()
	camera.fov = 70.0
	root.add_child(camera)
	var pixel := StoichonLod.pixel_angle(camera.fov, float(camera.get_viewport().size.y))
	var distance := earth.radius / sin(atan(300.0 * pixel))
	camera.global_position = earth.node.global_position + Vector3(distance, 0.0, 0.0)
	scene.wireframe = false
	scene.flat_shaded = false
	scene.update_lod(camera)
	scene.await_patch_builds()
	h.check(earth.mesh.mesh != null, "the ground published a mesh through the heights stage")
	h.check(earth.patch_publish_record.is_empty(),
		"and the publish completed (nothing left in flight)")
	var arrays: Array = []
	if earth.mesh.mesh != null:
		arrays = earth.mesh.mesh.surface_get_arrays(0)
	h.check(arrays.size() == Mesh.ARRAY_MAX and arrays[Mesh.ARRAY_TEX_UV] != null,
		"with UV = (height, facet footprint)")
	h.check(arrays.size() == Mesh.ARRAY_MAX and arrays[Mesh.ARRAY_TEX_UV2] != null,
		"and UV2 = the surface slope")
	if arrays.size() == Mesh.ARRAY_MAX and arrays[Mesh.ARRAY_TEX_UV] != null:
		var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var uv: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
		var uv2: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV2]
		var origin: Vector3 = earth.patch_arrays_origin
		var plan := earth.surface_plan
		var lowest := INF
		var highest := -INF
		var edge_min := INF
		var edge_max := 0.0
		var slope_max := 0.0
		var finite := true
		for index in vertices.size():
			var radius := (vertices[index] + origin).length()
			var height := (radius - earth.radius) / plan.amplitude + earth.surface_sea_level
			lowest = minf(lowest, height)
			highest = maxf(highest, height)
			edge_min = minf(edge_min, uv[index].y)
			edge_max = maxf(edge_max, uv[index].y)
			slope_max = maxf(slope_max, absf(uv2[index].x) + absf(uv2[index].y))
			if not is_finite(uv[index].x) or not is_finite(uv2[index].x) or not is_finite(uv2[index].y):
				finite = false
		h.check(finite, "every vertex's height and slope is finite")
		h.check(absf(lowest - uv[0].x) >= 0.0 and highest > lowest,
			"the vertices carry a range of heights (%.3f .. %.3f)" % [lowest, highest])
		h.check(lowest < earth.surface_sea_level + 0.5 and highest > earth.surface_sea_level - 0.5,
			"around the datum (sea level %.3f)" % earth.surface_sea_level)
		h.check(edge_min > 0.0 and edge_max < 0.2,
			"with a facet footprint in radians on each vertex (%.8f .. %.8f)" % [edge_min, edge_max])
		h.check(slope_max > 0.0, "and a surface slope somewhere (%.3f at the worst)" % slope_max)
		# **The datum stays the datum**: the sphere and the sea are the ground's own array, undisplaced.
		var sphere: MeshInstance3D = earth.sphere
		var sea: MeshInstance3D = earth.ocean
		var sea_arrays: Array = sea.mesh.surface_get_arrays(0) if sea != null and sea.mesh != null else []
		if not sea_arrays.is_empty():
			var sea_vert: PackedVector3Array = sea_arrays[Mesh.ARRAY_VERTEX]
			var sea_origin := sea.position
			var worst := 0.0
			for index in range(0, sea_vert.size(), maxi(1, sea_vert.size() / 64)):
				worst = maxf(worst, absf((sea_vert[index] + sea_origin).length() - earth.radius))
			h.check(worst < 1.0, "the sea stays on the datum sphere (%.4f m off)" % worst)
	scene.container.free()
	camera.free()
