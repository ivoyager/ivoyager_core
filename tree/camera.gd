# camera.gd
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
class_name IVCamera
extends Camera3D

## I, Voyager's default camera.
##
## This camera can have any Node3D as target. To do so, is uses method duck
## typing. These methods are used if they exist in the camera target Node3D:[br][br]
##
## get_camera_radius() -> float[br]
## get_camera_ground_basis() -> Basis[br]
## get_camera_orbit_basis() -> Basis[br]
## get_camera_lat_lon_type() -> IVQFormat.LatitudeLongitudeType[br][br]
##
## Camera framing uses a "perspective distance" system: the z component of
## [member view_position] is [b]not[/b] meters. Near the target it is scaled by
## the target's radius (so different-sized bodies show at a similar on-screen
## size); far away it blends toward an absolute distance. Because of this,
## callers should not hand-build [member view_position]. The normal way to frame
## the camera is to apply a named [IVView] via
## [method IVViewManager.set_table_view] (the surface the GUI view buttons use);
## a view carries a [member view_position] captured from the running camera.
## [method IVViewManager.set_view_framing] composes one from where bodies are to
## fall in the view, and [method pose_to_view] converts a pose to the view that
## holds it.


## Emitted at the start of a [method move_to] transition. [param to_node3d]
## becomes the new parent only after the move completes.
signal move_started(to_node3d: Node3D, is_camera_lock: bool) # to_node3d is not parent yet
## Emitted when the camera's distance to [member target] changes meaningfully
## (rate-limited for GUI use).
signal range_changed(camera_range: float)
## Emitted when the camera's latitude/longitude over [member target] changes.
signal latitude_longitude_changed(lat_long: Vector2, is_ecliptic: bool,
		lat_lon_type: IVQFormat.LatitudeLongitudeType)
## Emitted when [member is_camera_lock] toggles.
signal camera_lock_changed(is_camera_lock_: bool)
## Emitted when up-lock state changes; carries the up-lock bits of
## [member flags] and current [member disabled_flags].
signal up_lock_changed(flags: int, disabled_flags: int)
## Emitted when tracking state or [member disabled_flags] changes; carries the
## tracking bits of [member flags] and current [member disabled_flags].
signal tracking_changed(flags: int, disabled_flags: int)

enum CameraFlags {
	CAMERAFLAGS_UP_LOCKED = 1,
	CAMERAFLAGS_UP_UNLOCKED = 1 << 1,
	
	CAMERAFLAGS_TRACK_GROUND = 1 << 2,
	CAMERAFLAGS_TRACK_ORBIT = 1 << 3,
	CAMERAFLAGS_TRACK_ECLIPTIC = 1 << 4,
	CAMERAFLAGS_TRACK_GALACIC = 1 << 5, # not implemented yet
	CAMERAFLAGS_TRACK_SUPERGALACIC = 1 << 6, # not implemented yet
	
	# Bits 32-63 are safe to use in projects.
	
	# combo masks
	CAMERAFLAGS_UP_LOCKED_OR_UNLOCKED = 1 << 0 | 1 << 1,
	CAMERAFLAGS_ANY_TRACKING = 1 << 2 | 1 << 3 | 1 << 4 | 1 << 5 | 1 << 6,
}

## Tracking modes ruled out at the camera's current range. See
## [member force_ecliptic_range].
enum CameraDisabledFlags {
	CAMERADISABLEDFLAGS_TRACK_GROUND = 1 << 0,
	CAMERADISABLEDFLAGS_TRACK_ORBIT = 1 << 1,
	CAMERADISABLEDFLAGS_TRACK_ECLIPTIC = 1 << 2,
	CAMERADISABLEDFLAGS_TRACK_GALACIC = 1 << 3, # not implemented yet
	CAMERADISABLEDFLAGS_TRACK_SUPERGALACIC = 1 << 4, # not implemented yet
}

const IDENTITY_BASIS := Basis.IDENTITY
const ECLIPTIC_X := IDENTITY_BASIS.x # primary direction
const ECLIPTIC_Y := IDENTITY_BASIS.y
const ECLIPTIC_Z := IDENTITY_BASIS.z # ecliptic north
const NULL_VECTOR3 := Vector3(-INF, -INF, -INF)

const METER := IVUnits.METER
const KM := IVUnits.KM
const AU := IVUnits.AU

const DPRINT := false
const NEAR_MULTIPLIER := 0.1
const FAR_MULTIPLIER := 1e6 # see Note below
const POLE_LIMITER := PI / 2.1
const MIN_DIST_RADII_METERS := 1.2 * METER # really target radii; see 'perspective distance'

# Note: The near:far ratio is hard-capped at ~2^24 (~1.7e7) by float32 CPU math
# in the engine: Projection::get_projection_planes() extracts the far plane as
# (w row - z row), which catastrophically cancels when far/near exceeds the
# float32 mantissa. First loud failure (at NEAR_MULTIPLIER 0.1, FAR_MULTIPLIER
# 1e7) is RenderingLightCuller::create_frustum_points() erroring every frame,
# with garbage frustum points feeding directional shadow-caster culling.
# Verified in Godot 4.7-stable and 4.8-dev master (2026-07); the GPU depth
# buffer is NOT the limit (reversed-Z + float depth since 4.3). Historical
# ceilings (1e9 in Godot 3.2, then 1e6) were earlier symptoms of the same wall.
# Do not push the ratio past ~1e7. Objects beyond the far plane are kept
# renderable by farwarp compression instead (see IVFarwarpManager).

const PERSIST_MODE := IVGlobal.PERSIST_PROCEDURAL
const PERSIST_PROPERTIES: Array[StringName] = [
	&"name",
	&"fov",
	&"flags",
	&"is_camera_lock",
	&"target",
	&"perspective_radius",
	&"view_position",
	&"view_rotations",
	&"_transform",
]

const AUTOMATION_USER_METHODS: Array[StringName] = [
	&"set_focal_length",
	&"get_focal_length",
	&"set_field_of_view",
	&"change_camera_lock",
	&"set_up_lock",
]
const AUTOMATION_USER_PROPERTIES: Array[StringName] = [
	&"target",
	&"flags",
	&"is_camera_lock",
	&"fov",
]
const AUTOMATION_PROPERTIES: Array[StringName] = [
	&"disabled_flags",
	&"view_position",
	&"view_rotations",
	&"perspective_radius",
]


# public persisted - read only except project init
## Bitwise OR of [enum CameraFlags] selecting up-lock state and tracking mode.
var flags: int = CameraFlags.CAMERAFLAGS_UP_LOCKED | CameraFlags.CAMERAFLAGS_TRACK_ORBIT
## When true, selection changes from [IVSelectionManager] move the camera; when
## false, the camera stays at its current target until explicitly moved.
var is_camera_lock := true

# public persisted - read only!
## Node3D the camera is at, or moving toward. Not the actual parent during the
## first half of a transfer. Read-only.
var target: Node3D # Node3D we are at or going to (not parant during 1st half of transfer)

## "Perspective target radius" used in distance calculations. See class docs
## for the perspective-distance system.
var perspective_radius := KM
## Spherical view position relative to the current reference basis: x is right
## ascension (longitude), y is declination (latitude), z is "perspective
## distance" — radius-scaled near the target, blending to absolute distance when
## far (see class docs). Not meters; do not hand-build this. Set it by applying
## an [IVView], e.g. [method IVViewManager.set_table_view]. Read-only.
var view_position := Vector3(0.5, 2.5, 3.0) # spherical, relative to ref frame; r is 'perspective'
## Euler offsets applied after [code]looking_at(-origin, up)[/code]. Read-only.
var view_rotations := Vector3.ZERO # euler, relative to looking_at(-origin, 'up')

# public - project init vars
var origin_shifting := true # prevents "imprecision shakes" at large global_position
var ease_exponent := 5.0 # DEPRECATE: Make dynamic for distance / size
var gui_ecliptic_coordinates_dist := 1e6 * KM
var action_immediacy := 10.0 # how fast we use up the accumulators
var min_action := 0.002 # use all below this
var size_ratio_exponent := 0.9 # 0.0, none; 1.0 moves to same visual size
var perspective_close_radii := 500.0 # full perspective adjustment inside this
var perspective_far_dist := 1e9 * KM # no perspective adjustment outside this
var max_perspective_radii_meters := 1e9 * METER # really target radii; see 'perspective distance'
var min_perspective_radii_meters := 2.0 * METER # really target radii; see 'perspective distance'
## Beyond this distance from [member target] the camera tracks the ecliptic, with
## ground and orbit tracking disabled (see [member disabled_flags]); back within
## it, the camera returns to the tracking last selected. INF or <= 0.0 turns this
## off.
var force_ecliptic_range := 0.3 * AU

# public read-only
## The Node3D the camera is currently a child of. Read-only.
var parent: Node3D # actual Node3D parent at this time
## True while a [method move_to] transition is in progress. Read-only.
var is_moving := false
## Bitwise OR of [enum CameraDisabledFlags] indicating which tracking modes
## are not available at the current target/distance. Read-only.
var disabled_flags := 0 # CameraDisabledFlags


# private persisted
var _transform := Transform3D(Basis(), Vector3(0, 0, KM)) # working value

# private
var _universe: Node3D = IVGlobal.program.Universe
var _max_dist: float = IVCoreSettings.max_camera_distance
var _selected_track_flags := flags & CameraFlags.CAMERAFLAGS_ANY_TRACKING # unless disabled
var _reparent_watched_bodies: Array[IVBody] = [] # IVBody ancestors, camera's body first

# motions / rotations
var _motion_accumulator := Vector3.ZERO
var _rotation_accumulator := Vector3.ZERO
var _scheduled_motion := Vector3.ZERO # all of the input spread over time, fed or not
var _scheduled_rotation := Vector3.ZERO
var _schedule_duration := 0.0 # 0.0 with nothing scheduled
var _schedule_time := 0.0

# move
var _move_time: float
var _is_interupted_move := false
var _reference_basis: Basis
var _to_node3d: Node3D # redundant with new "target"
var _pivot_node3d: Node3D
var _from_node3d: Node3D
var _from_flags := flags
var _from_perspective_radius := KM
var _from_view_position := Vector3(0, 0, 3)
var _from_view_rotations := Vector3.ZERO

# gui signalling
var _gui_range := NAN
var _gui_latitude_longitude := Vector2(NAN, NAN)

# settings
var _transfer_time: float = IVSettingsManager.get_setting(&"camera_transfer_time")



# virtual functions

func _ready() -> void:
	name = &"IVCamera"
	IVStateManager.system_tree_ready.connect(_on_system_tree_ready, CONNECT_ONE_SHOT)
	IVStateManager.simulator_started.connect(_on_simulator_started, CONNECT_ONE_SHOT)
	IVStateManager.about_to_free_procedural_nodes.connect(_clear_procedural, CONNECT_ONE_SHOT)
	IVGlobal.ui_dirty.connect(_on_ui_dirty)
	IVSettingsManager.changed.connect(_settings_listener)
	transform = _transform
	if not IVStateManager.loaded_game:
		fov = IVCoreSettings.start_camera_fov
	IVGlobal.current_camera_changed.emit(self)
	#process_priority = 1
	set_process(false) # don't process until sim started
	
	#process_mode = PROCESS_MODE_ALWAYS


func _process(delta: float) -> void:
	delta /= Engine.time_scale
	
	# We process our working '_transform', then update here.
	_reference_basis = _get_reference_basis(target, flags)
	if _schedule_duration:
		_feed_schedule(delta)
	if _motion_accumulator or _rotation_accumulator:
		_process_input(delta)
	if is_moving:
		_process_move_to(delta)
	else:
		_transform = _get_view_transform(view_position, view_rotations, _reference_basis,
				perspective_radius)
	if origin_shifting:
		# Camera will be at global translation (0,0,0) after this step.
		# The -= operator works because current Universe position is part
		# of Camera.global_position, so we are removing old shift at the
		# same time we add our new shift.
		_universe.position -= global_position
	transform = _transform
	
	# Zooming across force_ecliptic_range. A move interrupted here departs from
	# this frame's pose, so the pose must be final.
	if _get_disabled_flags(view_position.z, perspective_radius) != disabled_flags:
		move_to(null)
	
	_signal_range_latitude_longitude()
	
	# We set our visual range based on current parent range. The near:far ratio
	# is capped at ~2^24 (see Note above), so distant objects necessarily fall
	# beyond the far plane when zoomed in to small objects; farwarp compression
	# re-renders them inside it (see IVFarwarpManager).
	var dist := position.length()
	near = dist * NEAR_MULTIPLIER
	far = dist * FAR_MULTIPLIER


# public functions

## Moves the camera around [member target] and in or out, as held keys and drags
## do: x and y in radians (longitude and latitude while up is locked, else turns
## about the camera's own up and right axes), z the natural log of the factor
## its distance changes by. With [param duration], the motion is spread over
## that many seconds, easing in and out. Either way the camera applies it over a
## few frames; [method get_resting_view] tells where it ends.
func add_motion(motion_amount: Vector3, duration := 0.0) -> void:
	if duration > 0.0:
		_schedule_input(motion_amount, Vector3.ZERO, duration)
		return
	_motion_accumulator += motion_amount


## Turns the camera in place by [param rotation_amount], as held keys and drags
## do, in radians: x pitch, y yaw, z roll. Roll is lost while up is locked. With
## [param duration], the rotation is spread over that many seconds, as with
## [method add_motion].
func add_rotation(rotation_amount: Vector3, duration := 0.0) -> void:
	if duration > 0.0:
		_schedule_input(Vector3.ZERO, rotation_amount, duration)
		return
	_rotation_accumulator += rotation_amount


## Returns [code][view_position, view_rotations][/code] where the camera comes to
## rest: at the end of its move, if moving, after the motion and rotation added
## to it so far.
func get_resting_view() -> Array[Vector3]:
	const STEP := PI / 720.0
	var unfed := 1.0 - _get_schedule_progress()
	var motion := _motion_accumulator + _scheduled_motion * unfed
	var rotation_ := _rotation_accumulator + _scheduled_rotation * unfed
	var is_up_locked := bool(flags & CameraFlags.CAMERAFLAGS_UP_LOCKED)
	if is_up_locked:
		rotation_.z = 0.0
	var view: Array[Vector3] = [view_position, view_rotations]
	if !motion and !rotation_:
		return view
	# The camera takes input a little each frame, and turns on more than one axis
	# depend on their order.
	var sizes := rotation_.abs().max(Vector3(absf(motion.x), absf(motion.y), 0.0))
	var n_steps := clampi(ceili(maxf(maxf(sizes.x, sizes.y), sizes.z) / STEP), 1, 1440)
	var reference_basis := _get_reference_basis(target, flags)
	for i in n_steps:
		view = _get_view_with_input(view[0], view[1], reference_basis, perspective_radius,
				is_up_locked, motion / n_steps, rotation_ / n_steps)
	return view


## Returns the pose where the camera comes to rest (see
## [method get_resting_view]), relative to [member target] as
## [method view_to_pose] returns one.
func get_resting_pose() -> Transform3D:
	var view := get_resting_view()
	return _get_view_transform(view[0], view[1], _get_reference_basis(target, flags),
			perspective_radius)


## Returns [code][view_position, view_rotations][/code] that put the camera at
## [param pose], a transform relative to [param to_node3d] (the camera's own
## transform while [param to_node3d] is its parent), in the frame that
## [param camera_flags] track: what [method move_to] takes to pose it there. Its
## distance is limited as [method move_to] limits it ([method get_min_distance]).
## A pose rolled from that frame's north holds only while up is unlocked.
func pose_to_view(to_node3d: Node3D, camera_flags: int, pose: Transform3D) -> Array[Vector3]:
	var reference_basis := _get_reference_basis(to_node3d, camera_flags)
	var view_position_ := _get_view_position(pose.origin, reference_basis,
			_get_node3d_camera_radius(to_node3d))
	var view_rotations_ := _get_view_rotations(pose.basis, pose.origin, view_position_.x,
			reference_basis)
	return [view_position_, view_rotations_]


## Returns the pose, relative to [param to_node3d], at which
## [param view_position_] and [param view_rotations_] put the camera in the frame
## that [param camera_flags] track: the inverse of [method pose_to_view].
func view_to_pose(to_node3d: Node3D, camera_flags: int, view_position_: Vector3,
		view_rotations_: Vector3) -> Transform3D:
	var reference_basis := _get_reference_basis(to_node3d, camera_flags)
	return _get_view_transform(view_position_, view_rotations_, reference_basis,
			_get_node3d_camera_radius(to_node3d))


## Returns the closest the camera comes to [param to_node3d]'s center, in sim
## units: 1.2 times its camera radius.
func get_min_distance(to_node3d: Node3D) -> float:
	return _convert_perspective_dist(MIN_DIST_RADII_METERS, _get_node3d_camera_radius(to_node3d))


## Returns the tracking flag ([enum CameraFlags]) the camera takes at
## [param distance] from its target with [param track_flag] selected, or the
## tracking last selected if 0: that one, or ecliptic tracking where
## [member force_ecliptic_range] rules it out.
func get_tracking_at(distance: float, track_flag := 0) -> int:
	if !track_flag:
		track_flag = _selected_track_flags
	if _is_tracking_disabled(track_flag, _get_disabled_flags_at(distance)):
		return CameraFlags.CAMERAFLAGS_TRACK_ECLIPTIC
	return track_flag


## If a GUI selection change is also needed, use [method IVCameraHandler.move_to]
## instead. Null or null-equivilant args tell the camera to keep its current value.
## For this purpose, individual -INF elements in Vector3 args are treated as
## null. For example, to change camera pitch only use args:
## [code]null, Vector3(-INF, -INF, -INF), Vector3(pitch_amount, -INF, -INF)[/code].
## Note: some flags may override elements of position or rotation.[br][br]
##
## A tracking change moves only the reference frame. Elements left null keep the
## camera where it is, and keep its orientation too while up is unlocked; while
## up is locked, the camera levels to the new frame. Elements given with a
## tracking flag are in that tracking's frame, even where
## [member force_ecliptic_range] has the camera track the ecliptic instead.
func move_to(to_node3d: Node3D, to_flags := 0, to_view_position := NULL_VECTOR3,
		to_view_rotations := NULL_VECTOR3, is_instant_move := false) -> void:
	
	const CAMERAFLAGS_UP_LOCKED_OR_UNLOCKED := CameraFlags.CAMERAFLAGS_UP_LOCKED_OR_UNLOCKED
	const CAMERAFLAGS_ANY_TRACKING := CameraFlags.CAMERAFLAGS_ANY_TRACKING
	assert(!DPRINT or IVDebug.dprint("move_to", [to_node3d, to_flags, to_view_position,
			to_view_rotations, is_instant_move]))
	
	# overrides
	if to_flags & CameraFlags.CAMERAFLAGS_UP_LOCKED:
		if to_view_rotations != NULL_VECTOR3:
			to_view_rotations.z = 0.0 # cancel roll, if any
	if (to_view_rotations != NULL_VECTOR3 and to_view_rotations.z != -INF
			and to_view_rotations.z): # any roll unlocks 'up'
		to_flags |= CameraFlags.CAMERAFLAGS_UP_UNLOCKED
	
	var to_up_flags := to_flags & CAMERAFLAGS_UP_LOCKED_OR_UNLOCKED
	var to_track_flags := to_flags & CAMERAFLAGS_ANY_TRACKING
	
	assert(to_up_flags & (to_up_flags - 1) == 0, "only 1 or 0 bits allowed")
	assert(to_track_flags & (to_track_flags - 1) == 0, "only 1 or 0 bits allowed")

	if to_track_flags:
		_selected_track_flags = to_track_flags
	
	# tracking at the destination's range
	var to_perspective_radius := perspective_radius
	if to_node3d:
		to_perspective_radius = _get_node3d_camera_radius(to_node3d)
	var to_perspective_dist := view_position.z
	if to_view_position.z != -INF:
		to_perspective_dist = clampf(to_view_position.z, MIN_DIST_RADII_METERS, _max_dist)
	var to_disabled_flags := _get_disabled_flags(to_perspective_dist, to_perspective_radius)
	var to_tracking := _selected_track_flags
	if _is_tracking_disabled(to_tracking, to_disabled_flags):
		to_tracking = CameraFlags.CAMERAFLAGS_TRACK_ECLIPTIC
	var from_tracking := flags & CAMERAFLAGS_ANY_TRACKING
	var is_track_change := to_tracking != from_tracking
	var is_disabled_change := to_disabled_flags != disabled_flags
	
	# don't move if *nothing* has changed and is_instant_move == false
	if (
			!is_instant_move
			and (!to_node3d or to_node3d == target)
			and (!to_up_flags or to_up_flags == flags & CAMERAFLAGS_UP_LOCKED_OR_UNLOCKED)
			and !is_track_change
			and (to_view_position == NULL_VECTOR3 or to_view_position == view_position)
			and (to_view_rotations == NULL_VECTOR3 or to_view_rotations == view_rotations)
	):
		if is_disabled_change:
			disabled_flags = to_disabled_flags
			tracking_changed.emit(flags, disabled_flags)
		return
	
	# the view we move from
	_from_node3d = parent # TODO: get_parent(). Too much optimization
	_from_flags = flags
	if is_moving:
		# A move in progress has the camera between views, at an orientation
		# only an unlocked up can hold.
		_from_flags &= ~CAMERAFLAGS_UP_LOCKED_OR_UNLOCKED
		_from_flags |= CameraFlags.CAMERAFLAGS_UP_UNLOCKED
		_from_perspective_radius = _get_node3d_camera_radius(parent)
		var from_reference_basis := _get_reference_basis(parent, _from_flags)
		_from_view_position = _get_view_position(transform.origin, from_reference_basis,
				_from_perspective_radius)
		_from_view_rotations = _get_view_rotations(transform.basis, transform.origin,
				_from_view_position.x, from_reference_basis)
	else:
		_from_perspective_radius = perspective_radius
		_from_view_position = view_position
		_from_view_rotations = view_rotations
	
	# change booleans
	var is_up_change: bool = (
			(to_up_flags and to_up_flags != flags & CAMERAFLAGS_UP_LOCKED_OR_UNLOCKED)
			or (to_view_rotations != NULL_VECTOR3 and to_view_rotations.z != -INF
			and to_view_rotations.z and flags & CameraFlags.CAMERAFLAGS_UP_LOCKED))
	
	# set selection and flags
	if to_node3d:
		_to_node3d = to_node3d
		target = to_node3d
		perspective_radius = to_perspective_radius
	if is_up_change:
		flags &= ~CAMERAFLAGS_UP_LOCKED_OR_UNLOCKED
		flags |= to_up_flags
	if to_view_rotations != NULL_VECTOR3:
		if to_view_rotations.z != -INF and to_view_rotations.z:
			flags &= ~CameraFlags.CAMERAFLAGS_UP_LOCKED
			flags |= CameraFlags.CAMERAFLAGS_UP_UNLOCKED
	if is_track_change:
		flags &= ~CAMERAFLAGS_ANY_TRACKING
		flags |= to_tracking
	disabled_flags = to_disabled_flags
	
	_pivot_node3d = IVTree.get_common_node3d(_from_node3d, _to_node3d)
	
	# The caller's elements are in its own tracking's frame, which may be one
	# that the destination's range disables.
	var given_tracking := to_tracking
	if to_track_flags:
		given_tracking = to_track_flags
	if given_tracking != from_tracking:
		_reframe_view(from_tracking, given_tracking)
	
	# set position & rotaion
	if to_view_position != NULL_VECTOR3:
		if to_view_position.x != -INF:
			view_position.x = to_view_position.x
		if to_view_position.y != -INF:
			view_position.y = to_view_position.y
		if to_view_position.z != -INF:
			view_position.z = to_view_position.z
	if to_view_rotations != NULL_VECTOR3:
		if to_view_rotations.x != -INF:
			view_rotations.x = to_view_rotations.x
		if to_view_rotations.y != -INF:
			view_rotations.y = to_view_rotations.y
		if to_view_rotations.z != -INF:
			view_rotations.z = to_view_rotations.z
	if given_tracking != to_tracking:
		_reframe_view(given_tracking, to_tracking)
	if flags & CameraFlags.CAMERAFLAGS_UP_LOCKED:
		view_rotations.z = 0.0 # up lock overrides roll
	view_position.z = clamp(view_position.z, MIN_DIST_RADII_METERS, _max_dist)
	
	# initiate move
	if is_instant_move:
		_move_time = _transfer_time # finishes move on next frame
	elif !is_moving:
		_move_time = 0.0 # starts move on next frame
	else:
		_is_interupted_move = true
		_move_time = 0.0
	is_moving = true
	
	# signals
	if is_up_change:
		up_lock_changed.emit(flags, disabled_flags)
	if is_track_change or is_disabled_change:
		tracking_changed.emit(flags, disabled_flags)
	move_started.emit(_to_node3d, is_camera_lock)



static func _get_node3d_camera_radius(node3d: Node3D) -> float:
	if node3d.has_method(&"get_camera_radius"):
		return node3d.call(&"get_camera_radius")
	return METER


static func _get_reference_basis(node3d: Node3D, camera_flags: int) -> Basis:
	if camera_flags & CameraFlags.CAMERAFLAGS_TRACK_GROUND:
		return _get_ground_basis(node3d)
	if camera_flags & CameraFlags.CAMERAFLAGS_TRACK_ORBIT:
		if node3d.has_method(&"get_camera_orbit_basis"):
			return node3d.call(&"get_camera_orbit_basis")
	return Basis.IDENTITY # ecliptic


static func _get_ground_basis(node3d: Node3D) -> Basis:
	if node3d.has_method(&"get_camera_ground_basis"):
		return node3d.call(&"get_camera_ground_basis")
	return Basis.IDENTITY


static func _is_tracking_disabled(track_flags: int, disabled_flags_: int) -> bool:
	match track_flags:
		CameraFlags.CAMERAFLAGS_TRACK_GROUND:
			return bool(disabled_flags_ & CameraDisabledFlags.CAMERADISABLEDFLAGS_TRACK_GROUND)
		CameraFlags.CAMERAFLAGS_TRACK_ORBIT:
			return bool(disabled_flags_ & CameraDisabledFlags.CAMERADISABLEDFLAGS_TRACK_ORBIT)
	return false


## Locks or unlocks "up" to the current reference frame. Locking moves the camera
## to level it.
func set_up_lock(is_locked: bool) -> void:
	# Invokes a move to set, but not to unset.
	if is_locked == bool(flags & CameraFlags.CAMERAFLAGS_UP_LOCKED):
		return
	if is_locked:
		move_to(null, CameraFlags.CAMERAFLAGS_UP_LOCKED)
	else:
		flags &= ~CameraFlags.CAMERAFLAGS_UP_LOCKED
		flags |= CameraFlags.CAMERAFLAGS_UP_UNLOCKED
		up_lock_changed.emit(flags, disabled_flags)


## Sets zoom as a 35 mm-equivalent focal length in millimeters, as the GUI's
## focal length control does.
func set_focal_length(focal_length: float) -> void:
	const math := preload("uid://csb570a3u1x1k")
	var field_of_view := math.get_fov_from_focal_length(focal_length)
	fov = field_of_view
	IVGlobal.camera_fov_changed.emit(field_of_view)


## Returns zoom as a 35 mm-equivalent focal length in millimeters.
func get_focal_length() -> float:
	const math := preload("uid://csb570a3u1x1k")
	return math.get_focal_length_from_fov(fov)


## Sets zoom as a vertical field of view in degrees.
func set_field_of_view(field_of_view: float) -> void:
	fov = field_of_view
	IVGlobal.camera_fov_changed.emit(field_of_view)


## Sets [member is_camera_lock], which decides whether a selection change moves
## the camera.
func change_camera_lock(new_lock: bool) -> void:
	if is_camera_lock != new_lock:
		is_camera_lock = new_lock
		camera_lock_changed.emit(new_lock)


# private functions

func _on_system_tree_ready(_is_new_game: bool) -> void:
	parent = get_parent()
	_to_node3d = parent
	_from_node3d = parent
	if !target: # new game
		target = parent
		perspective_radius = _get_node3d_camera_radius(target)
	_from_node3d = target
	_from_perspective_radius = perspective_radius
	_selected_track_flags = flags & CameraFlags.CAMERAFLAGS_ANY_TRACKING # as loaded
	_signal_tree_changed()
	move_to(null) # applies force_ecliptic_range


func _on_simulator_started() -> void:
	set_process(true)


func _clear_procedural() -> void:
	set_process(false)
	IVGlobal.ui_dirty.disconnect(_on_ui_dirty)
	IVSettingsManager.changed.disconnect(_settings_listener)
	target = null
	parent = null
	_to_node3d = null
	_pivot_node3d = null
	_from_node3d = null
	_reparent_watched_bodies.clear()


func _process_move_to(delta: float) -> void:
	_move_time += delta
	if _is_interupted_move:
		_move_time += delta # double-time; user is in a hurry!
	if _move_time >= _transfer_time: # end the move
		is_moving = false
		_is_interupted_move = false
		if parent != _to_node3d:
			_do_handoff() # we get here in an instantanious move
		_transform = _get_view_transform(view_position, view_rotations, _reference_basis,
				perspective_radius)
		return
	
	# Handoff at halfway point avoids imprecision shakes at either end.
	var progress := ease(_move_time / _transfer_time, -ease_exponent)
	if progress > 0.5 and parent != _to_node3d:
		_do_handoff()
	
	# Interpolate from where we would be if we hadn't moved to where
	# we are going. We continue to calculate were we would be so there isn't
	# an abrupt velocity change.
	var from_reference_basis := _get_reference_basis(_from_node3d, _from_flags)
	var from_transform := _get_view_transform(_from_view_position, _from_view_rotations,
			from_reference_basis, _from_perspective_radius)
	var to_transform := _get_view_transform(view_position, view_rotations, _reference_basis,
			perspective_radius)
	_interpolate_path(from_transform, to_transform, progress)


func _do_handoff() -> void:
	assert(!DPRINT or IVDebug.dprint("_do_handoff()", tr(parent.name), tr(_to_node3d.name)))
	parent.remove_child(self)
	_to_node3d.add_child(self)
	parent = _to_node3d
	_signal_tree_changed()


func _signal_tree_changed() -> void:
	var body: IVBody
	var node := target
	while node:
		body = node as IVBody
		if body:
			break
		node = node.get_parent()
	if !body:
		return
	_watch_ancestor_reparents(body)
	IVGlobal.camera_tree_changed.emit(self, body, body.star_orbiter, body.star)


func _watch_ancestor_reparents(body: IVBody) -> void:
	# A trajectory segment switch reparents a body under the camera without a handoff,
	# changing its star_orbiter (and possibly star) out from under every consumer.
	for watched_body in _reparent_watched_bodies:
		watched_body.parent_changed.disconnect(_on_ancestor_parent_changed)
	_reparent_watched_bodies.clear()
	var node: Node = body
	while node:
		var ancestor := node as IVBody
		if ancestor:
			ancestor.parent_changed.connect(_on_ancestor_parent_changed)
			_reparent_watched_bodies.append(ancestor)
		node = node.get_parent()


func _on_ancestor_parent_changed(_new_parent: IVBody) -> void:
	_signal_tree_changed()


func _interpolate_path(from_transform: Transform3D, to_transform: Transform3D, progress: float
		) -> void:
	# Interpolate spherical coordinates around a reference "pivot" Node3D.
	# Pivot is either the parent (if 'from' or 'to' is child of the other) or
	# common ancestor. This is likely the dominant view object during
	# transition, so we want to minimize orientation change relative to it.
	# This also avoids going through a planet when moving among its moons.
	#
	# TODO: It's a little jarring when the shortest spherical path is way off
	# the ecliptic plane (or 'pivot' equitorial). Wih some work we could
	# suppress that.
	
	# translation
	var pivot_global_translation := _pivot_node3d.global_position
	var from_global_translation := _from_node3d.global_position + from_transform.origin
	var to_global_translation := _to_node3d.global_position + to_transform.origin
	var from_pivot_translation := from_global_translation - pivot_global_translation
	var to_pivot_translation := to_global_translation - pivot_global_translation
	# Godot 3.5.2 BUG? angle_to() seems to break with large vectors. Needs testing.
	# Workaroud here is to normalize before angle operations.
	var from_pivot_direction := from_pivot_translation.normalized()
	var to_pivot_direction := to_pivot_translation.normalized()
	var rotation_axis := from_pivot_direction.cross(to_pivot_direction).normalized()
	if !rotation_axis: # edge case
		rotation_axis = Vector3(0.0, 0.0, 1.0)
	var path_angle := from_pivot_direction.angle_to(to_pivot_direction) # < PI
	var pivot_translation := from_pivot_direction.rotated(rotation_axis, path_angle * progress)
	pivot_translation *= lerp(from_pivot_translation.length(), to_pivot_translation.length(), progress)
	var translation_ := pivot_translation + pivot_global_translation - parent.global_position

	# basis
	var from_global_basis := _from_node3d.global_transform.basis * from_transform.basis
	var to_global_basis := _to_node3d.global_transform.basis * to_transform.basis
	var from_global_quat := Quaternion(from_global_basis)
	var to_global_quat := Quaternion(to_global_basis)
	var global_quat := from_global_quat.slerp(to_global_quat, progress)
	var global_basis_ := Basis(global_quat)
	var basis_ := parent.global_transform.basis.inverse() * global_basis_
	
	# set the working transform
	_transform = Transform3D(basis_, translation_)


func _process_input(delta: float) -> void:
	var is_up_locked := bool(flags & CameraFlags.CAMERAFLAGS_UP_LOCKED)
	if is_up_locked:
		_rotation_accumulator.z = 0.0 # discard roll
	var move_now := _get_input_share(_motion_accumulator, delta)
	var rotate_now := _get_input_share(_rotation_accumulator, delta)
	_motion_accumulator -= move_now
	_rotation_accumulator -= rotate_now
	
	var view_with_input := _get_view_with_input(view_position, view_rotations, _reference_basis,
			perspective_radius, is_up_locked, move_now, rotate_now)
	view_position = view_with_input[0]
	view_rotations = view_with_input[1]
	
	# Input to the view we move to alone would show only as the move
	# progressed, so the view we move from takes it too.
	if is_moving:
		var from_reference_basis := _get_reference_basis(_from_node3d, _from_flags)
		var is_from_up_locked := bool(_from_flags & CameraFlags.CAMERAFLAGS_UP_LOCKED)
		view_with_input = _get_view_with_input(_from_view_position, _from_view_rotations,
				from_reference_basis, _from_perspective_radius, is_from_up_locked, move_now,
				rotate_now)
		_from_view_position = view_with_input[0]
		_from_view_rotations = view_with_input[1]


# One schedule at a time: new input joins what is left of the one running, and
# the whole eases in and out over the new duration.
func _schedule_input(motion: Vector3, rotation_: Vector3, duration: float) -> void:
	var unfed := 1.0 - _get_schedule_progress()
	_scheduled_motion = _scheduled_motion * unfed + motion
	_scheduled_rotation = _scheduled_rotation * unfed + rotation_
	_schedule_duration = duration
	_schedule_time = 0.0


func _feed_schedule(delta: float) -> void:
	var progress := _get_schedule_progress()
	_schedule_time += delta
	var share := _get_schedule_progress() - progress
	_motion_accumulator += _scheduled_motion * share
	_rotation_accumulator += _scheduled_rotation * share
	if _schedule_time >= _schedule_duration:
		_scheduled_motion = Vector3.ZERO
		_scheduled_rotation = Vector3.ZERO
		_schedule_duration = 0.0


# The share of scheduled input fed so far.
func _get_schedule_progress() -> float:
	if !_schedule_duration:
		return 1.0
	return smoothstep(0.0, 1.0, _schedule_time / _schedule_duration)


func _get_input_share(accumulated: Vector3, delta: float) -> Vector3:
	var share := accumulated * minf(action_immediacy * delta, 1.0)
	for i in 3:
		if absf(accumulated[i]) <= min_action:
			share[i] = accumulated[i]
	return share


# Returns [view_position_, view_rotations_] moved by move_now (x, y orbit the
# target; z, in or out) and rotated in place by rotate_now (x, pitch; y, yaw;
# z, roll).
func _get_view_with_input(view_position_: Vector3, view_rotations_: Vector3,
		reference_basis: Basis, perspective_radius_: float, is_up_locked: bool, move_now: Vector3,
		rotate_now: Vector3) -> Array[Vector3]:
	# Note: Although we follow z-up astronomy convention elsewhere, the camera
	# uses y-up, z-forward, x-lateral.
	if move_now:
		# Apply x,y as rotation and z as scaler to our origin. Basis is treated
		# differently for the 'up locked' and 'unlocked' cases.
		var view_transform := _get_view_transform(view_position_, view_rotations_,
				reference_basis, perspective_radius_)
		var origin := view_transform.origin
		var basis_ := view_transform.basis
		if is_up_locked:
			# Longitude and latitude, not turns about the camera's own axes,
			# which slow to nothing as it looks away from the target (at a
			# horizon). A pole limiter prevents pole traversal. There is NO
			# change in view_rotations.
			view_position_.x = fposmod(view_position_.x + move_now.x, TAU)
			view_position_.y = clampf(view_position_.y + move_now.y, -POLE_LIMITER, POLE_LIMITER)
			if move_now.z:
				view_position_.z = _get_view_position(origin * exp(move_now.z), reference_basis,
						perspective_radius_).z
		else:
			# 'Free' rotation of origin and basis around target. Allows pole
			# traversal and camera roll. We need to back-calculate view_rotations.
			origin = origin.rotated(basis_.y, move_now.x)
			basis_ = basis_.rotated(basis_.y, move_now.x)
			origin = origin.rotated(basis_.x, -move_now.y)
			basis_ = basis_.rotated(basis_.x, -move_now.y)
			origin *= exp(move_now.z) # linear scaling flips origin through target if z <= -1.0
			view_position_ = _get_view_position(origin, reference_basis, perspective_radius_)
			view_rotations_ = _get_view_rotations(basis_, origin, view_position_.x,
					reference_basis)
	
	if rotate_now:
		if is_up_locked:
			# Turns about the camera's own right and up axes, leveled: a turn of a
			# view pitched from the target is about the target's north, and so
			# 1 / cos(pitch) wider in yaw. Turned and leveled frame by frame, the
			# result depended on the frame rate. A pole limiter prevents pole
			# traversal, and there is no roll.
			view_rotations_.x = clampf(view_rotations_.x + rotate_now.x, -POLE_LIMITER,
					POLE_LIMITER)
			view_rotations_.y = wrapf(view_rotations_.y + rotate_now.y / cos(view_rotations_.x),
					-PI, PI)
			view_rotations_.z = 0.0
		else:
			var view_basis := Basis.from_euler(view_rotations_) # TEST34: default order ok?
			view_basis = view_basis.rotated(view_basis.y, rotate_now.y) # yaw
			view_basis = view_basis.rotated(view_basis.x, rotate_now.x) # pitch
			view_basis = view_basis.rotated(view_basis.z, rotate_now.z) # roll
			view_rotations_ = view_basis.get_euler()
	
	return [view_position_, view_rotations_]


func _get_view_transform(view_position_: Vector3, view_rotations_: Vector3,
		reference_basis: Basis, perspective_radius_: float) -> Transform3D:
	const math := preload("uid://csb570a3u1x1k")
	view_position_.z = clamp(_convert_perspective_dist(view_position_.z, perspective_radius_),
			MIN_DIST_RADII_METERS, _max_dist)
	var view_translation := math.convert_rotated_spherical3(view_position_, reference_basis)
	if !view_translation: # never observed
		view_translation = Vector3(KM, KM, KM)
	var translation_multiplier := 1.0
	if view_translation.is_zero_approx():
		# This happens when METER <= 1e-6 when at a Juno-sized object, and
		# causes looking_at() to throw an error. The multiplier fix allows us
		# to set METER to extremely low values (eg, 1e-13) without any view
		# issues. (I believe that is_zero_approx() and the looking_at() error
		# happen at Vector3 values that are way bigger than epsilon. Otherwise,
		# this hack fix wouldn't work so well.)
		# TODO: Recode w/out looking_at()
		translation_multiplier = 1.0 / view_translation.length()
		view_translation *= translation_multiplier
	var view_transform := Transform3D(IDENTITY_BASIS, view_translation).looking_at(
			-view_translation, _get_view_up(view_translation, view_position_.x, reference_basis))
	view_transform.basis *= Basis.from_euler(view_rotations_)
	view_transform.origin /= translation_multiplier
	return view_transform


# Inverse of the translation in _get_view_transform().
func _get_view_position(view_translation: Vector3, reference_basis: Basis,
		perspective_radius_: float) -> Vector3:
	const math := preload("uid://csb570a3u1x1k")
	var view_position_ := math.get_rotated_spherical3(view_translation, reference_basis)
	view_position_.z = clampf(_get_perspective_dist(view_position_.z, perspective_radius_),
			MIN_DIST_RADII_METERS, _max_dist)
	return view_position_


# Inverse of the rotations in _get_view_transform().
static func _get_view_rotations(view_basis: Basis, view_translation: Vector3, longitude: float,
		reference_basis: Basis) -> Vector3:
	var unrotated_basis := Basis.looking_at(-view_translation.normalized(),
			_get_view_up(view_translation, longitude, reference_basis))
	return (unrotated_basis.inverse() * view_basis).get_euler()


# The reference north, or near a pole, where north nears the view direction, the
# horizontal pointing back along the camera's meridian, which rolls it identically.
static func _get_view_up(view_translation: Vector3, longitude: float, reference_basis: Basis
		) -> Vector3:
	var north := reference_basis.z
	var along_north := view_translation.normalized().dot(north)
	if absf(along_north) < 0.99:
		return north
	var meridian := reference_basis.x * cos(longitude) + reference_basis.y * sin(longitude)
	return meridian * -signf(along_north)


# Re-expresses view_position's angles, and view_rotations while up is unlocked,
# in another tracking's frame. Set target and the up flags first: it reads both.
func _reframe_view(from_track_flags: int, to_track_flags: int) -> void:
	const math := preload("uid://csb570a3u1x1k")
	var from_basis := _get_reference_basis(target, from_track_flags)
	var to_basis := _get_reference_basis(target, to_track_flags)
	var direction := math.convert_rotated_spherical3(
			Vector3(view_position.x, view_position.y, 1.0), from_basis)
	var to_spherical := math.get_rotated_spherical3(direction, to_basis)
	if flags & CameraFlags.CAMERAFLAGS_UP_UNLOCKED:
		var from_unrotated_basis := Basis.looking_at(-direction,
				_get_view_up(direction, view_position.x, from_basis))
		var to_unrotated_basis := Basis.looking_at(-direction,
				_get_view_up(direction, to_spherical.x, to_basis))
		var rotations_basis := (to_unrotated_basis.inverse() * from_unrotated_basis
				* Basis.from_euler(view_rotations))
		view_rotations = rotations_basis.get_euler()
	view_position.x = to_spherical.x
	view_position.y = to_spherical.y


func _get_perspective_dist(dist: float, radius: float) -> float:
	# 'Perspective' distance allows camera to move among bodies maintaining the
	# same body size in the viewscreen when close. However, we don't want any
	# adjustment when very far from the body (ie, at solar system view).
	# When close, persp_dist = dist / radius.
	# When far, persp_dist = dist / 1 meter. (So radius doesn't matter.)
	if dist >= perspective_far_dist:
		return dist
	if radius > max_perspective_radii_meters:
		radius = max_perspective_radii_meters
	elif radius < min_perspective_radii_meters:
		radius = min_perspective_radii_meters
	var cr := perspective_close_radii * radius
	if dist <= cr:
		return METER * dist / radius
		
	# Equation covers the transition zone (continuous but not smooth).
	return ((dist - cr) # [d]
			* (perspective_far_dist - METER * perspective_close_radii) # [d]
			/ (perspective_far_dist - cr) # [d]
			+ METER * perspective_close_radii) # [d]


func _convert_perspective_dist(persp_dist: float, radius: float) -> float:
	# Inverse of _get_perspective_dist().
	if persp_dist >= perspective_far_dist:
		return persp_dist
	if radius > max_perspective_radii_meters:
		radius = max_perspective_radii_meters
	if persp_dist <= METER * perspective_close_radii:
		return persp_dist * radius / METER
	
	var cr := perspective_close_radii * radius # [d]
	return ((persp_dist - METER * perspective_close_radii) # [d]
			* (perspective_far_dist - cr) # [d]
			/ (perspective_far_dist - METER * perspective_close_radii) # [d]
			+ cr) # [d]


func _get_disabled_flags(persp_dist: float, radius: float) -> int:
	if force_ecliptic_range <= 0.0:
		return 0
	return _get_disabled_flags_at(_convert_perspective_dist(persp_dist, radius))


func _get_disabled_flags_at(distance: float) -> int:
	if force_ecliptic_range <= 0.0 or distance <= force_ecliptic_range:
		return 0
	return (CameraDisabledFlags.CAMERADISABLEDFLAGS_TRACK_GROUND
			| CameraDisabledFlags.CAMERADISABLEDFLAGS_TRACK_ORBIT)


func _signal_range_latitude_longitude(is_refresh := false) -> void:
	const math := preload("uid://csb570a3u1x1k")
	const N_S_E_W := IVQFormat.LatitudeLongitudeType.N_S_E_W
	const LAT_LON := IVQFormat.LatitudeLongitudeType.LAT_LON
	
	if is_refresh:
		_gui_range = NAN
		_gui_latitude_longitude = Vector2(NAN, NAN)
	var gui_translation: Vector3
	if _to_node3d == parent:
		gui_translation = position
	else: # move in progress: GUI is showing _to_node3d, not current parent
		gui_translation = global_position - _to_node3d.global_position
	var dist := gui_translation.length()
	if _gui_range != dist:
		_gui_range = dist
		range_changed.emit(dist)
	
	var lat_lon: Vector2
	var is_ecliptic := true
	var lat_lon_type := LAT_LON
	
	if dist < gui_ecliptic_coordinates_dist:
		is_ecliptic = false
		if target.has_method(&"get_camera_lat_lon_type"):
			lat_lon_type = target.call(&"get_camera_lat_lon_type")
		var ground_basis := _get_ground_basis(target)
		var spherical := math.get_rotated_spherical3(gui_translation, ground_basis)
		lat_lon = Vector2(spherical[1], wrapf(spherical[0], -PI, PI))
	else:
		lat_lon_type = N_S_E_W
		var ecliptic_translation := global_position - _universe.position
		lat_lon = math.get_latitude_longitude(ecliptic_translation)
	if _gui_latitude_longitude != lat_lon:
		_gui_latitude_longitude = lat_lon
		latitude_longitude_changed.emit(lat_lon, is_ecliptic, lat_lon_type)


func _on_ui_dirty() -> void:
	IVGlobal.camera_fov_changed.emit(fov)
	up_lock_changed.emit(flags, disabled_flags)
	tracking_changed.emit(flags, disabled_flags)
	_signal_range_latitude_longitude(true)


func _settings_listener(setting: StringName, value: Variant) -> void:
	match setting:
		&"camera_transfer_time":
			_transfer_time = value
