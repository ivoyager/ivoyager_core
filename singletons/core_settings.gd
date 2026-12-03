# core_settings.gd
# This file is part of I, Voyager
# https://ivoyager.dev
# *****************************************************************************
# Copyright 2019-2026 Charlie Whitfield
# I, Voyager is a registered trademark of Charlie Whitfield in the US
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
# *****************************************************************************
extends Node

## Singleton [IVCoreSettings] holds Core plugin settings.
##
## All settings here should be set before or during the first step of
## [IVCoreInitializer] init by config file, preinitializer script, project
## autoload, or something similar. See [IVCoreInitializer] class documentation
## for details on how to do this.[br][br]
##
## [b]Important Class File Docs[/b][br][br]
##
## * [IVUniverseTemplate] for scene tree construction.[br]
## * [IVCoreInitializer] & [IVCoreSettings] for plugin init & settings.[br]
## * [IVGlobal] & [IVStateManager] for runtime state management.[br]
## * [IVBody] for the physical 3D world. (Also has roadmap details.)[br]
## * [IVOrbit] for orbital mechanics. (Has more roadmap for spacecraft thrust).


# Dev note: Don't add non-Godot class dependencies in this file! These are
# avoided here to prevent circular reference issues.


const AUTOMATION_PROPERTIES: Array[StringName] = [
	&"wait_for_start",
	&"disable_pause",
	&"disable_exit",
	&"disable_quit",
	&"allow_time_setting",
	&"allow_time_reversal",
	&"allow_maximum_speed",
	&"start_time_date_clock",
	&"start_time_is_terrestrial_time",
	&"home_name",
	&"body_tables",
	&"headless_mode",
]


## Set false to disable thread use throughout the Core plugin. This
## can be helpful for debugging. Some class files also have property
## [param use_threads]. In these classes, both this setting and the file
## setting must be true for threads to be used.
var use_threads := true

## Builds none of the simulation's 3D visuals: no body models, lights, rings, HUD
## symbols, labels or orbit lines, star field or small-body points, no asset files for
## them, and none of the managers that serve only them. The GUI, the camera, selection
## and HUD state remain. True by default where nothing can be drawn: a run with
## [code]--headless[/code] or on the dummy renderer. Read at startup, so set it in a
## preinitializer. See [i]Culling, visibility and lifecycle[/i] in VISUAL_MODEL.md.
var headless_mode := (DisplayServer.get_name() == "headless"
		or RenderingServer.get_current_rendering_driver_name() == "dummy")
## Frame rate in [member headless_mode], set as [member Engine.max_fps]: what a windowed
## run gets on the most common monitors. 0 leaves Godot's own headless pace, about 145.
var headless_fps := 60

## If true (default), [IVTimekeeper] will set [member Engine.time_scale] to
## follow changes in game speed. Note that ivoyager_core almost never uses
## [code]delta[/code] from [code]_process()[/code] and compensates for
## [member Engine.time_scale] in the rare cases where it does. So this setting
## has no effect on simulator function either way.
var manage_engine_time_scale := true

## See [IVDynamicLight].
var dynamic_lights := true
## Enables the physical-light system: photometric sunlight with a software
## compensating camera (see IVExposureManager), in place of the
## [code]nonphysical_*[/code] lighting below. "enable" rather than "apply"
## because activation additionally requires the cached user setting
## [code]&"physical_light"[/code], whose Options popup row appears when this is
## true. False costs nothing (the manager is never instantiated). Requires
## [member dynamic_lights].
var enable_physical_light := false
## See [IVDynamicLight]. Values just over 1.0 give a small but realistic
## looking blowout Earth.
var nonphysical_energy_at_1_au := 1.6
## See [IVDynamicLight]. Real-world physical is 2.0 (1/r^2). A much smaller
## value is needed unless there is camera compensation.
var nonphysical_attenuation_exponent := 0.5
## If <INF, overrides magnitude cutoff specified in small_bodies_group.tsv.
var sbg_mag_cutoff_override := INF
## By default, the simulator starts without waiting (as in the Planetarium).
## If using a splash screen, set this value to true and start the simulation
## using [method IVStateManager.start] (e.g., via [IVStartButton] in the
## splash screen menu).
var wait_for_start := false
## See [IVStateManager].
var disable_pause := false
## See [IVStateManager].
var disable_exit := false
## See [IVStateManager].
var disable_quit := false
## If true, closing the window quits through [method IVStateManager.quit], with its
## confirmation and thread stop, and the window stays open while that confirmation is
## open. If false (default), Godot quits at once, without either. Where quit is
## unavailable, either before [member IVStateManager.prestart], while a system builds
## or exits, or with [member disable_quit], the window still closes at once.
var route_window_close_to_quit := false
## Sizes available for setting "gui_size". See also [member gui_size_multipliers].
var gui_size_settings: Dictionary[StringName, int] = {
	GUI_SMALL = 0,
	GUI_MEDIUM = 1,
	GUI_LARGE = 2,
}
## Size multipliers for each of [member gui_size_settings]. The default setting,
## GUI_MEDIUM, is not 1.0: the base sizes these multiply (in [IVThemeManager], and
## in every [IVControlModResizable] and [IVControlModSpacing]) are the GUI_LARGE
## setting. Before adjusting, consider the rounding: font sizes, margins and
## spacing are rounded to whole pixels after multiplication.
var gui_size_multipliers: Array[float] = [0.625, 0.75, 1.0]
## Scales the 2D GUI and the HUD by the screen's own scale (Windows display scaling, or
## the browser's devicePixelRatio), so they keep their size on a hi-DPI screen: see
## [IVGraphicsManager]. False leaves 1 GUI pixel to 1 screen pixel. Assumes the project's
## stretch mode is disabled.
var apply_display_scale := true
## Keeps a user from being stranded by a graphics setting the machine can't carry: a start that
## crashes or freezes has the next one restore the graphics settings to their defaults (see
## [member IVSettingsManager.graphics_settings]), and [IVGraphicsRescue] offers them when
## frames crawl. False by default in editor builds, where a run stopped from the editor would
## count as a failed start. False costs nothing (the rescue node is never instantiated).
var enable_graphics_rescue := !OS.has_feature("editor")

## Start time as an array of [year, month, day, hour, minute, second]. Used by
## [IVTimekeeper].
var start_time_date_clock: Array[int] = [2026, 1, 1, 0, 0, 0]
## If true, start time is Terrestrial Time (TT), otherwise, Universal Time (UT).
## Used by [IVTimekeeper]. See also [member IVTimekeeper.terrestrial_time_clock].
var start_time_is_terrestrial_time := false

## Used by [IVCamera].
var start_camera_fov := IVMath.get_fov_from_focal_length(24.0)

## Enables time setting functionality in [IVTimekeeper] and GUI widgets. Also
## needed for OS time synchronization. (Used by Planetarium.)
var allow_time_setting := false
## Enables time reversal in [IVSpeedManager] and elsewhere. (Used by Planetarium.)
var allow_time_reversal := false
## In a debug build ([method OS.is_debug_build]), adds a maximum speed after the project's
## [member IVSpeedManager.speeds], at which time runs forward as fast as
## [member IVTimekeeper.time_limiter] allows. A project that sets this keeps a valid limiter
## whenever that speed is selected.
var allow_maximum_speed := false
## If true (default), "admin" popups like the main menu, options, etc., will
## stop the simulator while open. If false, the simulator will continue running.
var popops_can_stop_sim := true
## If true (default), overrides most "stop simulator" mechanics for multiplayer
## games. See [IVStateManager] for comments on WIP multiplayer code.
var limit_stops_in_multiplayer := true # overrides most stops

#var multiplayer_disables_pause := false # server can pause if false, no one if true
#var multiplayer_min_speed := 1

## Set true to enable fullscreen toggling. See also [IVFullScreenManager], which
## is not present in default Core initialization.
var allow_fullscreen_toggle := false
## Sets the radial segments of the FINEST shared sphere mesh used by bodies with no other mesh —
## the top of the distance LOD ladder [IVShellsModel] selects from — and the azimuth steps of the
## atmosphere limb's annulus mesh, which is built at this resolution alone. Rings are always half
## this, at every rung, which is what makes the facets square. See [IVResourceInitializer] for
## mesh construction and for the ladder's floor.
var max_sphere_resolution := 256
## Sets the rows of the atmosphere limb's annulus mesh, between its inner edge inside the
## disc and the shell's silhouette. More rows follow farwarp's compression more closely when
## the camera is at a craft beside the planet; fewer than 6 let a chord dip under the disc.
## See [IVResourceInitializer] for mesh construction.
var limb_annulus_rows := 8
## Sets subdivision of the shared [PlaneMesh] used by [IVRings] (see
## [IVResourceInitializer]). Enough subdivision lets the per-vertex farwarp remap approximate the
## compression curve across the ring span.
var plane_mesh_subdivisions := 64
## Sets closed-orbit state-path resolution ([method IVOrbit.refresh_state_path]): knots per family
## (uniform anomaly + uniform tangent-turn, so up to ~2x total at high eccentricity). [IVPathVisual]'s
## rebased line Hermite-refines between these knots for smoothness, and its render-frame pin holds the
## line ON the body at any density — so the worst mid-knot Hermite bow (scales as N^-4; meters-scale
## for a Juno-class e = 0.98 orbit at 500) shows only mid-field, where there is no reference to see it
## against. Density's real cost is the per-knot scan on every rebake.
var vertecies_per_orbit := 500
## Sets state-path knots per [IVTrajectory] segment (uniform anomaly). A transfer segment spans years
## to decades, so its mid-knot Hermite bow is larger than a closed orbit's (~340 m worst on Voyager
## Sun legs at 500, N^-4) — but the render-frame pin holds the line ON the body at any density, and
## the bow shows only mid-field, unreferenced. This is also the Tier-1 coarse polyline density; the
## whole-trajectory knot total sets the per-rebake scan cost, which dominates rebased-mode CPU.
var vertecies_per_trajectory_segment := 500
## Sets resolution of the shared unit conic meshes drawing all non-rebased orbit lines in
## [IVPathVisual]. Facet angle peaks at the apsides at ~(2 pi / N) / sqrt(1 - e^2), so N must cover
## the highest-eccentricity orbit displayed (4096 keeps e = 0.98 under ~0.5 deg). The meshes are
## shared, so the cost is per drawn vertex, not per body.
var vertecies_per_conic_mesh := 4096
## Sets resolution of orbit/trajectory lines used by [IVSBGOrbitsVisual] (e.g.,
## for 10000s of asteroid orbits as [MultiMeshInstance3D]). See
## [IVResourceInitializer] for construction of common orbit/trajectory meshes. 
var vertecies_per_orbit_low_res := 100
## Defines the maximum visual extent of open conics (i.e., parabolic and hyperbolic
## trajectories) relative to the unit conic. See [IVResourceInitializer].
var open_conic_max_radius := 1e10
## Limits camera distance. Used by [IVCamera].
var max_camera_distance := 5e3 * IVUnits.AU
## Radius multiplier used to set [member GeometryInstance3D.visibility_range_end]
## in [IVBodyVisual] and [IVRings].
var radius_multiplier_visibility_range_end := 4000.0
## Enables body sleep: [IVBodyProximityMonitor] stops processing and hides a body
## flagged [code]sleep[/code] in its table while nothing it carries could show. False
## keeps every body awake, while the monitor goes on setting HUD visibility and mouse
## targets. Read once at startup, so set it in a preinitializer.
var apply_body_sleep := true
## Enables "farwarp" compression: beyond a camera-relative start distance (see
## [member farwarp_start_ratio]), body model spaces, HUD position symbols, and
## line/point shaders are re-rendered along the camera ray at logarithmically
## compressed distance with angular size exactly preserved, so distant objects
## (e.g., the Moon and Sun viewed from a spacecraft) are not culled by the
## camera far plane. True [IVBody] positions are never modified. See
## [IVFarwarpManager].
var apply_farwarp := true
## Farwarp compression starts at camera-to-target distance times this ratio;
## everything closer is untouched (the remap is exactly identity inside the
## start distance). Must stay well under 1e6 (the [IVCamera] far-plane
## multiplier); 1e4 leaves 100x headroom while the compressed universe spans
## less than ~29x the start distance. See [member apply_farwarp].
var farwarp_start_ratio := 1e4
## Enables the per-body point-spread quad ([IVBodyPSF]): an in-scene star and every
## planetary-mass object with a geometric albedo draw the camera's PSF response to
## their flux, so a body shrinking past its disc becomes a photometric point instead
## of vanishing, and under physical light a resolved body keeps the glare wing that
## renders crescent glow.
## Off, those bodies take the fixed distance cull below like any other and their discs
## do not fade. See [member IVBody.psf_handoff] and [method IVBodyPSF.is_applicable].
var apply_body_psf := true
## Enables the analytic eclipse, transit and ring shadows in receiving shaders,
## plus eclipse/ring dimming of the local lights. When false those terms stay
## inert (astronomical-scale shadows are then absent entirely - shadow maps
## don't serve them), but [IVSunOcclusionManager] keeps running for its
## ambient_light feed, which receiving shaders rebuild their ambient from.
var apply_analytic_shadows := true
## Keeps the [IVDynamicLight] shadow maps (Godot directional shadow maps for the
## local true-position scene, e.g. spacecraft self-shadowing) under the
## Compatibility renderer too. False drops them there, and the lights go on
## lighting their size domains unshadowed. Historically disabled for
## Compatibility-renderer defects - light_cull_mask / shadow_caster_mask not
## respected, lit surfaces overbright with shadowed lights, and color handling
## shifting once any light casts shadows (godotengine/godot#90259). Set false if
## those resurface (notably on some web export targets), or for the compile
## time: false takes a lit shader from four GL programs to one, a large part of
## a Compatibility cold start (see [i]The light configuration[/i] in
## [code]GRAPHICS_PROFILING.md[/code]).
## The analytic astronomical shadows ([member apply_analytic_shadows]) are
## independent of this and work either way.
var apply_gl_compatibility_shadows := true
## Lets each shadow-mapped [IVDynamicLight] switch its directional shadow map off while
## nothing local would draw into it or read it. True stops an atlas that renders nothing
## from being set up and cleared every frame - 7-22 % of a weak integrated GPU's frame
## under Forward+ (see [code]GRAPHICS_PROFILING.md[/code]), which is every view with no
## spacecraft or local scene near the camera. False keeps the maps configured at all
## times, and that is the only configuration a shader warm-up can cover completely: the
## number of shadowed directional lights in a frame is a shader specialization input for
## every lit instance, so each distinct number a session reaches compiles its own
## programs for every lit shader - synchronously, and on the main thread, under the
## Compatibility renderer (see [code]GRAPHICS_PROFILING.md[/code]). The relief is
## a Forward+ effect and the risk is a Compatibility one, which is why this is opt-in.
## A body joins the decision by holding [constant IVGlobal.LOCAL_SHADOW_CASTER]; geometry
## that is not an [IVBody] - a project's own level scene - must declare itself through
## [method IVDynamicLight.add_local_shadow_geometry]. Inert where the light stack carries
## no shadow maps (see [member apply_gl_compatibility_shadows]).
var apply_empty_shadow_pass_skip := false
## Directory used (created if needed) for cache files. See [IVCacheHandler].
var cache_dir := "user://cache"
## Enables float precisions in [IVTableData]. This is used by Planetarium to
## reproduce data table significant digits in GUI display. (Probably not needed
## for most game usage.)
var enable_precisions := false
## Sets initial GUI selection and [IVCamera] location in a new game.
var home_name := &"PLANET_EARTH"


## Set all [member VisualInstance3D.layer] values based on size scale.
## See [member size_layers].
var apply_size_layers := true
## Defines size "scales" used to set [member VisualInstance3D.layer] values.
## These layers are needed for lighting to work over vast scale differences,
## from planets to small spacecraft: each size scale is lit by its own
## [IVDynamicLight] instance, and only the smaller-scale (shadow-mapped)
## lights serve local-scene shadows (astronomical-scale shadows are analytic;
## see [IVSunOcclusionManager]). If the array has 2 values, that defines 3
## "size scales" (>= index 0, >= index 1, < index 1). These 3 scales will set
## bit 0b0001, 0b0010, and 0b0100 (respectively) in the layer value.[br][br]
## 
## [member VisualInstance3D.layer] will be set for the visual model used by
## a body based on its [member IVBody.mean_radius].[br][br]
##
## See [method get_visualinstance3d_layer_for_size].[br][br]
## 
## To disable this mechanism, set [member apply_size_layers] = false. Layers
## won't be modified and [IVDynamicLight] won't be used ([OmniLight3D] will be
## used instead).[br][br]
## 
## Note: under the Compatibility renderer (e.g. HTML5 export) the smaller-scale
## lights keep their shadow maps only if [member apply_gl_compatibility_shadows]
## is true.
var size_layers: Array[float] = [
	# larger mean_radius gets mask 0b0001
	100.0 * IVUnits.KM, # smaller mean_radius gets mask 0b0010
	0.1 * IVUnits.KM, # smaller mean_radius gets mask 0b0100
]
## Bodies within this true distance (and within the farwarp start) hold
## [constant IVGlobal.LOCAL_SHADOW_CASTER], letting nearby "terrain" cast into
## the local shadow maps (e.g., crater walls shadowing a lander). Should cover
## the largest shadowed [code]shadow_max_ceiling[/code] in dynamic_lights.tsv;
## keeping it bounded stops sunward planets at astronomical distances from
## being extruded into the maps. See [method IVBody.update_farwarp].
var local_shadow_caster_ceiling := 1e5 * IVUnits.KM
## Contains all data tables that specify IVBody instances. Used by
## [IVAssetPreloader], [IVTableSystemBuilder], and possibly elsewhere.
var body_tables: Array[StringName] = [&"stars", &"planets", &"asteroids", &"moons", &"spacecrafts"]

## Path to the position-symbol atlas: a grid of white-on-transparent shapes (see
## [code]resources/ivoyager_symbol_atlas_generator.py[/code] for the shipped default).
## Loaded at runtime by [IVAssetPreloader]. Replace with a project atlas by overriding
## this path together with [member symbol_atlas_columns] and [member symbol_atlas_rows].
var symbol_atlas_path := "res://addons/ivoyager_core/resources/ivoyager_symbol_atlas.png"
## Columns in [member symbol_atlas_path]. A body or [IVSmallBodiesGroup] symbol type
## is a row-major index into the atlas ([code]col = symbol_type % symbol_atlas_columns[/code],
## [code]row = symbol_type / symbol_atlas_columns[/code]); a symbol type of -1 means
## "no shape" (a flat point). The grid must cover the largest symbol type used in data tables.
var symbol_atlas_columns := 3
## Rows in [member symbol_atlas_path]. See [member symbol_atlas_columns].
var symbol_atlas_rows := 4


## If >0.0, an artificial stroboscopic visual effect is generated for fast
## rotating bodies that is more stable and pleasing than the "natural"
## stroboscopic effect from process frames. Value is a simulated frames per
## second for [IVBody] rotation. Values much smaller than actual frame rates
## (e.g., ~10.0 or ~5.0) might give desirable visual effects. Default 0.0
## disables the effect.
var stroboscope_frames_per_second := 0.0
## Minimum blur (in radians) when a body exhibits stroboscopic rotation. [member
## stroboscope_frames_per_second] must be greater than 0.0.
var stroboscope_minimum_blur := 0.025
## Motion blur multiplier when a body exhibits stroboscopic rotation. [member
## stroboscope_frames_per_second] must be greater than 0.0.
var stroboscope_motion_blur := 0.1


func _enter_tree() -> void:
	IVFiles.init_from_config(self, IVGlobal.ivoyager_config, "core_settings")


## Called by [IVStateManager] to test valid settings.
func assert_valid_settings() -> void:
	assert(gui_size_multipliers.size() == gui_size_settings.size())
	assert(stroboscope_frames_per_second >= 0.0)
	assert(farwarp_start_ratio > 0.0)
	assert(symbol_atlas_columns > 0 and symbol_atlas_rows > 0)


## Number of size domains [member size_layers] defines; 1 when
## [member apply_size_layers] == false. Domain [code]i[/code] is layer bit
## [code]1 << i[/code]. See [method get_visualinstance3d_layer_for_size].
func get_size_domain_count() -> int:
	if not apply_size_layers:
		return 1
	return size_layers.size() + 1


## Return is the appropriate layer mask for [param mean_radius] specified
## by [member size_layers]. Returns 1 if [member apply_size_layers] == false
## (which is the default [member VisualInstance3D.layer] value).
func get_visualinstance3d_layer_for_size(mean_radius: float) -> int:
	if not apply_size_layers:
		return 1
	var layer := 1
	for size in size_layers:
		if mean_radius < size:
			layer <<= 1
	return layer


## True when a body of [param mean_radius] should hold [constant
## IVGlobal.LOCAL_SHADOW_CASTER] statically: the smallest size scale
## (spacecraft) is always local when visible, and everything is when farwarp
## or size layers are off (no dynamic granting runs then; see
## [method IVBody.update_farwarp]).
func get_static_local_shadow_caster(mean_radius: float) -> bool:
	if not apply_farwarp or not apply_size_layers:
		return true
	return mean_radius < size_layers[size_layers.size() - 1]
