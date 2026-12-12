// **The cloud map's own `(u, v)`, as a pure function — one home for every consumer.**
//
// `u` runs around the equator from the +x axis, `v` from the north pole down. The deck samples the map with it, the
// local cloud volume samples the same map with it, and the ground's shadow reads it through `deck_shadow` — one
// arithmetic, so a deck, a volume and the shadow it casts cannot land the cloud in three places.
//
// It carries no `uniform`s and uses no Godot built-ins, so a raw `RenderingDevice` kernel could concatenate it as text
// if one ever needs it — which the composition pass's fog kernel did until the fog was deleted on 2026-12-12. That is
// the shape to keep it in: pure functions, `#include`d or concatenated, never a second copy.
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
// threshold and softness, so the volume exists exactly where the deck would have drawn cloud.
// **The parameter names are not `threshold`/`softness` on purpose**: GLSL puts parameters in the same namespace as
// globals, so a function whose parameter is called `threshold` cannot be compiled by a shader that declares
// `uniform float threshold` — a redefinition error, and one this include hit immediately.
float cloud_covered(float field, float layer_threshold, float layer_softness) {
	return smoothstep(
		layer_threshold - layer_softness, layer_threshold + layer_softness, field
	);
}
