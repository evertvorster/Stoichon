class_name StoichonScenePatches
extends RefCounted
## **The patch pipeline: the walk, the rebuild, and the publish.** One machine, one file — which triangles a
## body wears, how they become arrays, and how those arrays land on its mesh.
##
## **What it owns:** the selection handshake, the pool tasks that select and merge, and the tree's own counts
## (`triangles`, `chunks`, `deepest`). **What it does not own:**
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

## Triangles in the geometry the last publish left in place — the instrument the plan's first trap names: if this
## does not move when a body's screen size does, the policy is not being consulted.
var triangles := 0
## The tree's numbers, counted off what is drawn — see [method count_drawn_triangles].
var chunks := 0
var deepest := 0
## The tint in force, so the shader parameter is written when the setting moves and not every frame. Read by the
## walk gate in `StoichonSystemScene.update_lod`, which is why it is not private.
var depth_tint := false


## **Whether the scene has closed**, after which the polls must do nothing at all: `main.gd` closes the scene on
## the way out, and the container's `tree_exiting` then drains the pool.
var _closed := false

## **The surface's GPU work**: the measurement bake (at scene build) and the vertex heights (one dispatch per
## publish, collected a frame later). One device for the scene — a local `RenderingDevice` lives on the main
## thread and dies with the scene, so it is created here and closed in `close()`.
const SurfaceGpu := preload("res://addons/stoichon/system/model/surface_gpu.gd")
var _surface_gpu: SurfaceGpu = null
## The heights dispatch in flight — one at a time, scene-wide — and the body whose publish is waiting on it.
var _heights_handle: Dictionary = {}
var _heights_body: StoichonSceneBody = null
## The `flat_mode` last published, so the flag is written when the view changes and not every frame.
var _flat_published := -1.0


## **The field's distribution for one body**, measured on the GPU (a [constant MEASURE_WIDTH]-wide sample of the
## sphere) — empty when there is no device, where the caller falls back to a nominal table.
func measure_surface(plan: StoichonSurfaceField.Plan) -> PackedFloat32Array:
	if plan == null or not _open_surface_gpu():
		return PackedFloat32Array()
	return _surface_gpu.measure(plan)


func _open_surface_gpu() -> bool:
	if _surface_gpu == null:
		_surface_gpu = SurfaceGpu.new()
	return _surface_gpu.open()


func close() -> void:
	_closed = true
	# **A heights dispatch still in flight is collected before the device goes**, or its three RIDs never come
	# back and the device's teardown reports them as leaked. The graceful exit drains the queue first, but a
	# frame change that walked more bodies than `await_builds`' rounds can drain, or a direct close, lands here.
	if not _heights_handle.is_empty() and _surface_gpu != null:
		_surface_gpu.heights_collect(_heights_handle)
	if _surface_gpu != null:
		_surface_gpu.close()
		_surface_gpu = null
	_heights_handle = {}
	_heights_body = null


## **Whether the debug tint is on**, which the walk gate compares: a change of the setting rebuilds the arrays so
## the vertex colours carry it. The ground shader took no tint uniform after 2026-12-17's strip; the decks and the
## wireframe still read the vertex colours.
##
## **And the flat view**: `render.mode`'s `flat` draws the derived albedo on the bare sphere — `flat_mode` on the
## surface material — while `rendered` draws the field. Written only when the view changes.
func publish_surface_flags(bodies: Array[StoichonSceneBody], flat: bool) -> void:
	depth_tint = bool(StoichonSettings.get_value("render.depth_tint"))
	var wanted := 1.0 if flat else 0.0
	if _flat_published == wanted:
		return
	_flat_published = wanted
	for body in bodies:
		if body.mesh_material is ShaderMaterial:
			(body.mesh_material as ShaderMaterial).set_shader_parameter("flat_mode", wanted)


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
	# **Each vertex's facet footprint** — the band limit its height is evaluated at (`Surface Plan` B10), parallel
	# to the vertices. A vertex sampled finer than its own facets is a random draw that changes whenever the walk
	# rebuilds; the facet's edge is the only footprint that is the same ground at every distance. A body with no
	# ground plans nothing and pays nothing.
	if body.surface_plan != null:
		if lattice != null and not tinted and not lines:
			body.patch_arrays_footprints = StoichonPatches.footprints_of(chunks, lattice)
		else:
			body.patch_arrays_footprints = StoichonPatches.footprints_from_geometry(
				base[0], base[1], radius, lines
			)
		# **The heights kernel's input, packed here on the worker** — the selection's unit directions and facet
		# footprints as `vec4`s. Per-vertex arithmetic over the whole selection does not belong on a frame; the
		# frame thread's share is the displacement write-back alone.
		var base_vertices: PackedVector3Array = base[0]
		var directions := PackedVector3Array()
		directions.resize(base_vertices.size())
		var inverse := 1.0 / maxf(radius, 1.0)
		for index in base_vertices.size():
			directions[index] = (base_vertices[index] + origin) * inverse
		body.patch_arrays_directions = directions
		body.patch_arrays_heights = SurfaceGpu.pack_heights(directions, body.patch_arrays_footprints)
	else:
		body.patch_arrays_footprints = PackedFloat32Array()
		body.patch_arrays_directions = PackedVector3Array()
		body.patch_arrays_heights = PackedByteArray()
	if lines:
		# **The datum lattice, untouched** — and the surface's copy of it. **Deep**,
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
	# **The rest of what the publish must know about THESE arrays**, for the same reason as the origin above: the
	# request members are overwritten by the next request even when it is deferred, so a build landing after one was
	# drawn as a LINES mesh from solid arrays, given the wrong material, its triangle count divided by six instead of
	# three, and judged against a selection it was never built for.
	body.patch_arrays_chunks = chunks
	body.patch_arrays_wireframe = lines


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
		# **ONE publish in flight per body.** Everything a publish draws is captured when its build lands, so a
		# second build taken while one is in flight would overwrite that capture. The landed build simply waits
		# in `patch_task`; it is already complete, and this poll revisits it.
		if body.patch_publish_record.size() > 0:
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


## **Stage one of a publish**: capture everything this publish will draw, now, and take it off the body.
## Whatever follows — a build landing, another publish — writes these fields. One publish in flight per body is
## enforced by `poll_patch_builds`, so this record is the only copy that matters.
func _begin_publish(body: StoichonSceneBody, arrays: Array, lines: bool, published: Array) -> void:
	var record := {
		"arrays": arrays,
		"lines": lines,
		"chunks": published,
		"origin": body.patch_arrays_origin,
		"footprints": body.patch_arrays_footprints,
		"directions": body.patch_arrays_directions,
		"heights": body.patch_arrays_heights,
		"ocean": body.ocean_arrays,
		"ocean_origin": body.ocean_arrays_origin,
		"interior": body.interior_arrays,
		"interior_origin": body.interior_arrays_origin,
		"sphere": body.sphere_arrays,
		"decks": _capture_decks(body),
	}
	body.patch_arrays_footprints = PackedFloat32Array()
	body.patch_arrays_directions = PackedVector3Array()
	body.patch_arrays_heights = PackedByteArray()
	body.ocean_arrays = []
	body.interior_arrays = []
	body.sphere_arrays = []
	body.patch_publish_record = record
	# **The ground is displaced before it is published.** The heights go to the GPU — the same field, at each
	# vertex's own facet footprint — and the mesh is translated when the read-back lands, a frame later. A
	# body with no field (a star, a gas giant) publishes straight away; a failed dispatch does the same, so a
	# missing device draws the bare datum sphere rather than nothing.
	if body.surface_plan != null and _open_surface_gpu():
		body.surface_heights_waiting = true
		if _heights_handle.is_empty():
			body.surface_heights_waiting = false
			_start_heights(body)
		if not _heights_handle.is_empty() or body.surface_heights_waiting:
			return
	_finish_publish(body)


## **Dispatch one body's heights** — its vertices' unit directions and facet footprints to the GPU kernel, one
## handle in flight scene-wide (a local device submits one thing at a time).
func _start_heights(body: StoichonSceneBody) -> void:
	var record := body.patch_publish_record
	if record.is_empty() or body.surface_plan == null or _surface_gpu == null:
		return
	var arrays: Array = record["arrays"]
	var count := (arrays[0] as PackedVector3Array).size()
	var packed: PackedByteArray = record.get("heights", PackedByteArray())
	var handle := _surface_gpu.heights_begin(body.surface_plan, packed, count)
	if handle.is_empty():
		return
	_heights_handle = handle
	_heights_body = body


## **The main thread's half of the heights stage**, once a frame: collect what landed, translate that body's
## vertices, and start the next body that is waiting. Called before `poll_patch_builds` so a publish that can
## go out this frame does.
func poll_heights(bodies: Array[StoichonSceneBody]) -> void:
	if _closed:
		return
	if not _heights_handle.is_empty() and _surface_gpu != null:
		var floats := _surface_gpu.heights_collect(_heights_handle)
		_heights_handle = {}
		var done := _heights_body
		_heights_body = null
		if done != null and done.patch_publish_record.size() > 0:
			if not floats.is_empty():
				_displace(done, done.patch_publish_record, floats)
			_finish_publish(done)
	if not _heights_handle.is_empty() or _surface_gpu == null:
		return
	for body in bodies:
		if body.surface_heights_waiting and body.patch_publish_record.size() > 0:
			body.surface_heights_waiting = false
			_start_heights(body)
			if not _heights_handle.is_empty():
				return
			# **A dispatch that could not start publishes undisplaced** — the same fallback `_begin_publish`
			# takes. Without this the body's record would stay non-empty and `poll_patch_builds` would skip it
			# for the rest of the session: its ground would stop updating.
			_finish_publish(body)


## **Move the vertices by the field they were asked for** — radially by `(height − sea_level) · amplitude`, and
## carry the two attributes the fragment shader reads: `UV` = `(height, facet footprint)`, `UV2` = the surface
## slope. The datum copies (`sphere`, `ocean`, each deck) were captured before this and stay on the sphere.
func _displace(body: StoichonSceneBody, record: Dictionary, floats: PackedFloat32Array) -> void:
	var arrays: Array = record["arrays"]
	var vertices: PackedVector3Array = arrays[0]
	var count := vertices.size()
	if count == 0 or floats.size() < count * 4:
		return
	var origin: Vector3 = record["origin"]
	var radius := maxf(body.radius, 1.0)
	var inverse := 1.0 / radius
	var amplitude := body.surface_plan.amplitude
	var sea := body.surface_sea_level
	var footprints: PackedFloat32Array = record.get("footprints", PackedFloat32Array())
	var directions: PackedVector3Array = record.get("directions", PackedVector3Array())
	var known := directions.size() == count
	var uv := PackedVector2Array()
	uv.resize(count)
	var uv2 := PackedVector2Array()
	uv2.resize(count)
	for index in count:
		var height := floats[index * 4]
		var direction := directions[index] if known else (vertices[index] + origin) * inverse
		vertices[index] = vertices[index] + direction * ((height - sea) * amplitude)
		var edge := 1.0e-4
		if index < footprints.size():
			edge = footprints[index]
		uv[index] = Vector2(height, edge)
		uv2[index] = Vector2(floats[index * 4 + 1], floats[index * 4 + 2])
	arrays[0] = vertices
	arrays.append(uv)
	arrays.append(uv2)

func _capture_decks(body: StoichonSceneBody) -> Array:
	var list: Array = []
	for deck in body.decks:
		list.append({
			"deck": deck, "arrays": deck.arrays, "origin": deck.origin, "lines": deck.arrays_lines,
		})
		deck.arrays = []
	return list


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
			if body.surface_heights_waiting or body.patch_publish_record.size() > 0:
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
		poll_heights(bodies)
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
