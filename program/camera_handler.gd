# camera_handler.gd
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
class_name IVCameraHandler
extends Node

## Handles input for [IVCamera] movements and click selection.[br][br]
##
## [method nudge_camera] moves the camera from where it is, by an angle or a
## share of its distance, as its keys do while held.[br][br]
##
## [method move_to] and [method move_to_by_name] are low-level: their
## [param view_position] uses [IVCamera]'s perspective-distance system (the z
## component is radius-scaled, not meters — see [member IVCamera.view_position]).
## To simply frame the camera on a body, apply a named [IVView] via
## [method IVViewManager.set_table_view] instead (the surface the GUI view
## buttons use); reach for the methods here only when you need explicit per-axis
## control beyond what a view provides.[br][br]
##
## Remove or replace this class if you have a different camera.

## Drag-input modes assigned to the various mouse-button-and-modifier
## combinations below (e.g. [member left_drag], [member shift_drag]).
enum {
	DRAG_MOVE,
	DRAG_PITCH_YAW,
	DRAG_ROLL,
	DRAG_PITCH_YAW_ROLL_HYBRID
}

## The camera's moves, each one a key makes while held: what
## [method nudge_camera] takes.
enum CameraMove {
	ORBIT_LEFT, ## Around the target, to the left: the target seems to turn right.
	ORBIT_RIGHT, ## Around the target, to the right: the target seems to turn left.
	ORBIT_UP, ## Around the target, over it.
	ORBIT_DOWN, ## Around the target, under it.
	MOVE_IN, ## Toward the target's center.
	MOVE_OUT, ## Away from the target's center.
	TURN_LEFT, ## Turns the view left, in place (yaw).
	TURN_RIGHT, ## Turns the view right, in place (yaw).
	TURN_UP, ## Turns the view up, in place (pitch).
	TURN_DOWN, ## Turns the view down, in place (pitch).
	ROLL_LEFT, ## Turns the view counterclockwise (roll).
	ROLL_RIGHT, ## Turns the view clockwise (roll).
}


## Convenience alias for [enum IVCamera.CameraFlags].
const CameraFlags := IVCamera.CameraFlags
## Sentinel passed to [method move_to] / [method move_to_by_name] to leave a
## position or rotation parameter unchanged.
const NULL_VECTOR3 := Vector3(-INF, -INF, -INF)

const AUTOMATION_USER_METHODS: Array[StringName] = [
	&"nudge_camera",
]
const AUTOMATION_METHODS: Array[StringName] = [
	&"move_to",
	&"move_to_by_name",
	&"get_camera_view_state",
]

# Each CameraMove's key action, and the input the key adds while held: a motion
# (IVCamera.add_motion()) through MOVE_OUT, a rotation (add_rotation()) after.
const _MOVE_ACTIONS: Array[StringName] = [
	&"camera_left", &"camera_right", &"camera_up", &"camera_down", &"camera_in", &"camera_out",
	&"yaw_left", &"yaw_right", &"pitch_up", &"pitch_down", &"roll_left", &"roll_right",
]
const _MOVE_INPUTS: Array[Vector3] = [
	Vector3(-1.0, 0.0, 0.0), Vector3(1.0, 0.0, 0.0), Vector3(0.0, 1.0, 0.0),
	Vector3(0.0, -1.0, 0.0), Vector3(0.0, 0.0, -1.0), Vector3(0.0, 0.0, 1.0),
	Vector3(0.0, 1.0, 0.0), Vector3(0.0, -1.0, 0.0), Vector3(1.0, 0.0, 0.0),
	Vector3(-1.0, 0.0, 0.0), Vector3(0.0, 0.0, -1.0), Vector3(0.0, 0.0, 1.0),
]

## Tells this node where to find an [IVSelectionManager] to listen to.
## The named node is expected to have property "selection_manager" with a valid
## [IVSelectionManager] and is also expected to be in [member IVGlobal.program]
## (this should be the case if it is listed in [member IVCoreInitializer.tree_program_nodes]).
var selection_manager_tree_program_node := &"TopUI"



# set _adj vars so user option can be close to 1.0
## Multiplier applied to the user "mouse in/out rate" setting (mouse wheel).
## Unlike the other rates, this is per wheel notch rather than per second.
var mouse_wheel_adj := 0.125
## Multiplier applied to the user "mouse move rate" setting.
var mouse_move_adj := 0.3
## Multiplier applied to the user "mouse pitch/yaw rate" setting.
var mouse_pitch_yaw_adj := 0.13
## Multiplier applied to the user "mouse roll rate" setting.
var mouse_roll_adj := 0.5
## Multiplier applied to the user "key in/out rate" setting.
var key_in_out_adj := 3.0
## Multiplier applied to the user "key move rate" setting.
var key_move_adj := 0.7
## Multiplier applied to the user "key pitch/yaw rate" setting.
var key_pitch_yaw_adj := 2.0
## Multiplier applied to the user "key roll rate" setting.
var key_roll_adj := 3.0
## Drag mode used when the left mouse button is held with no modifier.
var left_drag := DRAG_MOVE
## Drag mode used when the right mouse button is held with no modifier.
var right_drag := DRAG_PITCH_YAW_ROLL_HYBRID
## Drag mode used when [code]Ctrl[/code] is held (matches [member right_drag]
## by default to provide a Mac-friendly equivalent).
var ctrl_drag := DRAG_PITCH_YAW_ROLL_HYBRID # same as right_drag for Mac!
#var cmd_drag := DRAG_PITCH_YAW_ROLL_HYBRID # same as above? FIXME34: Mac cmd?
## Drag mode used when [code]Shift[/code] is held.
var shift_drag := DRAG_PITCH_YAW
## Drag mode used when [code]Alt[/code] is held.
var alt_drag := DRAG_ROLL
## In [constant DRAG_PITCH_YAW_ROLL_HYBRID], normalized radius (0–1) inside
## which drags are pitch/yaw only.
var hybrid_drag_center_zone := 0.2 # for DRAG_PITCH_YAW_ROLL_HYBRID
## In [constant DRAG_PITCH_YAW_ROLL_HYBRID], normalized radius outside which
## drags are roll only. Between center and outside zones, both blend.
var hybrid_drag_outside_zone := 0.7 # for DRAG_PITCH_YAW_ROLL_HYBRID


var _camera: IVCamera
var _selection_manager: IVSelectionManager
var _drag_mode := -1 # one of DRAG_ enums when active
var _drag_vector := Vector2.ZERO
var _mwheel_turning := 0.0
var _move_pressed := Vector3.ZERO
var _rotate_pressed := Vector3.ZERO


@onready var _world_controller: IVWorldController = IVGlobal.program[&"WorldController"]
@onready var _mouse_in_out_inverse: bool = IVSettingsManager.get_setting(&"camera_mouse_in_out_inverse")
@onready var _mouse_in_out_rate: float = (IVSettingsManager.get_setting(&"camera_mouse_in_out_rate")
		* mouse_wheel_adj)
@onready var _mouse_move_rate: float = (IVSettingsManager.get_setting(&"camera_mouse_move_rate")
		* mouse_move_adj)
@onready var _mouse_pitch_yaw_rate: float = (IVSettingsManager.get_setting(&"camera_mouse_pitch_yaw_rate")
		* mouse_pitch_yaw_adj)
@onready var _mouse_roll_rate: float = (IVSettingsManager.get_setting(&"camera_mouse_roll_rate")
		* mouse_roll_adj)
@onready var _key_in_out_rate: float = (IVSettingsManager.get_setting(&"camera_key_in_out_rate")
		* key_in_out_adj)
@onready var _key_move_rate: float = (IVSettingsManager.get_setting(&"camera_key_move_rate")
		* key_move_adj)
@onready var _key_pitch_yaw_rate: float = (IVSettingsManager.get_setting(&"camera_key_pitch_yaw_rate")
		* key_pitch_yaw_adj)
@onready var _key_roll_rate: float = (IVSettingsManager.get_setting(&"camera_key_roll_rate")
		* key_roll_adj)
@onready var _viewport_size := get_viewport().get_visible_rect().size


# *****************************************************************************


func _ready() -> void:
	IVStateManager.system_tree_ready.connect(_on_system_tree_ready)
	IVStateManager.about_to_free_procedural_nodes.connect(_on_about_to_free_procedural_nodes)
	IVGlobal.viewport_size_changed.connect(_on_viewport_size_changed)
	IVSettingsManager.changed.connect(_settings_listener)
	_world_controller.mouse_target_clicked.connect(_on_mouse_target_clicked)
	_world_controller.mouse_dragged.connect(_on_mouse_dragged)
	_world_controller.mouse_wheel_turned.connect(_on_mouse_wheel_turned)
	IVWidgets.connect_ivcamera(self, &"_on_camera_changed",
			[&"camera_lock_changed", &"_on_camera_lock_changed"])


func _process(delta: float) -> void:
	delta /= Engine.time_scale
	if _drag_vector:
		match _drag_mode:
			DRAG_MOVE:
				_drag_vector *= delta * _mouse_move_rate
				_camera.add_motion(Vector3(-_drag_vector.x, _drag_vector.y, 0.0))
			DRAG_PITCH_YAW:
				_drag_vector *= delta * _mouse_pitch_yaw_rate
				_camera.add_rotation(Vector3(_drag_vector.y, _drag_vector.x, 0.0))
			DRAG_ROLL:
				var mouse_position := _world_controller.mouse_position
				var center_to_mouse := (mouse_position - _viewport_size / 2.0).normalized()
				_drag_vector *= delta * _mouse_roll_rate
				_camera.add_rotation(Vector3(0.0, 0.0, center_to_mouse.cross(_drag_vector)))
			DRAG_PITCH_YAW_ROLL_HYBRID:
				# one or a mix of two above based on mouse position
				var mouse_position: Vector2 = _world_controller.mouse_position
				var mouse_rotate := _drag_vector * delta
				var z_proportion := (2.0 * mouse_position - _viewport_size).length() / _viewport_size.x
				z_proportion -= hybrid_drag_center_zone
				z_proportion /= hybrid_drag_outside_zone - hybrid_drag_center_zone
				z_proportion = clamp(z_proportion, 0.0, 1.0)
				var center_to_mouse := (mouse_position - _viewport_size / 2.0).normalized()
				var z_rotate := center_to_mouse.cross(mouse_rotate) * z_proportion * _mouse_roll_rate
				mouse_rotate *= (1.0 - z_proportion) * _mouse_pitch_yaw_rate
				_camera.add_rotation(Vector3(mouse_rotate.y, mouse_rotate.x, z_rotate))
		_drag_vector = Vector2.ZERO
	if _mwheel_turning:
		# A wheel notch is a discrete event, not a rate, so no delta here.
		_camera.add_motion(Vector3(0.0, 0.0, _mwheel_turning))
		_mwheel_turning = 0.0
	if _move_pressed:
		_camera.add_motion(_move_pressed * delta)
	if _rotate_pressed:
		_camera.add_rotation(_rotate_pressed * delta)


func _shortcut_input(event: InputEvent) -> void:
	if not _camera:
		return
	var is_press := event.is_pressed()
	if is_press and IVInputMapManager.is_action_pressed(event, &"recenter"):
		_camera.move_to(null, CameraFlags.CAMERAFLAGS_UP_LOCKED, NULL_VECTOR3, Vector3.ZERO)
		get_viewport().set_input_as_handled()
		return
	for move in _MOVE_ACTIONS.size():
		var action := _MOVE_ACTIONS[move]
		if is_press:
			if !IVInputMapManager.is_action_pressed(event, action):
				continue
		elif !IVInputMapManager.is_action_released(event, action):
			continue
		var input := _MOVE_INPUTS[move]
		var axis := input.abs().max_axis_index()
		var rate := 0.0
		if is_press:
			rate = input[axis] * _get_key_rate(move)
		if move <= CameraMove.MOVE_OUT:
			_move_pressed[axis] = rate
		else:
			_rotate_pressed[axis] = rate
		get_viewport().set_input_as_handled()
		return


# *****************************************************************************
# public API

## Forwards a move request to the active [IVCamera]. Null or null-equivalent
## args (see [constant NULL_VECTOR3]) tell the camera to keep its current
## value. Some parameters override others.[br][br]
##
## Low-level: [param view_position] uses the perspective-distance system (see
## [member IVCamera.view_position]). For the common "look at a body" case, apply
## an [IVView] via [method IVViewManager.set_table_view] instead.
func move_to(to_node3d: Node3D, camera_flags := 0, view_position := NULL_VECTOR3,
		view_rotations := NULL_VECTOR3, is_instant_move := false) -> void:

	if not _camera:
		return

	# TEMP
	if to_node3d:
		_selection_manager.select_by_name(to_node3d.name, true)

	_camera.move_to(to_node3d, camera_flags, view_position, view_rotations, is_instant_move)


## As [method move_to] but resolves [param selection_name] to an [IVBody] via
## [member IVBody.bodies] before forwarding. Same low-level contract as
## [method move_to]; prefer [method IVViewManager.set_table_view] to frame the
## camera on a body.
func move_to_by_name(selection_name: StringName, camera_flags := 0, view_position := NULL_VECTOR3,
		view_rotations := NULL_VECTOR3, is_instant_move := false) -> void:
	# Null or null-equivilant args tell the camera to keep its current value.
	# Some parameters override others.
	if not _camera:
		return
	var body: IVBody
	if selection_name:
		if IVBody.bodies.has(selection_name):
			body = IVBody.bodies[selection_name]
		else:
			push_warning("move_to_by_name: no body named '%s'; keeping current target"
					% selection_name)

	move_to(body, camera_flags, view_position, view_rotations, is_instant_move)


## Returns [code][target_name, flags, view_position, view_rotations][/code]
## describing the active [IVCamera]'s current view; suitable for snapshotting
## and replay via [method move_to_by_name].
func get_camera_view_state() -> Array:
	return [
		_camera.target.name,
		_camera.flags,
		_camera.view_position,
		_camera.view_rotations,
	]


## Moves the camera from where it is by [param degrees], or for
## [code]MOVE_IN[/code] and [code]MOVE_OUT[/code] by [param percent] of its
## distance from the target's center, as the move's key does while held, over
## the camera transfer time. ORBIT moves circle the target and keep it where it
## is in the view: with up locked, [code]ORBIT_UP[/code] and
## [code]ORBIT_DOWN[/code] change the camera's latitude, the others its
## longitude. TURN and ROLL moves turn the view in place; a roll unlocks up, as
## any roll of the camera does.[br][br]
##
## A request to move the camera ("left", "closer"), to turn the view ("look
## up") or to turn the target ("rotate Mars to the right" is
## [code]ORBIT_LEFT[/code]) asks for a step the user can see: about 10 degrees,
## or 30 percent, then more or less as they say. One press of a camera key
## barely moves it.[br][br]
##
## Returns how far the camera moves, in degrees or percent: less than asked
## where a limit stops it, near a pole while up is locked or at the closest it
## comes to the target. [method IVViewManager.get_view_description] and
## [method IVViewManager.get_view_framing] tell where the move ends from the
## moment it begins.
func nudge_camera(move: CameraMove, degrees := 10.0, percent := 30.0) -> float:
	var input := _MOVE_INPUTS[move] * deg_to_rad(degrees)
	match move:
		CameraMove.MOVE_IN:
			input.z = log(maxf(1.0 - percent / 100.0, 0.001))
		CameraMove.MOVE_OUT:
			input.z = log(maxf(1.0 + percent / 100.0, 0.001))
		CameraMove.ROLL_LEFT, CameraMove.ROLL_RIGHT:
			_camera.set_up_lock(false)
	var before := _get_limited_quantity(move)
	var duration: float = IVSettingsManager.get_setting(&"camera_transfer_time")
	if move <= CameraMove.MOVE_OUT:
		_camera.add_motion(input, duration)
	else:
		_camera.add_rotation(input, duration)
	var after := _get_limited_quantity(move)
	match move:
		CameraMove.MOVE_IN:
			return snappedf(100.0 * (1.0 - after / before), 0.01)
		CameraMove.MOVE_OUT:
			return snappedf(100.0 * (after / before - 1.0), 0.01)
		CameraMove.ORBIT_UP, CameraMove.TURN_UP:
			if _camera.flags & CameraFlags.CAMERAFLAGS_UP_LOCKED:
				return snappedf(rad_to_deg(after - before), 0.01)
		CameraMove.ORBIT_DOWN, CameraMove.TURN_DOWN:
			if _camera.flags & CameraFlags.CAMERAFLAGS_UP_LOCKED:
				return snappedf(rad_to_deg(before - after), 0.01)
	return degrees


## Whether an automation client may use [param member] now: everything here
## needs a camera, and a nudge a started simulator.
func is_automation_available(member: StringName) -> bool:
	if member == &"nudge_camera" and !IVStateManager.started:
		return false
	return _camera != null


# *****************************************************************************
# private

func _on_system_tree_ready(_is_new_game: bool) -> void:
	var selection_manager_node: Node = IVGlobal.program.get(selection_manager_tree_program_node)
	assert(selection_manager_node,
			"'%s' was not found in IVGlobal.program" % selection_manager_tree_program_node)
	assert(&"selection_manager" in selection_manager_node,
			"'%s' does not have property 'selection_manager'" % selection_manager_tree_program_node)
	_selection_manager = selection_manager_node.get(&"selection_manager")
	assert(_selection_manager,
			"Member '%s.selection_manager' does not have an IVSelectonManager" %
			 selection_manager_tree_program_node)
	_selection_manager.selection_changed.connect(_on_selection_changed)
	_selection_manager.selection_reselected.connect(_on_selection_reselected)


func _on_camera_changed(camera: IVCamera) -> void:
	_camera = camera


func _on_about_to_free_procedural_nodes() -> void:
	if _selection_manager:
		_selection_manager.selection_changed.disconnect(_on_selection_changed)
		_selection_manager = null


func _on_selection_changed(suppress_camera_move: bool) -> void:
	if suppress_camera_move or !_camera:
		return
	if _camera.is_camera_lock:
		_camera.move_to(_selection_manager.get_camera_target())


func _on_selection_reselected(suppress_camera_move: bool) -> void:
	if suppress_camera_move or !_camera:
		return
	if _camera.is_camera_lock:
		# recenter the current selection
		_camera.move_to(null, 0, NULL_VECTOR3, Vector3.ZERO)
	else:
		# "reselection" means go here and center, even when camera lock is off
		_camera.move_to(_selection_manager.get_camera_target(), 0, NULL_VECTOR3, Vector3.ZERO)


func _on_camera_lock_changed(is_camera_lock: bool) -> void:
	if is_camera_lock:
		_camera.move_to(_selection_manager.get_camera_target(), 0, NULL_VECTOR3, Vector3.ZERO)


func _on_mouse_target_clicked(target: Object, _button_mask: int, _key_modifier_mask: int) -> void:
	# FIXME: mouse_target_clicked needs a camera_target: Node3D and selection: Object.
	# For now, these are both IVBody.
	if !_camera:
		return
	if _camera.is_camera_lock:
		var selection := target
		_selection_manager.select(selection) # moves camera via selection_changed signal
	else: # move camera directly
		var camera_target: Node3D = target
		# Cancel rotations, but keep relative position.
		_camera.move_to(camera_target, 0, NULL_VECTOR3, Vector3.ZERO)


func _on_mouse_dragged(drag_vector: Vector2, button_mask: int, key_modifier_mask: int) -> void:
	_drag_vector += drag_vector
	# FIXME34: Mac cmd?
#	if key_modifier_mask & KEY_MASK_CMD:
#		_drag_mode = cmd_drag
	if key_modifier_mask & KEY_MASK_CTRL:
		_drag_mode = ctrl_drag
	elif key_modifier_mask & KEY_MASK_ALT:
		_drag_mode = alt_drag
	elif key_modifier_mask & KEY_MASK_SHIFT:
		_drag_mode = shift_drag
	elif button_mask & MOUSE_BUTTON_MASK_RIGHT:
		_drag_mode = right_drag
	else:
		_drag_mode = left_drag


func _on_mouse_wheel_turned(is_up: bool, factor: float) -> void:
	# factor's unit varies by platform (see IVWorldController.mouse_wheel_turned), so cap one
	# event at a single notch: a web notch reads 3.0 in Chrome, which would triple its zoom rate.
	# Sub-notch steps still pass through, which is what a trackpad needs to scroll smoothly.
	var turn := minf(factor, 1.0) * _mouse_in_out_rate
	if is_up == _mouse_in_out_inverse:
		turn = -turn
	# A precise device sends many turns per frame and _process consumes one value.
	_mwheel_turning += turn


func _get_key_rate(move: int) -> float:
	match move:
		CameraMove.MOVE_IN, CameraMove.MOVE_OUT:
			return _key_in_out_rate
		CameraMove.ROLL_LEFT, CameraMove.ROLL_RIGHT:
			return _key_roll_rate
	if move < CameraMove.MOVE_IN:
		return _key_move_rate
	return _key_pitch_yaw_rate


# Where the camera comes to rest, the quantity a limit can stop the move short
# in: latitude, pitch from the target, or distance.
func _get_limited_quantity(move: int) -> float:
	match move:
		CameraMove.ORBIT_UP, CameraMove.ORBIT_DOWN:
			return _camera.get_resting_view()[0].y
		CameraMove.TURN_UP, CameraMove.TURN_DOWN:
			return _camera.get_resting_view()[1].x
		CameraMove.MOVE_IN, CameraMove.MOVE_OUT:
			var offset := _camera.get_resting_transform().origin - _camera.target.global_position
			return offset.length()
	return 0.0


func _on_viewport_size_changed(viewport_size: Vector2) -> void:
	_viewport_size = viewport_size


func _settings_listener(setting: StringName, value: Variant) -> void:
	match setting:
		&"camera_mouse_in_out_inverse":
			_mouse_in_out_inverse = value
		&"camera_mouse_in_out_rate":
			_mouse_in_out_rate = value * mouse_wheel_adj
		&"camera_mouse_move_rate":
			_mouse_move_rate = value * mouse_move_adj
		&"camera_mouse_pitch_yaw_rate":
			_mouse_pitch_yaw_rate = value * mouse_pitch_yaw_adj
		&"camera_mouse_roll_rate":
			_mouse_roll_rate = value * mouse_roll_adj
		&"camera_key_in_out_rate":
			_key_in_out_rate = value * key_in_out_adj
		&"camera_key_move_rate":
			_key_move_rate = value * key_move_adj
		&"camera_key_pitch_yaw_rate":
			_key_pitch_yaw_rate = value * key_pitch_yaw_adj
		&"camera_key_roll_rate":
			_key_roll_rate = value * key_roll_adj
