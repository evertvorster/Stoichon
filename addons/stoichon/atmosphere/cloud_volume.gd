class_name StoichonCloudVolume
extends MeshInstance3D
## **The cloud the eye is inside.** A prism through one deck's slab, a few kilometres across, around the observer —
## the near regime to the deck shell's far one.
##
## **Why a separate node and a separate material**, in one line each: `render_mode` is per-material, and a marched
## medium must write no depth where the shell must (`depth_draw_always`); the mesh is a unit cylinder where the
## shell is the ground's own lattice; and the gate is `visible`, so nothing pays for a volume to which nothing is
## close. The shared-field property comes from `cloud_coverage.gdshaderinc`, which both materials include — not
## from sharing a material.
##
## **What this slice is, and what it is not.** It draws the deck's own map, unlit, with a skewed-smoothstep vertical
## profile. No sun march and no 3D structure inside the slab yet. **The screen-space fog it replaced is deleted** (the
## same change, 2026-12-12), so this is the only thing standing between the deck's near fade and an empty sky. The
## seam was proved before the veil came out, and the light comes next — `Unified atmosphere and clouds` §15 records
## what six flights spent discovering that judgement without an instrument does not converge.
##
## **The prism is the slab's own geometry** — `base_radius` to `top_radius` at the eye's own horizontal position —
## and its horizontal reach is `window_radius`, which is under measurement rather than chosen: the balance between
## what the shell can still resolve and what the march costs.

const SHADER := preload("res://addons/stoichon/atmosphere/cloud_volume.gdshader")

const RADIAL_SEGMENTS := 32
## The march's step count until a measurement asks for another. Small on purpose: this is the affordable regime.
const DEFAULT_STEPS := 12
## **How big one billow is, in metres** — the third axis, sampled at the point rather than the direction. In metres the
## number means something: 300 m is a cumulus-sized lump on a deck a kilometre deep, and the generator's feature is
## made this wide by `frequency = 1/scale`.
const DETAIL_SCALE := 300.0
## **How hard the 3D detail erodes the coverage.** Zero is exactly the picture before the detail term existed, which is
## what makes the change diffable; the shader's `covered` ramp does the shaping, so this is an amount of erode and not
## a brightness.
const DETAIL_STRENGTH := 0.35
## One seed for every volume: the structure must be the same cloud from either side of it.
const DETAIL_SEED := 0
## **The prism's reach is not a constant here** — it is `StoichonDeckStack.fade_range(thickness, tau)`, the deck's own
## `near_range`, published per body by `decks.gd::build`. That is the distance over which a ray through the slab
## accumulates one optical depth: the same number the handover ramps over and the same one the shell's near fade
## already uses, so the volume covers precisely the ground the shell gave up and no constant was invented for it.
## Whether it is *affordable* is `probe_cloud_volume.gd`'s sweep, and that is a measurement.

var material: ShaderMaterial


## **One volume, for one deck.** The mesh is a unit cylinder: `vertex()` scales it by `window_radius` and `span`, so
## the prism's size is a uniform and never a rebuild.
static func of(deck: StoichonSceneBody.Deck) -> StoichonCloudVolume:
	var volume := StoichonCloudVolume.new()
	volume.name = "CloudVolume_%d" % deck.index
	var mesh := CylinderMesh.new()
	mesh.top_radius = 1.0
	mesh.bottom_radius = 1.0
	mesh.height = 1.0
	mesh.radial_segments = RADIAL_SEGMENTS
	# **`rings` 0 builds NO SIDE AT ALL** — the side is `rings` bands, so zero leaves only the two caps, and an eye
	# looking horizontally inside the prism then has nothing to rasterise. That is the whole of "I see no sign of the
	# volumetric cloud". One ring is one band, which is all a prism whose shading is a march needs.
	mesh.rings = 1
	mesh.cap_top = true
	mesh.cap_bottom = true
	volume.mesh = mesh
	# A cloud casts its own shadow from the deck's map, not from this prism — a second caster would double it.
	volume.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	volume.material = ShaderMaterial.new()
	volume.material.shader = SHADER
	volume.material_override = volume.material
	volume.visible = false
	volume.material.set_shader_parameter("steps", DEFAULT_STEPS)
	# **The third axis, published here so it is tuned in one place.** A shader's declared default is invisible to a
	# material that never set it — `get_shader_parameter` returns null — so the host owns the value and the shader
	# carries only a fallback.
	volume.material.set_shader_parameter("detail_scale", DETAIL_SCALE)
	volume.material.set_shader_parameter("detail_strength", DETAIL_STRENGTH)
	volume.material.set_shader_parameter("detail_seed", DETAIL_SEED)
	return volume


## **The slab this volume stands for**, in the body's model space, in metres. Published once per build: the deck's
## heights are derived at load and held, so this cannot drift.
func set_slab(body_radius: float, deck: StoichonSceneBody.Deck, window_radius: float) -> void:
	material.set_shader_parameter("base_radius", body_radius + deck.height)
	material.set_shader_parameter("top_radius", body_radius + deck.height + deck.thickness)
	material.set_shader_parameter("span", maxf(deck.thickness, 1.0))
	material.set_shader_parameter("window_radius", window_radius)
	# **The mesh is a unit cylinder and the SHADER is what makes it kilometres wide**, so the engine's own bounds are
	# two metres across and its frustum test would be about a box at the eye rather than about the prism. `custom_aabb`
	# is the declaration that this instance draws where its vertices are told to, not where its mesh says.
	custom_aabb = AABB(
		Vector3(-window_radius, -deck.thickness * 0.5, -window_radius),
		Vector3(window_radius * 2.0, maxf(deck.thickness, 1.0), window_radius * 2.0)
	)


## **Per frame**: where the volume is, and where the eye is inside it.
##
## `centre` and `eye` are in the body's model space and both are large; the shader gets the **offset**, subtracted
## here in double precision, because a subtraction done in a 32-bit shader at 2.6e6 m loses the metres the march is
## made of.
##
## **No weight and no fade.** It is a medium at a position: whether it is drawn is `visible`, decided by the scene, and
## once drawn it is as opaque as the slab it stands for. Evert, 2026-12-12: *"the volumetric is not supposed to be
## faded in and out, its supposed to be in the right position."*
func publish(centre: Vector3, eye: Vector3) -> void:
	position = centre
	material.set_shader_parameter("volume_centre", centre)
	material.set_shader_parameter("eye_offset", eye - centre)


## Where this volume sits in the frame's transparent order — the band slot `band_layout` reserves for it.
func set_priority(base: int) -> void:
	material.render_priority = base


