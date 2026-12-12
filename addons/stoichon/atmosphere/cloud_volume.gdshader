shader_type spatial;
// **The cloud you are inside, as a medium.** The deck beside this file is a shell carrying a coverage map; it stops
// being a surface once the eye is within its own `near_range`, and until 2026-12-12 a screen-space veil (`fog_for`,
// driven into the exposure pass's kernel) covered the hole that left. **That veil is gone**, and this is what replaced
// it: the same map, marched through the deck's own slab, over a few kilometres around the eye.
//
// **The field is the SAME map the shell draws**, sampled through the same `cloud_coverage` include, so the two cannot
// disagree about where the cloud is. That is the property the design rests on — `Unified atmosphere and clouds`
// §10.4: *"a map that disagrees with σ is a bug in the LOD, not a second source of weather."*
//
// **A separate material is not tidiness, it is capability.** `render_mode` is per-material, not per-fragment, and the
// two regimes want opposite depth behaviour: the deck is `depth_draw_always` because the air's shell clips its march
// at the first thing drawn, while a marched medium must write no depth at all. One shader cannot be both.
//
// `blend_premul_alpha` — a marched medium is premultiplied: transmittance in the alpha, in-scatter in the colour.
// Straight alpha would darken the composite wherever a step's coverage is partial. `cull_front` so the FAR faces
// rasterise, which is what puts a fragment behind the eye even when the eye is inside the prism.
//
// **`depth_test_disabled`, and the volume draws LAST in the band** — Evert, 2026-12-12: *"the volumetric shader needs
// to draw last, on top of all the other shaders."* The reason is the deck's own contract: it is `depth_draw_always`
// so the air's march can stop at it, and the prism's far wall sits at the SAME distance as that shell because the
// window IS the deck's `near_range`. Every fragment of the volume would therefore be depth-rejected — drawn, paid for
// at the vertex stage, and invisible. A medium the eye is inside is nearer than anything behind it, which is what
// makes drawing over them the right answer rather than a shortcut.
//
// `unshaded` because the in-scatter is computed here — this slice draws it unlit on purpose; the sun march is next.
render_mode blend_premul_alpha, cull_front, depth_draw_never, depth_test_disabled, unshaded, fog_disabled;

#include "res://addons/stoichon/render/cloud_coverage.gdshaderinc"
// **The third axis.** `fnl_fbm3_banded` is FastNoiseLite's own OpenSimplex2S in 3D, vendored from Godot's source and
// already included by `body_deck.gdshader` — so the volume's structure comes from the same generator the deck's
// eddies do, evaluated at a POINT in metres instead of at a direction. No new noise system, and it declares no
// `shared` memory, which is what makes it legal in a fragment shader at all.
#include "res://addons/stoichon/system/model/noise.gdshaderinc"

// **How big one billow is, in metres**, and **how hard it erodes the coverage**. Zero strength is exactly the
// picture before the detail term existed, which is what makes the change diffable.
uniform float detail_scale = 300.0;
uniform float detail_strength : hint_range(0.0, 1.0) = 0.35;
uniform int detail_seed = 0;


// The same uniform names, and the same publisher (`StoichonBodyRenderer.apply_cloud_map`), as the deck — so the two
// draw one field with one set of numbers. The declared defaults are a rendering path, not a placeholder, so they
// match the host's constants and `tests/test_cloud_volume.gd` pins them against the shader source.
uniform sampler2D cover : filter_linear_mipmap, repeat_enable;
uniform int cover_width = 512;
uniform float threshold : hint_range(0.0, 1.0) = 0.0;
uniform float softness : hint_range(0.001, 0.5) = 0.05;
uniform float tau_full = 0.0;
uniform vec3 cloud_color = vec3(1.0);
uniform float ramp_gain : hint_range(0.0, 1.0) = 1.0;

// **The slab, in the body's model space, in metres** — the deck's own `radius + height` and `+ thickness`, so the
// volume and the shell are one slab measured one way.
uniform float base_radius = 1.0;
uniform float top_radius = 1.0;

// **The volume's own frame.** A `float` here has ~7 digits and Titan is 2.574e6 m in radius, so a body-scale position
// arrives quantised to about a quarter of a metre — and a ray difference of a few kilometres, taken between two such
// numbers, would lose twice that again. `volume_centre` is coarse ON PURPOSE; everything the march touches is an
// OFFSET from it, already subtracted in GDScript's doubles.
uniform vec3 volume_centre = vec3(0.0);

// **The prism's horizontal reach, in metres** — the number under measurement, not a tuned literal. It is the balance
// between what the shell can still resolve and what the march costs, and `tests/probe_cloud_volume.gd` sweeps it.
uniform float window_radius = 3000.0;

uniform int steps : hint_range(1, 64) = 12;

varying vec3 v_offset;

void vertex() {
	// **The mesh is a UNIT cylinder on purpose**, so one mesh serves every deck and the prism's size is a uniform
	// rather than a rebuild. `VERTEX` is model space before `MODEL_MATRIX`, so it is still the unit form here.
	//
	// **`VERTEX = v_offset` is not optional, and leaving it out is why this drew nothing.** The varying carries the
	// prism for the march, but a varying does not MOVE anything: the rasteriser still drew a two-metre cylinder at
	// the node's origin, which at 1.5 km altitude is a speck at the camera's near plane — invisible, and costing
	// nothing. `custom_aabb` does not save it either; that declares where the instance *may* draw, it does not
	// displace a vertex. Evert flew three times against this: *"no sign of the volumetric cloud"*, and an opaque-red
	// diagnostic showed no red anywhere.
	// **A SPHERE, and that is the whole of lining up with the deck.** The deck's near fade is per-fragment and a
	// function of the DISTANCE from the eye, so the hole it leaves is a sphere — and a prism cannot fill a sphere.
	// Evert, 2026-12-12: *"the shape of the shader volume and the hole we make with the vertex shader in the deck do
	// not line up."* The volume is therefore a ball of `window_radius` centred on the eye, which is also the radius
	// the deck fades over, so the two are complements by construction.
	v_offset = VERTEX * window_radius;
	VERTEX = v_offset;
}

float volume_hash(vec2 p) {
	return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453);
}

// **Three octaves at gain 0.5 sum to 1.75**, so the bounding is what lands `fnl_fbm3_banded` in [-1, 1] and makes
// `* 0.5 + 0.5` a real [0, 1] rather than something that clamps at one end.
const float DETAIL_BOUND = 1.0 / 1.75;

void fragment() {

	vec3 to_far = v_offset;
	float far = length(to_far);
	if (far > 1.0) {
		vec3 ray = to_far / far;
		// **The pixel's angle, from the smooth node-local position, and OUTSIDE the loop** — a derivative taken in
		// divergent flow is undefined, and the mip must come from the sphere's own footprint rather than from a
		// derivative of the wrapping `u` (`cloud_uv_lod` carries that measurement and its one-pixel seam).
		float pixel_metres = length(fwidth(v_offset));
		float footprint = pixel_metres / max(length(volume_centre), 1.0);
		float thickness = max(top_radius - base_radius, 1.0);
		// **Extinction per metre**: the layer's optical depth at a full column, spread over its own thickness, so the
		// integral down the vertical is exactly `tau_full`. **There is no weight and no fade**: this is a medium at a
		// position and the eye is either in it or not. Evert, 2026-12-12: *"the volumetric is not supposed to be
		// faded in and out, its supposed to be in the right position."*
		float extinction = tau_full / thickness;
		float dt = far / float(steps);
		// **Jitter, or the steps are visible rings** — banding is a coherent error and the eye finds it, where noise
		// is incoherent and the eye averages it. One hash per pixel; nothing accumulates across frames.
		float jitter = volume_hash(FRAGCOORD.xy + vec2(TIME));
		float transmittance = 1.0;
		vec3 inscatter = vec3(0.0);
		for (int i = 0; i < steps; i++) {
			float t = (float(i) + jitter) * dt;
			if (t > far) {
				break;
			}
			vec3 offset = ray * t;
			vec3 p = volume_centre + offset;
			// **The vertical profile**: nothing outside the slab, and inside it a ramp that is sharp at the base and
			// soft at the top — the shape a convective deck has from the side. `shortcut: a skewed smoothstep, not
			// the buoyancy profile from N — the derived term replaces this one function when the seam is proven`.
			// **Dense at the BASE and thinning upward.** Evert, 2026-12-12: *"the clouds should be much more dense at
			// the bottom and thin out towards the top."* A deck is densest at its condensation level — which is why a
			// cumulus has a flat, hard base and a soft top — and squared so the upper half carries very little.
			float altitude = (length(p) - base_radius) / thickness;
			float thinning = max(1.0 - altitude, 0.0);
			float profile = smoothstep(0.0, 0.05, altitude) * thinning * thinning;
			if (profile <= 0.0) {
				continue;
			}
			// **The window is in the DENSITY, not only in the mesh.** That is what lets the prism have no edge: the
			// medium fades to nothing at its own boundary, so a coarser mesh, a larger prism or an eye outside it
			// cannot produce a cut. It is also why the geometry may overshoot harmlessly.
			// **The deck's near fade INVERTED.** The deck is transparent at the eye and fully drawn at `near_range`;
			// if the volume faded the other way round the two would both be half-present somewhere, or both full, and
			// the handover would show as a ring. Complement for complement, summed, they are the slab.
			float window = 1.0 - smoothstep(0.0, window_radius, length(offset));
			if (window <= 0.0) {
				continue;
			}
			vec3 direction = normalize(p);
			float lod = cloud_uv_lod(direction, footprint, float(cover_width));
			// **One tap, not the sixteen-tap Catmull-Rom** the shell uses. `shortcut: one bilinear tap — a step carries
			// a fraction of an optical depth, so its staircase is weighted away; upgrade to cloud_coverage() if an
			// edge shows`. The LOD is still explicit, so nothing aliases and no wrapping derivative reaches the
			// sampler.
			float field = textureLod(cover, cloud_map_uv(direction), lod).r;
			// **THE THIRD AXIS: the coverage is ERODED by 3D noise at the sample point.** `direction` carries the
			// weather and `altitude` the slab; this is what makes the density a function of a POINT rather than of a
			// direction and a height, which was the difference between a flat disc seen from above and a cloud.
			//
			// **Eroded *before* the coverage ramp and not multiplied after it.** The ramp is a threshold on the field,
			// so shifting the field carves holes and bulges exactly at the cloud's EDGE — where a cloud has its
			// structure — instead of mottling a solid interior. It is also the standard architecture: a 2D weather map
			// for where clouds are, 3D noise for what they look like.
			//
			// **`p` is in metres here, not a direction**, so `frequency = 1/detail_scale` makes the generator's own
			// feature `detail_scale` metres across, and the `footprint` it band-limits against must be the pixel's size
			// in the same units. Getting those two mixed is how a noise term either aliases or vanishes.
			// **`p`, NOT `offset`.** The sphere is carried by the camera, so a sample at `offset` anchors the noise to
			// the VIEWER: translate sideways and the whole cloud pattern travels with you, which is what makes a
			// procedural field read as a screen effect rather than as weather. Evert, 2026-12-12: *"they should not
			// move with the camera.. as the camera translates sideways new clouds should form in the direction the
			// camera is moving."* `p` is the sample in the BODY's own frame, so the cloud stays where it is and new
			// cloud arrives from the direction of travel. `p` is ~6.4e6 m in `float`, a quantum of ~0.5 m — 0.2 % of a
			// 300 m billow, which is why the coarseness costs nothing here.
			float detail = clamp((fnl_fbm3_banded(
				p, detail_seed, 1.0 / max(detail_scale, 1.0), 3, 0.5, 2.0, DETAIL_BOUND, pixel_metres
			) + 1.0) * 0.5, 0.0, 1.0);
			field += (detail - 0.5) * detail_strength;
			float density = cloud_covered(field, threshold, softness) * profile * window;
			if (density <= 0.0) {
				continue;
			}
			float step_transmittance = exp(-density * extinction * dt);
			// **The in-scatter is the layer's own colour at its own reflectance** — unlit for now, so this is the
			// `ALBEDO` the deck would have drawn, and the two cannot disagree about the hue either.
			inscatter += transmittance * (1.0 - step_transmittance) * cloud_color * ramp_gain;
			transmittance *= step_transmittance;
			// A real early-out: past this there is nothing left to see and every step still costs a fetch.
			if (transmittance < 0.01) {
				break;
			}
		}
		ALBEDO = inscatter;
		ALPHA = 1.0 - transmittance;
	}
}
