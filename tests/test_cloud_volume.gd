extends RefCounted
## **The local cloud volume: the slab it stands for, the slot it takes, and the handover it shares with the deck.**
##
## All arithmetic and scene-building, no picture. Three things can go wrong here and none of them is visible
## without a frame, so all three are asserted from the data instead:
##
##   * the volume takes a band slot of its own — two transparent layers at one priority are ordered by nothing,
##     which is the fault the ring's dust sheet had until 2026-12-12;
##   * the volume's slab is the DECK's slab, measured from the same two numbers, so the medium and the shell cannot
##     stand for different clouds;
##   * the handover is the slab's own optical depth at both ends, and the worst case in between is printed rather
##     than promised.
##
## What it cannot check is the march itself — a headless run has no renderer, and `shader_check.sh` compiles a
## shader without drawing it. The look is a flight.


## **Every transparent layer of a body gets its own slot, and that now includes the volume.**
##
## `band_layout` is where the slots are decided, and the volume sits directly above the deck stack in both cases —
## it draws the same cloud the decks do and replaces them as they fade, so nothing may be interleaved.
func _test_the_band_reserves_the_volumes_slot(h) -> void:
	var cases := 0
	var ties := 0
	var out_of_band := 0
	for inside in [false, true]:
		# **Up to the clamp, not past it.** `band_layout` fits twelve decks in a sixteen-slot band; a thirteenth is a
		# deliberate limitation and it ties, which `band_layout`'s own note states rather than hides.
		for decks in 13:
			cases += 1
			var layout: Dictionary = StoichonSystemScene.band_layout(inside, decks)
			var slots: Array[int] = layout["decks"]
			var ring: int = int(layout["ring"])
			# The five kinds of layer a body can wear: the air, each deck, the volume, and the ring's pair.
			var taken: Array[int] = [int(layout["air"]), int(layout["volume"]), ring, ring - 1]
			taken.append_array(slots)
			var seen := {}
			for slot in taken:
				if slot < 0 or slot >= StoichonSystemScene.BAND_SLOTS:
					out_of_band += 1
				if seen.has(slot):
					ties += 1
				seen[slot] = true
	h.check(ties == 0, "no two transparent layers of a body share a priority (%d cases)" % cases)
	h.check(out_of_band == 0, "and every slot is inside the band, including the volume's and the ring's pair")
	# The volume is above the stack in both cases — the one relationship the handover depends on.
	var outside: Dictionary = StoichonSystemScene.band_layout(false, 2)
	h.check(int(outside["volume"]) > int((outside["decks"] as Array).max()),
		"from outside, the volume draws after every deck it replaces")


## **The volume's slab is the deck's slab.** Both come from `radius + height` and `+ thickness` — the same two
## numbers, published from the same deck — so the medium and the shell cannot come to stand for different clouds.
##
## Titan is the interesting case and it is here because of what it proved on 2026-12-12: its deck was a zero-thickness
## shell until content named the methane layer, and a volume with no slab to fill is not built at all.
func _test_the_volume_stands_for_the_decks_own_slab(h, root: Node) -> void:
	var scene := StoichonSystemScene.from_content(load("res://systems/sol.tres"))
	if scene == null or scene.build(root) == null:
		return
	for id in ["planet:earth", "moon:titan"]:
		var body: StoichonSceneBody = scene.body_by_id(id)
		h.check(body != null and not body.decks.is_empty(), "%s has a stack" % id)
		if body == null or body.decks.is_empty():
			continue
		var lowest: StoichonSceneBody.Deck = body.decks[body.decks.size() - 1]
		var volume: StoichonCloudVolume = lowest.volume
		h.check(volume != null, "and its lowest deck has a volume (%s)" % id)
		if volume == null:
			continue
		# **One deck, one slab**: the deck's own derived numbers, and not a second set that could drift.
		h.check_near(float(volume.material.get_shader_parameter("base_radius")),
			body.radius + lowest.height, "the volume's base is the deck's base (%s)" % id, 0.5)
		h.check_near(float(volume.material.get_shader_parameter("top_radius")),
			body.radius + lowest.height + lowest.thickness, "and its top is the deck's top (%s)" % id, 0.5)
		h.check_near(float(volume.material.get_shader_parameter("span")),
			lowest.thickness, "and the march spans its thickness (%s)" % id, 0.5)
		# **The prism's reach is derived, not chosen**: it is the deck's own `near_range`, so the volume covers exactly
		# the ground the shell gave up. A literal here would be a second answer to a question already answered.
		h.check_near(float(volume.material.get_shader_parameter("window_radius")),
			StoichonDeckStack.fade_range(lowest.thickness, lowest.tau),
			"and its reach is the deck's own near range (%s)" % id, 0.5)
		h.check(not volume.visible, "and it starts off, because nothing is near it yet (%s)" % id)
	# **A haze has no slab to fill** and states `thickness` 0 by design, so it gets no volume — Jupiter's white zones
	# are the case in this system.
	var hazy := false
	for body in scene.bodies:
		for deck in body.decks:
			if deck.haze and deck.volume != null:
				hazy = true
	h.check(not hazy, "no haze layer gets a volume, because it has no thickness to march")
	root.remove_child(scene.container)
	scene.container.free()


## **The handover is the slab's own optical depth at every weight**, not only at its ends.
##
## The deck keeps `τ · (1 − w)` and the volume takes `τ · w`, so the two transmittances multiply back to `exp(−τ)`.
## It is an identity rather than an approximation, which is why the band here is float noise: the earlier version
## scaled the ALPHA instead and left a slab at T 0.05 reading 0.28 half-way through — a hole in an opaque cloud.
func _test_the_handover_conserves_the_slab(h) -> void:
	var worst := 0.0
	var worst_at := ""
	for slab in [0.95, 0.8, 0.5, 0.2, 0.05]:
		for step in 9:
			var weight := float(step) / 8.0
			var composite: float = StoichonCloudVolume.composite_transmittance(slab, weight)
			var deviation := absf(composite - float(slab)) / float(slab)
			if deviation > worst:
				worst = deviation
				worst_at = "T %.2f at weight %.2f → %.4f" % [slab, weight, composite]
	h.check(worst < 1.0e-5,
		"the cloud is the slab's own opacity at every point in the handover (%s)" % worst_at)
	print("    ---   worst handover deviation: %s (%s)" % [str(worst), worst_at])


## **The gate, and it is `near_range`** — the same distance at which the deck's own near fade has already made the
## shell see-through. Zero at the far end and one inside the slab, so walking through gives 1 for the crossing
## rather than a ramp with a peak in the middle.
func _test_the_volume_is_off_away_from_its_slab(h) -> void:
	var near := 8825.0
	h.check_near(StoichonCloudVolume.weight_at(0.0, near), 1.0, "inside the slab the volume owns the cloud", 1.0e-9)
	h.check_near(StoichonCloudVolume.weight_at(near, near), 0.0, "and at its reach it owns none of it", 1.0e-9)
	h.check_near(StoichonCloudVolume.weight_at(near * 4.0, near), 0.0, "and stays off beyond it", 1.0e-9)
	h.check_near(StoichonCloudVolume.weight_at(10.0, 0.0), 0.0,
		"a deck with no reach hands over to nothing, rather than to everything", 1.0e-9)


func run(h, root: Node) -> void:
	_test_the_band_reserves_the_volumes_slot(h)
	_test_the_volume_stands_for_the_decks_own_slab(h, root)
	_test_the_handover_conserves_the_slab(h)
	_test_the_volume_is_off_away_from_its_slab(h)
