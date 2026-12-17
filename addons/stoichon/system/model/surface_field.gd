class_name StoichonSurfaceField
extends RefCounted
## **The surface height field's derived half: what a body's ground is made of, as numbers.**
##
## The field itself is GLSL — `surface_field.gdshaderinc`, one include compiled into the measurement bake, the
## vertex heights and the fragment shader. This class is the host side of the same field: the seed from the
## body's id, the relief amplitude, and the four air drivers `StoichonSurfaceModel` derives (weathering, the
## impact floor, crater density from the system's age, the channel verdict). Nothing here computes a height —
## the shader is the only authority for that (`Surface Plan` D5).
##
## **Relief amplitude is derived, and there is one of it.** [constant RELIEF_FRACTION] of the radius per field
## unit — Earth's own ±9 km on 6 371 km is 0.14 % — so a body's relief is its size, and a field value of 1 is
## that many metres above the datum.

## Metres per field unit, as a fraction of the body's radius. Earth: 6 371 km × 0.0014 = 8 919 m.
const RELIEF_FRACTION := 0.0014

## **The smallest feature the fbm carries, in metres on any body.** Not a look constant: it is the float32
## direction's own precision. A unit direction in the shader resolves ~6e-8 rad, so a feature below ~6 m on
## Earth (1e-6 rad) is drawn quantised — the noise coordinate would step in tenths of a feature. A body with a
## split-coordinate noise could go finer; until one exists this is the floor.
const FINEST_METRES := 6.0

## The crater stack's top level, in radians — the GLSL's `SURFACE_CRATER_MAX_RADIUS`, here because the wear
## floor is stated in radii and needs the same number.
const CRATER_MAX_RADIUS := 0.25

## **The spectrum's law, mirrored from `surface_field.gdshaderinc`** — the fBm's octave gain and its largest
## feature, needed here only for the normaliser the shader reads in the plan (see `Plan.bounding`).
const SPECTRUM_GAIN := 0.7071067811865476
const BASE_FREQUENCY := 1.0


## **One body's field parameters**, exactly the `SurfaceField` struct the GLSL reads.
class Plan:
	extends RefCounted

	var seed := 0
	var radius := 6371000.0
	var amplitude := 8919.0
	var wear := 0.0
	var crater_density := 0.0
	## Metres: the smallest crater *radius* that survives — the larger of the shielding floor and the wear
	## floor. Zero means the field's own floor (level 17).
	var crater_floor := 0.0
	var channel := 0.0
	## Radians: the field's smallest fbm feature.
	var finest := 1.0e-6
	## **The fBm normaliser** `(1−g)/(1−g^n)` over the octaves the floor gives — a constant of the body, so it
	## is computed here and not on every evaluation.
	var bounding := 0.2929


## **A stable seed from the body's own id**, so the same world is the same ground and two bodies are different
## ground. `String.hash()` is deterministic across runs (djb2), which is what makes a revisit identical.
static func seed_for(body_id: String) -> int:
	return int(body_id.hash()) & 0x7fffffff


## **The field's parameters for one body**, from the derivation — no authored elevation, no authored amplitude.
##
## `age_years` is the solar system's own (`StoichonSolarSystem.age`, Sol 4.6 Gyr); zero means unknown and gives
## no crater record, which is the honest answer rather than a default age.
static func plan(
	body: StoichonSystemBody, materials: StoichonMaterialTable, luminosity: float, distance: float,
	age_years: float
) -> Plan:
	var result := Plan.new()
	if body == null:
		return result
	result.seed = seed_for(body.id)
	result.radius = maxf(body.radius, 1.0)
	result.amplitude = result.radius * RELIEF_FRACTION
	result.finest = FINEST_METRES / result.radius
	var octaves := log(1.0 / maxf(result.finest * BASE_FREQUENCY, 1.0e-9)) / log(2.0)
	result.bounding = (1.0 - SPECTRUM_GAIN) / maxf(1.0 - pow(SPECTRUM_GAIN, maxf(octaves, 1.0)), 1.0e-6)
	var pressure := 0.0
	if body.atmosphere != null:
		pressure = body.atmosphere.surface_pressure
	var gravity := StoichonAtmosphereModel.surface_gravity(body)
	result.wear = StoichonSurfaceModel.weathering(pressure)
	result.crater_density = StoichonSurfaceModel.crater_density(age_years)
	# **The two cutoffs, the larger winning.** The air shields the ground from the smallest impactors
	# (`impact_floor` is a diameter, so half it for a radius), and weathering erases the smallest craters
	# first — linearly in `wear`, so a fully weathered body keeps nothing at all.
	var shielding := StoichonSurfaceModel.impact_floor(pressure, gravity) * 0.5
	var weathered := result.wear * CRATER_MAX_RADIUS * result.radius
	result.crater_floor = maxf(shielding, weathered)
	result.channel = StoichonSurfaceModel.channel_strength(body, materials, luminosity, distance)
	return result


## **The 65-entry quantile table of a field's own measured values** — the sample a bake writes back, in field
## units, in any range.
##
## Range-adaptive (the histogram spans the observed extremes), unlike `StoichonQuantiles.quantiles_of` which
## assumes [-1, 1] — the surface field runs past ±1 with its plates and craters. The ends of the table are the
## observed extremes, so a ramp built across it covers every value the field takes.
static func quantiles_of_values(values: PackedFloat32Array) -> PackedFloat32Array:
	var table := PackedFloat32Array()
	table.resize(StoichonQuantiles.QUANTILES)
	if values.is_empty():
		return table
	var low := INF
	var high := -INF
	for value in values:
		low = minf(low, value)
		high = maxf(high, value)
	if not is_finite(low) or not is_finite(high):
		return table
	var bins := StoichonQuantiles.HISTOGRAM_BINS
	var histogram := PackedInt32Array()
	histogram.resize(bins)
	histogram.fill(0)
	var span := maxf(high - low, 1.0e-9)
	var scale := float(bins - 1) / span
	for value in values:
		var bin := int(clampf((value - low) * scale, 0.0, float(bins - 1)))
		histogram[bin] += 1
	var total := values.size()
	var walked := 0
	var target := 0
	var edges := StoichonQuantiles.QUANTILES - 1
	for bin in bins:
		walked += histogram[bin]
		var share := float(walked) / float(total)
		while target < edges and share >= float(target) / float(edges):
			table[target] = low + span * float(bin) / float(bins - 1)
			target += 1
	while target < StoichonQuantiles.QUANTILES:
		table[target] = high
		target += 1
	table[0] = low
	table[edges] = high
	return table
