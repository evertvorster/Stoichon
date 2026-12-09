// Stoichon's sky: the **empty background**, in linear HDR.
//
// Godot 4 sky host: a ShaderMaterial on a Sky resource with background_mode = BG_SKY. Returns linear HDR and
// nothing else — the Environment tone maps the whole frame, and the exposure scales this like every other
// value, which is right: a star field is black where there are no stars.
//
// **Nothing is drawn here, and that is the whole of it.**
//
// The **stars** are objects now (`celestial/shaders/catalog_star.gdshader`, one quad each, in
// `StoichonCelestialDome`) because a per-pixel cell search makes the pixel the unit — and a star on a cell
// boundary is then visited by some of the pixels that should carry it and not others, which reads as stars
// dimming and a few vanishing as the camera turns.
//
// The **air** is `atmosphere/air_shell.gdshader`'s. Between 2026-11-01 and 2026-11-02 this shader drew the far
// half of every column, on the argument that a sky is drawn behind all geometry and so a cloud on a mesh would
// composite over it correctly; it did, and it also put the air in front of every body the rasteriser drew,
// because the half a sky owns can never be drawn in front of anything — Luna came out black against a glowing
// sky. A transcription of that integral stayed here for five more weeks with no way to run it (the switch was
// turned off unconditionally every frame, and the only writer had no caller); it was deleted on 2026-12-09
// rather than left as a second live-looking copy of a law that has one home.
//
// **Why the file still exists, and why it keeps existing.** The environment's `background_mode` is `BG_SKY` from the
// moment the scene builds, so the slot holds something: this, until `StoichonCelestialDome` replaces it with its own
// sky, and this if the dome could not be built at all. `BG_COLOR` black
// would draw exactly the same picture wherever that happens, so deleting this shader would buy one file and cost a
// test rewritten to describe a different fallback — not a trade worth making, and not a defect. **Kept deliberately on
// 2026-12-09**, and this paragraph is here so the next lean pass does not file it again.
//
// LICENCE: GPL-3.0-or-later. The star DATA this module reads is CC BY-SA 4.0 — see `sky/PROVENANCE.md`.
shader_type sky;

void sky() {
	COLOR = vec3(0.0);
}
