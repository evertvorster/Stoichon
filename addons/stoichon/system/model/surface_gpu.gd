class_name StoichonSurfaceGpu
extends RefCounted
## **The surface field on the GPU** — the two dispatches a surface needs and nothing more.
##
## 1. **The measurement bake** — the field sampled over the whole sphere into a float buffer, so the host can
##    measure its distribution: the sea level is a percentile of it (`sea_level_percentile`), the band edges are
##    percentiles of it, and the colour ramp spans its measured extremes. A formula cannot tell you its own
##    70.8th percentile, so a sample of it is taken once per body. Small (`MEASURE_WIDTH` wide) — a distribution
##    converges on a small sample, and the sample is *aliased* on purpose: each value is a draw from the field's
##    full distribution, which is exactly what a percentile of the ground is.
## 2. **The vertex heights** — the same field at each vertex's own facet footprint: the radial translation the
##    geometry carries, and the surface slope at the vertex (two tangent components) for the shading normal.
##    The heights go back to the host, which moves the vertices and writes the attributes; the field itself
##    never leaves the shader.
##
## **The same include in both** (`surface_field.gdshaderinc`), concatenated with `noise.gdshaderinc` because a
## source string gets no preprocessor — so the bake, the geometry and the fragment shader are one field.
##
## **A local `RenderingDevice`, owned by [StoichonComputeDevice]** — created where the work runs (the main
## thread), freed at `close()`, and absent under `--headless`, where every caller falls back to "no measurement
## and no displacement" rather than to a second implementation.

const Compute := preload("res://addons/stoichon/system/model/compute_device.gd")
const NOISE_PATH := "res://addons/stoichon/system/model/noise.gdshaderinc"
const FIELD_PATH := "res://addons/stoichon/system/model/surface_field.gdshaderinc"

## The width of the measurement bake. 128 x 64 is 8 192 texels: ~126 per quantile of the 65-entry table. The
## histogram that reads it back runs in GDScript, once per body at scene build, so the sample is kept small —
## a percentile of a distribution is not a resolution question, and a bigger map only costs load time.
const MEASURE_WIDTH := 128

## Vertices per workgroup in the heights dispatch.
const HEIGHTS_GROUP := 64

const MEASURE_KERNEL := """
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(std430, set = 0, binding = 0) writeonly buffer Out { float values[]; } out_values;

layout(push_constant, std430) uniform Params {
	int width;
	int height;
	int seed;
	float radius;
	float amplitude;
	float wear;
	float crater_density;
	float crater_floor;
	float channel;
	float finest;
	float bounding;
} params;

const float TAU = 6.283185307179586;
const float PI = 3.141592653589793;

void main() {
	ivec2 pos = ivec2(gl_GlobalInvocationID.xy);
	if (pos.x >= params.width || pos.y >= params.height) {
		return;
	}
	// Pixel centres, exactly as the cloud bake maps a row and column to a direction.
	float u = (float(pos.x) + 0.5) / float(params.width);
	float v = (float(pos.y) + 0.5) / float(params.height);
	float latitude = PI * 0.5 - v * PI;
	float longitude = (u - 0.5) * TAU;
	float cos_latitude = cos(latitude);
	vec3 direction = vec3(
		cos_latitude * cos(longitude), sin(latitude), cos_latitude * sin(longitude));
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
	// **Footprint zero**: the full field, every octave and every crater level. The distribution the sea level
	// and the bands are measured from is the ground's own, not a band-limited version of it.
	out_values.values[pos.y * params.width + pos.x] = surface_height(direction, 0.0, field);
}
"""

const HEIGHTS_KERNEL := """
layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

// `x, y, z` is the unit direction; `w` is the footprint the vertex is band-limited at — its facet's own edge.
layout(std430, set = 0, binding = 0) readonly buffer Dirs { vec4 directions[]; } dirs;
// `x` the field value, `y` and `z` the surface slope in the tangent frame of `surface_frame`, `w` unused.
layout(std430, set = 0, binding = 1) writeonly buffer Out { vec4 heights[]; } out_heights;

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
} params;

void main() {
	int index = int(gl_GlobalInvocationID.x);
	if (index >= params.count) {
		return;
	}
	vec4 entry = dirs.directions[index];
	vec3 p = normalize(entry.xyz);
	float footprint = max(entry.w, 1.0e-9);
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
	float h = surface_height(p, footprint, field);
	// **The slope of the same band-limited field**, by a forward difference at the footprint itself — the
	// smallest scale the vertex is allowed to know about — and scaled to the surface's own slope,
	// `amplitude / radius` per unit of `dh/dtheta`. Two extra evaluations per vertex, on a dispatch that runs
	// once per rebuild.
	vec3 t1;
	vec3 t2;
	surface_frame(p, t1, t2);
	// **The difference step is never below 1e-6 rad** (6 m on Earth): a unit direction in float32 has ~6e-8 rad
	// resolution, so a step at the finest facets would be 4 ULPs and the gradient would be quantisation noise.
	float delta = max(footprint, 1.0e-6);
	float h1 = surface_height(normalize(p + t1 * delta), footprint, field);
	float h2 = surface_height(normalize(p + t2 * delta), footprint, field);
	float scale = params.amplitude / max(params.radius, 1.0) / delta;
	out_heights.heights[index] = vec4(h, (h1 - h) * scale, (h2 - h) * scale, 0.0);
}
"""

var _compute := Compute.new("StoichonSurfaceGpu")
var _measure_pipeline: RID
var _heights_pipeline: RID


## Compile both kernels and keep the device. Safe to call repeatedly; a failure is remembered.
func open() -> bool:
	if not _compute.open():
		return false
	if not _measure_pipeline.is_valid():
		_measure_pipeline = _compute.compile(_source(MEASURE_KERNEL), "the surface measurement shader")
	if not _measure_pipeline.is_valid():
		return false
	if not _heights_pipeline.is_valid():
		_heights_pipeline = _compute.compile(_source(HEIGHTS_KERNEL), "the surface heights shader")
	return _heights_pipeline.is_valid()


func close() -> void:
	_compute.close()
	_measure_pipeline = RID()
	_heights_pipeline = RID()


func live_rids() -> int:
	return _compute.live_rids()


func error() -> String:
	return _compute.error()


func _source(kernel: String) -> String:
	return (
		"#version 450\n"
		+ FileAccess.get_file_as_string(NOISE_PATH)
		+ FileAccess.get_file_as_string(FIELD_PATH)
		+ kernel
	)


## **The field over the whole sphere, as a flat float array** — `width` wide, half as tall, row-major from the
## north pole down. Null when there is no device (headless) or the dispatch failed.
func measure(plan: StoichonSurfaceField.Plan, width: int = MEASURE_WIDTH) -> PackedFloat32Array:
	if plan == null or not open():
		return PackedFloat32Array()
	var w := maxi(width, 8)
	var h := maxi(w / 2, 4)
	var count := w * h
	var buffer := _compute.storage_buffer(PackedByteArray(), count * 4)
	if not buffer.is_valid():
		return PackedFloat32Array()
	var out_uniform := RDUniform.new()
	out_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	out_uniform.binding = 0
	out_uniform.add_id(buffer)
	var uniform_set := _compute.uniform_set([out_uniform], _measure_pipeline)
	if not uniform_set.is_valid():
		_compute.release(buffer)
		return PackedFloat32Array()
	var params := PackedByteArray()
	params.resize(44)
	params.encode_s32(0, w)
	params.encode_s32(4, h)
	_encode_plan(params, 8, plan)
	_compute.dispatch(_measure_pipeline, uniform_set, params, ceili(w / 8.0), ceili(h / 8.0), 1)
	_compute.wait()
	var bytes := _compute.read_buffer(buffer)
	_compute.release(uniform_set)
	_compute.release(buffer)
	if bytes.size() != count * 4:
		_compute.set_error("the measurement read back %d bytes for %d values" % [bytes.size(), count])
		return PackedFloat32Array()
	return bytes.to_float32_array()


## **A selection's directions and footprints, as the heights kernel's input buffer** — `(x, y, z, footprint)`
## per vertex. Static and pure, so the caller can run it on its own thread: packing a whole selection is
## per-vertex arithmetic that does not belong on a frame.
static func pack_heights(
	directions: PackedVector3Array, footprints: PackedFloat32Array
) -> PackedByteArray:
	var bytes := PackedByteArray()
	var count := mini(directions.size(), footprints.size())
	bytes.resize(count * 16)
	for index in count:
		var d := directions[index]
		var at := index * 16
		bytes.encode_float(at, d.x)
		bytes.encode_float(at + 4, d.y)
		bytes.encode_float(at + 8, d.z)
		bytes.encode_float(at + 12, footprints[index])
	return bytes


## **The vertex heights and slopes** for one selection, in two halves: [method heights_begin] dispatches, and
## [method heights_collect] waits and reads back on a later frame.
##
## **Two halves because a `sync()` in the middle of a frame is a stall the record already paid for** — measured
## at 4-5 ms per publish. A local device runs one submit at a time, so the caller holds one handle in flight
## and dispatches the next after collecting the previous.
##
## `packed` is [method pack_heights]' output — a `vec4` a vertex, `(direction, footprint)` — built by the caller
## on its own thread because packing a whole selection is per-vertex work that does not belong on a frame.
## The result is a `PackedFloat32Array` of four floats per vertex — `(height, slope_t1, slope_t2, 0)` — where
## the slope is in the tangent frame of `surface_frame`.
func heights_begin(plan: StoichonSurfaceField.Plan, packed: PackedByteArray, count: int) -> Dictionary:
	if plan == null or count <= 0 or packed.size() != count * 16:
		return {}
	if not open():
		return {}
	var input := packed
	var in_buffer := _compute.storage_buffer(input)
	if not in_buffer.is_valid():
		return {}
	var out_buffer := _compute.storage_buffer(PackedByteArray(), count * 16)
	if not out_buffer.is_valid():
		_compute.release(in_buffer)
		return {}
	var in_uniform := RDUniform.new()
	in_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	in_uniform.binding = 0
	in_uniform.add_id(in_buffer)
	var out_uniform := RDUniform.new()
	out_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	out_uniform.binding = 1
	out_uniform.add_id(out_buffer)
	var uniform_set := _compute.uniform_set([in_uniform, out_uniform], _heights_pipeline)
	if not uniform_set.is_valid():
		_compute.release(out_buffer)
		_compute.release(in_buffer)
		return {}
	var params := PackedByteArray()
	params.resize(40)
	params.encode_s32(0, count)
	_encode_plan(params, 4, plan)
	_compute.dispatch(
		_heights_pipeline, uniform_set, params, ceili(float(count) / float(HEIGHTS_GROUP)), 1, 1
	)
	return {"set": uniform_set, "in": in_buffer, "out": out_buffer, "count": count}


## Wait for [method heights_begin] and give back every RID it took. Empty when the read-back was short.
func heights_collect(handle: Dictionary) -> PackedFloat32Array:
	if handle.is_empty():
		return PackedFloat32Array()
	_compute.wait()
	var bytes := _compute.read_buffer(handle["out"])
	_compute.release(handle["set"])
	_compute.release(handle["out"])
	_compute.release(handle["in"])
	var count := int(handle["count"])
	if bytes.size() != count * 16:
		_compute.set_error("the heights read back %d bytes for %d vertices" % [bytes.size(), count])
		return PackedFloat32Array()
	return bytes.to_float32_array()


## The plan struct into a push block at `offset`: `seed`, `radius`, `amplitude`, `wear`, `crater_density`,
## `crater_floor`, `channel`, `finest`, `bounding` — the same nine fields the GLSL's `SurfaceField` carries, in
## its order.
func _encode_plan(bytes: PackedByteArray, offset: int, plan: StoichonSurfaceField.Plan) -> void:
	bytes.encode_s32(offset, plan.seed)
	bytes.encode_float(offset + 4, plan.radius)
	bytes.encode_float(offset + 8, plan.amplitude)
	bytes.encode_float(offset + 12, plan.wear)
	bytes.encode_float(offset + 16, plan.crater_density)
	bytes.encode_float(offset + 20, plan.crater_floor)
	bytes.encode_float(offset + 24, plan.channel)
	bytes.encode_float(offset + 28, plan.finest)
	bytes.encode_float(offset + 32, plan.bounding)
