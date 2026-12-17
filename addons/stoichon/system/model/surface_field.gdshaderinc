// **The surface height field, as GLSL** — and the *single* implementation of it.
//
// Two consumers, and neither is a reimplementation:
//
//  - `StoichonSurfaceGpu` compiles it inside a compute kernel and bakes the whole-body map from it;
//  - `body_surface.gdshader` includes it for the detail below the map's own Nyquist.
//
// The GDScript side (`StoichonSurfaceField`) owns the **numbers** — the frequencies, the octave counts, the
// strengths, the FBM normalisers — and hands them over as a `SurfacePlan`. A constant typed in here would
// be a second copy of a number the plan already knows, and it would drift away from the one the tests
// check.
//
// **Everything is sampled on the UNIT SPHERE**, never in world metres: a planet is millions of metres
// across and the field is tens of features, so world sampling lands adjacent pixels in unrelated voxels —
// a cloud of dots rather than structure, and worse at astronomical coordinates where a float has metres of
// resolution. The unit direction is the one coordinate this field has.
//
// ## Land is not cloud, and the mechanisms are not the cloud field's
//
// The only thing this shares with the cloud field is `noise.gdshaderinc` — a FastNoiseLite primitive, which
// is a *noise function*, not weather. Everything the clouds are built from is wrong here, and none of it is
// used:
//
//  - **no zonal stretch.** `StoichonCloudField` squeezes latitude so its features are drawn out east-west,
//    because a jet does that. **Land has no jet**: a continent is as wide as it is, and a stretched one
//    would read as weather painted onto the ground.
//  - **no advection, no eddies, no vortices.** A cloud is carried and torn; a plate is not. What moves rock
//    is tectonic, and it moves it at plate boundaries.
//  - **no bands.** Latitude structure in a cloud field is a circulation cell. Here latitude enters through
//    nothing at all — a body's land would look the same from any axis, because a rotating sphere tessellates
//    the same way whichever way you spin it.
//
// What replaces them is **geology, in three mechanisms:**
//
//  - **Plates** — a Voronoi partition of the sphere (`Procedural Generation` §"Voronoi": *"a planet's biome
//    or terrain zones are a partition of a sphere, and spherical Voronoi is the honest way to make one"*).
//    Each plate carries a level, standing or sagging, which is what makes the elevation histogram
//    **bimodal** — continents and ocean basins, which is Earth's own hypsometric signature and the reason a
//    single fbm never looks like a planet.
//  - **Mountain belts along the boundaries**, because that is where rock is deformed: `ridged` noise
//    multiplied by how close the sample is to a plate edge, and by nothing else.
//  - **Ridged noise for the crests themselves** (`1 - |n|`, squared), which is the one mechanism that reads
//    as "mountain" rather than as "bumpy".
//  - **A region term**, slower than a plate, multiplied into the level — so one continent stands higher than
//    another and one basin floods deeper, with the plate interiors still flat. Added 2026-10-19 because
//    nothing in the field was slower than a plate, and a planet of one place repeated is what that looks like.
//
// **The result is a field, not a height in metres, and it is not sea-levelled.** The datum is 0 and the
// spread is about ±1; sea level is a *percentile* of this distribution, measured after the bake, so the
// field cannot pre-empt where the ocean goes. Metres are the host's business (`plan.amplitude`).

struct SurfacePlan {
	int seed;
	float continent_frequency;
	int continent_octaves;
	float ridge_frequency;
	int ridge_octaves;
	float warp_frequency;
	int warp_octaves;
	float warp_strength;
	float ridge_strength;
	float continent_share;
	float plate_bias_share;
	float belt_width;
	float plate_phase;
	float gain;
	float lacunarity;
	float continent_bounding;
	float warp_bounding;
	float region_frequency;
	int region_octaves;
	float region_share;
	float region_bounding;
	float mottle_plain_gain;
	// The air's numbers for the ground: the wear (0 airless, 1 weathered), the share of crater cells that
	// hold a crater (from the system's age) and the angular radius below which the air blocks the smallest
	// impacts. See `Surface — atmosphere effects` in the vault.
	float wear;
	float crater_density;
	float crater_floor;
	// The liquid verdict: 1 where a liquid volatile rests on the surface (Earth, Titan), 0 where none is.
	float channel;
};

// **How many plates.** Fourteen, which is Earth's count of major plates, and it is a *shape* number rather
// than a derived one: nothing in a body's composition says how it fractured. A rock with no air will want
// craters and few plates, an ice shell long cracks — those are the next mechanisms, and this is the seam
// they join at.
const int SURFACE_PLATES = 14;
// `pi * (3 - sqrt(5))`, the golden angle: successive Fibonacci points turn by this much, which is what
// makes them quasi-uniform on the sphere.
const float SURFACE_GOLDEN_ANGLE = 2.3999632297286535;


// **The plates are a Fibonacci lattice on the sphere, turned by the body's own phase** — `surface_plates`
// below walks it with an incremental golden-angle rotation. A lattice rather than a hash, deliberately: it is
// exactly the same arithmetic everywhere and needs no buffer to carry it. What it gives up in irregularity the
// domain warp restores (the distance test is made from the warped direction).
//
// **Whether a plate stands or sags**, on -1..1 — the bimodality itself.
//
// **Two populations, and the asymmetry is what keeps them from being a coin.** A field with as many plates standing
// as sitting puts the sea level's percentile in the middle of the gap between the two modes, which drowns every
// standing plate to its peaks and puts every coastline on a plate boundary. A standing minority is the default
// instead — `OCEANIC_SHARE` is the ledger — which is what Earth's own hypsometry asks for: a floor with most of the
// area, and a minority standing clear of it. What the fraction of *water* is stays content's business.
// **TWO POPULATIONS, not a spread.** Evert, 2026-11-02: *"a planet has to have a certain amount of rock, with a
// surface roughness that turns into continents and islands. Then it also needs to have an amount of liquid, which would
// then fill the lower surfaces first, and give us the ocean level. Should be calculable.... special casing things below
// the ocean surface would make later work more difficult."*
//
// Continental crust and oceanic crust are different things at two different levels; a planet is not one surface with a
// symmetric spread about its mean. So a plate is either standing or sitting, and *which* is a hash of its index — that
// is what makes them populations rather than a slope — with the region term and the roughness on top carrying the
// variation within each one.
//
// **The split is a hash, not a coin flip against the water.** The sea level is a percentile of this field, so the area
// of ocean is whatever content says it is either way; what this decides is how much *land* exists to be flooded. At
// 62 % oceanic plates, 71 % water leaves the sea standing in the shallow continental crust — shelves — rather than
// drowning every standing plate down to its peaks.
const float OCEAN_CRUST = -0.95;
const float CONTINENT_CRUST = 0.45;
const float OCEANIC_SHARE = 0.62;

float surface_plate_level(int index, float phase) {
	// A hash, not an interpolation: the point is that the value is one of exactly two, so the hypsometry has two modes
	// and the sea level lands between them instead of somewhere on a ramp.
	float hash = fract(sin(float(index) * 12.9898 + phase * 7.0) * 43758.5453);
	return mix(CONTINENT_CRUST, OCEAN_CRUST, step(1.0 - OCEANIC_SHARE, hash));
}


// **The two things the plates decide**: the level of the one you are standing on, and how close to a
// boundary you are (1 at an edge, 0 well inside).
void surface_plates(vec3 q, float phase, float belt_width, out float level, out float belt) {
	float nearest = 2.0;
	float second = 2.0;
	int nearest_index = 0;
	// **The golden-angle turn is a rotation, so cos/sin advance by it instead of being evaluated 14 times** —
	// two trig calls at the start and fourteen multiplies after, the same lattice to within a rounding.
	float c = cos(phase);
	float s = sin(phase);
	float cg = cos(SURFACE_GOLDEN_ANGLE);
	float sg = sin(SURFACE_GOLDEN_ANGLE);
	for (int index = 0; index < SURFACE_PLATES; index++) {
		float z = 1.0 - (2.0 * float(index) + 1.0) / float(SURFACE_PLATES);
		float ring = sqrt(max(1.0 - z * z, 0.0));
		// `1 - dot` is a monotone stand-in for the angle: 0 at the centre, 2 at the antipode.
		float distance = 1.0 - dot(q, vec3(ring * c, z, ring * s));
		if (distance < nearest) {
			second = nearest;
			nearest = distance;
			nearest_index = index;
		} else if (distance < second) {
			second = distance;
		}
		float next_c = c * cg - s * sg;
		s = s * cg + c * sg;
		c = next_c;
	}
	level = surface_plate_level(nearest_index, phase);
	// The gap between the nearest two centres is zero *on* the boundary and grows inward, so it is the
	// boundary distance without an edge distance function.
	belt = 1.0 - smoothstep(0.0, max(belt_width, 1.0e-4), second - nearest);
}


// **Ridged multifractal**: crests where the noise crosses zero, sharp because the absolute value is, and
// smooth on the flanks because the square of `1 - |n|` is.
//
// **Each rung is one octave through `fnl_fbm3`, not a bare `fnl_os2s3`** — the fbm wrapper is what applies
// the R3 rotation every other sample of this generator gets, so a bare lattice call would be a *different
// field* under the same seed. One octave also makes `fractal_bounding` exactly 1, so the rung comes back on
// [-1, 1] and the weighting below is the whole of the shape.
// **The ridged sum, band-limited by the pixel** — the same law as `fnl_fbm3_banded`, and full strength at
// `footprint` 0 so a bake is untouched. `p` is already multiplied by the caller's `ridge_frequency`, so octave 0's
// feature is one unit of `p`, which is one radian of sphere-arc.
// **The wear's damping scale: how many cycles across the sphere an octave loses 1/e of its amplitude to
// weathering at `wear = 1`** — `exp(−(cycles/W)²)`, the diffusion-shaped law (fine detail goes first, the plate
// scale barely moves). One number, and it is a shape number like `SURFACE_PLATES`: **A GUESS**, and the flight
// calibrated it — at W = 8 Earth's peaks lost every ridge octave above the coarsest and the ground read as
// smooth ("most mountain peaks are sharp/rugged, and now everything looks smooth"). At 120 Earth keeps 87 % of
// the 44-cycle ridge octave and 58 % of the 88-cycle one, so the crests stay sharp while their finest detail
// is softened. `surface_height` passes `wear/W²` to each mechanism's banded sum.
const float WEAR_DAMPING_CYCLES = 120.0;


float surface_ridged3_banded(
	vec3 p, int seed, int octaves, float gain, float lacunarity, float footprint, float damping
) {
	float sum = 0.0;
	float amplitude = 1.0;
	float weight = 0.0;
	float frequency = 1.0;
	float feature = 1.0;
	for (int octave = 0; octave < octaves; octave++) {
		// **Not `sample`**: that is a RESERVED WORD in GLSL, and the error it produces names the wrong
		// thing entirely — *"syntax error, unexpected SAMPLE, expecting COMMA or SEMICOLON"* on a line that
		// looks correct. `filter`, `input`, `output`, `common`, `partition` and `active` are in the same set.
		float fade = 1.0 - smoothstep(feature * 0.25, feature * 0.5, footprint);
		if (fade <= 0.0) {
			break;
		}
		float rung = fnl_fbm3(p, seed + octave, frequency, 1, gain, lacunarity, 1.0);
		float ridge = 1.0 - abs(rung);
		// **The wear damps the contribution and NOT the weight**: the weight normalises the footprint's fade (a
		// pixel's law), while the wear must physically LOWER the relief — a eroded mountain is shorter, not a
		// shorter mountain blown back up to full height.
		float damp = damping > 0.0 ? exp(-damping * frequency * frequency) : 1.0;
		sum += amplitude * ridge * ridge * fade * damp;
		// **The divisor carries the fade TOO, and it did not until 2026-11-03.** This sum is NORMALISED, so a
		// weight that ignored the fade made the normalised height a *discontinuous* function of the pixel's
		// footprint: while an octave tapered out its contribution shrank but its weight did not, so the whole
		// height sagged toward zero; and the moment that octave's fade reached 0 the loop broke and the weight
		// lost it in one step, so the height jumped back UP.
		//
		// Evert, 2026-11-03: *"Keeping stationary, and just adjusting the camera angle, there is a line that
		// sweeps through the images that seems to invert the shadow direction."* That is exactly it, and the
		// footprint is the only camera-DIRECTION-dependent quantity in the ground shader: `pixel_angle /
		// max(dot(up, eye_direction), 0.02)`, so rotating on the spot walks the octave count across the frame.
		// The height feeds the colour ramp AND `dFdx(height)`/`dFdy(height)`, which is the relief gradient the
		// normal leans by — so a step in the height flips the shading of every slope it crosses, along the
		// locus where the count changes. Seen on Luna, where the ground is grey and the shading is all there is;
		// Earth's ramp hides it.
		weight += amplitude * fade;
		amplitude *= gain;
		frequency *= lacunarity;
		feature /= lacunarity;
	}
	return sum / max(weight, 1.0e-6);
}


float surface_ridged3(vec3 p, int seed, int octaves, float gain, float lacunarity) {
	return surface_ridged3_banded(p, seed, octaves, gain, lacunarity, 0.0, 0.0);
}


// ===== CRATERS =====================================================================================
//
// **The one mechanism whose relief is proportional to its own size, and that is what makes the field zoomable.**
// Every fbm rung above carries `gain` of the one below it, so a doubling of frequency halves the amplitude and
// the shape dies after a few hundred metres; an impact's depth is a fifth of *its own diameter*, so a size
// distribution carries real relief at every scale and only stops where a pixel can no longer resolve it. It
// is also what an airless body has instead of weather — and the air imposes its own smallest crater, in
// `plan.crater_floor`, and wear raises the floor as `wear³`.
//
// **One candidate crater per cell of a jittered lattice, over the eight cells that can reach this point.** The
// radius is at most half a cell and the centre is jittered by at most a quarter, so a crater's support reaches
// one cell and no further — which is what makes eight hashes enough, rather than twenty-seven. **Saturation
// comes from the LEVEL STACK**: each level is four times denser, so a body's surface is covered by the sum of
// its levels, not by overlap inside one.
//
// **Carried from the abandoned craters branch** (its vault note: amplitude ∝ own diameter, a level sequence
// built downward from the largest scale, prefilter sub-pixel features to zero, density from the radius).
const int CRATER_MAX_LEVELS = 20;
const float CRATER_FREQUENCY = 2.0;   // cells across the sphere at level 0 — a quarter-radian basin at the largest
const float CRATER_RADIUS_MIN = 0.2;  // of a cell: the smallest a level holds
const float CRATER_RADIUS_MAX = 0.5;  // of a cell: neighbours touch, and the level stack does the overlapping
const float CRATER_JITTER = 0.25;     // of a cell
const float CRATER_RIM_WIDTH = 0.25;  // of a radius
const float CRATER_RIM_HEIGHT = 0.25; // of the depth — 0.04 D against a 0.2 D bowl, what a fresh crater measures
// **The cap: real basins stop deepening at a few kilometres**, so the ratio must not be extrapolated to a
// thousand-kilometre impact and out-scale the whole relief budget. 0.6 of ±1 is 6.4 km on Earth.
const float CRATER_DEPTH_CAP = 0.6;
// **The floor a fully worn body keeps, in radians of RADIUS** — a quarter of a radian, 1,593 km on Earth, so a
// fully weathered body keeps nothing (the branch's Earth flight: a "plausible" 127 km floor left ~280 basins).
const float CRATER_FLOOR_SHARE = 0.25;
// **The depth of a fresh crater per radian of its radius, in FIELD units** — the depth is 0.2 of its diameter,
// i.e. 0.4 of its radius, and one field unit is `RELIEF_FRACTION` (0.0010) of the body's radius, so the body's
// radius cancels: `2 · 0.2 / 0.0010 = 400`. `tests/test_surface_field.gd` pins this against the two GDScript
// constants it is computed from (it cannot ride the plan: the push-constant block is full).
const float CRATER_DEPTH_PER_RADIAN = 400.0;


// **Four numbers out of one hash**, decorrelated or the field is a lattice with a pattern in it. Two
// Avalanche rounds after `fnl_hash`'s multiply, then a different byte for each quantity.
int surface_crater_hash(int seed, ivec3 cell) {
	int h = fnl_hash(seed, cell.x, cell.y, cell.z);
	h ^= h >> 15;
	h *= 0x27d4eb2d;
	h ^= h >> 13;
	return h;
}


// **The crater field.** A worn crater is shallower and its rim wider and lower; the floor is the larger of
// the air's own smallest crater and `wear` of the largest — **linear in the wear**: an eroded crater is gone
// when the wear has taken more than its depth, and the depth goes as its radius (the abandoned branch used
// `wear³` at the same endpoint; the flight said Mars at 0.18 still read as the Moon, and `wear³` is 0.6 % of
// the largest floor there while `wear` is 18 %). A crater whose radius is below a pixel is dropped, and one
// near it fades in smoothly, so nothing pops while the eye closes.
float surface_craters(vec3 unit, int seed, float wear, float cover, float floor_radius, float footprint) {
	// A body with no crater record — an unknown age, or a plan with the density at zero — pays nothing.
	if (cover <= 0.0) {
		return 0.0;
	}
	float depth_scale = 1.0 - 0.75 * wear;
	float rim_width = CRATER_RIM_WIDTH * (1.0 + 3.0 * wear);
	float rim_scale = CRATER_RIM_HEIGHT * (1.0 - 0.8 * wear);
	float floor_radius_eff = max(floor_radius, CRATER_FLOOR_SHARE * wear);
	float sum = 0.0;
	for (int level = 0; level < CRATER_MAX_LEVELS; level++) {
		float cells = CRATER_FREQUENCY * exp2(float(level));
		// **The level's largest crater against the pixel and the floor**: once it is below either, nothing
		// below it can be drawn either, because the levels are ordered by size. **Against the footprint, not
		// twice it**: the fade below is zero by the time the footprint reaches a crater's radius, so the break
		// cuts nothing that is still drawn. The old `2.0 * footprint` cut through craters at FULL strength —
		// the flight saw them "move in a circle around me": a ring around the sub-eye point where the footprint
		// crossed a level's largest radius and the whole level vanished.
		if (CRATER_RADIUS_MAX / cells < max(floor_radius_eff, footprint)) {
			break;
		}
		vec3 pos = unit * cells;
		vec3 base = floor(pos - 0.5);
		for (int corner = 0; corner < 8; corner++) {
			vec3 cell = base + vec3(
				float(corner & 1), float((corner >> 1) & 1), float((corner >> 2) & 1));
			int h = surface_crater_hash(seed + 4093 + level, ivec3(cell));
			if (float((h >> 24) & 255) * (1.0 / 255.0) > cover) {
				continue;
			}
			vec3 jitter = vec3(
				float(h & 255), float((h >> 8) & 255), float((h >> 16) & 255));
			// **A radius biased towards the small end**, which is the size distribution an impact field has:
			// the square of a uniform draws from a density that rises towards zero.
			float share = float((h >> 12) & 255) * (1.0 / 255.0);
			float radius = mix(CRATER_RADIUS_MIN, CRATER_RADIUS_MAX, share * share) / cells;
			if (radius < floor_radius_eff) {
				continue;
			}
			vec3 centre_pos = cell + 0.5 + 2.0 * CRATER_JITTER * (jitter * (1.0 / 255.0) - 0.5);
			// **The chord, which is the arc to within a percent** at any radius this field draws, and one
			// `length` rather than an `acos`.
			float t = length(centre_pos - pos) / (cells * radius);
			if (t > 1.0 + rim_width) {
				continue;
			}
			float depth = min(CRATER_DEPTH_PER_RADIAN * radius, CRATER_DEPTH_CAP) * depth_scale;
			// The bowl: -1 at the centre, 0 at the rim. The rim: a triangular pulse just outside it.
			float bowl = t < 1.0 ? (t * t - 1.0) : 0.0;
			float rim = max(0.0, 1.0 - abs(t - 1.0) / rim_width);
			// **Filtered by this crater's own size against the pixel**, the field's own octave law (feature =
			// the crater's diameter): full while a pixel holds four samples of it, gone by two. It reaches
			// ZERO at `footprint = radius` — which is what makes the level break above continuous; the old
			// `smoothstep(0, 2, radius/footprint)` never reached zero, so every level cut at full strength.
			float fade = 1.0 - smoothstep(radius * 0.5, radius, footprint);
			sum += depth * fade * (bowl + rim_scale * rim);
		}
	}
	return sum;
}


// ===== CHANNELS =====================================================================================
//
// **Canyons where a liquid has room to run** — and only there: `plan.channel` is the liquid verdict (Earth's
// water, Titan's methane), so Luna, Mars and Venus carry none. The network is the zero contour of a slow noise
// (`abs(n)` small), a maze of valleys rather than a drainage tree: a pointwise function of direction cannot
// trace a catchment.
//
// **Meandered by the field's own warp** — `q` is the direction the plates see. **Carved only into the uplands**
// (`relief` is the geology so far: 0 in an ocean basin), **and band-limited by its own width**, so a canyon
// narrower than a pixel fades out instead of shimmering.
const float CHANNEL_FREQUENCY = 20.0;   // the network's cells across the sphere
const int CHANNEL_OCTAVES = 2;
const float CHANNEL_BOUNDING = 0.6667;  // 1/(1 + 0.5), the two-octave fbm's normaliser
const float CHANNEL_WIDTH = 0.12;       // in noise units from the zero contour — the canyon's half-width
const float CHANNEL_GRADIENT = 1.5;     // the noise's own slope scale, for the band limit — A GUESS
const float CHANNEL_DEPTH = 0.10;       // field units at full strength — ~640 m on Earth


// **How much height the canyons take at this point**, to be SUBTRACTED from the field.
float surface_channels(vec3 q, int seed, float strength, float footprint, float relief) {
	if (strength <= 0.0) {
		return 0.0;
	}
	float n = fnl_fbm3_banded(
		q, seed + 1471, CHANNEL_FREQUENCY, CHANNEL_OCTAVES, 0.5, 2.0, CHANNEL_BOUNDING, footprint, 0.0, 0.0
	);
	float width = CHANNEL_WIDTH * (0.6 + 0.8 * smoothstep(0.0, 0.5, relief));
	float band = 1.0 - smoothstep(0.0, width, abs(n));
	// **Band-limited by its own width**: one pixel changes the noise by `footprint · F · gradient`, so once
	// that reaches the canyon's half-width the carve is below the pixel and fades out.
	float pixel_noise = footprint * CHANNEL_FREQUENCY * CHANNEL_GRADIENT;
	float fade = 1.0 - smoothstep(width * 0.5, width, max(pixel_noise, 1.0e-9));
	float upland = smoothstep(0.0, 0.4, relief);
	return strength * CHANNEL_DEPTH * upland * fade * band;
}


// ===== THE CLOSE-UP DETAIL =====================================================================
//
// **The cheap shader's own structure, finer than the baked map's texel.** The ground samples the map for the
// coarse height and adds this on top — a few octaves of the same noise starting at the map's own Nyquist (two
// of its texels per feature) and band-limited by the pixel footprint exactly as the field's octaves are. It
// is what the map cannot resolve and the mesh does not carry; nothing here is expensive, and the octaves that
// a pixel cannot see fade out by the same law as the rest of the field.
const int DETAIL_OCTAVES = 16;
const float DETAIL_GAIN = 0.5;
const float DETAIL_BOUNDING = 0.6666667;  // 1/(1 + 0.5 + 0.25 + …), the gain-0.5 fbm's normaliser
const float DETAIL_AMPLITUDE = 0.055;     // field units at full strength — A GUESS
// **How strongly each octave scales the strength of the next** — FastNoiseLite's weighted strength, the
// `(noise + 1) * 0.5` weight: at 0 the noise is an even fbm, at 1 rough where rough and smooth where smooth.
const float DETAIL_WEIGHT = 0.8;          // A GUESS
// **A slow octave that scales the strength.** Without it the detail is the same everywhere and reads as an
// even wash at a continent's scale — Evert, 2026-12-17: *"at a very large scale, the noise looks too even, I
// think we are missing an octave that scales the strength of the noise."* One octave of the same generator at
// a continental feature: rough ground here, plain ground a thousand kilometres away. A GUESS.
const float DETAIL_STRENGTH_FREQUENCY = 1.7;
const float DETAIL_STRENGTH_FLOOR = 0.2;  // the quietest ground keeps this share of the detail

float surface_detail(vec3 unit, int seed, float map_width, float footprint) {
	// The map's texel is `TAU / map_width` radians across; two texels per feature is its Nyquist.
	float frequency = map_width / (2.0 * 6.283185307179586);
	// **The strength octave** — one slow rung, remapped to [DETAIL_STRENGTH_FLOOR, 1] with a smoothstep so
	// there are clear rough and plain regions rather than a wash of near-average.
	float slow = fnl_fbm3_banded(
		unit, seed + 5309, DETAIL_STRENGTH_FREQUENCY, 1, 0.5, 2.0, 1.0, footprint, 0.0, 0.0
	);
	float strength = mix(DETAIL_STRENGTH_FLOOR, 1.0, smoothstep(0.35, 0.65, slow * 0.5 + 0.5));
	float detail = fnl_fbm3_banded(
		unit, seed + 4211, frequency, DETAIL_OCTAVES, DETAIL_GAIN, 2.0, DETAIL_BOUNDING, footprint, 0.0, DETAIL_WEIGHT
	);
	return DETAIL_AMPLITUDE * strength * detail;
}


// **The field.** `unit` must be a unit vector; the return is the field's own value, about ±1.
//
// **`footprint` is the angle one pixel spans, and it is what lets this be the ground's ONLY height source**: every
// octave is faded where a pixel can no longer resolve it, so the same function serves a 20-pixel moon and the ground
// at walking height, at a cost that follows what is resolvable rather than what is stored. **`0.0` means no limit**,
// which is what the bake passes — its raster is its own resolution. Evert, 2026-10-28: *"I would like to stop having
// a raster at all."* Before this, the height came from a baked map with a quadtree of tiles over the cap the eye could
// see, and the raster's own texel grid decided where a coastline was.
float surface_height(vec3 unit, SurfacePlan plan, float footprint) {
	// **The wear's damping, once** — `wear / W²`, which an octave at `cycles` across the sphere takes as
	// `exp(−damping·cycles²)`. The warp takes none (a warp moves detail, it is not relief); the plate LEVELS take
	// none (a continent is not eroded away). The region, the interior variation and the mountain crests do.
	float damping = plan.wear / (WEAR_DAMPING_CYCLES * WEAR_DAMPING_CYCLES);
	// **The domain warp, as a vec3**: three samples of one generator through three different swizzles of
	// the same position, which decorrelates them without a second generator (Planet 3D's trick). A scalar
	// warp displaces everything along one direction and looks extruded. This is also what makes the plate
	// cells irregular without jittering their centres.
	vec3 warp = vec3(
		fnl_fbm3_banded(unit.yzx, plan.seed + 101, plan.warp_frequency, plan.warp_octaves,
			plan.gain, plan.lacunarity, plan.warp_bounding, footprint, 0.0, 0.0),
		fnl_fbm3_banded(unit.zxy, plan.seed + 211, plan.warp_frequency, plan.warp_octaves,
			plan.gain, plan.lacunarity, plan.warp_bounding, footprint, 0.0, 0.0),
		fnl_fbm3_banded(unit.xyz, plan.seed + 307, plan.warp_frequency, plan.warp_octaves,
			plan.gain, plan.lacunarity, plan.warp_bounding, footprint, 0.0, 0.0)
	);
	// Back onto the sphere, because the field is a function of *direction* and nothing else may shift.
	vec3 q = normalize(unit + plan.warp_strength * warp);

	float level;
	float belt;
	surface_plates(q, plan.plate_phase, plan.belt_width, level, belt);

	// **The region term: what makes one continent stand higher than another, and one basin sit deeper.**
	// Evert, 2026-10-19: *"the noise is far too uniform. It needs an extra slow octave to make higher and
	// lower peaks, as well as create flat areas."* Nothing in the field was slower than a plate, so every
	// continent had the same relief budget and the same grain — a planet of one place repeated.
	//
	// **Multiplied into the level rather than added to it**, because the property asked for is a *scaling* of
	// ground that is already flat: a standing plate stands higher where the region is high and lower where it
	// is low, a sagging plate floods deeper somewhere than elsewhere, and the interior of a plate stays flat
	// while a slow field varies across it. An additive term would tilt those interiors instead of scaling
	// them, which is the opposite of a plain.
	float region = fnl_fbm3_banded(
		q, plan.seed + 733, plan.region_frequency, plan.region_octaves,
		plan.gain, plan.lacunarity, plan.region_bounding, footprint, damping, 0.0
	);
	float standing = level * (1.0 + plan.region_share * region);

	// **How much texture this ground is allowed.** `surface_plates` gives a plate a *constant* level, so a
	// plate interior has no shape of its own at all — `variation` is its whole character, and it was laid over
	// every plate at one strength. Evert, 2026-10-19: *"for most of the planet the mottling should be much
	// less, so we have some flat plains too... it stretches all the way to the coast, so it needs to be less at
	// low altitudes."* So the low ground gets a fraction of it and the uplands keep the grain.
	//
	// **The proxy is the plate level, deliberately, and NOT the sea level.** Sea level is a *percentile of this
	// field*, measured after the bake, so attenuating by it would be circular — the attenuation would move the
	// percentile that decided the attenuation, and a second bake would be needed to settle it. Plate level is
	// causal, needs nothing measured, and already means "this ground is low".
	float mottle = mix(plan.mottle_plain_gain, 1.0, smoothstep(-0.5, 0.5, level));

	// **Structure within a plate**: the broad shape inside a continent, not the continents themselves —
	// those are the plate levels, and a low-frequency fbm big enough to make its own continents would
	// fight them and produce a planet that is neither.
	float variation = fnl_fbm3_banded(
		q, plan.seed + 577, plan.continent_frequency, plan.continent_octaves,
		plan.gain, plan.lacunarity, plan.continent_bounding, footprint, damping, 0.0
	);
	// The `ridge_frequency` scaling moves into the footprint too: octave 0 of the ridged sum has a feature of
	// `1/ridge_frequency` radians, not one radian. **The damping scales with it**: the ridged sum's own
	// `frequency` starts at 1, so `damping·ridge_frequency²` makes its octave 0 carry the same wavenumber the
	// rest of the field does.
	float mountains = surface_ridged3_banded(
		q * plan.ridge_frequency, plan.seed + 991, plan.ridge_octaves, plan.gain, plan.lacunarity,
		footprint * plan.ridge_frequency, damping * plan.ridge_frequency * plan.ridge_frequency
	);
	// Squared, so a belt is a *chain* with a crest rather than a wide band of hills.
	float crest = belt * belt;

	// **The ridges are not scaled by `mottle`**: they are already gated to plate boundaries by `crest`, and a
	// belt that vanished over a low plate would leave a plain with no edge, which is the one place a plain
	// should have relief.
	float geology = plan.plate_bias_share * standing
		+ plan.continent_share * mottle * variation
		+ plan.ridge_strength * mountains * crest;
	// **Canyons carve the upland** — the footprint and the geology so far are what the channel mechanism reads.
	// The craters come last, as before: an impact after the river cuts it.
	return geology
		- surface_channels(q, plan.seed, plan.channel, footprint, geology)
		+ surface_craters(unit, plan.seed, plan.wear, plan.crater_density, plan.crater_floor, footprint);
}
