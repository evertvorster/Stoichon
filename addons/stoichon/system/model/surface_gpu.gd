class_name StoichonSurfaceGpu
extends RefCounted
## **The surface height field, baked on the GPU** — one `R16F` map per body, from the plan
## [method StoichonSurfaceField.plan] derives.
##
## ## The shape is `StoichonCloudGpu`'s, and the arrangement is not
##
## The cloud bake has a CPU twin that stays, because it is also the only route a headless run has. **This
## one does not**: the GLSL in `surface_field.gdshaderinc` is the single implementation, and the CPU
## transcription beside it exists only to design the shader against and is retired with it (Evert,
## 2026-10-19). So there is no fallback here and no second code path — a run without a rendering device has
## no surface maps, which the suite knows.
##
## ## Why the format is `R16F` and not `R8`
##
## The height is **differentiated** to make normals, and 256 levels over a ±10 km range terraces every gentle
## slope into visible steps. **And it is one 16-bit channel, not two packed into an `RGBA8`** — filtering and
## mipping a value split across two channels is invalid: mip 1 and beyond average the halves separately and
## produce nonsense. `R16F` is what the hardware filters and mips correctly.
##
## ## The device is `StoichonComputeDevice`'s
##
## The lifetime, the RID count, the compile and the submit/sync/read-back belong to one class, shared with
## `StoichonCloudGpu` — see `StoichonComputeDevice` for why a *local* device rather than the frame's (whose RID
## allocator is not thread safe), and for the thread rule: **a local device belongs to the thread that created
## it**, and this one is created where the bake runs, on the main thread. What is left here is this bake: its
## two kernels, the direction lattice, and the one-frame queue the scene spends instead of `sync()`ing
## mid-frame.

## **The source is assembled by the field**, not here: `StoichonSurfaceField.source()` is `#version`, the
## noise, the field and the kernel, so this bake and the render-thread one compile the same program.

## The device, its RID count and the kernels' lifetime — one class, shared with `StoichonCloudGpu`. A
## preload as well as a `class_name`, because the global class cache needs an `--import` after a new
## declaration and the suite does not run one.
const Compute := preload("res://addons/stoichon/system/model/compute_device.gd")

## **Why a dispatch was refused, told apart.** One negative number for "the device is already working on the
## last one" and "the device or its kernel is broken" left two callers reading the same `-1` and acting
## differently: the scene treats it as "ask next frame", a bake treats it as a failure. [method error] is
## empty for `BUSY`, because nothing went wrong.
const BUSY := -1
const FAILED := -2


var _compute := Compute.new("StoichonSurfaceGpu")
## Dispatches waiting to be collected: request id -> its RIDs and sizes. **A request in here holds three
## live RIDs**, so it must be collected (or the device closed) before teardown.
var _pending: Dictionary = {}
var _next_request := 0
## The bake's pipeline, and the heights pipeline below it — separate because a compute source is one program,
## and this one reads a buffer rather than an image. Both live until [method close].
var _bake_pipeline: RID
var _heights_pipeline: RID
## Where the last bake's time went, in microseconds: `create`, `dispatch`, `readback`. Split before anything
## is optimised — the cloud port's read-back was 10% of its bake and looked like the problem.
var last_microseconds: Dictionary = {}


## Compile the bake's kernel and keep the device. Safe to call repeatedly; a failure is remembered, so a
## scene with no GPU does not retry the compile every frame.
##
## **A successful open clears the error**, so a stale message cannot outlive the fault it described.
func open() -> bool:
	if not _compute.open():
		return false
	if not _bake_pipeline.is_valid():
		_bake_pipeline = _compute.compile(_source(), "the compute shader")
	if _bake_pipeline.is_valid():
		_compute.set_error("")
	return _bake_pipeline.is_valid()


## Release the device and everything on it.
##
## **A dispatch never collected is a SUBMITTED frame** — one `submit()` with no `sync()` after it. Freeing its
## RIDs, and then `free()`ing the device, with that frame still in flight is a segfault at the moment the
## process goes away, and it is the same class this project has already paid for twice. Sync first: one submit,
## one sync, which is exactly what a local device allows.
func close() -> void:
	if not _pending.is_empty():
		_compute.wait()
	# And now the RIDs are safe to give back. The "zero live" check at teardown is what would notice a leak.
	for request in _pending:
		var entry: Dictionary = _pending[request]
		_compute.release(entry["set"])
		_compute.release(entry["in"])
		_compute.release(entry["out"])
	_pending.clear()
	_compute.close()
	# **The handles go with the device**, so a later `open()` compiles rather than dispatching a pipeline from
	# a device that has been freed.
	_bake_pipeline = RID()
	_heights_pipeline = RID()


## Why [method open] did not work, or an empty string.
func error() -> String:
	return _compute.error()


## **The field's height at each of a list of DIRECTIONS**, on the device that already bakes it.
##
## **This is what a vertex is translated by, and it is why there is no raster.** A map answers "the height near
## (u, v)" on a lattice a mesh has no use for: at 1 km altitude a facet is ~35 m across, so a global map fine enough
## to carry the mesh is 10^12 texels. The lattice already holds the directions it needs, so they are asked exactly —
## `surface_height` from the same GLSL the draw shader and the bake run, at `footprint = 0`, which `surface_height`
## reads as *no limit*: a point's height is a pure function of its direction and never changes when the LOD does.
##
## **The calls are render-thread-only** — a local `RenderingDevice` from a `WorkerThreadPool` task does nothing and
## reports an error per call — so this is called from the main thread, between a build landing and its publish.
##
## Returns an empty array when there is no device (headless) or the kernel would not compile; [method error] then says
## why. The value is the FIELD's, in field units about ±1, not metres and not sea-levelled — the caller scales it.
##
## **This packs the directions first, and that packing is a per-vertex GDScript loop** — 3.3 ms of a
## measured 3.7 at 52 000 directions, against 0.43 ms of actual device work. The scene does not call
## this: it packs on the worker that built the mesh and calls [method heights_packed].
func heights(plan_data: StoichonSurfaceField.Plan, directions: PackedVector3Array) -> PackedFloat32Array:
	return heights_packed(plan_data, pack_directions(directions), directions.size())


## **The float32 bytes the kernel reads, padded to the workgroup size.**
##
## A `vec4` per direction: std430 gives a `vec3` a 16-byte stride anyway, and saying it explicitly keeps
## the buffer the shape the kernel declares. **The padding is part of the contract** — the last workgroup
## has threads with nothing to say, and their input has to be readable.
##
## **This cannot be a `PackedVector3Array.to_byte_array()`.** That array is 24 bytes per element in this
## build (`real_t` is double) and the kernel reads 32-bit floats, so the downcast is a loop someone has to
## pay for; `StoichonScenePatches._prepare_heights` pays it on a worker.
static func pack_directions(
	directions: PackedVector3Array, footprints := PackedFloat32Array()
) -> PackedByteArray:
	if directions.is_empty():
		return PackedByteArray()
	var count := directions.size()
	var padded := ceili(count / 64.0) * 64
	var input := PackedFloat32Array()
	input.resize(padded * 4)
	for index in count:
		var unit := directions[index]
		input[index * 4] = unit.x
		input[index * 4 + 1] = unit.y
		input[index * 4 + 2] = unit.z
		# **The fourth slot is the vertex's own footprint**, in radians on the unit sphere — the shortest edge at
		# that vertex. The heights kernel band-limits the field to what the mesh can draw, so the geometry never
		# samples a detail finer than its own facets (which put the sampled height on a knife edge and made the
		# surface jump as the walk rebuilt the mesh — 2026-12-16). **Zero means no limit**, which is what the
		# comparison against the bake in `tests/test_surface_gpu.gd` wants.
		input[index * 4 + 3] = footprints[index] if index < footprints.size() else 0.0
	return input.to_byte_array()


## **The heights for input already packed by [method pack_directions]** — no per-vertex loop here at all.
##
## Dispatch and collect in one call, which is what a test and the headless fallback want. The scene
## does **not** use this: it dispatches one frame and collects the next, because `sync()` waits for the
## GPU and waiting in the middle of a frame measured 4-5 ms of every publish. See [method dispatch_heights].
func heights_packed(
	plan_data: StoichonSurfaceField.Plan, input_bytes: PackedByteArray, count: int
) -> PackedFloat32Array:
	var request := dispatch_heights(plan_data, input_bytes, count)
	if request < 0:
		return PackedFloat32Array()
	return collect_heights(request)


## **Dispatch the heights and return a request id** — no `sync()`, no readback. The work is queued on the
## device and [method collect_heights] picks it up, which a caller that is a frame behind anyway can do on
## its next tick for free.
##
## **`BUSY` or `FAILED`, never one number for both.** `BUSY` means there is nothing to dispatch — no
## directions, or a device already working on the previous one — and the caller asks again next frame.
## `FAILED` means the device or its kernel could not be used, and [method error] says why.
func dispatch_heights(
	plan_data: StoichonSurfaceField.Plan, input_bytes: PackedByteArray, count: int
) -> int:
	if count <= 0 or input_bytes.is_empty():
		return BUSY
	if not _open_heights():
		return FAILED
	# **One at a time**: see [method busy]. A second dispatch here would be a `submit()` the device refuses.
	if busy():
		return BUSY
	# **Padded to the workgroup**, so the kernel needs no bound and no number in the plan's block. The tail is
	# discarded on read-back.
	var padded := ceili(count / 64.0) * 64

	var marker := Time.get_ticks_usec()
	var in_buffer := _compute.storage_buffer(input_bytes)
	var out_buffer := _compute.storage_buffer(PackedByteArray(), padded * 4)
	if not in_buffer.is_valid() or not out_buffer.is_valid():
		_compute.release(in_buffer)
		_compute.release(out_buffer)
		return FAILED
	last_microseconds["create"] = Time.get_ticks_usec() - marker

	var sets := []
	for binding in 2:
		var uniform := RDUniform.new()
		uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
		uniform.binding = binding
		uniform.add_id(in_buffer if binding == 0 else out_buffer)
		sets.append(uniform)
	var uniform_set := _compute.uniform_set(sets, _heights_pipeline)
	if not uniform_set.is_valid():
		_compute.release(in_buffer)
		_compute.release(out_buffer)
		return FAILED

	# **The plan's block, at the size it declares** — 112 bytes, and the driver rejects anything else. `size` and the
	# two `vec2`s are the bake's; a heights dispatch passes zeros and never reads them.
	var params := StoichonSurfaceField.push_constants(plan_data, 0, 0)
	marker = Time.get_ticks_usec()
	_compute.dispatch(_heights_pipeline, uniform_set, params, padded / 64, 1, 1)
	last_microseconds["dispatch"] = Time.get_ticks_usec() - marker

	_next_request += 1
	_pending[_next_request] = {
		"in": in_buffer, "out": out_buffer, "set": uniform_set,
		"padded": padded, "count": count,
	}
	return _next_request


## How many dispatches are waiting to be collected — for the tests, and for the scene's join.
func pending_requests() -> int:
	return _pending.size()


## **A local `RenderingDevice` is a ONE-FRAME device: one `submit()`, one `sync()`, no overlap.** Calling
## `submit()` twice without a `sync()` in between logs *"device already submitted, call sync to wait until
## done"* and the second dispatch never happens; a `sync()` with nothing submitted logs its own error. So a
## caller must not have two dispatches in flight, and this is how it asks.
func busy() -> bool:
	return not _pending.is_empty()


## **Wait for the device and read a dispatch back.** This is where the CPU-GPU sync happens, so a caller
## gives it a frame to have finished: after a frame of drawing, the `sync()` usually returns at once.
func collect_heights(request: int) -> PackedFloat32Array:
	var pending: Variant = _pending.get(request)
	if pending == null:
		return PackedFloat32Array()
	_pending.erase(request)
	var entry: Dictionary = pending
	var padded: int = entry["padded"]
	var count: int = entry["count"]
	var out_buffer: RID = entry["out"]

	var marker := Time.get_ticks_usec()
	_compute.wait()
	var data := _compute.read_buffer(out_buffer)
	last_microseconds["readback"] = Time.get_ticks_usec() - marker

	_compute.release(entry["set"])
	_compute.release(entry["in"])
	_compute.release(entry["out"])

	if data.size() != padded * 4:
		_compute.set_error("read back %d bytes for %d heights" % [data.size(), padded])
		return PackedFloat32Array()
	var heights := data.to_float32_array()
	heights.resize(count)
	return heights


## **A body's whole-surface height map, from the GPU**: `FORMAT_RH`, equirectangular, north at the top row,
## values about ±1 (the field's own, **not** metres and **not** sea-levelled — sea level is a percentile of
## the distribution, measured from this).
##
## Returns `null` with [method error] set when there is no device to run on.
func bake(
	plan_data: StoichonSurfaceField.Plan, width: int, height: int,
	uv_origin: Vector2 = Vector2.ZERO, uv_size: Vector2 = Vector2.ONE
) -> Image:
	if not open():
		return null
	# **A bake is one submit too**, so it takes its turn rather than asking the device for a second one: with a
	# dispatch in flight the driver refuses the submit and the bake reads back whatever the previous frame left.
	if busy():
		_compute.set_error("a heights dispatch is still in flight; a local device runs one submit at a time")
		return null
	var w := maxi(width, 1)
	var h := maxi(height, 1)

	var format := RDTextureFormat.new()
	format.format = RenderingDevice.DATA_FORMAT_R16_SFLOAT
	format.width = w
	format.height = h
	format.depth = 1
	format.array_layers = 1
	format.mipmaps = 1
	format.texture_type = RenderingDevice.TEXTURE_TYPE_2D
	format.usage_bits = (
		RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
	)
	var marker := Time.get_ticks_usec()
	var texture := _compute.texture(format)
	last_microseconds["create"] = Time.get_ticks_usec() - marker
	if not texture.is_valid():
		return null

	var image_uniform := RDUniform.new()
	image_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
	image_uniform.binding = 0
	image_uniform.add_id(texture)
	var uniform_set := _compute.uniform_set([image_uniform], _bake_pipeline)
	if not uniform_set.is_valid():
		_compute.release(texture)
		return null

	var params := StoichonSurfaceField.push_constants(plan_data, w, h, uv_origin, uv_size)
	marker = Time.get_ticks_usec()
	_compute.dispatch(_bake_pipeline, uniform_set, params, ceili(w / 8.0), ceili(h / 8.0), 1)
	_compute.wait()
	last_microseconds["dispatch"] = Time.get_ticks_usec() - marker
	marker = Time.get_ticks_usec()
	var data := _compute.read_texture(texture)
	last_microseconds["readback"] = Time.get_ticks_usec() - marker

	_compute.release(uniform_set)
	_compute.release(texture)

	if data.size() != w * h * 2:
		_compute.set_error("read back %d bytes for a %dx%d half-float map" % [data.size(), w, h])
		return null
	var image := Image.create_from_data(w, h, false, Image.FORMAT_RH, data)
	image.set_meta("stoichon_bake", "gpu")
	return image


## The noise, then the field, then the kernel, under one `#version` — assembled by
## `StoichonSurfaceField.source()`, because a source string gets no preprocessor help. This is the one
## call, not a copy of the assembly.
func _source() -> String:
	return StoichonSurfaceField.source()


## **The heights kernel's own shader and pipeline**, compiled on first use from the same assembler with the other
## kernel — and kept for the session, because a geometry rebuild asks for heights on every walk.
##
## **Its own `RenderingDevice` is NOT created**: this reuses the one [method open] made, so a scene holds one device
## and one teardown, which is the shape the RID counter and `close()` already assume.
func _open_heights() -> bool:
	if _heights_pipeline.is_valid():
		return true
	if not open():
		return false
	_heights_pipeline = _compute.compile(StoichonSurfaceField.source_for_heights(), "the heights kernel")
	return _heights_pipeline.is_valid()


## How many RIDs the device holds right now. **Zero between bakes**, and the GPU suite asserts it: an
## instrument is only worth having if something fails when it moves.
func live_rids() -> int:
	return _compute.live_rids()
