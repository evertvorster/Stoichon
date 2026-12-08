// Stoichon's sky: the far half of a body's air, seen from inside it.
//
// **Stoichon's own file — edit it here.** Godot 4 sky host: a ShaderMaterial on a Sky resource with
// background_mode = BG_SKY. Returns LINEAR HDR; the Environment tone maps the whole frame, so tone
// mapping here would apply the curve twice.
//
// ---------------------------------------------------------------- WHAT IT IS
//
// **A body's air, seen from inside it** — the far half of the atmosphere, everything beyond the
// nearest drawn surface. The near half is `air_shell.gdshader`'s, and the split is the point: a sky
// shader is drawn behind all geometry, so a deck on a mesh composites over it correctly.
//
// **The stars are not here.** They were, as a per-pixel cell search, and they left because a lattice
// makes the pixel the unit: a star near a cell boundary is visited by some of the pixels that should
// carry it and not others, which reads as stars dimming and a few vanishing as the camera turns. They
// are drawn as objects now — one quad each — by `addons/stoichon/celestial/shaders/catalog_star.gdshader`.
//
// **What is left is physical, not display referred**: the in-scatter is in the same currency as the
// atmosphere pass, so the frame's exposure decides what you can see. Nothing here knows the exposure.
//
// ---------------------------------------------------------------- LICENCE
// GPL-3.0-or-later. The star DATA beside it is CC BY-SA 4.0 — see PROVENANCE.md.
shader_type sky;
#include "res://addons/stoichon/render/radiance.gdshaderinc"

// ===== THE AIR, IN THE SKY SLOT ===================================================
//
// **The sky slot draws the FAR half of the atmosphere — everything beyond the nearest
// drawn surface — and `air_shell.gdshader` draws the NEAR half.** That split
// is what makes the medium behave the same from inside and from outside: a sky shader is
// drawn *behind* all geometry, so a cloud on a mesh composites over it correctly, which a
// post-transparent pass cannot do (it paints the whole column over the finished frame, so
// from inside a deck the sky ends up in front of the cloud).
//
// **One shader, not two**: a `Sky` holds exactly one material, so the stars and the air
// share this one. The stars are attenuated by the air they are seen through, which they
// should have been all along.
//
// Off by default (`u_air_on = 0`), so a host that has not published anything gets the star
// sky exactly as it was.
uniform float u_air_on = 0.0;
uniform vec3  u_air_rayleigh = vec3(0.0);
uniform float u_air_rayleigh_h = 8500.0;
uniform vec3  u_air_absorption = vec3(0.0);
uniform float u_air_mie = 0.0;
uniform float u_air_mie_h = 1200.0;
uniform float u_air_mie_g = 0.758;
uniform float u_air_sun_intensity = 0.0;
uniform float u_planet_radius = 6371000.0;
uniform float u_atmosphere_radius = 6471000.0;
uniform vec3  u_eye_local = vec3(0.0, 0.0, 6371000.0);
uniform vec3  u_sun_local = vec3(0.0, 1.0, 0.0);
uniform mat3  u_to_local = mat3(1.0);

vec3 air_sky(vec3 dir) {
	// **Half the steps of the shell's march, and the sky is the one place that can afford it.** `air_shell`'s 16x8
	// was measured against a converged reference for a shell that carries a limb, a horizon and a depth-clipped edge
	// in the same pixel; the sky slot has none of those — it is the smoothest thing in the frame — and it runs per
	// SKY TEXEL, for every face of the cubemap, every frame the camera turns. 8x4 is a quarter of the work, and the
	// quantity it loses is gradient smoothness, not structure.
	//
	// **If the sky banding appears near the horizon, raise `I_STEPS` first**: that is the view march, and the bands
	// would step along the view ray. `J_STEPS` only shapes the sun's own path, which varies on a coarser scale.
	const int I_STEPS = 8;
	const int J_STEPS = 4;
	const float PI_F = 3.14159265358979;

	vec3 eye = u_eye_local;
	float b = dot(dir, eye);
	float c = dot(eye, eye) - u_atmosphere_radius * u_atmosphere_radius;
	float disc = b * b - c;
	if (disc < 0.0) {
		return vec3(0.0);
	}
	float root = sqrt(disc);
	float t0 = max(-b - root, 0.0);
	float t1 = -b + root;
	// The ground ends it: below the surface there is nothing to integrate.
	float pdisc = b * b - (dot(eye, eye) - u_planet_radius * u_planet_radius);
	if (pdisc >= 0.0) {
		float phit = -b - sqrt(pdisc);
		if (phit > 0.0) {
			t1 = min(t1, phit);
		}
	}
	float span = t1 - t0;
	if (span <= 0.0) {
		return vec3(0.0);
	}

	float mu = dot(dir, u_sun_local);
	float mumu = mu * mu;
	float g = u_air_mie_g;
	float gg = g * g;
	float phase_r = 3.0 / (16.0 * PI_F) * (1.0 + mumu);
	float phase_m = 3.0 / (8.0 * PI_F) * ((1.0 - gg) * (mumu + 1.0))
		/ (pow(1.0 + gg - 2.0 * mu * g, 1.5) * (2.0 + gg));

	vec3 sum_r = vec3(0.0);
	vec3 sum_m = vec3(0.0);
	float depth_r = 0.0;
	float depth_m = 0.0;
	for (int i = 0; i < I_STEPS; i++) {
		float f0 = float(i) / float(I_STEPS);
		float f1 = float(i + 1) / float(I_STEPS);
		float a0 = t0 + span * f0 * f0;
		float a1 = t0 + span * f1 * f1;
		float step_size = a1 - a0;
		if (step_size <= 0.0) {
			continue;
		}
		vec3 position = eye + dir * (a0 + step_size * 0.5);
		float height = max(length(position) - u_planet_radius, 0.0);
		float dr = exp(-height / max(u_air_rayleigh_h, 1.0));
		float dm = exp(-height / max(u_air_mie_h, 1.0));
		depth_r += dr * step_size;
		depth_m += dm * step_size;
		// The sun's path from this sample, coarsely.
		float sb = dot(u_sun_local, position);
		float sc = dot(position, position) - u_atmosphere_radius * u_atmosphere_radius;
		float sd = sb * sb - sc;
		float sun_step = sd > 0.0 ? (-sb + sqrt(sd)) / float(J_STEPS) : 0.0;
		float sun_r = 0.0;
		float sun_m = 0.0;
		float walked = 0.0;
		for (int j = 0; j < J_STEPS; j++) {
			float h = max(length(position + u_sun_local * (walked + sun_step * 0.5))
				- u_planet_radius, 0.0);
			sun_r += exp(-h / max(u_air_rayleigh_h, 1.0)) * sun_step;
			sun_m += exp(-h / max(u_air_mie_h, 1.0)) * sun_step;
			walked += sun_step;
		}
		vec3 attenuation = exp(-(u_air_mie * (depth_m + sun_m)
			+ (u_air_rayleigh + u_air_absorption) * (depth_r + sun_r)));
		sum_r += dr * step_size * attenuation;
		sum_m += dm * step_size * attenuation;
	}
	return (phase_r * u_air_rayleigh * sum_r + phase_m * u_air_mie * sum_m) * u_air_sun_intensity;
}

void sky() {
	// **The stars are not drawn here any more.** A per-pixel cell search makes the pixel the unit, and a star near
	// a cell boundary is then visited by some of the pixels that should carry it and not others — a lattice, which
	// reads as stars dimming and a few vanishing entirely as the camera turns. They are drawn as objects now, one
	// quad each: `StoichonCelestialDome`. What is left here is the far half of an atmosphere, which is real
	// machinery with a real model behind it and is everything a sky can still do that a mesh cannot.
	// `air_sky` returns the in-scatter along the ray in the frame's own currency — the same `sun_intensity`
	// scale the atmosphere pass uses. It used to hand back a transmittance as well; nothing read it, because the
	// air in front of a body is `air_shell.gdshader`'s. That out-parameter is gone rather than left to be mistaken
	// for a quantity the sky still computes.
	vec3 air_in_scatter = vec3(0.0);
	if (u_air_on > 0.5) {
		air_in_scatter = air_sky(u_to_local * EYEDIR);
	}
	// The air's in-scatter is already in the frame's currency (`StoichonAtmosphereModel.sky_scale`).
	COLOR = air_in_scatter;
}
