shader_type spatial;
render_mode cull_back, diffuse_burley, specular_schlick_ggx;

// **The ground.**
//
// Its own lit, opaque spatial shader: it writes ALBEDO, ROUGHNESS, SPECULAR and NORMAL and derives nothing —
// every number arrives as a uniform from `StoichonBodyRenderer.surface_material` / `StoichonSystemScene`.
//
// ## Where the height comes from
//
// **The geometry carries it.** Every vertex was translated radially on the CPU by
// `(height − sea_level) · amplitude`, where the height is `surface_height(direction, facet footprint)` — the
// field in `surface_field.gdshaderinc`, evaluated on the GPU at the vertex's own facet. Two attributes travel
// with the mesh:
//
//   UV.x   the vertex's height, in field units
//   UV.y   the footprint the vertex was band-limited at — its facet's edge, in radians
//   UV2    the surface's slope at the vertex, in the tangent frame of `surface_frame`
//
// **The fragment adds what the facet could not carry.** `surface_detail(p, footprint, UV.y, field)` is the
// field's own difference between the pixel's footprint and the facet's — the same include, the same
// mechanisms — so the drawn height is the field at the pixel's resolution at every distance, and it is
// continuous with the geometry by construction: where the two footprints meet the detail is exactly zero.
//
// The normal is the surface's own: `normalize(p − slope)`, where the slope is the vertex's (interpolated,
// smooth) plus the detail's, taken from its screen-space gradient against the tangent frame. No exaggeration
// knob and no fiction — `amplitude / radius` is the relief's real proportion, 0.14 % on Earth.
//
// ## The light
//
// - The star's own transmission goes into `AO` with `AO_LIGHT_AFFECT = 1.0` — a fraction, the star's disc
//   crossing this point's horizon, so nothing lights past the terminator and the penumbra is the star's own.
// - The air on the star's path, per channel: **brightness into `AO`, hue on `ALBEDO` at unit brightness**, so
//   the specular is dimmed too and a ridge near the terminator is orange (a scalar AO cannot redden).
// - A cloud deck's shadow multiplies the star's (`AO *= deck_shadow_factor(...)`).
// - Planetshine into `EMISSION`, the deck's own call, because the light loop's NdotL is zero at night.
// - `flat_mode` (the flat view) short-circuits all of it to the derived albedo on the bare sphere.

#include "res://addons/stoichon/system/model/noise.gdshaderinc"
#include "res://addons/stoichon/system/model/surface_field.gdshaderinc"
#include "res://addons/stoichon/render/star_transmission.gdshaderinc"
#include "res://addons/stoichon/render/cloud_coverage.gdshaderinc"
#include "res://addons/stoichon/render/deck_shadow.gdshaderinc"

// The bare sphere's colour: the body's derived albedo. What `flat` mode draws, and what anything without a
// measured surface falls back to.
uniform vec3 base_color : source_color = vec3(0.5, 0.5, 0.5);
uniform float land_roughness : hint_range(0.0, 1.0) = 0.9;
uniform float land_specular : hint_range(0.0, 1.0) = 0.15;
// **The flat view**, published by `StoichonScenePatches.publish_surface_flags`: 1 draws the derived albedo and
// nothing else. (Not named `flat`: that is a GLSL interpolation qualifier and would not compile.)
uniform float flat_mode = 0.0;

// **The point the vertices are measured from**, in model space — the node's own origin, published with the
// transform. In metres from the body's centre when added to VERTEX; the mesh carries no normal array.
uniform vec3 patch_origin = vec3(0.0);
uniform float planet_radius = 6371000.0;
// **The pixel's own angular size at the eye** — `StoichonLod.pixel_angle` for this frame, published with the
// star's direction every frame (`face_surface_star`). The footprint on the sphere is that times the distance
// over the cosine; the eye angle itself is what the star's penumbra is filtered by.
uniform float pixel_angle = 0.001;

// The field's derived parameters — the `SurfaceField` struct, one uniform each, from `StoichonSurfaceField.plan`.
uniform int field_seed = 0;
uniform float field_radius = 6371000.0;
uniform float field_amplitude = 8919.0;
uniform float field_wear = 0.0;
uniform float field_crater_density = 0.0;
uniform float field_crater_floor = 0.0;
uniform float field_channel = 0.0;
uniform float field_finest = 1.0e-6;
// The fBm normaliser, computed once in `StoichonSurfaceField.plan`.
uniform float field_bounding = 0.2929;

// **The colour ramp, built by the host from the measured distribution**: one row of RGBA, RGB the band colour
// at that height and A unused; and the shading ramp — R roughness, G specular. Both indexed by the field value
// through the measured extremes, so a band edge is a *value* every scale thresholds to the same place.
uniform sampler2D colour_ramp : filter_linear, repeat_disable;
uniform sampler2D shading_ramp : filter_linear, repeat_disable;
uniform float ramp_min = -1.0;
uniform float ramp_max = 1.0;
// Where the sea's level sits, in field units — the datum the geometry was displaced from, so a fragment knows
// its own altitude above it (the cloud shadow asks whether the ground is under the deck).
uniform float sea_level = 0.0;

varying vec3 unit_position;


void vertex() {
	// **The direction from the body's centre**, captured here because `VERTEX` inside `fragment()` is in VIEW
	// space. A vertex is metres from the near-eye origin, so `VERTEX + patch_origin` is the direction — and on
	// a sphere that direction is the normal the fragment builds the surface normal from.
	unit_position = normalize(VERTEX + patch_origin);
	NORMAL = unit_position;
}


void fragment() {
	vec3 p = normalize(unit_position);
	vec3 t1;
	vec3 t2;
	surface_frame(p, t1, t2);

	// **The pixel's footprint on the unit sphere** — the patch one pixel covers where this fragment is:
	// `pixel_angle · distance(eye → point) / cos(tilt)`. Not the angle at the eye (a thousand times too coarse
	// near the ground) and not the body's size. The eye angle stays for the star's penumbra and the sea's waves.
	vec3 to_eye = body_eye_local - p;
	float eye_distance = length(to_eye);
	vec3 eye_direction = to_eye / max(eye_distance, 1.0e-9);
	float tilt = max(dot(p, eye_direction), 0.02);
	float eye_footprint = pixel_angle / tilt;
	float footprint = max(pixel_angle * eye_distance / tilt, 1.0e-12);

	// **What the facet could not carry**, and the surface's own normal — computed in both views so the flat
	// path can short-circuit the *reads* (a Godot shader has no early return in `fragment()`).
	float detail = 0.0;
	float height = UV.x;
	vec3 normal = p;
	vec3 albedo = base_color;
	float roughness = land_roughness;
	float specular = land_specular;
	// **The flat path covers both**: the flat view, and a ground that has no heights yet (no device, or a
	// publish that failed) — a mesh with no UV carries a zero footprint, which is not a band limit any field
	// can be evaluated at.
	if (flat_mode < 0.5 && UV.y > 0.0) {
		SurfaceField field;
		field.seed = field_seed;
		field.radius = field_radius;
		field.amplitude = field_amplitude;
		field.wear = field_wear;
		field.crater_density = field_crater_density;
		field.crater_floor = field_crater_floor;
		field.channel = field_channel;
		field.finest = field_finest;
		field.bounding = field_bounding;

		// `UV.y` is the vertex's own band limit, interpolated — so the detail shrinks to exactly zero as the
		// pixel's footprint reaches the facet's, and the geometry alone is left.
		detail = surface_detail(p, footprint, max(UV.y, 1.0e-9), field);
		height = UV.x + detail;

		// **The surface's own normal** — the vertex's slope (smooth, interpolated) plus the detail's, and the
		// gradient is taken from the detail's own screen-space derivative against the tangent frame: two
		// derivatives instead of four more noise evaluations, and self-band-limiting, because the derivative of
		// a band-limited function only means anything at what the pixel resolves. The guard is RELATIVE: the
		// determinant scales as the footprint squared, so a fixed threshold skips the slope close to the camera.
		float slope_x = UV2.x;
		float slope_y = UV2.y;
		vec3 dpdx = dFdx(p);
		vec3 dpdy = dFdy(p);
		float dhdx = dFdx(detail);
		float dhdy = dFdy(detail);
		vec2 a = vec2(dot(dpdx, t1), dot(dpdx, t2));
		vec2 b = vec2(dot(dpdy, t1), dot(dpdy, t2));
		float det = a.x * b.y - a.y * b.x;
		if (abs(det) > 1.0e-6 * length(a) * length(b)) {
			float g1 = (dhdx * b.y - dhdy * a.y) / det;
			float g2 = (a.x * dhdy - b.x * dhdx) / det;
			float scale = field_amplitude / max(field_radius, 1.0);
			slope_x += g1 * scale;
			slope_y += g2 * scale;
		}
		normal = normalize(p - t1 * slope_x - t2 * slope_y);

		// **The colour and the shading, from the one measured ramp.** A value past either end clamps — a coast
		// or a peak, not a wrap.
		float t = clamp((height - ramp_min) / max(ramp_max - ramp_min, 1.0e-9), 0.0, 1.0);
		albedo = texture(colour_ramp, vec2(t, 0.5)).rgb;
		vec2 shading = texture(shading_ramp, vec2(t, 0.5)).rg;
		roughness = shading.r;
		specular = shading.g;
	}

	ALBEDO = albedo;
	ROUGHNESS = roughness;
	SPECULAR = specular;
	// **The normal is VIEW space in the fragment stage** — the ocean shader's lesson: a body-space normal read
	// there lights as though the camera were pointing somewhere else.
	NORMAL = normalize((VIEW_MATRIX * MODEL_MATRIX * vec4(normal, 0.0)).xyz);

	// **The star and the air on its path.** The occlusion is the sphere's own direction, not the shaded normal:
	// a point on a sphere sees the star iff the sphere does, so the light dies at the geometric terminator and
	// the penumbra is the star's disc. The air's share is split — brightness into AO (which the engine applies
	// to the whole light contribution, the highlight included) and only its hue on the reflectance at unit
	// brightness, so the diffuse is unchanged: `albedo · light · AO · (t/L) · L = albedo · light · t`.
	float altitude = (height - sea_level) * field_amplitude;
	vec3 air_through = star_air_transmittance(p, body_sun, air_altitude, planet_radius);
	float air_brightness = dot(air_through, vec3(0.2126, 0.7152, 0.0722));
	ALBEDO *= air_through / max(air_brightness, 1.0e-3);
	AO = star_transmission(p, body_sun, eye_footprint, planet_radius) * air_brightness;
	AO_LIGHT_AFFECT = 1.0;
	// **A cloud's shadow multiplies the star's** — a deck cannot make the sun rise. Its own altitude decides
	// whether there is a shadow to cast at all: a summit standing through the deck is not under it.
	float shadow = 1.0;
	if (deck_shadow_present()) {
		shadow = deck_shadow_factor(p, planet_radius, altitude, eye_footprint);
	}
	AO *= shadow;
	// **The night side's own light** — a moon for its planet, or the planet for its moon — into EMISSION, the
	// only place a light the star's `NdotL` zeroes can be seen.
	EMISSION = planetshine_radiance(ALBEDO, normal, planet_radius, eye_footprint);
}
