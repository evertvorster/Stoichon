class_name StoichonStarSky
extends RefCounted
## The sky's `Sky` resource and its material, and the catalogue behind both.
##
## **Nothing is drawn by that material.** The stars are objects (`StoichonCelestialDome`, one quad each) and the
## air is `air_shell.gdshader`'s — see `render/sky_stars.gdshader`, which is the empty background now. What the
## scene comes here for is `illuminance()`: the star field's own light, summed from the catalogue, which is the
## floor the whole exposure system hangs on.
##
## **Why a `Sky` and not a sphere mesh.** There is no mesh to keep centred on the camera, an infinite
## background cannot be clipped by the far plane, and `EYEDIR` is already a world-space direction —
## verified by rolling the camera, not assumed — so the `CAMERA_POSITION_WORLD - centre` subtraction the
## deleted air shell needed, against a GLSL float's ~7 significant digits, cannot arise here.

const SHADER := preload("res://addons/stoichon/render/sky_stars.gdshader")

## The catalogue is Sol calibration data — see `sky/PROVENANCE.md`. The generator for other systems
## is the next stage; when it exists, a system will name its own sky source and this constant goes.
const CATALOGUE_PATH := "res://addons/stoichon/sky/hyg_v44.stars"

var material: ShaderMaterial
var catalogue: StoichonStarCatalogue
## The Sky this owns, for the Environment. Null when the catalogue could not be loaded, in which case
## the caller should keep whatever background it had.
var sky: Sky


## Returns false if the catalogue is missing or malformed, so the caller can fall back rather than
## render a black sky and let it read as a bug.
func create() -> bool:
	catalogue = StoichonStarCatalogue.new()
	if not catalogue.load_file(CATALOGUE_PATH):
		catalogue = null
		return false

	material = ShaderMaterial.new()
	material.shader = SHADER

	sky = Sky.new()
	sky.sky_material = material
	return true


## The sky's own light, in lux — the sum of every star at or above the depth limit.
##
## This is the number the light floor comes from: in empty space it is the only light there is, so an
## exposure set for it IS the dark-adapted eye. Computed from the catalogue rather than authored, so
## it cannot drift from the sky it describes. The whole naked-eye sky comes to ~2e-4 lux, which is
## the measured figure the calibration was checked against.
func illuminance(limit_magnitude: float = 6.5) -> float:
	if catalogue == null:
		return 0.0
	# ponytail: a full scan of 119,613 stars, and it runs once — not per frame, and not per pixel.
	# If it ever needs to be live, the catalogue's cell table is already the index for it.
	var total := 0.0
	var image := catalogue.stars_texture.get_image()
	var width := image.get_width()
	for i in catalogue.count:
		var mag := image.get_pixel(i % width, i / width).a
		if mag <= limit_magnitude:
			total += 2.54e-6 * pow(10.0, -0.4 * mag)
	return total
