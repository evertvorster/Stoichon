extends RefCounted
## **The quantile table** — the measurement that turns an authored **area fraction** ("oceans are 70.8 % of it")
## into the **height** a shader needs.
##
## What survived the surface strip of 2026-12-17: the table, the histogram and the interpolator, because the cloud
## maps spend the same budget and `quantiles_of` is the only thing that ever measured a formula's own
## distribution. **Nothing here bakes** — the arithmetic is pure.


func run(h, _root: Node) -> void:
	print("  quantiles")
	_test_the_quantile_table(h)
	_test_the_histogram(h)
	_test_the_field_quantiles(h)


## **The table is the interface, and it is 65 numbers.** A band edge between two of them is a lerp rather than an
## assumption, and the count is also what the host publishes as a `PackedFloat32Array`.
func _test_the_quantile_table(h) -> void:
	h.check(StoichonQuantiles.QUANTILES == 65, "the table has 65 entries")
	var linear := StoichonQuantiles.linear_quantiles()
	h.check(linear.size() == StoichonQuantiles.QUANTILES, "and `linear_quantiles` fills them")
	h.check_near(linear[0], -1.0, "a linear placeholder starts at -1", 1.0e-6)
	h.check_near(linear[linear.size() - 1], 1.0, "and ends at 1", 1.0e-6)
	var monotone := true
	for index in range(1, linear.size()):
		if linear[index] < linear[index - 1]:
			monotone = false
	h.check(monotone, "and never goes backwards")


func _test_the_histogram(h) -> void:
	var image := Image.create_empty(256, 1, false, Image.FORMAT_RH)
	for column in 256:
		var value := lerpf(-1.0, 1.0, float(column) / 255.0)
		image.set_pixel(column, 0, Color(value, 0.0, 0.0, 1.0))
	var table := StoichonQuantiles.quantiles_of(image)
	h.check(table.size() == StoichonQuantiles.QUANTILES,
		"the table has %d entries" % StoichonQuantiles.QUANTILES)

	var worst := 0.0
	var monotone := true
	for index in table.size():
		var expected := lerpf(-1.0, 1.0, float(index) / float(table.size() - 1))
		worst = maxf(worst, absf(table[index] - expected))
		if index > 0 and table[index] < table[index - 1]:
			monotone = false
	h.check(monotone, "and it ascends, so a percentile is a value and not a guess")
	# The tolerance is the histogram's own resolution: 2048 bins across ±1, plus the read back through a half
	# float — so the 0.01 below is that resolution and a little.
	h.check(worst < 0.01, "a linear field's quantiles are the ramp itself (worst %.4f off)" % worst)

	# **The sea level for an ocean fraction**, which is what a coastline is made of: 70.8 % under water on a
	# uniform field is the 70.8th percentile, i.e. a value near 0.416.
	h.check_near(StoichonQuantiles.value_at(table, 0.708), 0.416,
		"70.8 %% of a uniform field lies below %.3f" % StoichonQuantiles.value_at(table, 0.708), 0.02)
	# Clamped at both ends rather than extrapolated.
	h.check_near(StoichonQuantiles.value_at(table, -1.0), table[0], "a share below zero clamps", 1.0e-9)
	h.check_near(StoichonQuantiles.value_at(table, 2.0), table[table.size() - 1],
		"and one above one clamps", 1.0e-9)
	h.check_near(StoichonQuantiles.value_at(PackedFloat32Array(), 0.5), 0.0,
		"an empty table answers the datum rather than a NaN", 1.0e-9)

	# **The trap this test was written into, and out of.** A linear ramp over exactly `-1 .. 1` cannot tell
	# the binning's convention from the reconstruction's, because there the fixed range and the observed range
	# coincide — and the version that reconstructed from the *observed* min and max was wrong for two days,
	# putting Earth's sea level at the 95th percentile and drawing a featureless blue ball. So: an
	# **asymmetric** field, and the invariant stated as behaviour rather than as arithmetic.
	var skewed := Image.create_empty(256, 1, false, Image.FORMAT_RH)
	for column in 256:
		var value := lerpf(-0.6, 1.0, float(column) / 255.0)
		skewed.set_pixel(column, 0, Color(value, 0.0, 0.0, 1.0))
	var skewed_table := StoichonQuantiles.quantiles_of(skewed)
	h.check_near(skewed_table[0], -0.6, "an asymmetric field's lowest quantile is its own minimum", 0.01)
	h.check_near(skewed_table[skewed_table.size() - 1], 1.0,
		"and its highest is its own maximum", 0.01)
	h.check_near(StoichonQuantiles.value_at(skewed_table, 0.5), 0.2,
		"a distribution from -0.6 to 1.0 has its median at 0.2", 0.02)
	# **The invariant the picture rests on**: the value at an ocean fraction puts that fraction below it.
	var fractions := [0.25, 0.5, 0.708, 0.9]
	for share in fractions:
		var level := StoichonQuantiles.value_at(skewed_table, share)
		var below := 0
		for column in 256:
			if skewed.get_pixel(column, 0).r < level:
				below += 1
		h.check_near(float(below) / 256.0, share,
			"%.1f %% of the field lies below value_at(%.3f)" % [share * 100.0, share], 0.02)


## **The surface field's own quantile table** — range-adaptive, because the field runs past ±1 with its plates
## and craters, where `StoichonQuantiles.quantiles_of` assumes [-1, 1] and would pile everything outside into
## the end bins.
func _test_the_field_quantiles(h) -> void:
	h.check(StoichonSurfaceField.quantiles_of_values(PackedFloat32Array()).size()
		== StoichonQuantiles.QUANTILES, "an empty sample still gives a 65-entry table")
	# **A skewed sample from -3 to 1**, so the fixed-range and observed-range conventions cannot coincide —
	# the trap `_test_the_histogram` documents. Value = -3 + 4·t², t uniform in [0, 1]: half the sample is
	# below t = 0.5, i.e. below -2.
	var values := PackedFloat32Array()
	values.resize(4096)
	for index in values.size():
		var t := float(index) / float(values.size() - 1)
		values[index] = -3.0 + 4.0 * t * t
	var table := StoichonSurfaceField.quantiles_of_values(values)
	h.check_near(table[0], -3.0, "the table's lowest entry is the sample's own minimum", 1.0e-4)
	h.check_near(table[table.size() - 1], 1.0, "and its highest is the sample's own maximum", 1.0e-4)
	var monotone := true
	for index in range(1, table.size()):
		if table[index] < table[index - 1]:
			monotone = false
	h.check(monotone, "and it ascends throughout")
	h.check_near(StoichonQuantiles.value_at(table, 0.5), -2.0,
		"the median of -3 + 4·t² is -2 (%.3f)" % StoichonQuantiles.value_at(table, 0.5), 0.05)
	# **The invariant the coastline rests on**: the value at an ocean fraction puts that fraction below it.
	for share in [0.1, 0.5, 0.708, 0.9]:
		var level := StoichonQuantiles.value_at(table, share)
		var below := 0
		for value in values:
			if value < level:
				below += 1
		h.check_near(float(below) / float(values.size()), share,
			"%.1f %% of the sample lies below value_at(%.3f)" % [share * 100.0, share], 0.02)
