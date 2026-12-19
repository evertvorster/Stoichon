# Stoichon Engine API

> **This file documents the engine as it is.** Only interfaces that exist in the code are listed
> here. Design, planning and bug-hunting notes live in the project notes (Obsidian,
> `Notes/Projects/Programming/Stoichon/`) — not in this repo.

**One row per section, in file order.** A section is a subsystem; a subsystem's *why* is in the vault, and
that is what `Notes/Projects/Programming/Stoichon/Where to read.md` maps.

| Section | What is in it |
|---|---|
| [The addon](#the-addon) | `plugin.cfg`/`plugin.gd`, and why nothing depends on the plugin being on |
| [Where a feature lives](#where-a-feature-lives) | the file map: what each feature is made of, what is derivation and must not move, and where the wiring is |
| [Update rule](#update-rule) | this file changes in the same commit as the interface, and an on-disk format is interface |
| [Coordinate frames](#coordinate-frames) | `StoichonFrame`, the one-way transition rules, the frame tree |
| [Travel unit](#travel-unit) | speed derived from the distance to the nearest body, and the motion it is carried by |
| [Solar system](#solar-system) | content, the built scene, the derivation, Kepler, populations, rings, the LOD walk |
| [Lighting](#lighting) | the star as a physical light, the exposure window, the frame metre |
| [Render layers](#render-layers) | the transparent stack's declared priority order, then what a body looks like |
| [Navigation](#navigation) | the marker overlay, the band, the strip's groups |
| [Settings](#settings) | the registry, the file on disk, the store, the display and its three sizes |
| [Screens](#screens) | the chrome every full-screen modal shares, actions, bindings, devices, the dialogs |
| [Only names are editable](#only-names-are-editable) | what a player may type, and which button commits it |
| [`StoichonPlayer`](#stoichonplayer) | the player's own state and what a save holds |
| [Save and load](#save-and-load) | git-backed saves, histories, the session, the two clocks, locations |
| [The game](#the-game) | what `game/` adds: input, the camera, the screens, the readout |
| [Tests](#tests) | the headless suite, the shader check, the screenshot rig |
| [See also](#see-also) | where the rest of the documentation is |

## The addon

`addons/stoichon/plugin.cfg` and `plugin.gd` are the Godot plugin entry point, so Godot can enable
the addon in the editor. The engine's classes are global by `class_name`, so nothing in the game
depends on the plugin being switched on.

## Where a feature lives

**A feature is one place, and its boundary is a test: delete the directory and the rest still
compiles and runs, with that feature absent.** The air and the clouds are the first feature that took
that shape — `atmosphere/` holds their machinery and their drawing since 2026-11-30 — and the reason it
did not, before, is that the shell-and-deck version could not say where it ended: removing it touched
**45 files and 6,603 lines**, with the drawing split across four directories and the wiring in
`system_scene.gd`.

**What came out, and what did not.** The machines that were not the scene's left it: the patch pipeline
(`StoichonScenePatches`), the air, the decks and the rings (`StoichonSceneRings`), and with them
1,300 of the hub's 2,906 lines. **The rest stays, and that is settled** — Evert, 2026-11-30, on extracting
orbits and the presentation getters as well: *"I wonder if there is any point in bringing those out."* A
`Scene` that is a facade plus the things that genuinely are the scene is the goal; a scene dissolved into
fourteen machines that each hold a reference to the others is not. Placement, the observer's frames, the
star's light, the derived public queries and the presentation getters are the scene's own answers, and
they stay with it.

**Two things are not features and must not move into one.** The **derivation** (`system/model/`) is
content in and numbers out — no nodes, no shader that draws — which is what makes it testable
headlessly, and what lets the surface, the lighting and the framing read the air without importing a
renderer. The **tessellation** (`render/icosphere.gd`, `patches.gd`, `lod.gd`) is borrowed by every
feature: a cloud deck IS the ground's own patch array scaled to its level, and that identity is
deliberate. Everything else is a feature, and the folder it lives in is its own.

| feature | the files it is |
|---|---|
| **the air and the clouds** | content `content/{atmosphere,clouds,cloud_layer}.gd` · derivation `model/{atmosphere_model,cloud_model,cloud_band,cloud_field,cloud_gpu,cloud_maps}.gd` · **the air** `atmosphere/air.gd` (`StoichonAir`: derive, shell, publish, gate, frame) · **the decks** `atmosphere/decks.gd` (`StoichonDeckStack`: the stack's build, the map cache, the per-frame publish and the near-deck query) · **the near regime** `atmosphere/cloud_volume.gd` (`StoichonCloudVolume`: one prism per slab, the 3D detail's two knobs, and the gate — `near_range`, because above it the deck is still drawing that cloud) · drawing `atmosphere/{air_shell,body_deck,cloud_volume}.gdshader`, with `render/{cloud_coverage,deck_shadow}.gdshaderinc` staying in `render/` because the ground and the sea include them · state on the body: `air`, `sky_top`, `air_shell`, `air_shell_material`, `decks`, `Deck`, `Deck.volume` · switches `render.atmosphere_volume`, `render.cloud_decks` |
| **the ground** | `render/{body_surface,body_ocean,body_interior}.gdshader`, `render/body_renderer.gd` · derivation `model/{surface_model,surface_field,quantiles}.gd` · the field in GLSL `model/surface_field.gdshaderinc` (the bake, the vertex heights and the fragment shader all compile it) · the GPU half `model/surface_gpu.gd` (`StoichonSurfaceGpu`: the measurement bake and the vertex heights) · the displacement stage in `system/scene_patches.gd` (`_begin_publish` → heights → `_displace` → publish) · state on the body: `surface_plan`, `surface_sea_level`, `surface_quantiles` |
| **a ring** | the machine `system/scene_rings.gd` (`StoichonSceneRings`: the bands, their rock managers, the belts) · derivation `system/ring_model.gd`, `system/particle_cloud.gd` · drawing `render/ring_view.gd`, `render/shaders/{ring_sheet,ring_splats}.gdshader` · the frame call is `StoichonSystemScene.update_rings`, a one-line delegate that supplies the star, the light and the material table |
| **the star field** | `sky/{star_catalogue,star_sky}.gd`, `celestial/` (the dome and the deep-sky bands), `render/sky_stars.gdshader` |
| **the hub** | `system_scene.gd` — 2,906 lines on 2026-11-30, **1,606 after the split**. It is the scene: content into frames and nodes, placement and orbits, the observer's frames, the star's light, the derived public queries (`conditions_at`, `air_for_eye`, `sky_reach`, `body_luminance`) and the presentation getters. It calls every feature above and owns none of their machinery — a feature's diff lands here only when its *build order* or its inputs change |
| **not brought out, and settled** | placement and orbits (`_place_bodies`, `_position_of`, `_phase_offset`, `add_body`, `_add_orbital_frame`, 138 lines), the observer's frame placement, and the presentation getters. They are the scene's own answers rather than a mechanism that could be handed to a caller. A `rings/` directory is the same call: `ring_model`, `particle_cloud`, `ring_view` and the two shaders move together with `StoichonSceneRings` when the ring is next touched, not before |
| **the tessellation's machine** | `system/scene_patches.gd` — `StoichonScenePatches`: the walk, the rebuild, the publish and the tree's counts. 660 lines that share nothing with the rest of the scene but a body's own patch members, moved out of the hub on 2026-11-30 |

**The air's and the clouds' files are not only theirs, and that is a dependency rather than a slip.**
`cloud_coverage.gdshaderinc` and `deck_shadow.gdshaderinc` are included by `body_surface.gdshader` and
`body_ocean.gdshader`, because a cloud's shadow is the *image* of the same cloud: the ground's own
light is decided by the clouds' field and optical depth. `noise.gdshaderinc` is shared the same way,
between the ground's field and the clouds'. And `body_renderer.gd` builds the deck's and the air's
materials (`deck_material`, and `air_shell_material` for the shell) — the same file the ground's own
material comes from. So "the air is one directory" is true only once the shadow and the materials go
with it; until then the binding is real, and it belongs in this map rather than hidden by a folder.

## Update rule

When a public interface is added or changed, update this file in the same commit. On-disk data
format versions are part of the public interface.

## Coordinate frames

`addons/stoichon/coordinate/` — compartmentalised coordinate spaces and the threshold rules that
move things between them. See the project notes for *why*.

All frames use metres. There is no unit scaling between frames: an AU-scale system frame and a
metre-scale surface frame differ only in how far their children sit from the origin.

### `StoichonFrame` — `Node3D`

A coordinate space with its own local origin. A frame's own transform is its origin and
orientation expressed in its *parent* frame, so the frame chain is the chain of coordinate spaces
and a frame's children are what lives in that space.

| Member | |
|---|---|
| `kind: Kind` | `SPACE`, `ORBITAL`, `ATMOSPHERE`, `SURFACE`, `INTERIOR` |
| `travel_length_min`, `travel_length_max: float` | the band of local lengths this frame spans, in metres — see the travel unit below |
| `to_frame_position(outer_position) -> Vector3` | a position in the outermost space, expressed in this frame |
| `to_outer_position(frame_position) -> Vector3` | the inverse |

### `StoichonTransitionRule` — `RefCounted`

A distance threshold that moves an observer between two frames. Rules are one-way and
single-shot: an `ENTER` rule fires when the observer reaches its threshold altitude *and* is in
`from_frame`. Returning is a separate `EXIT` rule with its own threshold, so hysteresis is data
rather than a special case.

```gdscript
StoichonTransitionRule.new(from_frame, to_frame, reference, reference_radius, altitude, direction)
```

| Member | |
|---|---|
| `from_frame`, `to_frame: StoichonFrame` | |
| `reference: Node3D` | body the altitude is measured from |
| `reference_radius: float` | its radius, in metres |
| `altitude: float` | threshold above that surface, in metres |
| `direction: Direction` | `ENTER` (fires at or below) or `EXIT` (at or above) |
| `altitude_of(outer_position) -> float` | metres above the reference surface; negative inside |
| `matches(outer_position) -> bool` | whether this rule wants a switch right now |

### `StoichonFrameTree` — `Node3D`

Owns the rules and moves an observer between frames as it crosses thresholds.

| Member | |
|---|---|
| `observer: Node3D` | the node whose frame membership is tracked |
| `automatic: bool` | evaluate on every physics tick (default `true`) |
| `active_frame: StoichonFrame` | read-only in practice; set via `enter_frame()` |
| `frame_changed(observer, from_frame, to_frame)` | emitted after a switch |
| `add_rule(rule) -> void` | |
| `enter_frame(frame) -> void` | move the observer into a frame without consulting rules (initial placement) |
| `evaluate() -> void` | switch frames if a threshold has been crossed; safe to call every tick |
| `discard(frame) -> void` | **let a frame that exists at runtime go**: drop it from the registry, take its rules with it, and if the observer was standing in it put them in the nearest *enclosing* frame, keeping the global transform. A population's rock is built and freed as the ship moves, so its `orbital` frame is created and discarded in flight |

A switch is a `reparent()` that preserves the observer's pose, so the observer does not move when
its coordinate space changes.

## Travel unit

`addons/stoichon/travel/` — how fast you move, given how close the nearest significant
thing is. Speed is never stored on the ship; motion is expressed in units of the local
neighbourhood, so travelling fast in the void and slowly near a planet or a base falls out
of the unit rather than being imposed on top of a flight model.

### `StoichonScaleBody` — `RefCounted`

Something whose proximity sets the travel unit. Which bodies count as significant is content's
decision — and **a fragment of an asteroid population counts from the moment it exists**, which
reverses the older rule here (*"a pebble should not slow you down"*): in an empty belt a rock is the
only thing there is, and slowing down is how you arrive somewhere instead of passing through it.

```gdscript
StoichonScaleBody.new(node: Node3D, radius: float)
```

| Member | |
|---|---|
| `node: Node3D` | the body's origin, or **null** for something with no node at all |
| `position: Vector3`, `name: String` | where it is and what it is called **when `node` is null** — a fragment is arithmetic, not a node |
| `velocity: Vector3` | **how fast it is moving in the system frame, and therefore what a ship near it inherits.** The ship's velocity is relative to the body it is nearest, so this is what makes a moving target reachable at all. Zero is correct for anything that stands still — everything but a fragment at present. Fill it where the body is moved, in the same tick |
| `radius: float` | metres — the datum: a body's radius, or a gas giant's 1-bar level |
| `floor_radius: float` | **the radius the ship cannot go inside.** `radius` for a body with a ground; for a body with no ground it is the base of the **deepest modelled cloud deck** (Jupiter's water deck, 43 km below the datum), set by `StoichonSystemScene._build_body` from the stack the model placed — the 1-bar datum is a reporting level, not a floor. Read by the flight constraint (`game/flight_controller.gd::_constrain_to_surface`) |
| `solid: bool` | **whether flying into it stops the ship.** A scale body sets the local unit either way — that is what makes a rock slow the ship as it is approached — but not everything is worth colliding with. A population's rock is the case: it sets the unit so the ship can crawl up to one, and there is no physics yet. Evert, 2026-11-15: *"I told you many times we are not doing physics yet, so no collisions."* |
| `surface_distance_to(position) -> float` | distance to the *surface*, never negative — the cheap comparison the proximity scan uses |
| `surface_distance_mesh(position) -> float` | distance to the nearest *vertex* of a body's own mesh; the sphere when there is no mesh to ask — **signed below the datum**, so a body with no ground reads its altitude below the 1-bar level (negative) down to its floor |

### `StoichonProximity` — `RefCounted` (static)

| Member | |
|---|---|
| `nearest_body(position, bodies) -> StoichonScaleBody` | nearest, or `null` |
| `nearest_surface_distance(position, bodies) -> float` | or `INF` when nothing is near enough to matter |

### `StoichonTravelScale` — `RefCounted` (static)

| Member | |
|---|---|
| `TRAVERSE_SECONDS: float` | seconds to cross the local neighbourhood at full throttle |
| `local_length(distance, length_min, length_max) -> float` | the local neighbourhood, in metres, held within the frame's band; `INF` reads as the largest scale, never zero |
| `speed_for(throttle, distance, length_min, length_max, traverse_seconds) -> float` | m/s for a throttle in [0, 1] |
| `carried_step(reference_velocity, closing_velocity, delta) -> Vector3` | **where the ship is one step later: carried by whatever it is nearest, plus its own closing speed** |

Speed is *derived*, never integrated: there is no speed to desync and no way to arrive too
fast, because the limit falls with the remaining distance by construction.

**Velocity is relative to the reference body, and the reference is whatever is nearest** — Evert,
2026-11-14: *"At launch, it inherits the movement of Earth... then as it travels to an asteroid, it
matches the movement of the asteroid."* A ship in flight is carried by the thing it is nearest, so the
distance the unit is derived from behaves as if that thing stood still and the approach arrives
exponentially, whether the target orbits at 18.8 km/s or not at all. Crossing from one reference to
another simply changes whose motion is inherited, and at the speeds travelled between planets the change
is invisible — so nothing about it is shown.

**Without the carried term the whole model only works in a frozen world.** A fragment at 2.5 AU orbits
at 18.8 km/s, faster than `distance / 10` below 188 km, so the ship stalled there and could reach
nothing that moved. That was the first flight's report (2026-11-14) and `tests/test_travel_scale.gd`
now drives the real integration both ways: the carried ship arrives, the uncarried one stalls at
**188 km** — the number the arithmetic predicts.

## Solar system

`addons/stoichon/system/` — a solar system loaded from data, and the scene it builds, plus the
**content classes** ([code]content/[/code]) the derivation will read. **Content, not engine:** the
file says what exists; the engine builds the frames, geometry, scale bodies and transition rules
from it. A different system file should not require engine changes.

### System **content** — `content/`

The authored shape the derivation reads and the generator will emit: Godot **Resources**, saved as
`.tres`. **One format, not two** — this replaced a JSON system file on 2026-10-13, and there is no
converter and no second dialect.

A body that is not `landable` gets geometry and a scale body but no frames — something to fly past
or into, not somewhere to go. `significant` is whether it is worth marking on screen: a body can be
worth flying to without being worth a label, and every rock in a belt is the latter.

| Class | |
|---|---|
| `StoichonSolarSystem` | `content/solar_system.gd` — the system: `content_version` (**an authored floor**; the scene derives the real revision — see `content_version()`), `epoch`, `age` (years since formation, **one number for the whole system** — every body shares the star's age; **zero means unknown**, and a system with no age has no crater record; authored for Sol, and a generator will derive it from the star), `framing`, `start_body_id`, `start_altitude`, `start_direction`, `start_world_time`, `bodies`, `populations`. `system_name()` reads the primary star's name; `validate()` returns problems as prose |
| `StoichonPopulation` | `content/population.gd` — **a swarm of small bodies that is not a body**: the asteroid belt, a ring. `id`, `display_name`, `parent_id` (empty means the primary star, so a ring is the same type with a planet as its parent), `seed_value`, `composition`, `semi_major_axis` (Vector2, metres), `inclination` (Vector2, degrees — **this is the belt's thickness**, not a per-fragment tilt), `reference_size`, `count` (**fragments at or above `reference_size`** — Sol's published figure is 1.1 million above 1 km, and the addressable count at the 10 m floor follows from `size_index`), `size_index` (cumulative `N(>D) ∝ D^-index`, Dohnanyi's 2.5), `size_floor` (**the smallest fragment that exists at all**; below it the material is dust and part of no object) and `size_ceiling`. **The band's own geometry is the content's** — `volume()` (the shell `4/3·π·sin i·(outer³ − inner³)`), `contains(local)` (inside the band, **`z` is the vertical axis**), `count_at_or_above(size)` (`N(>D) ∝ D^-index` from `count` at `reference_size`, so **the floor IS the count**) and `density()` (objects per m³ at `size_floor`). See `StoichonPopulationRocks` for the rocks themselves |
| `StoichonSystemBody` | `content/system_body.gd` — one body: `id`, `display_name`, `kind`, `parent_id`, `primary`, `radius`, `mass`, `internal_heat_flux` (**W/m2 of radiogenic and primordial heat, added to the absorbed flux before the equilibrium temperature's fourth root** — Jupiter's 5.44 against 6.25 of sunlight takes it from 102 K to 120 K; **authored, because nothing in an orbit or an atmosphere yields it**, and zero for the rocky bodies), `rotation_period`, `axial_tilt`, `layers`, `orbit`, `fixed_position`, `atmosphere`, `surface`, `clouds`, `overrides`, `landable`, `significant` |
| `StoichonLayer` | `content/layer.gd` — `layer_name`, `radius` (outer boundary), `composition` |
| `StoichonOrbit` | `content/orbit.gd` — the six Keplerian elements, degrees. **`mean_anomaly_at_epoch = 0.0` means "derive it"**, the same convention `mass = 0.0` uses: the phase comes from the body's own address (a shift of one turn's fraction of the period), so a whole planet's moons are not on one straight line out of it and nothing is authored. The planets keep their real J2000 values, which is why the shift is conditional on the authored value being zero |
| `StoichonAtmosphere` | `content/atmosphere.gd` — `surface_pressure`, `species`, `variable_species`, and the two **dynamics** inputs `StoichonCloudModel` cannot derive: `atmospheric_rotation_period` (seconds; **0 = the air turns with the body**, which is what `rotation_period` is then used for — Venus's air superrotates in ~4 days against a 243-day rotation, a factor of **61**) and `wind_speed` (**the velocity scale the band and eddy laws use**, m/s; **0 = not known**, and the model returns `UNKNOWN` rather than a verdict from a guessed wind) |
| `StoichonSurface` | `content/surface.gd` — `coverage` |
| `StoichonClouds` | `content/clouds.gd` — `fraction`, `albedo`, `color`, `opacity`, and `layers` of `StoichonCloudLayer` (`species`, `coverage`, `albedo`, `color`, `opacity`, `optical_depth`, `solid_form` on the species, and **`haze`** — a diffuse veil with no condensation level of its own, placed at the top of the stack and drawn from the white texel with a broad latitude envelope; Jupiter's broad white zones are one, 2026-11-03). `is_haze(index)` is the accessor. **Authored for now, derived later.** On the body rather than in the atmosphere, because a gas giant's visible surface *is* its cloud deck — the deck is what a body *looks like*, not a property of its air, and the giants **do** carry atmospheres (four of them, 101,325 Pa each). **Nothing draws a deck at present, and the render method is being re-thought.** A deck was drawn twice and removed twice: first for standing `radius * 1.012` above the surface (76 km at Earth), which made it the outermost silhouette of every body, and again (`688005c`) because the **shape** was wrong — a shell carries no thickness, so it gives neither parallax within the deck nor a silver lining, and a 2D field over a sphere stretches without bound at grazing angles. The content stays and is still read: `bond_albedo` needs `fraction` and `albedo`, and `color` is what a body with no surface coverage is drawn in |
| `StoichonBodyOverrides` | `content/overrides.gd` — pinned derived values |
| `StoichonFraming` | `content/framing.gd` — the travel bands and thresholds |
| `StoichonMaterialTable`, `StoichonSpecies` | `content/material_table.gd`, `content/species.gd` — the substances compositions name. `rayleigh`, `formed_from` (the reactants this species is **made from**, empty for an ordinary gas — see `condensation_levels`), **`solid_form`** (the `species_name` this gas **freezes into**, or empty where no solid phase is modelled here — stated rather than suffix-derived, because `water_vapour`'s sibling is `water_ice` and not `water_vapour_ice`; it is what gives Earth an ice deck at the top of its column), **`condensation_temperature`, which is the 1-ATMOSPHERE VAPOUR-PRESSURE REFERENCE** (the normal boiling point for a liquid, the sublimation point for a solid with no liquid phase at 1 atm — **not** a melting or triple point, which is what the table held for water until 2026-10-16 and which made its dew point 60 K too low), `latent_heat` (**J/mol**, what converts that 1-atm reference into a condensation temperature at the species' own partial pressure; **zero means not known**, and the 1-atm value is then used unchanged), `heat_capacity` (J/(kg·K)) and `greenhouse` (the grey infrared mass-absorption coefficient, or an explicit zero for a gas transparent in the infrared) are populated for every gas the authored atmospheres use **except water vapour's and ammonia's `rayleigh`**; `materials.tres` records where each number came from. **`melting_temperature`** (K) and **`triple_point_pressure`** (Pa) complete a phase: solid below the melting point, liquid between it and the 1-atm reference above, gas beyond — and **no liquid at all below the triple point**, which is why Mars has no liquid CO2 at 636 Pa whatever its temperature. Both are `0.0` where not known, and `StoichonSurfaceModel.phase_of()` then answers `UNKNOWN` rather than guessing. **The bulk water entries (`ocean`, `ice_cap`, `water_ice`) carried water's *triple point* as their 1-atm reference until 2026-10-19**, which is a different quantity; they now carry 373.15 like `water_vapour`, and `tests/test_surface.gd` asserts all four agree |

Data files: `addons/stoichon/system/content/materials.tres` (the material table; ships with the
engine) and `systems/sol.tres` (Sol — the **development and calibration** system, not shipped
content, since every system in the game is generated).

**Conventions.** SI units; angles in degrees. A layer's `radius` is its **outer boundary**, so a
thickness cannot contradict it. `rotation_period` is never negative and **retrograde is
`axial_tilt > 90`** (Venus 177.4, Uranus 97.77) — one place for the direction. `mass` is authored
for stars **and gas giants** (a constant-density layer model cannot represent a self-gravitating
body or a compressed envelope) and derived from the layers for everything else; 0.0 means derive. A
body with no `orbit` is fixed, so "orbiting *and* fixed" cannot happen rather than being rejected.

**`validate()`** reports fraction sums that are not 1 (skipping `variable_species`, which are
reference values for condensables), layer boundaries that do not ascend with the outermost equal to
the body radius, layer or surface fractions that are empty where they are required, a body that is
its own parent, a parent that is not in the system, a moon of a star, a parent chain that is a
cycle, a negative rotation period, an axial tilt outside `[0, 180]`, and for each **population** a band that is empty or runs backwards, a band that starts inside the body it orbits, an inclination outside `[0, 90]` or backwards, no fragments, a size range that is empty or upside down, and a composition that does not sum to 1. It reports rather than
corrects: a silently repaired world is a wrong world nobody notices.

A body with **no `orbit` does not move** — it stands at its `fixed_position` — and that is a
perfectly good arrangement (a station, or a hand-placed placeholder such as every body in the
playground), not an error. The primary star is the exception: it is the centre of the system and
must not orbit anything.

### `StoichonSceneBody` — `RefCounted`

One body's **built** half: the content it came from, and the nodes it was built into. The content
lives in `StoichonSystemBody`; a resource is cached and shared, so the nodes live here instead.

| Member | |
|---|---|
| `content: StoichonSystemBody` | the authored body this was built from |
| `id`, `name`, `kind: String` | |
| `radius: float` | metres |
| `position: Vector3` | in the system frame — fixed, or solved from the orbit |
| `color: Color`, `landable: bool`, `significant: bool` | |
| `parent_id: String`, `fixed_position: Vector3`, `orbit: StoichonOrbit` | |
| `node: Node3D`, `mesh: MeshInstance3D` | built |
| `decks: Array[Deck]` | **the cloud stack**, one deck per layer the model places a level for, highest first. Each is a `MeshInstance3D` on the body's own patch mesh, scaled to `radius + base + thickness`, with its own material, map and field seed; `Deck` carries the level, the two altitudes it was built from, the coverage and albedo the ramp gain is fitted to, and the width of the map currently published. Empty for a body with no air, no authored deck, or no condensable that forms a `LEVEL` |
| `point: MeshInstance3D` | the **point of light** this body becomes once it is too small to be a disc: a camera-facing quad sized to the disc it would have had and coloured by its radiance. Hidden while the body is drawn as geometry |
| `sky_top: float` | **how tall this body's air is**, metres — derived from the air's own scale height, floored by `StoichonFraming.atmosphere_altitude`. **Nothing draws from it**: the shell that used to is gone and the march that will draw the air is not written. The camera's far plane reads it (`sky_reach()`); zero for a body with no air |
| `atmosphere`, `surface: StoichonFrame` | built when landable, null otherwise |
| `scale_body: StoichonScaleBody` | built |
| `removals: Array` | **the chunks taken out of a body**, `[centre: Vector3, reach: float]` in body radii. The shape is the seed plus this list, so mining is state and not a mesh: `StoichonIrregularBody.build` rebuilds the geometry from it and `radius_at` follows the new surface. Empty until mining exists — the generator takes it now so the day it lands is not a rewrite of every caller |
| `irregular: bool` | **drawn by `StoichonIrregularBody` instead of the planet path**, because its radius is below the potato radius. Set once at build and never cleared; it is what keeps `update_lod` from asking for a patch walk for a body whose mesh is generated and final |
| `static_triangles: int` | the triangles its own static mesh draws, counted from that mesh at build — a body with no walk has nothing else to count |
| `static from_content(content) -> StoichonSceneBody` | |
| `static color_of(content, materials) -> Color` | what content pinned, or `StoichonSurfaceModel.color` — the derivation, not a placeholder |
| `orbits() -> bool` | |

### `StoichonIrregularBody` — `RefCounted` (static)

**A body that was never rounded by its own gravity** — a rock, not a small planet. Evert, 2026-11-08:
*"I think what went wrong is that we tried to re-use planets mechanism, and these smaller bodies are
something fundamentally different"*, and *"I want non-planets to have a differently shaped mesh, not
planet-shaped at all."*

This is a **second builder, not a mode of the first**. What it makes shares nothing with the planet
path: one static mesh generated from an implicit field (`StoichonBlobShape`), one matte colour from
what the body is made of, no field, no patch walk, no decks, no air, no sea, no interior, no culling,
and nothing that is re-derived as the eye moves. `StoichonSystemScene._build_body` dispatches on it and
returns, so no code below ever sees such a body; `update_lod` gives it a point of light past the tier
and otherwise leaves it alone.

| Member | |
|---|---|
| `static rounding_radius(content, materials) -> float` | **how big a body of THIS material has to be before its own gravity rounds it** — `R = sqrt(3·strength / (2·π·G·ρ²))`, from the central pressure of a uniform sphere against the material's yield strength. **Derived, because one constant cannot be right for both**: ice (2 MPa) rounds at 130 km and rock (100 MPa) at 384 km, which is why Mimas at 198 km is a sphere and Amalthea at 83 km is a lump. The strength is the largest solid share's (`StoichonSpecies.strength`); `POTATO_RADIUS` 300 km is only the fallback for a material that states none, and the boundary is a band rather than a number |
| `static is_irregular(body, materials) -> bool` | that radius against the body's own, with a star excluded by name (a star's mesh is its photosphere, not a ground) |
| `static build(parent, body) -> void` | **places** the body and nothing more: node, material, a point of light, and a sphere for the travel unit. **Nothing is extracted here** — a small moon is built when it is placed and shaped when the eye is close enough to resolve it |
| `static request(body) -> void` | asks the worker pool for the extraction, once, capturing the values rather than reading members on the worker, so a removal that lands meanwhile cannot change a shape already described |
| `static poll(body) -> void` | publishes a finished extraction **on the main thread** (`add_surface_from_arrays` reaches the `RenderingServer`), and with it the altitude datum — the vertex bin the mesh needs |
| `static irregularity(body, materials) -> float` | **how irregular a body is drawn, 0 to 1** — how far it sits below its own rounding radius. Both the off-centre balls and the fractal relief scale with it, so a body near the threshold is a slightly lumpy sphere and one far below it is a rock; a misclassified body then costs relief rather than a wrong shape. Set at build and kept on the body, because the extraction and the altitude datum must use the same number |
| `RESOLVE_PIXELS` | `StoichonLod.POINT_TIER_PREPARE` — **half the point tier** (2 px against `POINT_TIER_SCREEN_RADIUS` 4), the shared law: the work starts while the body is still a splat and is finished before the handover. Until then the body is its own point of light, never a hole |
| `static material_for(body) -> StandardMaterial3D` | full roughness, no specular — a regolith scatters, and a smooth untextured body given a planet's material reads as glass. Lit by the scene's own `DirectionalLight3D` |
| `static show_wireframe(body, wire) -> void` | **the debug view's mesh, swapped not dressed.** A wireframe in this engine is a `PRIMITIVE_LINES` mesh the walk builds, so a body with no walk had none at all; this builds the line mesh from the same grid on first use, keeps it, and restores the solid one when the view turns off |

**Roughness and mining, both in the field** (`StoichonBlobShape`): `ROUGHNESS` subtracts fractal noise from the field, so relief is a function of POSITION — re-extracting at another resolution or after a chunk is taken gives the same rock, not a different one. `removals` cuts the field (`max(field, reach - distance)`), so a mined body is the seed plus a list of holes and the save carries the holes rather than a mesh.

**The datum is still the sphere** (`StoichonScaleBody` answers altitude from `body.radius`), so on a
lump the altitude is wrong by up to the lump's height. `StoichonBlobShape.radius_at` is the shape's
own datum and it belongs with landing rather than with placing.

### `StoichonPopulationRocks` — `RefCounted`

**The rocks a population has — built once, at fixed positions, and never changed again.** This replaces
the flow of invented fragments as the belt's source. Evert, 2026-11-23: *"maybe we can select a floor size
so we end up with around 300,000 to 1,000,000 objects. We can then just instantiate them, and track the
closest one to the player ... The mechanism of spawning in stuff seems broken."*

**The count is the floor.** `N(>D)` falls as `D^-size_index`, so a floor of 1 km gives Sol 1.1 million rocks
4.9 million km apart, and 3 km gives 70 thousand 12 million km apart. There is no second, invented
population below the floor: a rock that is nearest is nearest until the ship flies past it, and coming back
to a place gives the same rocks.

**Positions are in the parent body's frame**, so a caller adds the parent's position. Nothing moves (S8) — the orbit a rock will take is not stored, because nothing reads
it.

| Member | |
|---|---|
| `static of(population) -> StoichonPopulationRocks` | build the set: `population.count` rocks, uniform by volume in the band, diameters from the power law, ids from the index |
| `count() -> int` | how many |
| `position_of(rock) -> Vector3` | parent-frame position |
| `diameter_of(rock) -> float` | metres |
| `designation_of(rock) -> String` | `A-000001` — from the index, so the same build gives the same rock the same name, and `StoichonFragmentBodies` seeds its shape from it |
| `nearest(local, reach = INF) -> int` | the nearest rock, or `-1` when there is none within `reach` |
| `nearest_n(local, n, reach = INF) -> Array[int]` | the nearest `n`, nearest first — the travel unit reads the first and the HUD the rest |
| `pieces(parent_position, which) -> Array[Dictionary]` | the chosen rocks as `{id, position, diameter}` — the shape `StoichonFragmentBodies` takes |
| `const NOMINAL_PER_CELL` | 12 — the cell edge is derived from the density so a cell holds this many |

**The query is a voxel grid, not `StoichonParticleCloud`'s radius/bearing walk.** A ring is a flat sheet
with a bearing structure; a belt is a thick shell, and a third dimension would make that two orderings into
three. **Both stops are exact**: every rock in a cell at Chebyshev distance `k` from the query's own cell is
at least `(k − 1)` cells away, so a shell whose lower bound is already worse than the worst rock kept cannot
improve the answer. `reach` bounds the answer as well as the walk, so a caller outside the belt does not pay
for a scan of the whole grid.

**The band's vertical axis is `z`** — `in_band` and `volume_of` both say so. A builder that puts the height
in `y` produces rocks outside the band's own test, which is how that was found.

`Best` is an inner class: the `n` best kept in order, and the shape that lets the shell walk write into one
accumulator (GDScript has no out-parameters, and a lambda captures by value).

### `StoichonFragmentBodies` — `Node3D`

**The rocks you can see, as bodies.** One `StoichonSceneBody` per live fragment, built by
`StoichonIrregularBody` — the same builder, generator, taper, extraction threshold and **wireframe** the
moons get. A fragment is a body for exactly as long as the field holds it: created when the field makes
one, freed when it drops it.

| Member | |
|---|---|
| `update(pieces, eye, camera, pixel, wireframe)` | mirror the source — a belt's field or a ring's view — creating a body per piece, freeing one per dropped piece, and advancing each as `advance_irregular` advances a moon. **`pixel` is the pixel's angular size**, because the extraction threshold is a screen size |
| `rocks() -> Array[StoichonSceneBody]` | **the rocks themselves**, for the marker path and the ship's travel unit. One list read by both: a rock is one object, not a marker entry and a scale body and a node that could disagree |
| `ids() -> Array[String]` | what the bodies are keyed by, so a renderer can stop drawing the splat each one replaced |
| `count()`, `version()` | how many exist, and a counter bumped when one appears or is let go, so a caller's list of scale bodies can be rebuilt only when it is stale |
| `static content_for(population, designation, diameter, label) -> StoichonSystemBody` | **a fragment as content** — its radius and one layer of the population's composition. That is all the builder needs: colour, strength and density follow, so a rock's lumpiness is derived rather than chosen. **`id` is the designation**, because `request()` seeds the shape from `hash(body.id)` — the same rock is the same shape every time it is extracted |
| per-body advance | **`StoichonSystemScene.advance_irregular`** — the same call `update_lod` makes for a moon: extraction at `RESOLVE_PIXELS`, the splat that stands in while it runs, the wireframe |

**Nothing is extracted until the eye can resolve it.** A 17 m fragment is 2 px of radius at about 22 km, so
a field of two dozen rocks costs nothing until one is close, and then the cost is one body's extraction on
the worker pool — the same bargain the moons struck.

**A rock gets a splat, and it is far fainter than a planet's by construction** — the quad is sized to the
disc the body would have, so a 10 m fragment is a fraction of a pixel at any distance it is worth drawing,
and `_place_point` fades it by its own area below 0.56 px of radius. Evert, 2026-11-14: *"It would actually
be nice to see splats for asteroids, but of course they will be far dimmer and not as visible as planetary
splats."*

### `StoichonRingModel` — `RefCounted` (static)

**What a band of small bodies is worth** — its radiance, its shadow, and the two directions that matter. No
geometry and no nodes: every number is a function of the band's optical depth and the camera's angle, which
is why it can be checked against Saturn on paper.

| Member | |
|---|---|
| `reflectance(tau, sun_cosine, eye_cosine) -> float` | **the band's brightness as a fraction of a bright Lambert surface**: `tau/(1+tau)` times the geometry of a slab, `2·mu0/(mu0+mu)`, normalised to 1 at normal incidence. **Clamped at 1** — nothing reflects more than a bright surface, and an unclamped reflectance is how a ring ends up brighter than the planet it orbits. Saturn's three bands come out at 9 %, 41 % and 55 % from tau 0.1, 0.7 and 1.2 |
| `radiance(illuminance, bond_albedo, tau, sun_cosine, eye_cosine) -> float` | the same law in the engine's currency, `illuminance · albedo · reflectance / pi` — the same expression a body's disc uses, so a ring and a planet are compared on one scale |
| `unlit_radiance(radiance) -> float` | **the floor a shadowed particle keeps**, `UNLIT` = 4 % — `R33`: dark, never absent |
| `transmittance(tau, eye_cosine) -> float` | `exp(-tau/mu)`, what gets through the sheet; its complement is the alpha the splat blend needs |
| `cosine(plane_normal, direction) -> float` | the cosine above the plane, floored at `MIN_COSINE` = 0.02 — a division by `mu` needs a floor that is a statement, not a guard |
| `static diameter(draw, floor, ceiling, index) -> float` | the size law inverted: `N(>D) ∝ D^-index` is a collisional cascade's own distribution |
| `static addressable(population) -> float` | how many objects exist at or above the size floor |
| `static area(population) -> float` | `pi (r_out² - r_in²)` — the band's area, which the overlap count and the shader's alpha both need |

**What it deliberately does not model**: the opposition surge, the forward-scattering peak at high phase,
and multiple scattering. Those need a phase function with measured parameters and a phase-angle sampling
this game has no way to judge yet.

### `StoichonParticleCloud` — `RefCounted`

**A ring's particles, made once and never touched again** — the sheet half of what `StoichonPopulationRocks`
is for a belt. A belt is 6 × 10²⁵ m³ of nothing and can only be seen where the observer is; a ring is
4 × 10¹⁶ m² of sheet that is *there*, whole, from any angle, so it is generated at build in the planet's
frame and stays. Nothing moves, so the instance transforms are written once.

Positions are the parent's frame with the ring's plane as x-y; `z` is zero, because a real ring's 10–100 m
thickness is 10⁻⁸ of a pixel at every distance a ring is visible from.

| Member | |
|---|---|
| `static of(population) -> StoichonParticleCloud` | generate: **uniform by area** across the band, not by radius, and sized by `StoichonRingModel.diameter` |
| `positions`, `radii`, `size()`, `mean_radius()` | the particles; the mean is `sqrt(mean(r²))`, because a particle's flux goes as its area |
| `nearest(where, count, reach) -> Array[int]` | **the nearest `count` particles, no further than `reach`.** Both stops are exact: radius buckets so the walk starts at the query's own radius, and a bearing-sorted list inside each bucket so a direction stops when `4·r_min·r0·sin²(Δ/2)` alone exceeds the worst kept. Measured at 207,000 particles: **116 µs** for the 25 nearest (563 µs with the radius ordering alone) |
| `static closest_point(where, inner, outer) -> Vector3` | **the closest point on the band is trigonometry** — clamp the ship's radius into the band, keep its bearing. Evert, 2026-11-15: *"The ring is a geometric shape."* It is why a query from a million kilometres costs what one from a hundred does: the search starts where the answer is, not where the ship is |
| `const RADIUS_BUCKETS` | 256 — a couple of hundred buckets over the band, so one holds a thousand particles and the bearing walk inside it reaches the answer in a few dozen |

### `StoichonRingView` — `Node3D`

**A band, drawn**: one `MultiMesh` of point quads written once, held by **one draw node**. The band used to be
cut in two on the plane through the planet's centre at right angles to the eye — the half in front of the
planet and the half behind — because a planet's air is transparent with the depth test off, so one draw
cannot be both in front of it and behind it. **That is retired**: the planet's own body hides the far half by
depth, so the cut bought only the haze over the far limb, and it cost every ordering fault this feature had —
ending with a classification that hid the whole front half at some camera positions. One draw, at
`RING_PRIORITY`, after everything the planet wears.

| Member | |
|---|---|
| `static of(population, cloud) -> StoichonRingView` | build it, oriented by `population.ring_axis` |
| `update(pixel_angle, illuminance, albedo, centre, star_position, observer)` | **per frame**: the two cosines, the band's radiance, the unlit floor, and the overlap count that turns a share of `tau` into an alpha |
| `pieces(eye, pixel_angle, count) -> Array[Dictionary]` | **which spots are bodies** — every spot whose disc has passed `RESOLVE_PIXELS`, plus the nearest spot whatever its size |
| `set_hidden_ids(ids)` | stop drawing the splats a body stands for; `R26`, because a splat left behind grows through the shape it replaced |
| `bake_shadow(star_position, caster_position, caster_radius, star_radius) -> float` | **once**: the planet's shadow per particle, with `StoichonLuminance.shadow_fraction`. Returns the shaded fraction, so a caller can say what happened |
| `spot_id(index)`, `static index_of(id)` | **one identity per spot**: `population:ring_b#12345` is the particle index, the body key and the shape seed at once |
| `light()`, `shader_parameter(name)`, `shaded_fraction` | what the shader is told, for the tests |
| `const RING_PRIORITY` | **100** — the build-time default, replaced every frame by `set_priority()` with the body's band. The dust sheet sits one below the rocks (`- 1`); there is no far/near pair any more. But see **Render layers** for what the bands actually assign |

**The shader blends, it does not add.** `blend_mix` is `R33`: an additive draw cannot show a dark thing, so a
particle in the planet's shadow would add nothing and stop existing. Each particle carries a share of
`tau/mu` as its alpha and hands over the band's radiance divided by the fraction of the frame the sheet
takes over, so the composition of however many land on a pixel is exactly the band's reflectance over its
own transmittance — **brightness independent of distance by construction**, which no per-splat scale factor
can be.

**The three bands are content** — `population:ring_c`, `:ring_b` and `:ring_a` in `systems/sol.tres`, at
74,658–91,975, 91,975–117,580 and 122,170–136,775 km, with tau 0.1, 1.2 and 0.7 and the Cassini division as
the space between the last two. The 300,000 drawn particles are **the largest embedded objects, 100 m to
30 km** (Evert, 2026-11-15). `ring_axis` is in the **engine's frame**, not the orbital elements' — see the
content's own comment, and the test that derives the elevation from the loaded positions.

### `StoichonKepler` — `RefCounted`

Where a body is, from its elements. A **pure function of time**: no integration, no state, nothing
stepped forward, so a system is reproducible at any `t`.

| Member | |
|---|---|
| `G` | `6.6743e-11` |
| `static mu_of(total_mass) -> float` | `G(M + m)` — the **two-body** parameter; Jupiter's own mass shifts its period by half a day |
| `static period(orbit, mu) -> float` | seconds, 0 when the orbit or the mass is unknown |
| `static position_at(orbit, mu, t, epoch_time) -> Vector3` | in the parent's frame, ecliptic mapped to the engine's Y-up right-handed frame. **Mean motion is `sqrt(μ/a³)`** — one period is one revolution (a stray `TAU` had every body turning 2π times per period; invisible at an epoch placement, found by the map's orbit sampling, 2026-12-18) |

A body whose parent mass is not known does not move rather than moving wrongly — the rocky bodies
have no derived mass yet, so a moon of one stands still.

### `StoichonSystemScene` — `RefCounted`

| Member | |
|---|---|
| `content: StoichonSolarSystem` | the authored content it was built from |
| `static from_file(path) -> StoichonSystemScene` | loads a `.tres` and works on a **copy**, since a resource is shared and building hangs nodes off it |
| `static from_content(content) -> StoichonSystemScene` | |
| `StoichonWorldTime.clock_at_epoch(iso) -> float` | world-clock seconds for an ISO epoch; J2000 is 63,113,947,200. **Moved out of the scene class** — see `save/world_time.gd` |
| `build(parent) -> StoichonSystemScene` | places the bodies, then builds; the observer is the caller's business |
| `name` | read from the primary star |
| `bodies: Array[StoichonSceneBody]` | |
| `content_version() -> int` | **the revision a save records, derived**: a hash of every body's `id` and radius and every population's `id` and count, over the authored `content.content_version` as a floor. It was a constant `1` that nothing bumped, so a save could not tell that a body it named had gone |
| `container: Node3D`, `system_frame: StoichonFrame`, `frame_tree: StoichonFrameTree` | built |
| `body_by_id(id) -> StoichonSceneBody` | |
| `scale_bodies() -> Array[StoichonScaleBody]` | every body, for the travel unit |
| `conditions_at(position) -> Dictionary` | **what it is like where the observer is**, for the body whose surface is nearest: `{body, altitude, gravity, pressure, temperature}` (metres, m/s², pascals, kelvin). The altitude is **signed**: below a gas giant's datum it is negative down to its cloud floor, and the pressure and temperature follow it there (at Jupiter's floor, the deepest deck's own 7.31 bar). **Gravity is at the EYE** (`GM/r²` at the distance from the body's centre, so 1,000 km up reads 7.3 m/s² on Earth against 9.8 on the ground), while the air's own laws keep the SURFACE gravity because they are the body's. Pressure and temperature come from `StoichonAtmosphereModel.conditions_at`, so the surface temperature, lapse rate and scale height are derived from the two inputs this scene can be trusted with rather than assembled by the caller. An airless body answers pressure 0 rather than dropping the reading; **a star answers its own photosphere**, `StoichonStarModel.effective_temperature(luminosity, radius)` (Sol 5772 K), because its distance from itself is zero and the equilibrium path would give 0 K; `body` is null when nothing is near. **The HUD uses this temperature only inside an atmosphere** — outside one it shows the ship's own, `PlayerShip.temperature(scene, position)` |
| `meshes() -> Array[MeshInstance3D]` | every body's mesh, for the hide debug key |
| **A patch publish is four stages** | the pipeline's (`StoichonScenePatches`) — see the section below |
| `ship_start() -> Vector3` | the system's start position |
| `star() -> StoichonSceneBody` | |
| `update_sky(camera) -> void` | points the sky at the camera, hands it the depth and the gain, and re-sums the ambient when the depth changes. Called once a frame |
| `update_lod(camera) -> void` | **hands every body the representation its angular size has earned**, once a frame: the screen radius from `camera`'s field, the render target's height and the observer's distance, a level from `StoichonLod`, and a mesh assignment. **Below `StoichonLod.POINT_TIER_SCREEN_RADIUS` the body stops being geometry** — mesh hidden, point of light shown, **the star included**, since its disc is a fraction of a pixel from any distance and what it puts on the screen is its own emission over the same area — and `lod.error_budget` is read here, so it is hot. **Nothing about the cull is visible outside this function**: a hidden body is still an entry in `bodies`, and nothing else reads whether it is drawn. **The work starts before the handover**: a point whose screen radius has passed `StoichonLod.POINT_TIER_PREPARE` (half the point tier) already runs the walk and the deck publishes, so the mesh exists when the point gives way |
| `StoichonLuminance.shadow_fraction(point, star, caster, caster_radius, star_radius) -> float` | **how much of the star a point can see**: 1 in full light, 0 in the umbra, the fraction of the star's disc the caster does not cover, from two circles on the sky (the star's angular radius, the caster's, the angle between them). Partial overlap is the penumbra, which falls out. **The engine's shadow law, and there are no shadow maps in it.** A ring bakes it per particle — see `StoichonRingView.bake_shadow` |
| `disc_luminance(illuminance, bond_albedo, phase_angle) -> float` | **what the eye sees of a body**, lux/sr: `illuminance · albedo · lambert_phase(α) / π` — the number the point of light is coloured by, so the disc and the point cannot disagree |
| `phase_angle(body, observer, star) -> float` | the angle at the body between the observer and the star: 0 full, π new. **Degenerate input returns π**, so a body that cannot be located reads as dark rather than bright |
| `disc_solid_angle(radius, distance) -> float` | **a body's exact spherical-cap solid angle** from a point: `2π(1 − cos α)` with `sin α = r/d`. The flat `πr²/d²` is 0.3 % low at the Moon's distance and this costs one square root; the recorded **8.63e-4 sr for Earth seen from Luna** is the check. Zero for a point at or inside the body |
| `irradiance(illuminance_at_body, bond_albedo, radius, body, observer, star) -> float` | **the illuminance a body delivers to a point**, in lux — its disc luminance times its own solid angle, and **a night side's whole light**. It reproduces both figures the project has measured: a full Luna delivers ~0.22 lux to Earth (measured 0.25; Luna's content albedo gives **0.314**) and a full Earth delivers **10.62 lux** to Luna, which is the literature's earthshine. **Both directions are drawn** since 2026-12-11: `StoichonSystemScene._planetshine` takes a body's children *and*, for a moon, its parent — the brightest wins — and nothing further out, because Mars at its closest delivers 0.000694 of a full moon's light. The phase is taken with the observer where it is, so a moon's phase as its parent sees it is what decides the light |
| `_place_point(…)` | sizes and colours a body's point of light. **It carries the body's whole flux into the pixel once the disc is under one**: `min(1, pi * r_px^2)`, the disc's share of the pixel's solid angle — the same term `sky_stars.gdshader` carries as `lux / d_omega`. Without it a receding body keeps its full surface brightness instead of fading as `1/d^2` (a body at 0.077 px is ~170x over the law), and with it a distant planet lands in the same currency as the star field, which is where it is judged. **It applies no exposure at all** — `StoichonExposurePass` scales the finished frame, which covers the splat and every disc together, and a second application would be one too many. It used to be applied by hand here because an `unshaded` material receives none of Godot's per-path baking, and the flight test that found that is in `Lighting and Exposure` |
| `triangles() -> int` | triangles the bodies and points are currently drawn with — the instrument for "the picture is unchanged and so is the cost", which means the policy is not being consulted. Read from `patches` |
| `patches: StoichonScenePatches` | **the patch pipeline** — the walk, the rebuild, the publish and the tree's counts. See the section below |
| `await_patch_builds(rounds := 8) -> void` | drain the pool's patch work; `build` connects it to `tree_exiting` and a headless test calls it to settle. The loop is `patches.await_builds` |

**The projection is `StoichonLod`'s** — `pixel_angle()`, `angular_radius()`, `screen_radius_pixels()` and
`POINT_TIER_SCREEN_RADIUS`, each with the reasoning that produced it. **The per-body level law is gone**
(2026-10-25): `StoichonPatches` decides per patch from the same pixel budget, so a level is no longer one
uniform choice per body. (The shell's own law, `SHELL_BUDGET_SOFTNESS`,
`shell_screen_radius()` and `shell_ring_pixels()`, went with the shell on 2026-10-19 — and
**its ring gate came back on 2026-10-25 as `air_ring_pixels()`**, because the pass inherited the shell's job
and not its gate. Since 2026-12-18 the ring no longer gates the air — the shell is drawn from the body's
splat→mesh handover and its sub-pixel limb is band-limited with `air_limb_taps()`.)
| `orbit_parents() -> Dictionary` | for every **moon**, the body it orbits, keyed by the moon's node — what the navigation overlay's crowding rule uses. Moons only |
| `significant_nodes() -> Array[Node3D]` | the bodies worth marking, in file order. Content decides which those are |
| `aim_sun_at(position) -> void` | aims the star's light at a position |
| `body_for_surface_frame(frame) -> StoichonSceneBody` | |
| `air_body(frame) -> StoichonSceneBody` | the body whose air that frame is inside — its atmosphere or surface frame — or null in space |
| `sky_reach(frame) -> float` | **how far the sky can be, in metres** — `sqrt(2) * sqrt(outer^2 - planet^2)`, or 0 in space. See **The far plane** below |
| `place_surface_frame(body, point) -> void` | **puts a body's SURFACE FRAME on the ground under `point`** — coordinate machinery, and nothing else. **There is no landing-zone quad and has not been one since 2026-10-28**: it was a dark 4 km `PlaneMesh` with amber boxes round it, a scale reference from before the ground subdivided, ripped out on Evert's instruction (*"It has some yellow pillars standing on it, all of that must go"*), `StoichonFraming.pad_size` with it, and nothing replaced it. The frame is what makes "landed on Nix" a space and gives the last metre of travel its own band |

**Placement.** Bodies go down in dependency order rather than file order — a moon is placed relative
to its planet — and a body whose parent is not in the system says so instead of quietly landing at
the origin, which is inside the star. A body with no `orbit` does not move.

**Landing zone.** A surface frame's origin is wherever the ship came down, not one fixed site —
otherwise landing anywhere else would leave the ship millions of metres from its own frame's
origin, which defeats the frame. On entering a surface frame the system moves that body's zone
under the observer and then puts the observer back where it was: the frame moves, the ship does
not.

**And the interpolator is reset after that move, which is not belt-and-braces.** The observer is a
child of the frame now, and `reset_physics_interpolation()` writes the pose the *renderer* eases
from — so resetting it before the frame moves (which is what `enter_frame` does, for the reparent)
leaves it holding the frame's old transform, and the renderer draws one frame **gliding** out of the
old position. On the first landing that is the build-time zone, a hemisphere away, and a frame from
there has no ground in it. That frame reads as near-darkness to the exposure metre, which answers
with its 32-stop ceiling: the white flash Evert saw at 1.7 km, `b38b323`. See `Lighting and Exposure`
§4. **Any code that moves a frame's transform must reset the interpolation of what it carries
afterwards.**

**Lighting.** A single directional light cannot light a whole system from its star, so
`aim_sun_at()` re-aims it at wherever the player is. The planet you are at is lit correctly; the
one on the far side of the star is lit from its own side rather than the near one.

**The far plane. The `camera.range_*` settings are floors, not ceilings.** They exist for depth
precision, and a far plane that small clips whatever is further away — which was `1e11` for space,
*less than one au*, so every body past 0.67 au and the star itself went undrawn. `_update_camera`
therefore raises `far` to cover what must be visible: the system in space, and **inside a body's air
both the sky and the system**, because a sky has the star and the other bodies in it.

The sky is much further away than it looks, which is why `sky_reach()` exists. The air is a *thin
skin* — 100 km over a 6,371 km planet — so the distance out to its top is ~100 km straight up and
~1,130 km at the horizon. **And the longest ray is not the horizontal one:** for an observer at
radius `r`, `t(elevation) = -r*sin(e) + sqrt((r*sin(e))^2 + outer^2 - r^2)` and `dt/de` is negative
everywhere, so `t` is maximised by the most negative elevation that still misses the planet — the ray
that **grazes the limb and then climbs out**:

```
t_max = sqrt(r^2 - planet^2)  +  sqrt(outer^2 - r^2)
        the horizon distance      the horizon exit
```

Worst case over any altitude inside the air is `sqrt(2) * sqrt(outer^2 - planet^2)` — **Earth 1,603
km**. With the surface range's 200 km default the sky was drawn above 29° of elevation and everything
from there down to the horizon fell outside the plane and drew nothing: a black ring around the
observer, gone one frame up where the range changes.

### `StoichonScenePatches` — `RefCounted`

`system/scene_patches.gd` — **the patch pipeline: which triangles a body wears, how they become arrays, and
how those arrays land on its mesh.** Its own file because it is 660 lines that share nothing with the rest of
the scene but a body's own patch members, and every change to it used to land in `system_scene.gd` beside
every other feature's wiring.

**It owns** the selection handshake, the pool tasks that select and merge, the surface's GPU work (the
measurement bake at scene build and the heights dispatch per publish), the tint in force, the flat flag, and
the tree's counts (`triangles`, `chunks`, `deepest` — reported through `StoichonSystemScene`'s own
`triangles()`/`chunks()`/`deepest_level()`). **It does not own** the bodies, their nodes, or when any of this
runs: `update_lod` decides that once a frame and hands the body list in. **The bodies are passed, not stored**,
so there is no reference back into the scene and no `RefCounted` cycle.

| Member | |
|---|---|
| `request_walk(body, distance, direction, pixel, epsilon, wireframe, cover, facet_angle)` | asks for a selection; the walk itself is `StoichonPatches.select` on a pool thread |
| `cover_angle(body, distance) -> float` | **how far a body's selection has to reach** — the union over the ground, its basins and every deck that is drawn |
| `request_patch_build(body, lines)` | ask for a rebuild of the selection already published. Deferred behind an in-flight build rather than queued: the result is seen to be stale and starts the next |
| `poll_walks(bodies)` | the main thread's half of a walk, once a frame: publish the selection and ask its rebuild in the same frame |
| `poll_patch_builds(bodies)` | the arrays become a mesh, and the body starts drawing it |
| `measure_surface(plan) -> PackedFloat32Array` | **the field's distribution for one body**, measured on the GPU at scene build (a 128×64 sample of the sphere) — empty when there is no device, where `StoichonSystemScene` falls back to the nominal table |
| `poll_heights(bodies)` | the main thread's half of the heights stage, once a frame: collect a dispatch that has had a frame, translate that body's vertices (`_displace`), publish it, and start the next body that is waiting. One dispatch in flight scene-wide — a local device submits one thing at a time |
| `await_builds(bodies, rounds := 8)` | bounded `while`-poll over the whole handshake; what `StoichonSystemScene.await_patch_builds` delegates to |
| `publish_surface_flags(bodies, flat)` | reads `render.depth_tint` into the pipeline's `depth_tint` (which the walk gate compares, so a tint change rebuilds the arrays) and, when the view changes, writes `flat_mode` on every surface material |
| `count_drawn_triangles(bodies) -> int` | what is actually drawn this frame, and the tree's own numbers with it |
| `close()` | collects a heights dispatch still in flight (its three RIDs come back) and closes the surface device — its own `RenderingDevice`, so its own lifetime |

**A publish, and everything is captured because a build can land mid-publish.** `_begin_publish` captures
**everything the publish will draw** — the arrays, origin, footprints, the worker-packed directions and heights
input, the sea, the interior, the sphere, each deck with its own origin — into one record. A body with a
surface plan and a device then dispatches its heights (`_start_heights` → `StoichonSurfaceGpu.heights_begin`)
and returns; `poll_heights` collects them a frame later, `_displace` moves the vertices by
`(height − sea_level) · amplitude` and writes `UV` = `(height, facet footprint)` and `UV2` = the surface slope,
and `_finish_publish` builds the meshes. A body with no plan, or a dispatch that cannot start, publishes
undisplaced straight away (the shader then falls back to the flat albedo). **One publish in flight per body**,
enforced in `poll_patch_builds`. Reading those fields at publish time instead drew a newer lattice than the
ground beside it, and a second publish over the same build nulled the sea until the ship moved.

### `StoichonAir` — `RefCounted`

`atmosphere/air.gd` — **the air, as one feature**: the marshalling of its derivation, the shell it wears, the
band's two radii, the per-frame uniforms, and the resolution gate that decides whether a shell is worth drawing.
Its own file because the air used to be built by `system_scene`, given its uniforms per frame by `system_scene`,
gated on the LOD ring in `system_scene` and had its material made in `body_renderer` — four files knew about it,
which is why replacing it touched 45.

**It does not own the derivation** — `StoichonAtmosphereModel` is the law, in `system/model/` where the surface,
the lighting, the framing and the tests can all reach it, and this class only fills a dictionary from it. **It
does not own the sun either**: `_publish_body_frame` computes one sun, one frame, one writer for every material a
body wears and hands the result in. A second inverse of the body's basis is how the air and the surface came to
draw their terminators 20 degrees apart.

| Member | |
|---|---|
| `SHELL_LEVEL` | **5** — the shell's own icosphere. Level 5 is 20,480 triangles and a facet dips 1 km below the band's outer radius between vertices, which at 100 km is one part in a thousand of density |
| `status: String` | what the last build did, in words. A shell that quietly draws nothing looks exactly like a correct one |
| `derive(body, materials, atmosphere_altitude, light: Vector2)` | writes `body.air` (the optics, in the one dictionary the shells and every material read) and `body.sky_top` — `shell_reach` floored by the framing's atmosphere altitude, because one authored altitude is right for exactly one body: 100 km is twelve scale heights over Earth and four over Jupiter |
| `build(body)` | the shell node and its material, at `radius + sky_top`, scaled by that radius. **After `derive`** — before it `body.air` is empty and this builds nothing, which is a picture with no air rather than an error |
| `band_inner(body) -> float` | **the band's floor**: the ground for a body that has one, the lowest cloud bottom for one that does not. A giant's deck bases are negative altitudes, so neither the datum nor a clamp against it will do |
| `publish(body)` | the air on each material's own light path, at that material's altitude: the ground and the sea at 0, each deck at its own height (a cloud stays lit after the ground beside it has gone dark), the interior at its full depth |
| `gate(body, enabled, is_point) -> float` | **the air is drawn with the body**: 1 whenever the atmosphere switch is on and the body is past the splat→mesh handover (`is_point` false), 0 otherwise. It used to be gated on the limb ring reaching 2 px, which left a bare disc from the handover at 4 px to 32× closer — the sub-pixel ring is band-limited in the shell instead (`air_limb_taps`). Sets `body.air_shell.visible` too, so a strength of zero and a hidden shell cannot disagree |
| `frame(body, to_local, eye_model, sun_model, strength, pixel_angle)` | the per-frame uniforms, all in the body's model space, plus `u_limb_taps` — `StoichonLod.air_limb_taps(body.sky_top, eye_model.length(), pixel_angle)` |

### `StoichonDeckStack` — `RefCounted`

`atmosphere/decks.gd` — **the cloud decks, as one feature**: the stack a body's air condenses into, the maps
those decks are made of, and the per-frame publish.

**Three things it must not take.** The deck's **geometry**: a deck IS the ground's own patch array scaled to
its level, so `StoichonScenePatches` builds and publishes it, and a deck that built its own sphere could
disagree with the ground about which triangles exist. The **deck objects**: a body's cloud stack is a property
of the body, like its air — `StoichonSceneBody.decks` stays put and this is the machine that fills and publishes
it, as the sole writer. And the **derivation**: levels, scales and morphology are `StoichonAtmosphereModel` and
`StoichonCloudModel` in `system/model/`.

| Member | |
|---|---|
| `maps: StoichonCloudMaps` | the one baked-map cache for the whole system, keyed `(body, layer)` — a stack is entries rather than a second cache. It stays open, unlike the surface's, because a deck refines on approach |
| `status: String` | what the last operation did, in words |
| `build(body, materials, light: Vector2)` | one deck per level the model places, highest first, each paired to its content layer **by species**; a layer naming none takes the highest unclaimed level |
| `poll()` | the maps' main-thread step: a finished `Image` becomes an `ImageTexture` here, because the texture is the `RenderingServer`'s |
| `update(body, distance, show_decks)` | per frame per layer: the eye in the deck's own frame, the map it should sample, and the shadow it casts — publishing when a map lands, not every frame |
| `close()` | lets the cache go: a refinement is a pool task, and the pool will not let a task outlive the engine |

### Derivation — `model/`

What a body's numbers *are*, computed from what it is made of. This is where the physics lives, and it
is what makes the authored Sol a calibration target rather than a fixture.

| Class | |
|---|---|
| `StoichonStarModel` | `model/star_model.gd` — `static luminosity(body)`: what content pinned, or the piecewise mass–luminosity relation. `static effective_temperature(luminosity, radius)`: Stefan-Boltzmann, and **a check on the data rather than a restatement of it** — L and R are measured independently and the Sun's give 5772 K. Deliberately small: what a star *puts out*. Its angular size is geometry rather than output and lives in `StoichonLod.angular_radius` |
| `StoichonSurfaceModel` | `model/surface_model.gd` — `static bond_albedo(body, materials)` and `static color(body, materials)`. **`bond_albedo` is NET as of 2026-10-16**: `A = (1 - f) * clear_sky + f * deck`, with `clear_sky = surface_albedo + air_albedo` — the whole planet cloudless, which is the form the published split is in. It replaced a GROSS mix (`f * cloud + (1 - f) * surface`) that gave the surface under a cloud no credit at all; both are valid and they are different numbers, and calibrating the total never distinguished them. That is how the model came to have its **cloud term 1.9x** the published one and its **clear term a fifth** of it, cancelling to the right answer: Earth's all-sky albedo is 0.293 and its clear-sky 0.149 (Stephens et al. 2015, CERES EAFB), so the cloud's share is 0.144. Under the net accounting every term is within 9% — cloud 0.251 against 0.233, clear 0.054 against 0.060, total 0.306. `static air_albedo(body, materials)` is the air's own reflection (0 for an airless body, a value and not a missing one), `static clear_sky_albedo(...)` is surface + air, and `static reflectance_terms(body, materials)` returns the four terms as a Dictionary so the *split* can be compared with the published one rather than only the total. The surface contribution is area-weighted over the coverage fractions. `static lambert_phase(phase_angle)` is the **disc-averaged illuminated fraction** used to weight a body's share of the view: `(sin a + (pi - a)*cos a)/pi`, 1 at full, 1/pi at half, and 0 only at new — so a crescent contributes, where a clamped cosine returns exactly zero for everything past the half moon. **It is Bond-albedo normalised** (its phase integral is 3/2), which is why no geometric albedo is needed anywhere. **The two deliberately disagree about the deck**: the albedo *includes* it, because the temperature depends on it, and the drawn colour does *not*, because the deck was drawn as its own layer on top — counting it in both places gave Earth (0.66, 0.69, 0.73), a colour only 1.15:1 from neutral, which the eye reads as grey. The split outlives the drawn deck, and should: the reflectance is physics and the colour is a picture. **What the surface IS, since 2026-10-19, is the other half of this class.** `enum Phase { UNKNOWN, SOLID, LIQUID, GAS }` and `static phase_of(material, temperature, pressure)` settle a substance's phase from the ambient total pressure and the substance as pure — a sea, not a trace gas, which is the opposite of `condensation_temperature_at`'s partial-pressure use. `enum SurfaceKind { ROCKY, OCEAN, ICE, GAS_GIANT }` and `static surface_kind(body, materials, luminosity, distance)` are the one word a renderer branches on (**no engine caller yet** — `tests/test_surface.gd` holds the rules), so a gas giant cannot be handed a sea level (**there is no `MOLTEN`: it needs a solidus the table does not carry, and an unreachable verdict is worse than none**). `static ocean_bearing(...)` is the heaviest volatile in the coverage with its phase — Titan's `methane_ice` comes back **liquid** at its own 92.8 K, which is real physics overruling a label. `static sea_level_percentile(...)` is the liquid fraction, and **the percentile runs from the bottom**: Earth's 0.708 of ocean puts sea level at the 0.708 mark, the same relationship `StoichonCloudMaps.threshold_for` has with coverage, so a fraction of the area means the fraction. `static bands(...)` is the surface as bands up the slope (`{material, from, to, color, albedo, roughness, specular}`) — liquids first because a liquid fills the basins, then the solids **in the order content authored the coverage dictionary** (Godot keeps insertion order, so the order an author writes is the height order), with each colour's **luminance set to its own albedo and its hue kept** because the authored palette is 2.3-3.4x brighter than the reflectance it claims. `static snow_line(...)` is `(T_surface - T_freeze) / lapse_rate(...)` in metres — derived, and low, because that lapse is the *dry* adiabat. **There is no `polar_ice_line()`**: a polar cap is a *latitude* and the engine has no horizontal temperature yet, so the placeholder that answered a constant for four months went on 2026-12-09 — the design it waits for is the latitudinal energy balance, `Surface` §4 in the vault. **What the air does to the ground, since 2026-12-16** (the headless drivers the field's craters, weathering and channels will spend — `Surface — atmosphere effects` in the vault): `static weathering(pressure)` is `1 − exp(−p / 3000 Pa)` — the abandoned craters branch's own law, Luna 0, Mars 0.18, Earth 1; `static impact_floor(pressure, gravity)` is the smallest crater diameter the air lets through in metres, `0.0075 · p / g` from the pancake criterion (projectile density and crater ratio are `A GUESS:` until the falsifier table settles them); `static crater_density(age_years)` is `1 − exp(−age / 4.6 Gyr)` — the fraction of the crater record a surface of that age holds; `static channel_strength(body, materials, luminosity, distance)` is 1 where a liquid volatile is at the surface and 0 where none is, taken through `ocean_bearing` so it cannot disagree with the sea |
| `StoichonCloudBand` | `model/cloud_band.gd` — **the band's laws and the slab's light.** `static two_flux(tau)` returns `(reflectance, transmittance)` — `tau/(1+tau)` and `1/(1+tau)`, so the two faces are exact complements, which is what lets one texture serve both and why a thick base darkens by the amount the top whitens. `static henyey_greenstein(cos, g)` is the normalised lobe that puts a base's bright side where physics does: looking *through* the slab at the star. `static sky_radiance(cos, rayleigh_tau, mie_tau, intensity, g)` is the closed form of the sky's own single-scatter loop over a slab, `p(theta)·beta·H` — a `vec3` because `beta` is, so **the colour is the Rayleigh ratio and there is no blue constant to choose**. **Two readers, one law**: the sea's sheen (`StoichonBodyRenderer.sky_reflection`, written into `EMISSION`) and, since 2026-12-10, a cloud deck's own sky light — a cloud under a uniform sky of radiance `L` has radiance `albedo · L`, the two π's cancelling. **And it is a slab on a ray:** how deep a column is, how far through it the eye looks, and how many samples that chord deserves.** Arithmetic only, and it exists because of how the three previous attempts on the cloud failed: not from a wrong picture but from an **unobservable** one. A deck is `1 - exp(-39)` opaque within its first limb sample, so every later sample contributes `transmittance = 0` and any rewrite of the integration is invisible — three were made, each reported as *"visually nothing changed"*. These are the numbers that end that in one run. `static column_top(value, threshold, full_height)` is the map's value read as a **height, not an alpha**: the base is a plane and only the top follows the field, so a lateral edge is a taper rather than a cut and "no cloud here" is a gap rather than a special case (`h -> 0` makes the chord zero by arithmetic). `static extinction(optical_depth, scale_height)` is `tau / (scale_height * 0.5)` — a column one scale height deep is `2*tau`, stated rather than discovered — with the **`1 / (scale_height * 0.5)` fallback** for a layer that states no tau, which is every layer but the two giants and is what made the deck a lid. `static chord(outer, base, impact)` is the path inside the band: `0` past the top, `2*sqrt(outer^2 - impact^2)` for a grazing ray, and one arc for a ray that reaches the ground — **so the chord halves, not doubles, as the closest approach passes inside the base**, because the march ends at the surface rather than the far side. `impact = 0` returns exactly the slab's thickness, which is the anchor. `static samples(chord, extinction)` is `ceil(chord * extinction * 6)` and the six is the law: **a sample may not advance more than a sixth of an e-fold**, because past that it integrates through a quantity it cannot represent, which is what a lid is — so the count follows from the geometry instead of being chosen. `static stop_steps()` is the ceiling that makes the limb affordable, **derived** from `OPACITY_BOUND`(0.01) and `TAU_PER_STEP` rather than typed in, and lands on **28**. `static marched_transmittance(chord, extinction)` is what a correctly stepped march actually reports: `exp(-min(tau, 28/6))`, so a **thin band is exactly `exp(-tau)`** and a thick one stops just under the bound at **~0.0094** — where the naive exponential gives `1e-29.5` and silences everything after the first sample. Measured on Earth by `tests/test_cloud_band.gd` (39 checks): a 1,436 m base, 1,604 m deep, scale height 8,427 m, **tau 0.381 straight down against 67.9 at the limb**, and the limb chord **286 km, 178x the vertical column** — so no single step budget serves both views. **Scalar, deliberately**: per-channel extinction is what a tinted deck needs, but no layer in Sol states a tau yet, so the change is one signature and not a rewrite |
| `StoichonCloudModel` | `model/cloud_model.gd` — **how a body's clouds are organised, and nothing about how they are drawn.** Two competing length scales: the **Rhines scale** `L_Rh = sqrt(U/beta)` (where zonal bands form, `beta = 2*Omega*cos(latitude)/a`) and the **Rossby deformation radius** `L_D = N*H/f` (how big one eddy is, evaluated at 45 degrees because `f` vanishes at the equator). `static banding(ratio)` turns `L_Rh/a` into the verdict a renderer reads — `BANDED` / `SHREDDED` / `FEATURELESS` / `UNKNOWN` — and **`FEATURELESS` is what lets a renderer skip generating a field at all**, which is why there is a verdict rather than a naked ratio. `static morphology(body, materials, luminosity, distance)` returns the ratio, both scales, the cell count and the `Rotation` the air actually has — **once per BODY, and every deck is handed that same object**, so a stack's decks share their band envelope exactly and differ only by field seed. That is deliberate and it is the right way round: Juno's gravity field puts Jupiter's jets ~3,000 km deep and quasi-cylindrical (Kaspi et al. 2018), so the band structure at 0.9 bar and at 7 bar *is* one structure. What it costs is that each level gets the same band WIDTH, where `L_Rh = sqrt(U/β)` should vary with height through the thermal wind — a per-level wind needs `T(lat)`, which the model has not got (vault `Cloud Layers` §11); `static rotation_of(body)` prefers content's `atmospheric_rotation_period` and **reports which it used**, because the fallback is out by 61x on Venus. `static cell_count(ratio)` and `static condensation_favouring(latitude, cells)` are where condensation is favoured, from the circulation cells — Earth's three give rising at 0 and 60 degrees and sinking at 30 and 90, which is the ITCZ, the subtropical deserts, the storm track and the polar high. `static layers(atmosphere, materials, gravity, equilibrium, body)` is the deck stack, a **selection** from `StoichonAtmosphereModel.condensation_levels()` rather than a second derivation. **A parameterisation, not a simulation**: plausible morphology, not a weather model. Two limits are named rather than hidden — `buoyancy_frequency` is the **isothermal** value standing in for a gap (the profile's lapse IS the dry adiabat, so the model's own `N` is zero by construction; Earth comes to 0.018 against a real ~0.01), and `U` is authored per body. The three planets check: Jupiter 0.045 `BANDED`, Earth 0.104 `SHREDDED`, Venus 0.674 `FEATURELESS` — asserted, with the numbers behind them, by `tests/test_clouds.gd` |
| `StoichonBlobShape` | `model/blob_shape.gd` — **a body as an implicit field**, and the mechanism small bodies are drawn from. `BALLS` seeded spheres, fused with a polynomial smooth minimum, each placed to **overlap** one already there so the pile is connected before the fusion rounds it; the field is negative inside, positive outside, in body radii. **`roughness × irregularity` is subtracted from the field**, so relief is a function of position — and the octave count follows the cell size (`noise_for`), because an octave finer than three cells aliases into the extraction instead of shaping it. **`removals` cuts the field** (`max(field, reach - distance)`), which is mining: the shape is the seed plus a list of holes. `mesh(seed, radius, resolution, removals)` extracts it with **surface nets** — one vertex per cell the surface crosses, at the mean of the cell's edge crossings, and a quad round every grid edge whose ends differ in sign. No lookup tables, no icosphere and no deformation of anything: there is no surface until the field is asked for one. Normals are the field's **gradient**, so they are exact; triangles are wound by asking that normal, which is one comparison per triangle and cannot be wrong per axis (the usual way a surface net comes out with holes). `radius_at` marches the field inward from outside — sphere tracing with a safety factor because roughness makes the field no longer a true distance. **`arrays(seed, radius, resolution, removals)` is the extraction on its own** — arithmetic, and therefore worker-safe — while `mesh_from(arrays)` is the `RenderingServer` half that must be on the main thread; that split is what lets a body be shaped while the frame keeps running. `wire_mesh(mesh)` is the debug view's lines. **Cost, measured** (`tests/probe_blob_rock.gd`, 1 m radius): 48³ 0.36 s / 5,880 triangles, 64³ 0.81 s / 10,444, 96³ 2.6 s / 23,540, every mesh closed. **That is why the extraction is LAZY**: paid on approach, on the pool, never at system load. **A belt or a ring still cannot pay it per body** — a population needs a shape library reused with per-instance scale and rotation, or the GPU |
| `StoichonQuantiles` | `model/quantiles.gd` — **a distribution's own quantile table**: `quantiles_of(image)` reduces a sample to `QUANTILES` 65 values (one per 1/64th of the area) through a 2048-bin histogram and a regular stride under `QUANTILE_BUDGET` (2^18 pixels, so the cost is independent of the sample's size). `value_at(table, share)` is the one interpolator every band edge goes through — clamped, linear between 1/64ths — and `linear_quantiles()` is the placeholder a material is built with before any measurement exists. **The reconstruction uses the fixed `-1 .. 1` mapping the binning used, never the observed range** — that bug shifted every quantile toward the top of the distribution and drew Earth as a featureless blue ball. The surface implementation was stripped on 2026-12-17; this is the measurement the cloud maps and any future field read. |
| `StoichonComputeDevice` | `model/compute_device.gd` — **one local `RenderingDevice`, and everything both GPU bakes need from it**: the device itself, the RID count, `compile(source, label)` for a compute kernel, the texture/buffer/uniform-set creates, `dispatch`/`wait`/read-back, and `close`. The kernels, the formats, the parameter blocks and `StoichonSurfaceGpu`'s one-frame dispatch queue stay in the classes that understand them. **The RID count is the instrument and it counts only what exists**: `take(rid)` raises the count only for a valid RID and `release(rid)` frees and uncounts in one call, so a bake that leaks and a create that failed cannot be confused — it was `-1` once, from a shader whose `compute_pipeline_create` failed being uncounted and then decremented at teardown. **A failed compile takes the device with it** (the RIDs first, then the device, then the latch stays set so a scene does not retry every frame). **A local device belongs to the thread that created it** — `render_thread_id` is set to the creating thread in `RenderingDevice::initialize()` and every guarded call compares the caller against it (`rendering_device.cpp`, 4.7.2), which is where *"can only be called from the render thread"* comes from; this project opens its device where the bake runs. `create_local_rendering_device()` is `null` under `--headless`, which is why a headless run takes the CPU path by construction |
| `StoichonCloudMaps` | `model/cloud_maps.gd` — **the baked maps, one per (body, layer), and the size each deserves.** `static required_width(radius, distance, pixel_angle)` is the law `tests/probe_cloud_maps.gd` measured: a map stops resolving when its texel `2*pi*r/W` projects past a pixel, so the width worth having is `2*pi*r / (pixel_angle * distance)` — **refinement on approach is therefore automatic and nothing is laddered or tuned.** `quantise()` rounds up to a power of two inside `FLOOR_WIDTH`(256)..`MAX_WIDTH`(8192). `map(body_id, layer, radius, coverage, distance, morphology)` **never stalls and never returns null once there is something to see**: a floor map is baked synchronously on first sight (256x128, 26 ms measured) so a body is never cloudless by accident, and everything above it goes to a `WorkerThreadPool` task that lands when it lands, leaving the previous map in place so the picture improves rather than blinking. `poll()` is the **main-thread** step that turns a finished `Image` into an `ImageTexture` — the texture is the `RenderingServer`'s, so it is created there and not in the task. `static mean_opacity(image, threshold, depth)` is **the mean of `R(tau) = tau/(1+tau)` over the covered texels** — the complement of the transmittance the march integrates, so the top's opacity and the base's transmittance are one law from one texel. It replaced a reflectance ramp that saturated at 1, which made a tau-1.5 deck hide everything from above while transmitting a fifth of the sky underneath it — what a tau layer's ramp is fitted to, because its drawn reflectance is `ALBEDO * ALPHA` with ALPHA exponential, and fitting the ramp to the mean *thickness* would over-brighten it. Measured at the local vertical, so the limb is deliberately brighter than the budget. `map(...)` takes the layer's `depth` and stores both means. `static threshold_for(image, coverage)` is the layer's coverage as a **percentile of the map's own field**, so the achieved coverage is the requested one: **25/50/75% asked gives 25.3/50.2/75.0%**. A `FEATURELESS` or `UNKNOWN` body gets no map, not a smaller one — the same skip as the field's, one layer up. Entries are least-recently-used capped at `MAX_ENTRIES`(24), and **that bound is soft**: a map with a refinement in flight cannot be evicted, so a burst of new bodies can exceed it by the pool's thread count. **`gpu_allowed` is TRUE by default** (2026-10-20, `5adfdcc`): *"that's why we bake on the GPU, not the CPU"* — 47 ms against ~230 s at 8192x4096 is the difference between a refinement that arrives while it is still wanted and one that lands below the altitude it was baked for. **The gate existed for one day and its reason was wrong**: the RID-allocator exhaustion it was blamed on turned out to be `StoichonAtmospherePass`'s per-frame uniform set, in a pass this cache never touches. The CPU path stays as the headless fallback — `create_local_rendering_device()` is null there — and as the reference a test compares against. The dispatch is **main-thread**, because a local device refuses every call from a worker thread; `gpu_available()` is both the availability test and the answer to which thread may bake |
### Temperature

| | |
|---|---|
| `static heat_capacity(atmosphere, materials) -> float` | the mix's specific heat, J/(kg·K) — **mass-weighted**, unlike every other mix here, because it is per kilogram. From `StoichonSpecies.heat_capacity` |
| `static lapse_rate(atmosphere, materials, gravity) -> float` | the dry adiabatic lapse rate, `g/c_p`, K/m. **Derived, and a real check**: Earth's composition and gravity give 9.72 K/km against a textbook 9.8; Venus 10.46 against 10.5; Mars 4.43 against 4.4 |
| `static greenhouse_optical_depth(atmosphere, materials, gravity) -> float` | `sum(kappa_i * column_i)` over the infrared, where `column_i = x_i * (M_i/m-bar) * (p_surface/g)`. `kappa` is `StoichonSpecies.greenhouse[0]`, and is **explicitly zero** for the gases transparent in the infrared, so "known transparent" and "not known" do not look alike |
| `static surface_temperature(atmosphere, materials, gravity, equilibrium) -> float` | **the greenhouse**: `T_eff * (1 + 3*tau/4)^(1/4)`, the grey-atmosphere result |
| `static reference_temperature(body, materials, luminosity, distance) -> float` | **what everything reads.** A content pin first, then the greenhouse, then plain equilibrium. See **Calibration** below |
| `static tropopause_temperature(equilibrium) -> float` | the grey-atmosphere skin temperature, `2^-1/4 * T_eff` = 0.8409 |
| `static temperature_at(height, surface_temperature, lapse, tropopause_temperature) -> float` | the profile: the adiabat down from the tropopause, flat above it |

**Calibration, and what is checked against what.** Three infrared absorptivities are each fixed
against one measured surface temperature — water vapour against Earth's 288 K, CO₂ against Venus's
737 K, methane against Titan's 94 K — and then **Mars and Triton are untouched checks**: Mars derives
212.9 K against ~210 (its residual is its albedo, not its greenhouse) and Triton 41.6 against 38, with
a greenhouse of zero, which is right for a body with almost no air. The absorbers are ordered as
physics says (H₂O ≫ CH₄ > CO₂), and N₂, O₂, Ar, He and H₂ are zero — which is why Earth is warmed by
1% water vapour rather than by the 78% nitrogen under it.

**A season is free.** Insolation is evaluated at the body's *current* orbit position, so Earth swings
4.2 K between perihelion and aphelion and sits 2.2 K above its own mean at J2000. Nothing models a
season — it falls out of asking the orbit for a position.

**Two named limitations, both in the sky itself.**

1. The adiabat is **dry**, so Earth's tropopause comes out 4 km low. Moist convection is the fix;
   cloud *bases* are unaffected.
2. The sky is **single-scattering only**, which is why **Venus renders nearly black** at an optical
   depth of 16.6. The real surface is a diffuse **3-3.5 klux** orange dome — about **2.5%** of the
   sunlight gets through 92 bar of CO₂, per the Venera landers. One scattering event cannot make that
   dome; multiple scattering is the fix.
A third limitation used to sit here — the exposure exposed for the light at the *top* of the air rather
than at the observer, worth a factor of forty on Venus — and **`StoichonExposurePass` closed it** by
metering the finished frame instead of the model: the air is in the buffer before the metre reads it. See
`Notes/Projects/Programming/Stoichon/Lighting and Exposure.md` §3a for the reasoning and §6a for the
meter.

| `StoichonAtmosphereModel` | `model/atmosphere_model.gd` — the air's scattering and its **condensation levels**: `static rayleigh_coefficient(atmosphere, materials, temperature)` (the per-channel `kRlh` the sky shader takes, summed as each species' cross-section times its number density), `static absorption_coefficient(...)` and `static single_scatter_albedo(...)` (the visible absorbers — ozone so far — and `w = scatter/extinct`), `static condensation_levels(atmosphere, materials, gravity, equilibrium, body)` (**`body` is optional**, and where it carries `overrides.mean_surface_temperature` that pinned temperature IS the surface — ignoring it was the bug that kept the giants from having a deck at all, since `sol.tres` has carried Jupiter's 165 K since it was authored), `static condensation_temperature_at(material, fraction, total_pressure)` (**Clausius-Clapeyron at the species' PARTIAL pressure**, which is worth 80 K on Jupiter's ammonia: 263 Pa condenses it at 159 K, not the 1-atm 240 K) (**where a cloud deck sits**, derived from where a species reaches its `condensation_temperature`; returns per species a `Condensation` with a `Regime` of `LEVEL`, `DEEP` or `NONE` — **`DEEP` means it genuinely condenses but below the depth the model represents** (`MODELLED_PRESSURE_MULTIPLE`, one stated calibration and nothing per body, so a generated system cannot author an impossible depth), `NONE` means the troposphere never gets cold enough. **A level's `height` may be NEGATIVE**: the model's datum is the reference pressure, not a surface, so a gas giant's water cloud is a real deck at −43 km and 7 bar. `temperature_at` extends the adiabat below the datum for the same reason — the clamp at zero height is what made every sub-datum deck inexpressible) — **and it now says HOW each level formed**: `Condensation.formation` is `CONDENSATION` for a gas in the mix, `REACTION` for a product that is *not* in the mix and exists only where **all** of its `StoichonSpecies.formed_from` reactants are present (ammonium hydrosulphide is NH3 and H2S meeting at a level, not a gas anyone puts in an atmosphere), or **`DEPOSITION` for a gas's own solid form — the ice sheet at the TOP of the convective column** (2026-11-03). That level's height is the tropopause itself, `(surface − ceiling)/Γ`, which is where `temperature_at` stops cooling and where rising air stops rising: **the cold trap, which is why cirrus is a thin sheet up there while cumulus is a lumpy deck at the base**, and why it needs no authored altitude. It is gated on the ceiling being below the solid's `melting_temperature` (the only honest test — a saturated column can hold only ONE water cloud, so a second lapse crossing does not exist), and it is **not capped by the tropopause**, because the cap is `(surface − ceiling)/Γ − height`, exactly zero up there — routing it through `_level_for` would collapse the node onto its own base. Earth: water at 1.4 km, ice at **7.7 km in a 779 m sheet**. **And since 2026-10-20 it says how DEEP the deck is**: `Condensation.thickness` is the **condensate scale height** `(R/L)·T_base²/Γ` — the height over which the saturation mixing ratio falls by e, from Clausius-Clapeyron along the body's own lapse, capped by the tropopause so a cloud cannot rise past it — **except a `DEPOSITION` level, which sits AT the tropopause and is evaluated at that temperature, uncapped**). Derived, so `StoichonCloudLayer` carries no thickness; zero for a regime that is not `LEVEL`, and zero for a species with no `latent_heat` (this module's *not stated*). Measured: **Earth 1,604 m, Jupiter 3,969 m, Venus 160 m** — Earth and Jupiter are the order of the real decks (Venus's miss is its photochemical H₂SO₄, and its base sits *on* the tropopause so the cap binds rather than the scale). A species that is both an input and a product gets one level, not two, `static pressure_at(height, surface_pressure, scale_height)` (**hydrostatic on ONE scale height, good for about two and no further** — see the note below), `static scale_height(...)` (`kT/(m-bar g)`), `static shell_reach(...)` (**how many scale heights of air to draw** — see **The sky**), `static surface_gravity(body)`, `static reference_temperature(...)` (what content **pinned**, or equilibrium temperature), `static equilibrium_temperature(...)` (§3.6's first row, the placeholder), `static radiative_equilibrium(absorbed_flux)` (`(F/σ)^¼` — the one law both the planet's equilibrium temperature and the ship's own temperature hang on, the caller supplying the absorbed flux), `static sky_scale(illuminance)`, `static coverage(...)`, and **the air's own reflection**: `static clear_sky_albedo(atmosphere, materials, gravity)` returns the per-channel fraction of starlight a cloudless sky scatters back — `0.5 * omega * (1 - exp(-tau))` with `tau = k(1/m) * H`, the half being the Rayleigh phase function's up/down symmetry and `omega` separating what is scattered from what is absorbed — and `static clear_sky_scalar(...)` weights the three channels (equal weights by default, which is a *stated* simplification: this is an energy question so luminance would be wrong, and the right weights are Planck at the star's effective temperature). **It takes no temperature and that is a result rather than a simplification**: the optical depth is `[sigma p / kT] * [kT / m-bar g] = sigma p / (m-bar g)`, so the temperature cancels exactly — which is also what stops `bond_albedo` depending on itself through the equilibrium temperature computed *from* it. **Aerosols are excluded on purpose:** `MIE_COEFFICIENT` is an Earth-authored volume coefficient applied to every body by the sky shader, and counting it here gave 1.4 Pa Triton an aerosol optical depth of 0.30, pushing its clear-sky albedo past 1.0 and every temperature on it to NaN. Dropping it took Earth's air from 0.123 to **0.055 against a published 0.059**. **`static conditions_at(atmosphere, materials, gravity, equilibrium, height, body)` is THE AIR WHERE THE EYE IS** — pressure and temperature at a height above the surface, with the surface temperature, the lapse rate, the tropopause and the scale height all derived inside from the two inputs a caller can be trusted with, because `condensation_levels` already showed what one inconsistently-passed part costs (the 518 K Venus). A pinned `mean_surface_temperature` is the surface, exactly as for a deck. Its limits are the profile's, not its own: one exponential for pressure, and a dry adiabat that flattens at the tropopause rather than warming above it. **No clamp at the datum**: a negative height continues below the 1-bar reference by the same laws (as `temperature_at` does), so a descent to a gas giant's deepest deck reads that deck's own pressure and temperature. Read by `StoichonSystemScene.conditions_at`, which is what the HUD's sensor column shows |
| | **Three conventions the deck derivation rests on, and every one was got wrong once.** The tropopause is the skin temperature of the **equilibrium** temperature (`tropopause_temperature(equilibrium)`), not of the greenhouse-adjusted surface — passing it the surface put the ceiling 28 K too warm, and `temperature_at`, `surface_temperature` and `condensation_levels` now share the one pairing. And the deck check is a **height** against the literature's altitude ranges, because `pressure_at` cannot span more than a couple of scale heights: Earth's cloud base comes to 0.82 bar against a real ~0.9, Venus's to 3.5 against a real ~0.7–1. And **`condensation_levels`' `equilibrium` argument must be `equilibrium_temperature()`, never `reference_temperature()`** — the latter returns what content *pinned*, and passing a pinned 737 K Venus here raises the tropopause to 620 K and returns `NONE` for every species, deleting the planet's deck (measured 2026-10-20) |

**Calibrated against measured Bond albedos** (`test_surface.gd`): Luna 0.120 vs 0.110 measured,
Earth **0.302 vs 0.306**, Venus 0.760 vs 0.760, Jupiter 0.520 vs 0.503, Saturn 0.340, Uranus 0.300,
Neptune 0.290. Earth *without* its deck derives 0.081, which is what the deck exists for.

Known data limitation, named rather than fudged: **one `regolith` material cannot be Moon-dark
(0.11), Mercury-darker (0.088) and Mars-bright (0.25) at once**, so the airless bodies carry a wider
tolerance. Io and Europa are not asserted at all — their bright frosts (SO₂ in particular) need their
own species and verified albedos.

Shared with the scene: the colour the renderer draws is `StoichonSurfaceModel.color`, unless content
pinned `surface_color`. A body with neither surface nor deck gets `UNPINNED_COLOR`, deliberately
unlovely so a placeholder is never mistaken for a result.

## Lighting

`addons/stoichon/lighting/` — the star as a physical light source, and the camera that exposes for it.

A fixed light energy cannot work across a solar system: Mercury to Neptune is **6,000:1**, about 12.6
stops, before surface albedo. So the star's light is set in **lux** and the camera exposes. The same
code lights every distance; nothing is hand-tuned per location.

**Requires `rendering/lights_and_shadows/use_physical_light_units = true`** in `project.godot`. With
it off, Godot ignores `light_intensity_lux` entirely and every number below is correct and invisible.

### `StoichonRadiance` — `RefCounted` (static)

`render/radiance.gd`, with its shader half in `render/radiance.gdshaderinc` (one constant, and a test that the two
agree). **The frame's currency**: every value written into the 3D buffer is lifted by `GAIN = 2048`, because the buffer is
`R16G16B16A16_SFLOAT` and a space scene uses the bottom of it — a magnitude-8 star wrote five levels and everything past
magnitude 8.4 wrote **zero**, which no exposure can lift. `StoichonExposurePass` divides the same constant back out of
both the metre and the apply, so the picture is unchanged and the float has mantissa. A power of two, so the multiply is
exact; the ceiling binds it (the star's disc is `24 × white`, and `24 × 2048 = 49,152` inside the format's `65,504`).

| | |
|---|---|
| `GAIN` | **2048.0.** Must equal `RADIANCE_GAIN` in the include. |
| `UNIT_LUX_PER_SR` | `100,000 / pi` — Godot's unit: a white Lambertian under `REFERENCE_LUX` renders as 1.0 |
| `frame(lux_per_sr) -> float` | a radiance, as the number the frame holds: `x · GAIN / UNIT_LUX_PER_SR` |
| `light_lux(lux) -> float` | an illuminance, as the energy a Godot light or the ambient is set from: `x · GAIN` |
| `frame_from_illuminance(value) -> float` | a value already in the frame's currency from an illuminance, lifted — `sky_scale`'s building block |

**What is lifted, and what is not, audited 2026-12-11 against `fb06c73`.** Lifted: the star's light on every surface
(`light_lux`, so a reflectance becomes radiance by multiplying it); a body's point of light (`frame(radiance)`, then
sRGB-encoded because `albedo_color` decodes); the air's in-scatter and the sea's and the deck's sky reflection
(`sky_scale`); the ring sheet and its particles (`light_lux`); the sky's stars, the band and the deep-sky objects (the
include, plus their own display gains); the planetshine (`frame(E/pi)`); and the night-side ambient. **A reflectance is
never lifted** — `ALBEDO` is a fraction of a light and is lifted *through* the light.

**The one value still below the buffer's floor is the night-side ambient**: lifted to `4.1e-6` against a smallest-normal
of `6.1e-5`, so it writes zero. `fb06c73`'s own message defers it — *"the editorial floor the October notes left open, a
judgement about how dark a dark side is"* — and `Implemented/Night Side Light Plan.md` §4a-i records that it is the same
decision as the display gain the sky already uses.

### `StoichonStarLight` — `RefCounted`

| Member | |
|---|---|
| `LUMINOUS_EFFICACY` | 94 lm/W for sunlight; a constant, with a Planck-derived value as a later refinement |
| `luminosity`, `light: DirectionalLight3D` | |
| `create(parent, luminosity, temperature, radius) -> DirectionalLight3D` | sets `light_temperature` and keeps the star's radius. The `light_angular_distance` is **not** set here — it follows the observer's distance, so `aim_at` sets it |
| `static angular_radius(...)` | see `StoichonStarModel` |
| `static irradiance(luminosity, distance) -> float` | W/m² — the solar constant, 1361, at 1 au |
| `static illuminance(luminosity, distance) -> float` | lux — 128,000 at 1 au |
| `aim_at(observer_position, star_position) -> void` | aims the light and sets its strength **and its angular size** for that distance — the disk is a fact about the same distance, so 0.533° at one au is where it lands rather than where it is pinned |

### `StoichonExposure` — `RefCounted`

**The window and the rate live here; the frame is metered.** `StoichonExposurePass` reads the rendered
pixels and applies one multiplier to them — the `Lighting` section below has the mechanism. What is left
in this class is what the pass cannot own: the two ends of the window, the adaptation rate, the reference
lux the ambient is expressed in, and the camera attributes that must stay attached at identity.

**It is not Godot's auto-exposure**, which averages the frame with **no metering mode** at all — the API
is `enabled`, `scale`, `speed` and an EV clamp, and nothing else — so a frame of empty space with one lit
body drives it the only way it can: white. The pass is the metered replacement for that, not for this.

| Member | |
|---|---|
| `REFERENCE_LUX` | 100,000 — Godot's own default for `light_intensity_lux`, so a multiplier of 1.0 means "the light Godot considers normal" |
| `MIN_MULTIPLIER` | **1/π** — **fully light-adapted**, the floor the exposure may not stop down past. Past a scene luminance of `LIGHT_ADAPTED_LUMINANCE` (100,000 lux/sr, sunlit snow) the eye has nowhere left to go, and that is what being dazzled *is*; a picture that stops down further is modelling a state that does not exist. A sunlit surface filling the view lands at 2.5 and the day sky with the Sun in it at 0.45, both inside it — **the Sun starts to dazzle inside about 0.83 au**, so Venus and Mercury reach the floor and nothing further out does |
| `MAX_MULTIPLIER` | the top of the same range: **32 stops** above the floor, the wide end of what a human eye spans. Not a state of anything on its own — it is the ceiling the pass's metre clamps its gain to. **The ceiling in force is the setting `exposure.range_stops`**, in stops above the floor: 32.0 is this value and 0.0 allows no boost. Derived from the floor rather than written beside anything, so the floor cannot be dragged around by the ceiling |
| `max_multiplier_for_stops(stops)` | `MIN_MULTIPLIER * 2^stops` — the arithmetic behind `exposure.range_stops`, so the setting and the window cannot disagree. Pinned by test against `MAX_MULTIPLIER` at 32.0 |
| `ADAPTATION_RATE` | how fast exposure follows a change, per second |
| `attributes: CameraAttributesPhysical` | **auto-exposure off**; assign to `Camera3D.attributes` |
| `identity() -> void` | put the camera's multiplier at 1.0, because the pass applies it frame-wide |
| `static set_ambient_illuminance(environment, lux)` | the night side's light, from the star field's own summed illuminance |
| `static configure(environment)` | AgX, **both** white points, the ambient, `glow_*` |

**The white point is set twice, and that is not belt-and-braces.** AgX *ignores* `tonemap_white` —
the engine says so in as many words — so the exposure's derivation was being written against a
white of 6.0 while the curve ran at its own default of **16.29**. `tonemap_white` and
`tonemap_agx_white` are both set, and a test asserts the two are equal, so a mode change cannot move
the curve out from under the exposure silently. **The magnitude is small** and worth stating so nobody
expected more: the white parameter shapes the curve's shoulder only, so on our numbers Sirius moves
about 4% and the faint half of the field does not move at all. It is a consistency fix, not a
brightness one — an earlier version of this paragraph claimed 2.72×, taken from the class reference's
description of `tonemap_white`, and that is not what the shader does.

**A luminance, not an irradiance — and that is why the metre meters.** The light falling where the
observer *is* is an irradiance; adaptation follows the **luminance** of what they are looking at. Conflating
the two produced two reports: looking at Sol from Saturn's distance faded the whole sky 122×, and a planet
filling the frame did not stop the exposure down at all, so flying close to Saturn was blown out. The
physics chain that answered it from the scene — the view integrated as each source's radiance weighted by
its share of it — was superseded on 2026-10-21 by metering the rendered frame, which answers the same
question from the picture and needs no policy about which bodies count. `Lighting and Exposure` §3a has the
argument.

> **The dark-adapted multiplier is gone — removed 2026-10-16, and this is why.**
>
> `DARK_ADAPTED_MULTIPLIER` arrived with the sky itself (2026-10-14), as "an exposure that can reach
> it", and was re-anchored 8,000 → 800,000 the same day while hunting a 126× discrepancy. Its *value*
> was a fudge and the history said so, but its *status* was not: it wore the clothes of physics for a
> session and a half, and **two different claims hid behind each other** — that the shader's numbers
> were right, and that the picture was right. The first was true, the second was not, and the second
> borrowed the first's authority.
>
> It was the compensation for a calibrated sky looking too dim, and it went when the pass made it
> unnecessary: `StoichonExposurePass` meters the finished frame and applies one multiplier to it, so
> the frame's exposure is decided by **what is on the screen**, not by an anchor computed from the
> light at the observer. Nothing replaced it — that is the point.
>
> What the paragraph recorded that still stands: the naked-eye range really is Sirius at V = −1.44
> down to the 6.5th magnitude, **7.94 magnitudes, 1,502:1**, and the scene is rendered in the
> published values with the EV doing the adapting. That is the shape Evert asked for on 2026-10-16:
> *"I want the scene to be rendered scientifically correct, THEN apply the EV pass to make dim things
> visible, or bright things resolvable."*
>
> What remains in `StoichonExposure` is the light-adapted floor (`MIN_MULTIPLIER`) and the ceiling
> (`MAX_MULTIPLIER`, moved by `exposure.range_stops`) — both states of the eye, neither a compensation.

**The ambient is the star field's own light, summed from the catalogue** — `AMBIENT_SOURCE_COLOR`, with
its energy set each time `sky.star_depth` changes from `StoichonStarSky.illuminance()`. It is *not*
`AMBIENT_SOURCE_BG`: Godot builds that ambient from a radiance **cubemap**, and a sky of point sources
cannot be represented in one. The sky is still the light source; it is not asked to travel through a
cubemap to say so. Evert, 2026-10-14: *"The sky should be the ambient light source."*

**The ambient is re-applied, not new**, and the Lambert phase function travelled back with it. The
ambient went in with `97d802d` and was rolled back the same day, then put back on its own in `a09ccff`;
the phase function was restored on its own later (phase 1a of the mesh LOD work) — so of the two changes
that travelled with that rollback, **only the stand-down in the star shader's radiance pass is still not
in the tree.** The stand-down was never needed by this in any case: `AMBIENT_SOURCE_COLOR` does not read
the cubemap, which is `update_ubo`'s own `use_ambient_cubemap` flag.

**The energy is in `REFERENCE_LUX`'s units, and both halves of that convention are now measured.**
`tests/probe_ambient.gd` (2026-10-15) found `ambient_light_energy` maps **1:1** to a white Lambertian's
outgoing radiance — energy 1.0 is white — but that the ambient is **not dark-adapted**: exposure ×1,
×1000 and ×80000 give byte-identical pixels, because the shader reads
`ambient_light_color_energy.rgb` with no exposure factor while the sky's cubemap branch is multiplied by
`IBL_exposure_normalization`. `tests/probe_range.gd` then measured the *light's* constant at
**~95,700 lux per unit** (flat within ±3% over four stops), so `REFERENCE_LUX` is about 4.5% high. Both
are consistent everywhere, so nothing looks wrong — and both were inferred before they were measured.
**A 2e-9 starlight ambient renders as exactly byte 0**: the 3D buffer is `RGBA16F`, whose floor is
0.006 lux. See the plan §6a and §11.

**The star is a source, not a reflector**: it cannot be brought into range without making everything
else black, so it is allowed to clip and `glow_*` handles how that reads. Nothing here exposes for it.

### `StoichonExposurePass` — `CompositorEffect`

`lighting/exposure_pass.gd`. **The frame-wide exposure**: the metre and the multiply in one compute pass at
`POST_TRANSPARENT`, which the class reference documents as running *"before any built-in post-processing
effects"* — so Godot's glow and tonemap both see what it wrote.

| | |
|---|---|
| **sample** | `SAMPLES_X × SAMPLES_Y` (32×18) invocations, each averaging its own block of the frame. **Every texel is capped at `CAP`** before the block mean is taken, then that mean is weighted by `StoichonExposureMeter`'s radial profile. Writes `(weighted, weight)` per cell. |
| **finalize** | one invocation: the weighted mean, `TARGET_AVERAGE / mean` clamped to `StoichonExposure`'s window, then the temporal lerp against the previous frame. **A mean of zero pins at the ceiling** rather than dividing. |
| **apply** | the frame × that one number. Alpha is left alone — it is coverage, not light. |
| `frame_delta` | **set by the game each frame.** There is no delta inside `_render_callback`, and a wall clock there would read the render thread's timing rather than the frame's. |
| `status()` | the instrument: whether it built, and how many frames it has dispatched. |

**The reduction is coarse on purpose** — 576 cells of ~60×60 texels at 1080p is ~37k reads against ~2M for
every texel, and the weight profile is smooth at that resolution. Capping per *texel* rather than per block
is what keeps the cap meaning what it means on the CPU.

**Three preconditions, each measured:** the camera attributes must stay **attached** (`attributes = null`
puts the engine's lux convention out of the pipeline and renders ~95× bright); `Environment.tonemap_exposure`
must stay **1.0**, because the glow applies the exposure itself (`copy.glsl:195`) and an exposure in both
places is applied twice; and `StoichonExposure.identity()` is what puts the camera side at 1.0.

**Verified in the running game**, not only in a probe: `tests/probe_frame_exposure.gd` toggles the effect's
inherited `enabled` flag inside one run and finds the frame's centre luminance moving ×0.86 — the A/B is
within a run because the screenshot rig's noise floor is ~2.24% and would have to be ruled out across two.
**Whether the metre's value is the right one is a judgement about a picture**, and `tests/run.sh` cannot
make it: the suite is `--headless`, where there is no `RenderingDevice` at all.

### `StoichonExposureMeter` — `RefCounted` (static)

`lighting/exposure_meter.gd`. **The frame metre**: one exposure number read from the rendered pixels,
which is what `StoichonExposure`'s adaptation targets once Track B3/B4 land. Pure arithmetic — the caller
supplies luminances and gets a multiplier — so its behaviour is checkable headlessly
(`tests/test_meter.gd`, 23 checks, mutation-checked against a uniform weight).

| | |
|---|---|
| `weight(offset) -> float` | `exp(-(r/SIGMA)^2)`, with `r` in **half-diagonal units** — the centre is 1 and a corner 0.0019. Monotonic in the radius, and steep enough that a bright thing at the perimeter "contributes only a little" |
| `weighted_mean(samples, width, height) -> float` | the **capped**, weighted mean of a row-major grid. The centre is the grid's own centre, so the weighting is the same shape at any reduction |
| `target_multiplier(mean) -> float` | `TARGET_AVERAGE / mean`, clamped to `StoichonExposure.MIN_MULTIPLIER`…`MAX_MULTIPLIER` — the same 32-stop window, so nothing here can run away. A mean of zero **pins at the ceiling** rather than dividing by it |
| `SIGMA` | **0.4.** The one look value here, and the only number that could be tuned without anything becoming wrong: the weights are normalised, so a uniformly lit frame returns its own brightness whatever this is — only the selectivity moves |
| `CAP` | **1.0**, the reference white. Anything brighter **counts as white**, so a source saturates the metre but cannot own it. This is frame control, *not* protection for the star's brightness — a disc at 24× white survives any realistic dim, because 4.5 stops brings 24 down to 1.0 and it is still clipping |
| `TARGET_AVERAGE` | **0.18**, middle grey. Derived as far as it can be: an 18%-grey surface lit at `REFERENCE_LUX` reads about 0.23 in this currency, so the metre is **neutral on an ordinarily-lit scene** and moves only when the light or the composition is unusual |

**The requirement it implements** (Evert, 2026-10-15): a full-screen, **centre-weighted** metre — *"if I
point my camera at a bright object, the entire frame dims, but if that same object is only a small part of
the perimeter, it should only contribute a little"* — and **no location term at all**. `tests/test_meter.gd`
asserts that as a **comparison between two frames that differ only in where the bright block is**, because
a metre with no weighting passes every other check and fails exactly those two — which is the metre Godot
ships, and the reason metered exposure failed here once. Design, measurements and the four acceptance
tests: vault `Stoichon/Lighting Plan` §6a and §9.

### The star's numbers

Luminosity and effective temperature come from `StoichonStarModel` — see **Derivation — `model/`**
under Solar system above.

## Render layers

**The transparent stack is a declared contract, and an order that is a tie is not an order.** Godot sorts
transparent draws by `render_priority` and then by distance from the camera to the instance's **AABB centre** — and
every layer of a planet is centred on that planet, so their distances are equal to the metre and equal priority
means *no* order at all. That is also why two bodies' shells, both centred on their own planets, cannot be ordered
against each other by distance: hence bands.

**And the stack is per BODY, not one list for the system.** `StoichonSystemScene._assign_transparent_bands()`
sorts every body that is actually *drawn* by its distance to the eye and gives it a **band** of sixteen slots:
the farthest band first, the nearest last. Inside a band, with `n` the body's own number of cloud decks —
`StoichonSystemScene.band_layout()` is the record, and this table is its reader:

| Draw | Eye outside the body's air | Eye inside it |
|---|---|---|
| the air shell | **+0** | **+2** |
| cloud decks, one per condensed species | **+1 … +n**, in the order the eye gave them | **+3 … +n+2** |
| a ring's dust sheet | **+n+1** | **+0** |
| a ring's rocks, and a belt's | **+n+2** | **+1** |
| **the local cloud volume** | **+n+3** | **+n+3** |

**The local cloud volume** — `StoichonCloudVolume`, one per non-haze deck with a slab, and the only thing in the engine that draws a *medium*. Read this block as one contract; each line of it has been broken once.

**It is LAST in the band, above the decks and above the ring, with `depth_test_disabled`.** Evert, 2026-12-12: *"the volumetric shader needs to draw last, on top of all the other shaders."* The deck is `depth_draw_always` so the air's march can stop at it, and the proxy's far wall sits at the **same distance** as that shell — anything earlier would be depth-rejected after the vertex stage: submitted, paid for, and invisible. A medium the eye is inside is nearer than anything behind it.

**The proxy is a SPHERE on the eye, of radius `4 × fade_range(thickness, tau)`.** The deck's near fade is a function of distance from the eye, so the hole it leaves is a ball and a prism cannot fill it. Four because **`near_range` is exactly one optical depth** (`fade_range` is `thickness / tau`): at two, a ray crosses two e-foldings and mid-cloud sits at T = 0.47 — see-through; at four it is **T = 0.0025**. The window is `1 − smoothstep(0.5r, r, |offset|)`: full strength across the hollowed ball, then an equal distance of falloff, so the medium covers **more** than the hole rather than exactly it.

**The density is a function of a POINT, in three axes.** `textureLod(cover, …)` at the sample's direction carries the weather; the vertical profile carries the slab; `fnl_fbm3_banded(p, …)` — FastNoiseLite's OpenSimplex2S **in 3D**, from `noise.gdshaderinc`, the same generator the deck's eddies come from — carries the structure. **`p` is the sample in the BODY's frame, never the offset from the proxy**: the ball travels with the camera, and a noise sampled at that offset travels with it too, which reads as a screen effect rather than as weather.

**The coverage ramp's FORM differs from the deck's, and its WIDTH does not.** It is `smoothstep(threshold − feather, threshold, field)`, saturating **at** the threshold. Same reasoning as `PROFILE_MEAN`: both ends of that ramp are requirements. The upper end is the **white-out** — a symmetric ramp whose width is widened moves its saturation point outward, so a thick cumulus stops carrying the layer's full depth and the horizon comes back through it (*"everything should be invisible because of the water vapour obscuring everything, literally a fog"*). The lower end is the **silhouette** — coverage begins at `threshold − feather`, so a wider tail reaches cloud into every clear patch (*"volumetric clouds when flying through clear patches in between clouds on both layers"*). `feather` is therefore the deck's own `DECK_SOFTNESS`, 0.05, and the volume has no width of its own. `tests/test_cloud_volume.gd` pins both: the form in the shader source, and the width against the deck's constant.

**The vertical profile is `max(1 − altitude, 0) · step(0, altitude)`** — dense at the condensation level, thinning linearly upward, with a **hard base** because the base of a cloud is an edge and not a gradient. **The extinction is normalised so the vertical column comes back to `tau_full`**: `σ = tau_full / (thickness · PROFILE_MEAN)`, PROFILE_MEAN 0.5. `tau_full` is the layer's optical depth *at a full column*, so the integral must return it; missing that put the volume at **half** the layer's depth (1.151 against the deck's 2.303) and every tuning pass before it was compensating for a factor.

**The 3D detail ERODES and never adds** — `field -= (1 − detail) · strength · (1 − solid)`. A symmetric `(detail − 0.5)` lifts a sub-threshold field over the threshold as readily as it hollows one below it, so clear air grew wisps the weather map does not contain. Scaling by `(1 − solid)` means it bites where the cloud is thin and leaves the core alone, which is the feathered outline a cumulus has. **Its size is the LAYER's**, `thickness · 0.385` floored at 150 m: convective cells have an aspect ratio near 1, and `thickness` comes from `(R/L)·T_base²/Γ` capped by the tropopause, so it already differs by material and temperature. The 0.385 is anchored so **Earth's cirrus keeps the 300 m it had**. **Its strength follows the opacity**, `0.35 → 0.85` by `1 − e^{−τ}`: a translucent sheet stays feathery, an opaque deck reads as lumps. Measured across Sol — cirrus 300 m / 0.44, Earth's cumulus 618 m / 0.80, Jupiter 1528 and 2395 m, Saturn 3344 and 5952 m, Titan 2355 m / 0.60.

**The in-scatter is a RADIANCE, not a reflectance.** `cloud_radiance` is published by the host as `albedo · gain · sun_intensity / π` — a Lambertian of that albedo under that illuminance, in the frame's currency — because a reflectance is a *fraction of a light* and painting one into a frame that is already lit can only darken: deep inside a cloud, single scattering takes the sun's transmittance to nothing and the medium went black. The volume therefore declares neither `cloud_color` nor `ramp_gain`; those are the deck's reflectance and it reads neither.

**The light is the deck's light, seen through the same air.** `cloud_radiance · star_colour · star_air_transmittance(p, body_sun, length(p) − planet_radius, planet_radius) · lit`. The air's **per-channel** attenuation is the whole of why a cumulus at 1.5 km reads creamy and a cirrus at 7.7 km white: *"Its the same damn star, the lower clouds are colored by the scattering of light in the atmosphere."* `lit` is a four-step march toward the star through the same coverage and profile, floored at `SUN_SHAPE_FLOOR` 0.55 (**A GUESS**) — it is a *shape* knob, giving the dark interior and the bright edge a surface cannot express.

**It is drawn where the eye is in cloud, and only there.** `presence = clamp(in_cloud · 2, 0, 1) · approach`, where `in_cloud` is the map at the eye through the same ramp and `approach` runs 1 inside the slab to 0 at `near_range` outside it — the fade, not a gate. `EYE_GAIN` is 2, clamped at 1 because it multiplies the slab's own optical depth and above 1 the medium would be denser than the layer it stands for.

**Two known limits, both measured.** The march samples every `dt` metres — the ball's diameter over `steps` — and no layer in Sol reaches the four samples per billow that would draw its detail rather than alias it: Earth's cirrus is **0.14**, Titan **0.40**, the best is Saturn's water deck at **2.31**. The structure on screen is aliased noise that the ray jitter scrambles into something acceptable, and on the cirrus that accident *is* the feathery look. So any reduction of the jitter brings the boiling back, worst on the cirrus and Titan — the jitter is load-bearing, not cosmetic. A billow reconstructed correctly therefore needs the compositor pass recorded in MemPalace (`Stoichon/cloud-decks`), not a larger `steps`.

**A ring takes TWO slots, not one.** `StoichonRingView.set_priority(base)` writes the dust sheet at `base − 1` and
the rocks at `base`, so the band has to reserve the pair. Reserving one put the sheet on the slot directly under the
ring — the planet's topmost cloud deck — and two materials at one priority are ordered by nothing, so the clouds
composited over the sheet and only the rocks stayed on top. Evert, 2026-12-12: *"its the cloud layer that is drawn
over the rings."* A belt has no sheet (`tau` 0), so it leaves that slot empty.

**The rings flip on the eye, and only the rings.** A shell between the eye and a ring must composite over it (the
ring draws before the air), and a ring between the eye and a shell must composite over that (the ring draws after
it). That is exact: the test is `distance to the centre < radius + sky_top`.

**The decks never flip: they are drawn after the air in both cases.** With the deck below the air, Saturn is a
blue ball — one shell carries the whole column at an alpha near 1 and covers the deck entirely. Evert flew that
twice; `body_renderer.gd` carries the reasoning.

**Only drawn bodies take a band.** Sol has forty significant bodies and there are eight bands, so counting a body
whose shell and decks are switched off clamps the nearest and farthest onto one band — measured 2026-12-07: Saturn
and Titan shared band 7, the ring sat at 117 against Titan's deck at 114, and because the deck is the only
transparent thing here that WRITES depth and the ring the only one that READS depth without writing, the deck erased
the ring outright as Evert flew below Titan's clouds. `tests/test_rings.gd` now asserts that queue position rather
than the picture.

The depths themselves are what decides occlusion, and the three modes are not the same:
`body_deck` writes depth (`depth_draw_always`) so the air's march can stop at it; `ring_sheet` writes none; `air_shell`
writes none and tests none — it clips its own march against the depth *texture* instead, because its fragment is the
far hemisphere of the sphere and a depth test would delete it.

**The air and the first deck used to tie at 0, and the tie was a fault, not a decision.** Equal priorities with
equal depths are ordered by nothing — the alpha sort is an introsort — so Saturn's deck flickered in and out as
the camera rotated. With distinct values the deck drawn *below* the air makes Saturn a blue ball: one air shell
carries the whole column and composites at an alpha near 1, so it covers whatever is under it. The deck is drawn
**above** the air instead, which is the order the unstable tie was picking on the frames where the deck showed at
all; Evert flew it on Saturn and Earth on 2026-11-25 and it reads right.

**One order inside a band is still a painter's order, and it cannot express everything.** A shell that is *partly*
in front of a ring and partly behind it — the ring crossing the atmosphere's limb — is drawn wholly before or wholly
after it. Rings after the air makes them too bright near the limb; rings before it lets the air haze the near part of
the band. Evert lived with the latter on 2026-12-07 (*"I can live with the atmospheric trade-offs on this commit"*),
and the structural answer if it ever has to be exact is the vault's `Atmospheric Shell Stack Plan` **S3/S4**: split
the air at each deck's base and order the pieces from the eye's radius, or let the shell's march end at the ring
plane.

What the tests assert: every priority is inside **−128 … +128** (a value outside it is *refused* and the material
keeps 0, measured 2026-11-03), a band's slots keep the deck's eye-order, and every ring material draws *below* the
decks of a nearer body — the queue position whose loss erased Saturn's rings behind Titan's cloud.

**The air at 0 and the first cloud deck at 0 is what that cost.** Evert, 2026-11-15: *"I still see ordering
effects, but not always... there is more than just the atmosphere, there are cloud decks and the internal
surface of Saturn as well, and they need to be properly ordered."*

### What a body looks like

`addons/stoichon/render/` — what a body looks like, except the air and the decks: those two shaders live
in `addons/stoichon/atmosphere/` since 2026-11-30, and the two `.gdshaderinc`s they share with the ground
stay here. Everything these shaders are given comes from **the derivation**, so a shader cannot quietly
disagree with the model.

| | |
|---|---|
| `body_surface.gdshader` | **the ground: its own lit, opaque spatial shader — the field's detail per pixel over the geometry's heights.** *Where the height comes from*: the geometry carries it. Every vertex was translated radially on the CPU (the GPU heights kernel, `StoichonSurfaceGpu`) by `(height − sea_level) · amplitude` at the vertex's own **facet footprint**, and three attributes travel with the mesh — `UV` = `(height, facet footprint)`, `UV2` = the surface slope in `surface_frame`'s tangent basis. The fragment adds `surface_detail(p, footprint, UV.y, field)` — the *same include*, weighted `fade(pixel) − fade(facet)`, so the drawn height is the field at the pixel's resolution at every distance and the detail is exactly zero where the two footprints meet (the identity is asserted by `tests/test_surface_gpu.gd`). The pixel's footprint on the unit sphere is `pixel_angle · distance(eye → point) / cos(tilt)` — not the angle at the eye, and never a derivative of the wrapping uv. *The normal* is the surface's own: `normalize(p − slope)`, the vertex's slope interpolated smooth plus the detail's taken from its screen-space derivative against the tangent frame (a 2×2 solve guarded **relatively**, `1e-6·|a||b|` — a fixed determinant threshold skips the slope close to the camera, because the determinant scales as the footprint squared). No exaggeration knob: `amplitude / radius` is the relief's real proportion. *The colour* is the one measured ramp — `colour_ramp` (RGB) and `shading_ramp` (roughness, specular), 256×1 half-float images indexed by the field value through `ramp_min`/`ramp_max` (the measured extremes), a value past either end clamped. *The light*: the star's own transmission into `AO` with `AO_LIGHT_AFFECT = 1.0` (`star_transmission`), the air on the star's path per channel — brightness into `AO`, hue on `ALBEDO` at unit brightness (so the specular dims too) — a cloud deck's shadow multiplied into `AO` (`deck_shadow_factor`, culled where the ground is above the deck's base), and planetshine in `EMISSION` (`planetshine_radiance`). `flat_mode` (the flat view) and a mesh with no heights (`UV.y == 0`, no device or a failed publish) short-circuit every read to `base_color`. `pixel_angle`, `star_angle`, `body_sun`, `body_eye_local`, `air_*`, `planet_radius`, `deck_*` and `planetshine_*` are published by the renderer/scene — the shader derives nothing. |
| **the stack's order** | **`render_priority` is the EYE's, restated every frame** (`_publish_body_frame`): farthest deck from the eye first, so the near one draws last and nothing behind it is depth-rejected. A deck is `blend_mix` and writes depth, so the deck drawn later hides the one behind it — and every deck is centred on the same body, so Godot's distance sort cannot separate them. Stated once, the order was right from above and wrong from below: a half-transparent cumulus drew first and hid the ice sheet above it (Evert, 2026-12-02). The band's slots are assigned inside the body's own priority band each frame, keeping that eye-order (`+3 … +6`), so the air/deck relation is untouched |
| **the step-deep sample** | **a second tap `near_range` metres along the ray**, `textureLod` (never `texture`: the uv wraps at the antimeridian), composited behind the near sample as `1 − (1−α)(1−α_far)` with α_far halved — where the step lands in cloud the pixel thickens, where it lands in clear air it stays thin. **Faded in, not gated** — `march_weight = 1 − smoothstep(0.25·near_range, near_range, deck_footprint · planet_radius)`, because a step shorter than a pixel cannot change the picture and a gate's `if` drew a visible circle around the eye |
| **the ragged edge** | **detail finer than the map can hold, acting only on the transition band.** The map is 8 192 texels at most — 4.9 km on Earth — so an edge a few hundred metres from the eye is an arc between two texels. `body_deck.gdshader` adds `EDGE_OCTAVES` 3 octaves of the field's own generator starting `EDGE_START` 3 above the map's texel frequency (~600/300/150 m on Earth), band-limited by `deck_footprint`, and **weighted by `1 − smoothstep(0, EDGE_WIDTH·softness, \|field − threshold\|)`** — so a cloud's interior is untouched and only where the level set crosses moves. **The amplitude is a quarter of `softness`** — a ripple on the crossing, not a new field: at `EDGE_GAIN` 2.0 (twice softness, a fifth of Earth's whole band) it cut channels through cloud bodies and left small clouds. The big structure is the map's and is not to be moved. A deck with `threshold = 0` has no edge and gets none |
| **the near fade** | **the cloud around the eye goes transparent, per pixel, so crossing a deck is not a step** — the rings' rule in `ring_sheet.gdshader`, copied deliberately: a CAP on `ALPHA` (`min(alpha, near_cap)`) rather than a scale on tau, because looking along a deck `mu` is at its floor and `exp(−τ/mu)` saturates however small τ is; and the radiance falls by the same fraction the opacity lost, or the cloud stays bright while letting what is behind it through. The range is **derived per deck**: `StoichonDeckStack.fade_range(thickness, tau)` = one e-folding of optical depth along the ray, `T/τ`, bounded to `0.25·T … 4·T`. In Sol that is Earth's water 697 m, its ice sheet 3 114 m, Jupiter 2 073–2 646 m, Saturn 2 895–3 865 m, Uranus 1 835 m, Neptune 1 379 m, and **0 for a haze** (no thickness, no interior). The shader measures in METRES (`u_eye_metres`, `v_metres`), not in the radii form `eye_local` carries, because near the eye the radii form is a difference of two numbers agreeing to six digits |
| `body_deck.gdshader` | **the far regime's cloud: a baked coverage map on a shell, with its thickness as SHADING.** **A deck draws the ground's own mesh, translated to `radius + height`** — the same lattice, the same chunks, the same index array, so one tessellation serves the surface and every deck over it and a refinement cannot land in one and not the other. So the shader's model space is the ground's: metres from a near-eye origin, with the direction `VERTEX + patch_origin` and the pixel's footprint `length(fwidth(VERTEX)) / planet_radius`. **The thickness is not built, it is sampled**: the layer's base and top are both real derived radii, and the shader picks its case from the eye's own distance in top-radii (`eye_local`, divided on the host) — above the top it samples the tops; **below the base it samples where the same eye ray crosses the BASE sphere**, which is genuine parallax of thickness rather than a fudge; inside it everything is cloud. **Which face a fragment is decides how it is lit, and **`dot(p, to_eye)` says which** (2026-11-03, `18db086`; the rasteriser's `FRONT_FACING` until 2026-12-10, whose sign degenerates on edge-on triangles and lit the night-side horizon): the near side is seen from outside — the top, lit by the star — and the far side from inside — the base. The eye's own radius was the old test and it is one answer for the whole frame, so inside the band the far clouds, whose *undersides* are what you actually see there, were lit as tops against a normal pointing away from the star: black (Evert: *"the far clouds render as black where they should be white"*). The base's light is `deck_column_path()` on the **star's** ray — the same lookup that casts the shadow, so a base and the shadow it makes cannot drift (`0869cc7`, `e20a424`) — plus `UNDERSIDE_FLOOR = 0.12` standing in for the multiple scattering inside the slab that nothing here models (`e20a424`); the normal still flips so the light loop does not take the base to black. **The alpha law is where the variation lives**: `ALPHA = covered · veil · (1 − exp(−tau·thickness/mu))` — **Beer–Lambert on both faces** (2026-11-03, `a195586`): the diffusion form `1 − 1/(1 + tau)` left **30 %** of what is behind the deck at Earth's `tau = 2.3`, which is the sun's own glare through a layer the content calls 0.9 opaque. The complement relation survives; what changed is *which* transmittance, because this face composites a **beam** and not a diffuse flux. `tau_full` comes from the layer's `optical_depth`, or `−ln(1 − opacity)` where it states none, so `ALPHA` thickens at the limb and the base's transmittance and the top's opacity are one law from one texel. **And since 2026-11-03 it is ONE number for the whole deck** — `StoichonSceneBody.Deck.tau`, the same value the base's light, the ground's shadow and the ramp gain's measurement all read. It used to be two: the deck drew with `−ln(1 − the map's mean exceedance)` while the shadow cast with `−ln(1 − opacity)`, 3.07x apart on Earth and 6.81x on Neptune and the *other* way round on Titan, with no law relating them — a per-map statistic and an authored number standing in for one physical quantity. `StoichonCloudMaps.column_depth()` existed only to convert between them and is gone. One `ALBEDO = cloud_color · ramp_gain` whose mean is the calibrated albedo — a measured 0.419 over the area against 0.746 at the tops. **And the deck is lit by its SKY as well as by its star** (2026-12-10): `EMISSION = cloud_color · ramp_gain · sky_light · star_visible` on the **top face only**, where `sky_light` is `sky_reflection`'s closed form published by `apply_air()` — blue for the Rayleigh reason, a few percent of a white sunlit surface on Earth. `EMISSION` and not `ALBEDO` because the light loop multiplies `ALBEDO` by the star's `NdotL`, which is zero at the terminator — exactly where the sky is all the light there is. **And since 2026-12-10 it is lit by the MOON too**, which *is* the night side's answer: `EMISSION += cloud_color · ramp_gain · planetshine_light · star_air_transmittance(p, planetshine_direction, …) · star_transmission(p, planetshine_direction, …) · NdotL`, top face only, with the pair written every frame by `StoichonBodyRenderer.face_planetshine` from `StoichonSystemScene._planetshine` — the brightest child's `StoichonLuminance.irradiance` and the direction to it. The moon rises and sets on its own ray through the same `star_transmission` and the same dip, so a moon below the horizon lights nothing and a moon on it is yellow for the air's reason. **No noise ladder** (deleted 2026-10-29, with the ground's): it was a stand-in for structure the field already has, and a rung at 2–4 px added to a coverage field is where the banding and the extra noise came from. **The coverage is RECONSTRUCTED rather than interpolated** — `cloud_coverage.gdshaderinc`'s 4×4 Catmull-Rom, because a cloud's edge is a *level set* of the field and bilinear is C⁰, i.e. a corner at every texel boundary (the land's coastline staircase, in a different shader). The map's own width is published beside it so the texel the kernel is measured in moves with a refinement. **A HAZE LAYER wears this same shader and gets a second band scale** (2026-11-03, `47568e4`): `envelope_lobes` / `envelope_floor` / `envelope_phase` multiply `ALPHA` by a broad latitude lobe, and `envelope_lobes = 0` — every ordinary deck — skips the term outright. That is how Jupiter's broad white zones are drawn: not by changing the field's band term, which modulates the cream and brown bands, but by a veil *above* the stack whose own opacity varies over several of them. See `StoichonCloudLayer.haze`. **It draws `cull_disabled`** (`blend_mix, cull_disabled, depth_draw_always, specular_disabled`) — both faces are visible at once from inside a band, which is the fact `FRONT_FACING` above has to respect. **It writes depth where there is cloud and `discard`s where there is not**, which is what lets the air's shell clip its march at the first thing drawn without losing the air above the gaps. **And since 2026-12-10 it discards the far side of its own shell whenever the eye is outside it**, because the walk's cap is the union of every layer's horizon — a deck's triangles exist out to 10.3° where its visible cap is 4.5 — and `cull_disabled` rasterises their back faces, which the planet's depth can only hide up to its own silhouette |
| `cloud_coverage.gdshaderinc` | **the coverage field, RECONSTRUCTED rather than interpolated** — a 4×4 Catmull-Rom sample of the deck's map, in one place because **two consumers must agree**: the deck, which draws the cloud, and the ground shadow, which is the *image* of the same cloud. A cloud's edge is a level set of this field, so it is exactly as smooth as the reconstruction of it, and bilinear is C⁰ — its gradient jumps at every texel boundary, so the level set is a polyline with a corner at each one, which is the land's coastline staircase in a different shader. The kernel's weights sum to 1, so a constant field reconstructs as that constant, and **the map's own texel size is passed in** (`(1/w, 2/w)` for a 2:1 equirect) rather than assumed, because a kernel that assumed a square texel would reconstruct a different field on a 2:1 map. Minification is still the mip pyramid's business, **but the LOD is passed in rather than derived** (`cloud_coverage(map, uv, texel, lod)` samples with `textureLod`, and `cloud_uv_lod(direction, footprint, width)` computes it): the uv is built from `atan(z, x)` and so passes from 1 to 0 inside one pixel at the antimeridian, where an implicit `texture()` reads the whole map as sub-pixel and draws **one column from the coarsest mip** — a one-pixel vertical line at every distance (`e9…`, 2026-11-03). The footprint is the sphere's own pixel angle, a direction rather than a wrapping number, so it is continuous everywhere |
| `deck_shadow.gdshaderinc` | **a cloud deck's shadow on the ground and the sea — as the star's transmittance — and, since 2026-10-25, what a specular highlight owes the same cloud.** The deck's map is a coverage field and its layer states an optical depth, so together they are a *transmittance map*: `deck_column_path(p, direction, radius, with_detail)` is **one home for both rays**: the star's (which makes a shadow, and keeps the detail ladder because the ladder is what makes the edge belong to the cloud) and the eye's (which is what the surface's light must cross to be seen, and skips it — six noise evaluations, and a beam's attenuation is decided by the coarse field). It returns `thickness/mu` with the map read where that ray crosses the deck, and −1 for a ray that leaves below the horizontal. **`deck_specular_share(p, to_eye, radius)` is `exp(-x)·(1+x)` at the same `x = deck_tau·path` the shadow casts with**: the deck is drawn `blend_mix`, so the surface behind it passes at `1 - alpha`, and `alpha` is built from `two_flux`'s **diffuse** transmittance `1/(1+x)`. That is right for the ground's own colour — a cloud's base is a diffuse source — and thousands of times too much for a specular, which is a **beam**: at `x = 11.5` the diffuse answer is 8 % and a beam's is 0.001 %, which is why a solid deck looked like a wisp with the sun behind it (Evert, 2026-10-25). The result is ≤ 1 for every `x`, so it can only dim. `body_eye_local` is the eye **in body radii** — a position, not a direction, because the camera is a few radii away so the viewing angle varies across a disc. The deck's map is a coverage field and its layer states an optical depth, so together they are a *transmittance map*: The deck's map is a coverage field and its layer states an optical depth, so together they are a *transmittance map*: the lookup is the deck's own map sampled where the **star's** ray crosses the deck's shell rather than where the eye's does, a horizontal offset of `height · tan(zenith)` along the star's azimuth. `exp(-τ · thickness / mu_sun)` with the same percentile the cloud is drawn with, so a shadow cannot disagree with the cloud that casts it; a sunrise shadow is long because the offset is, not because anything was authored. **Written into `AO` and `AO_LIGHT_AFFECT` and not into a `light()`**: the clustered renderer turns ambient occlusion into a *direct-light* occlusion with `ao = mix(1.0, ao, ao_light_affect)` before the light loop (`scene_forward_clustered.glsl`), which is exactly a cloud's shadow and needs no BRDF of its own. **It cannot dim the ambient and the direct light by different amounts** — one `AO` value drives both — so "a shadow keeps the ambient" is said as a **floor**: `AO = mix(deck_shadow_floor, 1.0, transmittance)`, with `StoichonBodyRenderer.DECK_SHADOW_FLOOR` = **0.45**, i.e. a shadow removes a little over half the light and reads as shade rather than night. The physical reason a shadow keeps light at all is multiple scattering — a cloud's base is a bright diffuse source overhead — which nothing here models, because the ambient is a *constant* and not a sky probe. When the lighting plan gives the ambient an actual sky, the floor goes and the ambient is simply lit by what is above it; the other upgrade path is a `light()` override, which costs the PBR the surface was tuned with. Included by **both** the land and the sea, and the two cannot drift. **The field it thresholds is the same one the cloud draws, reconstructed the same way**: the map alone (the ladder is gone from both), sampled through the same `cloud_coverage.gdshaderinc` kernel with the same published width — so a shadow sharpens when the cloud does and cannot be a different cloud from the one casting it. `τ` comes from the layer's `optical_depth`, or `−ln(1 − opacity)` where it states none, because that is what "how opaque it is where it covers" already means. `deck_tau = 0` is every body with no deck, and it makes the path a uniform branch. **Since 2026-11-01 the shadow is culled where the ground has risen above the deck's base** (Evert: *"we need to cull the shadowmap so that it does not show when the land is taller than the base of the clouds"*): land standing up through a band is not under it, and shading a summit the cloud is wrapped around draws a contour along every ridge that crosses the base. `deck_base` is published beside `deck_height`, and the share is `mix(1.0, shadow, 1 - smoothstep(deck_base - 150 m, deck_base, altitude))` — soft, because the terrain crosses the base at every ridge. The altitude is the fragment's own radius less the datum, **carried from `vertex()` as a varying**: `VERTEX` is model space there and view space in `fragment()`, so measuring it later gives a distance from the camera. **Every deck is lit by ITS OWN slab** (2026-11-03): `_publish_deck_shadow` writes a deck's own map and its own `Deck.tau` to that deck's material, and the ground and the sea take the SHADOWING deck's `tau` alone. Handing the shadowing deck's numbers to every deck material was invisible while a body had one deck and wrong the moment it had two — Earth's ice sheet, its own τ 0.2, was darkened by the water deck's 2.30 and read as a shadow it was not casting, and the giants' ammonia decks were lit at their water decks' τ from the day their stacks existed |
| `star_transmission.gdshaderinc` | **how much of the star reaches a point on a body's surface — twice over: whether the body is in the way, and what the air took.** *Occlusion*: the fraction of the star's own disk above the point's horizon, written into `AO` with `AO_LIGHT_AFFECT = 1.0` — the same direct-light slot `deck_shadow` uses, and the two multiply. A point on a sphere sees the star iff the sphere's *own* normal does, so no tilted shading normal (the surface's relief is a fiction) can light a fragment the geometry says is in shadow, which is what stopped the lit coastlines in the dark half. A **fraction and not a step**, because the star is a disk: the disk-above-a-line area at `t = −elevation/half_width`, `half_width = max(star_angle, pixel_angle/2)` — the physical penumbra where a pixel can resolve it, the filtered step where it cannot. `star_angle` is `asin(R_star/d)` from `StoichonLod.angular_radius`, the call `light_angular_distance` already makes and 77x across Sol. *Extinction*: `exp(-τ)` along the **star's own ray**, per channel, scaling `ALBEDO` — the air in the light path on the way *in*, not only along the eye ray. τ is the vertical column above the point (`H·exp(-h/H)`) times a **closed-form spherical air mass**, `1/sqrt(μ² + 2H/(πR))`: 1 overhead, 34 at the horizon against Chapman's 38, within ~20 % between, six operations and no loop. The horizon is the point's **own**, offset by `sqrt(1 − (R/(R+h))²)` — 1.2° at 1.4 km, 2.8° at Earth's ice sheet — which is why a cloud stays lit after the ground beneath it has gone dark. **Since 2026-12-10 that dip is `air_optics.gdshaderinc`'s `cloud_air_dip` and the OCCLUSION reads it too**, as `star_transmission(up, sun, pixel_angle, solid_radius)`; with the dip only in the transmittance the sunset light kept arriving for two degrees of arc after the occlusion had zeroed it, so Earth's cirrus went from near-white to dark without ever passing through its colour. One function, so the two halves of the light cannot disagree about where the horizon is. The law is `StoichonAtmosphereModel.sun_transmittance`, tested there; this is its transcription. `air_*` are `body.air`'s own numbers, published once at build, so the ground and the march cannot disagree about how thick the air is. **The view transmittance is NOT here** — `air_shell.gdshader` owns it — and zero coefficients are an airless body, with no branch. Included by the land, the sea and the decks, and it declares `body_sun`, so it must come **before** `deck_shadow.gdshaderinc` |
| `noise.gdshaderinc` | **FastNoiseLite in GLSL**, one copy for the whole engine: `fnl_os2s3`, `fnl_fbm3` and their tables, transcribed from the version Godot *vendors* rather than the project's newer GLSL port. Two ways in — `StoichonCloudGpu` concatenates it in front of a compute kernel (a source string gets no preprocessor), and a fragment shader reaches it with `#include`, which it must: it declares **no `shared` memory**, which is what makes it legal outside compute. **`fnl_fbm3_banded` takes a `damping` since 2026-12-16**: octave `i` loses `exp(−damping·cycles²)` (cycles = `frequency·lacunarity^i` across the sphere) — the surface's weathering law, passed as `wear/W²`; **0.0 is the unchanged sum**, which is the cloud field and an airless body |
| `surface_field.gdshaderinc` | **the height field — one GLSL include, the single authority for what the ground is.** Every reader compiles it: the measurement bake, the vertex heights and the fragment shader (`#include`d there; concatenated as text in the compute kernels, which have no preprocessor). `struct SurfaceField` is the derived half (seed, radius, amplitude, wear, crater_density, crater_floor, channel, finest); `surface_height(p, footprint, field)` is the field band-limited at one footprint; `surface_detail(p, fine, coarse, field)` is the **difference** — every mechanism weighted `fade(fine) − fade(coarse)`, so `height(coarse) + detail(fine, coarse) == height(fine)` exactly and the geometry and the fragment cannot disagree. The fade is `1 − smoothstep(feature/16, feature/2, footprint)` — to **zero**, never to a mean, and four octaves wide on purpose: the walk's facet footprint steps by 2× per depth and the crater ladder is aligned to it (`cell = 0.5/2^L` rad against `0.263/2^d` rad), so a one-octave window handed every crater level from the fragment to the mesh in one rebuild. `SURFACE_FADE_FULL` / `SURFACE_FADE_ZERO` are the two ends the early-outs test. Mechanisms: a **Voronoi plate partition** (16 Fibonacci-spread centres, rotated into the body's frame, a level per plate, a minority standing so the sea level sits in the gap), **belts** from the nearest/second-nearest dot difference with the fBm's octaves **ridged** (`(1−\|n\|)²`) inside them, **one fBm spectrum law** (`gain 2^-1/2` per octave, damped by `exp(−wear·(freq/1e5)²)`), **craters** (a jittered 3D lattice per level, largest radius `0.25/2^L` rad, depth `0.4·radius` capped at 2500 m, complete over a 2×2×2 neighbourhood, density = the share of cells, floor from wear and shielding), and **channels** (zero crossings of a slow noise, gated on `channel`). `surface_frame(p, t1, t2)` is the one tangent basis a slope is written and read in. |
| `StoichonSurfaceField` | `model/surface_field.gd` — **the field's derived half**: `static plan(body, materials, luminosity, distance, age_years) -> Plan` builds the `SurfaceField` numbers from the derivation — the seed from `body.id`, `amplitude = radius × RELIEF_FRACTION` (0.0014, Earth's ±9 km), `finest = FINEST_METRES / radius` (6 m — the float32 direction's own precision), `wear = weathering(p)`, `crater_density = crater_density(age)`, `crater_floor = max(impact_floor/2, wear × 0.25 × radius)` (metres, **linear** in wear so a fully weathered body keeps nothing), `channel = channel_strength(...)`. `static quantiles_of_values(values)` is a range-adaptive 65-entry quantile table of a measured sample (the field runs past ±1; `StoichonQuantiles.quantiles_of` assumes [-1, 1]). Nothing here computes a height — the include is the authority. |
| `StoichonSurfaceGpu` | `model/surface_gpu.gd` — **the field on the GPU**, on [StoichonComputeDevice]: two kernels compiled with `noise.gdshaderinc` + `surface_field.gdshaderinc` concatenated in front. `measure(plan, width = 128)` samples the whole sphere (`surface_height(p, 0)`, the full field) into a float array, for the distribution the sea level and bands are measured from (128×64 = 8 192 values, ~126 per quantile — the GDScript histogram that reads it back runs once per body at load). `static pack_heights(directions, footprints)` packs a selection into the heights kernel's input buffer — static, so the merge worker builds it instead of a frame — and `heights_begin(plan, packed, count)` / `heights_collect` is the other dispatch, in two halves (a `sync()` mid-frame measured 4-5 ms, and a local device submits one thing at a time), returning `(height, slope_t1, slope_t2)` per vertex at its own facet footprint, the slope by a forward difference whose step is never below 1e-6 rad (a unit direction in float32 resolves ~6e-8 rad). Headless `create_local_rendering_device()` is null and every caller falls back — no measurement, no displacement — to the nominal table and the bare datum sphere. |
| `body_star.gdshader` | the star's own surface: **unshaded and emissive**, coloured from its temperature. Unshaded because a star is a source — drawn with the ordinary surface material it was lit by *its own* light, and its near face, the one facing the observer, came out black |
| `StoichonBodyRenderer` | `body_renderer.gd` — builds a body's materials from derived values: the surface, the star's own emissive shader, and the point of light. **`point_quad()` and `point_material()`** are the point of light: one shared unit quad, wearing an unshaded additive `StandardMaterial3D`. **The quad is NOT billboarded by the material** — `BILLBOARD_ENABLED` rewrites `MODELVIEW_MATRIX` with `INV_VIEW_MATRIX`, i.e. world-space axes against a camera-relative translation, which is the transform chain the double-precision emulation cannot follow (the same family as `world_vertex_coords` and `triplanar`). The orientation is set each frame in `_place_point` by copying the camera's basis onto the node, with the size on that same basis. **`splat_fade(screen, floor)`** is how much of that radiance a sub-pixel splat carries: below one pixel the disc cannot shrink, so it carries the disc's share of the pixel's solid angle, `π·r_px²`, capped at 1 from about 0.56 px of radius — and **floored** at the `render.splat_floor` setting, because the law makes anything small invisible long before it resolves, and a splat exists so a thing can be *found* before it can be seen. Evert, 2026-11-14: *"The eye can resolve light long before shape, you know."* `point_colour(body, radiance)` is what it is coloured with — **by kind, the same distinction `material_for` makes**: a planet's is its radiance in `UNIT_LUX_PER_SR` tinted by the body's own colour **at unit luminance** (so the tint cannot change the brightness while the hue survives), and a star's is `star_color * STAR_INTENSITY`, its own emission. **The planet's value is sRGB-encoded on the way out**, because Godot's default spatial material declares `uniform vec4 albedo : source_color` and therefore *decodes* `albedo_color` — which for a linear radiance is `level^2.2`, silent and non-linear. The star field has no such conversion (it writes `COLOR` in a sky shader), so without this encode a splat is in a different currency from the sky it is seen against. The star's branch is deliberately **not** encoded, because it goes into the same property the star's own disc does and the two must convert alike for their handoff to look free — noting that both clip at 24x, which is the only reason it does. **Running the reflector formula on a star gives zero** — a star has no albedo — which is how a Sun with a sub-pixel disc would vanish from its own sky — an overbright albedo, so a splat can be brighter than white and still be tone-mapped with everything else. `UNIT_LUX_PER_SR` is **the same number as `sky_stars.gdshader`'s**, and `tests/test_render.gd` checks the shader still carries it. **The deck material**, merged to `main` on 2026-10-21 — `deck_material(body, level, palette, seed_layer)`, `apply_cloud_map(material, texture, width, threshold, ramp_gain, veil, tau_full)`, `face_deck(material, eye_offset)`, `face_planetshine(material, direction_model, irradiance_lux)` and `cloud_gain(albedo, palette, mean)`; see `body_deck.gdshader` below. **`tau_full` is the deck's OPACITY, not its lighting** — `alpha = covered * veil * (1 - exp(-tau_full*thickness/mu))`, so an unpublished `tau_full` is `alpha = 0` and a completely invisible deck. It is published here, in the one place a deck's numbers reach a material, because the function that used to set it (`apply_deck_light`) was deleted as light plumbing on 2026-10-21 and took the deck with it: **a deletion that claims "nothing reads this" must grep each uniform for its readers, not each function.** `StoichonSurfaceDistribution`' `deck_ramp_gain` became `StoichonBodyRenderer.cloud_gain` when the deck was rebuilt, and it returns the achieved fraction beside the gain so a clamped deployment reports its shortfall instead of hiding it. **The surface** is `surface_material(body)` (what `material_for` returns for anything that is not a star) and `apply_surface(material, plan, quantiles, bands, sea_level, snow, fallback)` — one writer for every uniform the shader reads: the `field_*` set off `StoichonSurfaceField.plan()`, `sea_level`, and the two ramps `surface_ramp` builds. `surface_ramp(bands, quantiles, snow, fallback)` is the derivation-to-picture link: each band edge's *percentile* becomes a field **value** through the measured quantiles, the snow line (a height above the datum) likewise, the ramp spans the measured extremes, and a body with no bands is filled with its derived colour. No map, no tile, no sea level to publish beside heights it does not own. `static deck_ramp_gain(body, ramp_mean)` is that fit, `static uniform_white()` is the one-texel field a `FEATURELESS` body gets (a uniform field cannot carry partial *area*, so its coverage goes into the alpha instead), and the gain **clamps at 1.0** — a cloud cannot reflect more than white, so a low-contrast field falls short of the budget and `tests/test_cloud_deck.gd` reports the shortfall rather than hiding it  `air_shell_material(air, planet_radius, band_outer)` builds the air's shell — the optics and the band's two radii, the half that never changes; the eye, the star, the frame's rotation and the gate are published per frame by the scene.|
| `StoichonLod` | `lod.gd` — **how much of the view a body takes up**, as pure arithmetic so it can be decided with no GPU and no meshes. **`air_ring_pixels(depth, distance, pixel_angle)`** = `(depth/distance)/pixel_angle` is the width of an atmosphere's own limb ring in pixels. **`AIR_RING_FULL`** (4 px) is the ladder's full point for it, and **`air_limb_taps(depth, distance, pixel_angle)`** is the shell's sampling: 1 ray per pixel at or above it, `4 / ring` rays across the pixel below it, capped at `AIR_LIMB_TAPS_MAX` (256). It is the band limit on the air march's own structure: at 6.95 Gm Jupiter is nine pixels across and its ring 0.02 px, so a single grazing ray is a sub-pixel ring point sampled — the transmittance collapses at the rim, the in-scatter peaks there, and the picture darkens and gains a hard bright ring that turns with the view (Evert, 2026-10-25: *"we are drawing the atmosphere from way too far away, as it changes the albedo"*). The air is now drawn from the body's handover inward (it used to fade in only as the ring reached 2 px — 32× closer for Earth — leaving a bare rocky disc), and the taps are the pixel average across the limb. **The idea is not new and that is the lesson**: the *shell* had `ATMOSPHERE_RING_MIN_PIXELS` and `shell_ring_pixels()` and it went with the shell on 2026-10-19 — so when a mechanism is replaced, carry its **gates** across as well as its picture. `static angular_radius(radius, distance)` = `asin(R/d)` in radians — **derived rather than stated**, because a value fixed at one au is 2.6x too small at Mercury and 30x too large at Neptune, and **two of its consumers want a diameter**: the drawn disc, the penumbra of a body's shadow and total-versus-annular take the radius, while Godot's `light_angular_distance` takes `rad_to_deg(2 * angular_radius(...))`. `static pixel_angle(fov, render_height)` = `2*tan(fov/2)/H`, **the CENTRE pixel** — a pixel further out subtends more, the frame's average is `fov/H`, and at 1080p/70° the two are 0.0743° and 0.0648°. `static screen_radius_pixels(angular_radius, pixel_angle)` = `tan(theta)/p`, **in pixels** — the projection, not its linearisation. `static triangles_at(level)` = `20 * 4^level`, the closed form `tests/test_icosphere.gd` checks the built meshes against, and `TRIANGLES_PER_SCREEN_RADIUS` = 5.836 is a level's sagitta times its triangle count — **measured from the mesh**, and the relation every pixel error budget descends from. **The per-body level law that used these went on 2026-10-25**: it chose one uniform level per body, and `StoichonPatches` decides per patch instead, so a body is no longer one level. `POINT_TIER_SCREEN_RADIUS` is where one representation gives way to another rather than a quality budget, and **`POINT_TIER_PREPARE`** (half of it, 2 px) is where the work for the handover starts — the patch walk and the decks are built while the body is still a splat, the same law as `StoichonIrregularBody.RESOLVE_PIXELS` |
| `StoichonIcosphere` | `icosphere.gd` — a unit sphere as a subdivided icosahedron, one `ArrayMesh` per level, **built on first use and then the same object every time**, so a level change is a pointer assignment where a `SphereMesh` would re-tessellate. Triangles are exact (`20 * 4^level`) and vertices are `10 * 4^k + 2` (Euler), because midpoints are **cached on the edge** — without that the two triangles meeting at a seam would each get their own copy and the surface would be cracked, which is the one error the mesh carries. Vertices are on the unit sphere and the position **is** the normal. Built at unit radius so every body scales the same mesh. **Wound the way `SphereMesh` is, which is Godot's convention and not the standard one**, so a mesh wound the other way renders a planet inside out; `tests/test_icosphere.gd` measures the winding against `SphereMesh` so it cannot regress quietly. `static relative_sagitta(level)` measures the built mesh's worst departure from the sphere, which is what the law's constant is read from |

Roughness and specularity are constants in the renderer because the material table does not carry them
yet — named there rather than buried in the shader, so they can be found when the picture is wrong.

**The ground is the field, and there is no height map** (2026-12-17, the clean-room rewrite). One GLSL include
`surface_field.gdshaderinc` is the height field — plates, belts, ridged crests, a domain warp, an fBm at one
spectrum law (`gain 2^-1/2`, `a(s) = s^1/2`), craters built downward from the largest scale with depth
proportional to their own diameter and cut off by the air's two floors, and a channel network gated on the
liquid verdict — and it is compiled three ways: the measurement bake (`StoichonSurfaceGpu.measure`, a 128×64
sample of the sphere for the distribution the sea level and the band edges are measured from), the vertex
heights (the geometry's displacement and slope, one GPU dispatch per publish, collected a frame later) and the
fragment shader's detail. **There is no whole-body raster and no tile quadtree**: the geometry is the coarse
band-limited field and the fragment continues it to the pixel's footprint, exactly, by the fade difference.
The mesh keeps no normal array; the surface normal is `normalize(p − slope)` from the vertex's slope plus the
detail's screen-space gradient. What was stripped on 2026-12-17 (the 4096 bake, the map cache, the tiles, the
foreign `surface_detail` fBm) is gone; the vault's `Surface Plan` and `Surface — atmosphere effects` carry the
requirements and the reasoning.
Two things it must not do again, both of which the deleted attempt did: sample a field in **world
metres** (a planet is millions of metres across and the field is tens of voxels, so adjacent pixels land
~64 km apart in it — a field of dots), and put **the air's arithmetic in a material** (air is one
integral in one place; a per-material approximation beside it applies the same air twice).

### The sky

**The background is the real sky** — the stars visible from Sol, drawn from the HYG v4.4 catalogue. It
replaced a flat `BG_COLOR` look value, which the exposure multiplier scaled like everything else, so
empty space rendered bright blue at outer-system distances (measured 0.655, 0.733, 0.890 at Saturn)
and outshone every atmospheric limb.

| | |
|---|---|
| `body_ocean.gdshader` | **the sea: a LEVEL on its own mesh, wearing the ground's own triangles at ratio 1.0** — the sea's surface IS the sphere the land is displaced from, so the two cannot disagree about the waterline. **No `discard`**: the land is opaque and drawn first, the water transparent and drawn after, so the depth test IS the coastline. **The water's thickness comes from the FRAME** (`depth_texture` + `INV_PROJECTION_MATRIX`), not from a second evaluation of the terrain field: the planet is already drawn below, so the column is `ground distance - water distance` along the pixel's ray, converted to the vertical column by incidence. That is what lets the sea have no terrain model at all, and with it `surface_height` — the last 21 octaves the water paid — left this shader. A **two-colour depth ramp** (bright teal to deep blue, `shallow_metres` 5 m to `deep_metres` **15 m**) because a shallow sea is bright for seeing its bottom; `ALPHA` is `mix(shore_alpha, 1.0, smoothstep(0, shallow_depth 15 m, depth))`, so past fifteen metres the floor is gone and the water is its own reflecting colour. **Fresnel sky reflection** — `0.02 + 0.98(1-cos)^5` into `EMISSION`, deliberately not multiplied by `AO`, because `AO` is the *star's* occlusion and the sky above a patch still reaches the water when the ground beside it is in shadow. What it multiplies is **`sky_reflection`**: the sky's own radiance from `StoichonCloudBand.sky_radiance`'s closed form (`p(θ)·β·H`, a vec3 because β is), per body and **in the frame's currency** — `sky_scale` already carries `StoichonRadiance.GAIN`. Times **the patch's own daylight**, `smoothstep(-0.1, 0.1, dot(up, body_sun))`, spanning civil twilight; and times **the deck's shadow**, which is between the water and the sky. Until 2026-12-09 all three were absent: the term was the Rayleigh coefficients normalised to *unit length* with a `reflection_gain` of 1.0 for a level, so the night side of an ocean reflected the same sky the day side did — see `D5`. **`NORMAL` is VIEW space in the fragment stage**, so the body-space wave normal is transformed by `VIEW_MATRIX * MODEL_MATRIX`. **Waves are four directional waves evaluated ANALYTICALLY** (512 m to 64 m, equal slope per octave, golden-angle directions turned by the patch field), because a float32 position on a 6,371 km sphere is quantised at 0.5 m: nothing shorter than ~64 m is representable, and the slope of a sampled field is quantisation noise there. `slope * cos(phase)` is the exact derivative, so there is no sampling and nothing to alias; `ROUGHNESS` rises with the pixel's footprint so unresolved slopes **widen** the glint into a path. Built by `StoichonSystemScene` for a body with a `Phase.LIQUID` material; `StoichonBodyRenderer.ocean_material(liquid)` and `sky_reflection(air)`. **`render_priority = −8`** (`OCEAN_RENDER_PRIORITY`; `RENDER_PRIORITY_MIN` is −128 and a value outside the range is *refused outright*, the material silently keeping 0): the decks run `0…−N`, so at 0 the sea and Earth's deck **tied**, and a distance sort cannot separate two meshes at one origin — the sea's glint composited **over** the cloud instead of being attenuated through it (2026-11-03, `b0d7c78`) |
| `body_interior.gdshader` | **the opaque floor under a body with no surface** (2026-11-03, `3dc52e7`): one colour, `unshaded`, no map and no alpha — **a giant's interior IS opaque, so a gap between two decks must show darkness and never stars**. Drawn on the walk's own lattice scaled to `radius - H·ln(MODELLED_PRESSURE_MULTIPLE)`, i.e. the depth the model stops claiming to know the troposphere (that is the definition of a `DEEP` level): −65 km on Jupiter against its water deck's −43, −149 km on Saturn against −138, so a deck can never z-fight with it. `cull_disabled` because a descent puts the eye inside it, and the light is `interior_color × star_air_transmittance × star_transmission` — the same two terms every other layer here is lit by, so the floor darkens into the terminator rather than glowing at night. The colour is the DEEPEST deck's own, dimmed by `StoichonBodyRenderer.INTERIOR_DIM`; both numbers are `A GUESS`. **This closes the note `update_lod` carried since 2026-11-02**, which recorded the old hidden reference sphere filling these gaps "in a colour derived from the body's own gases" (a pale blue faceted ball on Saturn) and prescribed this as the fallback |
| `sky_stars.gdshader` | a `shader_type sky` material on a `Sky` resource, `background_mode = BG_SKY`. **The empty background, in linear HDR: `COLOR = vec3(0.0)`, and nothing else.** The stars left first — they are objects now, one quad each in `celestial/shaders/catalog_star.gdshader`, because a per-pixel cell search makes the pixel the unit and a star on a cell boundary then flickers as the camera turns. **The air left on 2026-11-02**: between 2026-11-01 and then it drew the far half of every column, which hid the air in front of every body the rasteriser drew (Luna came out black against a glowing sky) — the half a sky owns can never be drawn in front of anything. It is `air_shell.gdshader`'s, and the transcription this file kept afterwards — unreachable, because the switch was turned off every frame and its only writer had no caller — was deleted on 2026-12-09 rather than left as a second live-looking copy of a law with one home |
| `air_shell.gdshader` | **the air, one band per shell, worn by the body itself.** `unshaded, cull_front, depth_test_disabled, depth_draw_disabled, blend_mix, fog_disabled`, so the far face is drawn even where a mountain stands in front of it, and the march stops where the FRAME says the surface is (`hint_depth_texture` → unprojected distance) rather than where a depth test would reject it — which is what makes the air in front of a mountain drawable, and what makes a mountain poking through the shell harmless. It integrates the ray's chord through its own band only (`u_band_inner`, `u_band_outer`), so bands sum to the column and no instance needs to know the eye's altitude; `u_strength` is the host's gate (1 with the body's handover, 0 otherwise), multiplied into alpha, and `u_limb_taps` is `StoichonLod.air_limb_taps` — when it is above 1 the march averages `u_limb_taps` rays spread across the pixel in the direction that changes the impact parameter fastest (the ray's perpendicular component), so a sub-pixel limb ring is the pixel's average and not one grazing ray point sampled. `ALBEDO` is the in-scatter divided by alpha, because `blend_mix` multiplies by alpha itself; extinction is carried by one scalar (`1 - luminance(T)`), which is the corner it cuts — per-channel alpha does not exist |
| `sky/star_catalogue.gd` | `StoichonStarCatalogue` — loads `sky/hyg_v44.stars` into three textures |
| `sky/hyg_v44.map` | **the star map's companion asset**: 4,048 HYG stars within 100 ly (122 KB, CC BY-SA 4.0) with direction, distance in ly, magnitude, B−V and display name, written by the same reduction as the sky asset. Loaded by `navigation/star_map_catalogue.gd`; the sky asset itself is unchanged |
| `navigation/star_map_catalogue.gd` | loads `sky/hyg_v44.map` into `stars: Array[Dictionary]` (`id`, `name`, `direction`, `distance_ly`, `magnitude`, `colour_index`); refuses a missing or malformed file so the map draws no guessed stars |
| `sky/star_sky.gd` | `StoichonStarSky` — owns the `Sky`, its material and the catalogue behind them. **Nothing is drawn by that material** (see `sky_stars.gdshader`); what the scene comes here for is **`illuminance(limit_magnitude := 6.5)`** — the catalogue summed in lux, `2.54e-6 * pow(10, -0.4*mag)` a star, computed rather than authored so it cannot drift from the sky it describes, and the light floor the whole exposure system hangs on. A full 119,613-star scan, re-run only when the sky's depth changes, `ponytail:`-flagged. `create()` returns `false` on a missing or malformed catalogue and leaves `sky` null so the caller can fall back, with a `push_warning` saying the sky is a flat colour. **`set_air()` and `set_air_off()` were deleted 2026-12-09** — the air has been the shells' since 2026-11-02, the host has called the switch off unconditionally since, and the last reader was a shader branch nothing could reach |
| `sky/PROVENANCE.md` | where the data came from, its licence, its format, and the calibration |
| `sky/hyg_v44.stars` | 119,613 stars, 1.2 MB, CC BY-SA 4.0 (see below). Bucketed into a **cube-face grid of GRID x GRID cells a face**, and **every cell's stars are in ascending magnitude order** — which is what lets the shader's depth filter `break` instead of `continue`, so the per-pixel loop costs the *visible* stars in the cell rather than all of them. The one piece of arithmetic that must agree across the language boundary is `cell_of` (and now that ordering, which is the second); `tests/test_render.gd` checks the shader's `MAX_PER_CELL` covers the asset's worst cell, so a grid change cannot silently start dropping the densest cell's stars |
| `tools/build_star_catalogue.py` | the reduction, and the check that reproduces the calibration; also writes the star map companion (`--map-out`, default `<out>.map`) |

**A `Sky` and not a sphere mesh.** No mesh to keep centred on the camera, an infinite background cannot
be clipped by the far plane, and `EYEDIR` is already a **world-space direction** — verified by rolling
the camera, not assumed — so the `CAMERA_POSITION_WORLD − centre` subtraction an air shader would need,
against a GLSL float's seven significant digits, cannot arise. **`return` is not allowed in a Godot
`sky()` function**; the body lives inside a guard instead.

**A star is one pixel**, found by a box test in normalized device coordinates. NDC and not a lattice,
because the pixels tile the screen: a star belongs to the pixel whose centre is nearest, so every star
lands in exactly one, none can fall between two, and none can be drawn twice. The pixel's value is its
illuminance over its **own** solid angle — the gnomonic element, so a star near the frame corner is not
over-brightened — which makes the sum of a star's pixels its light. It also means a higher resolution
or a narrower field makes stars brighter, which is what an aperture does to a point source.

**The pixel's size is measured in the shader, not sent from the host.** Godot draws a sky as a
fullscreen triangle whose vertex positions *are* the NDC corners, so NDC is an affine function of the
fragment coordinate and `dFdx`/`dFdy` give exactly one pixel — at whatever resolution the 3D is
actually drawn at. The host alternative was `Viewport.get_visible_rect()`, which is the **canvas** rect:
correct only while `video.render_resolution`'s height equals the canvas resolution's, and wrong by its
**square** at every other setting, which would have made stars too dim *and* put them in the wrong
pixels. `u_tan_half` still comes over, because the field and the aspect are the camera's to state.

**The shader is an INPUT, not an answer.** It reports radiance in the engine's units and nothing in it
knows what the exposure is. Every star field that came before was display referred — an exposure
already baked in — which is why none of them could respond to a varying EV: a fixed picture multiplied
by a variable exposure is a different picture, not the same one seen differently. The conversion into
engine units is `UNIT_LUX_PER_SR = 100,000/pi` — **a unit conversion, not a gain factor**.

**The catalogue is Sol calibration data, not shipped content** ([[Stoichon/Cosmos and Discovery|Cosmos
and Discovery]] §2). It is licensed **CC BY-SA 4.0**, which is compatible with this repository's GPL-3.0
because the data and the code are separate works; `PROVENANCE.md` carries the attribution. Its depth is
swept by `sky.star_depth`; the catalogue is a *complete* sky to magnitude 8 and a diminishing fraction
beyond (0.99 at 8, 0.69 at 9), so the setting belongs in 6.5 to 8.0 with 9.5 a soft ceiling.

**The light path.** `StoichonSystemScene.update_sky(camera)` points the sky at the camera once a frame,
sets its depth and gain from settings, and re-sums the ambient from the catalogue when the depth changes.
The **frame's** exposure is the pass's: it reads the rendered pixels, so what the eye is looking at is
whatever the picture ended up containing — an empty frame included, which the metre answers by opening
up toward the top of its window. That is what lets the stars appear at all.

**What metering made unnecessary.** The chain this replaced integrated the view in GDScript — sources in
the frame's cone, each weighted by its share of the view, a point-to-segment occlusion test per body, and
a solid-angle floor at the eye's 0.2° pooling scale so a star could not own the frame. Every one of those
is a policy about what the *scene* contains, and the rendered frame already contains the answer. The
reasoning and the measurements are in `Lighting and Exposure`; nothing about them is in the code any more.

**Two ways for a bright object to hide the stars, and only one is built.** This one is *global and slow*:
the exposure stops down when something extended fills the view. The other is **veiling glare** — the
local lift a bright source puts under everything near it, which is what hides faint stars beside the
Sun without touching the rest of the sky. That is a separate mechanism and is **not built**; the vault
already records the distinction (*filtering, not collecting*).

**No body draws its air today.** The shell that did — one icosphere reaching `radius + sky_top`,
`cull_front`, marching Rayleigh and Mie scattering to `min(the ray's exit, the planet hit)` — is deleted, along
with its shader, its material and its level law. What survives is the **arithmetic**, because it is a fact
about a body rather than about a renderer: `StoichonAtmosphereModel` still derives the scale height, the
coefficients, the temperatures and the air's own height, and `sky_top` is still on the scene body because the
camera's far plane reads it.

**The air is to be built again as a volumetric march** — one compute pass over the frame, `POST_TRANSPARENT`
and before the exposure pass, with the rejection-first ray test and the view-space parameter block. The
mechanism is written down in the vault (`Atmospheres` §9a) precisely so it can be rebuilt without this code:
it is a specification, not a memory of a shader. **A shell is not coming back**, because a shell cannot shade
the air over the planet's disk, and that is the requirement the change was made for.

**A material never applies air of its own.** The surface shader used to attenuate itself through the air above
it, which was right while the shell was the only air; beside a march it applies the same air twice. One
integral, one place.

**How tall the air is, per body** — derived, `SHELL_SCALE_HEIGHTS` scale heights of the air's own
`kT/(m-bar g)`, floored by `StoichonFraming.atmosphere_altitude` so the air can never be shorter than the
atmosphere frame the game puts the player in. Printed from the running code and asserted in
`test_render.gd`:

| body | scale height | air height |
|---|---|---|
| Venus | 5.0 km | 100 km (the floor wins) |
| Earth | 7.5 km | 100 km (the floor wins) |
| Mars | 11.4 km | 114 km |
| Triton | 15.8 km | 158 km |
| Titan | 19.4 km | 194 km |
| Neptune | 20.7 km | 207 km |
| Jupiter | 22.7 km | 227 km |
| Uranus | 27.5 km | 275 km |
| Saturn | 50.1 km | 501 km |

**Venus is where the placeholder temperature hurts most**, and it is worth knowing: `T_eq` puts its surface
at 229 K against a measured 737 K, so its derived scale height is 5.0 km against a real ~16. Earth is 256 K
against 288; the giants are pinned. The greenhouse stage is what fixes the rest.

**A gas giant's "surface" is the 1-bar level, and that is a convention rather than a boundary.** Hydrogen's
critical point is 33.15 K at 13.2 bar and every giant's 1-bar level is far above it, so the H2/He envelope is
a **supercritical fluid** from the cloud tops down to metallic hydrogen — there is no liquid to land on and no
sharp interface at any depth. 1 bar is the standard level for a giant's radius, which is what `radius`
already is. The giants carry an `atmosphere` block like anything else and are `landable = false`, so they have
air and **no frames**.

**Their temperature is pinned through `overrides`**, at the measured 1-bar value, because a giant radiates
more than it receives: Jupiter's equilibrium temperature is ~101 K against a measured 165 K.

### Checking a shader

**Headless Godot does not compile shaders.** `load()` returns a valid `Shader` with a syntax error
sitting inside it, and `--import` reports nothing — verified 2026-10-13 by breaking one deliberately
and watching both say it was fine. So `tests/run.sh` cannot check them, and `test_render.gd` checks the
**wiring** rather than the compile.

```
./tests/shader_check.sh        # xvfb-run + a real compile; catches SHADER ERROR
```

That script needs a window (`xvfb-run` counts), which is why it is not part of `run.sh`.

## Navigation

`addons/stoichon/navigation/` — navigation markers: **a ring where each object is, a short line, and
a label**. The beginning of the HUD's navigation overlay.

- **The ring** is the object's own screen position, and **may be off screen**. It is the label that
  stays in view, which is why the ring is not clamped along with it.
- **The line** runs from the ring's edge to the label's box, and exists **only when the ring is on
  screen**: off screen there is no ring to point from, and the label at the edge is the whole marker.
  It leaves a *visible* ring at the ring's edge rather than its middle, so it does not run across the
  circle it belongs to.
- **The label** is a name and a distance, beside its own ring when the ring is on screen, and at the
  edge of the window when it is not. **Another label is the only thing that moves one.**

The set is rebuilt every frame and the labels are **pooled, not allocated**; the pool size is the
screen-space budget in one place.

### `StoichonMarkers` — `Node3D`

| Member | |
|---|---|
| `Priority` | `CONTEXT`, `ASTEROID`, `PRIMARY`, `MISSION`, `SELECTED` — **a candidate is `{id, position, text, priority, parent, ring}`, not a `Node3D`**, so a thing with no node (a fragment) is as drawable as a planet. **`ASTEROID` is above `CONTEXT`**: a rock you are flying among outranks a moon on the far side of the system, and nothing outranks a place. At the bottom it was unreachable — Sol has 40 significant bodies, so a 24-slot pool was full before a fragment was considered, and the first flight showed a slowed ship and no asteroid markers |
| `budgets: Dictionary` | **one budget per kind of marker**: a `Priority` to a count. A rank with no entry is unlimited; `MISSION` and `SELECTED` are never truncated. **The nearest object of any kind is always marked**, whatever its queue is set to |
| `font_size: int`, `margin: float` | applied from the settings; `margin` is the inset the labels are fitted inside |
| `selected_color: Color` | the selected target's own colour — see `markers.selected_color` |
| `colour_of(priority) -> Color` | that colour for `SELECTED`, `StoichonOverlay.COLOR` otherwise |
| `context_targets`, `mission_targets: Array[Node3D]` | ambient group, then mission objectives |
| `selected: Node3D` | the selected target, or null |
| `targets: Array[Dictionary]` | markers for things with no node — fragments. Each is `{id, position, text, priority, parent}`; `id` is negative so it cannot collide with a node's instance id, and `parent` is `NO_PARENT` (0) |
| `const NO_PARENT` | the parent id of a target that orbits nothing this overlay knows about |
| `refresh(camera) -> void` | rebuild the set, place its labels, hand the rings to the overlay; call once a frame |
| `orbits: Dictionary` | moon node → the [StoichonSceneBody] it orbits; handed in once, a fact about the system |
| `static choose(candidates, budgets) -> Array[Dictionary]` | **one queue per kind of object**, by `id`: the keyed union first (highest priority wins, so a body in two groups gets one label), then each rank truncated to its own budget, highest rank first and each nearest-first within itself |
| every mark draws a ring | **there is no fragment-shaped marker.** The ring is the object's screen position and that is as true of a rock as of a moon; Evert, 2026-11-14: *"I like the ring."* The only thing a fragment's label adds is its diameter, which is in the entry's `text` |
| `static clamp_to_edge(point, size, margin) -> Vector2` | the edge point in a direction — **and the point itself when it is already inside** |
| `static screen_direction(camera, target) -> Vector2` | viewport direction, valid behind the camera |
| `static format_distance(metres) -> String`, `format_light_years(ly) -> String` | `1.50 Gm`, `2.5 km`, `12 m`, and `5.95 ly` for a star target at catalogue distance; `LIGHT_YEAR_METRES` is the one shared conversion |

### `StoichonBand` — `Control`

**The band the 3D is drawn in, and the strip under it.** The picture is not the whole screen: the bottom
fifth is an opaque black strip, and the 3D above it is rendered into a `SubViewport` sized to the band and
shown in the band's rect. **That is a band, not a bar over a picture** — a full-screen picture with black
painted over its bottom fifth loses that fifth of the VERTICAL field, because the camera's vertical FOV maps
to the whole viewport. With the viewport the band's size, `keep_aspect = KEEP_HEIGHT` does what the design
asks: the vertical field is unchanged and the horizontal grows (2.22 : 1 on 16:9).

| Member | |
|---|---|
| `take(camera: Camera3D)` | **moves a camera into the viewport**, keeping its global transform. A `Camera3D` renders into the viewport that contains it, so this is what makes the picture come out at the band's size — and the caller must then DRIVE that camera, because it no longer inherits the ship's transform |
| `fit(band, strip, pixels, scale)` | places both rects (canvas units) and sizes the `SubViewport` (**window pixels**) with the render scale. The rects come from `StoichonDisplay`, so a changed strip height moves everything together |
| `viewport() -> SubViewport`, `picture_rect()`, `strip_rect()` | for a test, and for anything that needs the render size |
| `STRIP_COLOR` | black, and **painted** rather than left empty: the root's clear colour is not something to rely on once anything draws there |

**A camera that leaves the ship loses the engine's physics interpolation**, and handing it an already-smoothed
transform per drawn frame puts the render camera a tick behind the scene — which shows up as a shader effect
flickering while the view rotates, not as a camera fault. Drive it in `_physics_process` from the source's
physics `global_transform`; the `godot` skill carries the rule.

### `StoichonGroup` — `Control`

**One labelled group in the HUD strip**: a thin white rounded border (`StyleBoxFlat`, radius 6, alpha 0.45),
a heading, and its fields as two aligned columns.

| Member | |
|---|---|
| `set_fields(fields: Array)` | `[label, value]` pairs. **The names are right-aligned in a column measured with the font they are drawn in**, which is what puts the colons in one line — counting characters only works in a monospaced face. One space either side of the colon: the leading one is part of the name (`"Label :"`), the trailing one is the gap between the two labels, measured rather than guessed |
| `set_lines(lines: PackedStringArray)` | raw text in the values column, for a group with nothing to label |
| `fit(rect)` | places the group and its text; the strip's geometry is `StoichonDisplay`'s |
| `set_heading(text)`, `heading_text()`, `names_text()`, `values_text()` | the heading and the content, for a caller and for a test |
| `column_width()`, `value_gap()` | the measured column and gap, in pixels |

**A group grows by gaining a field**: the border and the heading are fixed, and the widths of the groups in a
row are weights in `main.gd`, so wiring a reading in moves nothing else. A group narrower than its own
longest label clamps the column — a degenerate case, not a layout.

### `StoichonOverlay` — `Control`

Draws every ring and line in **one `_draw()` pass** rather than as a node each. Twelve markers
would otherwise be twelve Controls to build, place and hide every frame — and none of them would know
about the others, which is exactly what placing a label clear of the others needs to know.

| Member | |
|---|---|
| `marks: Array[Dictionary]` | one per marker, set each frame: `{"circle", "color"}` plus `"start"`/`"end"` when there is a line to draw |
| `RING_RADIUS`, `RING_WIDTH`, `LINE_WIDTH` | 10 px across, 1 px strokes |
| `COLOR` | the colour everything is drawn in; the selected target's comes from the setting |
| `static place_label(anchor, label_size, taken, bounds) -> Rect2` | **the overlap avoidance** — always a rect, because an overlapping label beats no label |
| `static nearest_free(anchor, label_size, taken, bounds, steps) -> Rect2` | the first free spot within `steps` rings, or an empty rect — what a moon's crowding test is built on |
| `static fitted(box, bounds)`, `free_of(box, taken)` | the two halves of it |
| `static border_point(rect, towards) -> Vector2` | where a rect's border is crossed on the way to a point |

**`place_label` is the whole of the label placement.** Candidates are eight places round the anchor,
each **as near it as the label's own shape allows** — a wide label goes beside the ring, a tall one
above or below — at fourteen growing distances, `STEP_RATIO` 1.22 apart. The first that fits inside
`bounds` and collides with nothing already in `taken` wins.

Neither the per-axis offsets nor the small steps are incidental, and both were wrong first:

- **One radius for every direction** has to be the label's *largest* dimension, so a short wide label
  ends up a hundred pixels off in every direction, including straight up — which reads as labels tied
  to the edges of the screen rather than to their objects. A label needs half its *width* to sit
  beside a ring and half its *height* to sit above it.
- **Coarse steps** (1, 1.9, 3.2, 5 …) make one occupied spot throw a label twice as far as it needed
  to go. Creeping by 1.22 keeps it as near its object as the space allows.

**Nothing is reserved around the HUD**: another label is the only thing that moves one. Reserving the
readout pushed labels hundreds of pixels off objects that were plainly on screen, because the readout
is usually exactly where the markers are. Labels are placed nearest-first, so what matters most picks
its spot first and the rest arrange themselves around it. A last-resort fallback is returned when
nothing is free: an overlapping label still says where something is, and a missing one does not.

**And a place has no range limit.** Markers are capped and ordered by distance, which is right for *details* and
wrong for *places*: a system full of nearby moons spent the whole budget and the star fell off the list past a few
hundred gigametres, a distance limit nobody had written as one.

**One pool was the wrong shape, and the tiers were a symptom of it.** Forty bodies in Sol fill a twenty-four slot
pool before a rock is considered — which is why rocks had to be ranked above moons to be seen at all — and in the
other direction a swarm of rocks could displace a moon. Each kind has its own queue now, and spends nothing but its
own budget: `markers.place_count`, `markers.moon_count`, `markers.rock_count`. Evert, 2026-11-23: *"Maybe we should
have multiple queues for markers, like nearest X amount, then significant X amount, moons x amount."*

**A moon is a detail with no gate of its own**: which moons are named is decided by the distance ordering inside its
queue, so the nearest fill it. Evert, 2026-11-12: *"when close to a body, I might be flying in between the moons, so
I want the list of moons to be marked to be calculated from the moons that are closest to me."*

**A belt's rock is labelled by distance; a band's only once it resolves.** The belt draws nothing at all — it is
invisible except for its markers — so a name is the only way to find one, and the rock you are about to arrive at is
worth naming first. Evert, 2026-11-23: *"we should display the marker when it's the closest object, and not only when
the asteroid gets a body."* A **band** is drawn: from a distance you see a ring, and a rock in it that is a fraction
of a pixel has nothing to point at — Evert, the same day: *"Saturn's rocks show on the HUD when I'm near Earth as
well. I think once the rings are not resolveable, we don't need to see the rocks on the HUD either."* So the band's
rocks keep the `RESOLVE_PIXELS` gate on the rock's own apparent size, and the belt's do not.

### A moon gives up its label, not its ring — but only where the two compete

**A moon's label is dropped only where the body it orbits has taken its space.** The nearest spot
beside the moon's ring *ignoring the planet's own label* is worked out; if the planet's label is what
holds it, the moon yields. Io is a pixel from Jupiter from anywhere short of close approach, so there
its label has nowhere to go that is not where Jupiter's already is — while **by Earth the two rings
are well apart, both labels have room, and both are drawn**.

An earlier version hid a moon whenever its planet was marked at all, which is not the same rule: it
hid Luna while sitting in a clear patch of sky.

It is a fact about the two *labels*, and says nothing about whether the moon is there: the ring is
still drawn, with nothing written beside it. A moon that is the **target** is never dropped, and
neither is one whose planet is not marked — there is nothing to compete with.

The set is ordered **parents before their own moons**, so a planet's label is placed by the time its
moon asks. `StoichonMarkers._parents_before_their_moons` does that, keeping the order within each
part.

The map it uses is `StoichonSystemScene.orbit_parents()`, which is **moons only**. A planet's own
`parent_id` is its star, and "hidden by the thing you orbit" is not the same claim there — a star's
disc is a fraction of a pixel from any distance, so the rule would hide planets for being roughly in
the Sun's direction, which is where they spend half of every orbit.

**The set is keyed, prioritised and capped.** One marker per object — a body that is both a
mission target and in the ambient group gets one label, not two stacked on it. Priority decides
what survives the cap: selected target, then mission targets, then the ambient group, nearest
first within a group. Capping by distance instead would cut off precisely the off-screen objects
the pointers exist for.

**`unproject_position()` is wrong behind the camera** (it mirrors, so a pointer would send you the
opposite way). `screen_direction()` exists for that case and is tested for it.

Which objects are marked is the caller's business; this decides only how they are drawn.

## Settings

`addons/stoichon/settings/` — declared defaults in code, and **one machine-written file** for what
differs.

This is the shape Godot recommends and the shape Godot itself uses: `project.godot` carries only
values that differ from the engine defaults, and `override.cfg` layers a sparse per-install file
over it. `ConfigFile.get_value(section, key, default)` is built around the same idea — the default
argument exists because the key is expected to be absent.

### Where it lives

```
$XDG_CONFIG_HOME/stoichon/settings.cfg      player settings          (fallback ~/.config/...)
$XDG_DATA_HOME/stoichon/                    worlds and save branches (fallback ~/.local/share/...)
```

Not Godot's `user://`: that is a single writable directory, under the *data* home and nested
through `godot/app_userdata`, so it cannot separate configuration from data and it is not
`~/.config`. `StoichonXdg` resolves the paths properly, and per the specification a variable that
is unset, empty, or **not an absolute path** is ignored.

### The file

INI via `ConfigFile`, machine read and written. Keys are `section.key`, which is how they appear:

```
[camera]
fov=85.0
range_space=Vector2(50, 50000000000)
[markers]
rock_count=8
```

**Sparse and self-cleaning.** A value equal to its declared default is erased rather than written,
so the file only ever holds what was changed, and returning a value to its default removes it. An
unknown key is preserved — a newer build may have written it.

**Reading is as careful as writing.** The file is the player's to edit, so every value is
sanitised on the way in: coerced when it is merely a whole number stored as an int, and replaced
by the declared default when it is the wrong type or out of range. A wrong camera range is a black
screen, so the `camera.range_*` keys carry component-wise bounds. Relational guards (a near plane
staying below a far plane) are not expressible in the registry; whichever code consumes the value
holds that end.

### Scope

**Every setting is the player's.** The file is theirs, it is machine read and written, and it never
travels with the world.

Content that *should* travel — the frame bands, the shell altitudes, the pad size — is authored on the
**content resource** (`systems/*.tres`) instead. `StoichonFraming` carries those numbers and
`StoichonSystemScene.build()` reads it, so it is the one source for them.

> **Changed 2026-10-15.** There used to be a second scope. Six `frames.*` keys were declared
> `Scope.WORLD` — meant to be read from the world's own file, travelling with the world as content, and
> never written to the player's — and **nothing read them.** The bands and thresholds come from
> `StoichonFraming` on the resource, and `frames.system_band`'s default had already drifted from it
> (`1e11` against `1e13`). The keys are gone, and the world-scope machinery went with them: with those
> keys removed the scope had **no members**, so it could not do anything, and a capability that cannot
> be exercised is not a capability. **Two copies of one number was the bug this closed** — the original
> finding is `Source Review/framing.gd.md` in the project notes.

The registry's `scope` field remains, with one value. That is deliberate: it says *whose* a setting is,
so a second scope would be a declaration rather than a refactor.

### Hot by construction

> **Read through `get_value` and listen to `changed`. Never cache a setting in a variable at
> startup.**

That is the one thing that turns a hot setting cold, and retrofitting it means hunting down every
cached copy. A cheap setting is read at the point of use (`mouse.sensitivity`, the camera ranges);
an expensive one is pushed into an object by an `_apply_settings()` that runs at startup and again
on change (`camera.fov`, the marker pool and font size).

### The registry

| Key | Scope | Default |
|---|---|---|
| `video.mode` | player | `windowed` — `windowed` / `fullscreen` / `exclusive` |
| `video.aspect` | player | `expand` — `expand` / `keep` |
| `video.screen` | player | 0 — which monitor; a list, so it is offered rather than typed |
| `video.canvas_resolution` | player | `Vector2i(1280, 720)` — the UI's coordinate space |
| `video.render_resolution` | player | `Vector2i(1280, 720)` — what the 3D is drawn at |
| `video.window_size` | player | `Vector2i(1280, 720)` — the windowed window, remembered |
| `mouse.sensitivity` | player | 0.0015 |
| `camera.fov` | player | 70.0 |
| `camera.range_space` / `_orbital` / `_atmosphere` / `_surface` / `_interior` | player | `Vector2(100, 1e11)` and so on — **floors, not ceilings**: `_update_camera` raises the far plane to cover the sky and the system. See **The far plane** |
| `render.atmosphere_volume` | player | **true** — whether the air is drawn at all. It gates **every body's air shell** (`air_shell.gdshader`): zero hides them and leaves the frame exactly as the rasteriser drew it |
| `render.wireframe_sphere` | player | **true** — draw the **datum lattice** as its own wireframe: the same chunks and the same points the surface uses, with nothing translated. It is the SUBDIVISION itself, beside the things built on it, and it exists only in `render.mode = wireframe` — outside one the surface is the visible thing and a ball under it would hide it |
| `render.wireframe_surface` | player | **true** — the surface's own wireframe. With it off the view is the subdivision and the decks alone, which is how a translated surface is judged against the sphere it was cut from |
| `render.cloud_decks` | player | **false** — the far regime's cloud. **One switch for one mechanism, reading no other switch**: `show_decks = render.cloud_decks and not volume` made "turn the decks on" a lie for a whole day. Off hides every deck and bakes nothing. **Off by default because the clouds rung owns the tuning** (the layer's light, multiple decks, the near regime), not because it does not draw: a deck draws the **surface's own mesh translated to its level** — the same lattice, the same chunks, the same index array, so a refinement lands in both and the two cannot disagree about which triangles exist (2026-11-01; before that a deck had a unit icosphere of its own, sized by `shell_level`, whose sagitta had to be padded out with `shell_scale` or it cut into the ground) |
| `render.mode` | player | `flat` — `wireframe`, `flat` or `rendered`. `flat` is the derived albedo and not one texture read; `wireframe` is the subdivision itself, drawn as the lattice's edges; **`rendered` is the real surface**, and since the surface strip of 2026-12-17 it draws the same bare sphere as `flat` until the rewrite lands. One mesh and one material; the mode picks a line material for the wireframe and nothing else |
| `render.depth_tint` | player | **false** — tint each patch by its chunk's depth, so the tree is legible at a glance. The colour is a vertex colour per patch (`StoichonPatches.depth_tint`) |
| `render.ev_compensation` | player | **true** — on, the exposure multiplier is applied by the frame-wide pass (`StoichonExposurePass`); off disables the pass, so the frame is drawn at Godot's own reference and a difference in the picture is a difference in the geometry |
| `lod.error_budget` | player | 4.0 — the geometric error a body's mesh may show at its **silhouette**, in pixels on screen. **It is no longer the only limit**: since 2026-10-28 the walk takes the smaller of this curvature bound and `lod.facet_angle` (2 degrees of apparent size by default), because ε bounds a facet's *sagitta* — curvature — which at 1 km altitude permits a facet 5.8 km across, ~17,700 pixels of screen. The apparent-size term binds close in and this one holds the silhouette from about 1.6 Gm out. **And the triangle budget is gone**: the walk refines to the law and the HUD reports the count. Read by `StoichonSystemScene.update_lod`; small is finer. **The `[` / `]` keys this row used to promise do not exist** — they went with the triangle budget — so it is tuned on the settings screen or in `settings.cfg`. It is a **trim** meant to be tuned by eye and then frozen into `StoichonLod`, the same shape as the star field's gain |
| `lod.facet_angle` | player | 2.0 **degrees** — the apparent size a facet may subtend, and therefore the one number that sets how finely the ground is cut. It was `StoichonPatches.FACET_ANGLE`, a constant with a note arguing it should not be a setting, because two consumers read it: the walk's apparent-size limit and `finest_edge_angle`, which tells the rebuild gate how far the eye may swing. They now take it as an argument and `walk_is_due` compares it, so it is hot and the two cannot disagree — the same arrangement `lod.error_budget` has. Read once a frame in `update_lod`, in degrees there and radians in every law below. Measured at 10 km altitude on Earth: 8 degrees gives 218 chunks, 2 gives 2,262, 0.5 gives 30,580. **The mechanism is always on** — this is its angle, not a switch |
| `hud.debug` | player | **true** — the information block in the top left, which is **diagnostics now**: system, player, date, settings path, mode, nearest, local unit, state and the mesh's counts. **The ship's own readings live in the strip** (altitude, speed, throttle, target, frame), not here — the strip is the flying view's instrument panel and the block is what replaces it when asked for. Off hides the label, which is the point — the block is what a developer reads and a player stops seeing |
| `hud.fps` | player | **true** — the frame rate, top right |
| `hud.key_hints` | player | **true** — the three lines of key reminders under the readout. Read from the bindings, so a rebound key is right here without anyone editing text; off is a HUD with no reminders in it |
| `markers.place_count` | player | **16** — how many places (the star and the planets) may be marked. A budget and not a cap on content: a system with more places than this has the nearest ones named |
| `markers.moon_count` | player | **24** — how many moons. Doubled from 12 on 2026-11-12, which could not name a planet's moons while you flew among them |
| `markers.rock_count` | player | **4** — how many rocks of a population (a belt's rocks, a ring's spots). The one you are about to arrive at is always marked whatever this says |
| `markers.font_size` | player | 17 — the HUD's own size, so markers read as part of the screen |
| `markers.margin` | player | 24.0 — breathing room; labels are fitted inside it, so it is not the clearance a clamped pointer needed |
| `markers.selected_color` | player | `Color(1.0, 0.9, 0.3)` — the one thing on the overlay that stands out, so it can be made to stand out against what it is seen against |
| `navigation.jump_range_ly` | player | **7.0**, range 0.1–100 — the star map's jump range in light-years, capped at the catalogue's 100 ly radius. A setting for now; no ship or fuel drives it yet |
| `exposure.range_stops` | player | 32.0 — **the ceiling on the metre's gain**, in stops above the light-adapted floor (`StoichonExposure.MIN_MULTIPLIER`). The metre drives the frame toward middle grey, and a frame of nothing but stars has almost no mean luminance to answer with, so it asks for the top of the window; this is what caps how far it may go. 32.0 reproduces the derived `MAX_MULTIPLIER` exactly and 0.0 allows no boost. Read by `main.gd` and handed to `StoichonExposurePass` |
| `exposure.adaptation_rate` | player | **2.0** — **halvings per second** of the exposure's approach. The adaptation is exponential in STOPS, not linear in the multiplier, because a multiplier gap is a ratio: the remaining gap is multiplied by `1 − exp(−rate·delta)` each frame, so it halves every `ln2/rate` seconds whatever its size. Quick when the difference is large, fine-tuning when it is small, frame-rate independent by construction |

There were six `frames.*` keys here until 2026-10-15. They were **read by nothing** and duplicated
`StoichonFraming` on the content resource, which is the live source for every one of those numbers —
see § Scope. **This is the current, complete list.**

### Bindings

A setting may be a key binding: `bindings.settings_screen` is `Alt+C` by default. The text is stored
rather than a raw keycode so the file stays readable and hand-editable; the name is whatever
`OS.get_keycode_string` produces and `OS.find_keycode_from_string` parses back, so the two agree by
construction. Modifiers are prefixes and are **normalised** on write — `Alt+Shift+X` comes back as
`Shift+Alt+X`.

Matching uses the **physical** key, so WASD stays under the same fingers on a layout that puts A
somewhere else — which is why a binding stores a key rather than a character. Modifiers must match
exactly, so `W` does not fire while Alt is held.

**The parser is `StoichonBinding`** (`addons/stoichon/input/binding.gd`, documented below) — the
`settings/bindings.gd` type of that name is gone, and its one remaining caller was the registry's
`key_binding` validator, which now asks the new type. Everything that *consumes* a binding reads the
store through `StoichonInput`; nothing reads a `bindings.*` setting any more.

### The settings screen

**Alt+C** pauses the game and opens it — a binding, so it is rebindable — and the **Settings**
button on the personal-data screen opens the same screen, because that is where a player looks when
they are not sure where something lives. Entered by the key it closes to the world; entered from the
button it closes back to the personal-data screen. Modelled on the vegastrike config screen:

- a control edits a **staging area**, not the live settings;
- **Reset** puts a setting back to its engine default, also staged;
- **Apply** commits everything staged and writes the file;
- **Close** discards the staged edits;
- **both Apply and Close change colour while something is staged** — since Close throws the work
  away, the colour is the warning rather than decoration.

There is **no Exit Game here**: leaving the game is about the player, so it is on the personal-data
screen (`exit_requested` there). Settings is where a value is edited, and throwing the edits away is
already Close's job.

Rows come from the registry, so a newly declared setting appears without the panel changing.
Bindings are edited as text for now; capturing a key press is the next step.

**The rows are grouped into tabs, and the grouping is a property of the row** — one `"tab"` per
registry entry, read by `StoichonSettings.tab_of`. The panel builds one grid per tab from
`StoichonSettings.TABS`, so a new setting is filed by declaring where it goes rather than by editing
the screen; grouping by key prefix in the panel instead would put that knowledge in two places, and a
`video.hdr` added later would land in whichever tab the prefix rule happened to name.

| Tab | Holds |
|---|---|
| **Display** | the six `video.*` settings — window, screen, the two resolutions, aspect |
| **HUD** | everything the player looks through: the six `camera.*` — field of view and the five range bands, a matched set read as one — the three `hud.*` switches (readout, frame rate, key hints), and the four `markers.*`, the navigation labels' size, margin, pool and selection colour |
| **Bindings** | `mouse.sensitivity`, plus **the thirteen actions, which are not settings**: they come from `StoichonActions` and are edited through `StoichonBindingsStore` |
| **Devices** | **nothing from the registry**: the attached gamepads, their identity, **two lines per axis** — the numbers above the bar it belongs to (`centre`, `travel`) and below it the bar, the shaped value, a **deadband** field, **Calibrate** and **Centred** — every button laid out (21, lit when held), and a **Configure** box per device (below). Plugging a device in or out rebuilds this list |
| **Troubleshooting** | **what you reach for when the picture is wrong**: the drawing switches (`render.mode`, the two wireframe toggles, `render.atmosphere_volume`, `render.cloud_decks`), the LOD knobs (`lod.error_budget`, `lod.facet_angle`) and the exposure/sky calibration (`exposure.range_stops`, `exposure.adaptation_rate`, `render.ev_compensation`, `render.depth_tint`, `sky.star_depth`, `sky.star_gain`) |
| **Rest** | the fallback: a row that declares no `tab` lands here rather than falling off the screen. **Empty today, so it is not built** |

**A tab with nothing filed into it is not built**, because an empty page is a promise of settings that
are somewhere else.

**Configure, on the Devices tab: one device at a time is routed away from everything else.** While a
device is named by `StoichonSettingsPanel.configuring_device()`, `main.gd::_input` marks that device's
events handled **before `Control._gui_input`** — the documented order is `_input` → `_gui_input` →
`_shortcut_input` → `_unhandled_*`, and marking handled in an earlier phase skips the later ones, which
is why one call keeps a pad out of the menus as well as out of the game. The screen reads the device by
**polling**, so what is being set up still arrives; a consumed event does not stop a poll.

Only one at a time, because what is being set up is a single target. `dismissed()` clears it: the flag is
read live by `main.gd`, so a stale name would leave a device deaf to the game with nothing on screen to
explain why.

**A row that declares `choices` is offered rather than typed into** — an `OptionButton`, whose list
is the row's own array, or `"screens"` for the one list that is the machine's rather than ours. What
a choice *is* depends on the setting: an enum's value is its word, a screen's is its number, since
the position in the list is the screen index. A `Vector2i` row — a resolution — is a pair of integer
fields, so an arrow key offers whole pixels rather than 1279.7. A `Color` row is a `ColorPickerButton`:
a colour is a thing you look at, so typing one as text would be a spelling test.

**A setting type with no editor leaves its row with no control at all**, and `_refresh` then indexes
the first one — so a new type has to arrive with its editor, which is what the settings suite checks.

**A resolution row also carries a `MenuButton` of presets** beside its two fields, filled when the
menu opens rather than when the row is built. Picking one fills the fields, which is a staged edit
like any other: it changes nothing until **Apply**, and **Close** throws it away.

| `StoichonSettingsEdit` — `RefCounted` | |
|---|---|
| `static editable_keys() -> Array` | the player-scope keys, in registry order |
| `value(key) -> Variant` | staged if edited, otherwise what stands |
| `stage(key, value) -> bool` | false when the store would refuse it |
| `reset_to_default(key) -> bool` | staged, like any other edit |
| `discard() -> void`, `apply() -> int` | |
| `has_changes() -> bool` | |
| `changed` | emitted on any staging change |

`StoichonSettingsPanel` — `Control` — is built in code, since the project has no editor-authored
scenes: `configure(settings, bindings)`, and the `closed` signal. The buttons drive the edits directly.

**Apply is two edits now** — the settings and the bindings — and the button only goes idle when both
have committed; a bindings file that cannot be written leaves it amber, which is the one signal the
player has. `dismissed()` discards both.

**The Bindings tab is the one tab with rows that are not settings** — and it is the only page that gets a
container for them. *That guard is load-bearing*: without it every tab page built one, `_bindings_vbox`
ended up pointing at the last tab's, and every rebuild drew the rows into Troubleshooting while the player
watched Bindings. The buttons looked dead; the rows were being made correctly, one tab to the right. Below `mouse.sensitivity` it draws
`StoichonActions` grouped by category, **one row per binding**: the first row of an action carries its
label, the rest repeat it dimmed. Each row has its text, **Detect**, **Remove**, and the first row also
has **Add**.

- **Add** opens another row for that action; **Remove** deletes that binding, and on the last row it
  **clears the binding rather than the row** — an action always needs somewhere to be bound. An empty row
  is not a binding: Apply writes nothing for it.
- **Detect** listens, **on the flight lines as well as the action rows** — a key for a discrete slot, an
  axis for the joystick line, and each line refuses the other kind rather than silently accepting it (`Not
  an axis` / `Not a button`). A flight line has **no conflict check**: one source may legitimately do two
  things, and the same key can roll the ship and set a view.
- **Detect** listens. **Keys and pad buttons arrive as events** — `main.gd` forwards them while
  `is_detecting()` and marks them handled — and **axes are polled** with `StoichonDevices.most_moved`: the
  biggest change since the last look, outside that axis's own deadband, and only while no button is
  pressed. What is caught is **shown before it is committed**: *Bind* / *Detect again* / *Cancel*.
- **A mouse click is only a binding inside the dialog's square.** Mouse events are *not* intercepted
  globally: doing that would catch the click that presses the dialog's own buttons, and there would be no
  way to confirm a capture. The click is also **deferred to the next frame** (`flush_capture()`), because
  catching it rebuilds the dialog and a control cannot be freed while it is emitting its own `gui_input`.
- **A control already bound elsewhere is a warning, never an override**: the dialog names the actions it
  belongs to and offers *Bind to both*, *Take it from …*, *Detect again*, or *Cancel*.
- While a detection is open `main.gd` marks the events handled, so nothing pressed in order to bind a
  control also presses it in the game or walks a menu.

**Rows are rebuilt at the next frame** (`_process` → `flush_rows()`), never inside the button's own
`pressed` signal — freeing the control that is emitting is the error the codebase already has a note
about. `flush_rows()` and `flush_capture()` are how a test asks for either immediately.

An edit that does not parse is **coloured and staged nowhere**, so a typo cannot reach the file.

### `StoichonXdg` — `RefCounted` (static)

| Member | |
|---|---|
| `config_home()`, `data_home()` | XDG base directories, with fallbacks applied |
| `config_dir()`, `data_dir()` | those, plus `stoichon` |
| `settings_path()` | `config_dir()/settings.cfg` |
| `bindings_path()` | `config_dir()/bindings.cfg` — **beside** the settings, in its own file, because a different store writes it |
| `ensure_directory(path)` | create it, recursively |

### `StoichonSettings` — `Node`, registered as the `StoichonSettings` autoload

| Member | |
|---|---|
| `Scope` | `PLAYER`, `WORLD` |
| `REGISTRY` | every declared setting, with the single declaration of its default |
| `changed(key, value)` | emitted after a value changes |
| `open(path := "")` | load; an empty path means the XDG location |
| `get_value(key) -> Variant` | the value that stands |
| `set_value(key, value, save_now := false) -> bool` | the only way to write a setting; false if refused |
| `save(force := false) -> bool` | write, if there is anything to write |
| `static declared_keys()`, `scope_of(key)`, `default_of(key)` | |
| `static TABS` | the tabs the settings screen shows, in order: `display`, `hud`, `flight`, `bindings`, `devices`, `troubleshooting`, `rest`. **`flight`, `bindings` and `devices` hold no settings** — the four degrees of freedom, the actions and the gamepads are drawn by the screen itself |
| `static tab_title(tab) -> String` | what a tab is called on screen — its key capitalised, except `hud`, which is an acronym |
| `static tab_of(key) -> String` | which tab a row is filed in; **a row that names none is in `rest`** |
| `static is_acceptable(key, value) -> bool` | whether the store would accept it — what the screen asks before staging |
| `KNOWN_VALIDATORS` | the named checks; a row naming anything else is a registry mistake. **Empty since the bindings left** — `key_binding` went with them, and `StoichonBindingsStore.stage` refuses a text it cannot parse |

`get_value` never touches the disk. Tests use their own instance with their own path, so the suite
never writes to the real file.

### `StoichonDisplay` — `Node`, registered as the `StoichonDisplay` autoload, after `StoichonSettings`

**Two frame-rate settings, applied together**: `video.vsync` (`enabled`, `disabled`, `adaptive`,
`mailbox`) and `video.max_fps` — a choice of `unlimited`, `screen`, a **fraction of the screen's own
refresh** (`1/2`, `1/3`, `1/4`, `1/6`, `1/8`) or a fixed rate (`30`, `60`, `120`, `144`, `240`).
`Display.fps_for(choice, rate)` is the pure part: **a fraction is the only form that survives a change of
monitor** — half of 240 is 120 today and 30 on a 60 Hz laptop, and both are right. Vsync sets the ceiling
and the cap can only lower it.

**A display server that will not say its refresh rate answers 0**, and `fps_for` treats that as **60 Hz**
rather than as a fraction of zero, which would be a stopped game.

**Three sizes, and they are three different things.** Confusing them is the usual way this goes
wrong:

- **canvas resolution** — the UI's coordinate space. Screens and the HUD are laid out in these units
  and the whole space is scaled to the window, so this sets how large the text reads. The stretch
  mode is `canvas_items`, so a font is re-rasterised for the window rather than magnified, and stays
  crisp at any size. `viewport` stretch would render the HUD *and* the 3D into the canvas resolution
  and blow both up; that was measured, and the HUD text goes soft.
- **render resolution** — what the 3D is drawn at, independent of the window. A space sim is
  GPU-bound long before it is CPU-bound, so this is the performance knob.
- **window size** — how big the window is. **Windowed fullscreen is not a mode**: it is this set to
  the screen's size.

**Nothing is ever stretched.** The aspect is `expand`, never `ignore` — the one that distorts.
`expand` grows the root viewport by one axis to match the window, so the pixel grid stays square and
a differently-shaped window shows *more* rather than a wider-looking ship. The 3D scale is one factor
for both axes, so its buffer has exactly the viewport's aspect, and the camera is a stock `Camera3D`
whose `keep_aspect` grows the horizontal field of view. So the render resolution's **height is exact
and its width follows the window** — the extra width has to come from somewhere, and it comes from
more world rather than from distortion.

| Member | |
|---|---|
| `apply() -> void` | put the window where the settings say it should be; called at startup, which is what makes these *startup* settings |
| `use(settings)` | read from somewhere other than the autoload — for tests |
| `screen_index() -> int` | the screen to open on, clamped: a stored number outlives the monitor it named |
| `mode_of(name)` / `aspect_of(name)` | a setting's word to the engine's enum; anything unknown lands on the safe default |
| `render_scale(render_height, drawn_height) -> float` | pure, and clamped to the range the engine allows |
| `screen_names() -> Array` | the monitors, as `"1: 2560 x 1440  (primary)"` |
| `resolution_presets() -> Array` | what the menu beside a resolution row offers, as `{"label", "size"}` — built on demand, because the window and the monitors move |
| `strip_fraction() -> float` | the strip's share of the canvas — `hud.strip_height`, **read hot and clamped**, never cached |
| `strip_height(height, fraction) -> int` | pure: the strip's rows from a total height. **The band gets the remainder**, so the two tile exactly |
| `band_of(canvas, fraction)` / `strip_of(canvas, fraction)` | pure: the two rects, in **canvas** units |
| `band_size(window_size, fraction) -> Vector2i` | pure: the band in **window pixels**, which is what a `SubViewport` is sized in |
| `band_rect()` / `strip_rect()` / `band_pixels()` | the same three, live — the viewport's rect and the window's size, against the setting |

**The strip is one number, and everything about the HUD layout derives from it.** `hud.strip_height`
(default 0.2) is the share of the canvas the HUD strip takes at the bottom; the picture is everything
above it. The camera, the strip's own `ColorRect`, the navigation markers' bounds and the `SubViewport`
that renders the 3D all ask these functions rather than keeping a copy, which is the only way they
cannot disagree. **0 is a real value**: it is a cockpit, which has no strip at all and gives the 3D the
whole screen.

**Canvas units and window pixels are two different answers to "where is the band"**, and they are
different on any window that is not the canvas size. A `Control` is laid out in the first; a
`SubViewport` is sized in the second. Sizing a SubViewport from the canvas rect renders the 3D at canvas
resolution and bleeds it up to the window — a sharpness regression that looks like nothing at all until
the window is bigger than 1920 × 1080.

**The render resolution still describes the whole window.** `video.render_resolution` names what the
*window* would be drawn at, so its presets stay `1920 × 1080`, `2560 × 1440` and so on — a 20 % strip
does not turn 1080 into 864 and it must not turn the preset into `1920 × 864`. The scale is still
`render_scale(preset height, window height)`, applied to the band's own buffer: at `2560 × 1440` with
the `1920 × 1080` preset the band is `2560 × 1152` on screen and its buffer is `1920 × 864`.

**Through the window, not the display server.** `DisplayServer.window_set_size` changes what the
display server says the size is and leaves the root `Window` — and so the viewport that is actually
drawn — where it was. Setting `Window.size` moves both. This was found by probing, not by reading:
the window reported `1280x800` while the root viewport stayed `1152x648`, and the render resolution
was worked out against a window that was no longer there. Only `window_set_current_screen` has no
window equivalent, because the list of screens is the display server's.

A resize re-fits the 3D and **writes nothing**. Every `video.*` value is committed by the settings
screen's **Apply** and discarded by **Close**, with no third route — no "it remembered on its own"
case to reconcile with the staged screen. To make the window's current size the one the game starts
at, pick *This window* from the resolution menu and press Apply.

**Godot cannot enumerate the resolutions a monitor supports.** The display server's whole screen API
is `get_screen_count`, `screen_get_size` (the mode it is *in*), `screen_get_usable_rect`,
`screen_get_position`, `screen_get_scale`, `screen_get_max_scale`, `screen_get_dpi`,
`screen_get_refresh_rate` and `screen_get_orientation` — there is no mode list to ask for. So the
menu offers each monitor's current resolution, this window's, and a curated list of common ones.

## Screens

`addons/stoichon/ui/screen.gd` — the chrome every full-screen modal shares: a dimmed backdrop, a
centred panel with a title, a scrollable content column and a button bar. Two screens with the
same chrome would drift apart, so there is one.

### `StoichonScreen` — `Control`

| Member | |
|---|---|
| `PANEL_SIZE` | how big the panel is |
| `panel_size: Vector2` | …and a dialog overrides it before `build_screen` |
| `build_screen(title, fullscreen := false)` | build the chrome; a subclass then fills `content` and `actions`. `fullscreen` makes the panel fill the window instead of the centred `panel_size` box — the map uses it |
| `content: VBoxContainer` | where a subclass puts its rows |
| `actions: HBoxContainer` | where it puts its buttons |
| `title_label: Label` | the heading, so a reused dialog can change what it is asking |
| `add_button(label, on_pressed) -> Button` | add and connect a button in one line |
| `opened()` | called just before the screen is shown; rebuild anything stale here |
| `dismissed()` | called just before it is hidden, **whatever the route** — so tidying up does not depend on which button happened to be pressed (a dialog it still has open, its pending action) |
| `closed` | signal, emitted to ask the scene to hide the screen |

`StoichonSettingsPanel`, `StoichonPlayerPanel`, `StoichonSavedGamesPanel` and `StoichonMapScreen` are the subclasses. The
settings panel uses `dismissed()` to throw staged edits away, which is what its amber Close button
warns about.

The chrome also holds the pieces both screens share — `_name_field` (a name, a field and the button
that commits it), `_add_heading` and `_title_label` — and a **`content` column with vertical
expansion**, so a screen can give its sections the room the window has. A `ScrollContainer` gives an
expanding child `max(its own size, the child's minimum)` (4.7.2, `scroll_container.cpp`,
`_reposition_children`); without the flag the column is pinned to its minimum and the extra height is
lost, which no screen noticed while every screen was a list of minimum-sized rows.

### `StoichonActions` — `RefCounted` (static)

`addons/stoichon/input/actions.gd`. **Every action a player can take, declared once.** An action is
*what* a player can do; a binding is one way to do it — they used to be the same identifier, with the
settings key *being* the action.

| Member | |
|---|---|
| `REGISTRY` | id → `{label, category, defaults}`; **fourteen actions**, the ids being the old `bindings.*` keys with the prefix dropped. The flight controls are not among them — a degree of freedom is a dimension, not a press |
| `CATEGORIES` | `Flight`, `Camera`, `Interface` — where the settings screen shows it |
| `ids()`, `has(id)`, `row(id)` | |
| `label_of`, `category_of`, `defaults_of` | |
| `in_category(category) -> Array` | the ids in one category, in registry order |

**There is no `kind`.** Every action is a press. **Throttle is a degree of freedom** — `controls.gd`'s `throttle`
field, integrated in `FlightController` — because a degree of freedom is signed and continuous and an action is an
event: one axis feeding a pair of digital actions is exactly what the binding layer refused to express, and
`controls.gd` carries the *"one source claimed twice"* failure that forced the split. `throttle_stop` is here because
*stopping* is an event. The registry held a `kind` field, a `KINDS` list and a `kind_of()` for four months — every
entry `trigger`, and nothing in the engine reading it — for the day a control produces a value rather than an event;
they went on 2026-12-09. **A pad's absolute stick would want a level**: a value that persists and is set directly by
its input, which is one field per entry when it arrives, not a taxonomy kept in the meantime.

### `StoichonBinding` — `RefCounted` (static)

`addons/stoichon/input/binding.gd`. **One way to press one action, as text**, so the file stays
readable and hand-editable: `Alt+C`, `W`, `BracketLeft`, `Mouse:Left`, `Mouse:WheelUp`, with the same
optional modifier prefixes on either.

| Member | |
|---|---|
| `parse(text) -> Dictionary` | `{"device": "keyboard", "keycode": int, "alt"/"ctrl"/"shift"/"meta": bool}`, `{"device": "mouse", "button": int, …}`, or `{"device": "joypad", "pad": name, "button"/"axis": int}`; `{}` when the text is not a binding |
| `to_text(binding) -> String` | the inverse, so a round trip is identity |
| `is_valid(text) -> bool` | |
| `keycode_of(text) -> int` | for asking whether it is held. **There is no `button_of()`** — the one thing it answered (that `Mouse:WheelUp` is a *button*) is asserted through `parse()`, which is what every caller acts on |
| `matches(event, text) -> bool` | exact on the whole chord, by **physical** keycode |

**A modifier need not be a key.** A held **mouse button** goes where the key modifiers go —
`Mouse:Right+Joy:PS4/Axis:LEFT_X` — because a mouse button is discrete and can be a chord like Shift. It is
what makes "hold the right button and the stick means throttle" expressible, and it is why `matches()`
takes the set of held modifiers: the caller is tracking events anyway.

**An axis under a chord waits for the stick to come back to centre.** A chord changes what a position
*means*, so the new meaning applies only once the axis is inside its deadband — without that rule, holding
the stick over and tapping the modifier hands the ship full deflection in one frame.

**A pad's control names are Godot's own** — `Joy:<device name>/Button:A`, `Joy:<device name>/Axis:LEFT_X`
— because the engine exposes no name-to-index helper, so `StoichonDevices`' tables are the only vocabulary
there is. The device part is the device's **name**, which is what the store keys its sections by, and the
split is at the last `/` so a name with spaces works. **An axis binding is `relative`** — a deflection is a
rate; `absolute` is refused until a `level` action and `step(dt)` exist behind it.

**`WheelUp` and `WheelDown` are buttons to Godot** (`MOUSE_BUTTON_WHEEL_UP` is 4), which is how a
scroll can be bound at all.

Three things `parse` refuses, each of which the old parser accepted: an **empty part** (`+W` used to
bind `W`), a **modifier as the key** (`Alt` alone parses as the Alt keycode — `find_keycode_from_string`
does not distinguish, so it is refused explicitly), and **any joypad form** — `Joy:<device>/Button:A`
is reserved grammar for the pad work and must not silently bind something else.

### `StoichonDevices` — `RefCounted` (static)

`addons/stoichon/input/devices.gd`. **What the operating system's gamepads look like through Godot —
for looking at, not for binding.** It exists so a screen can show what a device is doing without
knowing an enumeration, and so the capture dialog has one place to read a control's name from.

| Member | |
|---|---|
| `AXIS_NAMES`, `BUTTON_NAMES` | the six axes and the buttons, in Godot's own order |
| `SHOWN_AS_MOVED` | 0.1 — a **display** threshold, not a binding's deadband, so a stick resting at 0.02 does not look deflected |
| `connected() -> Array` | device indices — **enumeration order**, never stored |
| `name_of`, `guid_of`, `raw_name_of`, `is_known` | identity; `raw_name_of` is the OS's pre-database name, a diagnostic |
| `axis(device, index) -> float`, `pressed(device) -> Array`, `axes(device) -> Array` | the readings |
| `axis_index(name)`, `button_index(name)`, `device_index(name)` | **the reverse table** — a binding stores names, the engine takes indices |
| `most_moved(device, previous, profile_of) -> [axis, change]` | **the axis being moved**, or `-1`: the biggest change since the last look, only if it is `MOVED_ENOUGH` and outside the axis's own deadband |
| `MOVED_ENOUGH` | 0.15 — a threshold on the **change between looks**, not a deadband, so a slow drift is not an intention and a flick is |

**What else the pad has, and what we do not use**: `has_joy_vibration` is true for a Switch Pro on this
machine and `start_joy_vibration(device, weak, strong, duration)` drives it — unused so far. The motion
sensors (`get_joy_gyroscope`, `get_joy_accelerometer`, `get_joy_gravity`, plus their calibration calls) are
**off unless five `input_devices/sensors/*` project settings are enabled**, and that is a shared-file
decision, not a detail; magnetometer and device-orientation have settings but no getter. Lights
(`set_joy_light`) and touchpads (`get_joy_num_touchpads`, experimental) exist and are not wanted yet.

**Whether the engine knows a device is the fact that changes what its numbers mean**: a recognised pad
reports named controls in `[-1, 1]`, an unknown one reports raw indices. The screen prints that
distinction beside the device's name.

### `StoichonAxisProfile` — `RefCounted`

`addons/stoichon/input/axis_profile.gd`. **One physical axis, shaped**: where its travel ends, where it
rests, and how much of the middle is nothing.

| | from | default | |
|---|---|---|---|
| `low`, `high` | **calibration** | −1, +1 | the axis's real travel |
| `centre` | the player | 0 | where it rests — **not** forced to the midpoint, because a worn stick's rest is not its middle |
| `deadband` | the player | 0.15 | the **half-width** around `centre` that reads as nothing; a box spanning ±0.15 is *deadband 0.15* |

| Member | |
|---|---|
| `normalise(raw) -> float` | symmetric about the profile's own centre and scaled by its **two** spans, so an asymmetric axis (`−0.95 … +0.88`) maps onto −1…+1 exactly |
| `shape(raw) -> float` | after the deadband, **rescaled by `1 − deadband`** so full deflection stays full and the response does not step at the edge of the band |
| `default_for(axis) -> StoichonAxisProfile` | **what an axis is before it is calibrated**: a `TRIGGER_*` rests at zero and travels to +1, so its default is `0 … +1` rather than a symmetric guess |
| `is_sane() -> bool` | travel that runs forwards, a centre **at or inside** it (a trigger rests at the bottom of its travel, and a lever at one stop is a real device), a band under 1.0. **A band of 0.9 is silly and legal** — the bar shows the red box swallowing the line, and that is the feedback |
| `from_text` / `to_text` | `"-0.950, 0.880, 0.030, 0.150"`; one unreadable number falls back to that field's default alone |
| `with_travel(low, high)` | a calibration replaces the travel and keeps what was typed |

`low`/`high` rather than `min`/`max`, which are GDScript's own functions — a member that shadows them is
a trap for the first line in that file that wants the function.

**A profile belongs to the device's axis, not to a binding**: two bindings on one stick would otherwise
have two deadbands for it. **Nothing consumes a profile yet** — there are no axis bindings, so these
numbers are stored, shown and calibrated but change no behaviour.

### `StoichonAxisBar` — `Control`

`addons/stoichon/ui/axis_bar.gd`. One axis drawn as a line: the **profile's travel** across the full
width, the deadband **boxed in red**, a tick where it rests, and a dot where it is now — all in the
travel's own units, so the dot lands in the middle of the box the moment **Centred** has been pressed.
`set_state(raw, profile)` from a per-frame refresh; it draws and nothing else.

**The unit matters and was wrong once**: drawing the box from the raw centre and the dot from the *shaped*
value puts them in two coordinate spaces, and a centred axis then showed a dot that was not in the middle
of its own deadband. The line spans `low … high` rather than `−1 … +1` for the same reason — a trigger that
runs `0 … +1` gets a line it can actually fill. The band's half-width is converted per side
(`deadband · (centre − low)` and `deadband · (high − centre)`), so an asymmetric axis gets a box that means
the same thing either side of its rest.

### `StoichonBindingsStore` — `RefCounted`

`addons/stoichon/input/bindings_store.gd`. **The player's bindings, in a file of their own** —
`bindings.cfg`, beside `settings.cfg` — because the settings registry declares its keys statically and
the suite asserts every declared setting has a control, which a bindings table cannot satisfy.

```ini
[bindings]
throttle_up = "Shift+Equal"
roll_left = "BracketLeft, Q"

[bindings.PS4 Controller]
throttle_up = "Joy:PS4 Controller/Button:A"
```

`[bindings]` is the default table; `[bindings.<device name>]` overrides it for one device, keyed by the
device's **name**. **`[axes.<device name>]` holds that device's axis profiles**, one line per axis —
they live in this file because the same edits stage and write them, not because they are bindings. **An empty value means unbound**, which is a different thing from an absent key
(absent = use the registry's default) — that is what lets a player clear an action rather than only
change it.

| Member | |
|---|---|
| `open(path := "", legacy_path := "")` | empty paths mean the XDG locations; `legacy_path` is only read by the import |
| `of(action, device := "") -> Array` | staged if edited, else the device's section, else the default section, else the registry's |
| `table(device := "") -> Dictionary` | every action's bindings, defaults filled in |
| `stage(action, texts) -> bool` | false when the action is unknown or any text does not parse |
| `reset(action)`, `discard()`, `has_changes()` | |
| `apply() -> int` | writes the **whole table**; `-1` when the file cannot be written; device sections carried across untouched |
| `problems: Array` | what the one-time import could not read, as `"<action>: <text>"` |

**Staged like the settings screen**: edits accumulate in memory, `apply()` writes them, `discard()`
throws them away, and nothing is ever written by any other route.

**The one-time import** (`_import_legacy`): when `bindings.cfg` does not exist, the sixteen
`bindings.*` keys in `settings.cfg` are read into memory — `StoichonSettings` stores them as
`[bindings] throttle_up = "Shift+Equal"`, which is why the import reads that section and those keys.
**It writes nothing**, so a first run cannot overwrite anything and the import is idempotent; the file
first appears at the player's first Apply. A value that does not parse leaves the registry's default in
place and is reported in `problems` rather than swallowed.

### `StoichonInput` — `RefCounted`

`addons/stoichon/input/input_map.gd`. **What an action's bindings are doing right now** — the one place
that knows an event is a press of an action. It replaces the three shapes the game used to call
directly: `Bindings.matches(event, get_value("bindings.x"))`, a poll of `Input.is_physical_key_pressed`,
and the raw text for the HUD's hints.

| Member | |
|---|---|
| `store: StoichonBindingsStore` | assigned at construction |
| `feed(event) -> bool` | take one event, pressed **or released**; returns whether it belonged to any action |
| `triggered(event, action) -> bool` | an edge: a press, never a release and never a key repeating |
| `held(action) -> bool` | whether any **bang** source is down right now |
| `value(action) -> float` | **−1 … +1**: bang sources at ±1 while down, axis sources shaped by their profile, summed and clamped — so one stick bound to `roll_right` reads `−1` pushed left, and the consumer multiplies rather than gating on "is it held" |
| `release_all()` | forget every held source — what the screen pause uses |
| `hint(action) -> String` | the first **keyboard** binding, else the first binding |

**`value()` is what a stick needed and a key already had**: a key contributes `+1` while down; an axis
contributes its *shaped* deflection through that axis's profile, so the deadband and the travel are
respected without the flight model knowing they exist. `held()` deliberately stays about **bang** sources
only — a level accumulated in the flight controller is not a key, and asking `held()` about an axis
conflates the two.

**Held state is tracked from what `feed` has seen, not polled from `Input`.** That is what makes it
testable — a test cannot press a key — and it is what a stick will need anyway, where "down" is a
threshold on a value. `release_all()` exists because a screen can swallow events while the game is not
watching: without it, a key pressed and released behind a menu could leave an action held for ever.

A source is an action's **binding**, not the action, so two bindings on one action are pressed
independently and releasing one does not unpress the other.

**There is no `step(dt)` in this slice.** The one level in the game — the ship's throttle — is
integrated and clamped in `FlightController`, where the rest of the flight model lives, and the two
throttle actions are `rate`s that say "+1 while held". A stick that sets a level directly is the pad
work, and `step` arrives with it.

### `StoichonDialog` — a `StoichonScreen`

`addons/stoichon/ui/dialog.gd` — a modal *inside* another screen: the same chrome, smaller and
generic, because the save browser needs three shapes of it and they are all "a title, some words,
maybe a field, and a row of answers" — a confirmation that names what it will destroy, a name
prompt, and a save's details.

| Member | |
|---|---|
| `ask(title, message, buttons, inputs = [])` | show a question; `inputs` are field labels to collect |
| `answered(action: String)` | which button was pressed |
| `input_changed` | any field edited, so a caller can say what a typed name will become |
| `value(label) -> String` | what was typed, trimmed |
| `hint: Label` | a line under the fields |

It is a **child of the screen that uses it**, not a screen of its own, so the pause handling and the
screen hotkeys stay where they are: one thing open is what being paused means, and a dialog over a
screen is still one thing.

### `StoichonPlayerPanel`

The personal-data screen, on Esc: what the player is, what they carry, and the doors out of it. Saved
Games, Settings, Map, Close and Exit Game; the attributes, the assets and where each of them is:

| Member | |
|---|---|
| `configure(player, session, system)` | it reads where each asset is, so it needs all three |
| `saved_games_requested` | signal: the player asked for the browser, so whoever hosts this screen opens it |
| `settings_requested` | signal: the player asked for the configuration, which otherwise has its own key |
| `map_requested` | signal: the player asked for the map, one button away like the saved-games browser |
| `exit_requested` | signal: the player asked to leave, so whoever hosts this screen tears the game down |
| `opened()` | rebuilds everything, so a value that changed while hidden cannot be shown stale |

**Nothing here is written or loaded.** A list you browse and a value you have are different things,
and one screen holding both made the lists scroll inside a screen that was already scrolling; the
histories, their saves, **the Save button** and New Story are the Saved Games screen, one button
away. Nothing on this screen can move the player, which is why it has no `session_reloaded`.

### `StoichonMapScreen`

`addons/stoichon/navigation/map_screen.gd`, a full-screen `StoichonScreen` (`build_screen("Map", true)`) reached from the **Map** button on the
personal-data screen. **2D, from above the ecliptic** (the engine's X–Z plane): the star at the centre,
the planets' orbits as their true ellipses sampled from `StoichonKepler.position_at`, the planets
scaled up to a visible few pixels, their moons as nameless dots **that are not click targets there** —
a click on the cluster is the planet. **Populations** — the asteroid belt round the star in the system
view, a planet's rings in the planet view — are distributions, not bodies: drawn as a seeded scatter of
`POPULATION_DOTS` dots (uniform in area, seeded from the population's `seed_value`) in their annulus,
named at its outer edge; the belt is selectable (click inside the annulus) and the panel shows its
kind, extent, count, inclination and composition, Target disabled (no node). Selecting a planet zooms in on it —
its moons' orbits and names, the moons clickable; **Up** returns to the system view (and, when the
star-system map exists, is its way up from the fully zoomed-out system view). The player's ship is an
arrow on the plane at its own position, pointing along its heading; **Centre** pans the view to it at
the current zoom. **Target** emits the selected body's node for the ship to target; **Exit** closes
the screen. Scroll zooms about the cursor, click-drag pans, click selects, clicking empty space goes
up a level. An information panel
on the right shows the system (name, age, most common elements — the star's own layers' top three —
and the star's radius and mass), or the selected planet/moon (kind, radius, mass, surface gravity,
distance from its parent, orbital period, atmosphere).

**The star map** is the level above the system view (Up at the fully zoomed-out system view): a
**first-person** view from the ship, rotated by the ship's look controls while the game is paused —
look controls move the map only while the **left mouse button is dragging** over the map canvas;
bare pointer movement and plain clicks do nothing to the view. Stars behind the ship are not seen.
The wheel zooms; there is no translation. A faint direction-space dust wash (one analytic
`star_map_dust.gdshader` sample, not a volume march) sits behind the stars; bright stars get a soft
radial halo and every star dims with distance extinction while keeping its hue. **All stars** are
drawn in their normal colour and brightness. Every star within `navigation.jump_range_ly` gets a faint dotted line from the ship —
to the star when it is on screen, or to the canvas edge in its direction when it is off screen or
behind the camera. The 32 nearest visible in-range stars get labels (plus the selected star); all
stars remain clickable and show their range status in the panel. **Target** on a selected star emits
`star_target_requested`, and the host puts it in the `T` target queue; the HUD shows its name and
distance in ly, and the marker overlay draws the ordinary selected yellow ring and label at the
star's direction (through a hidden node placed at its catalogue distance). Empty space in the star
map returns to the system view; **Up** is disabled there.

| Member | |
|---|---|
| `configure(system, ship := null, star_map_path := DEFAULT_STAR_MAP_PATH)` | the scene whose bodies and content it draws, the ship whose position is the player's marker and Centre's target (null disables Centre), and the star-map catalogue to load |
| `target_requested(node: Node3D)` | signal: the player pressed Target on the selected body |
| `star_target_requested(star: Dictionary)` | signal: the player pressed Target on a selected catalogue star |
| `in_star_view() -> bool`, `look(pitch, yaw, roll)`, `is_star_dragging()` | the star-map state, the ship-control hook that rotates its first-person look basis, and the left-drag gate |
| `opened()` | back to the system view, nothing selected |
| `static plane_of(position) -> Vector2` | X–Z top-down (`Vector2(position.x, position.z)`) |
| `static marker_points(where, heading, size)` | the player's triangle: apex along `heading`, default up for a zero heading |
| `static population_points(population, origin, count)` | a population's drawn scatter — `count` dots uniform in area over the annulus, seeded from `seed_value` (or the id) |
| `static shares_text(shares, count)` | the top constituents of a composition dictionary — a population has no layers, its composition is the dictionary |
| `static fit_scale(reach, canvas_size) -> float` | px/m that fits the reach into half the short side, less the margin |
| `static orbit_points(orbit, mu, origin, samples) -> PackedVector2Array` | the orbit's outline round one period, through `position_at` — the same call the scene places bodies with |
| `static composition_text(content, count)` | the top constituents from the body's layers' compositions |
| `static format_age / format_period / format_pressure / format_kilometres / format_mass / format_distance / format_light_years` | the panel's own formatting (`%e` is not GDScript's) |
| `static star_in_range(star, range_ly)`, `star_colour(colour_index)`, `star_radius(magnitude)`, `star_halo(magnitude)`, `star_extinction(distance_ly)` | the star map's range test and display encodings |

### `StoichonSavedGamesPanel`

`addons/stoichon/save/saved_games_panel.gd`. **The histories above, the saves in them below** — a
history is a branch and a save a commit on it, so it is one browser with two levels, and choosing a
history is what the saves list below is about. Stacked rather than side by side because a save's label
is a date and a place, and it needs the whole width to be one readable line.

| Member | |
|---|---|
| `configure(player, session, system)` | it saves, loads, switches and starts stories, so it needs all three |
| `session_reloaded` | signal: a load, a switch or a new story moved the player |
| `opened()` | rebuilds everything, so the lists cannot show a save that is gone |
| `Save` / `New Story` / `Close` | in the button bar; renaming, playing and deleting a history are beside the histories list |

**Save is here because the row it writes appears in the list underneath it** — saving where you can
see the result. It is still the only way a save happens: no key, no autosave. The confirmation that
asks before a save removes the ones after it is this screen's `confirm_save` dialog, unchanged.

**Closing a dialog closes the dialog, and nothing else.** A dialog's Close emits `answered("Close")`
and hides itself; what the *screen* does with that answer is its own business, and in this screen it
is nothing. Only the screen's own Close button emits `closed`.

**Close goes back, not out.** This screen is opened *from* the personal-data screen through
`main.gd`'s `_open_from(screen, back)`, which records the screen to return to; closing the browser
returns there rather than dropping the player into the world. A screen opened by its own hotkey has no
way back and closes to the world, which is the same rule from the other side. `dismissed()` clears any
open dialog and its pending action, so a screen closed underneath a dialog cannot leave it standing
for the next open.

**A left click** on a save shows what it holds — the wheel scrolls the list and does nothing else,
which it does not do of its own accord (see `_on_save_clicked`).

**Nothing is behind a right-click.** What a row can do is written on the screen: Play, Delete and
the history's name field sit above the histories list, and a save's Load and Delete are in the
dialog its own row opens — a menu beside a save could only repeat them. Entries that do not apply
are **disabled rather than absent**: the current history cannot be played or deleted, and the trunk
can be neither.

**Reading a save is free** — loading one removes nothing, and the saves after it are named as what a
save from here *would* remove. **It is the save that asks**: nothing is written until it is
answered, and the dialog says the world is not rewound.

## Only names are editable

A name — the player's, an asset's, a history's — is the one thing a person legitimately types.
**Everything else a player has is a gameplay value**: credits move when something is bought,
condition when something is damaged. Typing into those would be a cheat with extra steps, so they
are shown and not offered. There is no longer a *Change my values* dialog, and its removal is the
point rather than a side effect.

**The word on the button says what commits the name**, which is the whole of how the difference is
communicated:

| | Button | Commits |
|---|---|---|
| the player's name | **Apply** | on **Save** — it is player state |
| an asset's name | **Apply** | on **Save** — likewise |
| a history's name | **Rename** | at once — it is a `git branch -m`, a repository operation |

Every one of them is **disabled until its field differs** from what stands, so a control never
offers to do nothing; Enter in the field is the same as pressing it. **An asset is referred to by
its id, which is why renaming one is safe**: nothing points at a name, so a location survives a
rename — the whole reason the id exists. An empty name is refused rather than written, because a
player with no name reads as a bug everywhere their name is shown.

**An edit is not a save**: the screen says `changed — press Save` rather than writing one behind the
player's back.

### Rebuilding from inside a control

`opened()` frees everything in `content`, so a control in there **cannot call it from its own
signal** — the button would be freed mid-emit, which Godot reports as *"freed or unreferenced while
a signal is being emitted"*. `_rebuild()` defers it by a frame, and is what a field, a list
selection or a rename calls instead. Found by the tests, which said exactly that.

## `StoichonPlayer`

`addons/stoichon/player/` — the player's own state: what they are and what they carry.
Player-owned per the world/player boundary; **a save holds it**, in `player/state.json`.

### `StoichonPlayer` — `RefCounted`

| Member | |
|---|---|
| `DEFAULT_NAME`, `DEFAULT_ATTRIBUTES`, `DEFAULT_ASSETS` | the placeholder starting state, handed out as **copies** on `reset()` |
| `attributes: Dictionary` | named values, starting with `Name`. Currency lives here too, being a quantity rather than a thing |
| `assets: Array` | things held, each `{id, name, type, value, location}` — `id` is generated once and never edited, because a location refers to it and a name can change |
| `location: StoichonLocation` | where the player is; the player and their ships are separate, and coincide when the player is inside one |
| `deleted: Array` | save tombstones, by hash — recorded in `player/deleted.json`, not in the state file |
| `display_name()`, `reset(name)`, `add_asset(...)`, `asset_by_id(id)` | |
| `to_dictionary()` / `from_dictionary(data)` | unknown keys ignored, so a newer save may carry more than this build knows |

## Save and load

`addons/stoichon/save/` — a world per repository, a history per playthrough, a save per commit. The
design and the measured feasibility are in the vault (`Save and Load Plan`); this is what exists.

### `StoichonGit` — `RefCounted`

The git command line, and nothing else. **Git decides what a valid branch name is**, so
`is_valid_branch_name` asks it rather than reimplementing the rules; `slug` only gets close, and a
test feeds it a corpus of awkward names and asserts git accepts every result.

Every call passes `-c user.name`, `-c user.email` and `-c commit.gpgsign=false`, so nothing depends
on the machine's git config.

| Member | |
|---|---|
| `REFUSED` | what `slug` replaces: space, `~ ^ : ? * [ ] \ / @` |
| `run(arguments) -> Dictionary` | `{"ok", "code", "lines"}` — blocking, and only ever for a deliberate act |
| `text(result) -> String` | |
| `is_clean() -> bool` | |
| `is_valid_branch_name(name) -> bool` | asked of git |
| `static slug(text) -> String` | a branch name a typed name can become; total, so it always yields something |

### `StoichonWorldRepo` — `RefCounted`

```
world.json    which world this is
world/        the world's durable state, written only when something changes it
player/       the player's state
```

The repo knows git and **nothing about what a save contains** — `save()` is handed the files to
write, so the format stays the caller's business, and `state_text`/`read_state` are only the
envelope.

| Member | |
|---|---|
| `static for_world(name) -> StoichonWorldRepo` | under `$XDG_DATA_HOME/stoichon/worlds/` |
| `exists() -> bool`, `create(world_reference) -> Dictionary` | |
| `save(files, label) -> Dictionary`, `commit(label) -> Dictionary` | `{"ok", "reason"}`; a save with nothing changed is refused rather than faked |
| `discard_working_tree() -> bool` | a save is a commit, so uncommitted writes were never a save |
| `saves(history) -> Array`, `affected_saves(hash, history) -> Array` | `{"hash", "time", "subject"}`; the history is explicit because the browser shows the saves of the history you have *selected*, which is not necessarily the one being played |
| `preview(hash, path) -> String` | read out of the commit; the working tree is untouched |
| `tip() -> String` | the commit the history stands on, abbreviated like `saves()`'s hashes |
| `rewind_to(hash) -> Dictionary` | move the tip back so the later saves leave the list; **the working tree is left alone**, which is what keeps the world's own state out of a do-over |
| `histories() -> Array`, `current_history()`, `has_history(name)` | |
| `create_history(name)`, `rename_history(from, to)`, `delete_history(name)`, `switch_history(name)` | all `{"ok", "reason"}` |
| `TRUNK`, `STATE_FILE`, `DELETED_FILE`, `STATE_FORMAT_VERSION` | |
| `static state_text(player_data, world_time, saved_realtime)`, `static read_state(text)` | |

**The trunk and the history you are playing cannot be deleted** — a new story branches from the
trunk, and git refuses a worktree's own branch anyway. Creating a history or switching first drops
anything uncommitted, because a dirty tree makes git refuse the switch.

### `StoichonSession` — `RefCounted`

One playthrough: the player, the world clock, and the repository that holds them. The repository
knows git and nothing about what a save contains; the player knows what a player is — **this is the
only place that knows a save is the player, the clock and the world.**

| Member | |
|---|---|
| `static for_world(name) -> StoichonSession` | under `$XDG_DATA_HOME/stoichon/worlds/` |
| `start(system) -> Dictionary` | brings the repository up, loads the last save, or starts the first story |
| `load_last() -> bool` | the state at HEAD; no git operation, because HEAD already *is* the last save |
| `load(hash) -> Dictionary` | reads the save out of the commit; nothing moves, in the history or the tree |
| `save(system) -> Dictionary`, `save_confirmed(system)`, `label(system) -> String` | |
| `new_story(name, system, player_name)` | branches from the trunk; history and player named separately |
| `saves()`, `affected_saves(hash)`, `preview(hash)`, `delete_save(hash)` | deletions are tombstones |
| `world_time: float`, `player_time: float`, `message: String`, `player`, `repo` | **two clocks**: the world's, and the crew's own proper time. **Both are saved** (`player_time` in the state envelope, defaulting to `world_time` for a save written before it existed) |
| `advance(seconds)` | **moves both clocks, from one place** — the player's by the frame's delta, the world's by `StoichonWorldTime.clock_rate(speed)` times it. A clock advanced only on a save is a clock that stands still while you fly, which is what this replaces |

**Reading a save is free; continuing from one is what costs.** `load()` reads the state out of the
commit, so every save stays in the list and nothing is lost by looking. The session remembers which
commit the state in memory came from, and when a save would continue from somewhere other than the
tip, `save()` **writes nothing at all** and returns `{"needs_confirmation", "affected"}` for the
screen to put to the player; `save_confirmed()` is the answer, and it is the one that moves the tip
back (`reset --soft`) — only the player's own paths are ever rewritten, so the world is not rewound.

**A save with nothing changed is refused, and the real-time stamp is deliberately not part of that
comparison** — otherwise the file would differ from the last one by a few seconds every time and
nothing would ever be "nothing changed".

`player/deleted.json` is the single record of deletions, and **its own commit**: writing the player's
state on a delete would make deleting a save *be* a save, appearing in the very list it was just
removed from. The list is built from commits that touched `player/state.json`.

On load the clock advances by how long the player was really away (`now − saved_realtime`), and never
runs backwards — a machine clock that is ahead does not take the world back with it.

### `StoichonLocation` — `RefCounted`

Where something is: a frame, and a position in it. Turned into words by `StoichonSystemScene.describe()`,
because saying "landed on Nix" needs the system's names and the player's assets — and `coordinate/`
should depend on neither.

| Member | |
|---|---|
| `frame_id: String`, `position: Vector3` | |
| `is_set() -> bool` | |
| `to_dictionary()`, `static from_dictionary(data)` | unreadable data gives an *unset* location, not an error |

`StoichonFrame` gains `frame_id` (and `SYSTEM_ID` for the one frame every system has).
`StoichonFrameTree` gains `register(frame)`, `frame_by_id(id)`, `place_in_frame(subject, frame,
position)` — which *sets* the transform rather than preserving it, because a save says where
something is — and `resolve_frame(id)` — resolving the **longest existing prefix**, so a save naming
a frame the system no longer has is placed at the frame that remains, at its origin, rather than
refused.

### `StoichonSystemScene` additions

| Member | |
|---|---|
| `frame_phrase(frame_id) -> String` | "landed on Nix", "above Nix", empty for a frame it does not have |
| `nearest_body_name(position) -> String` | |
| `StoichonWorldTime.format(seconds) -> String` | the world clock as a Terran date and time, e.g. "512-05-02 14:33". **In `save/world_time.gd`, not on the scene class** — a built scene knows about its bodies, and nothing about calendars. **The strip does not use it**: at aeons a date is five digits of noise |
| `StoichonWorldTime.since_bang(seconds) -> int` | the same instant as **seconds since the Big Bang** (`SECONDS_SINCE_BANG` = 13.787 Gyr, Planck 2018), which is what the HUD's Time group shows for both clocks. **The counter is float64 at 4.35e17, where one ULP is ~97 s** — the last two digits are noise, and that is worth nothing at this scale |
| `StoichonWorldTime.grouped(value) -> String` | thousands separators, hand-rolled rather than locale-dependent: nineteen digits is the one number here the eye cannot parse alone |
| `StoichonWorldTime.clock_rate(speed) -> float` | **how fast the world's clock runs per second of the crew's. 1.0 today**, deliberately: the light-time floor (`v_f / (c·tanh(v_f/c))`) is a later change and lands here, with everything that advances a clock already going through it |
| `describe(location, assets) -> String` | the location chain as prose, innermost first |
| `place_observer(location) -> bool` | puts the observer back where a save says it was. **False when the named frame is gone** — and then it places the observer at the system's `ship_start()` in the system frame, not at the surviving frame's origin, which for a surface frame is the centre of its body and for the system frame the centre of the star |
| `start_time: float` | the clock a story begins at, from the system file's `start.world_time` |

**A surface location restores the distance from the surface and the frame, not the tangential
offset** — and that is not a shortfall. A surface frame's placement is *derived*: the locale moves
under you as you land, so its origin is not saved and the saved position says where you were within
your locale, not where on a globe. On a featureless sphere the locale is anonymous. Terrain is what
makes the tangential part mean something, and then a surface will need a placement of its own.

The world clock is a Terran date and time (`StoichonWorldTime.format()`), carried by **Godot's own proleptic
Gregorian date arithmetic** rather than a table of months and leap-year rules of ours: seconds are
counted from the world's epoch, which reads as year 0, so a story can open in any year it likes. A
world that wants a calendar of its own is a thing to build when a story needs one.

### `StoichonPlayer` additions

| Member | |
|---|---|
| `location: StoichonLocation` | the player and their ships are separate; they coincide when the player is inside one, which is containment |
| assets carry `id`, `name`, `type`, `value`, `location` | the id is generated once and never edited, because a location refers to it |
| `add_asset(name, type, value, at) -> Dictionary` | |
| `asset_by_id(id) -> Dictionary` | |
| `deleted: Array` | the saves this player has deleted, by hash; recorded in `player/deleted.json` |
| `to_dictionary()` / `from_dictionary(data)` | unknown keys are ignored, so a newer save may carry more than this build knows |

## The game

`game/main.*` — fly around **Sol** and land on planets. The solar system comes from a
system file; the scene adds input, the camera's render range, the two screens and a readout.
`game/player_ship.gd` builds and places the player's ship, so the headless tests fly the identical
system and ship. It also derives **the ship's own temperature** (`temperature(scene, position)`): while
the ship is outside every body's air the HUD shows that instead of the nearest body's — a grey-body
equilibrium in the star's flux at the ship's own position, `(1−A)·E·aspect/σ)^¼`. `HULL_ALBEDO` and
`HULL_ASPECT` (absorbing cross-section / radiating area) are the **plug-in point for the ship asset**,
which will also supply thermal inertia; there is no asset yet, so the values are dark-hull guesses and
the reading is instantaneous equilibrium.

| Key | |
|---|---|
| `+` / `-` | throttle, signed: astern flies as fast as ahead. Ten seconds from zero to full |
| Backspace | throttle to zero at once |
| mouse | pitch and yaw — the mouse is captured while flying, because mouse look reads relative motion |
| `[` `]` | roll |
| `1` `2` `3` `4` `5` `6` | view forward, back, left, right, up, down — camera-local, in the ship's frame, so mouse look still steers and the view stays where it is put |
| T | cycle the selected target |
| P | hide/show the bodies |
| Escape | pause and open the personal data screen |
| F10 | free the mouse, or take it back — a click in the view takes it back too |
| Alt+C | pause and open the settings screen |

**The mesh error budget no longer has keys.** `lod.error_budget` is a *setting* and stays in the registry — it sets every body's tessellation — but the step-through was removed on 2026-10-20: the value is flown once and left at its best, so the brackets are better spent rolling. The HUD still reports the triangle count, which is the reading the trim was for.

**Every one of those is a binding** in the bindings file and can be changed there — Escape included, which
used to be the one exception because it released the mouse. **Flying captures the mouse** (mouse look reads
relative motion; a free pointer hits the screen's edges and sits over the view), a screen releases it,
closing one captures it again, and **`F10` toggles the pointer** — press to free it, press again or click in
the view to take it back. The
two screen hotkeys are read in `_input` rather than `_unhandled_input`, because Tab is also the UI's focus
key and the UI system would consume it first.

**The personal data screen is where the world is saved and browsed**: Save and New Story act on the
world, and **names are the only thing editable there** — a name each for the player, for what they
hold, and for the history being browsed. There is deliberately no save
key: a save is a deliberate act, and **a save that continues from an older one says first which saves
it removes** — reading a timeline costs nothing, and it is saving from it that rewrites the future.

## Tests

`tests/` — headless, synchronous, no test framework dependency. See the README for the command.

Three things the headless suite cannot cover, each with its own tool:

```
./tests/shader_check.sh    compile the shaders for real — headless Godot does not compile them at all
./tests/gpu_check.sh       the GPU bakes against their references (cloud_gpu and surface_gpu), under xvfb
./tests/screenshot.gd      render one frame offscreen and save a PNG
```

**The screenshot rig is how the visual work gets reviewed without asking a person.** Headless Godot
neither compiles shaders nor draws, so "is it visible" is not a question any test can answer:

```
xvfb-run -a godot-double-mono --path . --script res://tests/screenshot.gd
SHOT_BODY=Earth SHOT_ALT=20000000 SHOT_PATH=/tmp/shot.png SHOT_FRAMES=90
```

| Variable | |
|---|---|
| `SHOT_BODY` / `SHOT_ALT` | put the ship above that body on its **day side**, at that altitude, and aim at it |
| `SHOT_PATH` / `SHOT_FRAMES` | where to save, and how many frames to settle for |
| `SHOT_AIM` | `level` along the **horizon**, `up` straight up the body's vertical. Without it the camera is aimed down a radial, so no shot can contain a horizon, a limb or a sky |
| `SHOT_PITCH` | aim at an **elevation in degrees** (0 level, 90 up, -90 down). The general case — `level` and `up` are its two ends. **This is what a sky gradient has to be measured with** |

## See also

- [`../README.md`](../README.md)
