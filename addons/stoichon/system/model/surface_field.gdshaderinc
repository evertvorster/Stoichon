// **The surface height field — one field, an evaluable function of direction, band-limited by the footprint.**
//
// Every reader of the ground compiles this one file: the measurement bake, the vertex heights (the geometry and
// its normals) and the fragment shader's detail. There is no second generator and no baked height source, so the
// map, the triangles and the pixels cannot describe different planets.
//
// ## What the field is
//
//   plates + belts + fbm + craters + channels
//
// - **The spectrum is one law**: the fbm's octave amplitude falls as `gain = 2^-1/2` per octave, i.e.
//   `a(s) = s^1/2` in feature size `s`. That is the law that makes the surface zoomable: a 1 km hill carries
//   tens of metres of relief rather than millimetres, and the slope grows as the eye approaches — real
//   terrain's own property. A gain of 0.5 (the abandoned branch's number) gives the same slope at every scale,
//   which reads as uniform noise.
// - **The plates are a Voronoi partition on the sphere** — sixteen seed points, Fibonacci spread, rotated into
//   the body's own frame — and each plate carries a level. A minority stands (continents) and the rest sag
//   (basins): that is what makes the elevation histogram bimodal, which a single fbm never gives.
// - **Mountain belts where two plates meet**: the difference between the nearest and second-nearest plate's
//   dot product is the distance to the boundary in radians, so the belt falls out with no edge-distance
//   function. Inside a belt the fbm's octaves are **ridged** (`(1 - |n|)^2`), which is the one mechanism that
//   reads as a mountain crest rather than as bumpy ground — and it costs no extra noise evaluation, only a
//   different shaping of the octave already drawn.
// - **A domain warp** (three noise evaluations at a low frequency) makes the cells irregular.
// - **Craters**: jittered lattices, one per level, built *downward* from the largest scale. Level `L`'s
//   largest crater is `CRATER_MAX_RADIUS / 2^L` radians; a crater's depth is proportional to its own diameter
//   (0.2 D, saturating at a basin's few kilometres), which is what makes a size distribution zoomable. A level
//   is complete over a 2x2x2 neighbourhood when its crater radius is at most half a cell and the jitter is
//   confined to the middle half of the cell. Density is the share of cells that hold one, so the count per
//   level rises fourfold — `N(>D) ∝ D^-2` — and the whole population is cut off by the air's two floors
//   (`surface_model.gd`: the smallest impactor the column lets through, and weathering, linear in `wear`).
// - **Channels**: a canyon network cut along the zero crossings of a slow noise, gated on the liquid verdict.
//   Meandered by the warp, band-limited by its own width. Not a drainage simulation.
//
// ## Band-limiting, and why it is a subtraction
//
// Every mechanism has a feature size and fades to **zero** — never to its mean — as the footprint passes it:
// `fade(feature, footprint) = 1 - smoothstep(feature/16, feature/2, footprint)` — gone by two samples per
// feature (the sampling limit, the same law `noise.gdshaderinc` applies), and fully carried only once the
// footprint holds sixteen samples per feature. **The window is four octaves wide on purpose.** The walk's
// facet footprint steps by exactly 2x per depth, and the mechanisms sit on the same ladder (crater level L's
// cell is 0.5/2^L rad, the facet edge 0.263/2^d rad), so a one-octave window handed every crater level
// over from the fragment to the mesh in a single rebuild — 0 to 0.99 at the depth step — and the crater's
// shape and normal visibly changed as its carrier changed. A mean would be a depression that the sum over
// unresolved levels does not converge from.
//
// `surface_height(p, footprint)` is the field at one footprint. `surface_detail(p, fine, coarse)` is the
// *difference* between the field at two footprints: every component is weighted by `fade(fine) - fade(coarse)`.
// So `height(coarse) + detail(fine, coarse) == height(fine)` — exactly, by construction — for any pair of
// footprints. That is what makes the geometry and the fragment agree: the vertices carry `height(facet)` and
// the fragment adds `detail(pixel, facet)`, so the drawn height is `height(pixel)` at every distance with no
// seam, no pop and nothing left over when the two footprints meet.
//
// **`SurfaceField` is the derived half** — the body's own numbers, from the derivation (`surface_field.gd`):
//
//     seed            a seed from the body's id, so the same world is the same ground
//     radius          metres
//     amplitude       metres per field unit: `radius * RELIEF_FRACTION`, Earth's ±9 km per unit
//     wear            0..1, weathers the fbm's fine octaves and erases the craters
//     crater_density  0..1, the share of crater cells the system's age gives
//     crater_floor    metres: the smallest crater radius that survives (shielding or wear)
//     channel         0..1, the liquid verdict
//     finest          radians: the field's own smallest fbm feature (`FINEST_METRES / radius`)
//     bounding        the fBm normaliser `(1-g)/(1-g^n)` over the octaves the floor gives — computed on the host
//                     so no evaluation pays a `pow` for a number that is a constant of the body

struct SurfaceField {
	int seed;
	float radius;
	float amplitude;
	float wear;
	float crater_density;
	float crater_floor;
	float channel;
	float finest;
	float bounding;
};

const float SURFACE_TAU = 6.283185307179586;

// **One spectrum law.** `a(s) ∝ s^H` with `H = 1/2` — amplitude `2^-1/2` per octave.
const float SURFACE_GAIN = 0.7071067811865476;
const float SURFACE_LACUNARITY = 2.0;
// A guard from the finest feature and the base frequency (log2(1/finest) + slack), not a tuning knob.
const int SURFACE_MAX_OCTAVES = 24;
// A GUESS: the largest feature is one radian across, so the octave stack starts at the continent scale.
// Settled by the elevation histogram's shape against Earth's hypsometry.
const float SURFACE_BASE_FREQUENCY = 1.0;
// A GUESS: the fBm's share of the field's range — the plates carry the rest. Settled by the measured range
// against Earth's ±9 km and by the flight.
const float SURFACE_FBM_AMPLITUDE = 0.34;

// The plate partition. `SURFACE_PLATE_SCALE` is the structure's own feature (its fade), the blend is how far
// from a boundary the two levels average, the belt is how wide the mountain belt is — both in dot units, which
// near a boundary are radians.
// A GUESS: the plate count and the levels' spread — no plate model is derived yet. Settled by the elevation
// histogram's bimodality (two modes, the sea level in the gap) against Earth's hypsometry.
const int SURFACE_PLATE_COUNT = 16;
const float SURFACE_PLATE_SCALE = 0.55;
const float SURFACE_PLATE_BLEND = 0.035;
// A GUESS: how wide a mountain belt is. Settled by a flight over a continent margin.
const float SURFACE_BELT_WIDTH = 0.055;
// A GUESS: the share of plates that stand (continents). Settled by the derived sea-level percentile landing at
// the foot of the standing mode rather than in the gap.
const float SURFACE_STANDING_FRACTION = 0.34;
// A GUESS: the warp's amplitude and frequency. Settled by how irregular the plate margins look in flight.
const float SURFACE_WARP = 0.12;
const float SURFACE_WARP_FREQUENCY = 1.7;

// Weathering: octave `i` loses `exp(-wear · (freq/W)^2)` — a diffusion-shaped damping, fine octaves first, so the
// plate scale barely moves while the texture softens. `W` is where a fully weathered body loses 1/e of an octave:
// 1e5 rad^-1 is a 64 m feature on Earth, so Earth keeps its terrain down to a few tens of metres and loses the
// very finest, while an airless body (wear 0) is untouched. (The record's 120 was that same choice for an octave
// stack that topped out near 88 rad^-1; the stack now runs to the field's floor.)
// A GUESS: settled by a flight at a few hundred metres over Earth — is the finest octave too rough or too smooth.
const float SURFACE_WEAR_DAMPING_CYCLES = 100000.0;

// Craters. Level `L`'s largest crater is `SURFACE_CRATER_MAX_RADIUS / 2^L` radians; its cell is twice that.
// Depth is `0.2 · diameter = 0.4 · radius`, capped at a basin's depth. `SURFACE_CRATER_MAX_LEVELS` is where a
// float32 direction stops resolving the lattice (level 17 is a 24 m crater on Earth, a 0.03 cell quantum) —
// measured, not chosen.
// A GUESS: the top crater radius (a global basin size). Settled by the lunar crater count at a stated diameter.
const float SURFACE_CRATER_MAX_RADIUS = 0.25;
const int SURFACE_CRATER_MAX_LEVELS = 17;
// Measured on the abandoned craters branch: depth is 0.2 × the crater's own diameter.
const float SURFACE_CRATER_DEPTH_RATIO = 0.4;
// A GUESS: a basin's depth cap ("a few km"). Settled by the measured depths of lunar and Martian basins.
const float SURFACE_CRATER_MAX_DEPTH = 2500.0;
// A GUESS: the rim's height as a share of the bowl's depth. Settled by a flight with the ground at metres.
const float SURFACE_CRATER_RIM = 0.22;

// Channels: the zero crossings of a slow noise, cut to a fixed depth where the liquid verdict allows.
// A GUESS: the network's frequency, the canyon width and depth, and the width the band limit fades at — none
// derived. Settled by a flight at a few kilometres over Earth and by a canyon's measured width.
const float SURFACE_CHANNEL_FREQUENCY = 16.0;
const float SURFACE_CHANNEL_WIDTH = 0.03;
const float SURFACE_CHANNEL_DEPTH = 0.04;
const float SURFACE_CHANNEL_FEATURE = 0.004;


// A deterministic hash to [0, 1). Unsigned arithmetic wraps by definition in GLSL, and `uint()` of a negative
// int is the two's-complement value, so two devices agree bit for bit.
float surface_rand(int seed, int index) {
	uint h = uint(seed) * 2654435761u ^ uint(index) * 2246822519u;
	h ^= h >> 15u;
	h *= 3266489917u;
	h ^= h >> 13u;
	return float(h & 0xffffffu) * (1.0 / 16777216.0);
}

float surface_cell_rand(int seed, ivec3 cell, int salt) {
	uint h = uint(seed) ^ uint(cell.x) * 73856093u ^ uint(cell.y) * 19349663u
		^ uint(cell.z) * 83492791u ^ uint(salt) * 2654435761u;
	h ^= h >> 15u;
	h *= 2246822519u;
	h ^= h >> 13u;
	h *= 3266489917u;
	h ^= h >> 16u;
	return float(h & 0xffffffu) * (1.0 / 16777216.0);
}


// **The tangent frame every slope is measured in** — `t1` along longitude-ish, `t2 = p x t1`, right-handed.
// Both the vertex heights and the fragment shader build it the same way from the same direction, so a slope
// written by one is read by the other in the same basis. The reference vector flips near the poles, which is
// only a choice of basis: a vector encoded and decoded in the same frame is the same vector either way.
void surface_frame(vec3 p, out vec3 t1, out vec3 t2) {
	vec3 reference = abs(p.y) < 0.99 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
	t1 = normalize(cross(reference, p));
	t2 = cross(p, t1);
}


// The field's own octave law — full at sixteen samples per feature, gone by two. The two ends are named
// because the early-outs in `surface_fbm`/`surface_craters`/`surface_terms` test the 'fully carried' end.
const float SURFACE_FADE_FULL = 16.0;   // footprint <= feature/16
const float SURFACE_FADE_ZERO = 0.5;    // footprint >= feature/2

float surface_fade(float feature, float footprint) {
	return 1.0 - smoothstep(feature / SURFACE_FADE_FULL, feature * SURFACE_FADE_ZERO, footprint);
}


// The domain warp: a low-frequency vec3 noise added to the direction, renormalised. It is a coordinate change
// and not a component of the height, so it is never faded — the components themselves do that.
vec3 surface_warp(vec3 p, SurfaceField f) {
	vec3 n = vec3(
		fnl_os2s3(f.seed + 101, p * SURFACE_WARP_FREQUENCY),
		fnl_os2s3(f.seed + 102, p * SURFACE_WARP_FREQUENCY),
		fnl_os2s3(f.seed + 103, p * SURFACE_WARP_FREQUENCY)
	);
	return normalize(p + SURFACE_WARP * n);
}


// **The plate partition**: rotates the direction into this body's plate frame, finds the nearest and
// second-nearest of sixteen Fibonacci-spread plate centres, and returns the blended level with the belt mask
// through `belt`. The Fibonacci spread makes the cells even; the warp above makes them irregular.
float surface_plates(vec3 q, int seed, out float belt) {
	float a = surface_rand(seed, 900) * SURFACE_TAU;
	float b = (surface_rand(seed, 901) - 0.5) * SURFACE_TAU * 0.5;
	float ca = cos(a), sa = sin(a), cb = cos(b), sb = sin(b);
	vec3 r = vec3(q.x * ca + q.z * sa, q.y, q.z * ca - q.x * sa);
	r = vec3(r.x, r.y * cb - r.z * sb, r.y * sb + r.z * cb);

	// The golden angle's cosine and sine, so the spread is a rotation recurrence rather than sixteen trig calls.
	const float CG = -0.7373688780783197;
	const float SG = 0.6754902942615238;
	float phi = surface_rand(seed, 902) * SURFACE_TAU;
	float c = cos(phi);
	float s = sin(phi);

	float best = -2.0;
	float second = -2.0;
	int best_index = 0;
	int second_index = 0;
	for (int i = 0; i < SURFACE_PLATE_COUNT; i++) {
		float t = (float(i) + 0.5) / float(SURFACE_PLATE_COUNT);
		float y = 1.0 - 2.0 * t;
		float ring = sqrt(max(0.0, 1.0 - y * y));
		float d = dot(r, vec3(c * ring, y, s * ring));
		if (d > best) {
			second = best;
			second_index = best_index;
			best = d;
			best_index = i;
		} else if (d > second) {
			second = d;
			second_index = i;
		}
		float next_c = c * CG - s * SG;
		s = s * CG + c * SG;
		c = next_c;
	}
	// **A minority stands.** 34 % of the plates carry continental crust; the rest are basins. The bias is what
	// keeps the sea-level percentile inside the gap between the two modes rather than on a plate margin.
	// The levels are close enough that the sea level (a percentile of the whole distribution) lands at the
	// foot of the standing mode: continents stand ~1 km proud of the datum, not a whole mode above it — a
	// 7 km freeboard is a planet with nothing but snow above the shoreline.
	float u = surface_rand(seed, 2000 + best_index);
	float l1 = (u < SURFACE_STANDING_FRACTION)
		? 0.10 + 0.14 * surface_rand(seed, 3000 + best_index)
		: -0.42 + 0.12 * surface_rand(seed, 3000 + best_index);
	float u2 = surface_rand(seed, 2000 + second_index);
	float l2 = (u2 < SURFACE_STANDING_FRACTION)
		? 0.10 + 0.14 * surface_rand(seed, 3000 + second_index)
		: -0.42 + 0.12 * surface_rand(seed, 3000 + second_index);

	float e = max(best - second, 0.0);
	// **At the boundary the two levels average**, so the step is continuous across it; away from it the
	// nearest plate owns the point. The kink at the boundary is the plate margin, which is what a margin is.
	float blend = 1.0 - smoothstep(0.0, SURFACE_PLATE_BLEND, e);
	belt = 1.0 - smoothstep(0.0, SURFACE_BELT_WIDTH, e);
	return mix(l1, 0.5 * (l1 + l2), blend);
}


// **The fbm, with the spectrum's one law** — damped by weathering, and ridged inside the mountain belts.
float surface_fbm(vec3 q, float sp, float sc, SurfaceField f, float belt) {
	float sum = 0.0;
	float amp = f.bounding;
	float freq = SURFACE_BASE_FREQUENCY;
	for (int i = 0; i < SURFACE_MAX_OCTAVES; i++) {
		float feature = 1.0 / freq;
		if (feature < f.finest) {
			break;
		}
		// `w` is zero for every octave both footprints carry whole, and for every octave neither resolves.
		if (feature < 2.0 * sp) {
			break;
		}
		if (feature < SURFACE_FADE_FULL * sc) {
			float w = surface_fade(feature, sp) - surface_fade(feature, sc);
			if (w > 0.0) {
				float n = fnl_os2s3(f.seed + i, q * freq);
				if (belt > 0.0) {
					float ridge = 1.0 - abs(n);
					n = mix(n, ridge * ridge, belt);
				}
				float damp = f.wear > 0.0
					? exp(-f.wear * (freq / SURFACE_WEAR_DAMPING_CYCLES) * (freq / SURFACE_WEAR_DAMPING_CYCLES))
					: 1.0;
				sum += w * damp * amp * n;
			}
		}
		amp *= SURFACE_GAIN;
		freq *= SURFACE_LACUNARITY;
	}
	return sum * SURFACE_FBM_AMPLITUDE;
}


// **The crater population**: a jittered 3D lattice per level, built downward from the largest scale, each
// level's contribution fading to zero as its largest crater goes sub-pixel.
float surface_craters(vec3 p, float sp, float sc, SurfaceField f) {
	if (f.crater_density <= 0.0) {
		return 0.0;
	}
	float sum = 0.0;
	float r_max = SURFACE_CRATER_MAX_RADIUS;
	for (int level = 0; level < SURFACE_CRATER_MAX_LEVELS; level++) {
		if (r_max * f.radius < f.crater_floor) {
			break;    // this level and every finer one is below the floor
		}
		float cell = r_max * 2.0;
		float feature = cell;
		if (feature < 2.0 * sp) {
			break;    // sub-pixel: gone, and every finer level with it
		}
		if (feature < SURFACE_FADE_FULL * sc) {
			float w = surface_fade(feature, sp) - surface_fade(feature, sc);
			if (w > 0.0) {
				float level_sum = 0.0;
				int salt = level * 8;
				// **The 2x2x2 neighbourhood is complete** for radii up to half a cell with the jitter confined
				// to the middle half: offsetting the grid half a cell puts the point at most half a cell from
				// the nearest lattice centre, and no centre further than that can reach it.
				ivec3 base = ivec3(floor(p / cell - 0.5));
				for (int dz = 0; dz < 2; dz++) {
					for (int dy = 0; dy < 2; dy++) {
						for (int dx = 0; dx < 2; dx++) {
							ivec3 id = base + ivec3(dx, dy, dz);
							if (surface_cell_rand(f.seed, id, salt) > f.crater_density) {
								continue;
							}
							vec3 centre = (vec3(id) + vec3(0.25 + 0.5 * surface_cell_rand(f.seed, id, salt + 1),
								0.25 + 0.5 * surface_cell_rand(f.seed, id, salt + 2),
								0.25 + 0.5 * surface_cell_rand(f.seed, id, salt + 3))) * cell;
							float radius = cell * (0.2 + 0.3 * surface_cell_rand(f.seed, id, salt + 4));
							float t = length(p - centre) / radius;
							if (t >= 1.4) {
								continue;
							}
							// Bowl, and a raised rim at its lip — a crater is not a dimple.
							float bowl = t < 1.0 ? (t * t - 1.0) : 0.0;
							float lip = exp(-(t - 1.0) * (t - 1.0) / 0.02);
							float depth_m = min(SURFACE_CRATER_DEPTH_RATIO * radius * f.radius,
								SURFACE_CRATER_MAX_DEPTH);
							float depth = depth_m / max(f.amplitude, 1.0) * (1.0 - f.wear);
							level_sum += depth * (bowl + SURFACE_CRATER_RIM * lip);
						}
					}
				}
				sum += w * level_sum;
			}
		}
		r_max *= 0.5;
	}
	return sum;
}


// **The canyon network**: the zero crossings of a slow noise, cut where the liquid verdict allows.
float surface_channels(vec3 q, float sp, float sc, SurfaceField f) {
	if (f.channel <= 0.0) {
		return 0.0;
	}
	float w = surface_fade(SURFACE_CHANNEL_FEATURE, sp) - surface_fade(SURFACE_CHANNEL_FEATURE, sc);
	if (w <= 0.0) {
		return 0.0;
	}
	float n = fnl_os2s3(f.seed + 201, q * SURFACE_CHANNEL_FREQUENCY);
	float band = 1.0 - smoothstep(0.0, SURFACE_CHANNEL_WIDTH, abs(n));
	return -w * f.channel * SURFACE_CHANNEL_DEPTH * band * band;
}


// **The field between two footprints**: every component weighted by how much more of it the finer footprint
// resolves. `sc` at a billion radians is no coarse footprint at all (`fade(…, 1e9) == 0`), which is what
// [method surface_height] is.
float surface_terms(vec3 p, float sp, float sc, SurfaceField f) {
	float plate_w = surface_fade(SURFACE_PLATE_SCALE, sp) - surface_fade(SURFACE_PLATE_SCALE, sc);
	float channel_w = surface_fade(SURFACE_CHANNEL_FEATURE, sp) - surface_fade(SURFACE_CHANNEL_FEATURE, sc);
	// An fbm octave can only have a weight when its feature lies between the two footprints' fades.
	float lo = max(2.0 * sp, f.finest);
	float hi = min(SURFACE_FADE_FULL * sc, 1.0 / SURFACE_BASE_FREQUENCY);
	bool fbm_any = hi > lo;
	bool crater_any = f.crater_density > 0.0
		&& f.crater_floor < SURFACE_CRATER_MAX_RADIUS * f.radius
		&& 2.0 * sp < 2.0 * SURFACE_CRATER_MAX_RADIUS
		&& SURFACE_FADE_FULL * sc > 2.0 * max(f.crater_floor / max(f.radius, 1.0), 1.0e-9);
	if (plate_w <= 0.0 && channel_w <= 0.0 && !fbm_any && !crater_any) {
		return 0.0;
	}
	vec3 q = surface_warp(p, f);
	float sum = 0.0;
	float belt = 0.0;
	if (plate_w > 0.0 || fbm_any) {
		// The belt mask shapes the fbm's octaves even where the plate level itself is not in the detail.
		float level = surface_plates(q, f.seed, belt);
		sum += plate_w * level;
	}
	if (fbm_any) {
		sum += surface_fbm(q, sp, sc, f, belt);
	}
	if (crater_any) {
		sum += surface_craters(p, sp, sc, f);
	}
	if (channel_w > 0.0) {
		sum += surface_channels(q, sp, sc, f);
	}
	return sum;
}


// **The field at one footprint** — what the measurement bake and the vertex heights read.
float surface_height(vec3 p, float footprint, SurfaceField f) {
	return surface_terms(p, footprint, 1.0e9, f);
}


// **What the finer footprint resolves that the coarser one did not** — what the fragment adds to the
// interpolated vertex height.
float surface_detail(vec3 p, float fine, float coarse, SurfaceField f) {
	return surface_terms(p, fine, coarse, f);
}
