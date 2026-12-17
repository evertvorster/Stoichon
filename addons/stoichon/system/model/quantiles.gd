class_name StoichonQuantiles
extends RefCounted
## **A distribution's own quantile table** — a measured value at each 1/64th of the area.
##
## **Why it exists at all**: a formula cannot tell you its own 70.8th percentile. A band edge or a sea level is
## authored as an *area fraction* ("oceans are 70.8 % of it") and a shader needs a *height*, so something has to
## measure the field. `quantiles_of` reads a sample of it (a baked image) into 65 numbers; `value_at` is the
## interpolation every band edge and the sea level goes through, so there is one definition of what a percentile
## means.
##
## **It measures, it does not bake.** The field, the bake and the map were stripped on 2026-12-17 (see the vault's
## `Surface Plan`); this table is the part of the measurement that outlived them, and the cloud maps spend its
## `QUANTILE_BUDGET`.

## Entries in the percentile table. One per 1/64th of the area: enough that a band edge between two of them is a
## lerp and not an assumption, and few enough to publish as a `PackedFloat32Array`.
const QUANTILES := 65

## **The most pixels `quantiles_of` will read**, which is what makes its cost independent of the sample's size.
## `get_pixel()` is a GDScript call: a full pass over a 2,048 map was already two million of them, and an 8,192 map
## would be thirty-three million — seconds per body, at build, for a percentile. A regular stride is unbiased for
## a distribution, so the subsample step is whatever brings the count under this budget.
const QUANTILE_BUDGET := 1 << 18

## Histogram bins the sample is reduced into before the quantiles are walked. Finer than the table by 30x, so the
## table's entries are the histogram's edges and not the other way round.
const HISTOGRAM_BINS := 2048


## **The interpolation every band edge and the sea level goes through** — clamped, linear between the table's
## 1/64th entries.
static func value_at(table: PackedFloat32Array, share: float) -> float:
	if table.is_empty():
		return 0.0
	var position := clampf(share, 0.0, 1.0) * float(table.size() - 1)
	var low := int(floor(position))
	var high := mini(low + 1, table.size() - 1)
	return lerpf(table[low], table[high], position - float(low))


## A quantile table for a field that is simply linear over [-1, 1]. **The placeholder a material is built with**,
## before any measurement exists, and what a test uses to check a ramp without a bake.
static func linear_quantiles() -> PackedFloat32Array:
	var table := PackedFloat32Array()
	table.resize(QUANTILES)
	for index in QUANTILES:
		table[index] = lerpf(-1.0, 1.0, float(index) / float(QUANTILES - 1))
	return table


## **The value at each 1/64th of the area, ascending**, measured off a sample of the field itself rather than
## assumed from its formula.
static func quantiles_of(image: Image) -> PackedFloat32Array:
	var bins := PackedInt32Array()
	bins.resize(HISTOGRAM_BINS)
	bins.fill(0)
	var total := 0
	var low := INF
	var high := -INF
	var step := 1
	while (image.get_width() / step) * (image.get_height() / step) > QUANTILE_BUDGET:
		step *= 2
	for row in range(0, image.get_height(), step):
		for column in range(0, image.get_width(), step):
			var value := image.get_pixel(column, row).r
			low = minf(low, value)
			high = maxf(high, value)
			# The field is about ±1; a value outside that lands in the end bins rather than being dropped.
			var bin := int(clampf((value + 1.0) * 0.5 * float(HISTOGRAM_BINS - 1), 0.0,
				float(HISTOGRAM_BINS - 1)))
			bins[bin] += 1
			total += 1
	var table := PackedFloat32Array()
	table.resize(QUANTILES)
	if total == 0 or not is_finite(low) or not is_finite(high):
		return table
	# **The reconstruction uses the SAME mapping the binning did** — `-1 .. 1`, fixed — and not the observed
	# `low .. high`. Using the observed range was a real bug for two days: every quantile came back shifted
	# toward the top of the distribution, Earth's sea level landed near the 95th percentile instead of the
	# 70.8th, and the planet drew as a featureless blue ball with a few specks of land. A test on a *linear*
	# ramp over exactly `-1 .. 1` cannot catch it, because there the two conventions coincide — the documented
	# trap of testing the degenerate case.
	var span := 2.0 / float(HISTOGRAM_BINS - 1)
	var walked := 0
	var target_index := 0
	for bin in HISTOGRAM_BINS:
		walked += bins[bin]
		var share := float(walked) / float(total)
		while target_index < QUANTILES and share >= float(target_index) / float(QUANTILES - 1):
			table[target_index] = -1.0 + span * float(bin)
			target_index += 1
	while target_index < QUANTILES:
		table[target_index] = high
		target_index += 1
	# **The ends are the observed extremes, not the clamped bin edges.** Everything outside the field's own
	# range lands in the first or last bin, which reconstructs as ±1 and is a lie of up to the field's headroom
	# — harmless for a band edge, and wrong for a probe or a print that reads the first quantile as a minimum.
	table[0] = low
	table[QUANTILES - 1] = high
	return table
