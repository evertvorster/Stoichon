class_name StoichonFog
extends RefCounted
## **The fog: a medium at the eye, and the only thing the atmosphere pass still draws.**
##
## Evert, 2026-10-21, on what it is for: *"We are approximating based on the refined texture, and scaling based
## on distance between the top and the bottom of the cloud layer."* Two numbers, neither invented — the deck's
## own map read **at the camera** for how cloudy this patch is, and the camera's altitude through the layer's own
## thickness for how much of it is in front of you. Full at the base, nothing at the top, so the ramp's ends are
## geometry.
##
## **Why it belongs over the whole view and not inside the air shell**: the fog is what the camera is *sitting
## in*, not a segment on a ray. The shell marches per pixel and is clipped by depth; a veil at the eye is not,
## and that distinction is the one that made returning early on empty depth wrong on 2026-11-01 — it removed the
## fog from every pixel of sky, which is most of the frame when you are inside a band.
##
## **It owns the pass and the gate that decides whether the pass is dispatched at all**, which is the same
## question `StoichonAir.gate` answers for the shells: nothing to draw costs nothing. `main.gd` adds `pass` to
## the compositor and calls `update` once a frame with the frame's air; it does not know what a uniform is.

## The `CompositorEffect` that draws it — `pass` is a GDScript keyword, so it is `effect`. Registered
## **before** the exposure pass, so the metre weighs the veil.
var effect := StoichonAtmospherePass.new()

## **How opaque the map's relative reading means** — the fog's only free number, hot from `fog.gain`. Everything
## else is a consequence: the amount is the cloud map's reading at the camera, and the ramp is full at the deck's
## base and zero at its top because those are where the geometry puts them.
var gain := 2.0:
	set(value):
		gain = value
		effect.fog_gain = value

## What the last frame did, in words — and, behind `--debug`, **said once per change**. A pass that was never
## dispatched, a pass that was armed and drew nothing, and a pass that is working read identically in a picture;
## this is the line that tells them apart, and it carries the numbers that decided it plus the pass's own frame
## count, which stays zero if the effect never ran at all.
## **Said when the ANSWER changes, not when the metres do.** The status carries the eye's altitude, which moves
## every frame — so a setter that compared the whole string printed once per frame for a whole flight, which is
## not a diagnostic, it is a flood. The kind is the first clause, and that is what is compared.
var status := "idle":
	set(value):
		if value == status:
			return
		var was := status.get_slice(" — ", 0)
		status = value
		if value.get_slice(" — ", 0) != was:
			StoichonDebug.say("FOG: " + value)


## **Once a frame**: what the eye is inside, and whether it is worth a dispatch.
##
## **`blend = 1`**: the pass's composite weight is its only remaining dial, and the march it used to scale is
## deleted code. Zero means "do not draw", which is what every early return below hands it.
func update(camera: Camera3D, system: StoichonSystemScene, observer: Vector3) -> void:
	if camera == null:
		status = "no camera"
		return
	if gain <= 0.0 or not bool(StoichonSettings.get_value("render.atmosphere_volume")):
		status = "off"
		clear(camera)
		return
	var air := system.air_for_eye(observer)
	if air.is_empty():
		status = "no air under the eye"
		clear(camera)
		return
	var deck: Dictionary = air.get("deck", {})
	if deck.is_empty():
		status = "not inside a deck"
		clear(camera)
		return
	# **Above the deck's top there is no fog, and the pass should not be dispatched to discover that.** The ramp is
	# full at the base and zero at the top, so a camera above it draws nothing; the pass still built a uniform set
	# and ran a full-frame dispatch every frame to composite an identity. Measured 2026-11-03 in flight: `blend=1.0
	# deck_weight=0.00`.
	var top_radius := float(deck.get("top_radius", 0.0))
	if top_radius <= 0.0 or observer.distance_to(air["centre"]) >= top_radius:
		status = "above the deck"
		clear(camera)
		return
	effect.prepare(
		camera, air["centre"], float(air["planet_radius"]), float(air["atmosphere_radius"]),
		air["sun_direction"], air["air"], 1.0, deck
	)
	var top := float(deck.get("top_radius", 0.0))
	var base := float(deck.get("base_radius", 0.0))
	status = "fogging %s — eye %.0f m up a %.0f m deck, threshold %.3f, gain %.2f, pass frames %d" % [
		air["body"].name, observer.distance_to(air["centre"]) - base,
		top - base, float(deck.get("threshold", 0.0)), gain, effect.frames
	]


## **Tell the pass to draw nothing**, which is `blend = 0`: it returns before it builds a pipeline or a uniform
## set, so a frame at a body with no deck, or with the fog switched off, costs nothing at all.
func clear(camera: Camera3D) -> void:
	if camera == null:
		return
	effect.prepare(camera, Vector3.ZERO, 0.0, 0.0, Vector3.UP, {}, 0.0)
