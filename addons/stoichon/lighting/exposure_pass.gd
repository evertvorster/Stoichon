class_name StoichonExposurePass
extends CompositorEffect
## The **frame-wide exposure**: metre, then multiply, in one compute pass. Track B3 of the lighting plan.
##
## ## What it replaces, and why a pass rather than a property
##
## Godot bakes the exposure into each *path* — `light_data.energy *= exposure_normalization_factor`
## (`light_storage.cpp:765`) — so the ambient receives none at all (measured: exposure ×1, ×1000 and
## ×80000 give byte-identical pixels), the point-of-light splat needs a hand-applied multiply, and the
## star's disc is a documented exception. **This pass applies one number to the finished frame instead**,
## so every path in it is scaled by the same thing by construction.
##
## **Why not `Environment.tonemap_exposure`, which is already a frame-wide multiply?** Because the metre
## has to run on the GPU and the multiply has to follow it *without a CPU round trip* — a read-back every
## frame is a GPU sync, the classic metering stall. `CompositorEffect` runs **"before any built-in
## post-processing effects"** (its own class reference), so both live in one place, and Godot's glow then
## reads an already-exposed frame — which matters, because the glow applies the exposure itself
## (`copy.glsl:195`) and the two would otherwise double-count. **So `Environment.tonemap_exposure` must
## stay at 1.0 while this pass is attached.**
##
## ## The three dispatches
##
## | | |
## |---|---|
## | **sample** | `SAMPLES_X × SAMPLES_Y` threads, each averaging its own block of the frame — **each texel capped at `CAP`**, then the block mean weighted by `StoichonExposureMeter`'s radial profile. Writes `(weighted, weight)` per sample. |
## | **finalize** | one thread: the weighted mean, then `target/mean` clamped to the exposure's own window, then the temporal lerp against the previous frame's value. |
## | **apply** | the frame × that one number. |
##
## **The reduction is coarse on purpose.** Every texel would be ~2M reads; a 32×18 grid over 1080p is
## 576 samples of ~60×60 texels, about 37k reads, and the profile is smooth enough at that resolution.
## **Capping each texel before averaging** is what keeps the cap meaning the same thing it means on the
## CPU: a small source cannot own the average, because its own pixels are already bounded at white.
##
## ## What it does not do
##
## It does not decide *where* the exposure comes from beyond the metre (the plan's §6a), and it does not
## touch the glow or the tonemap — those stay Godot's. `SIGMA`, `CAP` and `TARGET_AVERAGE` come from
## `StoichonExposureMeter`; the window and the rate come from `StoichonExposure`. **One home each.**

## The reduction's grid. 32×18 = 576 samples, which at 1080p is a block of about 60×60 texels each.
const SAMPLES_X := 32
const SAMPLES_Y := 18
const SAMPLE_COUNT := SAMPLES_X * SAMPLES_Y

## Local size of the final multiply's dispatch.
const BLOCK := 8

## Seconds since the last frame, **set by the game each frame**. There is no delta inside
## `_render_callback`, and reaching for a wall clock there would read the render thread's timing rather
## than the frame's, so the main thread hands it over — the same delta `_update_view` already works in.
var frame_delta := 1.0 / 60.0

## The ceiling on the metre's gain — the top of the window it clamps to. `MAX_MULTIPLIER` (32 stops
## above the floor) unless the game lowers it from `exposure.range_stops`, which is how far the gain
## may go. It matters most on a frame of nothing but stars: with no mean luminance to answer, the
## metre asks for the ceiling.
var max_multiplier := StoichonExposure.MAX_MULTIPLIER
## **Halvings per second**, from `exposure.adaptation_rate`. A property rather than a constant read in the
## dispatch, so the setting is hot — `main._apply_settings` is its one writer.
var adaptation_rate := StoichonExposure.ADAPTATION_RATE

## **The cloud's veil**, as `(r, g, b, alpha)` in the same radiance units as the frame: rgb is the cloud's own
## bright colour, alpha how much of the frame it covers. Zero — the default — is no fog at all.
##
## Set once a frame by the game from the deck the eye is in (see `StoichonDeckStack.fog_for`), and applied in the
## **apply** dispatch, after the exposure gain. That ordering is the whole point: the metre samples the frame in the
## dispatch before it, so fog can never drive the exposure.
var _fog := Vector4(0.0, 0.0, 0.0, 0.0)

## The air the fog is tinted through, and where the eye is in it. Read off the deck's material by the game, because
## those are the numbers the deck itself draws with.
## The eye's direction in the fogged body's frame, the layer's own threshold and softness, and the map to sample —
## all handed over by the game from the deck itself.
var _eye := Vector3.ZERO
var _layer := Vector2(0.0, 0.05)
var _cover: RID
var _sampler: RID
## The one-texel stand-in for binding 2 when there is no map, so the uniform set is always complete.
var _blank: RID

var _air := {
	"rayleigh": Vector3.ZERO, "rayleigh_height": 0.0, "absorption": Vector3.ZERO,
	"mie": 0.0, "mie_height": 0.0, "cos_elevation": 0.0, "altitude": 0.0, "radius": 0.0,
}


## Hand the veil its numbers for this frame: the cloud's palette (its bright hue without any light), how much of the
## frame it covers, and the air between the eye and the star — which the kernel turns into the colour.
func set_fog(palette: Vector3, alpha: float, air: Dictionary, layer: Dictionary) -> void:
	_fog = Vector4(palette.x, palette.y, palette.z, clampf(alpha, 0.0, 1.0))
	# The density lookup's own three inputs: where the eye is in the body's frame, and the ramp the deck draws with.
	_eye = layer.get("eye_direction", Vector3.ZERO)
	_layer = Vector2(layer.get("threshold", 0.0), layer.get("softness", 0.05))
	# **The map's own texture, as a RenderingDevice handle.** `texture_get_rd_texture()` is the documented way to hand
	# a `Texture2D` to a compute kernel; it does not take ownership, so nothing is freed here.
	_cover = RID()
	var cover: Variant = layer.get("cover")
	if cover is Texture2D:
		_cover = RenderingServer.texture_get_rd_texture((cover as Texture2D).get_rid())
	# **No map, no fog.** The kernel's binding falls back to a white texel so the uniform set stays complete, and a
	# white texel would read as "cloud everywhere" — so the alpha is switched off here instead, where the reason is
	# known, rather than left to a fallback that draws the wrong picture.
	if not _cover.is_valid():
		_fog.w = 0.0
	# **An empty dictionary means "keep the last air"**: with no fog the kernel never evaluates the tint, so the air
	# it would have used does not matter — and replacing it with `{}` would make the packing read a missing key.
	if not air.is_empty():
		_air = air

## Built in the first callback rather than in `_init`: a headless run has no `RenderingDevice`, and a
## construction that assumed one would fail there for no reason.
var _built := false
var _status := "not built"

var _shader_sample: RID
var _shader_finalize: RID
var _shader_apply: RID
var _pipeline_sample: RID
var _pipeline_finalize: RID
var _pipeline_apply: RID
var _partials: RID
var _state: RID


func _init() -> void:
	effect_callback_type = CompositorEffect.EFFECT_CALLBACK_TYPE_POST_TRANSPARENT
	# The pass reads the frame and writes it back, so the resolved colour has to be there for it.
	access_resolved_color = true


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _built:
		var rd := RenderingServer.get_rendering_device()
		if rd != null:
			for rid in [_pipeline_sample, _pipeline_finalize, _pipeline_apply, _shader_sample,
					_shader_finalize, _shader_apply, _partials, _state, _sampler, _blank]:
				if (rid as RID).is_valid():
					rd.free_rid(rid)


# --- the shaders ------------------------------------------------------------------------------------

## One block of the frame each: cap every texel, average the block, weight it by the radial profile.
##
## **The luminance is Rec.709 in linear light** — the same expression as
## `StoichonExposureMeter.luminance`, which is the source of truth and is pinned by a test. Godot's own
## reduction uses `max(r, g, b)` instead, which over-weights a saturated colour.
##
## **`sample` is a reserved word in GLSL** (a qualifier, in Vulkan GLSL) — naming the invocation's coordinate
## `sample` is a *syntax error*, reported as `unexpected SAMPLE`, and it cost a run to find. The loop
## variable is `cell` for that reason, and nothing here is called `sample`, `filter`, `input` or `output`.
const SAMPLE_SOURCE := """#version 450
layout(local_size_x = 32, local_size_y = 18, local_size_z = 1) in;
layout(rgba16f, set = 0, binding = 0) uniform readonly image2D color_image;
layout(std430, set = 0, binding = 1) buffer Partials {
	vec2 data[];
} partials;
layout(push_constant, std430) uniform Params {
	vec2 size;
	vec2 grid;
	float cap;
	float sigma;
	float inv_gain;
	float pad;
} params;
void main() {
	ivec2 cell = ivec2(gl_GlobalInvocationID.xy);
	// The block of the frame this cell covers, in texels. At least one, so a frame smaller than the
	// grid still works.
	ivec2 lo = (cell * ivec2(params.size)) / ivec2(params.grid);
	ivec2 hi = max(((cell + ivec2(1)) * ivec2(params.size)) / ivec2(params.grid), lo + ivec2(1));
	float sum = 0.0;
	float count = 0.0;
	for (int y = lo.y; y < hi.y; ++y) {
		for (int x = lo.x; x < hi.x; ++x) {
			if (x >= int(params.size.x) || y >= int(params.size.y)) {
				continue;
			}
			// **`inv_gain` undoes the frame's radiance lift** (`StoichonRadiance`): the metre's `cap` and
			// `target` are in the currency they were measured in, so the frame is read back in that currency.
			float l = dot(imageLoad(color_image, ivec2(x, y)).rgb, vec3(0.2126, 0.7152, 0.0722)) * params.inv_gain;
			sum += min(l, params.cap);
			count += 1.0;
		}
	}
	float mean = count > 0.0 ? sum / count : 0.0;
	// The radial weight, in units of the frame's half-diagonal — the same profile
	// `StoichonExposureMeter.weight` applies on the CPU.
	vec2 uv = (vec2(cell) + vec2(0.5)) / vec2(params.grid);
	vec2 centred = uv * 2.0 - vec2(1.0);
	float r = length(centred) / sqrt(2.0);
	float weight = exp(-(r * r) / (params.sigma * params.sigma));
	partials.data[cell.y * int(params.grid.x) + cell.x] = vec2(mean * weight, weight);
}
"""

## One thread: the weighted mean, the target, the window, and the temporal lerp.
const FINALIZE_SOURCE := """#version 450
layout(local_size_x = 1, local_size_y = 1, local_size_z = 1) in;
layout(std430, set = 0, binding = 0) buffer Partials {
	vec2 data[];
} partials;
layout(std430, set = 0, binding = 1) buffer State {
	vec4 value;
} state;
layout(push_constant, std430) uniform Params {
	float count;
	float target;
	float min_multiplier;
	float max_multiplier;
	float rate;
	float delta;
	float pad0;
	float pad1;
} params;
void main() {
	float weighted = 0.0;
	float weight = 0.0;
	for (int i = 0; i < int(params.count); ++i) {
		weighted += partials.data[i].x;
		weight += partials.data[i].y;
	}
	// A frame with nothing in it pins at the ceiling rather than dividing by zero — the lower bound
	// Evert asked for, and the same answer `StoichonExposure.target_multiplier` gives for no light.
	float mean = weight > 0.0 ? weighted / weight : 0.0;
	float target = mean > 0.0
		? clamp(params.target / mean, params.min_multiplier, params.max_multiplier)
		: params.max_multiplier;
	float previous = state.value.x;
	// **The adaptation is in STOPS, and exponential.** A multiplier gap is a ratio, so easing it linearly makes
	// a big change crawl and a tiny one instant — the opposite of what is wanted. In log2 space the remaining
	// gap is multiplied by `1 - exp(-rate*delta)` every frame, which halves it every `ln2/rate` seconds however
	// large it is: quick to close, fine to settle, and frame-rate independent by construction.
	//
	// `previous <= 0` is the first frame: snap rather than easing up from nothing.
	float t = clamp(1.0 - exp(-params.rate * params.delta), 0.0, 1.0);
	float current_ev = log2(max(previous, 1.0e-6));
	float target_ev = log2(max(target, 1.0e-6));
	state.value.x = previous <= 0.0 ? target : exp2(mix(current_ev, target_ev, t));
	// **`y` is the mean the target was computed from**, and `z` the target itself: the multiplier alone
	// cannot say whether a jump came from the scene changing or from the "no light at all" branch asking
	// for the ceiling. Instrument only — nothing reads them on the GPU.
	state.value.y = mean;
	state.value.z = target;
}
"""

## The frame times that one number.
## **The air's own law, concatenated in front of the kernel**, so the fog's colour is computed by the same GLSL the
## deck, the shell and the surface compile — not by a second transcription on the CPU. Evert, 2026-12-04: *"Seems silly
## that we can't just read what the shader already compiles, why do we have to re-invent the wheel?"*
const AIR_OPTICS := "res://addons/stoichon/render/air_optics.gdshaderinc"

## **The cloud map's own `(u, v)` and its coverage ramp**, the same file the deck `#include`s. Evert, 2026-12-05:
## *"the shader knows how deep the cloud is at the camera, it uses that calculation to do the fading to opagueness,
## why are we sampling the texel?"* — so the density at the eye is read here, from the map itself, through the deck's
## own ramp, rather than sampled on the CPU and handed over.
const CLOUD_UV := "res://addons/stoichon/render/cloud_uv.gdshaderinc"

const APPLY_BODY := """layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
layout(rgba16f, set = 0, binding = 0) uniform image2D color_image;
layout(std430, set = 0, binding = 1) buffer State {
	vec4 value;
} state;
layout(set = 0, binding = 2) uniform sampler2D cover_map;
// **`vec4`s only, and that is not laziness — it is the fix for a real fault.** `std430` aligns a `vec3` to 16 bytes,
// so a struct that mixes `vec3` with `float` members is packed with padding the GDScript side has to know about; the
// first version of this block did not, every field after the first `vec3` was read one slot off, and the fog came out
// the wrong colour in the wrong places. Four-float groups have no padding at all, and the packing array below is then
// literally this struct read in order.
layout(push_constant, std430) uniform Params {
	vec4 screen;      // size.xy, inv_gain, fog_alpha
	vec4 palette;     // the cloud's palette rgb, the star's cosine elevation
	vec4 eye;         // the eye's direction in the body's frame, the layer's threshold
	vec4 layer;       // the layer's softness
	vec4 rayleigh;    // the air's Rayleigh vector, its scale height
	vec4 absorption;  // the air's absorption vector, Mie
	vec4 misc;        // Mie scale height, altitude, solid radius
} params;
void main() {
	ivec2 pos = ivec2(gl_GlobalInvocationID.xy);
	if (pos.x >= int(params.screen.x) || pos.y >= int(params.screen.y)) {
		return;
	}
	vec4 c = imageLoad(color_image, pos);
	// **Alpha is left alone**: it is the frame's coverage, not its light, and scaling it would change
	// how things composite rather than how they look.
	// **`inv_gain` is the last step of the lift**: the frame was written `GAIN` times its radiance, so the
	// multiplier is applied against a frame that is that much larger. See `StoichonRadiance`.
	vec3 exposed = c.rgb * state.value.x * params.screen.z;
	// **The fog's colour is the cloud's colour AS THE LIGHT LEAVES IT** — its palette times the air's own per-channel
	// transmittance at the eye, from the shared law above. At the terminator that is the blue cut by ~140x against the
	// red's ~7x, so the veil turns orange with the cloud instead of staying white.
	// **The density at the eye, from the map the deck draws with.** One fetch at the eye's own direction, through the
	// deck's own `cloud_covered()` ramp, so a clear gap between two clouds is clear and fog only exists where the deck
	// would have drawn cloud at that spot.
	float density = 1.0;
	vec3 tint = vec3(1.0);
	if (params.screen.w > 0.0) {
		// **`textureLod`, level 0, and never `texture()`.** A compute shader has no derivatives, so an implicit LOD is
		// undefined there — the map has a full mip chain, and a coarse mip is a *global average* of the field, which
		// reads as cloud almost everywhere and stays that way while the eye moves. That is a fog that will not go
		// away when you fly out of the side of a cloud. The deck uses `textureLod` for its own reason (an implicit
		// derivative across the antimeridian picks the coarsest mip); here it is the only correct call.
		float field = textureLod(cover_map, cloud_map_uv(normalize(params.eye.xyz)), 0.0).r;
		density = cloud_covered(field, params.eye.w, params.layer.x);
		tint = cloud_air_sun_transmittance(
			params.rayleigh.xyz, params.rayleigh.w, params.absorption.xyz,
			params.absorption.w, params.misc.x, params.palette.w,
			params.misc.y, params.misc.z
		);
	}
	// **THE CLOUD'S VEIL, mixed in AFTER the gain** — one term, one place, and the picture underneath is exactly the
	// one that would have been drawn. Evert, 2026-12-04: *"Everything must still be drawn as before, just with the
	// fog on top."*
	//
	// **After the exposure, not before, and that is deliberate**: the metre samples the frame in the first dispatch of
	// this pass, so a fog applied here cannot drive the exposure up as the eye enters a cloud. It is also why the
	// colour is the cloud's own bright radiance rather than a dimmed one — a cloud is bright, and a veil that is
	// darker than what it covers is not fog, it is a shadow.
	vec3 veiled = mix(exposed, params.palette.xyz * tint, params.screen.w * density);
	imageStore(color_image, pos, vec4(veiled, c.a));
}
"""


func _build(rd: RenderingDevice) -> void:
	_shader_sample = _compile(rd, SAMPLE_SOURCE)
	_shader_finalize = _compile(rd, FINALIZE_SOURCE)
	# **The shared law goes in front of the body, after the version pragma** — the one place in this pass where a
	# `.gdshaderinc` is read as text rather than `#include`d, which is what a raw `RenderingDevice` kernel requires.
	var optics := FileAccess.get_file_as_string(AIR_OPTICS)
	var cloud := FileAccess.get_file_as_string(CLOUD_UV)
	_shader_apply = _compile(rd, "#version 450\n" + optics + "\n" + cloud + "\n" + APPLY_BODY)
	if not _shader_sample.is_valid() or not _shader_finalize.is_valid() or not _shader_apply.is_valid():
		_status = "a shader failed to compile — see the errors above"
		return
	# **The sampler the map is read through**, created once: repeat because the map wraps in `u`, linear because
	# `cloud_map_uv()` can land between texels.
	var state := RDSamplerState.new()
	state.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT
	state.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	state.min_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	state.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	_sampler = rd.sampler_create(state)
	# **A binding the shader declares must always exist.** With no map in hand the fog is off, but the set still needs
	# something in slot 2 or the frame fails validation — a one-texel white image is the cheapest honest answer.
	var blank := PackedByteArray([255, 255, 255, 255])
	var blank_format := RDTextureFormat.new()
	blank_format.format = RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM
	blank_format.width = 1
	blank_format.height = 1
	blank_format.depth = 1
	blank_format.array_layers = 1
	blank_format.mipmaps = 1
	blank_format.texture_type = RenderingDevice.TEXTURE_TYPE_2D
	# **A texture needs usage bits or the device refuses it** — "No usage bits specified (at least one is needed)".
	blank_format.usage_bits = (
		RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
	)
	_blank = rd.texture_create(blank_format, RDTextureView.new(), [blank])
	_pipeline_sample = rd.compute_pipeline_create(_shader_sample)
	_pipeline_finalize = rd.compute_pipeline_create(_shader_finalize)
	_pipeline_apply = rd.compute_pipeline_create(_shader_apply)
	# 2 floats per sample; 4 for the state (a `vec4`, so its alignment is never in question).
	_partials = rd.storage_buffer_create(SAMPLE_COUNT * 8)
	# **Seeded at zero, which the finalize shader reads as "no previous frame" and snaps on.** That is
	# the same choice `StoichonExposure.snap_to` makes at startup: the first frame is already right
	# rather than easing into right.
	_state = rd.storage_buffer_create(16, PackedFloat32Array([0.0, 0.0, 0.0, 0.0]).to_byte_array())
	_built = true
	_status = "ready"


## GLSL compiled from a **source string**, so no `.glsl` file and no import step is involved.
##
## **No `#[compute]` marker.** That is Godot's file convention — `RDShaderFile` strips it before glslang
## sees the source — and a string handed straight to the compiler gets no such treatment: glslang then
## reports *"0:2: '#': invalid directive"* and `#version` has to be the first line.
func _compile(rd: RenderingDevice, source: String) -> RID:
	var shader_source := RDShaderSource.new()
	shader_source.language = RenderingDevice.SHADER_LANGUAGE_GLSL
	shader_source.source_compute = source
	var spirv := rd.shader_compile_spirv_from_source(shader_source)
	# `get_stage_compile_error` returns the **message**, not an `Error`: empty means it compiled.
	var error := spirv.get_stage_compile_error(RenderingDevice.SHADER_STAGE_COMPUTE)
	if not error.is_empty():
		push_error("StoichonExposurePass: compute shader did not compile — %s" % error)
		return RID()
	return rd.shader_create_from_spirv(spirv)


# --- the pass ---------------------------------------------------------------------------------------

func _render_callback(_callback_type: int, render_data: RenderData) -> void:
	var rd := RenderingServer.get_rendering_device()
	var buffers := render_data.get_render_scene_buffers()
	if rd == null or buffers == null:
		_status = "no RenderingDevice or no render buffers"
		return
	if not _built:
		_build(rd)
	if not _built:
		return

	var color: RID = buffers.get_color_texture()
	if not color.is_valid():
		_status = "no colour texture"
		return
	var size := Vector2(buffers.get_internal_size())
	if size.x < 1.0 or size.y < 1.0:
		return

	# The three uniform sets are rebuilt each frame rather than cached: the colour texture's RID can
	# change with the render target, and a stale set is a wrong frame rather than an error. **Rebuilt, and
	# freed at the end of this callback** — see the note there; forgetting the free is a RID leak per frame. The second
	# argument says which bindings are **storage buffers** rather than images — the colour image is an
	# image, the partials and the state are buffers, and getting that wrong is a validation error naming
	# the binding and the set.
	var sample_set := _uniform_set(rd, _shader_sample, [color, _partials], [false, true])
	var finalize_set := _uniform_set(rd, _shader_finalize, [_partials, _state], [true, true])
	# **Three bindings for the apply kernel**: the frame, the exposure state, and the cloud map the fog's density is
	# read from. The third is a sampler-with-texture, which `_uniform_set()` cannot express — hence its own builder.
	var apply_set := _apply_set(rd, color)
	if not sample_set.is_valid() or not finalize_set.is_valid() or not apply_set.is_valid():
		_status = "a uniform set could not be built"
		# **Whatever was built still has to go back.** The early return is the failure path, which is exactly
		# where a leak is easiest to leave: an allocator that is already short is the one place it gets worse.
		for built in [sample_set, finalize_set, apply_set]:
			if (built as RID).is_valid():
				rd.free_rid(built)
		return

	var list := rd.compute_list_begin()
	rd.compute_list_bind_compute_pipeline(list, _pipeline_sample)
	rd.compute_list_bind_uniform_set(list, sample_set, 0)
	rd.compute_list_set_push_constant(list, PackedFloat32Array([
		size.x, size.y, float(SAMPLES_X), float(SAMPLES_Y),
		StoichonExposureMeter.CAP, StoichonExposureMeter.SIGMA,
		1.0 / StoichonRadiance.GAIN, 0.0,
	]).to_byte_array(), 32)
	# One workgroup per cell: the shader's local size *is* the grid, so the dispatch is one group wide and
	# tall and each invocation owns exactly one cell of the frame.
	rd.compute_list_dispatch(list, SAMPLES_X / 32, SAMPLES_Y / 18, 1)
	# **A barrier between the dispatches**, because the second reads what the first wrote and Godot does
	# not insert one inside a compute list.
	rd.compute_list_add_barrier(list)
	rd.compute_list_bind_compute_pipeline(list, _pipeline_finalize)
	rd.compute_list_bind_uniform_set(list, finalize_set, 0)
	rd.compute_list_set_push_constant(list, PackedFloat32Array([
		float(SAMPLE_COUNT), StoichonExposureMeter.TARGET_AVERAGE,
		StoichonExposure.MIN_MULTIPLIER, max_multiplier,
		adaptation_rate, frame_delta, 0.0, 0.0,
	]).to_byte_array(), 32)
	rd.compute_list_dispatch(list, 1, 1, 1)
	rd.compute_list_add_barrier(list)
	rd.compute_list_bind_compute_pipeline(list, _pipeline_apply)
	rd.compute_list_bind_uniform_set(list, apply_set, 0)
	var rayleigh: Vector3 = _air.rayleigh
	var absorption: Vector3 = _air.absorption
	rd.compute_list_set_push_constant(list, PackedFloat32Array([
		size.x, size.y, 1.0 / StoichonRadiance.GAIN, _fog.w,
		_fog.x, _fog.y, _fog.z, _air.cos_elevation,
		_eye.x, _eye.y, _eye.z, _layer.x,
		_layer.y, 0.0, 0.0, 0.0,
		rayleigh.x, rayleigh.y, rayleigh.z, _air.rayleigh_height,
		absorption.x, absorption.y, absorption.z, _air.mie,
		_air.mie_height, _air.altitude, _air.radius, 0.0,
	]).to_byte_array(), 112)
	rd.compute_list_dispatch(
		list, ceili(size.x / float(BLOCK)), ceili(size.y / float(BLOCK)), 1
	)
	rd.compute_list_end()

	# **Free the three sets. They are the pass's only per-frame allocation, and not freeing them was a leak
	# of three RIDs a frame.** At 340 fps that is a thousand a second, and the engine's `UniformSet` allocator
	# runs out in about a minute — after which *"Element limit reached"* appears at `_allocate_rid`, the **2D**
	# renderer fails with *"Failed to create uniform set for batch"*, and the whole frame stops shading.
	# Evert flew four and a half minutes into exactly that, and it reads as a rendering crash rather than as a
	# leak, because the damage lands in a subsystem that has nothing to do with this pass.
	#
	# **Safe while the compute list is still in flight**: `RenderingDevice::free_rid` pushes the resource to
	# be disposed of when this frame index is next processed (*"means, it's safe to do it"*, RD source), which
	# is the same guarantee `StoichonCloudGpu` relies on when it frees a set straight after `sync()`.
	rd.free_rid(sample_set)
	rd.free_rid(finalize_set)
	rd.free_rid(apply_set)

	_status = "ready"


## **The apply kernel's own uniform set**, because one of its three bindings is a sampler with a texture and the
## generic builder cannot express that. An invalid map RID leaves the binding out rather than crashing the frame: the
## kernel only samples it when the fog is on, and the fog is off when there is no map.
func _apply_set(rd: RenderingDevice, color: RID) -> RID:
	var uniforms: Array[RDUniform] = []
	var image := RDUniform.new()
	image.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
	image.binding = 0
	image.add_id(color)
	uniforms.append(image)
	var state := RDUniform.new()
	state.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	state.binding = 1
	state.add_id(_state)
	uniforms.append(state)
	if _sampler.is_valid():
		var map := RDUniform.new()
		map.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
		map.binding = 2
		map.add_id(_sampler)
		map.add_id(_cover if _cover.is_valid() else _blank)
		uniforms.append(map)
	return rd.uniform_set_create(uniforms, _shader_apply, 0)


## A uniform set for one shader. `storage[i]` says whether entry `i` is a storage buffer rather than an
## image, since `RDUniform` needs the type up front and the two cannot be told apart from the RID.
func _uniform_set(rd: RenderingDevice, shader: RID, resources: Array, storage: Array) -> RID:
	var uniforms: Array[RDUniform] = []
	for i in resources.size():
		var uniform := RDUniform.new()
		uniform.uniform_type = (
			RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER if storage[i]
			else RenderingDevice.UNIFORM_TYPE_IMAGE
		)
		uniform.binding = i
		uniform.add_id(resources[i])
		uniforms.append(uniform)
	return rd.uniform_set_create(uniforms, shader, 0)
