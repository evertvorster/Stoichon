// **The cloud field, as GLSL** — the GPU twin of `StoichonCloudField.intensity_at()`, and the reason it
// takes plain numbers rather than a `Morphology`.
//
// This file is not a `Shader`: it is read as TEXT, prepended with `#version 450` and a compute `main()`,
// and compiled through `RenderingDevice.shader_compile_spirv_from_source()`. That is why it carries no
// `#version`, no layout qualifiers and no entry point — and why the file is a `.gdshaderinc`, which is
// what tells Godot not to try to compile it on its own.
//
// **The noise is not here.** `fnl_os2s3`/`fnl_fbm3` and their tables live in `noise.gdshaderinc`, one home
// for two consumers: a compute source string gets no preprocessor, so `StoichonCloudGpu._source()`
// concatenates that file in front of this one. A copy here as well would be a second noise that agrees
// until the day it does not.
//
// ## The CPU path is the reference, and it stays
//
// `StoichonCloudField.bake()` is not going away: it is the headless test surface for a
// visually-significant thing, and the thing this file is checked against. `tests/test_cloud_gpu.gd`
// bakes the same small map through both and compares byte for byte, so a divergence here is a test
// failure rather than a picture nobody can explain.

// ===== THE FIELD =====================================================================================
//
// From here down this is `StoichonCloudField`, mirrored. The constants are duplicated by hand and the
// test is what keeps them honest: `tests/test_cloud_gpu.gd` bakes through both paths and compares. The
// comment on each says what the GDScript constant is.

const float CLOUD_PI = 3.141592653589793;
const float CLOUD_TAU = 6.283185307179586;
// `StoichonCloudField.EDDY_STRETCH`
const float CLOUD_EDDY_STRETCH = 3.0;
// `StoichonCloudField.MEANDER_SECOND`, `MEANDER_SECOND_SHARE`
const float CLOUD_MEANDER_SECOND = 0.618;
const float CLOUD_MEANDER_SECOND_SHARE = 0.6;
// `StoichonCloudField.FINE_SHARE`
const float CLOUD_FINE_SHARE = 0.55;
// **The two ends of the fine half's grain**, as multiples of the coarse feature — `StoichonCloudField.FINE_COARSE`
// and `FINE_FINE`. Read at a modulated size, the fine band stops being one texture everywhere.
const float CLOUD_FINE_COARSE = 3.0;
const float CLOUD_FINE_FINE = 0.7;
// `StoichonCloudField.SOFT_KNEE`
const float CLOUD_SOFT_KNEE = 0.85;
// **How big the patches of character are** — a multiple of the layer's own eddy feature, so a patch spans four times
// the structure inside it. Evert, 2026-12-03: *"the frequency between smooth and grainy is way, way too high"*, at 6.
const float CLOUD_PATCH_FEATURE = 24.0;
// **How coarse and how fine a patch may be**, as a multiple of the layer's own eddy feature: a patch at
// `CLOUD_PATCH_COARSE` has features three times the authored size, one at `CLOUD_PATCH_FINE` somewhat finer. Both
// ends still hold structure, which is the point — see the patch block in `cloud_intensity_from()`.
const float CLOUD_PATCH_COARSE = 3.0;
const float CLOUD_PATCH_FINE = 0.7;
// `StoichonCloudField.VORTEX_BUDGET` — a cross-language invariant, like `cell_of` in the star
// catalogue: the runner refuses a stack larger than this rather than quietly dropping vortices.
const int CLOUD_VORTEX_MAX = 96;

// The four derived numbers `StoichonCloudField.intensity_at()` now takes as scalars.
struct CloudField {
	float mix_value;
	float cells;
	float ratio;
	float feature;
	float phase;
	float meander;
};

// The generator's parameters, from `noise_for()` / `fine_for()`.
struct CloudNoise {
	int seed;
	float frequency;
	int octaves;
	float gain;
	float lacunarity;
	float bounding;
};


// `StoichonCloudModel.condensation_favouring()`: 0 at sinking air, 1 at rising, one cosine per cell.
float cloud_condensation_favouring(float latitude, float cells) {
	if (cells <= 0.0) {
		return 1.0;
	}
	float span = (CLOUD_PI * 0.5) / cells;
	float turn = CLOUD_PI * abs(latitude) / span;
	return (1.0 + cos(turn)) * 0.5;
}


// `StoichonCloudField._harmonics()`: one whole wavenumber's meander profile — two integer waves, the second
// offset so they do not line up. Only whole waves close round a planet, which is a physical constraint and
// not a tidy-up: the seam test is what found it, twice.
//
// **`abs(second - wavenumber) < 0.5` is GDScript's `is_equal_approx` written by hand** — GLSL has no such
// function, and `0.5` is the nearest-integer boundary the two spellings share. `tests/test_cloud_gpu.gd` is what
// keeps them agreeing; this is logic rather than a constant, so it is the parity test's job and not a comment's.
float cloud_harmonics(float wavenumber, float longitude, float phase) {
	float second = max(1.0, round(wavenumber * CLOUD_MEANDER_SECOND));
	if (abs(second - wavenumber) < 0.5) {
		second += 1.0;
	}
	return sin(wavenumber * longitude + phase)
		+ CLOUD_MEANDER_SECOND_SHARE * sin(second * longitude + phase * 1.7);
}


// `StoichonCloudField.bands_at()`: the bands, with the meander that makes them weather rather than a valance.
float cloud_bands_at(vec3 direction, float cells, float ratio, float phase, float meander) {
	float latitude = asin(clamp(direction.y, -1.0, 1.0));
	if (cells <= 0.0) {
		return 1.0;
	}
	if (ratio <= 0.0 || meander <= 0.0) {
		return cloud_condensation_favouring(latitude, cells);
	}
	float longitude = atan(direction.z, direction.x);
	float band_width = (CLOUD_PI * 0.5) / cells;
	// **Two whole waves blended by the fractional part** — see `StoichonCloudField.meander_offset`, which this
	// mirrors. Rounding to one wave was a step function of latitude (a line across the belts, and identical
	// meander profiles between thresholds); both harmonics must be integers or the field does not close.
	float derived = max(cos(latitude), 0.0) / ratio;
	if (derived <= 0.0) {
		return cloud_condensation_favouring(latitude, cells);
	}
	float low = max(1.0, floor(derived));
	float share = clamp(derived - floor(derived), 0.0, 1.0);
	float amplitude = meander * band_width / (1.0 + CLOUD_MEANDER_SECOND_SHARE);
	float offset = amplitude * mix(
		cloud_harmonics(low, longitude, phase), cloud_harmonics(low + 1.0, longitude, phase), share);
	return cloud_condensation_favouring(latitude + offset, cells);
}


// **The eddy stack lives in WORKGROUP memory, and the kernel stages it there.** Every texel in a thread's
// work needs all 96 vortices, so an `std430` read per texel per vortex is ~3 GB of buffer traffic for one
// 8192x4096 map — and it measured as **82% of the kernel's cost** (5.65 ns/texel, against 1.01 with the
// stack bypassed). A dozen lines in the kernel load it once per 64-texel tile instead.
//
// `shared` is compute-only, so **this include is now compute-only too** — which it always was in practice:
// nothing else compiles it.
shared vec4 cloud_centres[CLOUD_VORTEX_MAX];
shared vec4 cloud_twists[CLOUD_VORTEX_MAX];


// `StoichonCloudField.advect()`: the tangential turn each vortex applies, summed over the stack. A turn
// and not a push — a translation can wave a field but never spiral it.
//
// `cloud_centres` carries the centre in `xyz` and `1 - cos(reach)` in `w`; `cloud_twists` carries the
// radians in `x`. Two arrays rather than one struct array because that is what an `std430` buffer of
// `vec4`s is, and it keeps every entry 16-byte aligned — the staging loop in the kernel copies one into
// the other unchanged.
//
// **The arrays are globals rather than parameters**, and that is the point: an array parameter is passed
// by value, so passing the shared arrays in would copy 3 KB into private memory on every call and cost
// more than it saved.
vec3 cloud_advect(vec3 unit, int count) {
	vec3 twist = vec3(0.0);
	for (int index = 0; index < count; index++) {
		vec3 centre = cloud_centres[index].xyz;
		float falloff = 1.0 - (1.0 - dot(unit, centre)) / cloud_centres[index].w;
		if (falloff <= 0.0) {
			continue;
		}
		twist += cross(centre, unit) * (cloud_twists[index].x * falloff * falloff);
	}
	return normalize(unit + twist);
}


// `StoichonCloudField.eddy_at()`: the noise at a unit direction, 0 to 1 with its mean at a half, squeezed
// in the equatorial components so the features are stretched **east-west**. Dividing `y` instead made
// vertical fibre, which is the opposite of what a zonal jet does.
//
// **`footprint` is the angle one pixel spans, and `0.0` means no limit** — which is what a bake passes, because a bake's
// own raster is its resolution. A *drawing* caller passes its pixel and gets the eddies faded where they are finer than
// it can resolve; that is the band limit every mechanism here obeys, and it is what makes the field affordable to
// evaluate per pixel instead of caching it in a map.
float cloud_eddy_at(vec3 unit, float feature, CloudNoise noise, float footprint) {
	if (feature <= 0.0) {
		return 0.5;
	}
	vec3 stretched = normalize(vec3(
		unit.x / CLOUD_EDDY_STRETCH, unit.y, unit.z / CLOUD_EDDY_STRETCH));
	return (fnl_fbm3_banded(
		stretched / feature, noise.seed, noise.frequency, noise.octaves,
		noise.gain, noise.lacunarity, noise.bounding, footprint, 0.0, 0.0
	) + 1.0) * 0.5;
}


// `StoichonCloudField._soft_ceiling()`: below the knee nothing changes; above it the excess is mapped
// asymptotically into the rest of the range, so the top stays ordered instead of piling onto one value.
// A hard clamp was tried and broke the percentile threshold; normalising by `1 + mix` was tried and broke
// the light budget.
float cloud_soft_ceiling(float value) {
	if (value <= CLOUD_SOFT_KNEE) {
		return max(value, 0.0);
	}
	return CLOUD_SOFT_KNEE + (1.0 - CLOUD_SOFT_KNEE) * (
		1.0 - exp(-(value - CLOUD_SOFT_KNEE) / (1.0 - CLOUD_SOFT_KNEE)));
}


// **`StoichonCloudField.intensity_at()`**, in the order the physics puts it: carry the sample with the
// eddies, read the bands at the carried position so an arm can drag cloud across a lane, and read the
// eddies at the carried position too so the texture inside the arm is the arm's own. The fine half is
// sampled at the **still** direction, which is what lets detail sit still while the shapes swirl.
//
// `has_coarse` and `has_fine` are `StoichonCloudField.intensity_at()`'s `coarse != null` and `fine != null`: a
// caller with one generator gets no high half, not a quiet one.
float cloud_intensity_from(
	vec3 unit, vec3 carried, CloudField field, CloudNoise coarse, bool has_coarse, CloudNoise fine,
	bool has_fine, float footprint
) {
	float envelope = field.mix_value + (1.0 - field.mix_value) * cloud_bands_at(
		carried, field.cells, field.ratio, field.phase, field.meander);
	if (!has_coarse || field.mix_value <= 0.0) {
		return envelope;
	}
	// **THE PATCH MASK MOVES THE SCALE, not the strength.** Evert, 2026-12-03: *"it alternates between completely
	// smooth, and noisy. Is there no finer noise? Can't the noise be modulated into more coarse and more fine noise
	// rather than these two polar opposites?"* The first version scaled the eddy's EXCURSION, so a patch was either
	// shredded or flat — two opposites and nothing between. Reading the same generator at a **modulated feature
	// size** instead gives every patch structure, coarse in one place and finer in the next, which is one continuous
	// change of character rather than a switch.
	//
	// **`blotch`, not `patch`**: `patch` is a RESERVED WORD in Vulkan GLSL (the tessellation stage), so the kernel
	// refused to compile with `unexpected PATCH` — and only `tests/gpu_check.sh` catches that, because the field is
	// compiled through a `RenderingDevice` and `shader_check.sh` never sees it.
	//
	// **Decorrelated from the eddies by a large offset in the same generator**: reading the same field at a bigger
	// feature would give patches shaped like the clouds.
	//
	// **The offset is not unit length, and that is deliberate.** `cloud_eddy_at` documents `unit` as a direction;
	// this passes `carried + (51.7, 0, 68.3)`, which is not one. `StoichonCloudField.intensity_at()` does the same
	// thing, and `tests/test_cloud_gpu.gd` compares the two texel for texel — so *fixing* this on one side and not
	// the other breaks parity, and the test is why both are wrong in the same way.
	float blotch = cloud_eddy_at(
		carried + vec3(51.7, 0.0, 68.3), field.feature * CLOUD_PATCH_FEATURE, coarse, footprint
	);
	float patch_scale = mix(CLOUD_PATCH_COARSE, CLOUD_PATCH_FINE, blotch);
	float eddy = cloud_eddy_at(carried, field.feature * patch_scale, coarse, footprint);
	float detail = 0.0;
	if (has_fine) {
		// **The fine half's grain varies with the same mask the eddies' does** — it was one fixed band at
		// `FINE_FREQUENCY`, the same size everywhere, which is the uniformity. Evert, 2026-12-04: *"I have been
		// complaining about the noise being uniform. make it less uniform."*
		float grain = mix(CLOUD_FINE_COARSE, CLOUD_FINE_FINE, blotch);
		detail = cloud_eddy_at(unit, field.feature * grain, fine, footprint) - 0.5;
		eddy = clamp(eddy + detail * CLOUD_FINE_SHARE, 0.0, 1.0);
	}
	return cloud_soft_ceiling(envelope * (1.0 - field.mix_value + field.mix_value * eddy * 2.0));
}


float cloud_intensity_at(
	vec3 direction, CloudField field, CloudNoise coarse, bool has_coarse, CloudNoise fine, bool has_fine,
	int count
) {
	// The exact path: compute the flow here. This is what a bake uses, and it is the reference the cached flow is
	// checked against — `tests/test_cloud_gpu.gd` compares the two texel for texel.
	vec3 unit = normalize(direction);
	return cloud_intensity_from(
		unit, cloud_advect(unit, count),
		field, coarse, has_coarse, fine, has_fine, 0.0
	);
}


// **The same field, with the flow SUPPLIED** — the carried direction, already advected.
//
// This is the split that makes the field affordable per pixel, and it is a split by *scale*, not an approximation:
//
// - **the flow is smooth.** Its finest structure is the smallest vortex's reach — about 9° of arc — so it does not
//   need the pixel, and it does not depend on the layer's coverage, albedo or optical depth. Baked once per body it is
//   a 512-texel map that is never refined, which is why the deck can stop carrying a coverage map that refines.
// - **the texture needs the pixel.** The bands are closed form and the eddies are noise; both are what change when the
//   eye comes close, and both are band-limited by `footprint`.
//
// **`footprint` is the drawing caller's pixel angle, and `0.0` means no limit.** A bake passes 0 so the statistics it
// measures are the field's own — the percentiles the colour and the opacity are fitted to must not depend on what some
// frame happened to resolve.
