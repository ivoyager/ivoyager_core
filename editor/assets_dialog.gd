# assets_dialog.gd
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
extends AcceptDialog
class_name IVAssetsDialog

## Editor-only AcceptDialog that prompts the user to install or update asset
## bundles at [code]res://addons/<bundle_name>[/code].
##
## Popped up by [IVEditorPlugin] when a bundle in [code][core_assets][/code] is
## missing or its version doesn't match the version its entry specifies.
## Pressing "Download" (or "Install", if every bundle comes from this computer)
## hands off to the assets loader.


const ASSETS_REPOSITORY := "https://github.com/ivoyager/asset_downloads"

## Dialog text heading the list of bundles.
const HEADER := "This project requires assets that are missing or out of date:\n\n"
## A bundle's line (with two [code]%s[/code] slots for bundle name and expected
## version) when its directory or its assets.cfg is missing.
const MISSING_FORMAT := "res://addons/%s is missing; expected %s.\n"
## A bundle's line (with three [code]%s[/code] slots for bundle name, present
## and expected versions) when it is present at the wrong version.
const MISMATCH_FORMAT := "res://addons/%s %s does not match expected %s.\n"
## Dialog text following the list of bundles (with two [code]%s[/code] slots for
## the button's text and "it" or "them").
const FOOTER := """
Press "%s" to install %s, replacing any present.

Press "Close" to manage assets manually.
"""

## Appended to the dialog body text. Stale files under
## [code]res://.godot/imported[/code] can make the editor skip a model's import,
## leaving it without its textures.
const IMPORT_NOTE := """
Note: leftover files in .godot/imported can convince the editor that a model is
already imported, so it loads without its textures. This is unlikely, but if a
model comes up broken, any one of these fixes it:
1. Select the model in the FileSystem dock and press "Reimport".
2. Delete that model's files in .godot/imported, then restart the editor.
3. Delete the whole .godot directory, then restart the editor.
"""

@onready var _close_button := add_cancel_button("Close")
@onready var _progress_bar: ProgressBar = %ProgressBar



func _ready() -> void:
	dialog_hide_on_ok = false
	set_unparent_when_invisible(true)
	confirmed.connect(_on_confirmed)
	canceled.connect(queue_free)
	(%RepositoryRTL as RichTextLabel).meta_clicked.connect(_on_meta_clicked)


## Sets the dialog body text and button. [param stale_bundles] maps each bundle's
## name to its [code][core_assets][/code] entry, with key
## [code]present_version[/code] added ("" if none is present).
func update_dialog(stale_bundles: Dictionary[String, Dictionary]) -> void:
	var label := %DialogLabel as Label
	var is_any_download := false
	label.text = HEADER
	for bundle_name in stale_bundles:
		var bundle := stale_bundles[bundle_name]
		var expected_version: String = bundle.version
		var present_version: String = bundle.present_version
		var source: String = bundle.source
		if source.begins_with("https://") or source.begins_with("http://"):
			is_any_download = true
		if present_version == "":
			label.text += MISSING_FORMAT % [bundle_name, expected_version]
		else:
			label.text += MISMATCH_FORMAT % [bundle_name, present_version, expected_version]
	ok_button_text = "Download" if is_any_download else "Install"
	label.text += FOOTER % [ok_button_text, "them" if stale_bundles.size() > 1 else "it"]
	label.text += IMPORT_NOTE
	(%RepositoryRTL as RichTextLabel).visible = stale_bundles.has("ivoyager_assets")


## Updates the progress bar; intended to be connected to the assets loader's
## [code]progress_changed[/code] signal.
func update_progress(progress: float) -> void:
	_progress_bar.value = progress


func _on_confirmed() -> void:
	get_ok_button().disabled = true
	_close_button.disabled = true
	_progress_bar.remove_theme_color_override(&"font_color")
	(%DownloadLabel as Label).remove_theme_color_override(&"font_color")


func _on_meta_clicked(_meta: Variant) -> void:
	OS.shell_open(ASSETS_REPOSITORY)
