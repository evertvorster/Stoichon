shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, fog_disabled;
// The dust sheet of a ring band: **one surface, shaded by a density function in the ring's own coordinates.**
//
// ------------------------------------------------------------------ WHY A SHEET AND NOT PARTICLES
//
// A band's drawn rocks carry about 2e-7 of its optical depth — the band is a million times more opaque than what
// is drawn — so the light that makes a ring bright is the grains, and there are far too many of those to draw.
// SpaceEngine's answer, and the one taken here: the unresolved part of a ring is a **surface with an optical
// depth**, shaded by the slab's own scattering law, and its structure comes from a *density function* rather than
// from geometry. Kitten Space Agency add procedural detail lines to a 1D radial profile for the same reason.
//
// Not particles (that is the rocks, and 10^7 of them is not affordable), and not a flat grey disc either: the
// shading is a function of position in the ring — radius and azimuth — at four scales.
//
// ------------------------------------------------------------------ THE FOUR SCALES OF STRUCTURE
//
//   1. **The radial profile**: the band's optical depth across its width, with soft edges and the band's own
//      `tau` — the only brightness number a band has.
//   2. **Ringlets**: a high-frequency 1D field in radius. This is the single thing that makes a ring look like a
//      ring rather than a hoop, and it is cheap because it varies in one axis only.
//   3. **Azimuthal structure**: density waves and plateaus, low frequency in and across the radius.
//   4. **Grain**: a fine 2D field, so the sheet never reads as painted.
//
// ------------------------------------------------------------------ THE OPTICS
//
// The slab's single-scattering reflectance, exactly as `StoichonRingModel.reflectance` has it:
//
//     R = (1/4) . mu0/(mu0 + mu) . (1 - exp(-tau (1/mu0 + 1/mu)))
//
// lit at cosine `mu0` (the star above the plane) and seen at `mu` (the eye above it). The per-pixel pieces are
// `mu` and the local optical depth; `mu0` is one number for the whole band, because the star is at infinity.
//
// **The alpha decomposition is the band's own transmittance**: `alpha = 1 - exp(-tau/mu)`, and the colour handed
// over is the radiance divided by that alpha, so compositing the sheet adds the band's reflectance and removes
// what is behind it by exactly the band's opacity. A rock drawn over it adds its own light on top, which is how
// the rocks and the dust sum to the calibrated albedo instead of each trying to be it.

// The band.
uniform float u_tau = 1.2;
uniform float u_inner = 0.0;
uniform float u_outer = 1.0;
// The star: its illuminance at the band, the material's bond albedo, and its direction in this node's frame — one
// set of numbers for the whole band, because a star is at infinity.
uniform float u_illuminance = 0.0;
uniform vec3 u_bond_colour = vec3(1.0);
uniform vec3 u_star_local = vec3(0.0, 0.0, 1.0);
// The eye, in this node's frame (the planet's centre is the origin, the ring plane is z = 0).
uniform vec3 u_eye_local = vec3(0.0, 0.0, 1.0);
// The planet's radius, for the shadow it casts across the sheet.
uniform float u_planet_radius = 0.0;
// **How near the plane the dust starts letting you see through it**, in metres. A look rule and not an optical one:
// a band's column is opaque at any aspect a camera looks through it from, but a ship flying among the rocks has to be
// able to see them.
// **No default, deliberately.** `StoichonRingModel.DUST_NEAR_RANGE` is the only source, and `StoichonRingView`
// publishes it when it builds the material — a literal here was a second copy of that number, which nothing reads and
// nothing would notice going stale.
uniform float u_near_range;

const float PI_F = 3.14159265358979;
// A physical radiance becomes the engine's units by dividing by this — a white Lambertian surface under 100,000
// lux renders as 1.0 and has radiance 100,000/pi. **The rocks never needed it because their coverage is ~1e-7**;
// a sheet covers half a pixel, so without it the band is 30,000x too bright — which is what the first frame of
// this shader showed, a white blob where Saturn's rings were.
const float UNIT_LUX_PER_SR = 100000.0 / PI_F;
const float MIN_COSINE = 0.02;
// **Dust in shadow does not vanish.** It is out of the star's light and still in the sky, so it keeps existing and
// is lit by what reaches it from elsewhere — the same floor a drawn particle carries (`StoichonRingModel.UNLIT`).
// Multiplying the radiance by zero instead made the shadow a hole in the band rather than a dark part of it.
const float UNLIT_FLOOR = 0.04;
// Where the radial structure lives, relative to the band's width: ringlets per unit of normalised radius.
const float RINGLET_FREQUENCY = 260.0;
const float WAVE_FREQUENCY = 9.0;
const float GRAIN_FREQUENCY = 900.0;

varying vec3 v_local;

float hash11(float x) {
	return fract(sin(x * 127.1) * 43758.5453);
}

// Value noise in one dimension: the ringlet field.
float noise1(float x) {
	float cell = floor(x);
	float f = x - cell;
	f = f * f * (3.0 - 2.0 * f);
	return mix(hash11(cell), hash11(cell + 1.0), f);
}

float hash21(vec2 p) {
	return fract(sin(dot(p, vec2(41.7, 289.3))) * 43758.5453);
}

// Value noise in two: the grain and the waves.
float noise2(vec2 p) {
	vec2 cell = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(
		mix(hash21(cell), hash21(cell + vec2(1.0, 0.0)), f.x),
		mix(hash21(cell + vec2(0.0, 1.0)), hash21(cell + vec2(1.0, 1.0)), f.x),
		f.y
	);
}

void vertex() {
	// Model space: the sheet lies in this node's x-y plane, so `v_local` carries the radius and the azimuth
	// into the fragment stage, where `VERTEX` would already be in view space.
	v_local = VERTEX;
}

void fragment() {
	float radius = length(v_local.xy);
	float azimuth = atan(v_local.y, v_local.x);
	float width = max(u_outer - u_inner, 1.0);
	float t = clamp((radius - u_inner) / width, 0.0, 1.0);

	// **Soft edges**, so a band has no cut rim: the sheet fades over the outer few percent of its width and at
	// both ends.
	float edges = smoothstep(0.0, 0.02, t) * smoothstep(1.0, 0.98, t);

	// **Ringlets**: one-dimensional in radius, at a frequency tuned so a band holds a few hundred of them, and
	// broken up so they are not a comb.
	float ringlets = 0.55
		+ 0.45 * noise1(t * RINGLET_FREQUENCY)
		+ 0.28 * noise1(t * RINGLET_FREQUENCY * 2.7 + 11.0)
		+ 0.16 * noise1(t * RINGLET_FREQUENCY * 7.3 + 31.0);
	// **Waves**: low frequency in radius and in azimuth — the density waves and plateaus a real band has, which
	// are what make its brightness uneven along its length.
	float waves = 0.85 + 0.30 * noise2(vec2(t * WAVE_FREQUENCY, azimuth * 1.6));
	// **Grain**: fine, two-dimensional, so the sheet has texture at the pixel scale.
	float grain = 0.90 + 0.20 * noise2(vec2(t * GRAIN_FREQUENCY, azimuth * 60.0));

	// The band's optical depth at this point — the profile, the structure, and nothing else.
	float tau = u_tau * edges * ringlets * waves * grain;

	// The eye's elevation above the plane, and the star's: `mu0` is one number for the band, `mu` is per pixel.
	float mu = max(abs(dot(normalize(u_eye_local - v_local), vec3(0.0, 0.0, 1.0))), MIN_COSINE);
	float mu0 = max(abs(u_star_local.z), MIN_COSINE);

	// **The slab's reflectance**, the dust's own law — see `StoichonRingModel.reflectance`.
	float reflectance = 0.25 * mu0 / (mu0 + mu) * (1.0 - exp(-tau * (1.0 / mu0 + 1.0 / mu)));
	vec3 radiance = u_illuminance * u_bond_colour * reflectance / (PI_F * UNIT_LUX_PER_SR);

	// **The planet's shadow is a cylinder of its radius along the star's direction** — exact for a sphere and a star
	// at infinity, and the only shadow a sheet needs: a point is dark when it is behind the planet along that line.
	vec3 star_local = normalize(u_star_local);
	float along = dot(v_local, star_local);
	float perp = length(v_local - star_local * along);
	float in_shadow = (along < 0.0 && perp < u_planet_radius) ? 0.0 : 1.0;
	// The floor, not zero: the band's shadow is a dark part of it, not a gap.
	float lit = mix(UNLIT_FLOOR, 1.0, in_shadow);

	// **The dust opens up with the DISTANCE FROM THE EYE TO THE BAND**, not with height above its plane. Those are
	// different questions and only one of them was asked: a ship beside a rock 50 m from the plane but well down in
	// the band's radial extent is *inside* the medium, and a height test would call that far away. So the distance is
	// the eye's straight-line distance to the nearest point of the annulus — the radial excess beyond the band's inner
	// or outer edge, and the height above the plane, together.
	// **EACH PIXEL KNOWS ITS OWN DISTANCE FROM THE EYE**, and the ramp uses it: `length(v_local - u_eye_local)` is the
	// distance to the dust at that pixel, so the gradient falls out by itself — the band in front of you is thin
	// enough to see through, the same band a hundred thousand kilometres away is a wall. Measuring the eye's distance
	// to the band instead gave the whole band one opacity, which is why a band seen along its length could not be
	// see-through anywhere and looked like one flat surface.
	float near_share = clamp(length(v_local - u_eye_local) / max(u_near_range, 1.0), 0.0, 1.0);
	float near_cap = mix(0.0, 1.0, smoothstep(0.0, 1.0, near_share));

	// The sheet removes what is behind it by its own opacity and adds its reflectance over the alpha.
	//
	// **The near rule is a CAP on the alpha, not a scale on the tau**, and that distinction is the whole of getting
	// it to work: down in the plane the view is grazing by definition, `mu` is at its floor, and `exp(-tau/mu)`
	// saturates however small `tau` is — so scaling the optical depth changed nothing at the one place the rule
	// exists for. Capping the opacity says what was meant: near the band you see through it, whatever the aspect.
	float alpha_full = 1.0 - exp(-tau / mu);
	float alpha = min(alpha_full, near_cap);
	// **And the band's light follows its opacity down.** A medium that blocks less also scatters less: capping only
	// the alpha left the band exactly as bright while letting 90 % of what was behind it through, which reads as a
	// bright fog wall and not as thinned dust — the rocks were visible only where they were brighter than the haze.
	// So the radiance is scaled by the same fraction the opacity lost.
	radiance *= alpha / max(alpha_full, 1.0e-4);
	ALBEDO = radiance * lit / max(alpha, 1.0e-3);
	ALPHA = alpha;
}
