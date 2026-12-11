# assets_loader.gd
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
extends Node

## Editor-only node that installs asset bundles at
## [code]res://addons/<bundle_name>[/code], each from a download or from a zip
## file on this computer.
##
## Takes the bundles' [code][core_assets][/code] entries, described in
## [code]ivoyager_override_template.cfg[/code]. Self-starts when added to the
## tree, installs the bundles one at a time, replacing any present, and
## self-frees when done, restarting the editor if every bundle installed. Used
## by [IVEditorPlugin] together with [IVAssetsDialog].


## Emitted exactly once when every bundle has installed or failed — i.e., when
## this node is about to free itself.
signal finished_or_failed()
## Emitted as a download progresses; [param value] is an integer percentage
## from 0 to 100. Each download starts again from 0.
signal progress_changed(value: int)

## The directory each bundle is installed in, at [code]<bundle_name>/[/code].
const ADDONS_DIR := "res://addons/"


var _bundles: Dictionary[String, Dictionary]
var _http_request: HTTPRequest
var _size_bytes := 1.0
var _percent_downloaded := 0
var _chunk_downloaded := 0


## [param bundles] maps each bundle's name to its [code][core_assets][/code] entry.
func _init(bundles: Dictionary[String, Dictionary]) -> void:
	_bundles = bundles


func _ready() -> void:
	set_process(false)
	_install_bundles()


func _process(_delta: float) -> void:
	var bytes := _http_request.get_downloaded_bytes()
	var percent := mini(roundi(100 * bytes / _size_bytes), 100)
	if percent >= _chunk_downloaded + 10:
		_chunk_downloaded += 10
		print("%s%% downloaded (%.1f MiB)" % [_chunk_downloaded, bytes / 1048576.0])
	if percent >= _percent_downloaded:
		progress_changed.emit(percent)
		_percent_downloaded = percent



func _install_bundles() -> void:
	var failed_count := 0
	for bundle_name in _bundles:
		var installed: bool = await _install_bundle(bundle_name, _bundles[bundle_name])
		if !installed:
			failed_count += 1
	finished_or_failed.emit()
	if failed_count:
		push_warning("%s of %s asset bundles did not install (see errors above). Restart the editor"
				% [failed_count, _bundles.size()] + " to import those that did.")
		queue_free()
		return
	await get_tree().process_frame
	await get_tree().process_frame
	queue_free() # restart_editor() frees the plugins, and this node with them
	EditorInterface.restart_editor()


func _install_bundle(bundle_name: String, bundle: Dictionary) -> bool:
	var version: String = bundle.version
	var source: String = bundle.source
	var is_download := source.begins_with("https://") or source.begins_with("http://")
	var zip_path: String
	if is_download:
		print("\nDownloading %s %s from\n%s" % [bundle_name, version, source])
		var size_mib: float = bundle.get("size_mib", 0.0)
		zip_path = await _download(source, OS.get_temp_dir().path_join(bundle_name + ".zip"),
				size_mib)
		if !zip_path:
			return false
	else:
		zip_path = _expand_path(source)
		print("\nInstalling %s %s from\n%s" % [bundle_name, version, zip_path])
		if !FileAccess.file_exists(zip_path):
			push_error("Could not install %s: no file at %s" % [bundle_name, zip_path])
			return false
	var installed: bool = await _replace_assets(bundle_name, zip_path)
	if is_download:
		print("Removing temporary download file ", zip_path)
		DirAccess.remove_absolute(zip_path)
	if installed:
		_check_installed_version(bundle_name, version)
	return installed


# Returns the downloaded file's path, or "" if the download failed.
func _download(url: String, file_path: String, size_mib: float) -> String:
	print("to temporary file %s..." % file_path)
	_http_request = HTTPRequest.new()
	_http_request.download_file = file_path
	_http_request.use_threads = true
	add_child(_http_request)
	_size_bytes = maxf(size_mib, 1.0) * 1048576.0
	_percent_downloaded = 0
	_chunk_downloaded = 0
	progress_changed.emit(0)
	var error := _http_request.request(url)
	if error != OK:
		push_error("Could not start the download; error = %s" % error)
		_free_http_request()
		return ""
	set_process(true)
	var response: Array = await _http_request.request_completed
	set_process(false)
	_free_http_request()
	var result: int = response[0]
	var response_code: int = response[1]
	print("HTTPRequest completed; response_code = %s" % response_code)
	if result == HTTPRequest.RESULT_SUCCESS and response_code == 200:
		progress_changed.emit(100)
		return file_path
	# A private repository answers 404 to a request that isn't signed in, as a
	# missing file does, and this loader signs in nowhere.
	push_error("Could not download %s; result = %s, response_code = %s%s" % [url, result,
			response_code, " (no such file, or not public)" if response_code == 404 else ""])
	DirAccess.remove_absolute(file_path)
	return ""


func _free_http_request() -> void:
	_http_request.queue_free()
	_http_request = null


func _replace_assets(bundle_name: String, zip_path: String) -> bool:
	var zip_reader := ZIPReader.new()
	var error := zip_reader.open(zip_path)
	if error != OK:
		push_error("Could not open zip archive at %s" % zip_path)
		return false

	# Checked before anything is removed, so a wrong zip leaves the present
	# assets alone.
	var zip_root := bundle_name + "/"
	var zip_entries := zip_reader.get_files()
	for zip_entry in zip_entries:
		if !zip_entry.begins_with(zip_root) or zip_entry.split("/").has(".."):
			push_error("Could not install %s from %s: it holds %s, outside directory %s"
					% [bundle_name, zip_path, zip_entry, zip_root])
			zip_reader.close()
			return false

	var assets_dir := ADDONS_DIR + bundle_name
	if DirAccess.dir_exists_absolute(assets_dir):
		# EditorFileSystem's scan thread walks the tree we are about to gut.
		while EditorInterface.get_resource_filesystem().is_scanning():
			await get_tree().process_frame
		_remove_existing_assets(assets_dir)

	print("Uncompressing new %s..." % bundle_name)
	var count := 0
	for zip_entry in zip_entries:
		if zip_entry.ends_with("/"): # is directory
			continue
		var file_data := zip_reader.read_file(zip_entry)
		var file_path := ADDONS_DIR + zip_entry
		var dir_path := file_path.get_base_dir()
		if !DirAccess.dir_exists_absolute(dir_path):
			DirAccess.make_dir_recursive_absolute(dir_path)
		var file := FileAccess.open(file_path, FileAccess.WRITE)
		if !file:
			push_error("Could not open file for write at %s" % file_path)
			zip_reader.close()
			return false
		file.store_buffer(file_data)
		count += 1
	zip_reader.close()
	print("Added %s files to %s" % [count, assets_dir])
	return true


# Per file, and notified to EditorFileSystem, because its cleanup of
# res://.godot/imported is gated on the file's ".import" still being present —
# a directory delete takes that with it, stranding the cached imports. The next
# install then finds them intact, skips reimporting, and glTF scenes never
# re-extract their textures.
func _remove_existing_assets(assets_dir: String) -> void:
	print("Removing old %s..." % assets_dir)
	var resource_filesystem := EditorInterface.get_resource_filesystem()
	var removed_count := 0
	for file_path in _get_files_recursive(assets_dir):
		if file_path.ends_with(".import") or file_path.ends_with(".uid"):
			continue # EditorFileSystem removes these with the file they describe
		if DirAccess.remove_absolute(file_path) != OK:
			push_error("Could not remove file at %s" % file_path)
			continue
		resource_filesystem.update_file(file_path)
		removed_count += 1
	_remove_directory_recursive(assets_dir)
	print("Removed %s files from %s" % [removed_count, assets_dir])


# A zip whose assets.cfg names another version installs, but the editor plugin
# then offers it again at every start.
func _check_installed_version(bundle_name: String, expected_version: String) -> void:
	var assets_dir := ADDONS_DIR + bundle_name
	var assets_config := IVPluginUtils.get_config(assets_dir.path_join("assets.cfg"))
	var installed_version := ""
	if assets_config and assets_config.has_section(bundle_name):
		installed_version = assets_config.get_value(bundle_name, "version", "")
	if installed_version != expected_version:
		push_warning("%s/assets.cfg gives version '%s', where [core_assets] expects '%s'"
				% [assets_dir, installed_version, expected_version])
		return
	print("New or updated assets have been added at %s." % assets_dir)


static func _get_files_recursive(dir_path: String) -> PackedStringArray:
	var file_paths := PackedStringArray()
	for file_name in DirAccess.get_files_at(dir_path):
		file_paths.append(dir_path.path_join(file_name))
	for subdir_name in DirAccess.get_directories_at(dir_path):
		file_paths.append_array(_get_files_recursive(dir_path.path_join(subdir_name)))
	return file_paths


static func _remove_directory_recursive(dir_path: String) -> void:
	for file_name in DirAccess.get_files_at(dir_path):
		DirAccess.remove_absolute(dir_path.path_join(file_name))
	for subdir_name in DirAccess.get_directories_at(dir_path):
		_remove_directory_recursive(dir_path.path_join(subdir_name))
	DirAccess.remove_absolute(dir_path)


# The source path syntax that ivoyager_override_template.cfg documents.
static func _expand_path(path: String) -> String:
	path = path.replace("\\", "/")
	if path == "~" or path.begins_with("~/"):
		var home_variable := "USERPROFILE" if OS.get_name() == "Windows" else "HOME"
		path = OS.get_environment(home_variable).replace("\\", "/") + path.substr(1)
	var regex := RegEx.create_from_string("\\$\\{(\\w+)\\}")
	for regex_match in regex.search_all(path):
		path = path.replace(regex_match.get_string(), OS.get_environment(regex_match.get_string(1)))
	return path
