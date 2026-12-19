shader_type canvas_item;
// A faint direction-space dust wash behind the star map. One analytic noise sample per pixel —
// not a volume march: the map is a 2D screen, and this only needs to read as a dusty medium.
#include "res://addons/stoichon/system/model/noise.gdshaderinc"

uniform vec3 view_right = vec3(1.0, 0.0, 0.0);
uniform vec3 view_up = vec3(0.0, 1.0, 0.0);
uniform vec3 view_forward = vec3(0.0, 0.0, -1.0);
uniform float aspect = 1.7777778;
uniform float tan_half_fov = 0.7002075;
uniform float zoom = 1.0;
uniform vec3 base_colour = vec3(0.008, 0.010, 0.022);
// A GUESS: dust colour and strength are visual tuning; settle in flight.
uniform vec3 dust_colour = vec3(0.055, 0.075, 0.11);
uniform float dust_strength = 0.55;

void fragment() {
	// The map canvas draws its own rays from the same centre and basis, so the dust turns with the view.
	vec2 ndc = vec2(UV.x * 2.0 - 1.0, 1.0 - UV.y * 2.0);
	float scale = tan_half_fov / max(zoom, 0.001);
	vec3 ray = normalize(
		view_right * (ndc.x * aspect * scale) + view_up * (ndc.y * scale) + view_forward
	);
	float cloud = fnl_fbm3(ray, 1701, 2.4, 3, 0.5, 2.0, 1.75);
	float dust = smoothstep(-0.15, 0.55, cloud);
	COLOR = vec4(mix(base_colour, dust_colour, dust * dust_strength), 1.0);
}
