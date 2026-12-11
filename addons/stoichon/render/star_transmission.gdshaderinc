// **How much of the star's own disk reaches a point on a body's surface** — the occlusion half of
// `Lighting Plan` §3.1's transmission primitive, at the one place where it is exact.
//
// ---------------------------------------------------------------- what this answers
//
// A surface shader lights a sphere, and its `NORMAL` is a **shading fiction**: `body_surface.gdshader` tilts
// it by the ground's own slope, because a body whose real relief is 0.14 % of its radius would otherwise
// shade like a billiard ball. A tilted normal faces the star from *past* the geometric terminator, so a
// ridge that should be in darkness is drawn lit — thin bright outlines tracing every coastline in the
// planet's dark half. Two flights have reported it, and `relief_exaggeration` 12 -> 5 with a 19° clamp
// (2026-10-19) only narrowed it, because **a clamp cannot relate a lean to the star it is leaning toward**.
//
// So the light itself has to be zero where the geometry says the star is below the horizon, and then no
// normal above it can invent any. That is what this file computes, and it is why it is applied to the light
// — through `AO`, which the engine turns into a direct-light occlusion before the light loop — and not to
// the normal. Keeping the tilt is deliberate: the relief is what makes the ground look like ground.
//
// ---------------------------------------------------------------- why a fraction and not a step
//
// The star is a disk, not a point, so a surface point sees it *partly* as it crosses the limb. The penumbra
// is the star's own angular radius, and that is not a constant: `asin(R_star / d)` differs **77x across
// Sol** (0.687° at Mercury, 0.0089° at Neptune), so the host publishes it per body from
// `StoichonLod.angular_radius` — the same call that feeds the light's own `light_angular_distance`, so the
// band a surface shades with and the softness the engine's shadow would use cannot disagree.
//
// **And the band is filtered by what a pixel can resolve, in the same expression.** The penumbra is
// `2 · star_angle · disc_radius_px` wide, so on a disc filling the frame it is several pixels and must be
// drawn, and past about a 107 px disc radius (Sol from Earth) it is narrower than one pixel — where the
// correct answer is the filtered step and not a sampled band. The transition is therefore the WIDER of the
// two, which is the same shape as the detail ladder's own footprint fade. No branch, no distance gate, no
// second threshold.
//
// **It also removes a defect the fix would otherwise create.** This factor multiplies the *tilted* normal's
// light, so a one-pixel cut would land exactly where per-pixel tilt decides which neighbour is lit — a new
// ragged line drawn along the terminator. The penumbra spans that place by construction; and because it is
// centred on the horizon and reaches full only at `+star_angle`, it dims nothing on the day side beyond the
// star's own width.

// The star's angular radius, in radians, as seen from this body. **Zero is the honest default**: a material
// whose publish was missed then draws a point star — a one-pixel filtered step — rather than a soft edge
// sized by a number nobody supplied.
uniform float star_angle = 0.0;

// **The star's direction in the body's own frame**, which is the frame every direction on these surfaces is
// measured in — `unit_position` for the land and the sea, `p` for a deck. It lives here rather than in
// `deck_shadow.gdshaderinc` because it has three consumers now: a shadow is offset along it, the occlusion
// below needs it, and so does the air's own extinction. **Include this file before `deck_shadow`** in a
// shader that wants both: the shadow's functions read it and a shader is compiled top to bottom.
//
// It used to be `deck_sun`, and the name is what allowed the surface's publish to sit inside the deck's own
// per-frame call — where an airless body, having no deck, never got it and kept the default `Vector3.UP`.
uniform vec3 body_sun = vec3(0.0, 1.0, 0.0);

// ===== THE AIR'S SHARE OF THE STAR'S LIGHT =========================================
//
// **The light a surface or a cloud is drawn in is the light that REACHES it**, and on the way in the air has
// taken its share: blue first, then green, then red — which is why a ridge near the terminator is not white,
// and why a cloud on the far limb of a lit planet is dim and orange instead of a bright spot. Evert,
// 2026-10-25: *"Clouds lit from the side firstly have less light hitting them from the absorption from the
// atmosphere, and their own absorption makes them darker, so you should never see bright spots for these
// clouds from the far side of the planet."*
//
// **The numbers are the pass's, from `body.air`** — the same dictionary `StoichonAtmospherePass` is fed — so
// the ground and the sky over it cannot disagree about how thick the air is. **The law is
// `StoichonAtmosphereModel`'s**, which is where it is tested; what is here is its transcription, and the one
// thing that must not drift is the shape.
//
// **Zero is the degenerate case, not a branch**: an airless body's coefficients are zero, every optical depth
// is zero, and the transmittance is exactly 1.
#include "res://addons/stoichon/render/air_optics.gdshaderinc"

uniform vec3 air_rayleigh = vec3(0.0);
uniform float air_rayleigh_height = 0.0;
uniform vec3 air_absorption = vec3(0.0);
uniform float air_mie = 0.0;
uniform float air_mie_height = 0.0;
// Metres above this body's surface — 0 for the ground and the sea, the deck's own base height for a cloud.
uniform float air_altitude = 0.0;

const float STAR_MIN_HALF_WIDTH = 1.0e-6;

// **The air mass is `cloud_air_mass`'s**, and it is documented once, where the law is
// (`air_optics.gdshaderinc`). A forwarder with its own copy of that note used to sit here; it had no callers.
// The one thing worth repeating: its denominator is floored so an airless body's zero scale height gives a
// *finite* mass, which the caller's zero column then multiplies away (a NaN there was Luna's white halo).


// **What survives the trip down to this point**, per channel.
//
// `dip` is how far below the vertical horizon the star reaches a point at this altitude — the tangent clears
// the ground for a point above it, which is why a cloud stays lit a degree or so after the ground beneath it
// has gone dark. Applied as a shift of the elevation, which gets both ends right (0 at the local horizon, 1
// overhead) and the middle to well inside the model's own tolerance.
//
// Above the local horizon the path is the vertical column, `H*exp(-h/H)`, times the air mass through the
// elevation, and it grows without bound as the star sets — so the light dies continuously into the sunset
// rather than being cut.
vec3 star_air_transmittance(vec3 up, vec3 star_direction, float altitude, float solid_radius) {
	// **The law is `air_optics.gdshaderinc`'s**, shared with the composition pass's kernel — one transcription, so the
	// fog, the deck, the shell and the surface cannot come to disagree about how orange the sunset is.
	return cloud_air_sun_transmittance(
		air_rayleigh, air_rayleigh_height, air_absorption, air_mie, air_mie_height,
		dot(up, star_direction), altitude, solid_radius
	);
}


// The fraction of the star's disk above the horizon at a point whose unit normal is `up`, given the star's
// direction in the same frame, the angle one pixel spans there, and the body's solid radius. Both callers already
// carry that angle for their own detail ladders — `length(dFdx(up))` — so this adds no measurement of its own.
//
// **The horizon is the point's OWN, and that is the altitude's, not the ground's.** The elevation gains
// `cloud_air_dip(air_altitude, solid_radius)` — the same dip the light's colour is computed with — so the occlusion
// and the transmittance cannot disagree about where the sun set. Without it the transmittance handed out sunset light
// for two degrees of arc after this function had zeroed it, which is why a high cirrus sheet never showed its colour
// at the terminator (Evert, 2026-12-10). An airless body's altitude 0 makes it exactly 0, so the ground and the sea
// are unchanged.
//
// **The circular segment, exactly**: with the star's centre at elevation `e` and its disk of radius `h`, the
// fraction is `(acos(t) − t·sqrt(1 − t²)) / π` at `t = −e / h`. It is 0.5 at the horizon and saturates half
// a width either side, so it can never overshoot 1 or go negative — which is what makes it safe to use as a
// light occlusion rather than a shading suggestion.
float star_transmission(vec3 up, vec3 star_direction, float pixel_angle, float solid_radius) {
	// **An angle, because the half-width is one.** A raw `dot` is a sine, and comparing a sine against a
	// radian is a 1e-5 relative error at α = 0.005 and a wrong answer once the pixel is the wider term.
	float elevation = asin(clamp(dot(up, star_direction), -1.0, 1.0))
		+ cloud_air_dip(air_altitude, solid_radius);
	float half_width = max(star_angle, pixel_angle * 0.5);
	float t = clamp(-elevation / max(half_width, STAR_MIN_HALF_WIDTH), -1.0, 1.0);
	return (acos(t) - t * sqrt(max(1.0 - t * t, 0.0))) / PI;
}

// ===== PLANETSHINE — THE SAME TWO LAWS ON ANOTHER DIRECTION ===========================
//
// **A body's night side is lit by its neighbour** — a moon for its planet, or the planet for its moon, the two directions
// of one law (`StoichonSystemScene._planetshine` chooses which). And one body's light on another is the star's own laws
// applied to a second direction: its own horizon (`star_transmission`), its own path through the air
// (`star_air_transmittance`, which is why a moonrise is yellow), and a Lambert cosine. `StoichonSystemScene._planetshine` derives the pair every frame and
// `StoichonBodyRenderer.face_planetshine` writes it to every material a body wears.
//
// **`planetshine_light` is the frame's value of a white Lambertian's radiance** under the illuminator's illuminance at the body —
// `StoichonRadiance.frame(E/π)` — so `albedo · planetshine_light · cos` is the surface's radiance and the two π's cancel.
// **Zero is a body with no children**, which makes every function here a multiply by nothing.
uniform vec3 planetshine_direction = vec3(0.0, 1.0, 0.0);
uniform float planetshine_light = 0.0;


// **A neighbouring body's light on a surface, in the frame's currency** — the one place the ground and a cloud deck get
// it, so the two cannot disagree about the same moon or the same planet.
//
// `up` is the surface's normal **in the body's own frame**, which is the frame every direction here is measured in, and
// `pixel_angle` is the same footprint the star's own occlusion is filtered by. `solid_radius` is passed rather than
// read, because this file may not declare `planet_radius` — the land and the sea already do, and a uniform declared
// twice in one program is a redefinition error.
//
// **The illuminator is taken as a POINT, and what that costs is the EDGE, not the amount.** `StoichonLuminance.irradiance`
// hands over the disc's whole flux over its own solid angle, which is exactly what a point source of that brightness would
// emit — so the brightness is right for any disc. What a point cannot reproduce is the **penumbra**: a moon's half-degree
// disc makes a terminator of half a degree, and **Saturn's 5.4 degrees from Titan** makes one of 5.4, where this gives
// both a hard edge. Named rather than fixed: a disc needs the segment law `star_transmission` already holds, on the
// illuminator's angular radius, and that is a slice of its own.
//
// **It belongs in `EMISSION`** and not in `ALBEDO`: the light loop multiplies `ALBEDO` by the *star's* `NdotL`, and at
// night that is zero for the whole hemisphere this is meant to light.
vec3 planetshine_radiance(vec3 albedo, vec3 up, float solid_radius, float pixel_angle) {
	if (planetshine_light <= 0.0) {
		return vec3(0.0);
	}
	float cosine = clamp(dot(up, planetshine_direction), 0.0, 1.0);
	if (cosine <= 0.0) {
		return vec3(0.0);
	}
	return albedo * planetshine_light
		* star_air_transmittance(up, planetshine_direction, air_altitude, solid_radius)
		* star_transmission(up, planetshine_direction, pixel_angle, solid_radius)
		* cosine;
}
