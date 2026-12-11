# editor_plugin.gd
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
@tool
extends EditorPlugin

## EditorPlugin entry point for [code]ivoyager_core[/code].
##
## Adds autoloads and shader globals for ivoyager_core. You can change these
## by editing [code]res://ivoyager_override.cfg[/code] in your project
## directory. See [code]res://addons/ivoyager_core/ivoyager_core.cfg[/code] for
## base values and comments.[br][br]
##
## If you modify autoloads or shader globals, you'll need to disable and re-
## enable the plugin (or quit and restart the editor) for your changes to have
## effect.[br][br]
##
## The editor plugin also checks the presence and version of each asset bundle
## in [code][core_assets][/code], such as [code]ivoyager_assets[/code], and
## offers to install those missing or out of date (see [IVAssetsDialog]).


## Plugin names that must be enabled before [code]ivoyager_core[/code].
const REQUIRED_PLUGINS: Array[String] = ["ivoyager_units", "ivoyager_tables"]
## Project > Tools menu entry that opens [IVMapConvertDialog].
const MAP_CONVERT_MENU_ITEM := "Map Convert…"

var _config: ConfigFile # with overrides
var _autoloads: Dictionary[String, String] = {}
var _shader_globals: Dictionary[String, Dictionary] = {}



func _enter_tree() -> void:
	
	# Wait for required plugins...
	await get_tree().process_frame
	var wait_counter := 0
	while !_is_required_plugins_enabled():
		wait_counter += 1
		if wait_counter == 10:
			push_error("Enable required plugins before ivoyager_core: " + str(REQUIRED_PLUGINS))
			push_error("After enabling plugins above, you MUST disable & re-enable ivoyager_core!")
			return
		await get_tree().process_frame
	
	IVPluginUtils.print_plugin_name_and_version("ivoyager_core", " - https://ivoyager.dev")
	_process_ivoyager_cofig_files()
	# The editor's first file scan empties the UID database until it ends, and an
	# autoload added meanwhile fails to load every autoload from its UID.
	var filesystem := EditorInterface.get_resource_filesystem()
	while filesystem.is_scanning():
		await get_tree().process_frame
	_add_autoloads()
	_add_shader_globals()
	_handle_assets_update()
	add_tool_menu_item(MAP_CONVERT_MENU_ITEM, _open_map_convert_dialog)


func _exit_tree() -> void:
	# We don't remove shader globals here because it causes errors on startup
	# when they are used by external projects.
	print("Removing I, Voyager - Core (plugin)")
	remove_tool_menu_item(MAP_CONVERT_MENU_ITEM)
	_config = null
	_remove_autoloads()



func _is_required_plugins_enabled() -> bool:
	for plugin in REQUIRED_PLUGINS:
		if !EditorInterface.is_plugin_enabled(plugin):
			return false
	return true


func _process_ivoyager_cofig_files() -> void:
	_config = IVPluginUtils.get_ivoyager_config("res://addons/ivoyager_core/ivoyager_core.cfg")
	if !_config:
		push_error("Could not load config at res://addons/ivoyager_core/ivoyager_core.cfg")
		return
	
	# init project ivoyager_override.cfg if it doesn't exist
	if IVPluginUtils.config_exists("res://ivoyager_override.cfg"):
		return
	var dir := DirAccess.open("res://addons/ivoyager_core/")
	var err := dir.copy("res://addons/ivoyager_core/ivoyager_override_template.cfg",
			"res://ivoyager_override.cfg")
	if err != OK:
		push_error("Failed to make copy 'ivoyager_override.cfg' in the project directory")
		return
	print(
"""

*******************************************************************************
Created config 'ivoyager_override.cfg' in your project directory. Modify this
file to change the behavior of 'ivoyager_core' and other I, Voyager plugins.
*******************************************************************************

"""
	)


func _add_autoloads() -> void:
	for autoload_name in _config.get_section_keys("core_autoload"):
		var value: Variant = _config.get_value("core_autoload", autoload_name)
		if value: # could be null or "" to negate
			assert(typeof(value) == TYPE_STRING,
					"'%s' must specify a path as String" % autoload_name)
			_autoloads[autoload_name] = value
	for autoload_name in _autoloads:
#		await get_tree().process_frame
		var path := _autoloads[autoload_name]
		add_autoload_singleton(autoload_name, path)


func _remove_autoloads() -> void:
	for autoload_name: String in _autoloads:
		remove_autoload_singleton(autoload_name)
	_autoloads.clear()


func _add_shader_globals() -> void:
	for global_name in _config.get_section_keys("core_shader_globals"):
		var value: Variant = _config.get_value("core_shader_globals", global_name)
		if value: # could be null or {} to negate
			assert(typeof(value) == TYPE_DICTIONARY, "'%s' must specify a Dictionary" % global_name)
			_shader_globals[global_name] = value
	for global_name: String in _shader_globals:
		var dict: Dictionary = _shader_globals[global_name]
		ProjectSettings.set_setting("shader_globals/" + global_name, dict)
		# These don't show up in editor menu immediately, but are in project.godot
		# and show up in editor menu after restart.
	ProjectSettings.save() # Does this do anything...???


func _handle_assets_update() -> void:
	if !_config.has_section("core_assets"):
		return

	# Delay allows other Editor setup and is aesthetically pleasing...
	for i in 20:
		await get_tree().process_frame

	# Bundles missing or not at their expected version, with "present_version" added.
	var stale_bundles: Dictionary[String, Dictionary] = {}
	for bundle_name in _config.get_section_keys("core_assets"):
		var value: Variant = _config.get_value("core_assets", bundle_name)
		if !value: # could be null or {} to negate
			continue
		assert(typeof(value) == TYPE_DICTIONARY, "'%s' must specify a Dictionary" % bundle_name)
		var bundle: Dictionary = value
		var expected_version: String = bundle.version
		var present_version := ""
		var assets_config := IVPluginUtils.get_config("res://addons/%s/assets.cfg" % bundle_name)
		if assets_config and assets_config.has_section(bundle_name):
			present_version = assets_config.get_value(bundle_name, "version", "")
		if present_version == expected_version:
			print("Assets (res://addons/%s) %s is current...\n" % [bundle_name, present_version])
			continue
		bundle = bundle.duplicate()
		bundle.present_version = present_version
		stale_bundles[bundle_name] = bundle
	if !stale_bundles:
		return # We're good!

	# Don't popup download dialog while the plugins window or other exclusive
	# window is open (e.g., progress bar if the Editor is working on someting).
	var last_exclusive_window := get_last_exclusive_window()
	if last_exclusive_window != get_window(): # no exclusive popup window now
		last_exclusive_window.visibility_changed.connect(
				_popup_assets_dialog.bind(stale_bundles), CONNECT_ONE_SHOT)
		return

	_popup_assets_dialog(stale_bundles)


func _popup_assets_dialog(stale_bundles: Dictionary[String, Dictionary]) -> void:
	# Frame delay needed when opening after ProjectSettings/Plugins window closes...
	await get_tree().process_frame
	var assets_dialog: IVAssetsDialog = preload("assets_dialog.tscn").instantiate()
	assets_dialog.confirmed.connect(_init_assets_loader.bind(stale_bundles, assets_dialog))
	assets_dialog.update_dialog(stale_bundles)
	EditorInterface.popup_dialog_centered(assets_dialog)


func _init_assets_loader(stale_bundles: Dictionary[String, Dictionary],
		assets_dialog: IVAssetsDialog) -> void:
	var assets_loader := preload("assets_loader.gd").new(stale_bundles)
	assets_loader.progress_changed.connect(assets_dialog.update_progress)
	assets_loader.finished_or_failed.connect(assets_dialog.queue_free)
	add_child(assets_loader)


func _open_map_convert_dialog() -> void:
	var dialog := IVMapConvertDialog.new()
	dialog.conversions_ready.connect(_import_cube_strips)
	dialog.restart_requested.connect(_restart_after_map_convert)
	EditorInterface.popup_dialog_centered(dialog)


func _restart_after_map_convert() -> void:
	# The dialog and its SubViewport free deferred, and restart_editor() ends the process
	# on the spot — so restarting from the dialog itself leaks both at exit.
	await get_tree().process_frame
	await get_tree().process_frame
	EditorInterface.restart_editor()


func _import_cube_strips(paths: PackedStringArray) -> void:
	if paths.is_empty():
		return
	# The strips are already written; only the import is deferred, and for the same reason
	# as the body icons above — it must not run while the converter's SubViewport lives.
	await get_tree().process_frame
	await get_tree().process_frame
	IVCubeStripSaver.reimport(paths)
	print("Converted %d cubemap strip(s): %s" % [paths.size(), ", ".join(paths)])
