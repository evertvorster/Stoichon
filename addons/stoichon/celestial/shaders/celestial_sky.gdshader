shader_type sky;
#include "res://addons/stoichon/render/radiance.gdshaderinc"
#include "res://addons/stoichon/celestial/shaders/milky_way.gdshaderinc"
// Layer 1: the galactic band, at run time, and the empty background behind it.
//
// **The shape is not here.** `band_shape(galactic)` is in `milky_way.gdshaderinc`, which is where the
// reasoning lives too — what a real Milky Way looks like, the three layers it composites, and the galactic
// frame — because a bake consumes the same function and one explanation cannot then drift between them.
//
// What this file is: the host-facing half. It rotates `EYEDIR` into galactic coordinates once, evaluates the
// shape there, and states the band's **mean** surface brightness and its display gain, which are decisions about
// how bright the result is rather than about what the band looks like.

uniform mat3 u_galactic = mat3(1.0);

// The band's surface brightness, in lux per steradian — the *mean* over the band rather than its brightest knot.
//
// 21.5 magnitudes per square arcsecond is the measured figure for the bright band, and the whole naked-eye sky comes
// to about 2e-4 lux; the band is a large fraction of that spread over a couple of steradians, which puts its mean
// near 1.5e-4. It was 2.9e-4, the *peak*, which made the whole band read as bright as its brightest part.
uniform float u_band_radiance = 1.5e-4;
// **A display gain, and it is one.** At 1.0 this is the physical layer, which is below the bottom of an eight-bit
// frame at the exposure a star field needs: a surface that dim, spread over the whole sky, is not the same thing
// as a star.
// **The band-to-stars balance**, and the one knob to turn if it reads wrong against the star field: the band is a
// surface and the stars are points, so no exposure can make the two agree by itself — a point of light at one pixel
// is a different thing from a haze over a million of them. Evert, 2026-11-21: *"Its too bright, though, when
// compared to the stars around it"* — at 30 it was.
uniform float u_gain = 10.0;

// **The band is evaluated, not sampled from a bake.** A bake existed and was never built by anything: the
// host's `_bake_maps()` had no caller. See `celestial_dome.gd`.

const float LUX_PER_ENGINE_UNIT = 100000.0 / 3.14159265358979;

void sky() {
	// The band is defined in galactic coordinates, so the rotation happens here, once, and the shape function stays
	// a function of the galactic direction alone.
	vec3 galactic = normalize(u_galactic * normalize(EYEDIR));
	vec3 shape = band_shape(galactic);
	COLOR = shape * (u_band_radiance * u_gain * RADIANCE_GAIN / LUX_PER_ENGINE_UNIT);
}
