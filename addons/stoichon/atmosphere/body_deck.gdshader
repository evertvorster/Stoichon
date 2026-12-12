shader_type spatial;
// **`cull_disabled` is not a detail, it is the whole of "a deck seen from underneath".** A spherical shell
// shows FRONT faces from outside and BACK faces from inside, so Godot's default `cull_back` draws the deck
// from above and **deletes it from below** — the mesh is there, the map is there, and there is nothing to
// rasterise. That is exactly the fault Evert reported twice and photographed: drawn at 4.7 km from above,
// absent at 696 m from below. The line was designed, written down in this file's own reasoning, and then
// left out of the file — so every version of this shader until 2026-10-20 had it missing.
//
// `blend_mix` because a deck occludes rather than adds (the air adds; a cloud is something you look *at*),
// `depth_draw_always` because it writes depth where it has cloud and `discard`s where it has none — which is
// what lets the air pass end its march at the first thing drawn — and `specular_disabled` because a cloud's
// highlight is not a specular lobe.
render_mode blend_mix, cull_disabled, depth_draw_always, specular_disabled;

// **The far regime's cloud: a baked coverage map on a shell, with its thickness as shading.**
//
// A deck is the body's own patch mesh, scaled — not a second mesh and not a second walk — so its triangles
// are the planet's by construction and the two cannot disagree about where the surface is. What is drawn
// here is a picture of a field that was already computed: `StoichonCloudField` baked it, `StoichonCloudMaps`
// measured its percentile threshold and its mean exceedance, and this shader's whole job is to place the map
// on the sphere, turn it into a slab, and let the air pass dim it.
//
// ---------------------------------------------------------------- THE MAPPING
//
// **This must be the exact inverse of `StoichonCloudField.bake`, or the bands land mirrored or off by a
// hemisphere** — a bug that reads as bad geography rather than as an error. The bake walks
// `longitude = (u − 0.5)·TAU`, `latitude = PI/2 − v·PI`, and builds
// `direction = (cos lat cos lon, sin lat, cos lat sin lon)`; so:
//
//     u = 0.5 + atan2(z, x) / TAU
//     v = 0.5 - asin(y) / PI
//
// with `v = 0` the north pole, which is the map's top row. **The two are one fact in two languages.**
//
// `repeat_enable` on `u` is deliberate: at `u = 1.0` exactly, which the seam produces, a clamped sampler
// would pick the wrong edge.
uniform sampler2D cover : filter_linear_mipmap, repeat_enable;
// **The map's width**, which is what turns its uv rectangle into its own texel size — the quantity the reconstruction
// is measured in. Published with the map, so a refinement moves both together.
uniform int cover_width = 512;

// Where the layer's coverage puts the threshold, as a percentile of the map — from
// `StoichonCloudMaps.threshold_for()`, so the drawn coverage is the one that was asked for.
uniform float threshold : hint_range(0.0, 1.0) = 0.0;
// The width of a cloud's edge, in field units. One number drives the coverage and nothing else: the deck has
// no separate alpha channel, because a cloud's boundary being soft and being thin are the same fact.
uniform float softness : hint_range(0.001, 0.5) = 0.05;
// ===== THE SECOND BAND SCALE, AND ONLY A HAZE HAS ONE ==============================
//
// **Jupiter bands twice**: the fine cream and brown bands are the circulation cells, and the broad diffuse WHITE
// zones cover several of them at once (Evert, 2026-10-17, again 2026-11-03: *"I was expecting a third deck with
// white bands in it"*). The white is a **layer**, not a change to the band term — a diffuse, low-tau veil whose
// opacity varies over a broad latitude envelope.
//
// So the envelope is here, on the veil's own material, and `envelope_lobes = 0` is every ordinary deck: the field
// keeps ONE scale. `envelope_lobes` is how many broad cells a hemisphere holds (`cells / BROAD_DIVISOR`), and the
// shape is the same cosine-per-cell the circulation uses, counted over several of them.
uniform float envelope_lobes : hint_range(0.0, 64.0) = 0.0;
// The multiplier in a broad BELT, 0..1 — 1.0 would make the second scale invisible, 0 erases the veil there.
uniform float envelope_floor : hint_range(0.0, 1.0) = 1.0;
// From the body's own seed, so two bodies' zones are not in the same places.
uniform float envelope_phase = 0.0;

// **For a deck with no map to threshold.** A `FEATURELESS` body has no map because there is no noise to bake,
// and a uniform field cannot express partial *area* coverage — every texel would land on the same side of
// the threshold. So the coverage comes in here and the result is a veil, which is the honest picture of a
// hazy world rather than an absent one. 1.0 on a mapped deck.
uniform float veil : hint_range(0.0, 1.0) = 1.0;
// **How much of this layer's optical depth the deck is responsible for this frame** — 1 until a local volume takes
// the cloud over, then ramping to 0 as that volume ramps in. **It scales the TAU and not the alpha**, and the
// difference is not cosmetic: `1 − (1 − e^{−τ})(1 − w)` is not `1 − e^{−τ(1−w)}`, so an alpha weight crushes the
// depth instead of transferring it — measured, a slab at T 0.05 read 0.28 transmissive half-way through the handover,
// which is a hole in an opaque cloud. With the weight on the tau, the deck keeps `τ·(1−w)` and the volume takes
// `τ·w`, and the two transmittances multiply back to exactly the slab's.
//
// **Called `tau_share` and not `fade` because of a compile error, not a preference**: `noise.gdshaderinc`'s
// `fnl_fbm3` declares a LOCAL named `fade`, and GLSL puts locals and globals in one namespace — an included file can
// shadow a uniform out of existence. `cloud_uv.gdshaderinc` carries the same trap for `threshold`/`softness`.
uniform float tau_share : hint_range(0.0, 1.0) = 1.0;
// **Linear, and already scaled to the deck's own albedo by the host** — the hue only. The reflectance is
// `ramp_gain`, because what a texel draws is `ALBEDO * ALPHA` and the mean of that has to be the calibrated
// albedo. See `ramp_gain`.
uniform vec3 cloud_color = vec3(1.0);

// **One reflectance, as near white as the light budget allows.** Thin cloud is *both* less reflective and
// more transparent, so the variation lives in the alpha and the brightness does not have to vary:
//
//     ALPHA  = covered * veil * thickness          (or the slab law below)
//     ALBEDO = cloud_color * ramp_gain
//
// and the host sets `ramp_gain = target / mean(thickness)` from the map's own measured distribution, so the
// deck's average drawn reflectance is the calibrated albedo exactly and the field's *shape* can only
// redistribute the whiteness. Measured when this was last built: 0.419 over the area, 0.746 at the tops.
uniform float ramp_gain : hint_range(0.0, 1.0) = 1.0;

// **The layer's optical depth at full thickness, or 0 to keep the ramp path.** With a tau the deck is drawn
// as a slab: `ALPHA = 1 − exp(−tau · thickness / mu)` with `mu` the view cosine, so the same cloud is
// *thicker at the limb* because the line of sight through it is longer. That is the difference between a
// deck that is transparent because a number said so and one that is transparent because it is thin.
// **The OPTICAL DEPTH changes law; the ALBEDO does not** — `ramp_gain` multiplies the radiance on both paths,
// so a calibrated mean reflectance is drawn either way. The two branches are alternatives in opacity, not in
// brightness.
// **The vertical optical depth of a full column**, from the host — `StoichonSystemScene._deck_tau_full`. The
// shader multiplies it by the thickness it samples, so opacity and the base's transmittance are the same law
// from the same texel.
uniform float tau_full = 0.0;
// A GUESS: the light a base shows that did not come straight through, standing in for the multiple scattering
// inside the slab that nothing here models — enough that a thick cloud reads as the underside of a cloud rather
// than as a hole. Settled by a multiple-scattering term.
const float UNDERSIDE_FLOOR = 0.12;
// **THE RAGGEDNESS THE MAP CANNOT HOLD.** The map is 8,192 texels wide at most — 4.9 km on Earth — so the edge of a
// cloud a few hundred metres from the eye is an arc between two texels, however much structure the bake has. This
// adds detail *finer than the map*: `EDGE_START` octaves above its texel's own frequency (2^3 is ~600 m on Earth,
// then 300 and 150), each faded by the pixel footprint so nothing is finer than a pixel and nothing survives at
// distance.
//
// **It acts ONLY on the transition band.** That is the difference between this and the version that broke the
// clouds into fragments (Evert: *"the clouds are completely broken up... There absolutely should be big clouds,
// but the edges should be a little noisy"*): a cloud's body is nowhere near `threshold`, so `edge_band` is 0 there
// and the interior cannot be touched. What moves is where the level set crosses — which is what an edge is.
//
// **A RIPPLE, not a wobble of the whole cloud** — Evert, 2026-12-03: *"If you think of the noise as sine waves, the
// clouds are huge amplitude waves, and we would like to keep that. What we want is to perturb the surface with
// ripples."* The first version used `EDGE_GAIN 2.0`, i.e. an amplitude of twice `softness` — a fifth of the whole
// band above the threshold — and it cut channels straight through cloud bodies, leaving small clouds where big ones
// were. **The big structure is the map's and must not be moved; only the surface may be rippled**, so the amplitude
// is a quarter of the edge's own width and the octaves are finer than before:
//
//   `EDGE_GAIN · softness` is ±0.0125 of the field on Earth, a tenth of the 0.11 band — a ripple on the crossing
//   rather than a new field, and it displaces the level set by roughly a tenth of the edge's own width.
//
// **Half again, twice over** — Evert, 2026-12-03: *"even less amplitude, and visible from a little further away"*,
// then *"You can do the same again."* The amplitude is a sixteenth of the edge's width now (±0.003 on Earth, a
// thirty-eighth of the band), and the octaves start one step coarser again: a coarser ripple is the one that survives
// at distance, because the band limit kills a wavelength as soon as the pixel is bigger than it.
const int EDGE_START = 2;
const int EDGE_OCTAVES = 2;
const float EDGE_WIDTH = 1.0;
const float EDGE_GAIN = 0.0625;

// ===== THE SLAB, AND ITS TWO SIDES ==================================================
//
// **A shell has no thickness, so its thickness is a place to SAMPLE from instead of a volume to march.**
// The layer's base is a derived condensation level and its top is `base + thickness`, so both radii are
// real and the shader can ask what the same eye ray sees at each:
//
//   * eye above the top  — sample at the shell: the TOPS, lit by the star;
//   * eye below the base — sample where the ray crosses the BASE sphere, which is genuine parallax of
//                          thickness rather than a fudge, and light the fragment by what got THROUGH the
//                          slab;
//   * eye inside it      — everything is cloud, because it is.
//

// ===== THE BASE'S LIGHT =============================================================
//
// **What "lit from behind" is, mathematically** — `Cloud Decks Plan` §D6, and the law itself is
// `StoichonCloudBand.two_flux`, `henyey_greenstein` and `sky_radiance`, tested headlessly. The shader carries
// the arithmetic, as it does for the band laws.
//
// A cloud scatters conservatively, so its two faces are **complements**: `R(tau) + T(tau) = 1`. The top's
// reflectance saturates while the base's transmittance falls to nothing, at the same tau — which is why one
// texture serves both faces, and why the thick centres darken by exactly the amount the tops whiten.
//
// **No light of its own, deliberately, and the plumbing for one is gone (2026-10-21).** This shader drew a base's
// radiance for a while — the sky's Rayleigh/Mie single-scatter in closed form, a sunward lobe, the cloud's own
// multiply-scattered grey — and every version of it needed an input the model does not carry. The last of it was
// written every frame and read by nothing once the base became the pass's cross-section, so it is deleted rather
// than left as an unread uniform. The arithmetic survives in `StoichonCloudBand` (`two_flux`,
// `henyey_greenstein`, `sky_radiance`), tested, as the route back if droplet size and absorption ever exist.
// The eye's offset from the body's centre, **in top radii and in model space** — divided on the host, where
// the numbers are doubles. Its length picks which of the three cases above this fragment is in.
uniform vec3 eye_local = vec3(0.0, 0.0, 2.0);
// **The same eye, in METRES**, for the near fade only. `eye_local` is in base radii, so near the eye it is
// ~1.0002 and its difference to a fragment is a subtraction of two numbers agreeing to six digits — the
// cancellation this project has paid for before. Here the eye and the fragment are both ~6.4e6 m and their
// difference is the hundreds of metres the fade is measured in, which float32 resolves to about a metre.
uniform vec3 u_eye_metres = vec3(0.0, 0.0, 6.5e6);
// **How far the near fade reaches, in metres** — how see-through this layer actually is, derived by the host as
// `thickness / tau` and bounded, NOT a constant: a thin cirrus stays visible from kilometres away while a dense
// ammonia deck goes transparent within a few hundred. Zero means no fade at all, which is what a haze wants (it
// has no thickness to be inside of).
uniform float near_range = 1.0e9;
// **The edge detail's own seed**, from the layer index, so a stack does not draw the same ragged edge twice.
uniform int edge_seed = 0;
// The body's own radius, in metres. **Declared here and not in the star include**, because the land and the
// sea already declare it and a uniform declared twice in one program is a redefinition error — the same trap
// the archive's air include recorded. It is what places a cloud's own horizon (`star_transmission`) and the
// air column above it.
uniform float planet_radius = 1.0;
// **The origin the vertices are measured from**, which is what turns `VERTEX` into a direction: the mesh is the
// GROUND's lattice, in metres from a near-eye point, so `VERTEX + patch_origin` is this fragment's offset from the
// body's centre. Published with the transform it belongs to, so the two cannot describe different builds.
//
// **At zero the two agree**, which is the honest default: a missed publish then draws a deck whose directions are its
// own model-space positions — wrong by the origin, and visible rather than silent, because a deck that sampled the
// wrong directions would show the map sliding as it is rebuilt.
uniform vec3 patch_origin = vec3(0.0);

// ===== THE DETAIL BELOW THE MAP, AND WHY THERE IS NONE =================================
//
// **The map is a sample of a field that is still a formula**, and the obvious next step is to read that formula
// beneath the map's own resolution: 8,192 wide is 4.9 km a texel on Earth, so from low altitude the visible cap is a
// hundred texels of flat colour.
//
// **It was built on 2026-12-03 and taken out the same day.** Three octaves of the same FastNoiseLite, band-limited
// by the pixel footprint — the right machinery, and it broke the clouds apart. The reason is arithmetic: the map's
// usable range here is not 0..1 but `threshold..1`, 0.11 wide on Earth, so the amplitude needed to move an edge at
// all is a large fraction of the width of the whole cloud, and the detail ends up deciding *whether* there is cloud
// rather than where its edge falls. Evert: *"the clouds are completely broken up. The noise amplitude is way too
// high. There absolutely should be big clouds, but the edges should be a little noisy."*
//
// So the detail is a *threshold* problem, not an amplitude one: what comes back has to move only texels already near
// the edge, and leave the body of a cloud untouched. The attempt is in the history (`6f758e3`) with its band-limit,
// which is the part that was right.

// **The sky's own radiance above this body, in the frame's currency** — `StoichonBodyRenderer.sky_reflection()`, the
// closed form of the air's single-scatter loop, published by `apply_air()` to every material a body wears. It is what a
// cloud is lit by when the star's own beam is grazing or set, and the `EMISSION` term at the end of `fragment()` is
// where it lands. Zero — the default — is an airless body, which has no sky to be lit by.
uniform vec3 sky_light = vec3(0.0);
// **The planetshine**: the direction to the body that lights this one's night side, and what it delivers — the frame's
// value of a white Lambertian under that illuminance, because a deck's reflectance is what multiplies it. Both written by
// `StoichonBodyRenderer.face_planetshine()`, when they change, and zero on a body with no neighbour. **The uniforms and the
// law are `star_transmission.gdshaderinc`'s**, so this file and the ground cannot come to disagree about the same moon.
// **The star, and what the air leaves of it.** A cloud is a reflector like the ground: the light that wakes it
// has crossed the air on the way in, and at the limb that path is thousands of kilometres long — so a cloud
// on the far side of a lit planet is dim and orange, never a bright spot. Evert, 2026-10-25: *"you should
// never see bright spots for these clouds from the far side of the planet."*
//
// **And the star's own occlusion above it**, which is what makes the light die at the horizon of the cloud's
// own altitude rather than at the ground's — a deck at 1.4 km stays lit 1.2° after the ground beside it has
// gone dark, and the transmittance is what decides how red it is while it does.
#include "res://addons/stoichon/render/star_transmission.gdshaderinc"
// **The coverage, reconstructed rather than interpolated** — shared with the ground shadow, so the shadow is the
// image of the same cloud.
// **The field's own generator, for the raggedness the MAP cannot hold.** See `EDGE_START`.
#include "res://addons/stoichon/system/model/noise.gdshaderinc"
#include "res://addons/stoichon/render/cloud_coverage.gdshaderinc"
// **The shared shadow law, for the sun's crossing of this same map.** Evert, 2026-11-03: *"One idea I had was to
// apply the shadow map the clouds make over the clouds from below… that might be a cheap trick to get the same
// effect?"* It is the right instinct and it is cheaper than a second expression: `deck_column_path()` already
// walks the star's ray to the crossing, reconstructs the coverage with the deck's own kernel and divides by the
// sun's zenith — so the base and the shadow on the water are the same cloud at the same texel, by construction.
//
// **`deck_transmittance()` is not used, and this is why**: it returns `exp(-x)·(1 + x)`, the BEAM/diffuse ratio
// struck for specular — it is above 1 for a thin slab, which is right for a reflection and wrong for a base.
// A base is a diffuse source, so what it shows is plain `exp(-x)`, monotone in tau.
#include "res://addons/stoichon/render/deck_shadow.gdshaderinc"

// **The offset from the body's centre, in PLANET RADII** — captured in `vertex()` because **`VERTEX` inside
// `fragment()` is in VIEW space**.
//
// **In radii rather than metres, and that is the precision.** The mesh is the ground's lattice, in metres from a
// near-eye origin, so a model position reaches 10^7 and a `float` varying resolves it at ~1 m — which is the size of a
// pixel up close, exactly where a footprint is measured. Divided by the radius it is a unit-magnitude vector at the
// surface, as the old unit sphere was: the varying keeps its resolution, and `fwidth` of it is already an angle.
varying vec3 local_position;
// **The same offset in metres**, for the near fade — see `u_eye_metres` for why the pair is worth two varyings.
varying vec3 v_metres;


void vertex() {
	local_position = (VERTEX + patch_origin) / max(planet_radius, 1.0);
	v_metres = VERTEX + patch_origin;
}


void fragment() {
	// **The direction, from the ground's own lattice origin.** The mesh is the surface's, in metres, so `VERTEX` alone
	// is an offset from a near-eye point rather than a direction — `patch_origin` is what turns it back into one, and
	// the `vertex()` stage is where that has to happen. Normalising a vector of length ~1 is exact.
	vec3 p = normalize(local_position);
	// **The deck's sphere is the only boundary this surface has**, since the node is scaled to its BASE — and which
	// side of it a fragment is on is `dot(p, to_eye)`, not the eye's radius. See the underside branch below.
	vec3 to_eye = normalize(eye_local - p);
	// **The far side of the shell is not drawn from outside it.** The walk's cap is the union of every layer's
	// horizon, widened by the air's top (`StoichonScenePatches.cover_angle`), so a deck's triangles exist out to
	// 10.3 deg while the deck's own visible cap is 4.5 — and `cull_disabled`, which the view from below requires,
	// rasterises their back faces. The ground hides them by DEPTH, and depth stops at the ground's silhouette; past
	// it a sightline leaves the planet and lands on the far side's base, lit by its own position where the sun is
	// up. Filling in the planet's own back half does not help — flown 2026-12-10, the picture did not change.
	// **`dot(p, to_eye)` is `p · eye − 1`**, positive only on the near side; the eye test is what keeps the view
	// from below, where every fragment is a back face and the whole band is worth drawing.
	if (dot(p, to_eye) < 0.0 && dot(eye_local, eye_local) > 1.0) {
		discard;
	}

	// **ONE SAMPLE, ON ONE SPHERE, ALWAYS** — and since 2026-10-21 that sphere is at the deck's BASE. Evert:
	// *"rather than put the split and render on the top part of the cloud shell, we put it at the bottom."* A
	// condensation level IS a level, so the base is geometrically true for every column at once, while the tops
	// vary and are not. From altitude the 1.6 km move is invisible in a 6,374 km radius; from underneath it is the
	// difference between the cloud's real underside and a sheet at the height of the tallest column in the map.
	//
	// So there is no base-sphere projection and no crossfade: **the mesh is a sphere at the deck's BASE** — the
	// node is scaled to it, and it is the only boundary this surface has — and the map is painted on it, which is
	// all this ever was. Above the deck you see the outside of that sphere;
	// below it you see the inside of the same sphere, which is why the pattern is mirrored and stretched toward
	// the horizon — the parallax a painted surface has, and no attempt is made to hide it.
	//
	// Two things went with the stripping: the base crossing (which displaced the sample to the slab's OTHER
	// face, and is how the deck came to be base-mapped from below) and the blend across the slab (which averaged
	// two decorrelated samplings into a featureless wash — visible as the smooth mid-slab frame). Both are in
	// the history if the mapping ever needs to be revisited; neither is here.
	// **One measurement of what a pixel spans**, used by the star's own occlusion: a star narrower than a pixel must
	// be drawn as the step it averages to, not sampled. The varying is in planet radii, so this is already the angle
	// the star include compares against — and the unit the map's own texel is measured in when the coverage edge is
	// reconstructed.
	float deck_footprint = length(fwidth(local_position));
	// **Reconstructed, not interpolated** — see `cloud_coverage.gdshaderinc`. The map is 2:1, so its texel is `(1/w, 2/w)`.
	vec2 cover_texel = vec2(1.0, 2.0) / float(max(cover_width, 1));
	// **The mip is chosen from the FOOTPRINT, never from the uv's derivative.** `u` comes from `atan(z, x)`, so it
	// passes 1 -> 0 inside one pixel at the antimeridian; `texture()` would read that as "everything is sub-pixel"
	// and draw ONE column from the coarsest mip — a one-pixel vertical line at every distance, which is exactly what
	// was reported (Evert, 2026-11-03). `deck_footprint` is already the pixel's angular size for the star's own
	// occlusion, and it is a direction rather than a wrapping number, so it is continuous everywhere.
	float field = cloud_coverage(
		cover, cloud_map_uv(p), cover_texel,
		cloud_uv_lod(p, deck_footprint, float(max(cover_width, 1)))
	);
	// **No noise ladder**, for the reason the ground lost its own: the ladder was not the texture, it was a stand-in
	// for structure the field already has. A rung at 2-4 px added to a coverage field is the steepest thing here, and
	// it is where the banding and the extra noise came from.
	//
	// **This is only half of what the ground got**, and that is deliberate: there, the ladder was deleted *and* the
	// field's own plate belts and crests were continued below the map in the same breath.
	//
	// **A cloud continuation was tried on 2026-12-03 and removed the same day** — see the header's arithmetic: the
	// map's usable range is `threshold..1`, so an amplitude that reaches the edge is a large fraction of the cloud
	// itself. What comes back has to live in the threshold. History: `6f758e3`.
	// **The edge's own detail**, in octaves finer than the map, weighted by how close this texel is to the
	// threshold — so a cloud's interior is untouched and a deck with no threshold (`threshold = 0`, a
	// `FEATURELESS` body with a one-texel white map) has no edge to fray and gets none.
	float edge_band = (
		1.0 - smoothstep(0.0, EDGE_WIDTH * softness, abs(field - threshold))
	) * float(threshold > 0.01);
	// **And the whole block is skipped when the map's own texel is bigger than its coarsest wavelength** — the same
	// 1.8x rule the octaves' own fade uses, so this changes nothing that was visible: it is the frame where every
	// amplitude in the loop below has already gone to zero. Without it a deck a thousand kilometres away paid three
	// simplex evaluations per edge pixel to add nothing.
	float edge_coarsest = TAU / (float(max(cover_width, 1)) * exp2(float(EDGE_START)));
	if (edge_band > 0.01 && deck_footprint < 1.8 * edge_coarsest) {
		float ragged = 0.0;
		for (int octave = 0; octave < EDGE_OCTAVES; octave++) {
			float frequency = float(max(cover_width, 1)) / TAU * exp2(float(octave + EDGE_START));
			float wavelength = 1.0 / frequency;
			// **A wider window than the map's own octaves use**: it survives until the pixel is half again the
			// wavelength, because a ripple this small has to hold on a little past the point where a full-size
			// octave would have given up, or it is only visible from a few hundred metres out.
			float amplitude = 1.0 - smoothstep(0.6 * wavelength, 1.8 * wavelength, deck_footprint);
			if (amplitude > 0.003) {
				ragged += amplitude * fnl_os2s3(edge_seed + octave, p * frequency);
			}
		}
		// **A multiple of the edge's own SOFTNESS**, so how far the crossing may move is the same number that says
		// how soft the edge already is: a deck with a wide, hazy edge gets a wide raggedness and a crisp one a
		// crisp raggedness, and neither needs a second authoring decision.
		// **And it is not the same along every edge.** Evert, 2026-12-03: *"There seems to be some sort of noise at the
		// finest level, and that is the noise that I'm complaining about being uniform."* One more read of the same
		// generator at a fraction of the coarsest octave gives a slow "streak" along the edge, and the ripple is
		// faded in and out with it — so one stretch of a cloud's edge is frayed and the next is clean. One extra
		// evaluation, inside the `edge_band` branch, so it costs nothing away from an edge.
		// **Only when an octave actually survived.** The streak sat outside the loop and outside the amplitude test, so
		// a deck whose octaves had all faded still paid for it to multiply zero.
		if (abs(ragged) > 1.0e-4) {
			float streak = fnl_os2s3(
				edge_seed + 41, p * (float(max(cover_width, 1)) / TAU * 0.5)
			);
			field += ragged * EDGE_GAIN * softness * edge_band * smoothstep(-0.35, 0.35, streak);
		}
	}

	// **The percentile as a step, softened**, then the thickness above it. `threshold = 0` makes the whole
	// field cloud, which is what a body the model calls FEATURELESS should be and what a one-texel white map
	// produces.
	float covered = smoothstep(threshold - softness, threshold + softness, field);
	float thickness = clamp((field - threshold) / max(1.0 - threshold, 1.0e-4), 0.0, 1.0);

	// **The slant path, and it must be the UNSIGNED cosine.** `to_eye` is the direction from this point to the
	// eye, so from outside the slab `dot(p, to_eye)` is the cosine of the view zenith — but from INSIDE the
	// sphere the surface being drawn is the far side, `to_eye` points back inward, and the dot product is
	// negative. Clamped at 0.03 that drove every texel to full opacity and the deck became a smooth white slab
	// with the map's structure invisible inside it — Evert's two screenshots, top and bottom of one cloud.
	// The slab is crossed at the same angle from either face, so the magnitude is the right cosine.
	float mu = clamp(abs(dot(p, to_eye)), 0.03, 1.0);
	// **Opacity is `R(tau)`, the complement of what the base transmits**, and the transmittance is **Beer–Lambert**
	// rather than the diffusion approximation `1/(1 + tau)`.
	//
	// Evert, 2026-11-03: *"at full cloud thickness, I can still see the glare of the sun poking through."* He could,
	// and by exactly the amount the approximation says: Earth's authored `opacity = 0.9` is `tau = 2.30`, and
	// `1/(1 + 2.30)` leaves **30%** of whatever is behind the deck — the star's own disc and its glow among it —
	// drawn through a layer the same content calls 0.9 opaque. `exp(-tau)` gives 0.10, which is the number the layer
	// stated.
	//
	// **The complement relation survives** (`alpha + transmit = 1`) — what changes is which transmittance: this face
	// composites what is *behind* it, and what is behind it is a beam (the star's own light), not the diffuse flux
	// through a scattering slab. The project already draws that distinction explicitly for specular — *"a specular
	// highlight is a BEAM, not a diffuse one"* — and this is the same quantity. **The full argument is
	// `StoichonCloudBand.two_flux()`'s** (`system/model/cloud_band.gd`), which is where the diffuse complement the base
	// uses is derived; this comment is the deck's end of that cross-reference.
	float column_tau = tau_full * tau_share * thickness / mu;
	float transmit = exp(-max(column_tau, 0.0));
	// **The veil's second scale**, and a no-op on every ordinary deck: `envelope_lobes = 0` skips it entirely.
	// It multiplies the ALPHA and not the albedo — a zone is more *opaque* white sheet over several bands, not a
	// brighter paint — which is what makes the cream and brown bands read through it.
	float envelope = 1.0;
	if (envelope_lobes > 0.0) {
		float envelope_span = (PI * 0.5) / envelope_lobes;
		float envelope_turn = PI * abs(asin(clamp(p.y, -1.0, 1.0))) / envelope_span + envelope_phase;
		envelope = envelope_floor + (1.0 - envelope_floor) * (1.0 + cos(envelope_turn)) * 0.5;
	}
	float alpha = covered * veil * envelope * (1.0 - transmit);
	// **The inside-the-slab branch is GONE, and deleting it is what removes the flash at the deck's top.** It
	// used to set `alpha = covered` for an eye between the base and the top — a step by construction, where
	// what should change continuously is the cross-section of cloud along the ray. Evert saw it as "at 3k
	// altitude there is a flash again" (2026-10-20), 3,040 m being this deck's top exactly: the shell's own
	// alpha jumped from `covered * thickness` to `covered` on the way in. The inside case is now the pass's,
	// which integrates the cross-section instead of switching pictures.

	// **The two things that decide how much star reaches this texel**: whether the body is in front of it at
	// all, and what the air then took. Composed by multiplication — one is a geometric occlusion at the
	// star's own angular width, the other a per-channel filter — and neither double-counts the other.
	vec3 air_through = star_air_transmittance(p, body_sun, air_altitude, planet_radius);
	float star_visible = star_transmission(p, body_sun, deck_footprint, planet_radius);
	vec3 radiance = cloud_color * ramp_gain * air_through * star_visible;

	// ===== THE BASE SEES THE SLAB TRANSMITTED, NOT REFLECTED ==========================================
	//
	// **A slab has two radiating faces and they move in OPPOSITE directions as it thickens.** The top
	// (reflection) saturates white — extra depth only attenuates what comes back. The base (transmission)
	// DARKENS: what it shows is the light that got *through*, so `base ≈ cloud · exp(−τ/μ_sun)`, which is
	// brightest where the cloud is thin and goes to nothing where it is thick.
	//
	// Evert, 2026-11-03: *"we did discuss and plan to draw the cloud texture from below differently, with thinner
	// areas towards the light in bright white, and thicker areas darker. Of course, where the cloud cover is
	// nothing, it still needs to be transparent."* Both halves fall out of one expression: the thin rim transmits
	// nearly all of it and is bright; the thick centre transmits nothing and is dark; and where there is no cloud
	// at all `alpha` is zero, so none of this is drawn.
	//
	// **`mu_sun` is clamped rather than floored at zero**: a base is by definition looking away from the star, and
	// a hard `max(dot, 0)` would make the whole underside black at every sun angle that is not near the limb.
	// **`UNDERSIDE_FLOOR` stands in for multiple scattering** — the light that arrives at the base after bouncing
	// inside the slab, which this project has no model for and which is what keeps a thick cloud from reading as a
	// hole in the sky.
	// **Which face this is, per FRAGMENT and not per eye.** Evert, 2026-11-03: *"When above the bottom of the cloud
	// deck, looking at the horizon the cloud deck curves down, and you can see the top side of the near clouds, and
	// the bottom of the far clouds. The far clouds render as black where they should be white."*
	//
	// That is one picture showing both faces at once, and the test here was the eye's position (`eye_radius < 1`),
	// which is the same answer for every fragment in the frame: inside the band it said "top" everywhere, so the far
	// clouds — whose undersides are what you actually see — got a top face's light, which is the engine's `NdotL`
	// against a normal pointing away from the star. Black.
	//
	// **Which face this is, asked GEOMETRICALLY rather than of the rasteriser** — and per FRAGMENT, not per eye: with
	// `cull_disabled` both faces are drawn at once, and this is the same distinction `cull_front` makes for the air's
	// shell by drawing only one of them. `p·(eye − p)` is `p·eye − 1`, positive only on the near side, continuous
	// everywhere, and negative for every fragment of a band seen from inside — the answer this branch documents.
	//
	// **`!FRONT_FACING` was this test until 2026-12-10, and it is the RASTERISER's sign**: the screen-space winding of
	// the triangle, which degenerates exactly where a deck's own geometry does — at the limb, where the triangles are
	// seen edge-on and their projected area goes to zero. A whole chunk then claimed to be a base while its
	// neighbours claimed to be tops, took this branch, and its flipped normal faced a sun that had set: NdotL above
	// zero, drawn at full strength, a patch of light at the horizon that no depth could hide (Evert, 2026-12-10).
	bool underside = dot(p, to_eye) < 0.0;
	if (underside) {
		float sun_path = deck_column_path(p, body_sun, planet_radius, true, deck_footprint);
		// **A star at or below this point's horizon casts NO shadow, and that is not the same as casting none.**
		// `deck_column_path` returns −1 for a ray that leaves below the horizontal — "there is no ray through the slab" —
		// and reading that as "so nothing attenuates it" gave the base `sun_through = 1` exactly where there was no sun
		// to transmit at all: a full column of noon sunlight on the night side, which is what Evert flew on 2026-12-11,
		// looking up from under the deck: *"they are incredibly bright, and not red"*.
		float sun_through = sun_path < 0.0 ? 0.0 : exp(-max(deck_tau * sun_path, 0.0));
		// **And the star's own occlusion, which this branch never applied at all.** A base cannot see a star below its
		// horizon, so the whole expression is multiplied by the same `star_transmission` the top face uses — with the
		// deck's own altitude dip in it, so a base above the ground stays lit a degree or two past the ground's sunset
		// and not longer. The day side is unchanged: `star_transmission` is 1 for the whole lit hemisphere.
		radiance = cloud_color * ramp_gain * air_through * (sun_through + UNDERSIDE_FLOOR)
			* star_transmission(p, body_sun, deck_footprint, planet_radius);
	}

	// ===== THE CLOUD IS A MEDIUM, ONE STEP DEEP ========================================
	//
	// **A shell gives one sample, so a wisp in front of a solid deck reads as a wisp and nothing else.** Evert,
	// 2026-12-03: *"Is there no way we can just draw the clouds thicker when up close?"* — and there is, without
	// moving any geometry: take a SECOND sample one optical mean-free-path along the ray and composite it behind
	// this one. Where the step lands in more cloud the pixel thickens; where it lands in clear air it stays thin.
	// That is the difference between a painted edge and a medium you can see into, and it costs one bilinear fetch.
	//
	// **The step is `near_range`** — the same derived number the fade caps with, one e-folding of optical depth,
	// because a step of a metre would tell you nothing and a step of the whole slab would tell you only what the
	// base already does.
	//
	// **FADED IN on the PIXEL, not gated on it.** A step shorter than the pixel's footprint cannot change the
	// picture — it lands inside the texel already sampled — so the weight below runs from none, where the step is
	// a quarter of a pixel, to full where it spans a pixel and more. **And it is a weight and not a gate because a
	// gate draws a circle**: Evert, 2026-12-03: *"I see a hard radius between where it applies and where it does
	// not apply."* The radius was the gate's own `if`, visible as an edge in the cloud.
	float step_pixels = deck_footprint * max(planet_radius, 1.0);
	float march_weight = 1.0 - smoothstep(
		0.25 * near_range, near_range, step_pixels
	) * float(near_range > 1.0);
	if (march_weight > 0.003) {
		vec3 further = normalize(p - to_eye * (near_range / max(planet_radius, 1.0)));
		// **The same reconstruction as the near sample**, through `cloud_coverage`: this is the *same edge* one step
		// behind, and the two alphas composite into one picture, so a plain bilinear fetch here would make the far
		// edge a polyline where the near one is smooth. The LOD is explicit for the reason the include gives — the
		// uv wraps inside a pixel at the antimeridian and `texture()` would draw a one-pixel seam.
		float field_far = cloud_coverage(
			cover, cloud_map_uv(further), cover_texel,
			cloud_uv_lod(further, deck_footprint, float(max(cover_width, 1)))
		);
		float covered_far = smoothstep(threshold - softness, threshold + softness, field_far);
		float thickness_far = clamp(
			(field_far - threshold) / max(1.0 - threshold, 1.0e-4), 0.0, 1.0
		);
		// **The far sample's own alpha, halved** — it is *behind* this one and covers roughly the same column, so
		// adding it at full strength would double the deck's opacity everywhere rather than deepening it where
		// the cloud actually continues.
		float alpha_far = (
			covered_far * veil * envelope * (1.0 - exp(-max(tau_full * tau_share * thickness_far / mu, 0.0))) * 0.5
				* march_weight
		);
		// Front to back, and the colour is the near sample's throughout: a step away is the same cloud.
		alpha = 1.0 - (1.0 - alpha) * (1.0 - alpha_far);
	}

	// ===== THE NEAR FADE ================================================================
	//
	// **The cloud around the eye goes transparent, per pixel, so crossing a deck is not a step.** Evert,
	// 2026-12-02: *"The idea here is to hide the sharp transition from above a deck to below the deck."* It is the
	// rings' rule (`ring_sheet.gdshader`), copied deliberately:
	//
	//   * **per PIXEL, not per deck** — `length(u_eye_metres - v_metres)` is this fragment's own distance, so the
	//     gradient falls out by itself: the cloud in front of you thins, the same cloud a kilometre away is a wall.
	//     One distance for the whole deck gave the ring one opacity everywhere and looked like a flat surface.
	//   * **a CAP on alpha, not a scale on tau** — looking along a deck `mu` is at its floor and `exp(-tau/mu)`
	//     saturates however small tau is, so scaling the depth changes nothing at the one place the rule exists for.
	//   * **and the light follows the opacity down** — capping only the alpha leaves the cloud exactly as bright
	//     while letting what is behind it through, which reads as a bright fog wall rather than as thinned cloud.
	float near_share = clamp(
		length(u_eye_metres - v_metres) / max(near_range, 1.0), 0.0, 1.0
	);
	float near_cap = smoothstep(0.0, 1.0, near_share);
	if (near_cap < 0.999) {
		float thinned = min(alpha, near_cap);
		if (alpha > 1.0e-5) {
			radiance *= thinned / alpha;
		}
		alpha = thinned;
	}

	// **Both faces draw the same way otherwise**: the same alpha, the same engine light. What differs is which
	// light reaches each — reflection above, transmission below — and that is the whole of the difference.
	ALBEDO = radiance;
	ALPHA = alpha;
	ROUGHNESS = 0.9;
	// **THE SKY'S OWN LIGHT, AND IT IS `EMISSION` BECAUSE THE LIGHT LOOP CANNOT CARRY IT.** `ALBEDO` is multiplied by
	// the star's own `NdotL`, which at the terminator is zero — so a cloud lit only by the sky through `ALBEDO` would go
	// dark exactly where the sky is all the light there is. A cloud under a uniform sky of radiance `L` has radiance
	// `albedo · L` (Lambertian, and the two π's cancel), so this is the deck's reflectance times the sky's radiance the
	// host derived from `body.air` — the same closed form the sea reflects, blue for the Rayleigh reason and not from a
	// chosen blue.
	//
	// **The TOP face only.** A base is lit by what is BELOW it, which is a dark ground, and its law is the slab's own
	// transmission; adding the sky above it would light a surface that cannot see that sky.
	//
	// **It is small in daylight and that is the measurement, not a fault**: for Earth the sky's radiance is ~5 % of a
	// white sunlit surface's, so this is the blue shade on a cloud rather than a second sun.
	//
	// **AND THE PLANETSHINE**, which is what puts a shell back on the night side at all: the sky's light above cannot
	// substitute for it, because that light is made BY the star and is gone when the star is. The law, the point-source
	// argument and the why of `EMISSION` are `planetshine_radiance`'s in `star_transmission.gdshaderinc` — **one home**, so
	// this shader and the ground cannot disagree about the same moon or the same planet.
	//
	// **Both on the TOP face only.** A base is lit by what is BELOW it, a dark ground, and its own law is the slab's
	// transmission; adding the sky or the moon above it would light a surface that cannot see either.
	if (!underside) {
		EMISSION = cloud_color * ramp_gain * sky_light * star_visible;
		EMISSION += planetshine_radiance(cloud_color * ramp_gain, p, planet_radius, deck_footprint);
	}
	// **The normal flips at the sphere's surface, wherever that sphere is** — the top when it was the top, the
	// base now. Evert, 2026-10-21: *"that flip needs to occur as we cross the upper bound, as I now see no clouds
	// from below at any altitude."* The rule is "inside the sphere means back faces", which is what the test
	// below says and what makes it independent of which radius the sphere is at.
	//
	// It used to flip at the BASE, which is a radius with no surface on it — so it stepped the lighting at 1,436 m
	// and was still wrong everywhere else. Inside the sphere every fragment is a BACK face whose normal points
	// away from the viewer, and without the flip the underside is lit as though it faced away and goes black.
	// Crossing the sphere is exactly when that starts, so that is where the flip belongs.
	// **The same test flips the normal**, for the same reason: inside the sphere every fragment is a BACK face whose
	// normal points away from the viewer, and without the flip the underside is lit as though it faced away and goes
	// black. Using the eye's position here had the identical fault as the radiance above — one answer for a frame
	// that contains both faces.
	if (underside) {
		NORMAL = -NORMAL;
	}
	// **Depth is written where there IS cloud, and nowhere else.** The air pass clips its march at the first
	// thing drawn, so a gap that wrote depth would lose the air that is properly above the ground; this
	// discard is what keeps the gaps honest. It also stops the sphere blending its own far side through its
	// near side, because the near side's depth then rejects it.
	if (alpha < 0.004) {
		discard;
	}
}
