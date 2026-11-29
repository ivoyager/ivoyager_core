# I, Voyager - Core (plugin)

This Godot Editor plugin runs an orbital simulation, with content data tables and binaries representing our Solar System.

[Homepage](https://www.ivoyager.dev) | [Forum](https://github.com/orgs/ivoyager/discussions) | [Issues](https://github.com/ivoyager/ivoyager_core/issues) | [Changelog](https://github.com/ivoyager/ivoyager_core/blob/master/CHANGELOG.md)  

### Overview

Functionality of this plugin can be modified extensively using external scripts and/or config files. It's best to view documentation from within the Godot Editor, but here are repository links to key document classes:

* [IVUniverseTemplate](https://github.com/ivoyager/ivoyager_core/blob/master/tree/universe_template.gd) for scene tree construction.
* [IVCoreInitializer](https://github.com/ivoyager/ivoyager_core/blob/master/singletons/core_initializer.gd) & [IVCoreSettings](https://github.com/ivoyager/ivoyager_core/blob/master/singletons/core_settings.gd) for plugin init & settings.
* [IVGlobal](https://github.com/ivoyager/ivoyager_core/blob/master/singletons/global.gd) & [IVStateManager](https://github.com/ivoyager/ivoyager_core/blob/master/singletons/state_manager.gd) for runtime state management.
* [IVBody](https://github.com/ivoyager/ivoyager_core/blob/master/tree/body.gd) for the physical 3D world.
* [IVOrbit](https://github.com/ivoyager/ivoyager_core/blob/master/tree_components/orbit.gd) for orbital mechanics.

Three design documents describe the simulation at the level of logic and invariants, each with its own TODO list:

* [PHYSICAL_MODEL.md](https://github.com/ivoyager/ivoyager_core/blob/master/PHYSICAL_MODEL.md) for the objective simulation: bodies, orbits, trajectories, rotation, time, scale, small-body groups, and the persisted state.
* [VISUAL_MODEL.md](https://github.com/ivoyager/ivoyager_core/blob/master/VISUAL_MODEL.md) for how that double-precision truth renders through a float32 pipeline: parenting, origin shifting, farwarp, shadows, culling, orbit lines, point fields, and mouse picking.
* [PHOTOMETRIC_MODEL.md](https://github.com/ivoyager/ivoyager_core/blob/master/PHOTOMETRIC_MODEL.md) for physically calibrated light: the calibration chain, the compensating camera, surfaces, atmospheres, rings, stars, and renderer parity.

Classes declare what an automation client, such as the [Assistant plugin](https://github.com/ivoyager/ivoyager_assistant), may read and call; see *Automation* below.

[IVBody_REDESIGN_v0.3.md](https://github.com/ivoyager/ivoyager_core/blob/master/IVBody_REDESIGN_v0.3.md) is the living plan for the v0.3 IVBody rework: positioner / rotator / geometry composition, surface anchors, the proximity service, and a body that answers its own surface geometry. It goes away when the rework lands.

[GRAPHICS_PROFILING.md](https://github.com/ivoyager/ivoyager_core/blob/master/GRAPHICS_PROFILING.md) is a measurement rather than a model: what the graphics cost a weak machine per frame and what each option and automatic saving buys back, what the fitted defaults deliver, and what shaders cost to compile at first draw -- why that dominates a first run on the Compatibility renderer and so in a web export, what IVShaderWarmup does about it, and what an edit to a given `.gdshaderinc` costs.

### Automation

Classes declare what an automation client may read and call — `AUTOMATION_*` constants, `is_automation_available()` and `get_automation_objects()` — so the [Assistant plugin](https://github.com/ivoyager/ivoyager_assistant) can drive the simulation for AI-assisted tests and a user's AI assistant without knowing Core; [IVTimekeeper](https://github.com/ivoyager/ivoyager_core/blob/master/program/timekeeper.gd) is a template for a project's own classes. The convention, and the rule that a class declares the entry point its GUI widget calls, are defined in the Assistant's [SPECIFICATION.md](https://github.com/ivoyager/ivoyager_assistant/blob/master/SPECIFICATION.md) (sections 10 and 11).

Each GUI control and the member Core declares for it:

| Control group | GUI widget script | Declared Core member |
|---|---|---|
| Apply named view | [`ui_widgets/view_button.gd`](https://github.com/ivoyager/ivoyager_core/blob/master/ui_widgets/view_button.gd) (`IVViewButton`) | `IVViewManager.set_table_view` (default views); `IVViewManager.set_view` (user/cached) |
| Select / navigate body | [`ui_widgets/nav_button.gd`](https://github.com/ivoyager/ivoyager_core/blob/master/ui_widgets/nav_button.gd), [`selection_buttons.gd`](https://github.com/ivoyager/ivoyager_core/blob/master/ui_widgets/selection_buttons.gd) | `IVSelectionManager.select_by_name` / navigation methods |
| Simulation speed | [`ui_widgets/speed_buttons.gd`](https://github.com/ivoyager/ivoyager_core/blob/master/ui_widgets/speed_buttons.gd) | `IVSpeedManager.change_speed`, `increment_speed`, `decrement_speed` |
| Pause | [`ui_widgets/pause_button.gd`](https://github.com/ivoyager/ivoyager_core/blob/master/ui_widgets/pause_button.gd) | `IVStateManager.set_user_paused` |
| Time | [`ui_widgets/time_setter.gd`](https://github.com/ivoyager/ivoyager_core/blob/master/ui_widgets/time_setter.gd) | `IVTimekeeper.set_time_from_date_clock_elements` / related |
| Camera zoom | [`ui_widgets/focal_length_control.gd`](https://github.com/ivoyager/ivoyager_core/blob/master/ui_widgets/focal_length_control.gd) | `IVCamera.set_focal_length` (and `set_field_of_view`) |
| Camera tracking | [`ui_widgets/track_ckbxs.gd`](https://github.com/ivoyager/ivoyager_core/blob/master/ui_widgets/track_ckbxs.gd) | `IVCamera` move with a tracking flag, through the widget's value interface |
| Camera keys (held) | [`program/camera_handler.gd`](https://github.com/ivoyager/ivoyager_core/blob/master/program/camera_handler.gd) (`IVCameraHandler`, the keys' handler) | `IVCameraHandler.nudge_camera`, a key's move by an angle or a share of the distance, through the same camera input |
| Camera (low-level) | — (no GUI widget hand-supplies a `view_position`) | `IVCameraHandler.move_to` / `move_to_by_name` — **below the view layer, a marked exception** |
| Hide all HUDs | [`ui_widgets/hide_huds_button.gd`](https://github.com/ivoyager/ivoyager_core/blob/master/ui_widgets/hide_huds_button.gd) (`IVHideHUDsButton`) | `IVBodyHUDsState.set_huds_hidden` |
| HUD visibility by class | [`ui_widgets/huds_checkbox.gd`](https://github.com/ivoyager/ivoyager_core/blob/master/ui_widgets/huds_checkbox.gd) (`IVHUDsCheckBox`) | `IVBodyHUDsState` `set_name_visibility` / `set_symbol_visibility` / `set_orbit_visibility`; `IVSBGHUDsState` `set_visible_symbols_groups` / `set_visible_orbits_groups` |
| HUD visibility, bulk or raw | — (the checkboxes set one class or group) | `IVBodyHUDsState` `set_all_orbits_visibility` / `set_orbit_visible_flags`; `IVSBGHUDsState.change_symbols_visibility` — **beside the widget layer, a marked exception** |
| Show / hide GUI | [`ui_widgets/hide_gui_button.gd`](https://github.com/ivoyager/ivoyager_core/blob/master/ui_widgets/hide_gui_button.gd), [`show_gui_button.gd`](https://github.com/ivoyager/ivoyager_core/blob/master/ui_widgets/show_gui_button.gd) | `IVShowHideUI.show_hide_gui` |
| User settings | [`ui/options_popup.gd`](https://github.com/ivoyager/ivoyager_core/blob/master/ui/options_popup.gd) (`IVOptionsPopup`) | `IVSettingsManager.change_setting`; `cache_now` on Confirm |

A member below the widget level is a marked exception, and its doc comment says so. There are two:

- `IVCameraHandler.move_to` / `move_to_by_name` bypass the view layer and take a perspective-distance `view_position`. Camera framing should normally go through `IVViewManager.set_table_view`, exactly what the GUI view buttons do.
- The bulk HUD setters (`IVBodyHUDsState.set_all_orbits_visibility`, `set_orbit_visible_flags`; `IVSBGHUDsState.change_symbols_visibility`) set visibility by raw flags or through a lower setter, which no GUI widget does. The per-class setters are the widget-level path.

A class that adds a write-side member adds a row here and declares it at the widget level.

[`tools/`](https://github.com/ivoyager/ivoyager_core/tree/master/tools) holds Core's tests, which drive a running project through the Assistant: `core_test.py` (state, controls, widgets, mouse hover, save/load) and `orbit_accuracy_test.py` (body positions against JPL Horizons). They need the Assistant plugin beside Core, at `addons/ivoyager_assistant`; each module docstring is its specification.

### Requirements

* ivoyager_tables (plugin) - See [repository](https://github.com/ivoyager/ivoyager_tables) for installation instructions.
* ivoyager_units (plugin) - See [repository](https://github.com/ivoyager/ivoyager_units) for installation instructions.
* ivoyager_assets (non-Git-tracked assets) - The Core plugin will download this for you! Just press "Download" at the editor prompt. Alternatively, go [here](https://github.com/ivoyager/asset_downloads). Core runs without them, with no surface maps, models, rings, star field or asteroids, and with Godot's own font.

See [changelog](https://github.com/ivoyager/ivoyager_core/blob/master/CHANGELOG.md) for current version requirements.

### Installation

See our [Developers Page](https://www.ivoyager.dev/developers/).

If you are building a new game or app, we recomend using [Project Template](https://github.com/ivoyager/project_template) as your starting point. See also [Planetarium](https://github.com/ivoyager/planetarium) for a working project using this plugin. 

Instructions below are for adding plugins to an existing project.

The plugin directories `ivoyager_tables`, `ivoyager_units` and `ivoyager_core` should be added _directly to your addons directory_. You can do this one of two ways:

1. Download and extract the plugins, then add (in their entirety) to your addons directory, creating an 'addons' directory in your project if needed.
2. (Recommended) Add as a git submodules. From your project directory, use git commands:  
	`git submodule add https://github.com/ivoyager/ivoyager_tables addons/ivoyager_tables`  
	`git submodule add https://github.com/ivoyager/ivoyager_units addons/ivoyager_units`  
	`git submodule add https://github.com/ivoyager/ivoyager_core addons/ivoyager_core`  
	This method will allow you to version-control the plugins from within your project rather than moving directories manually. You'll be able to pull updates, checkout any commit, or submit pull requests back to us. This does require some learning to use git submodules. (We use [GitKraken](https://www.gitkraken.com/) to make this easier!)

Then enable "I, Voyager - Tables", "I, Voyager - Units" and "I, Voyager - Core" (Core after the other two) from editor menu Project/Project Settings/Plugins. The Core editor plugin will then prompt you to download non-Git-tracked assets.
