# framing_composer.gd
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
class_name IVFramingComposer
extends RefCounted

## Solves a framing for the camera pose that shows it: the inverse of
## [IVFraming].
##
## A request is a [Dictionary] in the terms of
## [method IVViewManager.get_view_framing], with as few of its keys as it needs:
## where bodies and the target's horizon fall in the view, how far the camera is
## from its target and where over it, which way it looks, how the target is lit,
## and the lens. A framing read back is taken whole, the keys that are only
## measured passed over. [method solve] returns the pose, as an [IVView] holds
## one, and [method get_unmet] what of the request the view measured there
## doesn't show. [method IVViewManager.set_view_framing] does both and applies
## the pose. See [i]Composing a view[/i] in VISUAL_MODEL.md.

const CameraFlags := IVCamera.CameraFlags

## The keys a request may hold, by section.
const CAMERA_KEYS: Array[String] = [
	"target", "tracking", "up_locked", "distance_km", "altitude_km", "radii", "latitude_deg",
	"longitude_deg", "pitch_deg", "heading_deg", "north_deg", "field_of_view_deg",
	"focal_length_mm",
]
const HORIZON_KEYS: Array[String] = ["y", "zone", "tilt_deg"]
const BODY_KEYS: Array[String] = [
	"name", "x", "y", "zone", "elevation_deg", "view_fraction", "angular_diameter_deg",
	"lit_fraction", "lit_from", "lit_from_deg",
]

const _KM := IVUnits.KM
# Keys of a measured framing that a view isn't composed from.
const _MEASURED_KEYS: Array[String] = ["more", "sun"]
const _MEASURED_CAMERA_KEYS: Array[String] = [
	"off_target_deg", "sun_elevation_deg", "aspect", "exposure_ev", "exposure_auto",
	"exposure_adjustment_ev",
]
const _MEASURED_HORIZON_KEYS: Array[String] = ["body", "ends", "body_side", "dip_deg"]
const _MEASURED_BODY_KEYS: Array[String] = [
	"in_frame", "distance_km", "partly_behind", "overexposure_ev",
]
const _TARGET_ONLY_KEYS: Array[String] = [
	"view_fraction", "angular_diameter_deg", "lit_fraction", "lit_from", "lit_from_deg",
]
const _TRACKING_FLAGS: Dictionary[String, int] = {
	"ground": CameraFlags.CAMERAFLAGS_TRACK_GROUND,
	"orbit": CameraFlags.CAMERAFLAGS_TRACK_ORBIT,
	"ecliptic": CameraFlags.CAMERAFLAGS_TRACK_ECLIPTIC,
}

const _ZONE_REACH := 0.5 # a zone's place, this share of the way from the center to the edges
const _DEFAULT_HORIZON_Y := -0.5
const _SCAN_STEPS := 720
const _ROOT_ITERATIONS := 50
const _RESIDUAL_TOLERANCE := 1e-4
const _CORRECTION_PASSES := 5
const _TRAVEL_WEIGHT := 0.5 # against sunlight's 1.0
const _HIDDEN_PENALTY := 10.0
const _MIN_ROLL := 1e-3 # radians; less is none, so up can stay locked (see Up lock)

# How near a measured value must be to the one asked for to meet it.
const _PLACE_TOLERANCE := 0.01 # of the frame's half-width or half-height
const _ANGLE_TOLERANCE := 0.5 # degrees
const _SHARE_TOLERANCE := 0.02
const _RELATIVE_TOLERANCE := 0.01 # of a distance or an angular size
const _LENS_TOLERANCE := 0.15 # degrees of field of view, or millimeters


var _camera: IVCamera
var _request: Dictionary
var _error := {}
var _reasons: Dictionary[String, String] = {} # why a key isn't met, where known

# what the request asks
var _target: IVBody
var _asked_tracking := 0 # a tracking flag; 0 keeps the camera's
var _up_lock := -1 # -1 kept unless the view needs roll; 0 unlocked; 1 locked
var _distance := NAN # from the target's center
var _distance_key := "" # the key that sets it
var _latitude := NAN
var _longitude := NAN
var _pitch := NAN
var _heading := NAN
var _north_angle := NAN # the target's north on screen, counterclockwise from up
var _field_of_view := NAN
var _is_level := false # posed at the ground below: pitch, roll and heading
var _horizon_y := NAN
var _tilt := 0.0 # where the horizon rises to the right, positive
var _target_point := Vector2.ZERO
var _is_target_placed := false
var _view_fraction := NAN
var _lit_fraction := NAN
var _lit_from_angle := NAN # the target's sunlit side on screen, counterclockwise from right
var _placements: Array[Placement] = []

# the geometry; global axes, positions from the target's center
var _radius := 0.0 # mean radius, as IVFraming measures with
var _has_surface := false
var _half_frame := Vector2.ONE
var _star_direction := Vector3.ZERO # unit; zero without a star
var _ground_basis := Basis.IDENTITY
var _reference_direction := Vector3.ZERO # unit, where the camera is now, carried to the target
var _reference_forward := Vector3.ZERO # unit, where it looks now
var _min_distance := 0.0
var _tracking_flag := 0 # the frame the camera tracks where the view puts it
var _is_tracking_set := false # the pose selects the tracking asked
var _is_side_by_side := false # the target and the first body placed as far from the camera
var _dip := 0.0
var _level_pitch := 0.0
var _cos_phase := NAN # of the light's angle from the camera at the target, as it is corrected
var _constraints: Array[Constraint] = []



func _init(camera: IVCamera, request: Dictionary) -> void:
	_camera = camera
	_request = request
	_read_request()



## Returns the pose that shows the request, as an [IVView] holds one:
## [code]{"target": IVBody, "camera_flags": int, "view_position": Vector3,
## "view_rotations": Vector3, "field_of_view": float}[/code], the field of view in
## degrees. [code]camera_flags[/code] holds a tracking or up flag only to change
## it, so the camera keeps its own otherwise. Bodies are where they are now. A
## request it can't read returns [code]{"_error": {"code": int, "message":
## String}}[/code]: code 2 for a key or value it doesn't take, 3 for a body that
## doesn't exist.
func solve() -> Dictionary:
	if _error:
		return {"_error": _error}
	_read_geometry()
	_set_distance()
	_build_constraints()
	var direction := _solve_direction()
	direction = _correct_shares(direction)
	return _get_pose(direction)


## Returns what of the request a view measured where the camera comes to rest,
## [param framing], doesn't show: an entry for each key whose measured value is
## off by more than a little, [code]{"key": String, "wanted": Variant,
## "got": Variant, "why": String}[/code], with "got" left out where the
## measurement has none and "why" where it is known. A key is a path such as
## [code]"bodies.PLANET_EARTH.elevation_deg"[/code].
func get_unmet(framing: Dictionary) -> Array[Dictionary]:
	var unmet: Array[Dictionary] = []
	var camera_request: Dictionary = _request.get("camera", {})
	var camera_measured: Dictionary = framing.get("camera", {})
	for key: String in camera_request:
		if CAMERA_KEYS.has(key):
			_check(unmet, "camera." + key, camera_request[key], camera_measured)
	if _request.has("horizon"):
		var horizon_request: Dictionary = _request["horizon"]
		var horizon_measured: Dictionary = framing.get("horizon", {})
		if !horizon_measured:
			var why: String = _reasons.get("horizon", "no horizon is in view")
			_add_unmet(unmet, "horizon", horizon_request, null, why)
		for key: String in horizon_request:
			if HORIZON_KEYS.has(key) and horizon_measured:
				_check(unmet, "horizon." + key, horizon_request[key], horizon_measured)
	var bodies_measured: Dictionary[String, Dictionary] = {}
	var body_entries: Array = framing.get("bodies", [])
	for entry: Dictionary in body_entries:
		bodies_measured[entry["name"]] = entry
	var body_requests: Array = _request.get("bodies", [])
	for body_request: Dictionary in body_requests:
		var body_name: String = body_request["name"]
		var body: IVBody = IVBody.bodies[StringName(body_name)]
		var key := "bodies." + body_name
		var measured: Dictionary = bodies_measured.get(body_name, {})
		if !measured and !body.is_visible_in_tree():
			measured = _get_unseen_entry(body)
		if !measured.has("x"):
			unmet.append({"key": key, "why": _reasons.get(key, "out of view")})
			continue
		for body_key: String in body_request:
			if body_key == "name" or !BODY_KEYS.has(body_key):
				continue
			# Another body's size and light aren't composed, nor measured while it sleeps.
			if body != _target and _TARGET_ONLY_KEYS.has(body_key) and !measured.has(body_key):
				continue
			if body == _target and body_key == "elevation_deg":
				continue
			_check(unmet, key + "." + body_key, body_request[body_key], measured)
	return unmet



# *****************************************************************************
# reading the request

func _read_request() -> void:
	_check_keys(_request, "the framing", ["camera", "horizon", "bodies"], _MEASURED_KEYS)
	var camera_request := _get_section("camera")
	var horizon_request := _get_section("horizon")
	var bodies_value: Variant = _request.get("bodies", [])
	if typeof(bodies_value) != TYPE_ARRAY:
		_set_error(2, "'bodies' takes an array")
	if _error:
		return
	var body_requests: Array = bodies_value
	_read_camera(camera_request)
	if _error:
		return
	if _request.has("horizon"):
		_read_horizon(horizon_request)
	for i in body_requests.size():
		var body_value: Variant = body_requests[i]
		if typeof(body_value) != TYPE_DICTIONARY:
			_set_error(2, "bodies[%d] takes an object" % i)
			return
		var body_request: Dictionary = body_value
		_read_body(body_request, "bodies[%d]" % i)
		if _error:
			return
	_set_default_places()


func _read_camera(section: Dictionary) -> void:
	_check_keys(section, "camera", CAMERA_KEYS, _MEASURED_CAMERA_KEYS)
	var target_name := _get_string(section, "target", "camera.target")
	if target_name:
		if !IVBody.bodies.has(StringName(target_name)):
			_set_error(3, "No body named '%s'" % target_name)
			return
		_target = IVBody.bodies[StringName(target_name)]
	elif _camera.target is IVBody:
		_target = _camera.target
	else:
		_set_error(2, "The camera's target isn't a body; name one in camera.target")
		return
	_radius = _target.mean_radius
	_has_surface = (_radius > 0.0
			and !(_target.flags & IVBody.BodyFlags.BODYFLAGS_SPACECRAFT))
	var tracking := _get_string(section, "tracking", "camera.tracking")
	if tracking:
		if !_TRACKING_FLAGS.has(tracking):
			_set_error(2, "camera.tracking takes %s" % ", ".join(PackedStringArray(
					_TRACKING_FLAGS.keys())))
			return
		_asked_tracking = _TRACKING_FLAGS[tracking]
	if section.has("up_locked"):
		var up_locked: Variant = section["up_locked"]
		if typeof(up_locked) != TYPE_BOOL:
			_set_error(2, "camera.up_locked takes true or false")
			return
		_up_lock = 1 if up_locked else 0
	for key: String in ["radii", "altitude_km", "distance_km"]:
		var value := _get_number(section, key, "camera." + key)
		if is_nan(value):
			continue
		_distance_key = "camera." + key
		match key:
			"radii":
				_distance = value * _radius
			"altitude_km":
				_distance = _radius + value * _KM
			"distance_km":
				_distance = value * _KM
		break
	_latitude = deg_to_rad(_get_number(section, "latitude_deg", "camera.latitude_deg"))
	_longitude = deg_to_rad(_get_number(section, "longitude_deg", "camera.longitude_deg"))
	_pitch = deg_to_rad(_get_number(section, "pitch_deg", "camera.pitch_deg"))
	_heading = deg_to_rad(_get_number(section, "heading_deg", "camera.heading_deg"))
	_north_angle = deg_to_rad(_get_number(section, "north_deg", "camera.north_deg"))
	_field_of_view = _get_number(section, "field_of_view_deg", "camera.field_of_view_deg")
	var focal_length := _get_number(section, "focal_length_mm", "camera.focal_length_mm")
	if is_nan(_field_of_view) and !is_nan(focal_length):
		_field_of_view = IVMath.get_fov_from_focal_length(focal_length)
	if is_nan(_field_of_view):
		_field_of_view = _camera.fov
	_half_frame = IVFraming.get_half_frame(_camera, _field_of_view)
	if (!is_nan(_pitch) or !is_nan(_heading)) and _has_surface:
		_is_level = true
	elif !is_nan(_pitch) or !is_nan(_heading):
		_reasons["camera.pitch_deg"] = "%s has no ground to look from" % _target.name
		_reasons["camera.heading_deg"] = _reasons["camera.pitch_deg"]


func _read_horizon(section: Dictionary) -> void:
	_check_keys(section, "horizon", HORIZON_KEYS, _MEASURED_HORIZON_KEYS)
	if !_has_surface:
		_reasons["horizon"] = "%s has no surface to show a horizon of" % _target.name
		return
	_is_level = true
	var place := _get_place(section, "horizon")
	_horizon_y = place.y if !is_nan(place.y) else _DEFAULT_HORIZON_Y
	var tilt_deg := _get_number(section, "tilt_deg", "horizon.tilt_deg")
	if !is_nan(tilt_deg):
		_tilt = deg_to_rad(tilt_deg)
	if !is_nan(_north_angle):
		_reasons["camera.north_deg"] = "conflicts with the horizon's tilt"


func _read_body(section: Dictionary, path: String) -> void:
	_check_keys(section, path, BODY_KEYS, _MEASURED_BODY_KEYS)
	var body_name := _get_string(section, "name", path + ".name")
	if _error:
		return
	if !body_name:
		_set_error(2, "%s needs a name" % path)
		return
	if !IVBody.bodies.has(StringName(body_name)):
		_set_error(3, "No body named '%s'" % body_name)
		return
	var body: IVBody = IVBody.bodies[StringName(body_name)]
	var key := "bodies." + body_name
	for placement in _placements:
		if placement.body == body:
			_set_error(2, "%s is named twice" % body_name)
			return
	if body == _target:
		_read_target_body(section, path, key)
		return
	var placement := Placement.new()
	placement.body = body
	placement.key = key
	placement.point = _get_place(section, path)
	placement.is_placed = !is_nan(placement.point.x) or !is_nan(placement.point.y)
	placement.elevation_deg = _get_number(section, "elevation_deg", path + ".elevation_deg")
	if !is_nan(placement.elevation_deg) and !_is_level:
		_reasons[key + ".elevation_deg"] = "needs a horizon"
		placement.elevation_deg = NAN
	if !is_nan(_heading) and !is_nan(placement.point.x) and _is_level:
		_reasons[key + ".x"] = "conflicts with camera.heading_deg"
	for target_key in _TARGET_ONLY_KEYS:
		if !section.has(target_key):
			continue
		if target_key == "view_fraction" or target_key == "angular_diameter_deg":
			_reasons[key + "." + target_key] = ("only the camera's target is sized; the lens"
					+ " (camera.focal_length_mm) scales the whole view")
		else:
			_reasons[key + "." + target_key] = "only the camera's target is lit as asked"
	_placements.append(placement)


func _read_target_body(section: Dictionary, path: String, key: String) -> void:
	var place := _get_place(section, path)
	if !is_nan(place.x) or !is_nan(place.y):
		if _is_level:
			_reasons[key] = "the camera looks at its horizon, not its center"
		else:
			_target_point = Vector2(place.x if !is_nan(place.x) else 0.0,
					place.y if !is_nan(place.y) else 0.0)
			_is_target_placed = true
	var angular_diameter_deg := _get_number(section, "angular_diameter_deg",
			path + ".angular_diameter_deg")
	var view_fraction := _get_number(section, "view_fraction", path + ".view_fraction")
	if !_distance_key and !is_nan(angular_diameter_deg):
		_distance_key = key + ".angular_diameter_deg"
		var angular_radius := deg_to_rad(clampf(angular_diameter_deg, 1e-6, 179.0)) / 2.0
		_distance = _radius / sin(angular_radius)
	elif !_distance_key and !is_nan(view_fraction):
		_distance_key = key + ".view_fraction"
		_view_fraction = clampf(view_fraction, 1e-9, 1.0)
		# The share a disc wholly in the frame covers; corrected by measuring.
		var tan_radius := sqrt(4.0 * _view_fraction * _half_frame.x * _half_frame.y / PI)
		_distance = _radius / sin(atan(tan_radius))
	var lit_fraction := _get_number(section, "lit_fraction", path + ".lit_fraction")
	var lit_from_deg := _get_number(section, "lit_from_deg", path + ".lit_from_deg")
	var lit_from := _get_string(section, "lit_from", path + ".lit_from")
	if lit_from:
		var index := IVFraming.DIRECTIONS.find(lit_from)
		if index == -1:
			_set_error(2, "%s.lit_from takes %s" % [path, ", ".join(PackedStringArray(
					IVFraming.DIRECTIONS))])
			return
		if is_nan(lit_from_deg):
			lit_from_deg = index * 45.0
	if !_target.star or _target.star == _target:
		if !is_nan(lit_fraction) or !is_nan(lit_from_deg):
			_reasons[key + ".lit_fraction"] = "%s has no star to light it" % _target.name
		return
	if _is_level:
		if !is_nan(lit_fraction):
			_reasons[key + ".lit_fraction"] = "not composed with a horizon, pitch or heading"
		return
	if !is_nan(lit_fraction):
		_lit_fraction = clampf(lit_fraction, 0.0, 1.0)
		_cos_phase = 2.0 * _lit_fraction - 1.0 # a distant disc's; corrected by measuring
	if !is_nan(lit_from_deg):
		_lit_from_angle = deg_to_rad(lit_from_deg)


# A body named without a place shows where it can be seen: above a horizon, or
# as far from the target as across the view from it, wherever the view puts it.
func _set_default_places() -> void:
	for placement in _placements:
		var point := placement.point
		if _is_level:
			if is_nan(point.x):
				point.x = 0.0
			if is_nan(point.y) and is_nan(placement.elevation_deg):
				point.y = _ZONE_REACH
		elif is_nan(point.x) and is_nan(point.y):
			point = -_target_point if _target_point else Vector2(_ZONE_REACH, 0.0)
		else:
			point = Vector2(point.x if !is_nan(point.x) else 0.0,
					point.y if !is_nan(point.y) else 0.0)
		placement.point = point


func _get_section(section_name: String) -> Dictionary:
	var section: Variant = _request.get(section_name, {})
	if typeof(section) == TYPE_DICTIONARY:
		return section
	_set_error(2, "'%s' takes an object" % section_name)
	return {}


func _check_keys(section: Dictionary, path: String, keys: Array[String],
		measured_keys: Array[String]) -> void:
	for key: Variant in section:
		if keys.has(key) or measured_keys.has(key):
			continue
		_set_error(2, "%s has no key '%s'; it takes %s" % [path, key,
				", ".join(PackedStringArray(keys))])
		return


func _get_number(section: Dictionary, key: String, path: String) -> float:
	if !section.has(key):
		return NAN
	var value: Variant = section[key]
	match typeof(value):
		TYPE_FLOAT:
			var number: float = value
			return number
		TYPE_INT:
			var integer: int = value
			return integer
	_set_error(2, "%s takes a number" % path)
	return NAN


func _get_string(section: Dictionary, key: String, path: String) -> String:
	if !section.has(key):
		return ""
	var value: Variant = section[key]
	if typeof(value) == TYPE_STRING or typeof(value) == TYPE_STRING_NAME:
		return str(value)
	_set_error(2, "%s takes a string" % path)
	return ""


# x and y, or the place of a zone; NAN where neither says.
func _get_place(section: Dictionary, path: String) -> Vector2:
	var place := Vector2(_get_number(section, "x", path + ".x"),
			_get_number(section, "y", path + ".y"))
	var zone := _get_string(section, "zone", path + ".zone")
	if !zone:
		return place
	var index := IVFraming.ZONES.find(zone)
	if index == -1:
		_set_error(2, "%s.zone takes %s" % [path, ", ".join(PackedStringArray(IVFraming.ZONES))])
		return place
	@warning_ignore("integer_division")
	var zone_place := Vector2(index % 3 - 1, index / 3 - 1) * _ZONE_REACH
	if is_nan(place.x):
		place.x = zone_place.x
	if is_nan(place.y):
		place.y = zone_place.y
	return place


func _set_error(code: int, message: String) -> void:
	if !_error:
		_error = {"code": code, "message": message}



# *****************************************************************************
# solving

func _read_geometry() -> void:
	var star := _target.star
	if star and star != _target:
		_star_direction = _target.get_offset_to(star).normalized()
	_ground_basis = _target.get_camera_ground_basis()
	for placement in _placements:
		placement.offset = _target.get_offset_to(placement.body)
	var resting_view := _camera.get_resting_view()
	var reference_pose := _camera.view_to_pose(_target, _camera.flags, resting_view[0],
			resting_view[1])
	_reference_direction = reference_pose.origin.normalized()
	_reference_forward = -_camera.get_resting_pose().basis.z.normalized()


func _set_distance() -> void:
	const NEAR_MIN := 1.0 - 1e-6
	var max_distance: float = IVCoreSettings.max_camera_distance
	_min_distance = _camera.get_min_distance(_target)
	if !_distance_key:
		var side_by_side := _get_side_by_side_distance()
		_is_side_by_side = !is_nan(side_by_side)
		if !is_nan(_horizon_y):
			_distance = _min_distance # the lowest view of the horizon
		elif _is_side_by_side:
			_distance = side_by_side
		else: # the size on screen a selection keeps, as it keeps the perspective distance
			var resting_view := _camera.get_resting_view()
			_distance = _camera.view_to_pose(_target, _camera.flags,
					Vector3(0.0, 0.0, resting_view[0].z), Vector3.ZERO).origin.length()
			_distance = minf(_distance, _get_in_front_distance())
	if _distance < _min_distance * NEAR_MIN:
		if _distance_key:
			_reasons[_distance_key] = "the camera comes no closer than %s radii" % snappedf(
					_min_distance / _radius, 0.001)
		_distance = _min_distance
		_is_side_by_side = false
	elif _distance > max_distance:
		if _distance_key:
			_reasons[_distance_key] = "the camera goes no farther than %s km" % snappedf(
					max_distance / _KM, 1.0)
		_distance = max_distance
		_is_side_by_side = false
	if !is_nan(_horizon_y) and asin(minf(_radius / _distance, 1.0)) < atan(_half_frame.y):
		_reasons["horizon"] = "from this far, %s is smaller than the view" % _target.name
	_set_tracking()


# The frame the camera tracks where the view puts it: the tracking asked, or the
# camera's own there, which may be the ecliptic (IVCamera.force_ecliptic_range).
func _set_tracking() -> void:
	_tracking_flag = _camera.get_tracking_at(_distance)
	_is_tracking_set = false
	if !_asked_tracking or _asked_tracking == _tracking_flag:
		return
	if _camera.get_tracking_at(_distance, _asked_tracking) != _asked_tracking:
		_reasons["camera.tracking"] = "the camera tracks the ecliptic beyond %s au" % snappedf(
				_camera.force_ecliptic_range / IVUnits.AU, 0.01)
		return
	_tracking_flag = _asked_tracking
	_is_tracking_set = true


# Where the target and the first body placed are side by side, NAN unless that
# body is the smaller and apart from the target in the view (see Composing a view).
func _get_side_by_side_distance() -> float:
	if _is_level or _placements.is_empty():
		return NAN
	var placement := _placements[0]
	if placement.body.mean_radius >= _radius:
		return NAN
	var half_angle := _get_placement_angle(placement) / 2.0
	if half_angle < 1e-6:
		return NAN
	return placement.offset.length() / (2.0 * sin(half_angle))


# The farthest the target shows as large as a larger body placed first, behind
# it; INF without one.
func _get_in_front_distance() -> float:
	if _is_level or _placements.is_empty():
		return INF
	var placement := _placements[0]
	if placement.body.mean_radius <= _radius:
		return INF
	return placement.offset.length() * _radius / placement.body.mean_radius


# The circles of directions from the target that the camera may be in, most
# wanted first.
func _build_constraints() -> void:
	_constraints.clear()
	_dip = acos(clampf(_radius / _distance, -1.0, 1.0)) if _has_surface else 0.0
	_level_pitch = _get_level_pitch()
	if !is_nan(_latitude):
		_constraints.append(_get_cone_constraint("camera.latitude_deg", _ground_basis.z,
				sin(_latitude)))
	if !is_nan(_longitude):
		_constraints.append(_get_meridian_constraint())
	for placement in _placements:
		if _is_level:
			_constraints.append(_get_elevation_constraint(placement))
		else:
			_constraints.append(_get_angle_constraint(placement))
	if !is_nan(_cos_phase):
		_constraints.append(_get_cone_constraint("bodies.%s.lit_fraction" % _target.name,
				_star_direction, _cos_phase))


func _get_cone_constraint(key: String, axis: Vector3, cos_angle: float) -> Constraint:
	var constraint := Constraint.new()
	constraint.key = key
	constraint.residual = func(direction: Vector3) -> float: return direction.dot(axis) - cos_angle
	constraint.samplers.append(_get_circle_sampler(axis, cos_angle))
	return constraint


func _get_meridian_constraint() -> Constraint:
	var ground_basis := _ground_basis
	var longitude := _longitude
	var meridian := ground_basis * Vector3(cos(longitude), sin(longitude), 0.0)
	var north_axis := ground_basis * Vector3(0.0, 0.0, 1.0)
	var constraint := Constraint.new()
	constraint.key = "camera.longitude_deg"
	constraint.residual = func(direction: Vector3) -> float:
		var spherical := IVMath.get_rotated_spherical3(direction, ground_basis)
		return angle_difference(longitude, spherical.x)
	var sampler := func(t: float) -> Vector3:
		var latitude := (clampf(t, 0.0, 1.0) - 0.5) * PI
		return meridian * cos(latitude) + north_axis * sin(latitude)
	constraint.samplers.append(sampler)
	return constraint


# Directions that put the body as far from the target's place in the frame as
# its own place is: the angle between the two at the camera, on circles about
# the body's direction from the target (the law of sines gives their sizes).
func _get_angle_constraint(placement: Placement) -> Constraint:
	var offset := placement.offset
	var distance := _distance
	var angle := _get_placement_angle(placement)
	var cos_angle := cos(angle)
	var constraint := Constraint.new()
	constraint.key = placement.key
	constraint.residual = func(direction: Vector3) -> float:
		return (offset - direction * distance).normalized().dot(-direction) - cos_angle
	var separation := offset.length()
	var sin_at_body := distance * sin(angle) / separation
	if sin_at_body > 1.0:
		_reasons[placement.key] = "too near %s to be that far from it in the view from here" % (
				_target.name)
		return constraint
	var at_body := asin(sin_at_body)
	var angles_at_body: Array[float] = [at_body, PI - at_body]
	if _is_side_by_side and placement == _placements[0]:
		angles_at_body.resize(1) # the circle where the two are as far from the camera
	for angle_at_body in angles_at_body:
		var angle_at_target := PI - angle - angle_at_body
		if angle_at_target > 0.0 and angle_at_target < PI:
			constraint.samplers.append(_get_circle_sampler(offset / separation,
					cos(angle_at_target)))
	return constraint


# How far apart the body and the target are in the view, as an angle at the
# camera. One framed with the target about the center is as far as the places
# either side of the center are.
func _get_placement_angle(placement: Placement) -> float:
	if placement == _placements[0] and _is_pair_framed():
		return _get_ray(Vector2(-_ZONE_REACH, 0.0)).angle_to(_get_ray(Vector2(_ZONE_REACH, 0.0)))
	return _get_ray(_target_point).angle_to(_get_ray(placement.point))


# Directions that put the body at its elevation above level, asked or given by
# its place in a view pitched and rolled to the horizon: circles about its
# direction from the target, from a quadratic in their angular size.
func _get_elevation_constraint(placement: Placement) -> Constraint:
	var elevation: float
	if !is_nan(placement.elevation_deg):
		elevation = deg_to_rad(placement.elevation_deg) - _dip
		placement.point.y = _get_level_place_y(placement.point.x, elevation)
	else:
		elevation = _get_level_elevation(_get_ray(placement.point))
	var offset := placement.offset
	var distance := _distance
	var sin_elevation := sin(elevation)
	var constraint := Constraint.new()
	constraint.key = placement.key
	constraint.residual = func(direction: Vector3) -> float:
		return (offset - direction * distance).normalized().dot(direction) - sin_elevation
	var separation := offset.length()
	var near_term := distance / separation * cos(elevation)
	if near_term > 1.0:
		_reasons[placement.key] = "too near %s to be that high above its horizon" % _target.name
		return constraint
	var middle := near_term * cos(elevation)
	var half_width := absf(sin_elevation) * sqrt(1.0 - near_term * near_term)
	for cos_angle: float in [middle - half_width, middle + half_width]:
		if absf(cos_angle) > 1.0:
			continue
		var sampler := _get_circle_sampler(offset / separation, cos_angle)
		var on_circle: Vector3 = sampler.call(0.0)
		var residual: float = constraint.residual.call(on_circle)
		if absf(residual) < _RESIDUAL_TOLERANCE:
			constraint.samplers.append(sampler)
	return constraint


func _solve_direction() -> Vector3:
	var enforced: Array[Constraint] = []
	for constraint in _constraints:
		if constraint.samplers.is_empty():
			continue
		if enforced.size() < 2:
			enforced.append(constraint)
		elif !_reasons.has(constraint.key):
			_reasons[constraint.key] = "the view can't also hold it with %s and %s" % [
					enforced[0].key, enforced[1].key]
	if enforced.is_empty():
		return _get_best_anywhere()
	if enforced.size() == 1:
		return _get_best_on(enforced[0])
	return _get_best_crossing(enforced[0], enforced[1])


func _get_best_on(constraint: Constraint) -> Vector3:
	const GOLDEN := 0.6180339887
	var best_score := -INF
	var best_sampler: Callable
	var best_t := 0.0
	for sampler in constraint.samplers:
		for i in _SCAN_STEPS:
			var t := float(i) / _SCAN_STEPS
			var direction: Vector3 = sampler.call(t)
			var score := _get_score(direction)
			if score > best_score:
				best_score = score
				best_sampler = sampler
				best_t = t
	var low := best_t - 1.0 / _SCAN_STEPS
	var high := best_t + 1.0 / _SCAN_STEPS
	for _i in _ROOT_ITERATIONS:
		var lower := high - GOLDEN * (high - low)
		var upper := low + GOLDEN * (high - low)
		var lower_direction: Vector3 = best_sampler.call(lower)
		var upper_direction: Vector3 = best_sampler.call(upper)
		if _get_score(lower_direction) > _get_score(upper_direction):
			high = upper
		else:
			low = lower
	var best: Vector3 = best_sampler.call((low + high) / 2.0)
	return best


func _get_best_anywhere() -> Vector3:
	const N_DIRECTIONS := 2000 # about 4.5° apart
	const GOLDEN_ANGLE := PI * (3.0 - sqrt(5.0))
	const MIN_STEP := 1e-5
	var best := _reference_direction
	var best_score := _get_score(best)
	for i in N_DIRECTIONS:
		var z := 1.0 - (2.0 * i + 1.0) / N_DIRECTIONS
		var ring_radius := sqrt(1.0 - z * z)
		var turn := GOLDEN_ANGLE * i
		var direction := Vector3(ring_radius * cos(turn), ring_radius * sin(turn), z)
		var score := _get_score(direction)
		if score > best_score:
			best_score = score
			best = direction
	var step := 0.05
	while step > MIN_STEP:
		var across := _get_perpendicular(best)
		var steps: Array[Vector3] = [across, -across, best.cross(across), -best.cross(across)]
		var is_better := false
		for offset in steps:
			var direction := (best + offset * step).normalized()
			var score := _get_score(direction)
			if score > best_score:
				best_score = score
				best = direction
				is_better = true
		if !is_better:
			step /= 2.0
	return best


# Where the second circle crosses the first, or if it doesn't, the first's
# nearest approach to it.
func _get_best_crossing(first: Constraint, second: Constraint) -> Vector3:
	var crossings: Array[Vector3] = []
	var nearest := Vector3.ZERO
	var nearest_miss := INF
	for sampler in first.samplers:
		var previous_t := 0.0
		var previous: float = second.residual.call(sampler.call(0.0))
		for i in range(1, _SCAN_STEPS + 1):
			var t := float(i) / _SCAN_STEPS
			var direction: Vector3 = sampler.call(t)
			var residual: float = second.residual.call(direction)
			if absf(residual) < nearest_miss:
				nearest_miss = absf(residual)
				nearest = direction
			if signf(residual) != signf(previous):
				var crossing := _get_root(sampler, second.residual, previous_t, t, previous)
				var crossing_residual: float = second.residual.call(crossing)
				if absf(crossing_residual) < _RESIDUAL_TOLERANCE:
					crossings.append(crossing)
			previous = residual
			previous_t = t
	if crossings.is_empty():
		if !_reasons.has(second.key):
			_reasons[second.key] = "can't be met with %s" % first.key
		return nearest
	var best := crossings[0]
	var best_score := -INF
	for crossing in crossings:
		var score := _get_score(crossing)
		if score > best_score:
			best_score = score
			best = crossing
	return best


static func _get_root(sampler: Callable, residual: Callable, low: float, high: float,
		low_residual: float) -> Vector3:
	for _i in _ROOT_ITERATIONS:
		var middle := (low + high) / 2.0
		var middle_residual: float = residual.call(sampler.call(middle))
		if signf(middle_residual) == signf(low_residual):
			low = middle
			low_residual = middle_residual
		else:
			high = middle
	var root: Vector3 = sampler.call((low + high) / 2.0)
	return root


# What decides among the camera's places that meet the request: the target lit
# where the camera sees it, every body placed in sight, and the least travel.
func _get_score(direction: Vector3) -> float:
	var score := _TRAVEL_WEIGHT * direction.dot(_reference_direction)
	if is_nan(_cos_phase) and _star_direction:
		if _is_level:
			var heading := _get_level_heading(direction)
			score += _star_direction.dot(direction * cos(_dip) + heading * sin(_dip))
		else:
			score += _star_direction.dot(direction)
	for placement in _placements:
		if _is_hidden(placement, direction) or _is_out_of_frame(placement, direction):
			score -= _HIDDEN_PENALTY
	return score


func _is_hidden(placement: Placement, direction: Vector3) -> bool:
	var to_body := placement.offset - direction * _distance
	var body_distance := to_body.length()
	if body_distance <= _distance:
		return false
	var target_radius := asin(minf(_radius / _distance, 1.0))
	var body_radius := asin(minf(placement.body.mean_radius / body_distance, 1.0))
	return (-direction).angle_to(to_body) + body_radius <= target_radius


# A body named without a place falls where the view puts it, as far from the
# target as across the view: out of the frame only from a target placed off center.
func _is_out_of_frame(placement: Placement, direction: Vector3) -> bool:
	if placement.is_placed or _is_level or !_is_target_placed:
		return false
	var ray := (placement.offset - direction * _distance) * _get_camera_basis(direction)
	if ray.z >= 0.0:
		return true
	var place := Vector2(ray.x, ray.y) / (-ray.z * _half_frame)
	return absf(place.x) > 1.0 or absf(place.y) > 1.0


# A view's size and light are measured on its samples, not reckoned: adjusted
# here, distance by the disc's area and the light by its angle, and solved again.
func _correct_shares(direction: Vector3) -> Vector3:
	if _is_level or is_nan(_view_fraction) and is_nan(_cos_phase):
		return direction
	var max_distance: float = IVCoreSettings.max_camera_distance
	var previous_cos_phase := NAN
	var previous_lit := NAN
	for _i in _CORRECTION_PASSES:
		var basis := _get_camera_basis(direction)
		var shares := IVFraming.get_disc_shares(_half_frame, (-direction * _distance) * basis,
				_radius, _star_direction * basis)
		var is_corrected := true
		if !is_nan(_view_fraction) and absf(shares.x - _view_fraction) > _SHARE_TOLERANCE / 4.0:
			is_corrected = false
			var tan_radius := tan(asin(minf(_radius / _distance, 1.0)))
			tan_radius *= sqrt(_view_fraction / maxf(shares.x, 1e-6))
			_distance = clampf(_radius / sin(atan(tan_radius)), _min_distance, max_distance)
			_set_tracking()
		if !is_nan(_cos_phase) and absf(shares.y - _lit_fraction) > _SHARE_TOLERANCE / 4.0:
			is_corrected = false
			var slope := 0.5 # a distant disc's
			if !is_nan(previous_lit) and absf(shares.y - previous_lit) > 1e-6:
				slope = (shares.y - previous_lit) / (_cos_phase - previous_cos_phase)
			previous_cos_phase = _cos_phase
			previous_lit = shares.y
			_cos_phase = clampf(_cos_phase + (_lit_fraction - shares.y) / slope, -1.0, 1.0)
		if is_corrected:
			break
		_build_constraints()
		direction = _solve_direction()
	return direction


func _get_pose(direction: Vector3) -> Dictionary:
	var view: Array[Vector3]
	if _is_unrolled():
		view = _get_unrolled_view(direction)
	else:
		view = _camera.pose_to_view(_target, _tracking_flag,
				Transform3D(_get_camera_basis(direction), direction * _distance))
	var view_rotations := view[1]
	var up_flag := 0 # kept
	if _up_lock == 1:
		up_flag = CameraFlags.CAMERAFLAGS_UP_LOCKED
	elif _up_lock == 0:
		up_flag = CameraFlags.CAMERAFLAGS_UP_UNLOCKED
	if absf(view_rotations.z) < _MIN_ROLL:
		view_rotations.z = 0.0
	else:
		up_flag = CameraFlags.CAMERAFLAGS_UP_UNLOCKED
		if _up_lock == 1:
			_reasons["camera.up_locked"] = "the view needs the camera rolled from its frame's north"
	var tracking_flag := _tracking_flag if _is_tracking_set else 0 # else kept
	return {
		"target": _target,
		"camera_flags": tracking_flag | up_flag,
		"view_position": view[0],
		"view_rotations": view_rotations,
		"field_of_view": _field_of_view,
	}



# *****************************************************************************
# the camera's look

# Without a horizon, a body given a place or a turn of the view asked, the
# camera doesn't roll: up is level to its tracking frame's north, and it turns
# as its keys turn it.
func _is_unrolled() -> bool:
	return (!_is_level and _get_rolling_placement() == null and is_nan(_north_angle)
			and is_nan(_lit_from_angle))


# The first body given a place, which the camera rolls onto it.
func _get_rolling_placement() -> Placement:
	if _is_level:
		return null
	for placement in _placements:
		if placement.is_placed:
			return placement
	return null


# Side by side, with neither the target nor the first body given a place: the
# two are framed about the center.
func _is_pair_framed() -> bool:
	return (!_is_target_placed and !_distance_key and !_placements.is_empty()
			and !_placements[0].is_placed and _placements[0].body.mean_radius < _radius
			and _is_unrolled())


func _get_unrolled_view(direction: Vector3) -> Array[Vector3]:
	var view := _camera.pose_to_view(_target, _tracking_flag,
			Transform3D(Basis.IDENTITY, direction * _distance))
	var ray := _get_ray(_target_point)
	if _is_pair_framed():
		ray = _get_pair_target_ray(view[0], direction)
	view[1] = _get_turn_to(ray)
	return view


# Where the target falls in an unrolled view that frames it and the first body
# about the center.
func _get_pair_target_ray(view_position: Vector3, direction: Vector3) -> Vector3:
	const ITERATIONS := 8
	const FORWARD := Vector3(0.0, 0.0, -1.0)
	var position := direction * _distance
	var ray := FORWARD
	for _i in ITERATIONS:
		var basis := _camera.view_to_pose(_target, _tracking_flag, view_position,
				_get_turn_to(ray)).basis
		var target_ray := (-position * basis).normalized()
		var body_ray := ((_placements[0].offset - position) * basis).normalized()
		var middle := (target_ray + body_ray).normalized()
		if middle.dot(FORWARD) > 1.0 - 1e-12:
			break
		# An unrolled turn isn't the shortest arc, so this converges in steps.
		ray = Quaternion(middle, FORWARD) * target_ray
	return ray


func _get_camera_basis(direction: Vector3) -> Basis:
	if _is_level:
		return _get_level_basis(direction)
	if _is_unrolled():
		var view := _get_unrolled_view(direction)
		return _camera.view_to_pose(_target, _tracking_flag, view[0], view[1]).basis
	return _get_target_basis(direction)


func _get_target_basis(direction: Vector3) -> Basis:
	var ray := _get_ray(_target_point)
	var to_target := -direction
	var placement := _get_rolling_placement()
	if placement:
		var body_ray := _get_ray(placement.point)
		if (body_ray - ray * ray.dot(body_ray)).length_squared() > 1e-12:
			var to_body := (placement.offset - direction * _distance).normalized()
			var camera_frame := _get_frame(ray, body_ray)
			return _get_frame(to_target, to_body) * camera_frame.transposed()
	if !is_nan(_north_angle):
		return _get_rolled_basis(ray, to_target, _ground_basis.z,
				Vector2(-sin(_north_angle), cos(_north_angle)))
	if !is_nan(_lit_from_angle):
		var sunward := _star_direction - to_target * _star_direction.dot(to_target)
		return _get_rolled_basis(ray, to_target, sunward,
				Vector2(cos(_lit_from_angle), sin(_lit_from_angle)))
	return _get_rolled_basis(ray, to_target, _ground_basis.z, Vector2(0.0, 1.0))


func _get_level_basis(up: Vector3) -> Basis:
	var basis := _get_level_basis_toward(up, _get_level_heading(up))
	if is_nan(_horizon_y) and !is_nan(_north_angle):
		return _get_rolled_basis(Vector3(0.0, 0.0, -1.0), -basis.z, _ground_basis.z,
				Vector2(-sin(_north_angle), cos(_north_angle)))
	return basis


# Looking along [param heading], level, then pitched and rolled.
func _get_level_basis_toward(up: Vector3, heading: Vector3) -> Basis:
	var forward := heading * cos(_level_pitch) + up * sin(_level_pitch)
	var pitched_up := up * cos(_level_pitch) - heading * sin(_level_pitch)
	var right := forward.cross(pitched_up)
	var roll := -_tilt
	return Basis(right * cos(roll) + pitched_up * sin(roll),
			pitched_up * cos(roll) - right * sin(roll), -forward)


# Level, the way the camera looks from the ground below [param up]: as asked,
# toward the first body placed, or as it looks now.
func _get_level_heading(up: Vector3) -> Vector3:
	var ground_axes := _get_ground_axes(up)
	var north := ground_axes[0]
	var east := ground_axes[1]
	if !is_nan(_heading):
		return north * cos(_heading) + east * sin(_heading)
	if _placements:
		var placement := _placements[0]
		var ray := _get_level_basis_toward(up, north) * _get_ray(placement.point)
		var to_body := placement.offset - up * _distance
		var turn := (atan2(to_body.dot(east), to_body.dot(north))
				- atan2(ray.dot(east), ray.dot(north)))
		return north * cos(turn) + east * sin(turn)
	var level_forward := _reference_forward - up * _reference_forward.dot(up)
	if level_forward.length_squared() > 1e-12:
		return level_forward.normalized()
	return north


# North and east at the ground below [param up], as IVFraming reckons heading.
func _get_ground_axes(up: Vector3) -> Array[Vector3]:
	var east := _ground_basis.z.cross(up)
	if east.length_squared() < 1e-12: # over a pole
		east = _ground_basis.y.cross(up)
	east = east.normalized()
	return [up.cross(east), east]


func _get_level_pitch() -> float:
	if is_nan(_horizon_y):
		return _pitch if !is_nan(_pitch) else 0.0
	# Where the middle column's ray grazes the limb, on the cone dip below level.
	var t := _horizon_y * _half_frame.y
	var a := t * cos(-_tilt)
	var k := -sin(_dip) * sqrt(1.0 + t * t)
	return asin(clampf(k / sqrt(a * a + 1.0), -1.0, 1.0)) - atan(a)


# A camera-space ray's elevation above level, in the view pitched and rolled
# to the horizon.
func _get_level_elevation(ray: Vector3) -> float:
	var roll := -_tilt
	var cos_pitch := cos(_level_pitch)
	return asin(clampf(ray.x * sin(roll) * cos_pitch + ray.y * cos(roll) * cos_pitch
			- ray.z * sin(_level_pitch), -1.0, 1.0))


# Where in the column at [param x] the ray at [param elevation] above level is.
func _get_level_place_y(x: float, elevation: float) -> float:
	const REACH := 10.0
	var low := -REACH
	var high := REACH
	for _i in _ROOT_ITERATIONS:
		var middle := (low + high) / 2.0
		if _get_level_elevation(_get_ray(Vector2(x, middle))) < elevation:
			low = middle
		else:
			high = middle
	return (low + high) / 2.0


# A camera-space ray through a place in the frame.
func _get_ray(place: Vector2) -> Vector3:
	return Vector3(place.x * _half_frame.x, place.y * _half_frame.y, -1.0).normalized()


# The view_rotations that turn the camera from a look at the target until the
# target falls on camera-space [param ray].
static func _get_turn_to(ray: Vector3) -> Vector3:
	return Vector3(atan2(-ray.y, -ray.z), asin(ray.x), 0.0)


static func _get_circle_sampler(axis: Vector3, cos_angle: float) -> Callable:
	var sin_angle := sqrt(maxf(1.0 - cos_angle * cos_angle, 0.0))
	var across := _get_perpendicular(axis)
	var along := axis.cross(across)
	return func(t: float) -> Vector3:
		var turn := t * TAU
		return axis * cos_angle + (across * cos(turn) + along * sin(turn)) * sin_angle


static func _get_perpendicular(vector: Vector3) -> Vector3:
	return vector.cross(Vector3.UP if absf(vector.y) < 0.9 else Vector3.RIGHT).normalized()


# Columns [param a], then [param b] made perpendicular to it, then their cross.
static func _get_frame(a: Vector3, b: Vector3) -> Basis:
	var across := b - a * a.dot(b)
	across = across.normalized() if across.length_squared() > 1e-12 else _get_perpendicular(a)
	return Basis(a, across, a.cross(across))


# The basis that puts camera-space [param ray] on [param to_target], turned about
# it until [param vector]'s components across the view point along
# [param screen_direction].
static func _get_rolled_basis(ray: Vector3, to_target: Vector3, vector: Vector3,
		screen_direction: Vector2) -> Basis:
	const STEPS := 72
	var camera_frame := _get_frame(ray, Vector3.UP).transposed()
	var across := _get_perpendicular(to_target)
	var along := to_target.cross(across)
	var wanted_angle := screen_direction.angle()
	var get_basis := func(turn: float) -> Basis:
		return _get_frame(to_target, across * cos(turn) + along * sin(turn)) * camera_frame
	var get_miss := func(turn: float) -> float:
		var basis: Basis = get_basis.call(turn)
		var components := vector * basis
		return angle_difference(wanted_angle, atan2(components.y, components.x))
	var best_turn := 0.0
	var best_miss := INF
	var previous: float = get_miss.call(0.0)
	for i in range(1, STEPS + 1):
		var turn := TAU * i / STEPS
		var miss: float = get_miss.call(turn)
		if absf(miss) < best_miss:
			best_miss = absf(miss)
			best_turn = turn
		if signf(miss) != signf(previous) and absf(miss) < PI / 2.0 and absf(previous) < PI / 2.0:
			var low := turn - TAU / STEPS
			var high := turn
			var low_miss := previous
			for _j in _ROOT_ITERATIONS:
				var middle := (low + high) / 2.0
				var middle_miss: float = get_miss.call(middle)
				if signf(middle_miss) == signf(low_miss):
					low = middle
					low_miss = middle_miss
				else:
					high = middle
			var root_basis: Basis = get_basis.call((low + high) / 2.0)
			return root_basis
		previous = miss
	var best_basis: Basis = get_basis.call(best_turn)
	return best_basis



# *****************************************************************************
# checking the view

func _check(unmet: Array[Dictionary], key: String, wanted: Variant, measured: Dictionary
		) -> void:
	var measured_key := key.get_slice(".", key.get_slice_count(".") - 1)
	var got: Variant = measured.get(measured_key)
	if got == null:
		_add_unmet(unmet, key, wanted, null)
		return
	if typeof(wanted) != TYPE_FLOAT and typeof(wanted) != TYPE_INT:
		if str(wanted) != str(got):
			_add_unmet(unmet, key, wanted, got)
		return
	if typeof(got) != TYPE_FLOAT and typeof(got) != TYPE_INT:
		_add_unmet(unmet, key, wanted, got)
		return
	var wanted_number: float = wanted
	var got_number: float = got
	var miss := absf(got_number - wanted_number)
	var tolerance := _ANGLE_TOLERANCE
	match measured_key:
		"x", "y":
			tolerance = _PLACE_TOLERANCE
		"view_fraction", "lit_fraction":
			tolerance = _SHARE_TOLERANCE
		"radii", "distance_km", "angular_diameter_deg":
			tolerance = _RELATIVE_TOLERANCE * absf(wanted_number)
		"altitude_km":
			var distance_km: float = measured.get("distance_km", absf(wanted_number))
			tolerance = _RELATIVE_TOLERANCE * distance_km
		"field_of_view_deg", "focal_length_mm":
			tolerance = _LENS_TOLERANCE
		"longitude_deg", "heading_deg", "north_deg", "lit_from_deg", "tilt_deg":
			miss = absf(rad_to_deg(angle_difference(deg_to_rad(wanted_number),
					deg_to_rad(got_number))))
	if miss > tolerance:
		_add_unmet(unmet, key, wanted, got)


# A body asleep until the camera nears it isn't drawn, and so isn't measured:
# its entry as IVFraming would give it, from where the camera comes to rest.
func _get_unseen_entry(body: IVBody) -> Dictionary:
	var pose := _camera.get_resting_pose()
	var direction := (_target.get_offset_to(body) - pose.origin).normalized()
	var camera_space := direction * pose.basis.orthonormalized()
	var entry := {"name": String(body.name)}
	if camera_space.z >= 0.0:
		return entry
	var place := Vector2(camera_space.x, camera_space.y) / (-camera_space.z * _half_frame)
	entry["x"] = snappedf(place.x, 0.0001)
	entry["y"] = snappedf(place.y, 0.0001)
	entry["zone"] = IVFraming.get_zone(place)
	if !is_nan(_horizon_y):
		var up := pose.origin.normalized()
		var dip := acos(clampf(_radius / pose.origin.length(), -1.0, 1.0))
		var elevation := asin(clampf(direction.dot(up), -1.0, 1.0)) + dip
		entry["elevation_deg"] = snappedf(rad_to_deg(elevation), 0.01)
	return entry


func _add_unmet(unmet: Array[Dictionary], key: String, wanted: Variant, got: Variant,
		why := "") -> void:
	var entry := {"key": key, "wanted": wanted}
	if got != null:
		entry["got"] = got
	if !why:
		why = _reasons.get(key, "")
	if !why: # one set for the whole body
		why = _reasons.get(key.get_slice(".", 0) + "." + key.get_slice(".", 1), "")
	if why:
		entry["why"] = why
	unmet.append(entry)



# A body the request places, other than the target.
class Placement:
	var body: IVBody
	var key: String # "bodies.<name>"
	var offset: Vector3 # from the target's center
	var point := Vector2(NAN, NAN) # where in the view
	var is_placed := false # its place asked, not a default
	var elevation_deg := NAN # above the horizon, asked


# A circle of the camera's directions from the target, or a half of one, that
# meet a request: [member residual] is zero on it and [member samplers] trace it.
class Constraint:
	var key: String
	var residual: Callable # (direction: Vector3) -> float
	var samplers: Array[Callable] = [] # (t: float, 0 to 1) -> Vector3
