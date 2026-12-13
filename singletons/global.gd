# global.gd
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

## Singleton [IVGlobal] provides global properties, signals, and enums.
##
## Dictionaries and arrays are usually populated and/or updated by a single
## external class. Container references are never overwritten, so it's safe
## to keep local references in class files; this is particularly useful for
## optimized access to simulator "time" at [member times][0].[br][br]
##
## Almost all signals are emitted by external code.[br][br]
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


## Emitted by [IVLanguageManager] after it adds its translations and sets the
## locale. This is early in [IVCoreInitializer] init before program objects have
## been added. May be useful for boot or splash screen.
signal translations_imported()
## Emitted by [IVTableInitializer] after data tables have been postprocessed.
## This is early in [IVCoreInitializer] init before program objects have been
## added.
signal data_tables_postprocessed()
## Emitted by [IVStateManager] immediately before simulator start, and by
## [IVLanguageManager] after the user changes the language. All objects
## that signal "something_changed" for UI should signal now. UI that polls
## (instead of responding to signals) should update too.
signal ui_dirty() 
## This signal should be emitted by whatever Camera3D class becomes current.
## (There is no Viewport signal so it is up to the newly active camera to signal.)
signal current_camera_changed(camera: Camera3D)
## This signal should be emitted by any Camera3D class used in the simulator.
## It tells the simulator where the camera is for graphic and other updating purposes,
## so emit it again whenever an IVBody above the camera reparents.
signal camera_tree_changed(camera: Camera3D, parent: Node3D, star_orbiter: Node3D, star: Node3D)
## This signal should be emitted by any Camera3D class used in the simulator.
## It's used for things like size compensation in [IVBodyPositionVisual].
signal camera_fov_changed(fov: float)
## Emit from anywhere when the named selectable [param name] becomes an invalid
## selection target — e.g. an [IVBody] leaving its [member IVBody.begin]/[member
## IVBody.end] lifespan (see [signal IVBody.within_lifespan_changed]). [IVSelectionManager]
## listens and, if [param name] is the current selection, bumps selection up to its parent.
signal selection_invalidated(name: StringName)
## This signal is emitted by [IVGlobal] code connected to the root viewport, and
## by [IVGraphicsManager]. Signals when the viewport size, the display scale or the
## 3D render scale changes, and also on [signal ui_dirty]. [param size] is the
## visible size in logical pixels, the 2D GUI's; for the 3D render's, see [method
## IVGraphicsManager.get_render_size].
signal viewport_size_changed(size: Vector2)
## Emit from anywhere for [IVConfirmationDialog]. An empty [param cancel_txt] makes a notice.
signal confirmation_required(text: StringName, action: Callable, stop_sim: bool,
		title_txt: StringName, ok_txt: StringName, cancel_txt: StringName)
## Emit from anywhere for [IVMainMenuBasePopup].
signal main_menu_requested()
## Emit from anywhere to close [IVMainMenuBasePopup].
signal close_main_menu_requested()
## Emit from anywhere to open [IVOptionsPopup], or to close it if it's open.
signal options_requested()
## Emit from anywhere to open [IVHotkeysPopup], or to close it if it's open.
signal hotkeys_requested()
## Emit from anywhere to require closing of all "admin" popups (main menu, options, etc.).
signal close_admin_popups_required()
## Emit from anywere to request show/hide all GUI. This is listened to by
## [IVShowHideUI]. The second arg is ignored if [param is_toggle] is true.
signal show_hide_gui_requested(is_toggle: bool, is_show: bool)


## Generic confidence levels for table-driven values. Used by data tables
## where a fact may be doubtful, unknown, or probable.
enum Confidence {
	CONFIDENCE_NO,
	CONFIDENCE_DOUBTFUL,
	CONFIDENCE_UNKNOWN,
	CONFIDENCE_PROBABLY,
	CONFIDENCE_YES,
}

## Duplicated from I, Voyager's Save plugin ([enum IVSaveUtils.PersistMode]).
## This is used in the Core plugin because the Save plugin may not be present.
enum PersistMode {
	NO_PERSIST, ## Non-persist object.
	PERSIST_PROPERTIES_ONLY, ## Object will not be freed (Node only; must have stable NodePath).
	PERSIST_PROCEDURAL, ## Object will be freed and rebuilt on game load (Node or RefCounted).
}


## Duplicated from [enum RenderingDevice.DeviceType], with the same values, for
## [member video_adapter_type]. Use it in place of the engine's enum, which a build
## without [RenderingDevice] (every web export) does not have: a script that names
## [RenderingDevice] fails to parse there.
enum DeviceType {
	DEVICE_TYPE_OTHER,
	DEVICE_TYPE_INTEGRATED_GPU,
	DEVICE_TYPE_DISCRETE_GPU,
	DEVICE_TYPE_VIRTUAL_GPU,
	DEVICE_TYPE_CPU,
}


## Persist mode for the ivoyager_save plugin. Safe to use if plugin is not present.
const NO_PERSIST := PersistMode.NO_PERSIST
## Persist mode for the ivoyager_save plugin. Safe to use if plugin is not present.
const PERSIST_PROPERTIES_ONLY := PersistMode.PERSIST_PROPERTIES_ONLY
## Persist mode for the ivoyager_save plugin. Safe to use if plugin is not present.
const PERSIST_PROCEDURAL := PersistMode.PERSIST_PROCEDURAL

const AUTOMATION_USER_PROPERTIES: Array[StringName] = [&"date", &"clock"]
const AUTOMATION_PROPERTIES: Array[StringName] = [&"times", &"date_aux"]


## [member VisualInstance3D.layers] bit marking a shadow caster for the local
## (near/middle) shadow-mapped [IVDynamicLight] instances. Near-domain objects
## (spacecraft scale) carry it statically; larger bodies are granted it only
## while close enough to be true-position "terrain" (see
## [method IVBody.update_farwarp]), which keeps farwarp-remapped geometry out
## of the shadow maps. Astronomical-scale shadows don't use shadow maps at all;
## see [IVSunOcclusionManager].
const LOCAL_SHADOW_CASTER := 0b1_0000_0000

## Project setting in which a Forward+ run records [member video_adapter_type] for
## a later Compatibility run, in the project's settings override file (written by
## [IVGraphicsManager]).
const VIDEO_ADAPTER_TYPE_SETTING := "ivoyager/video_adapter_type"



## Maintained by [IVTimekeeper] and [IVSpeedManager]. Holds [0] time,
## [1] speed_multiplier, [2] clock_time, [3] julian_day_number (as a whole
## number float).[br][br]
##
## Simulator [param time] at index 0 is Terrestrial Time with J2000 epoch in
## units defined by [constant IVUnits.SECOND].[br][br]
##
## [param speed_multiplier] is the same as [member Engine.time_scale] with
## default [member IVCoreSettings.manage_engine_time_scale] == true and
## [member IVCoreSettings.allow_time_reversal] == false, but can differ
## otherwise. See [IVSpeedManager] for details.[br][br]
##
## See [IVTimekeeper] for [param clock_time] and [param julian_day_number].
## Note that indexes may be added in the future for implementation of epoch
## changes (see TODO comment in [IVAstronomy]).
var times: Array[float] = [0.0, 1.0, 0.0, 0.0]
## Maintained by [IVTimekeeper]. Represents the fractional part of [member
## IVTimekeeper.clock_time] as clock integers: [0] hour, [1] minute, [2] second.
var clock: Array[int] = [0, 0, 0]
## Maintained by [IVTimekeeper]. Holds Gregorian calendar integers: [0] year,
## [1] month, [2] day.
var date: Array[int] = [0, 0, 0]
## Maintained by [IVTimekeeper]. Holds [0] quarter (1 - 4), [1] ordinal_quarter,
## [2] ordinal_month, where "ordinal" means cumulative count since 0000-01-01
## (these are monotonic increasing values).
var date_aux: Array[int] = [0, 0, 0]
## Populated by [IVCoreInitializer]. Holds instantiated "init" and "program"
## objects (base or override classes).
var program: Dictionary[StringName, Object] = {}
## Populated by [IVResourceInitializer]. Holds shaders and constructed resources
## that can be shared, e.g., a common sphere mesh (for untextured shells models) and
## a common circle mesh (for all closed orbit visuals). 
var resources: Dictionary[StringName, Resource] = {}


## Project can set if needed. Persisted by [IVSaveManager] if the Save plugin is present.
var game_mod := ""
## The Core plugin version from res://addons/ivoyager_core/plugin.cfg. Read only!
var ivoyager_version: String
## Assets version from res://addons/ivoyager_assets/assets.cfg (if present). Read only!
var assets_version: String
## The Core plugin ConfigFile generated from res://addons/ivoyager_core/ivoyager_core.cfg
## with possible overrides in res://ivoyager_override.cfg and res://ivoyager_override2.cfg.
## Read only!
var ivoyager_config: ConfigFile = IVPluginUtils.get_config_with_override(
		"res://addons/ivoyager_core/ivoyager_core.cfg",
		"res://ivoyager_override.cfg",
		"res://ivoyager_override2.cfg")
## Indicates project running with Compatibility renderer. Read only!
var is_gl_compatibility := RenderingServer.get_current_rendering_method() == "gl_compatibility"
## The GPU's type, e.g. for choosing defaults on integrated graphics. The
## Compatibility renderer reports [constant DeviceType.DEVICE_TYPE_OTHER]
## whatever the GPU, so there this is the type the last Forward+ run recorded (see
## [constant VIDEO_ADAPTER_TYPE_SETTING]), or DEVICE_TYPE_OTHER if none has, as
## on the web. Read only!
var video_adapter_type := _get_video_adapter_type()



static func _get_video_adapter_type() -> DeviceType:
	if RenderingServer.get_current_rendering_method() != "gl_compatibility":
		var reported: int = RenderingServer.get_video_adapter_type()
		return reported as DeviceType
	var recorded: int = ProjectSettings.get_setting(VIDEO_ADAPTER_TYPE_SETTING,
			DeviceType.DEVICE_TYPE_OTHER)
	return recorded as DeviceType


func _enter_tree() -> void:
	var plugin_config := IVPluginUtils.get_config("res://addons/ivoyager_core/plugin.cfg")
	assert(plugin_config, "Could not load plugin.cfg")
	ivoyager_version = plugin_config.get_value("plugin", "version")
	var assets_config := IVPluginUtils.get_config("res://addons/ivoyager_assets/assets.cfg")
	if assets_config and assets_config.has_section("ivoyager_assets"):
		assets_version = assets_config.get_value("ivoyager_assets", "version")


func _ready() -> void:
	get_tree().get_root().size_changed.connect(_on_viewport_size_changed)
	ui_dirty.connect(_on_viewport_size_changed)


## The [member program] objects by role ("Timekeeper", "SpeedManager", ...), for an
## automation client to address. A role outlives a project's replacement class.
func get_automation_objects() -> Dictionary[StringName, Object]:
	return program


func _on_viewport_size_changed() -> void:
	viewport_size_changed.emit(get_tree().get_root().get_visible_rect().size)
