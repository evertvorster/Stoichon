// **The cloud map's own `(u, v)`, as a pure function — one home for two kinds of consumer.**
//
// `u` runs around the equator from the +x axis, `v` from the north pole down. The deck samples the map with it, and
// so does the fog's density lookup in the composition pass's kernel — the second of those is a raw `RenderingDevice`
// shader, which cannot read a `.gdshaderinc` that declares `uniform`s or uses Godot's built-ins. Hence a file with
// neither: its own two constants, nothing else, `#include`d on the Godot side and concatenated as text on the other.
//
// Evert, 2026-12-05: *"the shader knows how deep the cloud is at the camera… why are we sampling the texel?"* — it
// should be the same arithmetic in both places, and this is the arithmetic.
const float CLOUD_UV_TAU = 6.283185307179586;
const float CLOUD_UV_PI = 3.141592653589793;

vec2 cloud_map_uv(vec3 p) {
	return vec2(
		0.5 + atan(p.z, p.x) / CLOUD_UV_TAU,
		0.5 - asin(clamp(p.y, -1.0, 1.0)) / CLOUD_UV_PI
	);
}


// **Whether the map's value at that texel is cloud**, through the same ramp the deck draws with: the layer's own
// threshold and softness, so the fog exists exactly where the deck would have drawn cloud.
// **The parameter names are not `threshold`/`softness` on purpose**: GLSL puts parameters in the same namespace as
// globals, so a function whose parameter is called `threshold` cannot be compiled by a shader that declares
// `uniform float threshold` — a redefinition error, and one this include hit immediately.
float cloud_covered(float field, float layer_threshold, float layer_softness) {
	return smoothstep(
		layer_threshold - layer_softness, layer_threshold + layer_softness, field
	);
}
