class_name StoichonLuminance
extends RefCounted
## **A body's brightness as the eye sees it**, as arithmetic: a disc-averaged luminance and the phase
## angle it depends on.
##
## This is the shape [StoichonLod] established for the same reason — **nothing here knows a body, a node
## or a camera.** It takes numbers and returns numbers, so the reasoning can be read and tested without
## building a solar system.
##
## The consumer is the point of light a body becomes below the mesh tier — [method disc_luminance].
##
## **The view half is gone.** `cone_solid_angle`, `pyramid_solid_angle`, `half_diagonal`, `in_view` and
## `occluded` served the exposure's sum over the frame, which measured what the eye was *looking at*;
## `StoichonExposurePass` meters the rendered frame now, so that whole integral went with it. `Lighting
## Plan` §6a has the reasoning and §B4 the decision.

## **A body's disc-averaged luminance**, in lux per steradian:
##
##     L = illuminance * bond_albedo * lambert_phase(phase_angle) / pi
##
## **One expression, and one consumer** — the point of light a body becomes when it is too small to be a
## disc.
##
## The phase term is the **disc-averaged illuminated fraction**, not a clamped cosine — see
## `StoichonSurfaceModel.lambert_phase`. A clamped cosine is exactly zero past the half moon, so a
## crescent, which is most of what you see of a planet from anywhere interesting, would contribute
## nothing at all.
##
## Returns 0 for a body that reflects nothing or is entirely unlit, so a caller can skip it without a
## second test.
static func disc_luminance(illuminance: float, bond_albedo: float, phase_angle: float) -> float:
	if bond_albedo <= 0.0 or illuminance <= 0.0:
		return 0.0
	var phase := StoichonSurfaceModel.lambert_phase(phase_angle)
	if phase <= 0.0:
		return 0.0
	return illuminance * bond_albedo * phase / PI


## **A body's exact spherical-cap solid angle** from a point `distance` away — `2*pi*(1 - cos(alpha))` with
## `sin(alpha) = radius / distance`.
##
## **The flat form `pi r^2 / d^2` is what a cheap version uses, and it is 0.3 % low at the Moon's distance**; the cap
## costs one square root and it is what the recorded planetshine figures were computed with — **8.63e-4 sr for Earth
## seen from Luna**, which `tests/test_lighting.gd` holds against the record.
##
## A point at or inside the body has no disc above it: 0, not `2*pi`, because this is a *light source's* size and an
## observer inside it is not lit by a disc.
static func disc_solid_angle(radius: float, distance: float) -> float:
	if radius <= 0.0 or distance <= radius:
		return 0.0
	var sine := radius / distance
	return 2.0 * PI * (1.0 - sqrt(maxf(1.0 - sine * sine, 0.0)))


## **The illuminance a body delivers to a point**, in lux — its disc-averaged luminance times its own solid angle
## from there.
##
## This is the whole of a night side's light, and the two figures it reproduces are why it is a law rather than a
## guess: a full **Luna delivers ~0.22 lux to Earth** against a measured 0.25, and a full **Earth delivers 10.62 lux
## to Luna** (which also lands on the literature figure for earthshine). Both are held by `tests/test_lighting.gd`.
##
## `illuminance_at_body` is the star's illuminance at the *illuminating* body — the caller's, because only it knows
## the star's luminosity and that body's distance. The phase is taken **with the observer standing where it is**, not
## at the star: a moon's phase as seen from its parent is what decides how much light the parent gets.
static func irradiance(
	illuminance_at_body: float, bond_albedo: float, radius: float,
	body_position: Vector3, observer: Vector3, star_position: Vector3
) -> float:
	var luminance := disc_luminance(
		illuminance_at_body, bond_albedo,
		phase_angle(body_position, observer, star_position)
	)
	return luminance * disc_solid_angle(radius, observer.distance_to(body_position))


## The **phase angle** of a body as seen from an observer: the angle at the body between the observer
## and the star. `0` is a full disc, `pi` is new.
##
## Here rather than at the call site because its two consumers must not drift: a body drawn as a disc
## and the same body as a point of light have to agree, and the angle is where they would part.
##
## **Degenerate input returns `pi`, not `0`.** An observer standing at the body's centre, or a body
## exactly at the star, has no phase — and `0` means *fully lit*, so the two failures that matter here
## would both show a bright disc for a body whose position could not be resolved. Returning `pi` makes
## a body that cannot be located read as dark, and `disc_luminance` drops it either way.
static func phase_angle(body_position: Vector3, observer: Vector3, star_position: Vector3) -> float:
	var to_observer := observer - body_position
	var to_star := star_position - body_position
	if to_observer.length_squared() <= 0.0 or to_star.length_squared() <= 0.0:
		return PI
	return acos(clampf(to_observer.normalized().dot(to_star.normalized()), -1.0, 1.0))


## **How much of the star a point can see**, 1 in full light and 0 in the caster's umbra — the fraction of
## the star's disc that the caster does not cover.
##
## **The engine's shadow law, and there are no shadow maps in it.** A planet's shadow is a geometric fact
## about where the star is, so it is computed from two circles on the sky: the star's apparent disc of
## angular radius `alpha`, the caster's of `beta`, and the angle `theta` between their centres. The area
## they share, over the star's own area, is how much light is missing. Partial overlap is the penumbra,
## which falls out rather than being modelled.
##
## Derived from the project's `Lighting Plan`, where it replaced a shadow map that never worked at a
## planet's scale. Evert, 2026-11-15, on Saturn's shadow across its rings: *"it looks like the planet just
## does not cast shadows. I complained about this a long time ago."* He is right, and a ring is where the
## absence is unmissable.
static func shadow_fraction(
	point: Vector3, star_position: Vector3, caster_position: Vector3, caster_radius: float,
	star_radius: float
) -> float:
	var to_star := star_position - point
	var to_caster := caster_position - point
	if to_star.length_squared() <= 0.0:
		return 1.0
	# **A point AT the caster's centre is in its umbra**, and this guard exists because `angle_to` on a zero vector
	# has no answer. It returned 1.0 — full light at the centre of a sphere — which is the one reading the geometry
	# cannot produce: nothing is lit from inside a body, and the comment below already calls a point inside it umbra.
	if to_caster.length_squared() <= 0.0:
		return 0.0
	var alpha := asin(clampf(star_radius / to_star.length(), 0.0, 1.0))
	# **A point inside the caster is in its umbra by definition**, and the apparent radius of a sphere seen
	# from inside it is more than a hemisphere.
	var caster_distance := to_caster.length()
	var beta := (
		PI * 0.5 if caster_distance <= caster_radius
		else asin(clampf(caster_radius / caster_distance, 0.0, 1.0))
	)
	var theta := to_star.angle_to(to_caster)
	if alpha <= 0.0:
		# A point star cannot be partly covered: it is behind the caster or it is not. **This is the α→0 limit of the
		# law below, not a second rule against it** — measured over 2001 angles against a star of radius 1 at 1e9 radii,
		# the two agree to 0.000000 — and it exists only because `_disc_overlap` divides by π α².
		return 0.0 if theta < beta else 1.0
	var covered := _disc_overlap(alpha, beta, theta) / (PI * alpha * alpha)
	return clampf(1.0 - covered, 0.0, 1.0)


## The area two circles of angular radii `alpha` and `beta` share, their centres `theta` apart — the sum of
## two circular segments. Zero when they do not touch, the smaller disc's whole area when one is inside the
## other.
static func _disc_overlap(alpha: float, beta: float, theta: float) -> float:
	if theta >= alpha + beta:
		return 0.0
	if theta <= absf(alpha - beta):
		var smaller := minf(alpha, beta)
		return PI * smaller * smaller
	# Each segment: `r^2 acos(x/r) - x sqrt(r^2 - x^2)`, with `x` the half-distance from the lens's centre.
	var x := (
		alpha * alpha - beta * beta + theta * theta
	) / (2.0 * theta)
	var y := sqrt(maxf(alpha * alpha - x * x, 0.0))
	var segment_alpha := alpha * alpha * acos(clampf(x / alpha, -1.0, 1.0)) - x * y
	var other := theta - x
	var segment_beta := beta * beta * acos(clampf(other / beta, -1.0, 1.0)) - other * y
	return segment_alpha + segment_beta
