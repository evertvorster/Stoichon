class_name StoichonRingView
extends Node3D
## **A ring, drawn.** One `MultiMesh` of point quads, written once; ONE draw node holding all of it; and a
## handful of uniforms a frame.
##
## **Nothing here is per-frame geometry.** The particles never move, so their transforms, radii and their place
## in the planet's shadow are baked at build. What changes is the eye — and the shader turns that into the
## quad's size, the particle's share of the band's optical depth and the sheet's brightness.
##
## ## One draw, since 2026-11-18
##
## **Two draws were cut, and the cut was the bug.** The split existed so that the half of the band *behind* the
## planet could be drawn before the planet's air (which is transparent with the depth test off) and the half in
## front of it after. But the planet's own body hides the far half by depth — Evert: *"the far rings are covered
## by this body"* — so the split was buying only the haze over the far half's outer part, at the limb, and paying
## for it with every ordering fault this feature ever had: nine flight reports, a tie in the engine's sort, two
## failed reorderings, and finally a classification that hid the whole front half at some camera positions.
##
## A probe settled it: with the cut disabled (`split_side = 0`, so both nodes drew every particle) the front ring
## appeared over the planet correctly. Evert: *"now the rings actually stay put. So why do we have two overlapping
## rings again? If we draw both all the time, then we need only 1, right?"* Right. So there is one draw, drawn
## after everything a planet wears, and the 300,000 quads are halved with it.
##
## **What is given up, deliberately:** the far half's arc beyond the planet's limb is no longer veiled by the
## air's haze; it is drawn over it. That is a thin detail at the limb, and it is the price of not having a cut.
##
## ## The layer contract
##
## **The band is drawn after everything a planet wears**, and a tie is not an order: Godot sorts by
## `render_priority` and then by distance, and every one of these layers is a child of the planet's node, so their
## distances are equal to the metre. The previous attempt left the air and a cloud deck both at 0 and took a flight
## to find out.
##
## The body's own stack, from `StoichonBodyRenderer`: the interior at **−16**, the sea at **−8**, the air at **0**,
## and the decks **1 … 1−n**. `RING_PRIORITY` is clear of all of them.
##
## **It is a default, not the rule.** `StoichonSystemScene._assign_transparent_bands` rebases a body's whole
## transparent stack — air, decks **and its rings** — into a per-body band when anything of that body's is drawn
## transparent, so that two bodies' layers cannot tie; a ring is then at its band's slot, not at this number, which
## is what `set_priority()` exists for. `tests/test_rings.gd` pins both branches: the default here for a band with
## nothing banded around it, and a slot below the nearer body's deck for one that is.
const RING_PRIORITY := 100


const SHADER := preload("res://addons/stoichon/render/shaders/ring_splats.gdshader")
## The dust: one sheet per band, under the rocks.
const SHEET_SHADER := preload("res://addons/stoichon/render/shaders/ring_sheet.gdshader")
## How many azimuth segments the sheet's mesh has. The radial structure is per pixel — the mesh only has to
## bound the annulus — so this is a roundness budget and nothing else.
const SHEET_SEGMENTS := 512

var _population: StoichonPopulation
var _cloud: StoichonParticleCloud
var _multimesh: MultiMesh
var _materials: Array[ShaderMaterial] = []
## The sheet's materials, kept apart from the rocks' so `set_priority()` can place the two layers one apart.
var _sheet_materials: Array[ShaderMaterial] = []
var _nodes: Array[MultiMeshInstance3D] = []
## Which particles a body stands for, so their splats are not drawn. Keyed by particle index; the difference
## is written to the instance's custom data only when it changes.
var _hidden := {}
## What the shader is being told, so a test can read it back rather than guess from a picture.
var _uniforms := {}
## The star's direction as the shader receives it: a unit vector in view space.
var _view_star := Vector3(0.0, 0.0, -1.0)
## Each particle's baked shadow, so hiding one can rewrite its custom data without losing the shadow it was
## given. Only the spots that have bodies are ever touched, so this is a handful of entries.
var _transmissions := {}
## What fraction of the particles ended up in the planet's shadow — reported, so a test can assert it.
var shaded_fraction := 0.0


## **Where this ring sits in the frame's transparent order**, given the band its body was assigned.
##
## Evert, 2026-12-06: *"we draw per body… but how does the rings figure into that?"* — a ring is one object with two
## layers, so it takes one slot and its sheet keeps its place under its rocks (`base - 1`, as at build).
##
## **The slot inside the band flips with the eye**, and that is the rule Evert gave for the rings: if a shell is
## between the observer and the ring, the shell draws last, and if the ring is between the observer and the shell, the
## ring draws last. The caller computes which, because it is the one that knows where the eye is.
func set_priority(base: int) -> void:
	for material in _materials:
		material.render_priority = base
	for material in _sheet_materials:
		material.render_priority = base - 1


## Build the draw for one population, parented to the node of the body it orbits.
##
## **`local_axis` is the ring plane's normal in the PARENT's frame**, and it defaults to the population's own
## `ring_axis` — which is right only when the parent is not itself tilted. The scene tilts a ringed planet so its
## own pole is the ring's axis (see `StoichonSystemScene._build_rings`), because a planet's mesh is drawn with
## model-space +Y as its pole and an untilted node would put the rings across the poles; once that is done the
## plane is `Vector3.UP` in the parent's frame and nothing else has to know.
static func of(
	population: StoichonPopulation, cloud: StoichonParticleCloud, local_axis := Vector3.ZERO
) -> StoichonRingView:
	var view := StoichonRingView.new()
	view.name = "Ring_%s" % (population.id if population != null else "?")
	view._population = population
	view._cloud = cloud
	# **The ring plane is the population's axis**, so a band can lie in its planet's equatorial plane rather
	# than the world's. The particles are generated in this node's own x-y plane, so the basis orients every
	# one of them and nothing else has to know about the tilt.
	if population != null:
		var axis := local_axis if local_axis.length_squared() > 0.0 else population.ring_axis
		view.basis = basis_for(axis)
	if cloud == null or cloud.size() == 0:
		return view
	view._build_multimesh()
	view._build_draws()
	# **A band with an optical depth is a sheet**, and a belt (tau = 0) is not: the same node type serves both, and
	# the number is what tells them apart.
	if population != null and population.optical_depth > 0.0:
		view._build_sheet()
	return view


func _build_multimesh() -> void:
	var multimesh := MultiMesh.new()
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	multimesh.use_custom_data = true
	multimesh.mesh = StoichonBodyRenderer.point_quad()
	multimesh.instance_count = _cloud.size()
	for index in _cloud.size():
		# **The particle's radius rides in the instance's own basis scale**, not in the custom data: custom data
		# is packed as bytes, so a 4 mm radius quantised to zero while a transform holds floats. The shader
		# reads `length(MODELVIEW_MATRIX[0])` and builds its own quad; nothing else uses this.
		multimesh.set_instance_transform(
			index,
			Transform3D(Basis.IDENTITY.scaled(Vector3.ONE * _cloud.radii[index]), _cloud.positions[index])
		)
		# `.r` is the baked shadow (full light until it is baked), `.g` is "draw this one".
		multimesh.set_instance_custom_data(index, Color(1.0, 1.0, 0.0, 0.0))
	_multimesh = multimesh


func _build_draws() -> void:
	var node := MultiMeshInstance3D.new()
	node.name = "Splats"
	node.multimesh = _multimesh
	# **A ring is a medium, not an obstacle**: it must not cast a shadow of its own, and the planet's shadow on
	# it is baked rather than rendered.
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var material := ShaderMaterial.new()
	material.shader = SHADER
	material.render_priority = RING_PRIORITY
	node.material_override = material
	add_child(node)
	_materials.append(material)
	_nodes.append(node)


## The dust sheet: an annulus in this node's own plane, shaded by a density function in ring coordinates.
##
## **Drawn under the rocks** (`RING_PRIORITY - 1`), because the two layers are one object: the sheet carries the
## band's reflectance and its opacity, and a rock drawn over it adds the one part of the light the sheet cannot —
## its own surface brightness. Only their sum is the band's calibrated albedo.
func _build_sheet() -> void:
	var inner := _population.semi_major_axis.x
	var outer := _population.semi_major_axis.y
	if outer <= inner:
		return
	var mesh := ArrayMesh.new()
	var vertices := PackedVector3Array()
	var indices := PackedInt32Array()
	for segment in SHEET_SEGMENTS + 1:
		var angle := TAU * float(segment) / float(SHEET_SEGMENTS)
		var x := cos(angle)
		var y := sin(angle)
		vertices.append(Vector3(x * inner, y * inner, 0.0))
		vertices.append(Vector3(x * outer, y * outer, 0.0))
	for segment in SHEET_SEGMENTS:
		var a := segment * 2
		indices.append_array([a, a + 1, a + 2, a + 1, a + 3, a + 2])
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_INDEX] = indices
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)

	var material := ShaderMaterial.new()
	material.shader = SHEET_SHADER
	material.render_priority = RING_PRIORITY - 1
	_sheet_materials.append(material)
	material.set_shader_parameter("u_tau", _population.optical_depth)
	material.set_shader_parameter("u_inner", inner)
	material.set_shader_parameter("u_outer", outer)
	# **No `u_planet_radius` here.** It is published per frame in `_update`, because the scene sets `planet_radius`
	# in the same call that updates the rings — a build-time publish can only ever write the zero the field starts at,
	# which is the reading `_update`'s own comment names as the bug that hid the planet's shadow.
	# **The near range does belong here**: it is the model's constant, not a per-frame number, and this material is the
	# only thing that publishes it — the shader carries no default, so an unset parameter would be zero.
	material.set_shader_parameter("u_near_range", StoichonRingModel.DUST_NEAR_RANGE)
	var node := MeshInstance3D.new()
	node.name = "Sheet"
	node.mesh = mesh
	node.material_override = material
	# A ring is a medium, not an obstacle — no shadow of its own.
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(node)
	_sheet = material


## The radius of the planet the band orbits, for the shadow it casts across the sheet. Set by the scene at build.
var planet_radius := 0.0
var _sheet: ShaderMaterial = null


## **The spots that have earned a BODY** — an id, a world position, a diameter and a label, in the shape
## [StoichonFragmentBodies] takes.
##
## **Only what resolves.** Evert, 2026-11-18: *"only create a body when it becomes resolveable."* A body is a node,
## a material, a point of light and an orbital frame; a spot earns all of that when its own disc passes
## `RESOLVE_PIXELS` (`R22` — the size decides the range), and not before. A spot that is only worth naming was once a
## **marker**, a position and a string handed to the overlay; that pool went with `R23` and nothing here returns one.
##
## **The nearest spot is always included**, because the ship is closing on it and `advance_irregular` is what
## decides when it resolves; every other one has to have earned it.
##
## Evert, 2026-11-15: *"You already know the position of each spot on the ring, right? Can't we just range to
## the closest one? Then, when the camera gets close enough to start resolving the rocks, we can mark the
## closest few on the HUD and start instantiating meshes for them, the same way we do with asteroids and small
## moons."*
##
## `count` is how many candidates the caller will take; the answer is never longer than that.
func pieces(eye: Vector3, pixel_angle: float, count: int) -> Array[Dictionary]:
	var list: Array[Dictionary] = []
	if _cloud == null or _population == null or pixel_angle <= 0.0 or count <= 0:
		return list
	# **This node's own frame IS the ring plane** — the basis was set from the population's axis — so the eye
	# converted into it is already the coordinate the particles live in.
	var plane_eye := global_transform.affine_inverse() * eye
	# **The band is a geometric shape, so the closest point on it is trigonometry**: clamp the ship's radius
	# into the band, keep its bearing. The search then starts where the answer is rather than at the ship's own
	# radius, which is what keeps a query from a million kilometres as cheap as one from a hundred.
	var on_sheet := StoichonParticleCloud.closest_point(
		plane_eye, _population.semi_major_axis.x, _population.semi_major_axis.y
	)
	# A few extra, because ordering by distance from the sheet and from the ship differ when the ship is off
	# the plane; the true distances are sorted out below.
	var candidates := _cloud.nearest(on_sheet, count + 8, INF)
	var from_ship := plane_eye
	candidates.sort_custom(
		func(a: int, b: int) -> bool:
			return (
				_cloud.positions[a].distance_squared_to(from_ship)
				< _cloud.positions[b].distance_squared_to(from_ship)
			)
	)
	# **Only what resolves**, plus the nearest by distance — a big component earns geometry long before a small one
	# at the same distance, and the nearest is the one the ship is closing on.
	var chosen: Array[int] = []
	if candidates.size() > 0:
		chosen.append(candidates[0])
	for index in candidates:
		if chosen.size() >= count:
			break
		if chosen.has(index):
			continue
		var distance := plane_eye.distance_to(_cloud.positions[index])
		var screen := StoichonLod.screen_radius_pixels(
			StoichonLod.angular_radius(_cloud.radii[index], distance), pixel_angle
		)
		if screen >= StoichonIrregularBody.RESOLVE_PIXELS:
			chosen.append(index)
	for index in chosen:
		list.append({
			"id": spot_id(index),
			"position": global_transform * _cloud.positions[index],
			"diameter": _cloud.radii[index] * 2.0,
			"label": "%s Rock  %s" % [
				_band_name(), StoichonMarkers.format_distance(_cloud.radii[index] * 2.0)
			],
		})
	return list


## **The nearest spot, as a place with a radius** — the travel unit's reference, with no body behind it.
##
## `S3`: a rock is significant from the moment it exists, so the speed falls as the ship closes on the band and
## **before** anything resolves. A `StoichonScaleBody` needs a position and a radius and nothing else, so this
## returns exactly that and no node is created.
func nearest_spot(eye: Vector3) -> Dictionary:
	if _cloud == null or _population == null:
		return {}
	var plane_eye := global_transform.affine_inverse() * eye
	var on_sheet := StoichonParticleCloud.closest_point(
		plane_eye, _population.semi_major_axis.x, _population.semi_major_axis.y
	)
	var found := _cloud.nearest(on_sheet, 1, INF)
	if found.is_empty():
		return {}
	var index := found[0]
	return {
		"position": global_transform * _cloud.positions[index],
		"radius": _cloud.radii[index],
		"name": "%s Rock" % _band_name(),
	}


## **How far the nearest spot of this band is**, in the band's own plane — the one query the HUD's rule needs.
##
## Evert, 2026-11-15: *"when the nearest spot on the ring is nearer than any of the other bodies, you can then
## check for and mark the next 24 rocks on the HUD."* So the pool is only worth asking for when this band is
## what the ship is actually flying through, and the answer is what decides it.
func nearest_distance(eye: Vector3) -> float:
	if _cloud == null or _population == null:
		return INF
	var plane_eye := global_transform.affine_inverse() * eye
	var on_sheet := StoichonParticleCloud.closest_point(
		plane_eye, _population.semi_major_axis.x, _population.semi_major_axis.y
	)
	var found := _cloud.nearest(on_sheet, 1, INF)
	if found.is_empty():
		return INF
	return plane_eye.distance_to(_cloud.positions[found[0]])


## **The one identity a spot has.** The particle index is the truth; the string is what a body can be keyed by
## and what seeds its shape, so the same spot is the same rock every time it is resolved.
func spot_id(index: int) -> String:
	return "%s#%d" % [_population.id, index]


## The particle a spot id names, or -1.
static func index_of(id: String) -> int:
	var cut := id.rfind("#")
	return int(id.substr(cut + 1)) if cut >= 0 else -1


## **Stop drawing the splats that bodies stand for** — `R26`: the shape replaces the dot, and a dot left behind
## grows through the shape it was standing in for.
##
## Written as a difference, because the vertex shader reads this flag on every particle every frame and the set
## changes only when a spot is picked up or let go.
func set_hidden_ids(ids: Array) -> void:
	if _multimesh == null:
		return
	var wanted := {}
	for id in ids:
		var index := index_of(String(id))
		if index >= 0 and index < _cloud.size():
			wanted[index] = true
	for index in wanted:
		if _hidden.has(index):
			continue
		_hidden[index] = true
		_write_visible(index, false)
	for index in _hidden.keys():
		if wanted.has(index):
			continue
		_hidden.erase(index)
		_write_visible(index, true)


func _write_visible(index: int, visible: bool) -> void:
	var shadow := float(_transmissions.get(index, 1.0))
	_multimesh.set_instance_custom_data(index, Color(shadow, 1.0 if visible else 0.0, 0.0, 0.0))


## **Bake the planet's shadow into the particles.** They never move and neither does the star, so a particle's
## place in the umbra is a fixed fact about where it is — computed once, with the engine's own two-circle law
## ([method StoichonLuminance.shadow_fraction]) rather than a shadow map, carried in the instance's custom data
## and read by the shader as the fraction of the star's light it gets.
##
## Returns the fraction of particles that ended up shaded, so a caller — and a test — can say what happened
## rather than guess from a picture.
func bake_shadow(
	star_position: Vector3, caster_position: Vector3, caster_radius: float, star_radius: float
) -> float:
	if _multimesh == null or _cloud == null or _cloud.size() == 0:
		return 0.0
	var shaded := 0
	for index in _cloud.size():
		var world := global_transform * _cloud.positions[index]
		var transmission := StoichonLuminance.shadow_fraction(
			world, star_position, caster_position, caster_radius, star_radius
		)
		_transmissions[index] = transmission
		_multimesh.set_instance_custom_data(
			index, Color(transmission, 0.0 if _hidden.has(index) else 1.0, 0.0, 0.0)
		)
		if transmission < 0.5:
			shaded += 1
	shaded_fraction = float(shaded) / float(_cloud.size())
	return shaded_fraction


## **Per frame**: everything the shader needs that changes with the eye.
##
## **A rock's own surface brightness, not a sheet's.** `illuminance` is the star's light at the band and
## `albedo` the particles' bond albedo — the same derivation a moon's colour comes from — and the number handed
## over is `disc_luminance`, the same expression that colours a body's point of light. The shader turns that
## into a disc's share of each pixel, so what is drawn is 300,000 rocks rather than a band.
##
## **The band's own light is not here on purpose.** The drawn particles are the largest embedded objects: their
## own optical depth is 2 x 10⁻⁷ against the band's `tau = 1.2` (see `StoichonRingModel.drawn_optical_depth`),
## so drawing them as the sheet made the ring orders of magnitude too bright. Evert, 2026-11-16: *"We don't want
## these rocks to make up the entire reflectance, we'll add the dust layer later."*
func update(
	pixel_angle: float, illuminance: float, tint: Color, centre: Vector3, star_position: Vector3,
	observer: Vector3, camera: Camera3D = null
) -> void:
	if _materials.is_empty() or _cloud == null:
		return
	# **`disc_luminance` with the phase left out**, because the phase is per particle and the shader computes it:
	# what is handed over is the light arriving divided by pi times the albedo, which is everything Lambert's law
	# needs that is the same for the whole band.
	var radiance := illuminance / PI
	for material in _materials:
		# **A reciprocal, not an angle**: the vertex stage multiplies instead of dividing, 1.2M times a frame.
		material.set_shader_parameter("pixel_scale", 1.0 / max(pixel_angle, 1.0e-9))
		# **The band's own colour**, not grey: `tint` carries the material blend's hue at the bond albedo's
		# luminance, so this is the same number as before with the colour the composition implies.
		material.set_shader_parameter("glow_linear", Color(
			tint.r * radiance, tint.g * radiance, tint.b * radiance
		))
		var floor := StoichonRingModel.unlit_radiance(radiance)
		material.set_shader_parameter("unlit_linear", Color(
			tint.r * floor, tint.g * floor, tint.b * floor
		))
		# **The star as a unit direction in VIEW space** — computed once per band per frame, in the frame the shader
		# has its particles in, so nothing has to be reconstructed from world coordinates there.
		if camera != null:
			var basis: Basis = camera.get_global_transform_interpolated().basis
			_view_star = (basis.inverse() * (star_position - centre)).normalized()
		material.set_shader_parameter("u_star_view", _view_star)
	_uniforms = {"radiance": radiance}
	if _sheet != null:
		# The star and the eye in the band's own frame — the same frame the sheet's vertices and the particles
		# live in, so nothing is reconstructed from world coordinates in the shader.
		var to_local := global_transform.affine_inverse()
		_sheet.set_shader_parameter("u_illuminance", illuminance)
		_sheet.set_shader_parameter("u_bond_colour", Vector3(tint.r, tint.g, tint.b))
		# **Per frame, not at build.** The scene sets `planet_radius` in the same call that updates the rings, so a
		# build-time publish read zero and the planet's shadow could never appear on the dust.
		_sheet.set_shader_parameter("u_planet_radius", planet_radius)
		_sheet.set_shader_parameter("u_star_local", to_local.basis * (star_position - centre).normalized())
		_sheet.set_shader_parameter("u_eye_local", to_local * observer)


## **The star's direction as the shader receives it** — a unit vector in view space, which is the frame the
## vertices are in. For the tests.
func view_star() -> Vector3:
	return _view_star


## **What the shader is being told** — for the tests, because "it draws nothing" is answered by reading the
## numbers rather than by looking at a picture.
func light() -> Dictionary:
	return _uniforms


func shader_parameter(name: String) -> Variant:
	return _materials[0].get_shader_parameter(name) if not _materials.is_empty() else null


func count() -> int:
	return _multimesh.instance_count if _multimesh != null else 0


func draw_nodes() -> Array[MultiMeshInstance3D]:
	return _nodes


func hidden_count() -> int:
	return _hidden.size()


## The band's name as a person reads it — the planet's, because a band is *Saturn's* ring.
func _band_name() -> String:
	var parent := get_parent()
	return String(parent.name) if parent != null else "Ring"


## A basis whose +z is the ring plane's normal.
static func basis_for(axis: Vector3) -> Basis:
	if axis.length_squared() < 1.0e-12:
		return Basis.IDENTITY
	var z := axis.normalized()
	var reference := Vector3.UP if absf(z.y) < 0.9 else Vector3.RIGHT
	var x := reference.cross(z).normalized()
	return Basis(x, z.cross(x), z)
