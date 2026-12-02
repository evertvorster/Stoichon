class_name StoichonAtmospherePass
extends CompositorEffect
## **THIS PASS DRAWS THE FOG, AND NOTHING ELSE. The air march was deleted on 2026-11-30.**
##
## The air is `air_shell.gdshader` — one shell per band, worn by the body, clipped at the frame's depth by the
## rasteriser's own buffer instead of by a post-transparent pass (2026-11-02, the third answer after the shell and
## the skybox and neither of those). The march that used to run here was already unreachable behind
## `MARCHES_DECK = false`, and `atmosphere/unified` deleted the same march a day earlier: a second copy of a
## mechanism nothing draws is the thing this project keeps paying for, so it is gone from `main` too.
##
## **What runs is the fog** — the medium at the eye, keyed to the deck's base and its own thickness, which a
## per-pixel shell cannot express because it is what the camera is *sitting in* rather than a segment on a ray.
## Evert, 2026-11-03: *"Can we re-enable fog? We disabled it for reasons when doing the layered atmosphere shaders."*
## So the pass went back into the compositor for that alone, ahead of the exposure pass so the metre weighs the veil.
## `main.gd::_update_fog` feeds it, `blend = 1`, and the only numbers it uses are the deck's own (`params.deck`,
## `deck_radiance`, the cover map and the camera's altitude through the layer).
##
## **What is still dead and deliberately still here**: the depth clip and its `inverse_projection`. It ends the
## column at the real surface for a march that no longer runs, and it still decides which pixels are handed back
## before the fog — so removing it is a behaviour change, and therefore a flight's decision rather than a
## deletion's. The 68-float parameter block's air slots are read by nothing for the same reason they cannot be
## dropped: the block's layout is the GDScript's marshalling, and moving it is interface surgery. Both are named
## here so the next reader knows the dead weight is counted rather than forgotten.
##
## The paragraphs below are the record of the march that was removed, kept because each one is a rule that cost a
## flight to learn and several still bind what is left.
##
## **What the air became.**
##
## Evert, 2026-10-18: *"the atmosphere should be visible from outer space, so when a planet fills the
## screen, we'll be marching the entire thing with the cloud layer in it."* — and the answer, once the shells
## landed on 2026-11-02, was a shell per band on the body rather than a march over the frame.
##
## ## Why a pass and not a shell
##
## The shell that drew the air until then could never shade the air in front of the planet's disk, because
## the geometry that would carry those pixels is *behind* the planet and loses the depth test. A pass owns
## every pixel, so the air is shaded wherever the ray passes through it: over the disk from space, around
## the limb, and from inside as the sky.
##
## **The clouds went out of this file on 2026-10-18 and came back on 2026-10-21**, and the interval is worth
## knowing because it is why the deck is drawn as it is. Every version of them written here first was wrong
## (an opaque deck can only show its thresholded silhouette, and nothing had proved it was translucent), so
## they were rebuilt from a clean slate as a volume of their own. What returned is a **segment**: the ray is
## walked front to back — haze, air, deck, air — with the boundaries from `StoichonCloudBand.spans()`, which
## is what makes looking up from *below* a deck correct. **Measured at the 2026-10-18 baseline: 340 fps in
## flight**; the deck in the march took it to 90, and that is the cost each rung has to earn back. The march,
## its segment functions and `StoichonCloudBand.spans()`'s transcription with it are deleted — the law is still
## in `StoichonCloudBand`, computed headlessly and tested, which is where it belongs.
##
## ## The composite
##
##     out = colour * transmittance + in_scatter * sun_intensity
##
## which is the same expression the surface shader was approximating on its own, per material, with the
## air's own numbers. **When this pass is on, those materials must not apply air of their own** —
## one integral, one place. For the fog, `in_scatter` is the deck's own radiance and the transmittance is
## `1 - share`.
##
## ## The rules this file has to obey, all of them learned in this project
##
## - It runs at `POST_TRANSPARENT` and **before** the exposure pass, so the meter measures the final frame.
## - The ground is the **frame's depth buffer**, unprojected — not the analytic sphere. See the ground clip in
##   the shader's `main` for why that became necessary on 2026-11-01. **It is now dead weight kept on purpose**
##   (see the header): its only live effect is the early return it shares with the air test.
##   The sphere is still the fallback when no depth texture is available.
## - The colour texture is a storage image written **in place**: one dispatch, no copy, no read-back.
## - The shader is compiled from a **source string**, so `#version` is the first line and there is no
##   `#[compute]` marker — that is Godot's file convention and glslang rejects it in a string.
## - Everything is **view space**: GLSL floats have ~7 digits, so a world coordinate of 1.5e11 m cannot be
##   subtracted here. GDScript computes the offsets in double and hands over small numbers.
## - No `sample`, `filter`, `input` or `output` as identifiers: `sample` is a reserved word in Vulkan GLSL.
##
## ## Cost, and the rejection that bounds it
##
## A shell costs only where the body's disc is; this costs the frame it is told to cover. So the first
## thing the shader does is test the ray against the atmosphere's sphere and **hand the pixel back
## untouched** when it misses. Empty space costs one dot product and a sqrt.

## **The step budget went with the march.** `I_STEPS = 16` and `J_STEPS = 8` were the shader's, and two GDScript
## constants claiming the same numbers were dead the moment the shader took them over — editing them changed
## nothing in the picture, which is worse than having no constant at all. Both are now deleted with the march
## they sized; the fog has no step budget.

const BLOCK := 8

var _built := false
var _status := "not built"
## **How many frames this pass has drawn**, which is the one number that tells a pass that is not
## dispatched at all from a pass that draws nothing: zero after a flight means it never ran.
var frames := 0
## **How many per-frame uniform sets are alive**, which must return to zero: the set is rebuilt each frame
## because the colour texture's RID can change with the render target, and a set that is created and not
## freed is a RID gone from the frame device's allocator. Reported at teardown rather than watched, so the
## cost is one integer and the check costs nothing per frame.
var _sets_live := 0

var _shader: RID
var _pipeline: RID
var _params: RID
## **The sampler and the fallback texel.** A combined image sampler needs both, and the set is rebuilt every
## frame because the deck's map is replaced when it refines — so a texture that is not there yet has to be a
## real one, not a null RID. This is the same class of trap as the per-frame uniform set: an invalid id in a
## set fails the whole dispatch, and the failure looks like "the pass drew nothing".
var _sampler: RID
## **A sampler for the DEPTH buffer**, which is not filterable: nearest/nearest and no repeat, or the
## device rejects the set.
var _depth_sampler: RID
## **The fallback depth**: one texel of 0.0, which reverse-Z means FAR. Used when a frame has no depth
## texture — a fallback of 1.0 would read as the near plane and clip every ray at the eye.
var _far_depth: RID
var _white: ImageTexture
## The deck's map for this frame, or null when the near regime is not live — the callback turns it into a
## uniform id and falls back to `_white` so the set is always complete.
var _deck_texture: Texture2D
## **How opaque the map's relative reading means** — the fog's only free number, hot from `fog.gain`. Everything
## else in the fog is a consequence: the amount is the cloud map's reading at the camera, and the ramp is full at
## the deck's base and zero at its top because those are where the geometry puts them.
var fog_gain := 2.0

## The per-frame numbers, in the order the shader's `Params` block declares them. Written as one buffer
## update rather than as push constants, because a push-constant block is only 128 bytes.
##
##    0..3   eye_offset          4..7   sun_direction       8..11  rayleigh
##   12..15  absorption          16..19 mie                20..23  frame (size, tan)
##   24..27  radii (planet, atmosphere top, deck top, deck weight)
##   28..31  deck  (base radius, extinction 1/m, threshold, full column height)
##   32..35  deck radiance (xyz)
##   36..47  view -> deck model space, as three vec4 columns
##   48..51  the camera in the deck's model space — what the fog samples by
##   52..67  the inverse projection — depth to a view-space distance (see the march's ground clip)
##
## **The deck is ONE layer, the top one, and that is a named limit rather than an oversight.** The near
## regime is only live inside or just under the top deck, where a lower deck is seen through the gaps of the
## one above it — so the stack belongs in the rung after this one, with a sampler array and a per-deck loop.
## Until then a body with two decks (Jupiter, Saturn) draws its near regime as its top deck alone, and the
## shell still draws both from above.
var _values := PackedFloat32Array()
const PARAM_FLOATS := 68


func _init() -> void:
	effect_callback_type = CompositorEffect.EFFECT_CALLBACK_TYPE_POST_TRANSPARENT
	# The pass reads the frame and writes it back, so the resolved colour has to be there for it.
	access_resolved_color = true
	_values.resize(PARAM_FLOATS)


func _notification(what: int) -> void:
	if what != NOTIFICATION_PREDELETE or not _built:
		return
	# **A per-frame allocation that is not per-frame freed is the bug this pass had**, and it is worth
	# shouting about rather than leaving as a slow death: one set a frame exhausts the frame device's RID
	# allocator in about fifteen minutes of flight, and the errors appear in *other* passes — the exposure
	# pass first, then the 2D renderer, which is where Evert saw it (2026-10-20). Fixing it took a minute;
	# finding it took two flights, because the traceback named victims.
	if _sets_live != 0:
		printerr(
			"ERROR: StoichonAtmospherePass: %d uniform set(s) never freed — a per-frame set must be freed "
			% _sets_live
			+ "per frame, or the RID allocator fills and an unrelated pass fails"
		)
	var rd := RenderingServer.get_rendering_device()
	if rd != null:
		for rid in [_pipeline, _shader, _params, _sampler, _depth_sampler, _far_depth]:
			if (rid as RID).is_valid():
				rd.free_rid(rid)


## **Everything the frame needs, handed over in the camera's own view space.**
##
## Computed in GDScript because that is where `double` is: the offsets are metres between two quantities of
## ~1e6-1e11 m, and doing that subtraction in the shader would lose the answer.
##
## `body` is the atmosphere being looked through — or `null` for none, which zeroes the parameters so the
## shader takes its exit on the first instruction.
func prepare(
	camera: Camera3D, body_centre_world: Vector3, planet_radius: float, atmosphere_radius: float,
	sun_direction_world: Vector3, air: Dictionary, blend: float, deck: Dictionary = {}
) -> void:
	if camera == null:
		blend = 0.0
	# **The interpolated camera**, for the reason `main.gd` gives for every transform it reads: this runs once per
	# drawn frame and `global_transform` is only accurate to the physics tick, so a rotating camera would hand the
	# fog a view from the previous tick — a veil that flickers with the turn rather than with the scene.
	var view := camera.get_global_transform_interpolated()
	# **The EYE relative to the body's centre**, not the other way round — the march's sphere test takes the
	# ray's origin and a sphere centred on the origin, so this is the vector from the body to the camera.
	# Getting it backwards marches away from the planet: the density is zero, the transmittance stays 1 and
	# the frame comes back unchanged, which looks exactly like a pass that draws nothing.
	#
	# `w = 0` for a direction: it rotates without translating, so no astronomical coordinate is ever
	# subtracted inside the shader.
	var eye_offset := view.basis.inverse() * (view.origin - body_centre_world)
	var sun_direction := view.basis.inverse() * sun_direction_world
	_values.fill(0.0)
	_values[0] = eye_offset.x
	_values[1] = eye_offset.y
	_values[2] = eye_offset.z
	_values[4] = sun_direction.x
	_values[5] = sun_direction.y
	_values[6] = sun_direction.z
	var rayleigh: Vector3 = air.get("rayleigh", Vector3.ZERO)
	_values[8] = rayleigh.x
	_values[9] = rayleigh.y
	_values[10] = rayleigh.z
	_values[11] = float(air.get("rayleigh_scale_height", 1.0))
	var absorption: Vector3 = air.get("absorption", Vector3.ZERO)
	_values[12] = absorption.x
	_values[13] = absorption.y
	_values[14] = absorption.z
	_values[16] = float(air.get("mie", 0.0))
	_values[17] = float(air.get("mie_scale_height", 1.0))
	_values[18] = float(air.get("mie_anisotropy", 0.758))
	_values[19] = float(air.get("sun_intensity", 0.0))
	# The frame block is finished in the callback, where the render target's size is known; the vertical
	# half-angle and the on/off are per-frame facts here.
	_values[22] = tan(deg_to_rad(camera.fov * 0.5))
	# **The inverse projection, so a DEPTH can become a distance.** The march has to stop at the real surface
	# (`see the ground clip in `march`), and the only route in is the frame's depth buffer. Rather than re-derive
	# Godot's reverse-Z convention inside a compute shader, unproject: `inv_proj * (ndc.xy, depth, 1)` gives the
	# surface's VIEW-space position, and the eye is the origin there, so its length is the distance along the ray.
	# Convention-free by construction — whatever the projection did, this undoes.
	var inverse: Projection = camera.get_camera_projection().inverse()
	_values[52] = inverse.x.x
	_values[53] = inverse.x.y
	_values[54] = inverse.x.z
	_values[55] = inverse.x.w
	_values[56] = inverse.y.x
	_values[57] = inverse.y.y
	_values[58] = inverse.y.z
	_values[59] = inverse.y.w
	_values[60] = inverse.z.x
	_values[61] = inverse.z.y
	_values[62] = inverse.z.z
	_values[63] = inverse.z.w
	_values[64] = inverse.w.x
	_values[65] = inverse.w.y
	_values[66] = inverse.w.z
	_values[67] = inverse.w.w
	_values[23] = 0.0 if atmosphere_radius <= planet_radius else clampf(blend, 0.0, 1.0)
	# No air means no march: the shader exits on the blend test before anything else is read.
	_values[24] = planet_radius
	_values[25] = atmosphere_radius
	# **The deck, as one slab on the same ray.** The weight is the handover and it is the exact complement of
	# the one the shell applies — 1 below the base, 0 at the top, `smoothstep` across the slab's own
	# thickness — so between them the deck is drawn once and never twice. Both sides derive the fade from the
	# deck's own two radii, so there is no constant to keep in step.
	#
	# **A deck with no map is no deck here.** The publish only hands over once a texture exists, and a bake
	# that is still in flight leaves the shell drawing on its own — a refinement lands *over* the coarse
	# thing and never instead of it.
	if not deck.is_empty():
		var base_radius: float = deck.get("base_radius", 0.0)
		var top_radius: float = deck.get("top_radius", 0.0)
		var texture: Texture2D = deck.get("texture", null)
		if texture != null and top_radius > base_radius:
			var eye_radius := (view.origin - body_centre_world).length()
			_values[26] = top_radius
			_values[27] = 1.0 - smoothstep(base_radius, top_radius, eye_radius)
			_values[28] = base_radius
			_values[29] = float(deck.get("extinction", 0.0))
			_values[30] = float(deck.get("threshold", 0.0))
			_values[31] = float(deck.get("column_height", 0.0))
			var radiance: Vector3 = deck.get("radiance", Vector3.ZERO)
			_values[32] = radiance.x
			_values[33] = radiance.y
			_values[34] = radiance.z
			# The fog's gain, beside the colour it scales — a radiance has no fourth channel.
			_values[35] = fog_gain
			# **View space to the deck's own model space**, done here because a `Basis` is double and a mat3 in
			# the shader is not. The map is body-fixed — it is the same one the mesh samples — so a march that
			# ignored the body's rotation would draw a different cloud from the one the shell draws.
			var body_basis: Basis = deck.get("basis", Basis.IDENTITY)
			var to_model := body_basis.inverse() * view.basis
			for column in 3:
				var axis := to_model[column]
				_values[36 + column * 4] = axis.x
				_values[37 + column * 4] = axis.y
				_values[38 + column * 4] = axis.z
			var eye_model: Vector3 = deck.get("eye_model", Vector3.ZERO)
			_values[48] = eye_model.x
			_values[49] = eye_model.y
			_values[50] = eye_model.z
			# The map's width, which is what turns a step's length in metres into a level of its pyramid.
			_values[51] = float(deck.get("width", 0))
			# Kept for the uniform set, which is built in the callback where the frame's RIDs are known.
			_deck_texture = texture
	else:
		_deck_texture = null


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
	# **A frame with the volume off costs nothing at all**: no dispatch, no uniform set, the frame is left
	# exactly as it was drawn.
	if _values[23] <= 0.0:
		_status = "off"
		return
	var color: RID = buffers.get_color_texture()
	if not color.is_valid():
		_status = "no colour texture"
		return
	var size := Vector2(buffers.get_internal_size())
	if size.x < 1.0 or size.y < 1.0:
		return
	# The render target's size, which is `FRAGCOORD`'s and not the window's — the same distinction the
	# star field had to learn.
	_values[20] = size.x
	_values[21] = size.y
	_status = "ready"

	if frames == 0:
		# The numbers the handover depends on, printed once — a pass that quietly hands nothing over looks
		# exactly like a shader that is right, and this is the cheapest way not to be fooled.
		# **Whether the ground clip got a depth texture at all** — the one thing that can silently make this pass
		# draw air through terrain again, and it cannot be seen in a picture (a pass with no depth looks like a pass
		# that is working). The fallback is a far texel, so the failure mode is "the old behaviour" rather than black.
		var depth_res: RID = buffers.get_depth_texture(false)
		StoichonDebug.say("ATMO: size=%s radii=(%.0f, %.0f, %.0f) blend=%.1f deck_weight=%.2f deck_ext=%.5f depth=%s"
			% [size, _values[24], _values[25], _values[26], _values[23], _values[27], _values[29],
				"yes" if depth_res.is_valid() else "NO — the march cannot see the ground"])
	# **The frame's depth texture**, which is where the real surface is. `msaa = false` because the pass reads the
	# resolved frame.
	var frame_set := _uniform_set(rd, [color, _params, buffers.get_depth_texture(false)])
	if not frame_set.is_valid():
		_status = "the uniform set could not be built"
		return
	_sets_live += 1
	rd.buffer_update(_params, 0, PARAM_FLOATS * 4, _values.to_byte_array())
	var list := rd.compute_list_begin()
	rd.compute_list_bind_compute_pipeline(list, _pipeline)
	rd.compute_list_bind_uniform_set(list, frame_set, 0)
	rd.compute_list_dispatch(
		list, ceili(size.x / float(BLOCK)), ceili(size.y / float(BLOCK)), 1
	)
	rd.compute_list_end()
	# **Freed here, and this is not tidiness.** The set is per frame — the colour texture's RID can change
	# with the render target — and `free_rid` is safe while the compute list is still in flight: the device
	# pushes everything so it is disposed of when this frame index is processed next
	# (`rendering_device.cpp`). The exposure pass and `StoichonCloudGpu` rely on exactly the same guarantee;
	# this pass was the one place that created a set and never freed it.
	rd.free_rid(frame_set)
	_sets_live -= 1
	frames += 1


func _uniform_set(rd: RenderingDevice, resources: Array) -> RID:
	var uniforms: Array[RDUniform] = []
	var color_uniform := RDUniform.new()
	color_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
	color_uniform.binding = 0
	color_uniform.add_id(resources[0])
	uniforms.append(color_uniform)
	var params_uniform := RDUniform.new()
	params_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	params_uniform.binding = 1
	params_uniform.add_id(resources[1])
	uniforms.append(params_uniform)
	# **A combined image sampler takes the SAMPLER first and the texture second**, and both ids must be valid
	# or the whole set fails — which presents as a pass that drew nothing rather than as a binding error.
	# The deck's map may be absent on any given frame (no bake yet, or a body with no deck), so the fallback is
	# a real one-texel texture rather than a null RID; the shader never reads it, because a missing deck has
	# `radii.w = 0` and exits before the fetch.
	#
	# **And a `Texture2D`'s RID is NOT a `RenderingDevice` texture RID.** Feeding `get_rid()` straight in fails
	# the set with *"Texture (binding: 2, index 0) is not a valid texture"* — the server's RID and the device's
	# live in different spaces, and `RenderingServer.texture_get_rd_texture` is the bridge between them.
	var cover_uniform := RDUniform.new()
	cover_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
	cover_uniform.binding = 2
	cover_uniform.add_id(_sampler)
	cover_uniform.add_id(RenderingServer.texture_get_rd_texture(
		(_deck_texture if _deck_texture != null else _white).get_rid()
	))
	uniforms.append(cover_uniform)
	# **The frame's depth, for the march's ground clip.** Binding 3, sampler first and texture second, and the
	# fallback is a real texel rather than a null RID for the reason the cover binding records above: an invalid
	# id fails the whole set, which presents as a pass that drew nothing.
	var depth_uniform := RDUniform.new()
	depth_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
	depth_uniform.binding = 3
	depth_uniform.add_id(_depth_sampler)
	var depth: RID = resources[2] if resources.size() > 2 else RID()
	depth_uniform.add_id(depth if depth.is_valid() else _far_depth)
	uniforms.append(depth_uniform)
	return rd.uniform_set_create(uniforms, _shader, 0)


func _build(rd: RenderingDevice) -> void:
	_shader = _compile(rd, _source())
	if not _shader.is_valid():
		_status = "the compute shader did not compile — see the errors above"
		return
	_pipeline = rd.compute_pipeline_create(_shader)
	_params = rd.storage_buffer_create(PARAM_FLOATS * 4)
	# Linear filtering and repeat on `u`: the map's seam is `u = 1.0` exactly, and a clamped sampler picks the
	# wrong edge there — the same reason `body_deck.gdshader` declares `repeat_enable`.
	var state := RDSamplerState.new()
	state.min_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	state.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	# Linear between levels too: the deck march asks for a level by number, and nearest-mip stepping shows.
	state.mip_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	state.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT
	state.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	_sampler = rd.sampler_create(state)
	# **Depths are not filterable**, so this sampler is nearest/nearest with no repeat — a linear one fails the
	# uniform set rather than reading something approximate.
	var depth_state := RDSamplerState.new()
	depth_state.min_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
	depth_state.mag_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
	depth_state.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	depth_state.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	_depth_sampler = rd.sampler_create(depth_state)
	# **One texel of 0.0 — which reverse-Z reads as FAR.** The fallback matters more than it looks: a frame with
	# no depth texture must not clip the air at all, and a fallback of 1.0 would read as the NEAR plane and clip
	# every ray at the eye, which is a black sky rather than an obvious error.
	var far_format := RDTextureFormat.new()
	far_format.format = RenderingDevice.DATA_FORMAT_R32_SFLOAT
	far_format.width = 1
	far_format.height = 1
	far_format.depth = 1
	far_format.array_layers = 1
	far_format.mipmaps = 1
	far_format.texture_type = RenderingDevice.TEXTURE_TYPE_2D
	far_format.usage_bits = (
		RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
	)
	_far_depth = rd.texture_create(far_format, RDTextureView.new(), [PackedByteArray([0, 0, 0, 0])])
	var white := Image.create(1, 1, false, Image.FORMAT_L8)
	white.fill(Color.WHITE)
	_white = ImageTexture.create_from_image(white)
	_built = true
	_status = "ready"


func _compile(rd: RenderingDevice, source: String) -> RID:
	var shader_source := RDShaderSource.new()
	shader_source.language = RenderingDevice.SHADER_LANGUAGE_GLSL
	shader_source.source_compute = source
	var spirv := rd.shader_compile_spirv_from_source(shader_source)
	var error := spirv.get_stage_compile_error(RenderingDevice.SHADER_STAGE_COMPUTE)
	if not error.is_empty():
		push_error("StoichonAtmospherePass: compute shader did not compile — %s" % error)
		return RID()
	return rd.shader_create_from_spirv(spirv)


## The compute source. **A source string gets no preprocessor**, so there is nothing to `#include`: `#version`
## has to be the first thing glslang sees. When the cloud volume returns it will need the noise include
## concatenated in front, exactly as `StoichonCloudGpu._source()` does for the field.
func _source() -> String:
	return "#version 450\n" + SOURCE


## **The compute source: the fog, and the rejected test in front of it.** It carries the air sphere's rejection, the
## datum and depth clips that decide which pixels are handed back, and then one texture read and one composite.
## **Rye Terrell's `glsl-atmosphere` (wwwtyro.net, Unlicense) is where the deleted march's units came from** — it is
## no longer code in here, and the note stays because the numbers in `prepare()` are still its numbers.
const SOURCE := """layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(rgba16f, set = 0, binding = 0) uniform image2D color_image;
layout(std430, set = 0, binding = 1) buffer Params {
	vec4 eye_offset;      // the body's centre relative to the eye, VIEW space, metres
	vec4 sun_direction;   // VIEW space, unit
	vec4 rayleigh;        // xyz 1/m, w scale height in metres
	vec4 absorption;      // xyz 1/m
	vec4 mie;             // x coefficient, y scale height, z anisotropy, w sun intensity
	vec4 frame;           // xy render size, z tan(fov/2), w blend 0..1
	vec4 radii;           // x planet, y atmosphere top, z deck top, w deck weight 0..1
	vec4 deck;            // x base radius, y extinction 1/m, z threshold, w full column height
	vec4 deck_radiance;   // rgb the fog's colour (the deck's drawn brightness); w the fog's gain
	mat3 to_model;        // view space -> the deck's own model space, column-major
	vec4 eye_model;       // xyz the camera in the deck's model space; w the map's width in texels
	mat4 inverse_projection;  // depth -> a view-space position, so a distance (see the ground clip)
} params;
// **The deck's baked map, sampled the way the mesh samples it.** Binding 2 is always present; a frame with
// no deck carries `radii.w = 0` and never reads it.
layout(set = 0, binding = 2) uniform sampler2D cover;
// **The frame's depth** — where the real surface is, which the analytic sphere below is not. Sampled, not read
// as an image: a depth attachment is not a storage image, and P1 measured that sampling is the only route in.
layout(set = 0, binding = 3) uniform sampler2D depth_buffer;

const float PI_F = 3.141592653589793;
const float TAU_F = 6.283185307179586;
// **The exact inverse of `StoichonCloudField.bake`** — and of `body_deck.gdshader`'s own `cloud_map_uv`, so
// the slab samples the same texel the mesh does. Bands land mirrored or a hemisphere out if this drifts.
vec2 cloud_map_uv(vec3 p) {
	return vec2(0.5 + atan(p.z, p.x) / TAU_F, 0.5 - asin(clamp(p.y, -1.0, 1.0)) / PI_F);
}
// A miss is signalled with x > y, and `x` is POSITIVE — so a hit must be proved, never inferred from a
// sign. Same sentinel and same lesson as the shell's shader.
vec2 ray_sphere(vec3 origin, vec3 direction, float radius) {
	float b = 2.0 * dot(direction, origin);
	float c = dot(origin, origin) - (radius * radius);
	float d = (b * b) - 4.0 * c;
	if (d < 0.0) {
		return vec2(1e5, -1e5);
	}
	return vec2((-b - sqrt(d)) * 0.5, (-b + sqrt(d)) * 0.5);
}

void main() {
	ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
	if (pixel.x >= int(params.frame.x) || pixel.y >= int(params.frame.y)) {
		return;
	}
	if (params.frame.w <= 0.0) {
		return;
	}
	vec4 here = imageLoad(color_image, pixel);

	// The ray for this pixel, in view space: the camera is the origin and looks down -Z.
	vec2 uv = (vec2(pixel) + vec2(0.5)) / params.frame.xy;
	float tan_y = params.frame.z;
	float tan_x = tan_y * params.frame.x / params.frame.y;
	vec2 ndc = vec2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
	vec3 ray = normalize(vec3(ndc.x * tan_x, ndc.y * tan_y, -1.0));
	vec3 eye = params.eye_offset.xyz;

	// **REJECTION FIRST.** A ray that misses the air is the common case in an empty sky and must cost a few
	// instructions, not a march.
	vec2 span = ray_sphere(eye, ray, params.radii.y);
	if (span.x > span.y) {
		return;
	}


	float start = max(span.x, 0.0);
	float end = span.y;
	// **The DATUM sphere** — the level every altitude in this engine measures from, and NOT where the ground is any
	// more. It is still the right answer for a body whose surface has not been translated, and it is the fallback
	// when no depth is available.
	vec2 planet_span = ray_sphere(eye, ray, params.radii.x);
	if (planet_span.x <= planet_span.y && planet_span.x > 0.0) {
		end = min(end, planet_span.x);
	}

	// ===== THE REAL SURFACE, FROM THE FRAME'S DEPTH ============================================
	//
	// **The air must stop where the ground does, and since 2026-11-01 the ground is geometry.** A ridge stands up to
	// 1.6 km above the datum, so along a grazing ray the real surface is NEARER than the sphere above and this march
	// was integrating air *through the mountain* — which reads as haze drawn over distant hills. Evert, 2026-11-01:
	// *"mountains in the distance should not have the atmosphere behind them be drawn over them."*
	//
	// **The route in is the depth buffer, sampled** (a depth attachment is not a storage image). The distance comes
	// from unprojecting rather than from a reverse-Z formula: `inv_proj * (ndc.xy, depth, 1)` is the surface's view
	// position, and the eye is the view origin, so its length is the distance along the ray. A cleared pixel is
	// `0.0` — reverse-Z FAR — so empty sky clips nothing.
	//
	// **THE CLOUD WRITES DEPTH TOO, and that is what broke both earlier attempts at this.** Clipping blindly at the
	// depth buffer deletes the air behind every cloud. What makes the two distinguishable is that the deck's shell is
	// at an ANALYTIC radius: its distance along this ray is `ray_sphere` at the base, so a sampled depth within half
	// the slab's own thickness of that is the cloud and must not clip. Anything else nearer than the sphere is
	// opaque ground.
	vec2 pixel_uv = (vec2(gl_GlobalInvocationID.xy) + 0.5) / max(params.frame.xy, vec2(1.0));
	float scene_depth = texture(depth_buffer, pixel_uv).r;
	// **SKY PIXELS ARE NOT THIS PASS'S ANY MORE.** The air beyond the nearest drawn surface is drawn by
	// the sky shader, which is behind all geometry; this pass draws the air in FRONT of that surface. If
	// both drew the whole column the sky would be doubled, so the depth's empty pixels are handed over.
	// Evert, 2026-11-01: *"if you are outside of the atmosphere looking in, it behaves a certain way, and
	// when you are in the atmosphere looking out, it behaves in another"* — one pass drawing both halves
	// after the frame is why: every part of the air landed in front of whatever had been drawn.
	{
		vec4 unprojected = params.inverse_projection * vec4(pixel_uv * 2.0 - 1.0, scene_depth, 1.0);
		float surface_distance = length(unprojected.xyz / max(abs(unprojected.w), 1.0e-9));
		// **No exception for clouds.** The pass stops at whatever is nearest, cloud or ground, because
		// everything beyond it is the sky shader's — including the air behind a translucent deck, which is
		// exactly what it used to lose. That exception was the black fade.
		if (surface_distance > 0.0 && surface_distance < end) {
			end = surface_distance;
		}
	}

	if (end <= start) {
		return;
	}

	vec3 T = vec3(1.0);
	vec3 L = vec3(0.0);

	// **THE FOG AT THE EYE: the texture says how much, the layer's own thickness says how far up.**
	//
	// Evert, 2026-10-21: *"We are approximating based on the refined texture, and scaling based on distance between
	// the top and the bottom of the cloud layer."* — so there is no optics here and no optical depth. Two numbers
	// from things that already exist:
	//
	//   the texture at the CAMERA    how cloudy this patch is, 0..1
	//   altitude above the BASE      over the layer's own thickness, so full at the top and nothing at the bottom
	//
	// Multiply them and that share is the fog, thickest at the base and thinning to nothing at the top.
	float eye_altitude = length(eye) - params.deck.x;
	if (params.radii.w > 0.0 && eye_altitude > 0.0) {
		float eye_field = texture(cover, cloud_map_uv(normalize(params.eye_model.xyz))).r;
		// **The strength is the TEXTURE, not a remapped share of it.** Evert, 2026-10-21: *"for the strength we
		// should just sample the texture before albedo or color or any attenuation is applied."* It was
		// `(field - threshold) / (1 - threshold)` — a reading that is 0 at the coverage threshold and only 1 at the
		// brightest texel the map can hold, so a patch the eye calls solid arrived as 0.5-0.7 before the gain. The
		// field enters directly now; coverage decides only WHETHER there is cloud, using the same smoothstep span
		// the deck's own alpha uses, so clear air stays clear.
		//
		// Nothing of the deck's albedo, palette or `ramp_gain` is anywhere in this number — those belong to the
		// deck's DRAWN brightness, which is a different quantity, and they were already not in it. What was
		// attenuating the fog was the remap.
		// **NOT the deck's DRAWING threshold.** `params.deck.z` is the coverage percentile — the value above which
		// a texel is drawn as cloud on the SHELL — and using it here makes the fog zero over most of the sky. It
		// is measured: on Earth's water deck the threshold is 0.890 and the map reads **0.796** at an eye in the
		// middle of the slab, so `covered` was exactly 0 and the fog drew nothing in cloud (2026-12-02,
		// `tests/test_cloud_decks.gd` asserts the amount now). A medium's opacity is the density it sits in, so
		// the gate belongs well below the silhouette's: below `FOG_GATE` of it there is no fog, and from there the
		// field enters directly.
		const float FOG_GATE = 0.5;
		float covered = smoothstep(params.deck.z * FOG_GATE, 1.0, eye_field);
		float strength = clamp(eye_field * params.deck_radiance.w, 0.0, 1.0) * covered;
		// **Thickest at the BASE, thinning as you climb**, full strength the instant you enter. The ramp's two ends
		// are geometry: 1 at the deck's base, 0 at its top, so nothing has to be gated and there is no step at
		// either end.
		float share = strength * (1.0 - clamp(eye_altitude / max(params.deck.w, 1.0), 0.0, 1.0));
		L += T * params.deck_radiance.rgb * share;
		T *= 1.0 - share;
	}

	// **One composite.** What is behind the fog is dimmed by it and what it scatters is added; the air itself is
	// the shells' business, above this pass.
	vec3 color = mix(here.rgb, T * here.rgb + L, params.frame.w);
	// **Not clamped to 1.0**: this writes linear HDR and the tonemap downstream decides what is white.
	imageStore(color_image, pixel, vec4(color, here.a));
}
"""
