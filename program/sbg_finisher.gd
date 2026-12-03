# sbg_finisher.gd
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
class_name IVSBGFinisher
extends RefCounted

## Adds non-persistant [IVSmallBodiesGroup]-associated nodes including orbits
## and positions visuals.
##
## Graphic nodes added here are not referenced anywhere else so can be fully
## replaced or left out by modifying script members here. Replacement classes
## must have compatable _init() signatures, taking the group. (Or, to change
## that, extend this class in [member IVCoreInitializer.program_refcounteds] and
## override its generator methods.)[br][br]
##
## All work here is the same whether this is a new game built from data tables
## or a loaded game built from file. In [member IVCoreSettings.headless_mode] it adds
## nothing.
##
## TODO: Thread build


## Overrides [member IVCoreSettings.use_threads] for this object. THREADS NOT
## IMPLEMENTED FOR THIS CLASS (YET).
var disable_threads := false
## replace with any Node3D.
var replacement_sbg_orbits_visual_class: Script
## replace with any Node3D.
var replacement_sbg_positions_visual_class: Script
## Adds no orbits visual, for a project that draws its groups' orbits itself.
var disable_sbg_orbits_visual := false
## Adds no positions visual, for a project that draws its groups' members itself.
var disable_sbg_positions_visual := false


var _use_threads: bool
var _state_auxiliary := IVStateManager.state_auxiliary


func _init() -> void:
	IVStateManager.core_initialized.connect(_on_core_inited)
	IVGlobal.get_tree().node_added.connect(_on_node_added)



func _on_core_inited() -> void:
	_use_threads = IVCoreSettings.use_threads and !disable_threads


func _on_node_added(node: Node) -> void:
	var sbg := node as IVSmallBodiesGroup
	if !sbg:
		return
	assert(!sbg.is_node_ready(), "Didn't expect IVSmallBodiesGroup to change parents in-game")
	
	# Count doesn't matter here, but might if we implement thread as for IVBody...
	_state_auxiliary.change_tree_building_count(1)
	if !IVCoreSettings.headless_mode:
		if !disable_sbg_orbits_visual:
			_add_sbg_orbits(sbg)
		if !disable_sbg_positions_visual:
			_add_sbg_positions(sbg)
	_state_auxiliary.change_tree_building_count(-1)


func _add_sbg_orbits(sbg: IVSmallBodiesGroup) -> void:
	var sbg_orbits_visual: Node3D
	if replacement_sbg_orbits_visual_class:
		@warning_ignore("unsafe_method_access")
		sbg_orbits_visual = replacement_sbg_orbits_visual_class.new(sbg)
	else:
		sbg_orbits_visual = IVSBGOrbitsVisual.new(sbg)
	var parent: Node3D = sbg.get_parent()
	parent.add_child(sbg_orbits_visual)


func _add_sbg_positions(sbg: IVSmallBodiesGroup) -> void:
	var sbg_positions_visual: Node3D
	if replacement_sbg_positions_visual_class:
		@warning_ignore("unsafe_method_access")
		sbg_positions_visual = replacement_sbg_positions_visual_class.new(sbg)
	else:
		sbg_positions_visual = IVSBGPositionsVisual.new(sbg)
	var parent: Node3D = sbg.get_parent()
	parent.add_child(sbg_positions_visual)
