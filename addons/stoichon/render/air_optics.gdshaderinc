// **The air's own optics, as pure functions — one law, four consumers.**
//
// The same arithmetic was written out three times: in `StoichonAtmosphereModel.sun_transmittance()` on the CPU, in
// `star_transmission.gdshaderinc` for the Godot shaders, and again in the composition pass's kernel. Evert,
// 2026-12-04: *"Seems silly that we can't just read what the shader already compiles, why do we have to re-invent the
// wheel?"*
//
// So the law lives here, with **no `uniform`s and no engine syntax**, which is what makes it usable from two kinds of
// consumer: `.gdshader`/`.gdshaderinc` (through `#include`) and a raw `RenderingDevice` compute kernel (which
// `StoichonCloudGpu`-style concatenation builds by pasting this file's text in front of its own `#version 450` body).
// A file that declared `uniform` could do only the first.
//
// The GDScript transcription in `StoichonAtmosphereModel` stays where it is: it is the tested authority, and this is
// that law's transcription in GLSL, as it always was — what changed is that there is now one transcription of it
// instead of three.


// **The air mass of a spherical exponential atmosphere**, approximated in closed form: `1` overhead,
// `sqrt(pi R / 2H)` at the horizon (34 for Earth, against the Chapman function's 38), monotone between, and within
// ~20 % of the exact integral everywhere. The plane-parallel `1/cos` it replaces is *unbounded* at the horizon and
// wrong by a factor of two a few degrees above it — and the horizon is the whole point.
//
// **The denominator is FLOORED, and that is the bug that made Luna glow**: an airless body has a zero scale height,
// so the horizon term is zero — and on the night side `mu` clamps to zero as well, so the mass is `1/sqrt(0)` =
// infinity and the caller's own zero column turns it into `0 * inf` = NaN, which rides through `exp` into `ALBEDO`
// and comes out of the tonemap as a bloomed white halo around a black disc.
// **`AIR_PI`, not `PI`.** `PI` is Godot's shader built-in and does not exist in a raw `RenderingDevice` kernel —
// defining a constant called `PI` here would collide with it on the Godot side instead. One name that exists in both.
const float AIR_PI = 3.141592653589793;

float cloud_air_mass(float mu, float scale_height, float solid_radius) {
	return inversesqrt(mu * mu + max(2.0 * scale_height / (AIR_PI * max(solid_radius, 1.0)), 1.0e-12));
}


// **How far BELOW the vertical horizon the star reaches a point at `altitude`** — the tangent clears the ground for a
// point above it, which is why a cloud stays lit a degree or so after the ground beneath it has gone dark, and 2.8
// degrees at Earth's ice sheet. `sqrt(1 - (R/(R+h))^2)`, which is `sqrt(2h/R)` to better than a percent at any
// altitude this project draws.
//
// **One home, and that is not tidiness.** The light's COLOUR (`cloud_air_sun_transmittance`) and the light's OCCLUSION
// (`star_transmission`) have to agree about where the horizon is: with the dip only in the colour, the transmittance
// kept handing out sunset light for two degrees of arc after the occlusion had multiplied it by zero, so a high cloud
// that should keep its warm light past the ground's sunset simply went dark. Evert, 2026-12-10: *"the cirrus clouds
// never seem to change colors near the terminator"* — its colour lives in that missing band.
float cloud_air_dip(float altitude, float solid_radius) {
	float ratio = solid_radius / max(solid_radius + max(altitude, 0.0), 1.0e-3);
	return sqrt(max(1.0 - ratio * ratio, 0.0));
}


// **What survives the trip down to a point at `altitude`, per channel**, given the cosine of the star's elevation
// there. Per channel and not a scalar, because that difference *is* the sunset: on Earth at the horizon the blue is
// cut by ~140x and the red by ~7x, so the light that arrives is orange and dim rather than white.
//
// `dip` is how far below the vertical horizon the star reaches a point at this altitude — see `cloud_air_dip`, which
// both halves of the light read.
//
// Above the local horizon the path is the vertical column, `H * exp(-h/H)`, times the air mass through the
// elevation, and it grows without bound as the star sets — so the light dies continuously into the sunset rather
// than being cut. A zero scale height is an airless body: the column is zero, not a division.
vec3 cloud_air_sun_transmittance(
	vec3 rayleigh, float rayleigh_height, vec3 absorption, float mie, float mie_height,
	float cos_elevation, float altitude, float solid_radius
) {
	float height = max(altitude, 0.0);
	float dip = cloud_air_dip(altitude, solid_radius);
	float mu = clamp(cos_elevation + dip, 0.0, 1.0);
	float rayleigh_path = rayleigh_height * exp(-height / max(rayleigh_height, 1.0e-3))
		* cloud_air_mass(mu, rayleigh_height, solid_radius);
	float mie_path = mie_height * exp(-height / max(mie_height, 1.0e-3))
		* cloud_air_mass(mu, mie_height, solid_radius);
	return exp(-(rayleigh + absorption) * rayleigh_path - vec3(mie) * mie_path);
}
