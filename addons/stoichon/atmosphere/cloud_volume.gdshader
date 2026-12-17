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
// **The air between the star and the sample**, from the same `air_optics` law the deck, the shell and the surface
// compile — and it DECLARES `body_sun` and the `air_*` uniforms, so this file must not declare them too.
//
// **This is what colours a low cloud and not a high one.** Evert, 2026-12-12: *"Its the same damn star, the lower
// clouds are colored by the scattering of light in the atmosphere."* A cumulus at 1.5 km is seen through far more air
// than a cirrus at 7.7 km, so its light arrives reddened and attenuated and it reads creamy; the cirrus, above most of
// the column, reads white. A single star colour cannot express that — the depth of the air is what does.
#include "res://addons/stoichon/render/star_transmission.gdshaderinc"

// **How big one billow is, in metres**, and **how hard it erodes the coverage**. Zero strength is exactly the
// picture before the detail term existed, which is what makes the change diffable.
uniform float detail_scale = 300.0;
uniform float detail_strength : hint_range(0.0, 1.0) = 0.35;
uniform int detail_seed = 0;
// **How far into the slab's reach the eye is** — 0 at `near_range` outside it, 1 once the eye's radius is inside the
// slab. Evert, 2026-12-12: *"approaching from the top and the bottom, the effect is off on the one frame, and on on the
// next frame… there should be a fade in band for the volume effect itself too."* A binary gate pops; this is the band.
uniform float approach : hint_range(0.0, 1.0) = 1.0;
// Evert, 2026-12-12: *"the 'eye factor' can be twice as strong."*
const float EYE_GAIN = 2.0;
// The body's own radius, so a sample's altitude is `length(p) - planet_radius` — the input the air's law needs and
// the only thing here the `air_*` set does not already carry.
uniform float planet_radius = 1.0;
// Steps along the star's ray, per step of the view ray. Four is the cheapest that shows a cloud's own shadow;
// the light is low-frequency by nature and does not want the density's resolution.
const int LIGHT_STEPS = 4;
// **How much of the cloud's lit radiance survives where the star does not reach.** It is a SHAPE knob, not a
// brightness one: the in-scatter is `cloud_radiance · lit`, so this is the ratio between the deep interior and a
// sunlit edge. Above 0.12 — which is what it was when the in-scatter was a reflectance and 0.12 was all the brightness
// there was — because a thick cloud's interior is bright, not dark: the light has bounced until the radiance is the
// cloud's albedo under the whole sky.
// **A GUESS**: the value 0.55 is not derived. What would settle it is a flown photograph of a cumulus interior against
// a sunlit edge, and until then it is the one number here that was chosen by eye.
const float SUN_SHAPE_FLOOR = 0.55;
// **The vertical profile's mean over a full column** — the integral of `(1 - altitude)` from 0 to 1. It is here so
// that the profile can change shape without the layer's optical depth silently changing with it: σ is divided by this,
// so whatever the profile does, its integral is `tau_full`.
const float PROFILE_MEAN = 0.5;


// The same uniform names, and the same publisher (`StoichonBodyRenderer.apply_cloud_map`), as the deck — so the two
// draw one field with one set of numbers. The declared defaults are a rendering path, not a placeholder, so they
// match the host's constants and `tests/test_cloud_volume.gd` pins them against the shader source.
uniform sampler2D cover : filter_linear_mipmap, repeat_enable;
uniform int cover_width = 512;
uniform float threshold : hint_range(0.0, 1.0) = 0.0;
uniform float softness : hint_range(0.001, 0.5) = 0.05;
uniform float tau_full = 0.0;
// **The cloud's LIT RADIANCE, in the frame's own currency — not its reflectance.** This is the law the deleted fog
// learned the hard way and it applies here unchanged: a reflectance is a *fraction of a light*, so painting it into a
// frame that is already lit can only DARKEN what it covers. Deep inside a cloud, single scattering attenuates the
// sun's transmittance toward zero, and an in-scatter built from a reflectance then goes black — which is what Evert
// saw: *"what I'm seeing now is darkness, not fog.. the background should be desaturated into nothingness."* Real fog
// is bright: the light has bounced around inside it until the radiance is the cloud's own albedo under the whole sky.
//
// So the host publishes `albedo · gain · sun_intensity / π` — a Lambertian of that albedo under that illuminance —
// and the sun's transmittance MODULATES it for shape rather than gating it to nothing.
uniform vec3 cloud_radiance = vec3(1.0);
// **The star's own colour**, linear, the same spectrum the engine lights the deck with. `cloud_radiance` is a scalar
// illuminance, so without this the medium is neutral by construction while the deck beside it is warm — Evert,
// 2026-12-12: *"Columbus clouds are creamy, and here they show up white."* The Sun's own colour is
// (1.0, 0.896, 0.796) linear, and that is the cream.
uniform vec3 star_colour = vec3(1.0);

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

// **Three octaves at gain 0.5 sum to 1.75**, so the bounding is what lands `fnl_fbm3_banded` in [-1, 1] and makes
// `* 0.5 + 0.5` a real [0, 1] rather than something that clamps at one end.
const float DETAIL_BOUND = 1.0 / 1.75;

// **THE COVERAGE RAMP, AND IT SATURATES AT THE THRESHOLD.** The deck's `cloud_covered` is symmetric —
// `smoothstep(threshold - s, threshold + s, field)` — so widening `s` moves its SATURATION point outward, and every
// sample that no longer reaches 1 carries less density. That is not a softer edge, it is a thinner cloud: on a thick
// cumulus most of the column stops reaching full coverage, the depth halves, and the horizon comes back through it.
// Evert, twice: *"Once the structure has gone in the clouds, so should the backdrop — everything should be invisible
// because of the water vapour obscuring everything, literally a fog"*, and after it was broken again: *"We've lost the
// complete white-out from the middle to the bottom of a thick cumulus cloud."*
//
// **So the ramp's top edge is the THRESHOLD ITSELF**, and `softness` only lengthens the tail BELOW it. Everything at or
// above the threshold carries the layer's full column depth, always; the feather decides how gradually a sample with
// no cloud in it fades in. Any future change here has to keep that — it is the white-out.
float volume_covered(float field, float cover_threshold, float feather) {
	return smoothstep(cover_threshold - feather, cover_threshold, field);
}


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
		// **Extinction per metre, normalised so the VERTICAL COLUMN is exactly `tau_full`.**
		//
		// The layer's `tau_full` is its optical depth at a full column, so the integral of σ down the vertical has to
		// come back to it — and the profile's mean has to be divided out for that to be true. It was not, so the volume
		// has been at HALF the layer's depth all along: an integral of 1.151 against the water deck's 2.303. Every
		// tuning pass before this was compensating for a factor rather than for a picture. Evert, 2026-12-12: *"looking
		// sideways through a cumulus is 100% blocking of what's behind it… the cloud layers, the sky, everything should
		// be invisible… literally a fog."*
		//
		// With it, a ray across the middle of the cloud goes from τ 3.0 to **6.0**, and the transmittance from 0.05 to
		// **0.0025** — the backdrop gone. The top keeps its structure: τ 1.2 there, T 0.30, so you can still see into
		// the thin part of the cloud, which is where structure lives.
		//
		// **There is no weight and no fade**: this is a medium at a position and the eye is either in it or not.
		float extinction = tau_full / (thickness * PROFILE_MEAN);
		float dt = far / float(steps);
		// **Jitter, or the steps are visible rings** — banding is a coherent error and the eye finds it, where noise
		// is incoherent and the eye averages it. One hash per pixel; nothing accumulates across frames.
		// **Is the eye itself in a cloud?** Evert, 2026-12-12: *"when I am in absolutely clear areas between the clouds on
		// the cloud deck, there should be no clouds drawn in the volume"* and *"flying out sideways out of a cloud should
		// diminish the whole effect into nothing."* Both are the same question, asked of the map at the eye: inside a
		// gap the medium is not drawn at all, and leaving a cloud sideways takes the whole effect to nothing. The ball
		// cannot answer this — it is a bounding proxy and travels with the camera — so the field has to.
		vec3 eye_direction = normalize(volume_centre);
		float eye_field = textureLod(
			cover, cloud_map_uv(eye_direction),
			cloud_uv_lod(eye_direction, footprint, float(cover_width))
		).r;
		float in_cloud = volume_covered(eye_field, threshold, softness);
		// **Twice as strong, at Evert's request** (2026-12-12): the factor reaches full presence on half the coverage it
		// used to need, so a cloud the eye is genuinely inside is not thinned by a coarse texel of the map. Clamped at
		// 1 because presence multiplies the slab's own optical depth — above 1 the medium would be denser than the
		// layer it stands for, which is a fudge rather than a fix.
		float presence = clamp(in_cloud * EYE_GAIN, 0.0, 1.0) * approach;
		// **Interleaved gradient noise — and NOT a hash keyed on `TIME`.**
		//
		// Jitter is still needed: without it the steps are visible rings, because banding is a coherent error and the
		// eye finds it. But a hash of `FRAGCOORD + TIME` gives every pixel a different offset on every FRAME, and
		// nothing here accumulates across frames, so that noise never converges — it shimmers. That is the dithering
		// Evert saw near the base of the clouds, where the profile is steepest and the steps matter most.
		//
		// This is the same one-expression dither `body_surface.gdshader` uses for its ground grain: **static per
		// pixel**, so it breaks the steps up without crawling. Same law, and the two are worth keeping in step.
		float jitter = fract(52.9829189 * fract(0.06711056 * FRAGCOORD.x + 0.00583715 * FRAGCOORD.y));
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
			// **Dense at the BASE and thinning linearly upward, with a HARD base.** Evert, 2026-12-12: *"the clouds
			// should be much more dense at the bottom and thin out towards the top."* A deck is densest at its
			// condensation level, which is why a cloud has a flat, hard base — so there is no ramp at the bottom, just
			// a step where the medium begins.
			//
			// **Linear, not squared.** The squared falloff was twice the shape asked for and it cost the cloud its
			// opacity: its mean over the slab is 1/3 rather than 1/2, and at mid-height it is 0.25 against 0.5 — so a
			// ray through the middle of the deck accumulated τ = 0.75 where it should have had 1.5, and half the frame
			// passed straight through. Evert: *"its as if everything is still clear, and I can see the clouds and
			// everything behind the volume."* `step()` and not a `smoothstep` ramp, because the base of a cloud is an
			// edge and not a gradient.
			float altitude = (length(p) - base_radius) / thickness;
			float profile = max(1.0 - altitude, 0.0) * step(0.0, altitude);
			if (profile <= 0.0) {
				continue;
			}
			// **The window is in the DENSITY, not only in the mesh.** That is what lets the prism have no edge: the
			// medium fades to nothing at its own boundary, so a coarser mesh, a larger prism or an eye outside it
			// cannot produce a cut. It is also why the geometry may overshoot harmlessly.
			// **Full strength out to where the deck's fade-in stops, then faded out over the SAME distance again.**
			// Evert, 2026-12-12: *"let the volume extend further than the hole, ie: full strength till where the
			// fade-in of the vertex shader stops, and then fade out over the same distance again."* So `window_radius`
			// is twice the deck's `near_range`: a plateau over the hollowed ball and a second `near_range` of falloff
			// beyond it. The medium therefore covers MORE than the hole rather than exactly it — the deck is drawing
			// again out there, and the overlap is what stops the handover leaving a thin band.
			//
			// The first version ran `1 - smoothstep(0, r, d)`, which is right as a WEIGHT and wrong as a DENSITY: the
			// depth a ray accumulates becomes `σ·r/2` rather than `σ·thickness`, 22 % of the slab on Earth's water
			// deck. The hole was left three-quarters empty, which is exactly how faint it looked.
			float window = 1.0 - smoothstep(window_radius * 0.5, window_radius, length(offset));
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
			// **Structure lives where the cloud is THIN.** Evert, 2026-12-12: *"when the cloud is really thick, there
			// should be hardly any structure at all, but when reaching the top or the edge, where the density is less,
			// there should be more structure until you are out of the clouds."* Which is also what a cloud does: an
			// optically thick body hides its own interior, and its billows are visible only where you can see INTO it.
			//
			// So the erode is scaled by how far the sample already is from solid — `covered × profile` computed
			// BEFORE the erode, because the erode is what we are scaling. Solid at the base → no structure; the top,
			// and the horizontal edge where `covered` is halfway up its ramp, get all of it.
			float solid = volume_covered(field, threshold, softness) * profile;
			float detail = clamp((fnl_fbm3_banded(
				p, detail_seed, 1.0 / max(detail_scale, 1.0), 3, 0.5, 2.0, DETAIL_BOUND, pixel_metres, 0.0, 0.0
			) + 1.0) * 0.5, 0.0, 1.0);
			// **Subtractive, never additive.** A symmetric erode `(detail - 0.5)` lifts a sub-threshold field over the
			// threshold as readily as it hollows one below it — so clear air grew wisps of cloud that the weather map
			// does not contain, which is Evert's *"lesser amount of clouds being drawn everywhere for both cloud
			// layers."* Scaling by `(1 − solid)` already means this bites only where the cloud is marginal; taking the
			// positive half away keeps its edge structure and leaves a gap a gap.
			field -= (1.0 - detail) * detail_strength * (1.0 - solid);
			float density = volume_covered(field, threshold, softness) * profile * window * presence;
			if (density <= 0.0) {
				continue;
			}
			// **How much of the star reaches this point, through the cloud between it and the star.** Four steps along
			// the star's own ray, sampling the same coverage and the same vertical profile — the coarse terms only:
			// the light's shape is low-frequency, and giving it the 3D detail would cost the detail's price again for
			// something a pixel cannot see.
			//
			// This is what a volumetric has that a surface cannot: the interior is DARKER than the edge because light
			// is absorbed on the way in, and the edge facing the star is brighter than the one facing away. Without it
			// the medium is a coloured shape — shape with no shading, which is what it was.
			float lit = SUN_SHAPE_FLOOR;
			float light_dt = thickness / float(LIGHT_STEPS);
			float light_tau = 0.0;
			// **`ray_step`, not `step`**: `step()` is a GLSL built-in, and a local that shadows one is the same
			// namespace collision that made `fade` fail to compile (`noise.gdshaderinc` owns that name).
			for (int ray_step = 1; ray_step <= LIGHT_STEPS; ray_step++) {
				vec3 q = p + body_sun * (light_dt * float(ray_step));
				float q_altitude = (length(q) - base_radius) / thickness;
				float q_profile = max(1.0 - q_altitude, 0.0) * step(0.0, q_altitude);
				if (q_profile <= 0.0) {
					break;
				}
				float q_field = textureLod(
					cover, cloud_map_uv(normalize(q)),
					cloud_uv_lod(normalize(q), footprint, float(cover_width))
				).r;
				light_tau += volume_covered(q_field, threshold, softness) * q_profile * light_dt;
			}
			lit = max(lit, exp(-light_tau * extinction));
			float step_transmittance = exp(-density * extinction * dt);
			// **The in-scatter is the cloud's LIT RADIANCE, shaped by where the star gets to.** `lit` runs from
			// `SUN_SHAPE_FLOOR` deep inside to 1 at a sunlit edge, so the interior is bright fog with a little
			// directional variation and the edges are brighter still — rather than an interior that goes black.
			// **And the air's own transmittance from the sample to the star** — per channel, from the shared law. This is
			// the whole of why a low cloud is creamy and a high one is white: the same star, a different depth of air.
			vec3 air_through = star_air_transmittance(
				p, body_sun, length(p) - planet_radius, planet_radius
			);
			inscatter += (
				transmittance * (1.0 - step_transmittance)
				* cloud_radiance * star_colour * air_through * lit
			);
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
