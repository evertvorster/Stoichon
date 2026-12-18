class_name StoichonLod
extends RefCounted
## How much of the view a body takes up, and what that is worth drawing.
##
## **The primitive is geometric error in pixels, not a triangle count.** A sphere approximated by facets
## departs from the true surface by the sagitta `R * phi^2 / 8`, so requiring that departure to project
## to at most `epsilon` pixels fixes a facet's angular width:
##
##     phi = sqrt(8 * epsilon * p * d / R)
##
## and, since the triangle count rises as `1/phi^2`, it rises as `R / (epsilon * p * d)` — in proportion
## to the body's screen radius. Which is "draw what is resolvable", as a formula, out of four inputs the
## engine already has: the body's angular size, the field of view, the render height, and a budget.
##
## **A scaling law, not a count.** The constant in [constant TRIANGLES_PER_SCREEN_RADIUS] is measured,
## not derived, and the real value of `epsilon` is a judgement that only a render settles.
##
## **The per-body level law that read this is gone** (2026-10-25). It chose one uniform level per body
## from its screen radius; `StoichonPatches` decides per patch instead, from the same error budget in
## pixels, so a body is no longer one level and the law had no caller but its tests. What lives here is
## the projection both of them share — [method pixel_angle], [method angular_radius],
## [method screen_radius_pixels] — plus the closed form for a level's triangle count, which
## `tests/test_icosphere.gd` checks the built meshes against.
##
## **The silhouette is the only thing the mesh carries.** A sphere with per-vertex radial normals
## interpolates its normals *exactly* along facet edges — interpolation runs linearly between two correct
## normals, which is what the true normal does along a great-circle arc. Position is what the mesh
## approximates, so the visible error is the outline, at about `epsilon` pixels. Relief that does not
## change the silhouette belongs in the shader, which is where `body_surface` already puts it.
##
## Nothing here draws anything or knows a body — it is the arithmetic, so that what remains can be
## decided with no GPU and no meshes.

## Triangles in a level-0 icosphere, and the exact four-fold subdivision of every level after it:
## `20 * 4^k`. Levels 0 to 5 are what gets built — 27,300 triangles of shared mesh data for the whole
## engine, against ~16,000 per body before this — and level 6 is headroom.
const ICO_BASE_TRIANGLES := 20
const MAX_LEVEL := 6

## **A level's relative sagitta times its triangle count**, and it is measured from the built mesh rather
## than derived: it converges to **5.8355** — 5.7963 at level 3, 5.8334 at level 5.
##
## It was the constant in `N ~ c * screen_radius / epsilon`, and it is the number that made that law
## honour its budget: at the screen radius where a level was chosen, its error came to `epsilon` rather
## than a multiple of it. **The law is gone** (2026-10-25 — see the class comment) and the product is
## kept because it is a fact about the geometry: `tests/test_icosphere.gd` measures it against the
## meshes, and it is the relation the patch tree's sagitta target descends from.
##
## The derivation in the class comment gets the *shape* right and the constant wrong: it takes a facet's
## angular width from its solid angle, `phi = sqrt(4*pi/N)`, and the real width is about **1.93x** that,
## because a facet is a triangle whose corners lie on the sphere rather than a spherical cap. `5` was
## the first estimate of this and put the drawn error **1.17x over** the budget at every level.
const TRIANGLES_PER_SCREEN_RADIUS := 5.836


## A pixel's angular size in radians, at the **centre** of a perspective frame.
##
##     p = 2 * tan(fov/2) / H
##
## **`H` is the render target's height in PIXELS, not the canvas rect's.** `Viewport.get_visible_rect()`
## is the canvas in its own units, and the two part company the moment `video.aspect` is `keep`, where
## the canvas is letterboxed over a full-width 3D buffer. `Vector2(camera.get_viewport().size)` is the
## drawn size, and is what `StoichonStarSky.update` and `game/main.gd` already use for the same reason.
##
## **This is the centre pixel, and a pixel further out subtends more** — by `1/cos^2` of the angle from
## the axis. The frame's *average* is `fov/H`, and the two agree only at a narrow field: at 1080p and 70
## degrees the centre pixel is 0.0743 degrees against an average of 0.0648. The law wants the pixel the
## silhouette is actually in, so it takes the centre one, and the difference is recorded in the tests
## rather than quietly absorbed.
static func pixel_angle(fov_degrees: float, render_height: float) -> float:
	if render_height <= 0.0:
		return 0.0
	return 2.0 * tan(deg_to_rad(clampf(fov_degrees, 1.0, 179.0) * 0.5)) / render_height


## A body's angular radius as seen from a distance, in radians: `asin(R / d)`.
##
## **One quantity, several consumers, and two of them want a diameter.** This radius serves the drawn
## disc, the LOD law, the penumbra of a body's shadow, and total-versus-annular — while Godot's
## `light_angular_distance` wants an angular **diameter in degrees** (the engine's own doc gives the Sun
## from Earth as "approximately 0.5"), so `StoichonStarLight.aim_at` passes it
## `rad_to_deg(2 * angular_radius(R, d))`.
##
## **Deriving it rather than stating it is the whole point**, and it is the same argument as the light's
## strength: a value fixed at one distance is wrong at every other. The constant this replaced was the
## Sun's disk at 1 au, which is right there, 2.6x too small at Mercury and 30x too large at Neptune.
static func angular_radius(radius: float, distance: float) -> float:
	if radius <= 0.0 or distance <= 0.0:
		return 0.0
	return asin(clampf(radius / distance, 0.0, 1.0))


## The body's silhouette radius **in pixels**, for a given centre pixel angle.
##
## The projection rather than the linearisation: a point `theta` off the axis lands `tan(theta) / p`
## pixels from it. At the sizes the thresholds care about — one to four pixels — the two are
## indistinguishable; they differ by a fifth once a body stops fitting in the frame, where nothing
## depends on the digit.
##
## **It does not decide whether the body is drawn.** That is the cull's business, and the two must stay
## uncoupled: a body that is not drawn still contributes to the exposure, and still has a marker.
static func screen_radius_pixels(angular_radius: float, pixel_angle: float) -> float:
	if pixel_angle <= 0.0:
		return 0.0
	return tan(clampf(angular_radius, 0.0, PI * 0.5)) / pixel_angle


## **The icosphere level a SHELL needs** — a deck's sphere, or any surface whose geometry only has to carry its
## silhouette, because everything else about it is shading.
static func triangles_at(level: int) -> int:
	return ICO_BASE_TRIANGLES << (2 * clampi(level, 0, MAX_LEVEL))

## The screen radius below which a body **stops being geometry and becomes a point of light**.
##
## Below a few pixels a shaded disc and a flat blob are indistinguishable, so a mesh buys nothing — and a
## mesh *smaller than a pixel* aliases badly, appearing and disappearing as it crosses pixel centres.
## **Four is a suspected number, not a measured one**: it is the value the mesh LOD plan's §3 proposes,
## and it wants looking at in flight the way `lod.error_budget` did. Unlike the error budget it is not a
## setting, because it is not a quality trim — it is where one representation gives way to another, and
## a player who moved it would be moving a boundary rather than a budget.
const POINT_TIER_SCREEN_RADIUS := 4.0

## **How big a body has to look before the work for the handover starts** — half the point tier, the same law
## the irregular bodies learned (`StoichonIrregularBody.RESOLVE_PIXELS`). A body approaching 4 px is still a
## splat, but its patch walk, its mesh and its decks are already being built, so the geometry exists when the
## point gives way. Until 2026-12-18 the walk sat below the `is_point` branch and was only requested at the
## handover, so the first frames after the splat were a body with no geometry yet — Evert, flying: *"a couple
## of frames where Venus was not a splat … but no atmosphere"*.
const POINT_TIER_PREPARE := POINT_TIER_SCREEN_RADIUS * 0.5

## **How wide the air's own limb ring is, in pixels** — the projection of the atmosphere's depth at a
## distance, and so the width over which its column, and the picture, actually changes:
##
##     ring_px = (depth / distance) / pixel_angle
##
## **This is the quantity that decides how finely the atmosphere's limb must be sampled, and a disc's size is
## not.** The air march is a per-pixel integral whose structure is the limb ring: at a distance where the whole
## body is a few pixels, every one of its pixels is a grazing chord — the transmittance collapses at the rim,
## the in-scatter peaks there, and a single ray per pixel is a **sub-pixel ring point sampled**, which reads as
## the planet changing albedo and, under a frame meter pinned at its ceiling, as a white halo. Evert,
## 2026-10-25: *"we are drawing the atmosphere from way too far away, as it changes the albedo."*
##
## Until 2026-12-18 a ring below 2 px meant no air at all, which left the planet a bare "rocky core" from the
## splat→mesh handover (disc radius 4 px) until the ring reached 2 px — 32× closer for Earth. Now the air is
## drawn from the handover inward and **band-limited instead of dropped**: below the ladder's full point (a
## pixel holding four samples of the ring) the shell supersamples the pixel across the limb,
## [method air_limb_taps].
static func air_ring_pixels(depth: float, distance: float, pixel_angle: float) -> float:
	if depth <= 0.0 or distance <= 0.0 or pixel_angle <= 0.0:
		return 0.0
	return (depth / distance) / pixel_angle


## **The ladder's full point for the air's limb ring**: a pixel holding four samples of the feature, which is
## the law the detail ladders and the star's penumbra use too. At or above it one ray per pixel resolves the
## ring; below it the shell spreads `AIR_RING_FULL / ring` rays across the pixel in the direction that changes
## the impact parameter fastest.
const AIR_RING_FULL := 4.0

## **The most sub-pixel rays a pixel may be given.** Earth's ring is 0.063 px at the mesh handover (4 px
## disc radius), which asks for 64; Jupiter's is 0.0116 px, which asks for 345. The pixels of a body 4 px in
## radius number a few dozen, so the cap is a bound on the loop, not a budget: 256 rays is still a couple of
## thousand march evaluations for the whole tiny disc.
const AIR_LIMB_TAPS_MAX := 256

## **How many rays across the pixel the shell's limb march needs** — 1 when the ring is at least
## [constant AIR_RING_FULL] pixels wide, and `AIR_RING_FULL / ring` below that, capped at
## [constant AIR_LIMB_TAPS_MAX]. Computed by the host and published as `u_limb_taps` so the shader's loop
## bound is the model's number and not a second constant.
static func air_limb_taps(depth: float, distance: float, pixel_angle: float) -> int:
	var ring := air_ring_pixels(depth, distance, pixel_angle)
	if ring <= 0.0 or ring >= AIR_RING_FULL:
		return 1
	return clampi(ceili(AIR_RING_FULL / ring), 1, AIR_LIMB_TAPS_MAX)

