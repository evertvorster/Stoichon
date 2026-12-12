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
	mesh.rings = 0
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
	return volume


## **The slab this volume stands for**, in the body's model space, in metres. Published once per build: the deck's
## heights are derived at load and held, so this cannot drift.
func set_slab(body_radius: float, deck: StoichonSceneBody.Deck, window_radius: float) -> void:
	material.set_shader_parameter("base_radius", body_radius + deck.height)
	material.set_shader_parameter("top_radius", body_radius + deck.height + deck.thickness)
	material.set_shader_parameter("span", maxf(deck.thickness, 1.0))
	material.set_shader_parameter("window_radius", window_radius)


## **Per frame**: where the volume is, where the eye is inside it, and how much of the cloud it owns.
##
## `centre` and `eye` are in the body's model space and both are large; the shader gets the **offset**, subtracted
## here in double precision, because a subtraction done in a 32-bit shader at 2.6e6 m loses the metres the march is
## made of.
func publish(centre: Vector3, eye: Vector3, weight: float) -> void:
	position = centre
	material.set_shader_parameter("volume_centre", centre)
	material.set_shader_parameter("eye_offset", eye - centre)
	material.set_shader_parameter("weight", weight)
	visible = weight > 0.0


## Where this volume sits in the frame's transparent order — the band slot `band_layout` reserves for it.
func set_priority(base: int) -> void:
	material.render_priority = base


## **The handover, as arithmetic rather than as a set of magic numbers in two places.**
##
## The volume takes over as the eye approaches the slab, and the deck must fade by the same amount or the cloud is
## drawn twice and doubles. The window is `near_range` — the distance at which the deck's own near fade has already
## made the shell see-through — so this asks the same question the shell already asks.
##
## `distance_to_slab` is zero when the eye's radius lies inside the slab, so walking through it gives a weight of 1
## for the whole crossing rather than a ramp with a peak in the middle.
static func weight_at(distance_to_slab: float, near_range: float) -> float:
	if near_range <= 0.0:
		return 0.0
	return 1.0 - smoothstep(0.0, near_range, maxf(distance_to_slab, 0.0))


## **What the frame's transmittance through the cloud becomes during the handover**, given the slab's own and the
## weight — the number the seam is judged on.
##
## **Optical depth is the currency**, and that is the whole of it. The deck draws `τ · (1 − w)`
## (`body_deck.gdshader`'s `fade`) and the volume marches `τ · w`, so the two transmittances multiply to
## `exp(−τ)` — the slab's own, exactly, at every weight rather than only at the ends.
##
## **Scaling the ALPHA instead is the trap, and it is a hole rather than an approximation.** `1 − (1 − e^{−τ})(1 − w)`
## is not `1 − e^{−τ(1−w)}`: at `τ = 3` a half weight leaves an alpha of 0.475, i.e. a depth of 0.64 instead of 1.5,
## so an opaque slab reads 28 % transmissive half-way through. Measured before the law was changed.
static func composite_transmittance(slab_transmittance: float, weight: float) -> float:
	var tau := -log(maxf(slab_transmittance, 1.0e-9))
	return exp(-tau * (1.0 - weight)) * exp(-tau * weight)
