# view_manager.gd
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
class_name IVViewManager
extends Node

## Builds [IVView] instances from table data (default views), and provides API
## for user-created views that are persisted via gamesave or cache.
##
## [method get_view_description] says in words what the user sees now, and
## [method get_view_framing] returns it as data; [method set_view_framing]
## composes a view from data in those terms.

const PERSIST_MODE := IVGlobal.PERSIST_PROPERTIES_ONLY
const PERSIST_PROPERTIES: Array[StringName] = [
	&"gamesave_views",
]

const AUTOMATION_USER_METHODS: Array[StringName] = [
	&"set_table_view",
	&"has_table_view",
	&"set_view",
	&"has_view",
	&"get_names_in_collection",
	&"get_view_description",
	&"get_view_framing",
	&"set_view_framing",
]
const AUTOMATION_USER_PROPERTIES: Array[StringName] = [
	&"table_views",
	&"cached_views",
	&"gamesave_views",
]


## If not &"", set this view on simulator start.
var set_view_on_start := &"VIEW_HOME"
## Cache file path.
var file_path := IVCoreSettings.cache_dir.path_join("views.ivbinary")


## Built once at init from [code]views.tsv[/code]; read only!
var table_views: Dictionary[StringName, IVView]
## Views persisted via gamesave; keys are
## [code]"<view_name>.<collection_name>"[/code]. Read only!
var gamesave_views: Dictionary[StringName, IVView] = {}
## Views persisted via the cache file at [member file_path]; keys are
## [code]"<view_name>.<collection_name>"[/code]. Read only!
var cached_views: Dictionary[StringName, IVView] = {}

var _missing_or_bad_cache_file := true
var _file_mutex := Mutex.new() # serializes [method _write_cache_file] across worker threads



func _init() -> void:
	IVStateManager.about_to_free_procedural_nodes.connect(_clear_procedural)
	IVStateManager.core_init_program_objects_instantiated.connect(_on_program_objects_instantiated)
	IVStateManager.about_to_start_simulator.connect(_on_about_to_start_simulator)


## Applies the named built-in [IVView] (from [member table_views]) to the
## simulator. This is the standard "apply a named view" entry point — the same
## call the GUI's default view buttons make (see [IVViewButton]). Prefer it over
## driving [IVCameraHandler] directly when the goal is to frame the camera on a
## body. No-op if [param view_name] is unknown; check [method has_table_view]
## first when the name is not statically known.
func set_table_view(view_name: StringName, is_camera_instant_move := false) -> void:
	if !table_views.has(view_name):
		return
	var view: IVView = table_views[view_name]
	view.set_state(is_camera_instant_move)


## Returns true if [param view_name] is a known built-in view.
func has_table_view(view_name: StringName) -> bool:
	return table_views.has(view_name)


## Returns the [IVView] for [param view_name] from [member table_views], or
## [code]null[/code] if not found.
func get_table_view_object(view_name: StringName) -> IVView:
	return table_views.get(view_name)


## Returns the [member IVView.flags] of [param view_name] from
## [member table_views], or 0 if not found.
func get_table_view_flags(view_name: StringName) -> int:
	if table_views.has(view_name):
		return table_views[view_name].flags
	return 0


## Captures the simulator's current state into a new (or existing) [IVView]
## and persists it. Stored in [member cached_views] when [param is_cached] is
## true (then written to disk), otherwise in [member gamesave_views].
func save_view(view_name: String, collection_name: String, is_cached: bool, flags: int,
		allow_threaded_cache_write := true) -> void:
	print("Save view '%s'; collection '%s', cached = %s" % [view_name, collection_name, is_cached])
	
	var key := view_name + "." + collection_name
	var view := get_view_object(view_name, collection_name, is_cached)
	if view:
		view.reset()
	else:
		view = IVView.create()
	view.save_state(flags)
	if is_cached:
		cached_views[key] = view
		_write_cache(allow_threaded_cache_write)
	else:
		gamesave_views[key] = view


## Applies a previously saved view to the simulator. No-op if the view does
## not exist.
func set_view(view_name: String, collection_name: String, is_cached: bool,
		is_camera_instant_move := false) -> void:
	var key := view_name + "." + collection_name
	var view: IVView
	if is_cached:
		view = cached_views.get(key)
	else:
		view = gamesave_views.get(key)
	if !view:
		return
	view.set_state(is_camera_instant_move)


## Persists [param view] (without re-capturing simulator state). Useful when
## the [IVView] was constructed externally.
func save_view_object(view: IVView, view_name: String, collection_name: String, is_cached: bool,
		allow_threaded_cache_write := true) -> void:
	var key := view_name + "." + collection_name
	if is_cached:
		cached_views[key] = view
		_write_cache(allow_threaded_cache_write)
	else:
		gamesave_views[key] = view


## Returns the [IVView] for the given key, or [code]null[/code] if not found.
func get_view_object(view_name: String, collection_name: String, is_cached: bool) -> IVView:
	var key := view_name + "." + collection_name
	if is_cached:
		return cached_views.get(key)
	return gamesave_views.get(key)


## Returns the [member IVView.flags] of the named view, or 0 if not found.
func get_view_flags(view_name: String, collection_name: String, is_cached: bool) -> int:
	var key := view_name + "." + collection_name
	var view: IVView = cached_views.get(key) if is_cached else gamesave_views.get(key)
	if view:
		return view.flags
	return 0


func get_view_edited_default(view_name: String, collection_name: String, is_cached: bool
		) -> StringName:
	var key := view_name + "." + collection_name
	var view: IVView = cached_views.get(key) if is_cached else gamesave_views.get(key)
	if view:
		return view.edited_default
	return &""


func set_view_edited_default(view_name: String, collection_name: String, is_cached: bool,
		edited_default: StringName) -> void:
	var key := view_name + "." + collection_name
	var view: IVView = cached_views.get(key) if is_cached else gamesave_views.get(key)
	if view:
		view.edited_default = edited_default


## Returns true if the named view exists in the chosen store.
func has_view(view_name: String, collection_name: String, is_cached: bool) -> bool:
	var key := view_name + "." + collection_name
	if is_cached:
		return cached_views.has(key)
	return gamesave_views.has(key)


## Removes the named view from the chosen store. No-op if the view doesn't
## exist.
func remove_view(view_name: String, collection_name: String, is_cached: bool) -> void:
	# OK if doesn't exist
	var key := view_name + "." + collection_name
	if is_cached:
		if cached_views.has(key):
			cached_views.erase(key)
			_write_cache()
	else:
		gamesave_views.erase(key)


## Returns the [code]view_name[/code]s of every view in [param collection_name]
## within the chosen store.
func get_names_in_collection(collection_name: String, is_cached: bool) -> Array[String]:
	var group: Array[String] = []
	var suffix := "." + collection_name
	var dict := cached_views if is_cached else gamesave_views
	for key: String in dict:
		if key.ends_with(suffix):
			group.append(key.trim_suffix(suffix))
	return group


## Returns what the user sees as text in the user's language, a line each: the
## selection; the camera's distance, the ground it is over, what it looks at and
## its tracking; where the camera target's horizon crosses the view; the bodies
## in view, largest first, each with where it lies in the view, its share of
## the view and how it is lit; where the Sun is and what hides it; and the date,
## time and speed. The view is where the camera comes to rest, at the end of a
## move or nudge it has begun. For an assistant and a screen reader alike;
## [method get_view_framing] returns the same as data.
func get_view_description() -> String:
	const MAX_NAMED := 8
	var lines := PackedStringArray()
	var top_ui: Node = IVGlobal.program.get(&"TopUI")
	if top_ui and &"selection_manager" in top_ui:
		var selection_manager: IVSelectionManager = top_ui.get(&"selection_manager")
		if selection_manager and selection_manager.has_selection():
			lines.append("%s: %s" % [tr(&"LABEL_SELECTION"), selection_manager.get_gui_name()])
	var camera := get_viewport().get_camera_3d()
	if camera:
		var framing := _measure_resting_view(camera, MAX_NAMED + 1) # the Sun has its own line
		lines.append(_describe_camera(framing, camera))
		var horizon: Dictionary = framing.get("horizon", {})
		if horizon:
			lines.append(_describe_horizon(horizon))
		lines.append(_describe_bodies(framing, MAX_NAMED))
		var sun_text := _describe_sun(framing)
		if sun_text:
			lines.append(sun_text)
	lines.append(_describe_time())
	return "\n".join(lines)


## Returns what the camera shows as data: where each body lies in the view, how
## it is lit, where the camera target's horizon crosses the view, and where the
## camera is and looks. The view is where the camera comes to rest, at the end
## of a move or nudge it has begun. A screen position [code]x[/code],
## [code]y[/code] runs from -1 at the view's left and bottom edges to 1 at its
## right and top; a zone names the third of the view's width and height a
## position lies in ([code]"upper_right"[/code], [code]"center"[/code],
## [code]"bottom"[/code], ...); a direction on screen is a zone other than
## [code]"center"[/code]. Angles are in degrees. A key is left out where it
## doesn't apply.[br][br]
##
## [code]camera[/code]: [code]target[/code], [code]tracking[/code],
## [code]up_locked[/code]; [code]distance_km[/code] from the target's center,
## [code]altitude_km[/code] above its surface and [code]radii[/code], the
## distance in its radii; [code]latitude_deg[/code] and
## [code]longitude_deg[/code] of the ground below; [code]off_target_deg[/code],
## how far from the target's center the camera looks; [code]pitch_deg[/code],
## the look above (+) or below (-) level, and [code]heading_deg[/code], its
## compass bearing; [code]north_deg[/code], the target's north on screen,
## counterclockwise from up; [code]sun_elevation_deg[/code] at the ground below;
## [code]field_of_view_deg[/code], [code]focal_length_mm[/code] and
## [code]aspect[/code]. With physical light, and the camera still: its exposure,
## as [code]exposure_ev[/code], [code]exposure_auto[/code] and
## [code]exposure_adjustment_ev[/code] ([IVExposureManager]).[br][br]
##
## [code]horizon[/code], where the target's limb crosses the view in one arc:
## [code]y[/code] where it crosses the middle column, [code]zone[/code],
## [code]tilt_deg[/code] (the camera's roll from level, positive where the
## horizon rises to the right), [code]ends[/code] (where it meets the view's
## edges), [code]body_side[/code] (the direction from the sky to the body) and
## [code]dip_deg[/code], its angle below level.[br][br]
##
## [code]bodies[/code], largest first, up to [param max_bodies] of them, with
## [code]more[/code] counting the rest: [code]name[/code]; [code]x[/code],
## [code]y[/code] of its center and [code]in_frame[/code]; [code]zone[/code] of
## the part in view; [code]view_fraction[/code], the share of the view it
## covers; [code]angular_diameter_deg[/code]; [code]distance_km[/code];
## [code]lit_fraction[/code], the share of its disc in view that is sunlit, and
## [code]lit_from[/code], the direction of its sunlit side;
## [code]overexposure_ev[/code], how many stops the exposure sits above the one
## that shows its sunlit surface properly (below, if negative);
## [code]elevation_deg[/code] above the horizon; [code]partly_behind[/code], a
## nearer body.[br][br]
##
## [code]sun[/code]: [code]name[/code]; [code]x[/code], [code]y[/code],
## [code]in_frame[/code] and [code]zone[/code]; [code]behind_camera[/code];
## [code]toward[/code], its direction on screen; [code]visible_fraction[/code]
## of its disc from the camera, below 1 in a shadow; [code]hidden_by[/code] or
## [code]partly_behind[/code], a nearer body; [code]rings_of[/code], the body
## whose rings dim it.
func get_view_framing(max_bodies := 12) -> Dictionary:
	var camera := get_viewport().get_camera_3d()
	if !camera:
		return {}
	return _measure_resting_view(camera, max_bodies)


## Composes the view that [param framing] asks for and applies it, as
## [method set_table_view] applies a view: the inverse of
## [method get_view_framing], in its terms. [param framing] needs only the keys
## it asks for; a framing that method returned is taken whole.[br][br]
##
## A place in the view is [code]x[/code] and [code]y[/code], each from -1 at the
## left and bottom edges to 1 at the right and top, or a [code]zone[/code],
## halfway from the center to the edges: [code]"upper_left"[/code],
## [code]"top"[/code], [code]"upper_right"[/code], [code]"left"[/code],
## [code]"center"[/code], [code]"right"[/code], [code]"lower_left"[/code],
## [code]"bottom"[/code] or [code]"lower_right"[/code]. Angles are in
## degrees.[br][br]
##
## [code]camera[/code]: [code]target[/code], the body to show (the camera's
## target if left out); its distance, as [code]radii[/code] or
## [code]distance_km[/code] from the target's center or [code]altitude_km[/code]
## above its surface (if left out, the target keeps the size on screen a
## selection gives it, but no smaller than a larger body placed first, which
## shows behind it; with a smaller body placed first, the camera stands back
## until the two are side by side); where over it, as [code]latitude_deg[/code]
## and [code]longitude_deg[/code] of the ground below; its look, as
## [code]pitch_deg[/code] above (+) or below (-) level and
## [code]heading_deg[/code], a compass bearing, or as [code]north_deg[/code], the
## target's north on screen, counterclockwise from up; [code]tracking[/code]
## ([code]"ground"[/code], [code]"orbit"[/code] or [code]"ecliptic"[/code]) and
## [code]up_locked[/code], each kept if left out (only a view that asks for roll
## unlocks up); the lens, as [code]focal_length_mm[/code] or
## [code]field_of_view_deg[/code], kept if left out.[br][br]
##
## [code]horizon[/code]: where the target's horizon crosses the middle of the
## view, as [code]y[/code] or a [code]zone[/code] ([code]"bottom"[/code] if
## neither), and [code]tilt_deg[/code], positive where it rises to the right
## (level if left out). The camera is as low as it comes unless its distance is
## asked.[br][br]
##
## [code]bodies[/code]: each with its [code]name[/code] and the place of its
## center; with a horizon, its [code]elevation_deg[/code] above it may stand for
## [code]y[/code]. The target's own entry may ask its place, without a horizon;
## its size, as [code]view_fraction[/code], the share of the view it covers, or
## [code]angular_diameter_deg[/code]; and its light, as
## [code]lit_fraction[/code], the share of its disc that is sunlit, and
## [code]lit_from[/code], the direction of its sunlit side, a zone other than
## [code]"center"[/code]. A body named without a place goes where it shows:
## above the horizon, or as far from the target as across the view, wherever the
## camera's up puts it; side by side, with the target given no place either,
## the two sit either side of the center. A place given rolls the camera to put
## a body there.[br][br]
##
## Where over the target the camera goes is set by what is asked first: the
## ground below, then the bodies in their order, then the light. It meets two
## of these, and the rest as they fall; what is left free is chosen to show the
## target lit, keep the bodies asked for in sight and move the camera
## least.[br][br]
##
## Returns [code]{"framing": Dictionary, "unmet": Array}[/code]: what
## [method get_view_framing] measures where the camera comes to rest, listing up
## to [param max_bodies] bodies, and an entry for each key it measures off from
## what was asked, with [code]wanted[/code], [code]got[/code] and, where known,
## [code]why[/code]. An empty [code]unmet[/code] means the view shows all that
## was asked.
func set_view_framing(framing: Dictionary, is_camera_instant_move := false, max_bodies := 12
		) -> Dictionary:
	const MEASURED_BODIES := 24 # enough to find any body asked for
	var camera := get_viewport().get_camera_3d()
	if camera is not IVCamera:
		return {"_error": {"code": 5, "message": "Composing a view needs an IVCamera"}}
	var ivcamera: IVCamera = camera
	var composer := IVFramingComposer.new(ivcamera, framing)
	var pose := composer.solve()
	if pose.has("_error"):
		return pose
	var target: IVBody = pose["target"]
	var field_of_view: float = pose["field_of_view"]
	if field_of_view != ivcamera.fov:
		ivcamera.set_field_of_view(field_of_view)
	var view := IVView.create()
	view.flags = IVView.ViewFlags.VIEWFLAGS_ALL_CAMERA
	view.target_name = target.name
	view.camera_flags = pose["camera_flags"]
	view.view_position = pose["view_position"]
	view.view_rotations = pose["view_rotations"]
	view.set_state(is_camera_instant_move)
	var measured := _measure_resting_view(ivcamera, maxi(max_bodies, MEASURED_BODIES))
	var unmet := composer.get_unmet(measured)
	var bodies: Array[Dictionary] = measured["bodies"]
	if bodies.size() > max_bodies:
		var n_more: int = measured.get("more", 0)
		measured["more"] = n_more + bodies.size() - max_bodies
		bodies.resize(max_bodies)
	return {"framing": measured, "unmet": unmet}


## Whether an automation client may use [param member] now: a view applies only
## to a started simulator.
func is_automation_available(member: StringName) -> bool:
	match member:
		&"set_table_view", &"set_view", &"set_view_framing":
			return IVStateManager.started
		&"get_view_description", &"get_view_framing":
			return IVStateManager.started
	return true



# An assistant asks what the user sees in the frame it began a move, before the
# camera has moved at all.
func _measure_resting_view(camera: Camera3D, max_bodies: int) -> Dictionary:
	if camera is IVCamera:
		var ivcamera: IVCamera = camera
		if ivcamera.target is IVBody:
			var target: IVBody = ivcamera.target
			return IVFraming.measure_at(camera, target, ivcamera.get_resting_pose(), max_bodies)
	return IVFraming.measure(camera, max_bodies)


func _describe_camera(framing: Dictionary, camera: Camera3D) -> String:
	const NEAR_RADII := 2.0 # closer than this, the altitude says more than the distance
	const ON_TARGET_DEG := 1.0
	const TRACKING_KEYS: Dictionary[String, StringName] = {
		"ground": &"BUTTON_GROUND",
		"orbit": &"BUTTON_ORBIT",
		"ecliptic": &"BUTTON_ECLIPTIC",
	}
	var camera_data: Dictionary = framing["camera"]
	var text := tr(&"LABEL_CAMERA") + ": "
	var target_name: String = camera_data.get("target", "")
	if camera_data.has("distance_km"):
		var distance_km: float = camera_data["distance_km"]
		var distance := distance_km * IVUnits.KM
		text += tr(&"TXT_DISTANCE_FROM_CONSTRUCTOR") % [
				IVQFormat.dynamic_unit(distance, &"length_m_km_au", 3), tr(target_name)]
		var radii: float = camera_data.get("radii", INF)
		if radii < NEAR_RADII:
			var altitude_km: float = camera_data["altitude_km"]
			text += " (%s)" % (tr(&"TXT_ABOVE_SURFACE_CONSTRUCTOR")
					% IVQFormat.dynamic_unit(altitude_km * IVUnits.KM, &"length_m_km_au", 3))
		if camera_data.has("latitude_deg") and camera is IVCamera:
			var ivcamera: IVCamera = camera
			var target: IVBody = IVBody.bodies.get(StringName(target_name))
			if target and distance < ivcamera.gui_ecliptic_coordinates_dist: # as the GUI shows it
				var latitude_deg: float = camera_data["latitude_deg"]
				var longitude_deg: float = camera_data["longitude_deg"]
				var latitude_longitude := IVQFormat.latitude_longitude(
						Vector2(deg_to_rad(latitude_deg), deg_to_rad(longitude_deg)), 0,
						target.get_camera_lat_lon_type())
				text += ", " + tr(&"TXT_OVER_CONSTRUCTOR") % latitude_longitude
		var off_target_deg: float = camera_data["off_target_deg"]
		if off_target_deg < ON_TARGET_DEG:
			text += "; " + tr(&"TXT_LOOKING_AT_CONSTRUCTOR") % tr(target_name)
		else:
			text += "; " + tr(&"TXT_LOOKING_AWAY_FROM_CONSTRUCTOR") % [roundi(off_target_deg),
					tr(target_name)]
	var tracking: String = camera_data.get("tracking", "")
	if TRACKING_KEYS.has(tracking):
		text += "; %s: %s" % [tr(&"LABEL_CAMERA_TRACKING"), tr(TRACKING_KEYS[tracking])]
	return text


func _describe_horizon(horizon: Dictionary) -> String:
	const LEVEL_DEG := 2.0
	var place: String
	var center_y: float = horizon.get("y", NAN)
	if is_nan(center_y):
		var zone: String = horizon["zone"]
		place = tr(&"TXT_THROUGH_CONSTRUCTOR") % _get_zone_text(zone)
	elif center_y < -1.0 / 3.0:
		place = tr(&"TXT_HORIZON_LOWER_THIRD")
	elif center_y > 1.0 / 3.0:
		place = tr(&"TXT_HORIZON_UPPER_THIRD")
	else:
		place = tr(&"TXT_HORIZON_MIDDLE")
	var tilt_deg: float = horizon["tilt_deg"]
	var slope := tr(&"TXT_LEVEL")
	if tilt_deg >= LEVEL_DEG:
		slope = tr(&"TXT_RISING_TO_THE_RIGHT_CONSTRUCTOR") % roundi(tilt_deg)
	elif tilt_deg <= -LEVEL_DEG:
		slope = tr(&"TXT_RISING_TO_THE_LEFT_CONSTRUCTOR") % roundi(-tilt_deg)
	var body_name: String = horizon["body"]
	return "%s (%s): %s, %s" % [tr(&"LABEL_HORIZON"), tr(body_name), place, slope]


func _describe_bodies(framing: Dictionary, max_named: int) -> String:
	var camera_data: Dictionary = framing["camera"]
	var field_of_view_deg: float = camera_data["field_of_view_deg"]
	var sun: Dictionary = framing.get("sun", {})
	var sun_name: String = sun.get("name", "")
	var bodies: Array[Dictionary] = framing["bodies"]
	var texts := PackedStringArray()
	var n_more: int = framing.get("more", 0)
	for body_data in bodies:
		if body_data["name"] == sun_name:
			continue
		if texts.size() == max_named:
			n_more += 1
			continue
		texts.append(_describe_body(body_data, field_of_view_deg))
	if n_more:
		texts.append(tr(&"TXT_AND_MORE_CONSTRUCTOR") % n_more)
	return "%s: %s" % [tr(&"LABEL_IN_VIEW"), ", ".join(texts)]


func _describe_body(body_data: Dictionary, field_of_view_deg: float) -> String:
	const MIN_PERCENT_FRACTION := 0.01
	const MIN_DISC := 0.005 # of the view's height; a smaller disc shows no phase
	const WHOLLY_LIT := 0.99
	const OVEREXPOSED_EV := 2.0 # its sunlit surface well past white
	var parts := PackedStringArray()
	var zone: String = body_data.get("zone", "")
	if zone:
		parts.append(_get_zone_text(zone))
	var view_fraction: float = body_data["view_fraction"]
	if view_fraction >= MIN_PERCENT_FRACTION:
		parts.append(tr(&"TXT_PERCENT_OF_VIEW_CONSTRUCTOR") % roundi(view_fraction * 100.0))
	var angular_diameter_deg: float = body_data["angular_diameter_deg"]
	if body_data.has("lit_fraction") and angular_diameter_deg >= MIN_DISC * field_of_view_deg:
		var lit_fraction: float = body_data["lit_fraction"]
		if lit_fraction >= WHOLLY_LIT:
			parts.append(tr(&"TXT_FULLY_LIT"))
		elif lit_fraction <= 1.0 - WHOLLY_LIT:
			parts.append(tr(&"TXT_UNLIT"))
		elif body_data.has("lit_from"):
			var lit_from: String = body_data["lit_from"]
			parts.append(tr(&"TXT_PERCENT_LIT_FROM_CONSTRUCTOR") % [roundi(lit_fraction * 100.0),
					_get_zone_text(lit_from)])
		var overexposure_ev: float = body_data.get("overexposure_ev", 0.0)
		if overexposure_ev >= OVEREXPOSED_EV:
			parts.append(tr(&"TXT_OVEREXPOSED"))
	var elevation_deg: float = body_data.get("elevation_deg", -INF)
	if elevation_deg > 0.0:
		parts.append(tr(&"TXT_DEGREES_ABOVE_HORIZON_CONSTRUCTOR") % roundi(elevation_deg))
	var partly_behind: String = body_data.get("partly_behind", "")
	if partly_behind:
		parts.append(tr(&"TXT_PARTLY_BEHIND_CONSTRUCTOR") % tr(partly_behind))
	var body_name: String = body_data["name"]
	if !parts:
		return tr(body_name)
	return "%s (%s)" % [tr(body_name), ", ".join(parts)]


func _describe_sun(framing: Dictionary) -> String:
	const UNSHADOWED := 0.995
	var sun: Dictionary = framing.get("sun", {})
	if !sun:
		return ""
	var parts := PackedStringArray()
	var is_in_frame: bool = sun["in_frame"]
	var is_behind_camera: bool = sun["behind_camera"]
	if is_in_frame:
		var zone: String = sun["zone"]
		parts.append(tr(&"TXT_IN_VIEW_CONSTRUCTOR") % _get_zone_text(zone))
	elif is_behind_camera:
		parts.append(tr(&"TXT_OUT_OF_VIEW_BEHIND_CAMERA"))
	elif sun.has("toward"):
		var toward: String = sun["toward"]
		parts.append(tr(&"TXT_OUT_OF_VIEW_TOWARD_CONSTRUCTOR") % _get_zone_text(toward))
	var visible_fraction: float = sun["visible_fraction"]
	var hidden_by: String = sun.get("hidden_by", "")
	if hidden_by:
		parts.append(tr(&"TXT_HIDDEN_BY_CONSTRUCTOR") % tr(hidden_by))
	elif visible_fraction < UNSHADOWED:
		var rings_of: String = sun.get("rings_of", "")
		var partly_behind: String = sun.get("partly_behind", "")
		if rings_of:
			parts.append(tr(&"TXT_BEHIND_RINGS_CONSTRUCTOR") % tr(rings_of))
		elif partly_behind:
			parts.append(tr(&"TXT_PARTLY_BEHIND_CONSTRUCTOR") % tr(partly_behind))
		else:
			parts.append(tr(&"TXT_IN_SHADOW"))
		parts.append(tr(&"TXT_PERCENT_VISIBLE_CONSTRUCTOR") % roundi(visible_fraction * 100.0))
	var sun_name: String = sun["name"]
	return "%s: %s" % [tr(sun_name), ", ".join(parts)]


# Text for one of IVFraming's zones or directions.
func _get_zone_text(zone: String) -> String:
	return tr("TXT_ZONE_" + zone.to_upper())


func _describe_time() -> String:
	var timekeeper: IVTimekeeper = IVGlobal.program[&"Timekeeper"]
	var speed_manager: IVSpeedManager = IVGlobal.program[&"SpeedManager"]
	var date := IVGlobal.date
	var clock := IVGlobal.clock
	var text := "%s: %d-%02d-%02d %02d:%02d %s; %s%s" % [tr(&"LABEL_TIME"), date[0], date[1],
			date[2], clock[0], clock[1], "TT" if timekeeper.terrestrial_time_clock else "UT",
			"-" if speed_manager.reversed_time else "", tr(speed_manager.get_speed_name())]
	if IVStateManager.paused_by_user:
		text += "; " + tr(&"TXT_PAUSED").to_lower()
	return text


func _clear_procedural() -> void:
	gamesave_views.clear()


func _on_program_objects_instantiated() -> void:
	# table read
	var table_view_builder: IVTableViewBuilder = IVGlobal.program[&"TableViewBuilder"]
	table_views = table_view_builder.build_all()
	# caching
	DirAccess.make_dir_recursive_absolute(IVCoreSettings.cache_dir)
	_read_cache()
	if _missing_or_bad_cache_file:
		_write_cache()


func _on_about_to_start_simulator(is_new_game: bool) -> void:
	if is_new_game and set_view_on_start:
		set_table_view(set_view_on_start, true)


# This replicates some IVCacheHandler code, but it's really hard to generalize
# that class to handle objects.

func _read_cache() -> void:
	# Populate cached_views once at project init on main thread.
	var file := FileAccess.open(file_path, FileAccess.READ)
	if !file:
		prints("Creating new cache file", file_path)
		return
	
	# May have old cache file, so treat with care...
	var file_var: Variant = file.get_var() # untyped for safety
	if typeof(file_var) != TYPE_DICTIONARY:
		prints("Overwriting obsolete cache file", file_path)
		return
	var file_dict: Dictionary = file_var
	if file_dict.get_typed_key_builtin() != TYPE_STRING_NAME:
		prints("Overwriting obsolete cache file", file_path)
		return
	var bad_cache_data := false
	for key: StringName in file_dict:
		var data: Variant = file_dict[key] # untyped; set_data_from_cache() validates
		var view := IVView.create()
		if !view.set_data_from_cache(data): # may be prior version or corrupt
			bad_cache_data = true
			continue
		cached_views[key] = view
	if !bad_cache_data:
		_missing_or_bad_cache_file = false


func _write_cache(allow_threaded_cache_write := true) -> void:
	# Unless this is app exit, no one is waiting for this and we can do the
	# file write on thread. At app exit, we want the main thread to wait.
	# [member _file_mutex] in [method _write_cache_file] serializes
	# writer-vs-writer if multiple worker tasks queue up.
	var dict: Dictionary[StringName, Array] = {}
	for key in cached_views:
		var view: IVView = cached_views[key]
		var data := view.get_data_for_cache()
		dict[key] = data
	if allow_threaded_cache_write:
		WorkerThreadPool.add_task(_write_cache_file.bind(dict))
	else:
		_write_cache_file(dict)


func _write_cache_file(dict: Dictionary[StringName, Array]) -> void:
	_file_mutex.lock()
	var file := FileAccess.open(file_path, FileAccess.WRITE)
	var err := FileAccess.get_open_error()
	if err != OK:
		push_error("Could not open file for write: ", file_path)
		_file_mutex.unlock()
		return
	file.store_var(dict)
	_file_mutex.unlock()
