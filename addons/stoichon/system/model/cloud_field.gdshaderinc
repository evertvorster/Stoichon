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
// `StoichonCloudField.SOFT_KNEE`
const float CLOUD_SOFT_KNEE = 0.85;
// **How hard the fine half erodes the base.** A look constant, and a *small* one on purpose: the field's usable
// range above its own percentile is narrow (0.11 on Earth's water deck), so anything that moves a texel near the
// threshold breaks the cloud, and the version that did not scale by `(1 − eddy)` did exactly that.
const float CLOUD_EROSION = 0.60;
// **How big the patches of character are, and how far either side of neutral they go.** Look constants: the operation
// (a slow mask on the excursion) is standard, these are what it is scaled to. The pair is symmetric by design — the
// asymmetry of the first version averaged the field's structure away.
const float CLOUD_PATCH_FEATURE = 6.0;
const float CLOUD_PATCH_RANGE = 0.6;
// **How much of the eddy is replaced by its ridged form.** 0 is blobs, 1 is nothing but veins; a half keeps the
// clouds' bodies and puts a filigree through and around them.
const float CLOUD_STRING = 0.25;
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
		noise.gain, noise.lacunarity, noise.bounding, footprint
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


// **THE DOMAIN IS WARPED BEFORE THE EDDIES ARE READ.** Evert, 2026-12-03: *"when really up close its smooth
// blobs. Clouds are fractal in nature, like whispy and clumping together."* A single fBm is smooth by construction
// — it is a sum of smooth blobs, and at close range that is exactly what it looks like. The standard answer (Inigo
// Quilez, *Domain warping*) is not a different noise but the same one read at a displaced position:
//
//     p' = p + warp_amount · (fbm(p + a), fbm(p + b), fbm(p + c)) − ½
//
// which is what makes a cloud look stirred rather than poured. **Three decorrelated reads of the SAME generator**,
// offset by a large constant, at a feature several times the eddies' — finer warping would just add small blobs
// back. Only the eddies are warped: the bands are the zonal jets, and bending those would be bending the planet's
// own circulation.
//
// **Cost: three fBm evaluations per bake texel**, and nothing at all per fragment — this lives in the field, which
// is baked once per (body, layer) and shared by the map, the shadow and the mesh sampling.
const float CLOUD_WARP_FEATURE = 4.0;
const float CLOUD_WARP_AMOUNT = 0.25;

vec3 cloud_warp(vec3 carried, float feature, CloudNoise noise, float footprint) {
	if (feature <= 0.0) {
		return carried;
	}
	float coarse_feature = feature * CLOUD_WARP_FEATURE;
	vec3 offset = vec3(
		cloud_eddy_at(carried + vec3(11.31, 0.0, 0.0), coarse_feature, noise, footprint),
		cloud_eddy_at(carried + vec3(0.0, 23.71, 0.0), coarse_feature, noise, footprint),
		cloud_eddy_at(carried + vec3(0.0, 0.0, 37.13), coarse_feature, noise, footprint)
	) - 0.5;
	return normalize(carried + offset * CLOUD_WARP_AMOUNT);
}


// **`StoichonCloudField.intensity_at()`**, in the order the physics puts it: carry the sample with the
// eddies, read the bands at the carried position so an arm can drag cloud across a lane, and read the
// eddies at the carried position too so the texture inside the arm is the arm's own. The fine half is
// sampled at the **still** direction, which is what lets detail sit still while the shapes swirl.
//
// `has_fine` is the C++'s `fine != null`: a caller with one generator gets no high half, not a quiet one.
float cloud_intensity_from(
	vec3 unit, vec3 carried, CloudField field, CloudNoise coarse, bool has_coarse, CloudNoise fine,
	bool has_fine, float footprint
) {
	float envelope = field.mix_value + (1.0 - field.mix_value) * cloud_bands_at(
		carried, field.cells, field.ratio, field.phase, field.meander);
	if (!has_coarse || field.mix_value <= 0.0) {
		return envelope;
	}
	// The eddies read the WARPED carry; the fine half reads the still direction, as it always has.
	float eddy = cloud_eddy_at(
		cloud_warp(carried, field.feature, coarse, footprint), field.feature, coarse, footprint
	);
	// **THE PATCH MASK: some regions are big clean cloud, others are shredded.** Evert, 2026-12-03: *"something
	// that bothers me is the noise's uniformity. It needs to be both patchy in large ways and superfine in other
	// ways."* One fBm everywhere gives every region the same character — the field is uniform in *scale*, not in
	// value, and that is the uniformity that reads.
	//
	// So a much slower fBm scales the eddy's EXCURSION about its own mean: where the mask is 0 the eddy sits at
	// 0.5 and the envelope is all there is (a smooth, solid cloud), and where it is 1 the eddies are at full
	// strength. `PATCH_FLOOR` keeps a little structure everywhere, so a "quiet" region is a smooth cloud rather
	// than a painted flat.
	//
	// **Decorrelated from the eddies themselves** by a large offset in the same generator, as the warp's three
	// reads are: reading the same field at a bigger feature would give patches shaped like the clouds.
	// **`blotch`, not `patch`**: `patch` is a RESERVED WORD in Vulkan GLSL (the tessellation stage), so the kernel
	// refused to compile with `unexpected PATCH` — and only `tests/gpu_check.sh` catches that, because the field is
	// compiled through a `RenderingDevice` and `shader_check.sh` never sees it.
	float blotch = cloud_eddy_at(
		carried + vec3(51.7, 0.0, 68.3), field.feature * CLOUD_PATCH_FEATURE, coarse, footprint
	);
	// **Mean-NEUTRAL about 1.0, and that is a correction.** `mix(0.15, 1.0, blotch)` averages 0.575, so every region
	// lost 40% of its structure and the whole field got SMOOTHER — Evert, 2026-12-03: *"On a large scale the clouds
	// now looks too smooth and wrong, too."* A patch mask has to give structure somewhere to take it away elsewhere:
	// `1 ± PATCH_RANGE` averages exactly 1, so some regions are shredded beyond what they were and others are calm,
	// and the field as a whole keeps the character it had.
	eddy = 0.5 + (eddy - 0.5) * (1.0 + (blotch - 0.5) * 2.0 * CLOUD_PATCH_RANGE);
	float detail = 0.0;
	if (has_fine) {
		detail = cloud_eddy_at(unit, field.feature, fine, footprint) - 0.5;
		// **In PATCHES, not everywhere.** The fine half used to be added at one strength across the whole body,
		// which is the other half of "the noise is uniform": every region had the same grain. Scaling it by the
		// patch mask gives some regions a fine grain and leaves others smooth — Evert, 2026-12-03: *"It needs to be
		// both patchy in large ways and superfine in other ways."*
		eddy = clamp(eddy + detail * CLOUD_FINE_SHARE * blotch, 0.0, 1.0);
		// **EROSION, and it is scaled by how thin the cloud is here** (Inigo Quilez, *Clouds*: `f −= e·f₂`, the
		// base minus finer noise). A plain subtraction roughens everything at the same strength; multiplying by
		// `(1 − eddy)` makes it act where the field is already low — a cloud's edge and its gaps — and leave the
		// body of a cloud alone. Evert, 2026-12-03: *"There absolutely should be big clouds, but the edges should
		// be a little noisy."* This is the operation that can do that and the amplitude-adding that could not:
		// what was tried on the deck shader moved whole texels across the threshold, where erosion only breaks
		// the ones already near it.
		eddy = clamp(eddy - CLOUD_EROSION * (1.0 - eddy) * detail, 0.0, 1.0);
	}
	// **STRINGY.** Evert, 2026-12-03: *"Also... more stringy?"* Ridged noise is `1 − |n|` with `n` centred on
	// zero — which puts a ridge along every place the field CROSSES its own mean, so blobs become veins. It is the
	// same generator read the same way; only the shape of the answer changes.
	//
	// **ADDED, not substituted** — and that is a correction the coverage test found: substituting a share of the
	// ridged form halves the field's SPREAD (the transform reflects everything about 0.5 back toward it), so the
	// percentiles crowd and "asking for 25% coverage gives 34.6%, threshold 0.992". A zero-mean ridge added on top
	// keeps the distribution where the ramp gain, the coverage percentile and the light budget were calibrated, and
	// puts the veins where the patch mask says they belong.
	// **SUBTRACTIVE, so the veins are clear lanes rather than added lumps.** Adding a ridge pushes texels into the
	// ceiling, where a percentile cannot separate them from each other — the coverage test says so: "asking for 25%
	// gives 29.2%, threshold 0.953". Cutting them out instead is both the safe direction and the truer picture: the
	// strings a cloud shows are the CLEAR lanes between streets of cloud, not brighter cloud.
	eddy = clamp(eddy - (1.0 - abs(2.0 * eddy - 1.0)) * CLOUD_STRING * blotch, 0.0, 1.0);
	return cloud_soft_ceiling(envelope * (1.0 - field.mix_value + field.mix_value * eddy * 2.0));
}


float cloud_intensity_at(
	vec3 direction, CloudField field, CloudNoise coarse, bool has_coarse, CloudNoise fine, bool has_fine,
	int count
) {
	// The exact path: compute the flow here. This is what a bake uses, and it is the reference the cached flow is
	// checked against — `tests/test_cloud_gpu.gd` compares the two texel for texel.
	return cloud_intensity_from(
		normalize(direction), cloud_advect(normalize(direction), count),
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
