# framing.gd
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
class_name IVFraming
extends RefCounted

## What a camera shows: where each body lies in the frame, how much of it is
## lit and from which side, where the camera target's horizon crosses the
## frame, and where the camera is and looks.
##
## [method measure] returns it as data, in the terms a request for a view uses
## ("Earth in the upper right, above the Moon's horizon"), and
## [method IVViewManager.get_view_framing] describes it key by key. Use it to say
## what is on screen, or to check a view without a screenshot. See
## [i]Framing[/i] in VISUAL_MODEL.md.

## Where in the frame a point lies, by thirds of the frame's width and height:
## [code]ZONES[(row + 1) * 3 + column + 1][/code], with row and column each -1,
## 0 or 1 from the lower left.
const ZONES: Array[String] = [
	"lower_left", "bottom", "lower_right",
	"left", "center", "right",
	"upper_left", "top", "upper_right",
]
## Directions on screen, counterclockwise from the right in steps of 45°.
const DIRECTIONS: Array[String] = [
	"right", "upper_right", "top", "upper_left",
	"left", "lower_left", "bottom", "lower_right",
]

const KM := IVUnits.KM

const _LARGE_DISC := 0.04 # share of the frame's height from which a disc is sampled
const _FRAME_ROWS := 27 # of the grid of samples over the frame
const _DISC_SAMPLES := 48 # a side of the grid over a disc wholly in the frame


var _camera: Camera3D
var _target: IVBody # with one, positions are from its center
var _basis: Basis
var _origin: Vector3 # the camera's
var _near: float # the near plane's distance
var _half_frame: Vector2 # half the frame's width and height, one unit in front of the camera
var _discs: Array[Disc] = [] # bodies in view, largest first
var _n_samples := 0
var _horizon_body: IVBody
var _horizon_up := Vector3.ZERO # from the horizon body's center through the camera
var _horizon_dip := 0.0
var _is_camera_view := false # the camera is at the pose, so its exposure is the view's
var _exposure_manager: IVExposureManager # with physical light, for the camera's view only
var _exposure_ev := 0.0



## Returns what [param camera] shows, as [method IVViewManager.get_view_framing]
## describes it, listing up to [param max_bodies] bodies.
static func measure(camera: Camera3D, max_bodies := 12) -> Dictionary:
	var target: IVBody
	if camera is IVCamera:
		var ivcamera: IVCamera = camera
		if ivcamera.target is IVBody:
			target = ivcamera.target
	var pose := camera.global_transform
	if target:
		pose.origin -= target.global_position
	var framing := IVFraming.new(camera, target, pose)
	framing._is_camera_view = true
	return framing._get_framing(max_bodies)


## As [method measure], but with [param camera] at [param pose], relative to
## [param target] as [method IVCamera.view_to_pose] returns one: where a move
## ends ([method IVCamera.get_resting_pose]), or any pose at a body. Bodies are
## where they are now, placed at orbit precision, so a pose far from where the
## camera is now measures as well as one near it.
static func measure_at(camera: Camera3D, target: IVBody, pose: Transform3D, max_bodies := 12
		) -> Dictionary:
	var framing := IVFraming.new(camera, target, pose)
	if camera is IVCamera: # its near plane there, not here
		framing._near = IVCamera.NEAR_MULTIPLIER * pose.origin.length()
	framing._is_camera_view = _is_camera_at(camera, target, pose)
	return framing._get_framing(max_bodies)


## Returns half the width and height of [param camera]'s frame one unit in front
## of it, the tangents of half its fields of view; with [param field_of_view] in
## degrees in place of its own.
static func get_half_frame(camera: Camera3D, field_of_view := NAN) -> Vector2:
	if is_nan(field_of_view):
		field_of_view = camera.fov
	var viewport_size := camera.get_viewport().get_visible_rect().size
	var aspect := viewport_size.x / viewport_size.y
	var tan_half_fov := tan(deg_to_rad(field_of_view) / 2.0)
	if camera.keep_aspect == Camera3D.KEEP_WIDTH:
		return Vector2(tan_half_fov, tan_half_fov / aspect)
	return Vector2(tan_half_fov * aspect, tan_half_fov)


## Returns [code]Vector2(view_fraction, lit_fraction)[/code] of a sphere alone in
## the view, as [method measure] reckons them for a body: the share of the frame
## it covers and the sunlit share of that part. [param center] is from the
## camera and [param star_direction] a unit direction from the sphere to its star,
## both in camera space; without a star (zero), lit_fraction is NAN.
## [param half_frame] is as [method get_half_frame] returns it.
static func get_disc_shares(half_frame: Vector2, center: Vector3, radius: float,
		star_direction: Vector3) -> Vector2:
	var distance := center.length()
	var axis := center / distance
	var angular_radius := asin(minf(radius / distance, 1.0))
	var has_star := star_direction != Vector3.ZERO
	if angular_radius < _LARGE_DISC * atan(half_frame.y):
		var view_fraction := PI * tan(angular_radius) ** 2 / (4.0 * half_frame.x * half_frame.y)
		var lit_fraction := NAN
		if has_star:
			lit_fraction = (1.0 + cos(star_direction.angle_to(-axis))) / 2.0
		return Vector2(minf(view_fraction, 1.0), lit_fraction)
	var cos_radius := cos(angular_radius)
	var n_columns := maxi(roundi(_FRAME_ROWS * half_frame.x / half_frame.y), 1)
	var n_covered := 0
	var n_lit := 0
	for column in n_columns:
		var x := (2.0 * column + 1.0) / n_columns - 1.0
		for row in _FRAME_ROWS:
			var y := (2.0 * row + 1.0) / _FRAME_ROWS - 1.0
			var ray := Vector3(x * half_frame.x, y * half_frame.y, -1.0).normalized()
			if ray.dot(axis) <= cos_radius:
				continue
			n_covered += 1
			if has_star and _is_sunlit(ray, center, radius, star_direction):
				n_lit += 1
	var shares := Vector2(float(n_covered) / (n_columns * _FRAME_ROWS), NAN)
	if !has_star:
		return shares
	var is_wholly_in_frame := center.z < -radius
	for side: float in [-1.0, 1.0]:
		var edge_normals: Array[Vector3] = [Vector3(side, 0.0, half_frame.x),
				Vector3(0.0, side, half_frame.y)]
		for edge_normal in edge_normals:
			if edge_normal.normalized().dot(center) > -radius:
				is_wholly_in_frame = false
	if is_wholly_in_frame:
		shares.y = _get_disc_lit_share(axis, distance, radius, angular_radius, star_direction)
	elif n_covered:
		shares.y = float(n_lit) / n_covered
	return shares


## Returns the zone of [constant ZONES] that [param screen_position] lies in.
static func get_zone(screen_position: Vector2) -> String:
	return ZONES[(_get_third(screen_position.y) + 1) * 3 + _get_third(screen_position.x) + 1]


static func _get_third(coordinate: float) -> int:
	if coordinate < -1.0 / 3.0:
		return -1
	if coordinate > 1.0 / 3.0:
		return 1
	return 0


static func _get_direction(screen_angle: float) -> String:
	return DIRECTIONS[posmod(roundi(screen_angle / (PI / 4.0)), 8)]


static func _get_tracking(camera_flags: int) -> String:
	if camera_flags & IVCamera.CameraFlags.CAMERAFLAGS_TRACK_GROUND:
		return "ground"
	if camera_flags & IVCamera.CameraFlags.CAMERAFLAGS_TRACK_ORBIT:
		return "orbit"
	if camera_flags & IVCamera.CameraFlags.CAMERAFLAGS_TRACK_ECLIPTIC:
		return "ecliptic"
	return ""


# Whether the camera is at the pose and staying there: only then is its
# exposure the exposure of the view measured. Global positions are float32, so
# "at" is within a small share of the distance.
static func _is_camera_at(camera: Camera3D, target: IVBody, pose: Transform3D) -> bool:
	const SAME_PLACE := 1e-3 # of the distance from the target
	const SAME_LOOK := 0.9999 # cosine
	if camera is IVCamera:
		var ivcamera: IVCamera = camera
		if ivcamera.is_moving:
			return false
	var origin := camera.global_position
	if target:
		origin -= target.global_position
	if origin.distance_to(pose.origin) > SAME_PLACE * pose.origin.length():
		return false
	return camera.global_basis.z.dot(pose.basis.z.normalized()) > SAME_LOOK


# Values of t where a camera-space ray grazes the cone of rays at angle
# acos(sqrt(cos_squared)) around unit direction center. The ray is (fixed, t, -1)
# or (t, fixed, -1), with center_fixed and center_free center's components along
# its fixed and its free coordinate.
static func _get_limb_crossings(fixed: float, center_fixed: float, center_free: float,
		center_z: float, cos_squared: float) -> Array[float]:
	var along := fixed * center_fixed - center_z # ray · center, less t * center_free
	var a := center_free * center_free - cos_squared
	var b := 2.0 * along * center_free
	var c := along * along - cos_squared * (fixed * fixed + 1.0)
	var roots: Array[float] = []
	if absf(a) > 1e-12:
		var discriminant := b * b - 4.0 * a * c
		if discriminant >= 0.0:
			var root := sqrt(discriminant)
			roots.append((-b - root) / (2.0 * a))
			roots.append((-b + root) / (2.0 * a))
	elif absf(b) > 1e-12:
		roots.append(-c / b)
	# Squaring admits the mirror cone, which opens away from the body.
	var crossings: Array[float] = []
	for t in roots:
		if along + t * center_free > 0.0:
			crossings.append(t)
	return crossings



func _init(camera: Camera3D, target: IVBody, pose: Transform3D) -> void:
	_camera = camera
	_target = target
	_basis = pose.basis.orthonormalized()
	_origin = pose.origin
	_near = camera.near
	_half_frame = get_half_frame(camera)



func _get_framing(max_bodies: int) -> Dictionary:
	var ivcamera: IVCamera
	if _camera is IVCamera:
		ivcamera = _camera
	var target := _target
	if _is_camera_view and IVExposureManager.physical_active:
		_exposure_manager = IVGlobal.program.get(&"ExposureManager")
		if _exposure_manager:
			_exposure_ev = _exposure_manager.get_exposure_ev()
	_collect_discs()
	_find_hidden_discs()
	var horizon := _get_horizon(target)
	_sample_coverage()
	var bodies: Array[Dictionary] = []
	var n_more := 0
	for disc in _discs:
		if disc.is_hidden:
			continue
		if bodies.size() < max_bodies:
			bodies.append(_get_body_entry(disc))
		else:
			n_more += 1
	var framing := {"camera": _get_camera_entry(ivcamera, target)}
	if horizon:
		framing["horizon"] = horizon
	framing["bodies"] = bodies
	if n_more:
		framing["more"] = n_more
	var star := _get_star(target)
	if star:
		framing["sun"] = _get_sun_entry(star, target)
	return framing


# From the target's center at orbit precision, or without a target, global.
func _get_position(body: IVBody) -> Vector3:
	if _target:
		return _target.get_offset_to(body)
	return body.global_position


# Where a camera-space direction in front of the camera falls in the frame.
func _get_screen_position(camera_space: Vector3) -> Vector2:
	return Vector2(camera_space.x, camera_space.y) / (-camera_space.z * _half_frame)


# The view's near plane and edges, facing out. Not its far plane: farwarp draws
# bodies beyond it.
func _get_frustum_planes() -> Array[Plane]:
	var planes: Array[Plane] = [Plane(_basis.z, _origin - _basis.z * _near)]
	for side: float in [-1.0, 1.0]:
		planes.append(Plane(_basis * Vector3(side, 0.0, _half_frame.x).normalized(), _origin))
		planes.append(Plane(_basis * Vector3(0.0, side, _half_frame.y).normalized(), _origin))
	return planes


func _collect_discs() -> void:
	var planes := _get_frustum_planes()
	for body: IVBody in IVBody.bodies.values():
		if !body.is_visible_in_tree(): # not drawn: asleep, or outside its lifespan
			continue
		var center := _get_position(body)
		var is_outside := false
		var is_wholly_inside := true
		for plane in planes:
			var plane_distance := plane.distance_to(center)
			if plane_distance > body.mean_radius:
				is_outside = true
				break
			if plane_distance > -body.mean_radius:
				is_wholly_inside = false
		if is_outside:
			continue
		var offset := center - _origin
		if offset.is_zero_approx():
			continue
		var disc := Disc.new(body, offset, _basis)
		disc.is_wholly_in_frame = is_wholly_inside
		_discs.append(disc)
	_discs.sort_custom(func(a: Disc, b: Disc) -> bool: return a.angular_radius > b.angular_radius)


func _find_hidden_discs() -> void:
	const MIN_OCCLUDER_RADIUS := 0.0005 # radians
	const MIN_OCCLUDER_RATIO := 0.1 # a disc this much smaller isn't said to hide another
	for disc in _discs:
		for occluder in _discs: # largest first
			if occluder.angular_radius < MIN_OCCLUDER_RADIUS:
				break
			if occluder.distance >= disc.distance:
				continue
			var separation := disc.direction.angle_to(occluder.direction)
			if separation + disc.angular_radius <= occluder.angular_radius:
				disc.is_hidden = true
				break
			if (!disc.partly_behind and separation < disc.angular_radius + occluder.angular_radius
					and occluder.angular_radius > MIN_OCCLUDER_RATIO * disc.angular_radius):
				disc.partly_behind = occluder.body


# A horizon is the limb of a disc taller than the frame, crossing the frame's
# edges once each way: one arc. A smaller disc cut by an edge is only partly in
# view, which its body entry says.
func _get_horizon(target: IVBody) -> Dictionary:
	const SIDES: Array[float] = [-1.0, 1.0]
	if !target or target.flags & IVBody.BodyFlags.BODYFLAGS_SPACECRAFT:
		return {}
	var radius := target.mean_radius
	var offset := _get_position(target) - _origin
	var distance := offset.length()
	if radius <= 0.0 or distance <= radius:
		return {}
	var limb_angle := asin(radius / distance)
	if limb_angle < atan(_half_frame.y):
		return {}
	var center := (offset / distance) * _basis
	var cos_squared := 1.0 - (radius / distance) ** 2
	var ends: Array[Vector2] = []
	for side in SIDES:
		for crossing in _get_limb_crossings(side * _half_frame.x, center.x, center.y, center.z,
				cos_squared):
			var y := crossing / _half_frame.y
			if absf(y) <= 1.0:
				ends.append(Vector2(side, y))
		for crossing in _get_limb_crossings(side * _half_frame.y, center.y, center.x, center.z,
				cos_squared):
			var x := crossing / _half_frame.x
			if absf(x) < 1.0: # a corner is on a vertical edge too
				ends.append(Vector2(x, side))
	if ends.size() != 2:
		return {}
	if ends[1].x < ends[0].x:
		ends.reverse()
	var center_ys: Array[float] = []
	for crossing in _get_limb_crossings(0.0, center.x, center.y, center.z, cos_squared):
		var y := crossing / _half_frame.y
		if absf(y) <= 1.0:
			center_ys.append(y)
	_horizon_body = target
	_horizon_up = -offset / distance
	_horizon_dip = acos(radius / distance)
	# The limb is symmetric about the screen line of the local vertical, so its
	# tilt there is the camera's roll from level, whatever the curve does where
	# the frame cuts it.
	var screen_up := _horizon_up * _basis
	var horizon := {
		"body": String(target.name),
		"tilt_deg": snappedf(rad_to_deg(atan2(-screen_up.x, screen_up.y)), 0.01),
		"ends": ends,
		"body_side": _get_direction(atan2(-screen_up.y, -screen_up.x)),
		"dip_deg": snappedf(rad_to_deg(_horizon_dip), 0.01),
	}
	if center_ys.size() == 1:
		horizon["y"] = snappedf(center_ys[0], 0.0001)
		horizon["zone"] = get_zone(Vector2(0.0, center_ys[0]))
	else:
		horizon["zone"] = get_zone((ends[0] + ends[1]) / 2.0)
	return horizon


# Large discs are sampled on a grid over the frame for the share of it they
# cover, nearest first, where that part lies and how much of it is sunlit: a
# body filling the bottom of the frame has its center far below it, and the part
# in view may be all night side while most of its disc is day.
func _sample_coverage() -> void:
	var min_angular_radius := _LARGE_DISC * atan(_half_frame.y)
	var sampled_discs: Array[Disc] = []
	for disc in _discs:
		if disc.is_hidden:
			continue
		if disc.angular_radius >= min_angular_radius or disc.body == _horizon_body:
			disc.is_sampled = true
			sampled_discs.append(disc)
	if !sampled_discs:
		return
	sampled_discs.sort_custom(func(a: Disc, b: Disc) -> bool: return a.distance < b.distance)
	var cos_radii: Array[float] = []
	var centers: Array[Vector3] = [] # camera space
	for disc in sampled_discs:
		cos_radii.append(cos(disc.angular_radius))
		centers.append(disc.camera_space * disc.distance)
	var n_columns := maxi(roundi(_FRAME_ROWS * _half_frame.x / _half_frame.y), 1)
	_n_samples = n_columns * _FRAME_ROWS
	for column in n_columns:
		var x := (2.0 * column + 1.0) / n_columns - 1.0
		for row in _FRAME_ROWS:
			var y := (2.0 * row + 1.0) / _FRAME_ROWS - 1.0
			var ray := Vector3(x * _half_frame.x, y * _half_frame.y, -1.0).normalized()
			for i in sampled_discs.size():
				var disc := sampled_discs[i]
				if ray.dot(disc.camera_space) <= cos_radii[i]:
					continue
				disc.covered_samples += 1
				disc.covered_sum += Vector2(x, y)
				var star_direction := disc.star_direction
				if (star_direction != Vector3.ZERO
						and _is_sunlit(ray, centers[i], disc.body.mean_radius, star_direction)):
					disc.lit_samples += 1
				break


# The sunlit share of a disc wholly in the frame, on a grid over the disc itself:
# the frame's grid is too coarse for a thin crescent. Camera space.
static func _get_disc_lit_share(axis: Vector3, distance: float, radius: float,
		angular_radius: float, star_direction: Vector3) -> float:
	var across := axis.cross(Vector3.UP if absf(axis.y) < 0.9 else Vector3.RIGHT).normalized()
	var along := axis.cross(across)
	var center := axis * distance
	var cos_radius := cos(angular_radius)
	var tan_radius := tan(angular_radius)
	var n_on_disc := 0
	var n_lit := 0
	for i in _DISC_SAMPLES:
		var a := ((2.0 * i + 1.0) / _DISC_SAMPLES - 1.0) * tan_radius
		for j in _DISC_SAMPLES:
			var b := ((2.0 * j + 1.0) / _DISC_SAMPLES - 1.0) * tan_radius
			var ray := (axis + across * a + along * b).normalized()
			if ray.dot(axis) <= cos_radius:
				continue
			n_on_disc += 1
			if _is_sunlit(ray, center, radius, star_direction):
				n_lit += 1
	return float(n_lit) / n_on_disc if n_on_disc else 0.0


# Whether the near side of a sphere at camera-space [param center], where
# [param ray] meets it, faces the star. Shadows cast by other bodies don't count.
static func _is_sunlit(ray: Vector3, center: Vector3, radius: float, star_direction: Vector3
		) -> bool:
	var along := ray.dot(center)
	var depth := sqrt(maxf(along * along - center.length_squared() + radius * radius, 0.0))
	var outward := ray * (along - depth) - center
	return outward.dot(star_direction) > 0.0


func _get_body_entry(disc: Disc) -> Dictionary:
	var body := disc.body
	var entry := {"name": String(body.name)}
	var place := Vector2(NAN, NAN)
	if disc.camera_space.z < 0.0:
		place = _get_screen_position(disc.camera_space)
		entry["x"] = snappedf(place.x, 0.0001)
		entry["y"] = snappedf(place.y, 0.0001)
	entry["in_frame"] = absf(place.x) <= 1.0 and absf(place.y) <= 1.0
	var view_fraction := PI * tan(disc.angular_radius) ** 2 / (4.0 * _half_frame.x * _half_frame.y)
	if disc.is_sampled:
		view_fraction = float(disc.covered_samples) / _n_samples
		if disc.covered_samples:
			place = disc.covered_sum / disc.covered_samples
	if place.is_finite():
		entry["zone"] = get_zone(place)
	entry["view_fraction"] = snappedf(minf(view_fraction, 1.0), 0.0001)
	entry["angular_diameter_deg"] = snappedf(rad_to_deg(2.0 * disc.angular_radius), 0.001)
	entry["distance_km"] = snappedf(disc.distance / KM, 0.1)
	_add_lighting(entry, disc)
	if _exposure_manager:
		_add_overexposure(entry, body)
	if _horizon_body and body != _horizon_body:
		var elevation := asin(clampf(disc.direction.dot(_horizon_up), -1.0, 1.0)) + _horizon_dip
		entry["elevation_deg"] = snappedf(rad_to_deg(elevation), 0.01)
	if disc.partly_behind:
		entry["partly_behind"] = String(disc.partly_behind.name)
	return entry


func _add_lighting(entry: Dictionary, disc: Disc) -> void:
	var star := disc.body.star
	if !star or star == disc.body:
		return
	var to_star := disc.body.get_offset_to(star).normalized()
	# The phase angle's share holds for a distant disc only: close by, the camera
	# sees less than a hemisphere, which thins a crescent.
	var lit_fraction := (1.0 + cos(to_star.angle_to(-disc.direction))) / 2.0
	if disc.is_sampled and disc.is_wholly_in_frame:
		lit_fraction = _get_disc_lit_share(disc.camera_space, disc.distance, disc.body.mean_radius,
				disc.angular_radius, disc.star_direction)
	elif disc.is_sampled and disc.covered_samples:
		lit_fraction = float(disc.lit_samples) / disc.covered_samples
	entry["lit_fraction"] = snappedf(lit_fraction, 0.001)
	var sunward := (to_star - disc.direction * to_star.dot(disc.direction)) * _basis
	if Vector2(sunward.x, sunward.y).length() < 0.001:
		return # the star on the line of sight: lit wholly or not at all
	var screen_angle := atan2(sunward.y, sunward.x)
	entry["lit_from"] = _get_direction(screen_angle)
	entry["lit_from_deg"] = snappedf(rad_to_deg(screen_angle), 0.1)


func _add_overexposure(entry: Dictionary, body: IVBody) -> void:
	var lit_fraction: float = entry.get("lit_fraction", 1.0) # a star's disc shines whole
	if lit_fraction <= 0.0:
		return
	var body_ev := _exposure_manager.get_body_exposure_ev(body)
	if !is_nan(body_ev):
		entry["overexposure_ev"] = snappedf(_exposure_ev - body_ev, 0.1)


func _get_camera_entry(ivcamera: IVCamera, target: IVBody) -> Dictionary:
	var entry := {}
	if target:
		entry["target"] = String(target.name)
	elif ivcamera and ivcamera.target:
		entry["target"] = String(ivcamera.target.name)
	if ivcamera:
		entry["tracking"] = _get_tracking(ivcamera.flags)
		entry["up_locked"] = bool(ivcamera.flags & IVCamera.CameraFlags.CAMERAFLAGS_UP_LOCKED)
	if target:
		var offset := _origin - _get_position(target)
		var forward := -_basis.z
		entry["distance_km"] = snappedf(offset.length() / KM, 0.1)
		entry["off_target_deg"] = snappedf(rad_to_deg(forward.angle_to(-offset)), 0.01)
		_add_ground_position(entry, target, offset)
	entry["field_of_view_deg"] = snappedf(_camera.fov, 0.01)
	entry["focal_length_mm"] = snappedf(IVMath.get_focal_length_from_fov(_camera.fov), 0.1)
	entry["aspect"] = snappedf(_half_frame.x / _half_frame.y, 0.001)
	if _exposure_manager:
		entry["exposure_ev"] = snappedf(_exposure_ev, 0.01)
		entry["exposure_auto"] = _exposure_manager.auto
		entry["exposure_adjustment_ev"] = _exposure_manager.exposure_adjustment_ev
	return entry


# Where the camera is over the ground of [param target], a body with a surface,
# and how it looks relative to that ground.
func _add_ground_position(entry: Dictionary, target: IVBody, offset: Vector3) -> void:
	var radius := target.mean_radius
	if radius <= 0.0 or target.flags & IVBody.BodyFlags.BODYFLAGS_SPACECRAFT:
		return
	var distance := offset.length()
	var up := offset / distance
	var forward := -_basis.z
	var ground_basis := target.get_camera_ground_basis()
	var spherical := IVMath.get_rotated_spherical3(offset, ground_basis)
	entry["altitude_km"] = snappedf((distance - radius) / KM, 0.1)
	entry["radii"] = snappedf(distance / radius, 0.001)
	entry["latitude_deg"] = snappedf(rad_to_deg(spherical.y), 0.01)
	entry["longitude_deg"] = snappedf(rad_to_deg(wrapf(spherical.x, -PI, PI)), 0.01)
	entry["pitch_deg"] = snappedf(rad_to_deg(asin(clampf(forward.dot(up), -1.0, 1.0))), 0.01)
	var north_axis := ground_basis.z
	var east := north_axis.cross(up)
	var level_forward := forward - up * forward.dot(up)
	# Over a pole, or looking straight down or up, the look has no heading.
	if east.length() > 0.001 and level_forward.length() > 0.001:
		east = east.normalized()
		var north := up.cross(east)
		var heading := fposmod(atan2(level_forward.dot(east), level_forward.dot(north)), TAU)
		entry["heading_deg"] = snappedf(rad_to_deg(heading), 0.01)
	var screen_north := north_axis * _basis
	if Vector2(screen_north.x, screen_north.y).length() > 0.1: # not looking along the axis
		entry["north_deg"] = snappedf(rad_to_deg(atan2(-screen_north.x, screen_north.y)), 0.1)
	var star := target.star
	if star and star != target:
		var to_star := target.get_offset_to(star).normalized()
		var sun_elevation := asin(clampf(to_star.dot(up), -1.0, 1.0))
		entry["sun_elevation_deg"] = snappedf(rad_to_deg(sun_elevation), 0.01)


func _get_star(target: IVBody) -> IVBody:
	if target:
		if target.flags & IVBody.BodyFlags.BODYFLAGS_STAR:
			return target
		if target.star:
			return target.star
	for body: IVBody in IVBody.top_bodies.values():
		if body.flags & IVBody.BodyFlags.BODYFLAGS_STAR:
			return body
	return null


func _get_sun_entry(star: IVBody, target: IVBody) -> Dictionary:
	const HIDDEN := 0.005
	const UNSHADOWED := 0.995
	var offset := _get_position(star) - _origin
	var distance := offset.length()
	var direction := offset / distance
	var camera_space := direction * _basis
	var entry := {"name": String(star.name), "behind_camera": camera_space.z >= 0.0}
	var is_in_frame := false
	if camera_space.z < 0.0:
		var place := _get_screen_position(camera_space)
		entry["x"] = snappedf(place.x, 0.0001)
		entry["y"] = snappedf(place.y, 0.0001)
		is_in_frame = absf(place.x) <= 1.0 and absf(place.y) <= 1.0
		if is_in_frame:
			entry["zone"] = get_zone(place)
	entry["in_frame"] = is_in_frame
	if Vector2(camera_space.x, camera_space.y).length() > 0.001:
		entry["toward"] = _get_direction(atan2(camera_space.y, camera_space.x))

	# Occluding spheroids are reckoned as the analytic shadows reckon them, so
	# that a flattened planet hides the Sun where the lighting says it does.
	# Ring shadow is the occlusion manager's alone: what it removes beyond the
	# spheroids is the rings'.
	var sun_angular_radius := star.mean_radius / distance
	var spheroids_fraction := 1.0
	var least_fraction := 1.0
	var occluder: IVBody
	for body: IVBody in IVBody.bodies.values():
		if body == star or body.mean_radius <= 0.0 or !body.is_visible_in_tree():
			continue
		var body_position := _get_position(body)
		var body_offset := body_position - _origin
		var body_distance := body_offset.length()
		var equatorial_radius := body.get_equatorial_radius()
		if body_distance >= distance or body_distance <= equatorial_radius:
			continue
		var reach := asin(equatorial_radius / body_distance) + sun_angular_radius
		if direction.angle_to(body_offset / body_distance) >= reach:
			continue
		var fraction := IVSunOcclusionManager.get_spheroid_occlusion_fraction(_origin, direction,
				sun_angular_radius, body_position, body.get_north_axis(), equatorial_radius,
				body.get_polar_radius())
		spheroids_fraction *= fraction
		if fraction < least_fraction:
			least_fraction = fraction
			occluder = body
	var lighting_fraction := 1.0
	var occlusion_manager: IVSunOcclusionManager = IVGlobal.program.get(&"SunOcclusionManager")
	if occlusion_manager:
		# It reckons from global positions; the star's own is current.
		var global_origin := star.global_position + _origin - _get_position(star)
		lighting_fraction = occlusion_manager.get_sun_visible_fraction(global_origin)
	entry["visible_fraction"] = snappedf(minf(spheroids_fraction, lighting_fraction), 0.001)
	if least_fraction < HIDDEN:
		entry["hidden_by"] = String(occluder.name)
	elif least_fraction < UNSHADOWED:
		entry["partly_behind"] = String(occluder.name)
	var star_orbiter: IVBody
	if target:
		star_orbiter = target.star_orbiter
	if star_orbiter and star_orbiter.has_rings() and lighting_fraction < spheroids_fraction - 0.01:
		entry["rings_of"] = String(star_orbiter.name)
	return entry



# A body in view, as the camera sees it.
class Disc:
	var body: IVBody
	var offset: Vector3 # from the camera
	var distance: float
	var direction: Vector3 # unit, from the camera
	var camera_space: Vector3 # direction in camera space: x right, y up, z back
	var angular_radius: float
	var star_direction := Vector3.ZERO # camera space, from the body; zero without a star
	var is_wholly_in_frame := false
	var is_hidden := false # wholly behind a nearer disc
	var partly_behind: IVBody
	var is_sampled := false
	var covered_samples := 0
	var covered_sum := Vector2.ZERO # of the screen positions of the samples it covers
	var lit_samples := 0 # of those covered, where its surface faces its star

	func _init(body_: IVBody, offset_: Vector3, camera_basis: Basis) -> void:
		body = body_
		offset = offset_
		distance = offset.length()
		direction = offset / distance
		camera_space = direction * camera_basis
		angular_radius = PI / 2.0
		if distance > body.mean_radius:
			angular_radius = asin(body.mean_radius / distance)
		var star := body.star
		if star and star != body:
			star_direction = body.get_offset_to(star).normalized() * camera_basis
