class_name StoichonComputeDevice
extends RefCounted
## **One local `RenderingDevice`, and everything both GPU bakes need from it** — the device, the RID count,
## a compiled compute kernel, and the submit/sync/read-back.
##
## ## Why this exists
##
## `StoichonCloudGpu` and `StoichonSurfaceGpu` each carried the whole lifecycle: the create-and-null-check,
## the compile sequence, the free-the-device-on-every-failure-path rule, the counter, the close-and-report.
## Four of those blocks were identical **line for line**, and the compile sequence appeared five times (the
## field, the flow, the surface bake, the surface heights, and `exposure_pass` — which uses the *frame's*
## device, not a local one, and stays where it is).
##
## The duplication had already cost what duplication costs. The cloud bake fixed its counter with
## `_take()`/`_release()`; the surface bake still counted by hand, and `_open_heights()` raised its count
## only after both validity checks passed — so a shader whose `compute_pipeline_create` failed was uncounted,
## freed at `close()`, and *decremented*, and the "zero live" instrument printed a leak of **-1**. An
## instrument that cries wolf is worse than none, because the next real leak reads as noise.
##
## What is shared here is the **mechanism**, not the kernels: the GLSL, the parameters, the texture formats,
## the timing split and `StoichonSurfaceGpu`'s one-frame dispatch queue stay in the classes that understand
## them. What is not shared is that knowledge.
##
## ## The three engine traps this file is the home of
##
## - **A local device belongs to the thread that created it.** Every guarded call checks `render_thread_id`
##   against the caller (`rendering_device.cpp`, 4.7.2), and that id is set to the creating thread inside
##   `initialize()`. So a pool thread that touches a device opened on the main thread reports an error and does
##   nothing — which is where the *"can only be called from the render thread"* message comes from, and why the
##   fix is *where you opened it* rather than which thread you think you are. This project opens its device
##   where the bake runs, on the main thread.
## - **A local device left alive to be destroyed at process teardown SEGFAULTS on exit** (measured
##   2026-10-17: exit 139 with no output, from a probe that had done its work and printed the result), and a
##   shader that will not compile is exactly when that happens. `RenderingDevice` is an `Object`, so
##   `free()` works — and the same process then exits 0.
## - **`create_local_rendering_device()` returns `null` under `--headless`**, which is why a headless run
##   takes the CPU path by construction rather than by a flag.

## What a leak report names, so a teardown says *which* device leaked.
var _owner := "StoichonComputeDevice"
var _device: RenderingDevice
## The kernels compiled here, as `[shader, pipeline]` pairs. [method close] frees both halves: a uniform set
## binds against the SHADER, and a dispatch runs the PIPELINE, so neither may go without the other.
var _kernels: Array = []
## **How many RIDs this device has created and not freed.** A bake creates its own and gives them back;
## a kernel lives until [method close]. A number that is not zero at teardown is a leak, and this is an
## instrument rather than a guard.
##
## **Counted only once the RID exists**, which is the whole of its accuracy: a create that failed used to
## leave a phantom on the counter and `close()` reported a leak that had not happened.
var _rids_live := 0
var _error := ""
var _tried := false


func _init(owner: String = "StoichonComputeDevice") -> void:
	_owner = owner


## Create the local device. Safe to call repeatedly; **a failure is remembered**, so a scene with no GPU does
## not retry the create every frame.
func open() -> bool:
	if _device != null:
		return true
	if _tried:
		return false
	_tried = true
	_device = RenderingServer.create_local_rendering_device()
	if _device == null:
		_error = "no local RenderingDevice (headless, or not a Vulkan/Forward+ run)"
		return false
	return true


## Free every RID this device owns, report anything still counted, and free the device itself.
func close() -> void:
	_teardown(true)
	_tried = false


## Why [method open] or [method compile] did not work, or an empty string. Reported rather than thrown: a
## bake that cannot run on the GPU is a bake that runs on the CPU.
func error() -> String:
	return _error


func set_error(message: String) -> void:
	_error = message


## How many RIDs the device holds right now. **Zero between bakes**, and the GPU suite asserts it: the
## instrument is only worth having if something fails when it moves.
func live_rids() -> int:
	return _rids_live


## **Take ownership of a RID the device just created, and count it only if it is real.** The count is the
## instrument that says a bake leaks, so it must not be able to describe something that is not there.
func take(rid: RID) -> bool:
	if not rid.is_valid():
		return false
	_rids_live += 1
	return true


## Give one back: free it and uncount it, or do nothing. Both halves in one place, so the count cannot move
## without the device moving with it.
func release(rid: RID) -> void:
	if not rid.is_valid() or _device == null:
		return
	_device.free_rid(rid)
	_rids_live -= 1


## **Compile a compute shader from a source string and keep both halves** — the shader a uniform set binds
## against, and the pipeline a dispatch runs. Returns the pipeline, or an invalid RID with [method error]
## saying why.
##
## The source is text, not a `Shader`: it carries no `#[compute]` marker (that is Godot's *file* convention,
## and a string handed to `shader_compile_spirv_from_source()` gets no such treatment — glslang fails with
## *"2: '#': invalid directive"*), no `#version` and no layout. The caller assembles those.
##
## **A failure takes this device's life with it**, exactly as a failure in [method open] does: the device is
## freed, and every RID it had counted is freed first so the count cannot survive a teardown it did not see.
## The latch stays set, so the next [method open] answers `false` rather than retrying a compile that cannot
## start working.
func compile(source: String, label: String = "the compute shader") -> RID:
	if _device == null:
		_error = "no device to compile on"
		return RID()
	var shader_source := RDShaderSource.new()
	shader_source.language = RenderingDevice.SHADER_LANGUAGE_GLSL
	shader_source.source_compute = source
	var spirv := _device.shader_compile_spirv_from_source(shader_source)
	# `get_stage_compile_error()` returns the message STRING, not an `Error` — an empty one means it compiled.
	# Headless Godot would not have compiled it at all, which is why the check is here.
	var message := spirv.get_stage_compile_error(RenderingDevice.SHADER_STAGE_COMPUTE)
	if not message.is_empty():
		_error = "%s did not compile: %s" % [label, message]
		_teardown(false)
		return RID()
	var shader := _device.shader_create_from_spirv(spirv)
	if not take(shader):
		_error = "shader_create_from_spirv() gave an invalid RID"
		_teardown(false)
		return RID()
	var pipeline := _device.compute_pipeline_create(shader)
	if not take(pipeline):
		_error = "compute_pipeline_create() gave an invalid RID"
		_teardown(false)
		return RID()
	_kernels.append([shader, pipeline])
	return pipeline


## A storage texture for a kernel to write, counted. The format carries the size; the caller says the rest.
func texture(format: RDTextureFormat) -> RID:
	return _created(_device.texture_create(format, RDTextureView.new()),
		"texture_create() gave an invalid RID")


## A storage buffer, counted. `bytes` may be empty with `size` given instead, for an output the kernel writes
## before anything reads it.
func storage_buffer(bytes: PackedByteArray, size: int = 0) -> RID:
	var length := size if size > 0 else bytes.size()
	return _created(_device.storage_buffer_create(length, bytes),
		"storage_buffer_create() gave an invalid RID")


## A uniform set for a kernel [method compile] made, counted. It binds against the **shader**, which is why
## the kernel is looked up rather than passed: a caller holding only the pipeline cannot bind the wrong one.
func uniform_set(uniforms: Array, pipeline: RID) -> RID:
	for kernel in _kernels:
		if kernel[1] == pipeline:
			return _created(_device.uniform_set_create(uniforms, kernel[0], 0),
				"uniform_set_create() gave an invalid RID")
	_error = "uniform_set_create() was given a pipeline this device did not compile"
	return RID()


## **Record a compute dispatch and submit it.** Every `compute_list_*` call takes the list handle FIRST, and
## it is an `int`.
##
## The submit is here and the wait is [method wait], because the two are separated by a caller that cannot
## afford one: `StoichonSurfaceGpu` dispatches one frame and collects the next, because `sync()` in the middle
## of a frame measured 4-5 ms of every publish. **A local device runs one submit at a time** — a second
## `submit()` before a `sync()` logs *"device already submitted, call sync to wait until done"* and the second
## dispatch never happens — so a caller that stages its work must refuse a second dispatch itself.
func dispatch(pipeline: RID, set: RID, params: PackedByteArray, x: int, y: int, z: int) -> void:
	var list := _device.compute_list_begin()
	_device.compute_list_bind_compute_pipeline(list, pipeline)
	_device.compute_list_bind_uniform_set(list, set, 0)
	_device.compute_list_set_push_constant(list, params, params.size())
	_device.compute_list_dispatch(list, x, y, z)
	_device.compute_list_end()
	_device.submit()


## Wait for what [method dispatch] submitted. A local device processes nothing until it is told to, and reads
## back only after a synchronisation.
func wait() -> void:
	_device.sync()


func read_texture(texture: RID) -> PackedByteArray:
	return _device.texture_get_data(texture, 0)


func read_buffer(buffer: RID) -> PackedByteArray:
	return _device.buffer_get_data(buffer)


## Count it if the driver made it; otherwise record why and hand back nothing.
func _created(rid: RID, message: String) -> RID:
	if take(rid):
		return rid
	_error = message
	return RID()


## **Free what this device owns and drop it** — the one place the device goes away.
##
## `report` is the difference between the two callers: [method close] prints a leak, because a bake that did
## not give its RIDs back is a fact about the caller; a failed [method compile] does not, because the RIDs it
## freed are the whole of what it had.
func _teardown(report: bool) -> void:
	if _device == null:
		return
	for kernel in _kernels:
		release(kernel[1])
		release(kernel[0])
	_kernels.clear()
	if report and _rids_live != 0:
		printerr(
			"ERROR: %s: %d RID(s) created and never freed — every bake's texture, buffer and uniform set "
			% [_owner, _rids_live]
			+ "must come back, or the device's allocator fills"
		)
	_device.free()
	_device = null
