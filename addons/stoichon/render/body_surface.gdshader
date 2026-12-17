shader_type spatial;
render_mode cull_back, diffuse_burley, specular_schlick_ggx;

// **The ground, stripped to its bare sphere on 2026-12-17, while the surface is written again from scratch.**
//
// What is here is what `flat` mode always drew: the body's derived albedo, its derived land roughness and
// specular, and the geometric normal — the direction from the body's centre. No height field, no map, no
// ramp, no relief, no air. The surface's requirements live in the vault's `Surface Plan`; the code that
// was stripped is in `git log -- addons/stoichon/render/body_surface.gdshader`.

uniform vec3 base_color : source_color = vec3(0.5, 0.5, 0.5);
uniform float land_roughness : hint_range(0.0, 1.0) = 0.9;
uniform float land_specular : hint_range(0.0, 1.0) = 0.15;

// **The point the vertices are measured from**, in model space — the node's own origin, published with the
// transform. The mesh carries no normal array: a vertex is metres from that origin, so the direction from the
// body's centre is `VERTEX + patch_origin`, and on a sphere that direction IS the normal.
uniform vec3 patch_origin = vec3(0.0);


void vertex() {
	// **The normal IS the direction**, and it has to be set here: `NORMAL` inside `fragment()` is in VIEW space.
	NORMAL = normalize(VERTEX + patch_origin);
}


void fragment() {
	ALBEDO = base_color;
	ROUGHNESS = land_roughness;
	SPECULAR = land_specular;
}
