class_name StoichonScenePatches
extends RefCounted
## **The patch pipeline: the walk, the rebuild, and the publish.** One machine, one file — which triangles a
## body wears, how they become arrays, and how those arrays land on its mesh.
##
## **What it owns:** the selection handshake, the pool tasks that select and merge, the heights device and the
## offset that reads it, and the tree's own counts (`triangles`, `chunks`, `deepest`). **What it does not own:**
## the bodies, their nodes, or when any of this runs — `StoichonSystemScene.update_lod` decides that once a frame
## and hands the body list in. The bodies are passed rather than stored, so there is no reference back into the
## scene and no `RefCounted` cycle to leak.
##
## **Why it is a file of its own:** this is 660 lines that share nothing with the rest of the scene but a body's
## own patch members, and every change to it used to land in the 2,900-line `system_scene.gd` beside every other
## feature's wiring. `docs/API.md` § Where a feature lives is the map this belongs to.
##
## **A body's patch state lives on the body** (`patch_chunks`, `patch_task`, `patch_arrays`, …), so a walk, a
## rebuild and a publish are three halves of one handshake per body, and what survives a frame is with the thing
## it describes.

## **The scene's own device for the field's heights**, opened on the first rebuild that needs it and closed by
## [method close]. Separate from the surface bake's device because their lifetimes differ: a bake happens once per
## body at build and that device is closed straight after, where a translation happens on every walk for the whole
## session. One device must not be freed while the other still wants it.
var _heights_gpu: StoichonSurfaceGpu
## **Whether the heights have ever come back empty, so the reason is said once.** A translation that cannot get heights
## draws the whole ground on the datum, which is a perfectly plausible picture of a body with no terrain — so the one
## thing that made the 2026-11-01 kernel failure expensive was that it looked like a design choice. The failure is
## silent in the draw path and loud only in the reason `StoichonSurfaceGpu.error()` already carries.
var _translation_failed_reported := false
## Triangles in the geometry the last publish left in place — the instrument the plan's first trap names: if this
## does not move when a body's screen size does, the policy is not being consulted.
var triangles := 0
## The tree's numbers, counted off what is drawn — see [method count_drawn_triangles].
var chunks := 0
var deepest := 0
## The tint in force, so the shader parameter is written when the setting moves and not every frame. Read by the
## walk gate in `StoichonSystemScene.update_lod`, which is why it is not private.
var depth_tint := false
## The `flat` mode in force, for the same reason as the tint: a uniform write per body per frame is pointless work.
var _flat_shaded := true


## **Whether this pipeline has let go of its device**, after which it must do nothing at all.
##
## **A drain can still run after `close()`, and that is not hypothetical**: `main.gd` closes the scene on the way
## out, and the container's `tree_exiting` then drains the pool — so a body holding a height request reaches
## `_heights_gpu.collect_heights()` on a device that is gone. That was `Invalid call. Nonexistent function
## 'collect_heights' in base 'Nil'` on 2026-12-02, three thousand frames into a flight, followed by the exit
## segfault the whole `close()` dance exists to prevent: the request never completed, so the publish never
## finished, so a pool task and a mesh outlived the engine.
var _closed := false


## **Let go of the heights device.** A local `RenderingDevice` left alive for the process to destroy at teardown
## segfaults on exit (exit 139), and this one lives the whole session — so it is the one most likely to be left
## behind. Its own device, its own lifetime, which is why it is closed here and by nothing else.
func close() -> void:
	_closed = true
	if _heights_gpu != null:
		_heights_gpu.close()
		_heights_gpu = null


## **The debug tint and the `flat` mode, published only when one of them changes.** A uniform write per body per frame
## would be affordable and pointless; a value cached at startup would stop the setting being hot, which is the project's
## trap.
func publish_surface_flags(bodies: Array[StoichonSceneBody], flat: bool) -> void:
	var wanted := bool(StoichonSettings.get_value("render.depth_tint"))
	if wanted == depth_tint and flat == _flat_shaded:
		return
	# **The tint's colour lives in the arrays**, so a change has to rebuild them — through the walk gate above, which
	# compares `depth_tint`; `flat` is a uniform and only ever changes a branch in the fragment.
	depth_tint = wanted
	_flat_shaded = flat
	for body in bodies:
		var material := body.mesh_material as ShaderMaterial
		if material == null:
			continue
		material.set_shader_parameter("tint_amount", 1.0 if wanted else 0.0)
		material.set_shader_parameter("flat_mode", 1.0 if flat else 0.0)
	# **The colour lives in the arrays now, so a tint change has to rebuild them — but through the walk gate, not from
	# here.** Requesting a build in this function left a pool task holding the scene after teardown, which segfaults at
	# exit (measured: 997 checks passed, then exit 139); the gate is drained by `await_patch_builds` on `tree_exiting`,
	# so that is where a rebuild belongs — the gate below sees `depth_tint` differ from what the last walk recorded and
	# opens by itself.


## **Ask for a walk, and let the pool do it.** The inputs are captured into the task's arguments rather than read off
## the body, because a worker that reads a member the main thread reassigns is the use-after-free this project already
## paid for. The bookkeeping is stamped *here*, when the walk actually starts, so the gate closes against the numbers
## that walk ran with; a request arriving while one is in flight returns without stamping, and the gate asks again next
## frame — cheaper than a queue and correct without one.
##
## The previous selection stays drawn until the new one lands, because `_poll_patch_builds` keeps the mesh it already
## has. So a walk that takes a frame lags by a coarser frame, never by a hole: the LOD rule's publish-over.
func request_walk(
	body: StoichonSceneBody, distance: float, direction: Vector3, pixel: float, epsilon: float,
	wireframe: bool, cover: float, facet_angle: float
) -> void:
	if body.patch_walk_task != -1:
		return
	body.patch_walk_distance = distance
	body.patch_walk_direction = direction
	body.patch_walk_epsilon = epsilon
	body.patch_walk_wireframe = wireframe
	body.patch_walk_tinted = depth_tint
	body.patch_walk_cover = cover
	body.patch_walk_facet = facet_angle
	body.patch_walk_task = WorkerThreadPool.add_task(
		Callable(self, "_walk_patches").bind(
			body, distance, direction, body.radius, pixel, epsilon, cover, facet_angle
		)
	)


## **How far out this body's selection has to reach**, in radians — the furthest a layer drawn on it can be seen.
##
## **One array is worn by every layer**, so the walk has to cover the union: a deck at 1.4 km is visible 27x further
## than the ground whose triangles it copies, and without this the deck was cut off at the ground's horizon with sky
## beyond it (2026-11-02, flown). The ground and the sea are then built out to the same cap and most of that is
## behind their own horizon — hidden, and cheap, because the LOD law makes the far ring whatever size the distance
## allows.
##
## **Only layers that are actually drawn count**, which is Evert's own phrasing — *"dynamically select the biggest
## radius for whatever is on screen"* — so turning the clouds off gives the walk back its surface horizon and costs
## nothing. `_update_decks` has already applied `render.cloud_decks` to `visible` by the time this runs.
##
## The layer's **base** radius, not its top: the mesh sits at `radius + height`, and the slab's thickness is a
## shading quantity that the geometry does not wear.
func cover_angle(body: StoichonSceneBody, distance: float) -> float:
	var cover := StoichonPatches.cover_angle(distance, body.radius, body.radius)
	# **And the BASINS**, which is the other half of why a selection can end in mid-air: a surface below the datum has a
	# *wider* visible cap than the sphere it is drawn on, so the walk that stops at the datum's horizon leaves the edge
	# of the ocean floor falling off into black. That is exactly what the 2026-11-01 flight saw at 142 m in wireframe,
	# and the clamp that hid it has gone (2026-11-02) — this is the fix that lets the basins exist.
	if body.surface_plan != null:
		var deepest := (body.sea_level - body.field_min) * body.surface_plan.amplitude
		if deepest > 1.0:
			cover = maxf(cover, StoichonPatches.cover_angle(
				distance, body.radius, body.radius - deepest
			))
	for deck in body.decks:
		if deck.node == null or not deck.node.visible:
			continue
		cover = maxf(cover, StoichonPatches.cover_angle(
			distance, body.radius, body.radius + deck.height
		))
	# **AND THE TOP OF THE AIR**, which reaches further than any deck and is what you actually see the far side of.
	# Evert, 2026-12-06, under Saturn's decks: *"Its the same haze with no cloud in it. I can see the far triangles
	# disappearing, and underneath them would be ground I can no longer see. So, the patches are not going around far
	# enough"* — the cap was the union of the ground's, the sea's and the decks' horizons, and from inside a deep
	# atmosphere the shell being looked along extends past all three. Gauged by the atmosphere's own top
	# (`body.sky_top`), a deck can never be cut off short of the furthest thing that can be seen around the curve.
	#
	# **Cheap where it matters**: the extra cap is the far ring, and the LOD law makes a far ring whatever size the
	# distance allows — the same reason the ground and the sea are already built out past their own horizon.
	if body.air_shell != null and body.sky_top > 0.0:
		cover = maxf(cover, StoichonPatches.cover_angle(
			distance, body.radius, body.radius + body.sky_top
		))
	return cover


## **Runs on a worker thread.** Pure arithmetic over immutable data — no node, no `RenderingServer`, no settings — and
## it writes exactly one field.
func _walk_patches(
	body: StoichonSceneBody, distance: float, direction: Vector3, radius: float, pixel: float,
	epsilon: float, cover: float, facet_angle: float
) -> void:
	body.patch_walk_chunks = StoichonPatches.select(
		distance, direction, radius, pixel, epsilon, cover, facet_angle
	)


## **The main thread's half of a walk**, once a frame: publish the selection and ask its rebuild in the same frame.
func poll_walks(bodies: Array[StoichonSceneBody]) -> void:
	if _closed:
		return
	for body in bodies:
		if body.patch_walk_task == -1:
			continue
		# **Asked before waiting**, because waiting consumes the task — the same trap as the build poll below.
		if not WorkerThreadPool.is_task_completed(body.patch_walk_task):
			continue
		WorkerThreadPool.wait_for_task_completion(body.patch_walk_task)
		body.patch_walk_task = -1
		body.patch_chunks = body.patch_walk_chunks
		# **A selection of nothing has a reason, and it is worth printing once.** `select()` refuses a sphere it
		# cannot see round — the eye at or below the surface, or a pixel angle or budget of zero — and an empty
		# answer looks exactly like a body that was never walked.
		if body.patch_chunks.is_empty() and not body.patch_empty_reported:
			body.patch_empty_reported = true
			StoichonDebug.say("PATCH: %s has no patches — the walk answered empty at %.1f m" % [
				body.name, body.patch_walk_distance
			])
		request_patch_build(body, body.patch_walk_wireframe)


## **Ask for a rebuild, without doing it here.** The merged chunk arrays are the expensive half of a
## rebuild and they touch nothing that needs the main thread, so they go to the pool; the mesh is built
## from them in `_poll_patch_builds`, because `add_surface_from_arrays` is a `RenderingServer` call and
## that is the one boundary that cannot be crossed.
##
## **`patch_triangles` is not written until the arrays land**: the count on the body describes the mesh
## that is actually there, never the one that was asked for.
func request_patch_build(body: StoichonSceneBody, lines: bool) -> void:
	# **The origin the geometry is measured from: the ground under the eye.** It is the *ground* point rather than the
	# eye, because what must stay small is the geometry, not the observer.
	#
	# **Nothing else is remembered here, and that is the fix.** Every other input this call hands the worker is an
	# argument, and the publish reads what the build *produced* (`patch_arrays_*`). The two request members written
	# here used to answer for a build they did not describe, because this function overwrites them **before** the
	# in-flight guard returns — so a deferred request clobbered the build it deferred behind.
	body.patch_task_origin = body.patch_walk_direction * body.radius
	if body.patch_task != -1:
		# A build is already in flight. Its result will be published and then seen to be stale, which
		# starts the next one — cheaper than a queue and correct without one.
		return
	body.patch_arrays = []
	body.patch_task = WorkerThreadPool.add_task(
		Callable(self, "_build_patch_arrays").bind(
			body, body.patch_chunks, lines, body.radius, body.patch_task_origin,
			# **Captured here, not read on the worker**: the worker touches no settings, and a tint that changed while
			# the build was in flight must not change the arrays the next publish pairs with this origin.
			bool(StoichonSettings.get_value("render.depth_tint")),
			body.lattice
		)
	)


## **Runs on a worker thread.** Reads the static chunk cache (which locks) and writes one field on one
## body; touches no node, no `RenderingServer` and no settings.
##
## **A deck's geometry is built HERE too, from the same selection and the same lattice** — that is what makes a deck
## and the surface under it one tessellation rather than two. Evert, 2026-11-01: *"We need to use that for the basis
## of each deck, the surface and the ocean... EVERYTHING that is on the planet that the user can see."* Only the
## radius differs: a condensation level is a level, so a deck is the same points scaled to `radius + height`, with no
## terrain — and the radius is all the separation there is, so a deck cannot disagree with the ground about which
## triangles exist.
func _build_patch_arrays(
	body: StoichonSceneBody, chunks: Array, lines: bool, radius: float, origin: Vector3,
	tinted: bool, lattice: StoichonPatches.Lattice
) -> void:
	# **ONE mesh comes out of a walk, and every consumer is a COPY of it.** That is the whole rule.
	#
	# Evert, 2026-11-01: *"The mesh that has been created by the walks shall be copied, and each vertex translated.
	# _nothing else_ No new vertexes.... When looked at from above, there should be three meshes, only differing in what
	# height each vertex is."*
	#
	# So there is exactly one call to `lines_of`/`arrays_of` here, and the three (or 1 + N) meshes are that same array
	# with one operation applied per copy: the datum sphere moved by nothing, the surface moved along each vertex's own
	# direction by its height, each deck scaled to its level. Same points, same order, same index array — a difference
	# between them is a difference in height and can be nothing else. Two `lines_of()` calls with the same arguments are
	# deterministic and did agree, but they were two merges and two chances to disagree, and the claim the view exists
	# to make is that the surface IS the subdivision.
	var base: Array = (
		StoichonPatches.lines_of(chunks, radius, origin) if lines
		else StoichonPatches.arrays_of(chunks, radius, origin, tinted, lattice)
	)
	if lines:
		# **The datum lattice, untouched** — and the surface's copy of it, which `_apply_offsets` moves. **Deep**,
		# so the translation cannot write through: a `PackedVector3Array` is copy-on-write and would have survived
		# anyway, but "it happens to be safe" is not the guarantee being offered.
		body.sphere_arrays = base
		body.patch_arrays = base.duplicate(true)
	else:
		# **A copy here too, and for the reason Evert stated rather than for the wireframe.** Evert, 2026-11-01:
		# *"The mesh that has been created by the walks shall be copied, and each vertex translated."* This path used
		# to keep the array ITSELF, which worked only because the decks and the sea take their copies earlier in this
		# function — an ordering accident, not a guarantee. A body whose surface is never drawn still needs the rule
		# to hold, so the translation can never write through to the array every other consumer is built from.
		body.sphere_arrays = []
		body.patch_arrays = base.duplicate(true)
	# **Each deck is the same mesh, scaled to its level.** A vertex is metres from a near-eye origin, so moving the whole
	# mesh from `radius` to `radius + height` is one multiply, and the origin goes the same way: exactly what a copy with
	# every vertex at a different radius means. The alternative — asking the walk again at the deck's radius — built a
	# second array from the same chunks, which is the fault this file is being corrected for.
	# **The sea is the ground's own array**, not a scaled copy: its surface is the datum exactly, so there is nothing
	# to scale and nothing that can drift by a rounding.
	if body.ocean != null:
		body.ocean_arrays = base.duplicate(true)
		body.ocean_arrays_origin = origin
	if body.interior != null:
		var floor_ratio: float = (radius + body.interior_depth) / maxf(radius, 1.0)
		body.interior_arrays_origin = origin * floor_ratio
		body.interior_arrays = _scaled_copy(base, floor_ratio)
	for deck in body.decks:
		var ratio: float = (radius + deck.height) / maxf(radius, 1.0)
		deck.origin = origin * ratio
		deck.arrays_lines = lines
		deck.arrays = _scaled_copy(base, ratio)
	# **The origin these arrays were measured from, written beside them.** The publish places the mesh at this and not
	# at `patch_task_origin`, because that member is overwritten by every request: a build that lands after a later
	# request has already moved the origin was being drawn `|new - old|` from where its vertices were measured — a
	# whole-mesh jump, seen in flight as a regular shudder at low altitude. Evert, 2026-10-30: *"there is a regular
	# jump for the surface, which I am assuming is the publishing of the updated vertexes after a walk."* Exactly that.
	body.patch_arrays_origin = origin
	# **The heights kernel's input, prepared HERE** — 52 000 vertices measured 5 ms of the main thread's frame
	# when the publish did it, and both inputs (the vertices and the origin) are already in this task's hands.
	# A pure function of data, no node and no device, so it is legal on a worker.
	_prepare_heights(body, base[0], origin, base[1], lines)
	# **The rest of what the publish must know about THESE arrays**, for the same reason as the origin above: the
	# request members are overwritten by the next request even when it is deferred, so a build landing after one was
	# drawn as a LINES mesh from solid arrays, given the wrong material, its triangle count divided by six instead of
	# three, and judged against a selection it was never built for.
	body.patch_arrays_chunks = chunks
	body.patch_arrays_wireframe = lines


## **A direction per vertex, and those directions packed for the heights kernel** — on the worker, because it is a
## per-vertex loop over the same tens of thousands of points the mesh has.
##
## The direction is recovered from the vertex exactly as `_apply_offsets` and the draw shader do: a vertex is
## metres from the lattice's own origin, so adding the origin back gives the offset from the body's centre, and a
## double-precision normalise of a 6,371 km vector is exact enough for a direction.
func _prepare_heights(
	body: StoichonSceneBody, vertices: PackedVector3Array, origin: Vector3,
	indices: PackedInt32Array, edges: bool
) -> void:
	if body.surface_plan == null or vertices.is_empty():
		body.patch_directions = PackedVector3Array()
		body.patch_input = PackedByteArray()
		return
	var directions := PackedVector3Array()
	directions.resize(vertices.size())
	for index in vertices.size():
		directions[index] = (vertices[index] + origin).normalized()
	# **The shortest edge at each vertex, squared — the footprint that vertex is band-limited by.** The geometry
	# must not sample the field finer than its own facets: the craters (2026-12-16) reach a few metres, so a vertex
	# sampled detail several times finer than the facet spacing, its height was effectively a random draw, and the
	# surface jumped every time the walk rebuilt the mesh. A shared vertex on a seam takes the finer side's
	# spacing, which is the band the mesh can draw there. `edges` is true for the wireframe's pair list.
	var shortest := PackedFloat32Array()
	shortest.resize(vertices.size())
	shortest.fill(-1.0)
	if edges:
		for pair in range(0, indices.size(), 2):
			_keep_shortest(shortest, vertices, indices[pair], indices[pair + 1])
	else:
		for triangle in range(0, indices.size(), 3):
			var a := indices[triangle]
			var b := indices[triangle + 1]
			var c := indices[triangle + 2]
			_keep_shortest(shortest, vertices, a, b)
			_keep_shortest(shortest, vertices, b, c)
			_keep_shortest(shortest, vertices, c, a)
	var footprints := PackedFloat32Array()
	footprints.resize(vertices.size())
	var inverse_radius := 1.0 / maxf(body.radius, 1.0)
	for index in vertices.size():
		# Unreferenced lattice points (the buffer is append-only) keep 0 — no limit; they are never drawn.
		footprints[index] = sqrt(maxf(shortest[index], 0.0)) * inverse_radius
	body.patch_directions = directions
	body.patch_input = StoichonSurfaceGpu.pack_directions(directions, footprints)


static func _keep_shortest(
	shortest: PackedFloat32Array, vertices: PackedVector3Array, a: int, b: int
) -> void:
	var squared := vertices[a].distance_squared_to(vertices[b])
	if shortest[a] < 0.0 or squared < shortest[a]:
		shortest[a] = squared
	if shortest[b] < 0.0 or squared < shortest[b]:
		shortest[b] = squared


## **Put a published mesh where its vertices were measured from — and tell the interpolator, or it glides.**
##
## A publish writes this transform from `_process`, on a node that did not move on the physics tick: that is a
## **teleport**, and `physics/common/physics_interpolation` is on. Without the reset the interpolator still holds the
## origin the *previous* build was measured from and draws the node sliding to the new one across a tick — while the
## vertex data under it already carries the new origin. Every vertex is then drawn
## `unit * radius - origin_new + lerp(origin_old, origin_new, t)`, i.e. the whole lattice displaced by
## `(t - 1) * (origin_new - origin_old)` for one frame and back to nothing the next.
##
## **That delta is the eye's own motion since the last publish** — `LOG_GATE` is 1 % of the distance — so the lurch
## grows with speed, vanishes at rest, and grows with the gate: the ten-times-a-second walk of 2026-10-29 shrank it
## tenfold and was read as a fix, because it hid this. Evert, 2026-11-02, on the original symptom: *"the entire
## lattice moves a couple of pixels for one frame, then moves back to the original position in the next."*
##
## The same law as `StoichonFrameTree.place_in_frame` and `_place_point`, which is where the idiom comes from; these
## nodes were simply not on the list, because before the rebase they had no transform to teleport.
##
## The scale goes with the position because the pair is one decision: a basis holding 6,371,000 is what rounded every
## vertex at 0.76 m (see `StoichonPatches.rebase`), so a published mesh is metres from its origin and scale 1.
func _teleport(node: Node3D, origin: Vector3) -> void:
	node.position = origin
	node.scale = Vector3.ONE
	node.reset_physics_interpolation()


## **A copy of a mesh with every vertex at a different radius** — the one operation a deck is. The index array (and a
## colour, when the tint asked for one) is carried across untouched, because the deck is the *same* triangles; only
## where each point sits changes.
func _scaled_copy(arrays: Array, factor: float) -> Array:
	var copy := arrays.duplicate(true)
	var vertices: PackedVector3Array = copy[0]
	for index in vertices.size():
		vertices[index] *= factor
	copy[0] = vertices
	return copy


## **The main thread's half**, once a frame: the arrays become a mesh, and the body starts drawing it.
##
## **`is_task_completed` must be asked before `wait_for_task_completion`, never after** — waiting consumes
## the task, so a second question about it answers *no* and the poll silently does nothing. That mistake
## cost a session, and it shows up as a body with no mesh rather than as a failure.
func poll_patch_builds(bodies: Array[StoichonSceneBody]) -> void:
	if _closed:
		return
	for body in bodies:
		if body.patch_task == -1:
			continue
		# **ONE publish in flight per body.** A publish spans frames, and everything it will draw is captured
		# when its build lands — so a second build taken while one is in flight would overwrite that capture,
		# and the first publish would either draw the newer arrays or lose the only copy of the sea's. The
		# landed build simply waits in `patch_task`; it is already complete, and this poll revisits it.
		if body.patch_publish_record.size() > 0 or body.patch_height_request != -1 \
				or body.patch_offset_task != -1:
			continue
		if not WorkerThreadPool.is_task_completed(body.patch_task):
			continue
		WorkerThreadPool.wait_for_task_completion(body.patch_task)
		body.patch_task = -1
		var arrays := body.patch_arrays
		body.patch_arrays = []
		# **Read from the arrays' own record, never from the request members** — see `_build_patch_arrays`. This is
		# the whole fix: a publish describes the build that produced it.
		var lines := body.patch_arrays_wireframe
		var published := body.patch_arrays_chunks
		# **An empty selection is a real answer** — the eye inside the body, or a sphere whose whole surface
		# is over its own horizon — and it is not a reason to throw the geometry away. `add_surface_from_arrays`
		# refuses an empty surface (the rendering server logs `array_len == 0` every frame it is asked), so an
		# empty build publishes nothing and **the mesh that is already there stays**: a stale equator is worth
		# more than a frame with no ground in it, and a frame with no ground in it is what swings the exposure.
		if body.mesh == null:
			continue
		if arrays.is_empty() or (arrays[0] as PackedVector3Array).is_empty():
			continue
		# **The publish is now three stages**, because the middle one waits on the GPU: the heights are
		# dispatched here, collected a frame later, and the vertices are offset on the pool. See
		# `_begin_publish` and `_poll_publishes` — the inline version cost 11-13 ms of the frame it landed on,
		# of which `sync()` was 4-5 and the offset another 5-7.
		_begin_publish(body, arrays, lines, published)


## **The publish proper**: the arrays become a mesh and go on the nodes. Everything up to here was arithmetic, and all
## of it is tested without a rendering device. **One scale**, `amplitude` metres per field unit: the field itself now carries the
## asymmetry between land and ocean (`surface_plate_level` gives continental and oceanic crust as two populations), so
## nothing here has to know which side of the datum it is on.
##
## That is the whole of the change from two days of special cases: the ground is the field times one number, minus where
## the sea is. `StoichonSurfaceModel.sea_level_percentile` derives the datum as the LIQUID fraction of the coverage
## resolved through the measured quantiles, so a vertex at the datum does not move and the coast is exact by
## construction, while the ship's altitude, the framings' bands and a deck's condensation level keep measuring from the
## same sphere.
##
## - **a body with an ocean**: the land rises through the decks above the datum and the basins fall below it;
## - **a barren body**: the liquid fraction is 0, so the datum is the field's own floor and every vertex is at or above
##   it — there is no basin branch to take, and nothing is flattened.
##
## **A basin is only drawable because the walk's cap reaches it** — a surface BELOW the datum has a *wider* visible cap
## than the sphere, which is what the 2026-11-01 flight found as a black band and what `_cover_angle` answers.
##
## **Pure, and it writes in place.** The offset is RADIAL, so a shared point cannot be moved two ways by two triangles —
## there is one point and one direction.
static func offset_vertices(
	vertices: PackedVector3Array, directions: PackedVector3Array, heights: PackedFloat32Array,
	sea_level: float, amplitude: float
) -> void:
	for index in vertices.size():
		var metres := (heights[index] - sea_level) * amplitude
		vertices[index] += directions[index] * metres


func _publish_patch(body: StoichonSceneBody, record: Dictionary) -> void:
	# **Everything this draws comes out of `record`, never off the body.** A publish now spans two frames, so a
	# build can land in the middle of one — and every array here (`ocean_arrays`, `interior_arrays`,
	# `sphere_arrays`, each deck's `arrays`, `patch_arrays_origin`) is written by that worker. Reading them at
	# publish time drew, at best, a newer lattice than the ground beside it, and at worst nothing: each publish
	# empties the fields it consumed, so a second publish over the same build assigned a NULL mesh to the sea.
	# That is the ocean that took a while to appear.
	var arrays: Array = record["arrays"]
	var lines: bool = record["lines"]
	var published: Array = record["chunks"]
	var origin: Vector3 = record["origin"]
	body.mesh.mesh = (
		StoichonPatches.lines_mesh_from(arrays) if lines
		else StoichonPatches.mesh_from(arrays)
	)
	# **The vertices are metres from this origin**, so the node carries the origin and drops the radius scale —
	# and the pair is written here, beside the mesh, so the transform can never describe a different build. The
	# scale has to be 1: a basis holding 6,371,000 is what rounded every vertex at 0.76 m (see `rebase`).
	_teleport(body.mesh, origin)
	# **The origin the vertices are measured from, for the normal.** The mesh carries no normal array: the surface's
	# direction is `VERTEX + patch_origin`, computed in the vertex stage. Published beside the transform it belongs
	# to, so the two cannot describe different builds.
	(body.mesh_material as ShaderMaterial).set_shader_parameter("patch_origin", origin)
	# **A deck is the SAME lattice, translated to its level** — so it publishes here, beside the ground, from the
	# arrays the same worker task built out of the same selection. Its node has scale 1 and the origin on its
	# position for the reason the ground's does (see `rebase`), and `patch_origin` goes on its material for the
	# reason the ground's does too: the deck shader's direction is `VERTEX + patch_origin`.
	#
	# **An empty build publishes nothing and the old mesh stays**, exactly as for the ground: a deck one selection
	# stale is worth more than a frame with the clouds gone.
	for entry in record["decks"]:
		var deck: StoichonSceneBody.Deck = entry["deck"]
		var deck_arrays: Array = entry["arrays"]
		var deck_lines: bool = entry["lines"]
		if deck_arrays.is_empty():
			continue
		deck.node.mesh = (
			StoichonPatches.lines_mesh_from(deck_arrays) if deck_lines
			else StoichonPatches.mesh_from(deck_arrays)
		)
		if deck.node.mesh == null:
			continue
		_teleport(deck.node, entry["origin"])
		(deck.material as ShaderMaterial).set_shader_parameter("patch_origin", entry["origin"])
		# **The material follows the VIEW, and the switch does not touch it**: in a wireframe the deck wears the
		# same unshaded line material the ground does, and otherwise the cloud's own. Published only when it is
		# different and never as null — an empty `material_override` falls back to the engine's unshaded default,
		# which reads as "the deck lost its shading".
		var deck_wanted := (
			StoichonBodyRenderer.wireframe_material() if deck_lines
			else deck.material
		)
		if deck.node.material_override != deck_wanted:
			deck.node.material_override = deck_wanted
	# **The sea**, from the same walk and the same array: it is the ground's own points at ratio 1.0.
	if body.ocean != null and not (record["ocean"] as Array).is_empty():
		body.ocean.mesh = StoichonPatches.mesh_from(record["ocean"])
		if body.ocean.mesh != null:
			_teleport(body.ocean, record["ocean_origin"])
			(body.ocean_material as ShaderMaterial).set_shader_parameter(
				"patch_origin", record["ocean_origin"]
			)
	# **The interior floor**, from the same walk and scaled to its own radius — the same lattice as the decks
	# above it, so the two cannot disagree about where the body is.
	if body.interior != null and not (record["interior"] as Array).is_empty():
		body.interior.mesh = StoichonPatches.mesh_from(record["interior"])
		if body.interior.mesh != null:
			_teleport(body.interior, record["interior_origin"])
			(body.interior_material as ShaderMaterial).set_shader_parameter(
				"patch_origin", record["interior_origin"]
			)
	# **The datum lattice's lines**, published beside the rest from the same walk — same points, same origin, nothing
	# translated. Unlike a deck this is never "kept from the last build": a stale sphere would be a different
	# subdivision from the surface beside it, which is the one thing the view exists to disprove.
	if body.sphere != null and not (record["sphere"] as Array).is_empty():
		body.sphere.mesh = StoichonPatches.lines_mesh_from(record["sphere"])
		if body.sphere.mesh != null:
			_teleport(body.sphere, origin)
	# **A material is published only when it is a different material**, and never a null one: assigning
	# `material_override = null` silently falls back to the engine's default material, which is unshaded —
	# it reads as "the surface lost its shading", far from the line that did it.
	var wanted := (
		StoichonBodyRenderer.wireframe_material() if lines
		else body.mesh_material
	)
	if wanted == null:
		push_warning("PATCH: %s has no material to publish" % body.name)
	elif body.mesh.material_override != wanted:
		body.mesh.material_override = wanted
	# **Triangles come from the index array for an indexed mesh** and from the segment count for lines — reading a
	# vertex count here would now report the number of *points*, which sharing has just made several times smaller.
	body.patch_triangles = (
		(arrays[1] as PackedInt32Array).size() / 6 if lines
		else (arrays[1] as PackedInt32Array).size() / 3
	)
	# The selection moved while this was building, so the answer is already out of date.
	#
	# **`lines`, not `body.patch_walk_wireframe`** — the mode of the build that was just published, not whatever a walk
	# asked for meanwhile. The request members are exactly what this function must not read (see its opening rule), and
	# a re-request that read the wireframe member built a LINES mesh out of solid arrays as soon as the wireframe was
	# switched on, which is a wireframe drawn from the wrong arrays rather than a mode change.
	if published != body.patch_chunks:
		request_patch_build(body, lines)


## **Stage one of a publish**: ask the device for this mesh's heights and remember what is waiting.
##
## The heights answer "how tall is the ground in each of these directions", so they are the mesh's last input
## and they need the GPU. Waiting for them here is what made a publish cost 11-13 ms of the frame it landed
## on, so the dispatch happens now and the data is collected a frame later (`_poll_publishes`) — the mesh being
## replaced is still drawn meanwhile, which is the same trade the walk and the build already make.
##
## **With nothing to translate the publish is immediate**: a body with no surface plan, or the setting off.
func _begin_publish(body: StoichonSceneBody, arrays: Array, lines: bool, published: Array) -> void:
	# **Capture everything this publish will draw, now, and take it off the body.** Whatever follows — a build
	# landing, another publish — writes these fields, and a publish now spans frames. One publish in flight per
	# body is enforced by `_poll_patch_builds`, so this record is the only copy that matters.
	var record := {
		"arrays": arrays,
		"lines": lines,
		"chunks": published,
		"origin": body.patch_arrays_origin,
		"ocean": body.ocean_arrays,
		"ocean_origin": body.ocean_arrays_origin,
		"interior": body.interior_arrays,
		"interior_origin": body.interior_arrays_origin,
		"sphere": body.sphere_arrays,
		"decks": _capture_decks(body),
		# **The heights input travels with the publish too**, because a build landing mid-publish would
		# otherwise have it describing a different vertex set — or a different length, which is worse.
		"directions": body.patch_directions,
		"input": body.patch_input,
	}
	body.ocean_arrays = []
	body.interior_arrays = []
	body.sphere_arrays = []
	body.patch_directions = PackedVector3Array()
	body.patch_input = PackedByteArray()
	body.patch_publish_record = record

	if body.surface_plan == null or not bool(StoichonSettings.get_value("render.surface_translation")):
		_finish_publish(body)
		return
	var vertices: PackedVector3Array = arrays[0]
	if (record["directions"] as PackedVector3Array).size() != vertices.size():
		# **The worker did not prepare these** — a plan that arrived after its arrays, or arrays that were
		# replaced. Computing them here is the fallback, and it is allowed to be slow; they go into the
		# record, because the body's fields have just been emptied and a newer build may fill them.
		#
		# **`record["origin"]`, not `body.patch_arrays_origin`** — a build that landed while this publish spans
		# frames has already overwritten the body's copy, and these directions would then be prepared for a
		# different vertex set than the one being published.
		_prepare_heights(body, vertices, record["origin"] as Vector3, arrays[1], lines)
		record["directions"] = body.patch_directions
		record["input"] = body.patch_input
		body.patch_directions = PackedVector3Array()
		body.patch_input = PackedByteArray()
	if _heights_gpu == null:
		_heights_gpu = StoichonSurfaceGpu.new()
	if _heights_gpu.busy():
		# **The device takes one dispatch at a time** (`submit` then `sync`, no overlap), so a publish waits its
		# turn with the record captured. -2 is that state; `_poll_publishes` asks again every frame.
		body.patch_height_request = -2
		return
	body.patch_height_request = _heights_gpu.dispatch_heights(
		body.surface_plan,
		record["input"] as PackedByteArray,
		(record["directions"] as PackedVector3Array).size()
	)
	body.patch_height_frame = Engine.get_process_frames()
	# **Behind `--debug`**: what this publish took hold of, so a flight can say which stage went wrong
	# rather than which picture is missing. A publish is four stages now and they fail differently.
	StoichonDebug.say("PUBLISH %s: %d verts, sea=%d, interior=%d, decks=%d, heights request=%d" % [
		body.name, vertices.size(), (record["ocean"] as Array).size(),
		(record["interior"] as Array).size(), (record["decks"] as Array).size(),
		body.patch_height_request,
	])
	if body.patch_height_request < 0:
		# No device: publish the datum, which is what the body drew before its relief existed.
		_finish_publish(body)


## Each deck's arrays and the origin they go with, taken out of the body so a later build cannot overwrite them.
func _capture_decks(body: StoichonSceneBody) -> Array:
	var list: Array = []
	for deck in body.decks:
		list.append({
			"deck": deck, "arrays": deck.arrays, "origin": deck.origin, "lines": deck.arrays_lines,
		})
		deck.arrays = []
	return list


## **Stages two and three**: collect a dispatch that has had a frame, hand the vertices to the pool to be moved,
## and publish when that lands.
##
## `force` collects immediately instead of waiting a frame — for [method await_patch_builds], which a headless
## test uses and which has no frames to give.
func poll_publishes(bodies: Array[StoichonSceneBody], force := false) -> void:
	if _closed:
		return
	for body in bodies:
		if body.patch_offset_task != -1:
			if not WorkerThreadPool.is_task_completed(body.patch_offset_task):
				continue
			WorkerThreadPool.wait_for_task_completion(body.patch_offset_task)
			body.patch_offset_task = -1
			_finish_publish(body)
			continue
		if body.patch_height_request == -2:
			# Waiting for the device. Ask again; when it is free this becomes a real request this frame.
			if _heights_gpu == null or _heights_gpu.busy():
				continue
			var waiting: Dictionary = body.patch_publish_record
			body.patch_height_request = _heights_gpu.dispatch_heights(
				body.surface_plan,
				waiting["input"] as PackedByteArray,
				(waiting["directions"] as PackedVector3Array).size()
			)
			body.patch_height_frame = Engine.get_process_frames()
			if body.patch_height_request < 0:
				_finish_publish(body)
			continue
		if body.patch_height_request < 0:
			continue
		if not force and Engine.get_process_frames() <= body.patch_height_frame:
			continue
		var heights := _heights_gpu.collect_heights(body.patch_height_request)
		StoichonDebug.say("COLLECT %s: %d heights for %d directions" % [
			body.name, heights.size(),
			(body.patch_publish_record["directions"] as PackedVector3Array).size(),
		])
		body.patch_height_request = -1
		if heights.size() != (body.patch_publish_record["directions"] as PackedVector3Array).size():
			# **Say it, once.** No heights leaves the vertices on the datum and the ground draws as a smooth
			# sphere — a picture that is not obviously wrong, which is why this went unnoticed for a day while
			# the heights kernel did not compile. The reason is the device's own, and this is the only place it
			# is said.
			if not _translation_failed_reported:
				_translation_failed_reported = true
				print("TRANSLATE: %s has no heights, so its ground is drawn on the datum — %s" % [
					body.name, _heights_gpu.error() if _heights_gpu != null else "no device"
				])
			_finish_publish(body)
			continue
		# **The two numbers the offsets need are read HERE, on the main thread.** `_apply_offsets` runs on a
		# worker, and everything it is given must be a value: reading `body.sea_level` or the plan's `amplitude`
		# there is a property read on an `Object` from another thread, which is the rule this file states for its
		# two other workers and which this one broke.
		var publish: Dictionary = body.patch_publish_record
		body.patch_offset_task = WorkerThreadPool.add_task(
			Callable(self, "_apply_offsets").bind(
				publish["arrays"], publish["directions"] as PackedVector3Array, heights,
				body.sea_level, body.surface_plan.amplitude
			)
		)


## **Runs on a worker thread**: the ground's vertices, moved radially to their real heights. The arrays belong
## to this publish alone (the build made them), so nothing else reads them while this runs.
##
## **Not one `Object` reaches this function.** Everything arrives as a value the caller read on the main thread:
## `sea_level` and the plan's `amplitude` used to be read off `body` in here, and so did the publish record — both
## are property reads on an `Object` from a worker thread, which is the rule this file states for its two other
## workers. The arrays are this publish's own, made by the build and read by nobody else.
func _apply_offsets(
	arrays: Array, directions: PackedVector3Array, heights: PackedFloat32Array,
	sea_level: float, amplitude: float
) -> void:
	var vertices: PackedVector3Array = arrays[0]
	offset_vertices(vertices, directions, heights, sea_level, amplitude)
	arrays[0] = vertices


## **The publish when the vertices are final**: the mesh, the transform, the decks, the sea and the wireframe.
func _finish_publish(body: StoichonSceneBody) -> void:
	var record := body.patch_publish_record
	body.patch_publish_record = {}
	if record.is_empty() or body.mesh == null:
		return
	StoichonDebug.say("FINISH %s: sea=%d published=%s" % [
		body.name, (record["ocean"] as Array).size(),
		"yes" if (body.ocean != null and not (record["ocean"] as Array).is_empty()) else "no",
	])
	_publish_patch(body, record)


## **Join every rebuild in flight**, for a rig that has to know the mesh exists before it looks.
##
## Part of the feature rather than a test helper: a body draws nothing until its first build lands, so
## anything reading a mesh has to be able to wait for it. Polls between rounds because a publish can start
## the next build.
func await_builds(bodies: Array[StoichonSceneBody], rounds: int = 8) -> void:
	# **This one does NOT return on `_closed`, and that distinction is the whole point.** The drain runs at
	# `tree_exiting` to *join the pool tasks*, and a task still running when the engine goes away holds the body
	# it writes into — the segfault this project has paid for more than once. `close()` runs first when the exit
	# button does its own teardown, so a blanket early return here turned the join into a no-op: the pools were
	# left running and the process died on the way out (Evert, 2026-12-03, after flying through a deck — a flight
	# is what keeps a walk or a publish in the air). Only the *device* work is skipped when closed; the joins are
	# not device work.
	for _round in rounds:
		var waiting := false
		for body in bodies:
			# **Both halves**: a walk that outlives the join would publish a selection after the caller believed the
			# scene settled, which reads as a mesh one selection behind.
			while body.patch_walk_task != -1 \
					and not WorkerThreadPool.is_task_completed(body.patch_walk_task):
				OS.delay_usec(100)
			if body.patch_walk_task != -1:
				waiting = true
			while body.patch_task != -1 and not WorkerThreadPool.is_task_completed(body.patch_task):
				OS.delay_usec(100)
			if body.patch_task != -1:
				waiting = true
			# **And a publish mid-flight**: a heights dispatch, and the pool task that offsets the vertices.
			# `force` collects without waiting for a frame, because a headless test gives it none.
			# **Bounded**, because a device that never frees — another body's dispatch, say — would otherwise
			# spin here forever, and this runs at `tree_exiting`.
			for _spin in 64:
				if body.patch_height_request == -1 and body.patch_offset_task == -1:
					break
				poll_publishes(bodies, true)
				OS.delay_usec(100)
				waiting = true
			# **And an irregular body's extraction**, for the same reason a walk is drained here: a pool task still
			# running after teardown holds the object it writes into, and this project has already paid for that
			# with a segfault at exit.
			while body.irregular_task != -1 and not WorkerThreadPool.is_task_completed(body.irregular_task):
				OS.delay_usec(100)
			if body.irregular_task != -1:
				waiting = true
			StoichonIrregularBody.poll(body)
		poll_walks(bodies)
		poll_patch_builds(bodies)
		triangles = count_drawn_triangles(bodies)
		if not waiting:
			return


## **What is actually drawn this frame**, summed over the bodies: a point of light where a body is below
## the tier, its patches where it is not. One place, so the HUD's number, the instruments that compare
## against it, and the picture cannot disagree.
func count_drawn_triangles(bodies: Array[StoichonSceneBody]) -> int:
	var total := 0
	chunks = 0
	deepest = 0
	for body in bodies:
		if body.node == null:
			continue
		if body.point != null and body.point.visible:
			total += StoichonBodyRenderer.POINT_TRIANGLES
		elif body.mesh != null and body.mesh.visible:
			total += body.static_triangles if body.irregular else body.patch_triangles
			# **The tree's own numbers**, counted from the selection that is drawn, so the HUD and the mesh cannot
			# disagree about it. An irregular body has no tree; its count was taken from its mesh at build.
			chunks += body.patch_chunks.size()
			for chunk in body.patch_chunks:
				deepest = maxi(deepest, int(chunk[2]))
	return total
