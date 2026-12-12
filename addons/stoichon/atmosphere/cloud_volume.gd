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

## **A bounding volume, not a surface** — its shading is a march, so the only job of these triangles is to contain
## the ray. Sixteen segments is round enough that no silhouette shows and a quarter of the vertices 32 would cost.
const RADIAL_SEGMENTS := 16
## The march's step count until a measurement asks for another. Small on purpose: this is the affordable regime.
const DEFAULT_STEPS := 12
## **A billow is a fraction of the deck's own DEPTH, in metres, not one global number.**
##
## Convective cells have an aspect ratio near 1, so a layer's depth is the scale its structures are built at — and
## `thickness` is derived from the condensate's own `(R/L)·T_base²/Γ` capped by the tropopause, so it differs by
## material and by temperature already. That is the variation Evert asked for: *"the billowing is all the same size,
## and I think that should be able to vary, at least depending on something we can derive."*
##
## **The fraction is anchored so the CIRRUS keeps exactly what it has.** Earth's ice deck is 778 m and draws at 300 m
## today, and Evert's verdict on it is that the cirrus is already right: *"cirrus is more feathery, which is what we
## have here."* So 300 / 778, and the cumulus beneath it gets 617 m — bigger lumps — from the same rule.
const DETAIL_ASPECT := 0.385
## Below this a billow is finer than one step of the march can say anything about.
const DETAIL_SCALE_MIN := 150.0
## **How hard the detail erodes, at the two ends.** A layer you can see INTO shows its interior, so its structure is
## fine and faint; an opaque layer shows only its surface, where the lumps are. Evert, on the difference:
## *"cumulus is more of a billowy layer with faint feathery outlines."* The low end is the value every layer had before
## this, so a thin translucent sheet is unchanged.
const DETAIL_STRENGTH := 0.35
const DETAIL_STRENGTH_MAX := 0.85
## One seed for every volume: the structure must be the same cloud from either side of it.
const DETAIL_SEED := 0
## **The coverage ramp's width — the deck's own, 0.05, and that is on purpose.**
##
## It was 0.2 for a while, to soften the dots the ray jitter makes. Widening it was wrong twice over: `cloud_covered` is
## symmetric, so widening moves the SATURATION point outward and a thick cloud stops blocking (the white-out); and the
## ramp's lower edge IS the cloud's silhouette, so widening it reaches cloud into every clear patch — `threshold - 0.2`
## against `threshold - 0.05` is a much bigger cloud, and Evert flew straight through the gaps it invented: *"Now I am
## getting volumetric clouds when flying through clear patches in between clouds on both layers."*
##
## So the WIDTH stays the deck's. What differs is the ramp's FORM — `volume_covered` saturates at the threshold instead
## of straddling it — and that alone buys the white-out without touching the silhouette. The dots are the jitter's, and
## the jitter's knobs are the jitter's; a coverage ramp is not one of them.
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
	# **A SPHERE, because the deck's near fade is spherical.** Its fade is a function of the distance from the eye, so
	# the hole it leaves is a ball; a prism cannot fill a ball, and the mismatch is visible as a shape that does not fit
	# the hole. Evert, 2026-12-12: *"the shape of the shader volume and the hole we make with the vertex shader in the
	# deck do not line up."* The ball is the same radius the deck fades over, so the two are complements.
	var mesh := SphereMesh.new()
	mesh.radius = 1.0
	mesh.height = 2.0
	mesh.radial_segments = RADIAL_SEGMENTS
	mesh.rings = RADIAL_SEGMENTS / 2
	volume.mesh = mesh
	# A cloud casts its own shadow from the deck's map, not from this prism — a second caster would double it.
	volume.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	volume.material = ShaderMaterial.new()
	volume.material.shader = SHADER
	volume.material_override = volume.material
	volume.visible = false
	volume.material.set_shader_parameter("steps", DEFAULT_STEPS)
	# **One seed for every layer**: the structure must be the same cloud from either side of it. The SIZE and the erode
	# strength are per layer and are published by `decks.gd::build`, the only place that knows the deck's thickness and
	# its optical depth.
	volume.material.set_shader_parameter("detail_seed", DETAIL_SEED)
	return volume


## **The slab this volume stands for**, in the body's model space, in metres. Published once per build: the deck's
## heights are derived at load and held, so this cannot drift.
func set_slab(body_radius: float, deck: StoichonSceneBody.Deck, window_radius: float) -> void:
	material.set_shader_parameter("base_radius", body_radius + deck.height)
	material.set_shader_parameter("top_radius", body_radius + deck.height + deck.thickness)
	material.set_shader_parameter("window_radius", window_radius)
	# The sample's altitude is `length(p) - planet_radius`, which is what the air's law takes.
	material.set_shader_parameter("planet_radius", body_radius)
	# **The mesh is a unit sphere and the SHADER is what makes it a kilometre wide**, so the engine's own bounds are two
	# metres across and its frustum test would be about a box at the eye rather than about the ball. `custom_aabb` is
	# the declaration that this instance draws where its vertices are told to, not where its mesh says.
	custom_aabb = AABB(
		Vector3(-window_radius, -window_radius, -window_radius),
		Vector3(window_radius * 2.0, window_radius * 2.0, window_radius * 2.0)
	)


## **Per frame**: put the ball on the eye.
##
## **The ball is carried by the camera on purpose** — it is a bounding proxy for the region the deck has faded out of,
## and that region is a ball around the eye — but the DENSITY inside it is sampled in the body's own frame, so the
## cloud stays where it is while the proxy travels. Evert, 2026-12-12: *"they should not move with the camera.. as the
## camera translates sideways new clouds should form in the direction the camera is moving."*
##
## **No weight and no fade.** It is a medium at a position: whether it is drawn is `visible`, decided by the scene, and
## once drawn it is as opaque as the slab it stands for.
func publish(eye: Vector3, approach: float) -> void:
	position = eye
	material.set_shader_parameter("volume_centre", eye)
	material.set_shader_parameter("approach", clampf(approach, 0.0, 1.0))


## **A billow's size in metres, from the deck's own depth** — see `DETAIL_ASPECT`.
static func detail_scale_for(thickness: float) -> float:
	return maxf(thickness * DETAIL_ASPECT, DETAIL_SCALE_MIN)


## **How hard the detail erodes, from how opaque the deck is.** `1 − e^{−τ}` is the fraction of the column it hides: a
## translucent sheet keeps the low end and stays feathery, an opaque deck climbs toward `DETAIL_STRENGTH_MAX` and
## reads as lumps with feathered edges — the erosion is already scaled by `1 − solid`, so it bites where the cloud is
## thin and leaves the core alone.
static func detail_strength_for(tau: float) -> float:
	var hides := 1.0 - exp(-maxf(tau, 0.0))
	return DETAIL_STRENGTH + (DETAIL_STRENGTH_MAX - DETAIL_STRENGTH) * hides


## **The cloud's LIT RADIANCE in the frame's own currency** — `albedo · gain · sun_intensity / π`, a Lambertian of
## that albedo under that illuminance.
##
## **The law the deleted fog learned and this volume re-learned the same day.** A reflectance is a *fraction of a
## light*, and the frame is already lit, so an in-scatter built from one can only darken what it covers: deep inside a
## cloud the sun's transmittance goes to nothing and the reflectance takes the whole medium to black. Evert, 2026-12-12:
## *"what I'm seeing now is darkness, not fog.. the background should be desaturated into nothingness."* A real cloud's
## interior is bright — the light has bounced around inside it until the radiance is its own albedo under the whole
## sky — and this is that number.
static func lit_radiance(palette: Color, gain: float, sun_intensity: float) -> Vector3:
	var linear := palette.srgb_to_linear()
	return Vector3(linear.r, linear.g, linear.b) * gain * (maxf(sun_intensity, 0.0) / PI)


## Where this volume sits in the frame's transparent order — the band slot `band_layout` reserves for it.
func set_priority(base: int) -> void:
	material.render_priority = base


