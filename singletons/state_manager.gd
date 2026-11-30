# state_manager.gd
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
extends Node

## Singleton [IVStateManager] maintains and exposes high-level simulator state.
##
## All properties, signals and methods here are about high-level simulator
## state. State signals follow immediately after changes in associated
## [IVStateManager] properties.[br][br]
##
## [b]Default expectation:[/b] state-changing methods here are main-thread
## only. A worker thread must use [method Object.call_deferred] to invoke any
## function unless its doc comment explicitly says it is thread-safe. Most are
## not.[br][br]
##
## The following signals are emitted by external [IVCoreInitializer] code during
## the first steps of project initialization. All are ordered except [signal
## core_init_object_instantiated] (which emits for each object):[br][br]
##
## [signal core_init_preinitialized][br]
## [signal core_init_object_instantiated](object: Object)[br]
## [signal core_init_init_refcounteds_instantiated][br]
## [signal core_init_program_objects_instantiated][br]
## [signal core_init_program_nodes_added][br]
## [signal core_init_finished][br][br]
##
## After above, the following ordered "startup" signals are managed by
## [IVStateManager] in coordination with [IVStateManager] properties. The first
## two always happen once on project run. The rest occur each time the physical
## system is built. All are paired with [signal state_changed]:[br][br]
##
## [signal core_initialized][br]
## [signal assets_preloaded][br]
## [signal about_to_build_system_tree](new_game: bool)[br]
## [signal system_tree_built](new_game: bool)[br]
## [signal system_tree_ready](new_game: bool)[br]
## [signal about_to_start_simulator](new_game: bool)[br]
## (Note: [signal IVGlobal.ui_dirty] emits here.)[br]
## [signal simulator_started][br][br]
##
## The following runtime, exit and quit signals are managed by [IVStateManager]
## in coordination with [IVStateManager] properties.
## All are paired with [signal state_changed] except [signal paused_changed]
## (unless that coincides with some other state change):[br][br]
##
## [signal run_state_changed](running: bool)[br]
## [signal paused_changed](paused_tree: bool, paused_by_user: bool)[br]
## [signal about_to_stop_before_quit][br]
## [signal about_to_free_for_quit][br]
## [signal about_to_free_procedural_nodes][br]
## [signal procedural_nodes_freed][br]
## [signal about_to_exit][br]
## [signal simulator_exited][br]
## [signal about_to_quit][br][br]
##
## Note that the plugin identifies "paused_by_user" as a special case of pause.
## All "user pauses" are tree pauses, but not all tree pauses are user pauses.
## A user pause is when the user explicitely pauses via GUI button or action
## key. A non-user pause is a pause for any other reason, e.g., when the main
## menu opens from a non-user-paused state.[br][br]
##
## Threads should be coordinated with the following signals (and related
## properties and methods):[br][br]
##
## [signal threads_state_changed][br]
## [signal threads_allowed][br]
## [signal threads_required_to_stop][br]
## [signal threads_finished][br][br]
##
## Multiplayer support is partial and work-in-progress. (It was added and
## working in Godot 3.x, but was never fully migrated to 4.x.) Some related API
## is present here but needs work. The intention is to have API that supports
## (but does NOT provide) an external
## [url=https://docs.godotengine.org/en/stable/tutorials/networking/high_level_multiplayer.html]
## NetworkLobby[/url].[br][br]
##
## [b]Important Class File Docs[/b][br][br]
##
## * [IVUniverseTemplate] for scene tree construction.[br]
## * [IVCoreInitializer] & [IVCoreSettings] for plugin init & settings.[br]
## * [IVGlobal] & [IVStateManager] for runtime state management.[br]
## * [IVBody] for the physical 3D world. (Also has roadmap details.)[br]
## * [IVOrbit] for orbital mechanics. (Has more roadmap for spacecraft thrust).


# Dev notes:
#
# Avoid adding new non-Godot class dependencies in this file if
# possible. We already have IVGlobal, IVStateAuxiliary and static utility
# classes, but these don't have any non-Godot dependencies.
#
# There is no NetworkLobby in base I, Voyager. It's is a very application-
# specific manager that you'll have to code yourself, but see:
# https://docs.godotengine.org/en/stable/tutorials/networking/high_level_multiplayer.html
# Be sure to set IVStateManager.network_state and emit [signal
# network_state_changed].



## "core_init_" signals are emitted during [IVCoreInitializer] processing before
## property updates here.
signal core_init_preinitialized()
## "core_init_" signals are emitted during [IVCoreInitializer] processing before
## property updates here.
signal core_init_object_instantiated(object: Object)
## "core_init_" signals are emitted during [IVCoreInitializer] processing before
## property updates here.
signal core_init_init_refcounteds_instantiated()
## "core_init_" signals are emitted during [IVCoreInitializer] processing before
## property updates here.
signal core_init_program_objects_instantiated()
## "core_init_" signals are emitted during [IVCoreInitializer] processing before
## property updates here.
signal core_init_program_nodes_added()
## "core_init_" signals are emitted during [IVCoreInitializer] processing before
## property updates here. DON'T USE THIS SIGNAL. Use [signal core_initialized]
## instead.
signal core_init_finished()
## Emitted after "init" and "program" objects have been instantiated and added
## to [member IVGlobal.program], "program" nodes have been added to the scene
## tree, and [member initialized_core] is set.
signal core_initialized()
## Emitted after [IVAssetPreloader] has finished loading assets and [member
## has_assets] is set. Always after [signal core_initialized] and the delay
## can be significant (asset preloading is the longest part of bootup).
signal assets_preloaded()
## Emitted after [member building_system] is set before system tree building
## begins for new or loaded game.
signal about_to_build_system_tree(new_game: bool)
## Emitted on game load. Note: Unlike the [IVSave] signal, this signal is
## guaranteed to emit before [signal system_tree_built].
signal game_loaded()
## Emitted after [member built_system] is set. Procedural [IVBody] and
## [IVSmallBodiesGroup] instances have been added for new or loaded game, but
## non-persisted "finish" nodes (models, rings, lights, HUD elements, etc.)
## are still being added, possibly on thread.
signal system_tree_built(new_game: bool)
## Emitted after [member ready_system] is set. The system tree is built and
## ready, including "finish" nodes added on thread.
signal system_tree_ready(new_game: bool)
## Emitted after [member started_or_about_to_start] is set. This is one frame
## after [signal system_tree_ready].
signal about_to_start_simulator(new_game: bool)
## Emitted after [member started] is set. This is several frames after [signal
## about_to_start_simulator] and 1 frame after [signal IVGlobal.ui_dirty].
signal simulator_started()
## Emitted immediately before [signal about_to_free_procedural_nodes] when
## quitting.
signal about_to_free_for_quit()
## Emitted immediately before procedural nodes are freed on exit, quit, and game
## load starting.
signal about_to_free_procedural_nodes()
## Emitted [constant PROCEDURAL_NODES_FREEING_DELAY] frames after procedural
## tree teardown. Allows queue_free() and other delays to resolve.
signal procedural_nodes_freed()
## Emitted immediately before the simulator stops for quit.
signal about_to_stop_before_quit()
## Emitted immediately before quit.
signal about_to_quit()
## Emitted immediately before exit.
signal about_to_exit()
## Emitted after the simulator exits.
signal simulator_exited()
## Emitted when the simulator starts or stops. The tree is always paused when
## the simulator is stopped. However, user pause does not stop the simulator.
signal run_state_changed(running: bool)
## Emitted when network state changes.
signal network_state_changed(network_state: NetworkState)
## Emitted after pause state changes for any reason. If [param paused_tree]
## is true, then [param paused_by_user] indicates whether the pause is due to
## user input.
signal paused_changed(paused_tree: bool, paused_by_user: bool)
## Emitted after state changes except pause (unless pause coincides with some
## other state change). Also not emitted durring [IVCoreInitializer] processing
## (see "core_init_" signals). This signal is often emitted immediately before a
## specific state signal (e.g., [signal core_initialized], [signal system_tree_ready],
## [signal simulator_started]), but always after the relevant "state" properties
## have been set.
signal state_changed()

## Emitted when [member threads_state] changes. Use with [method add_blocking_thread],
## [method remove_blocking_thread] and [method stop_threads_when_finished] to
## coordinate state changes with thread use. Emitted immediately before [signal
## threads_allowed], [signal threads_required_to_stop] and [signal threads_finished].
signal threads_state_changed(threads_state: ThreadsState)
## Emitted when it's OK to start threads that affect gamestate, immediately
## after [signal threads_state_changed].
signal threads_allowed()
## Emitted when [IVStateManager] or [IVSaveManager] is waiting for threads to
## finish for gamesave, exit, quit, etc., immediately after [signal
## threads_state_changed].
signal threads_required_to_stop()
## Emitted when all threads are finished in preparation for gamesave, exit,
## quit, etc., immediately after [signal threads_state_changed].
signal threads_finished()

# TODO?: one signal server_state_changed()
signal client_is_dropping_out(is_exit: bool)
signal server_about_to_stop(network_sync_type: int) # NetworkStopSync; server only
signal server_about_to_run() # server only


## Current state or requirement for threads that affect game state.
enum ThreadsState {
	STOPPED, ## Threads not allowed; ok for init, gamesave, exit, quit, etc.
	ALLOWED, ## OK to start threads that affect gamestate.
	REQUIRED_TO_STOP, ## Waiting for threads to finish (e.g., for gamesave).
}

## Multiplayer network role of this instance. Set externally by network code;
## affects which actions are allowed (see e.g. [method require_stop]).
enum NetworkState {
	NO_NETWORK,
	IS_SERVER,
	IS_CLIENT,
}

## Reason a network server is requesting all clients to stop. Used as the
## payload of [signal server_about_to_stop] so clients can synchronize. WIP
## multiplayer support.
enum NetworkStopSync {
	BUILD_SYSTEM,
	SAVE,
	LOAD,
	NEW_PLAYER, # needs save to enter in-progress game
	EXIT,
	QUIT,
	DONT_SYNC,
}


const DPRINT := false

## Number of process frames to wait after [signal about_to_free_procedural_nodes]
## before [signal procedural_nodes_freed] fires. Gives queued [code]queue_free[/code]
## calls time to complete so that downstream teardown does not race freeing nodes.
const PROCEDURAL_NODES_FREEING_DELAY := 5

## The simulator lifecycle as an automation client sees it: the signals that
## mark core initialized, simulator started, procedural state about to be freed
## (exit, quit or game load) and quitting, and the method that quits.
const AUTOMATION_LIFECYCLE: Dictionary[StringName, StringName] = {
	&"initialized": &"core_initialized",
	&"started": &"simulator_started",
	&"stopping": &"about_to_free_procedural_nodes",
	&"quitting": &"about_to_quit",
	&"quit": &"quit",
}
const AUTOMATION_USER_METHODS: Array[StringName] = [
	&"start",
	&"set_user_paused",
	&"can_user_pause",
	&"exit",
	&"quit",
]
const AUTOMATION_USER_PROPERTIES: Array[StringName] = [&"paused_by_user", &"started"]
const AUTOMATION_PROPERTIES: Array[StringName] = [
	&"paused_tree",
	&"initialized_core",
	&"has_assets",
	&"prestart",
	&"ok_to_start",
	&"building_system",
	&"built_system",
	&"ready_system",
	&"running",
	&"quitting",
	&"loading_game",
	&"loaded_game",
	&"network_state",
	&"show_splash_screen",
]


# All read-only!

## Scene tree paused state. Follows changes in [code]get_tree().paused[/code].
var paused_tree := true
## True if pause is due to user input. The tree might be paused for some other
## reason (e.g., the main menu is open). However, if [member paused_by_user] is
## true, then [member paused_tree] must be true.
var paused_by_user := false
## Set after "init" and "program" objects have been instantiated and added to
## [member IVGlobal.program], and "program" nodes have been added to the scene
## tree (followed by [signal core_initialized]).
var initialized_core := false
## Set after [IVAssetPreloader] has finished loading assets (followed by [signal
## assets_preloaded]). 
var has_assets := false
## Set true after [IVCoreInitializer] has finished and false before system tree
## building begins (for new or loaded game). Set true again after a game has
## exited. When booting up, [member has_assets] may not be true yet (see
## [member ok_to_start]).
var prestart := false
## Indicates whether it is safe to build a new system tree: [member prestart]
## and [member has_assets] are both true and no [method hold_start] is held. If
## true, it's also safe to load a gamesave file.
var ok_to_start := false
## Indicates whether a system tree is currently being built. This may be a new
## system or loaded system from a gamesave file. This property stays true until
## [member ready_system] is true.
var building_system := false
## Indicates whether a system tree has been built (new or loaded): specifically,
## procedural [IVBody] and [IVSmallBodiesGroup] instances have been added. It's
## possible that non-procedural "finish" nodes (models, rings, lights, HUD
## elements, etc.) are still being added, possibly on thread.
var built_system := false
## Indicates whether procedural nodes currently exist in the scene tree. Stays
## true until [constant PROCEDURAL_NODES_FREEING_DELAY] frames after
## [signal about_to_free_procedural_nodes].
var has_procedural_nodes := false
## True indicates that the system tree is built and ready, including "finish"
## nodes added on thread.
var ready_system := false
## Indicates whether the simulation is started or about to start (soon after
## [signal system_tree_ready]).
var started_or_about_to_start := false
## Indicates whether the simulation is started (soon after
## [signal about_to_start_simulator]).
var started := false
## Indicates whether the simulator is currently running (i.e., not stopped by
## [method require_stop]). Distinct from pause: a running tree may still be
## paused.
var running := false
## True from the start of [method quit] until the application exits.
var quitting := false
## True from the start of [method IVStateManager._on_aux_game_loading] until
## load completes; coincides with deserializing a save file.
var loading_game := false
## True if the current system tree was loaded from a save file (cleared on
## [method exit] or [method start]).
var loaded_game := false
## Current thread state; see [enum ThreadsState].
var threads_state := ThreadsState.STOPPED
## Current multiplayer network role; see [enum NetworkState].
var network_state := NetworkState.NO_NETWORK
## Use this property to set splash screen visibility on [signal state_changed].
## True until simulator started, or past it until every [method hold_splash_screen]
## is released. True again on exit.
var show_splash_screen := true
## [IVStateAuxiliary] component for class-specific state API.
var state_auxiliary := IVStateAuxiliary.new()

var _blocking_threads: Array[Thread] = [] # prevent gamesave, exit, etc., until cleared
var _objects_requiring_stop: Array[Object] = [] # require and hold stopped state
var _objects_holding_start: Array[Object] = [] # hold ok_to_start false
var _objects_holding_splash_screen: Array[Object] = [] # hold show_splash_screen true
var _stop_threads_when_finished := false
var _tree_build_counter := 0

@onready var _tree: SceneTree = get_tree()



func _ready() -> void:
	core_init_finished.connect(_on_core_initializer_finished)
	
	state_auxiliary.asset_preloader_finished.connect(_on_aux_asset_preloader_finished)
	state_auxiliary.about_to_free_procedural_nodes_for_load.connect(
			_on_aux_about_to_free_procedural_nodes_for_load)
	state_auxiliary.game_loading.connect(_on_aux_game_loading)
	state_auxiliary.game_loaded.connect(_on_aux_game_loaded)
	state_auxiliary.tree_building_count_changed.connect(_on_aux_tree_building_count_changed)
	
	IVGlobal.ui_dirty.connect(_on_ui_dirty)
	_tree.paused = true
	require_stop(self, -1, true)


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		_on_window_close_requested()
		return
	if what == NOTIFICATION_PAUSED:
		if paused_tree:
			return
	elif what == NOTIFICATION_UNPAUSED:
		if not paused_tree:
			return
	else:
		return
	paused_tree = not paused_tree
	paused_changed.emit(paused_tree, paused_by_user)



## Add on main thread before [method Thread.start] if you want certain
## functions (e.g., save/load) to wait until these are removed. This is
## essential for any thread that might change persist data used in gamesave.[br][br]
##
## WARNING: Don't call from a thread! Call from main thread before [method Thread.start].
func add_blocking_thread(thread: Thread) -> void:
	if !_blocking_threads.has(thread):
		_blocking_threads.append(thread)


## Call from main thread after your thread has finished, e.g., using
## [code]remove_blocking_thread.call_deferred(thread)[/code].[br][br]
##
## WARNING: Don't call from a thread!
func remove_blocking_thread(thread: Thread) -> void:
	if thread:
		_blocking_threads.erase(thread)
	if _stop_threads_when_finished and !_blocking_threads:
		_stop_threads_when_finished = false
		assert(!DPRINT or IVDebug.dprint("Threads state: STOPPED"))
		threads_state = ThreadsState.STOPPED
		threads_state_changed.emit(threads_state)
		threads_finished.emit()


## Generates a delayed [signal threads_finished] signal if/when there are no
## blocking threads. Called by [method require_stop] if not rejected.[br][br]
##
## Thread-safe: the function awaits the next process frame and signals on the 
## main thread.
func stop_threads_when_finished() -> void:
	await _tree.process_frame
	if !_stop_threads_when_finished:
		_stop_threads_when_finished = true
		remove_blocking_thread(null)


## Returns true if [member threads_state] == [enum ThreadsState].STOPPED.
## OK to start thread work.
func is_threads_allowed() -> bool:
	return threads_state == ThreadsState.ALLOWED


## Returns true if [member threads_state] == [enum ThreadsState].STOPPED.
## OK to handle unsafe (normally threaded) data, e.g., for game save.
func is_threads_stopped() -> bool:
	return threads_state == ThreadsState.STOPPED


## Set user paused. Does nothing if [member IVCoreSettings.disable_pause] == true
## or [member network_state] == NetworkState.IS_CLIENT.
func set_user_paused(pause: bool) -> void:
	if paused_by_user == pause:
		return
	if network_state == NetworkState.IS_CLIENT:
		return
	if IVCoreSettings.disable_pause:
		return
	paused_by_user = pause
	if !running or paused_by_user == _tree.paused:
		paused_changed.emit(paused_by_user, _tree.paused)
	else:
		_tree.paused = paused_by_user # emits paused_changed via _notification()


## Returns true if user-driven pause is currently allowed (i.e., not blocked
## by network role or [member IVCoreSettings.disable_pause]).[br][br]
##
## Thread-safe: pure read of two atomic primitives, no state change.
func can_user_pause() -> bool:
	if network_state == NetworkState.IS_CLIENT:
		return false
	if IVCoreSettings.disable_pause:
		return false
	return true


## network_sync_type used only if we are the network server.
## bypass_checks intended for this node & NetworkLobby; could break sync.
## Returns false if the caller doesn't have authority to stop the sim.
## "Stopped" means SceneTree is paused, the player is locked out from most
## input, and we have signaled "threads_required_to_stop" (any Threads added
## via add_blocking_thread() should then be removed as they finish).
## In many cases, you should yield to [signal threads_finished] after calling this.
func require_stop(who: Object, network_sync_type := -1, bypass_checks := false) -> bool:
	if !bypass_checks:
		if !IVCoreSettings.popops_can_stop_sim and who is Popup:
			return false
		if network_state == NetworkState.IS_CLIENT:
			return false
		elif network_state == NetworkState.IS_SERVER:
			if IVCoreSettings.limit_stops_in_multiplayer:
				return false
	if network_state == NetworkState.IS_SERVER:
		if network_sync_type != NetworkStopSync.DONT_SYNC:
			server_about_to_stop.emit(network_sync_type)
	assert(!DPRINT or IVDebug.dprint("require_stop", who, network_sync_type))
	if !_objects_requiring_stop.has(who):
		_objects_requiring_stop.append(who)
	if running:
		_stop_simulator()
	stop_threads_when_finished()
	return true


## Removes [param who] from the set of objects requiring the simulator to be
## stopped. The simulator runs again only after every previous [method
## require_stop] caller has called [method allow_run].
func allow_run(who: Object) -> void:
	assert(!DPRINT or IVDebug.dprint("allow_run", who))
	_objects_requiring_stop.erase(who)
	if running or _objects_requiring_stop:
		return
	if network_state == NetworkState.IS_SERVER:
		server_about_to_run.emit()
	_run_simulator()


## Holds [member ok_to_start] false, and so defers both a new or loaded game and
## the automatic start of a project without [member IVCoreSettings.wait_for_start],
## until [param who] calls [method release_start]. For boot work a system tree must
## not be built over, such as an [IVShaderWarmup] at
## [constant IVShaderWarmup.Trigger.ASSETS_PRELOADED].
func hold_start(who: Object) -> void:
	if _objects_holding_start.has(who):
		return
	_objects_holding_start.append(who)
	if !ok_to_start:
		return
	ok_to_start = false
	state_changed.emit()


## Removes [param who]'s [method hold_start]. [member ok_to_start] returns once
## every holder has released.
func release_start(who: Object) -> void:
	if !_objects_holding_start.has(who):
		return
	_objects_holding_start.erase(who)
	if _objects_holding_start or !prestart or !has_assets or quitting:
		return
	ok_to_start = true
	state_changed.emit()


## Holds [member show_splash_screen] true past [signal simulator_started] until
## [param who] calls [method release_splash_screen]. For work the splash or boot
## screen must keep covering after the simulator starts, such as an
## [IVShaderWarmup] at [constant IVShaderWarmup.Trigger.SIMULATOR_STARTED]. Call
## before the simulator starts: a hold cannot bring back a hidden splash screen.
func hold_splash_screen(who: Object) -> void:
	if !_objects_holding_splash_screen.has(who):
		_objects_holding_splash_screen.append(who)


## Removes [param who]'s [method hold_splash_screen]. [member show_splash_screen]
## goes false once every holder has released, if the simulator has started.
func release_splash_screen(who: Object) -> void:
	if !_objects_holding_splash_screen.has(who):
		return
	_objects_holding_splash_screen.erase(who)
	if _objects_holding_splash_screen or !started or !show_splash_screen:
		return
	show_splash_screen = false
	state_changed.emit()



## Build the system tree for a new game.
func start() -> void:
	assert(ok_to_start)
	ok_to_start = false
	loaded_game = false
	state_changed.emit()
	require_stop(self, NetworkStopSync.BUILD_SYSTEM, true)
	_set_about_to_build_system_tree(true)
	state_auxiliary.ready_for_system_tree_build.emit()
	_set_system_tree_built(true)


## Exit to splash screen. Set [param force_exit] = true to force exit without
## confirmation. Does nothing until [member ready_system], or if
## [member IVCoreSettings.disable_exit].
func exit(force_exit := false, following_server := false) -> void:
	# 
	if !ready_system or IVCoreSettings.disable_exit:
		return
	if !force_exit:
		if network_state == NetworkState.IS_CLIENT:
			IVGlobal.confirmation_required.emit("Disconnect from multiplayer game?", exit.bind(true))
			return
		elif IVPluginUtils.is_plugin_enabled("ivoyager_save"): # single player or network server
			IVGlobal.confirmation_required.emit(&"LABEL_EXIT_WITHOUT_SAVING", exit.bind(true))
			return
	if network_state == NetworkState.IS_CLIENT:
		if !following_server:
			client_is_dropping_out.emit(true)
	built_system = false
	ready_system = false
	started_or_about_to_start = false
	started = false
	running = false
	_tree.paused = true
	loaded_game = false
	show_splash_screen = true
	state_changed.emit()
	require_stop(self, NetworkStopSync.EXIT, true)
	await threads_finished
	about_to_exit.emit()
	about_to_free_procedural_nodes.emit()
	var universe: Node3D = IVGlobal.program[&"Universe"]
	IVTree.free_procedural_nodes_recursive(universe)
	for i in PROCEDURAL_NODES_FREEING_DELAY:
		await _tree.process_frame
	has_procedural_nodes = false
	state_changed.emit()
	procedural_nodes_freed.emit()
	IVGlobal.close_admin_popups_required.emit()
	await _tree.process_frame
	prestart = true
	ok_to_start = _objects_holding_start.is_empty()
	paused_by_user = false
	state_changed.emit()
	simulator_exited.emit()


## Quit the application. Set [param force_quit] = true to force quit without
## confirmation. Does nothing before [member prestart] or [member ready_system],
## or if [member IVCoreSettings.disable_quit]. Closing the window calls it if
## [member IVCoreSettings.route_window_close_to_quit].
func quit(force_quit := false) -> void:
	if !(prestart or ready_system) or IVCoreSettings.disable_quit:
		return
	if !force_quit:
		if network_state == NetworkState.IS_CLIENT:
			IVGlobal.confirmation_required.emit("Disconnect from multiplayer game?", exit.bind(true))
			return
		elif IVPluginUtils.is_plugin_enabled("ivoyager_save") and !prestart:
			IVGlobal.confirmation_required.emit(&"LABEL_QUIT_WITHOUT_SAVING", quit.bind(true))
			return
	if network_state == NetworkState.IS_CLIENT:
		client_is_dropping_out.emit(false)
	ok_to_start = false
	quitting = true
	state_changed.emit()
	about_to_stop_before_quit.emit()
	require_stop(self, NetworkStopSync.QUIT, true)
	await threads_finished
	
	# debugging leaked objects...
	#IVDebug.register_all_objects(get_viewport())
	
	about_to_free_for_quit.emit()
	about_to_free_procedural_nodes.emit()
	var universe: Node3D = IVGlobal.program[&"Universe"]
	IVTree.free_procedural_nodes_recursive(universe)
	for i in PROCEDURAL_NODES_FREEING_DELAY:
		await _tree.process_frame
	has_procedural_nodes = false
	state_changed.emit()
	procedural_nodes_freed.emit()
	about_to_quit.emit()
	print("Quitting...")
	assert(IVDebug.dprint_orphan_nodes())
	_tree.quit()


## Whether an automation client may use [param member] now: each method only
## when it would do something.
func is_automation_available(member: StringName) -> bool:
	match member:
		&"start":
			return ok_to_start
		&"set_user_paused":
			return started and can_user_pause()
		&"exit":
			return ready_system and not IVCoreSettings.disable_exit
		&"quit":
			return (prestart or ready_system) and not IVCoreSettings.disable_quit
	return true


# *****************************************************************************

func _on_core_initializer_finished() -> void:
	IVCoreSettings.assert_valid_settings()
	if IVCoreSettings.route_window_close_to_quit:
		_tree.auto_accept_quit = false
	initialized_core = true
	prestart = true
	state_changed.emit()
	core_initialized.emit()


func _on_window_close_requested() -> void:
	if _tree.auto_accept_quit or quitting:
		return
	if (prestart or ready_system) and !IVCoreSettings.disable_quit:
		quit()
		return
	# quit() would do nothing here, and the user still expects the window to close.
	_tree.quit()


func _on_aux_asset_preloader_finished() -> void:
	has_assets = true
	ok_to_start = _objects_holding_start.is_empty()
	state_changed.emit()
	assets_preloaded.emit()
	if IVCoreSettings.wait_for_start:
		return
	# Resuming on the state_changed from release_start() would build the tree
	# inside the holder's own release code, ahead of whatever it does next.
	while !ok_to_start:
		await _tree.process_frame
	start()


func _on_aux_about_to_free_procedural_nodes_for_load() -> void:
	about_to_free_procedural_nodes.emit()
	for i in PROCEDURAL_NODES_FREEING_DELAY:
		await _tree.process_frame
	has_procedural_nodes = false
	state_changed.emit()
	procedural_nodes_freed.emit()


func _on_aux_game_loading() -> void:
	prestart = false
	ok_to_start = false
	built_system = false
	loading_game = true
	loaded_game = true
	state_changed.emit()
	require_stop(self, NetworkStopSync.BUILD_SYSTEM, true)
	_set_about_to_build_system_tree(false)


func _on_aux_game_loaded(user_paused_on_load: bool) -> void:
	paused_by_user = user_paused_on_load
	loading_game = false
	state_changed.emit()
	game_loaded.emit()
	_set_system_tree_built(false)


func _on_aux_tree_building_count_changed(incr: int) -> void:
	_tree_build_counter += incr
	if incr > 0:
		return
	if _tree_build_counter == 0 and building_system:
		_set_system_tree_ready(not loaded_game)


func _set_about_to_build_system_tree(is_new_game: bool) -> void:
	prestart = false
	building_system = true
	has_procedural_nodes = true
	state_changed.emit()
	about_to_build_system_tree.emit(is_new_game)


func _set_system_tree_built(is_new_game: bool) -> void:
	built_system = true
	state_changed.emit()
	system_tree_built.emit(is_new_game)


func _set_system_tree_ready(is_new_game: bool) -> void:
	building_system = false
	loading_game = false
	ready_system = true
	state_changed.emit()
	system_tree_ready.emit(is_new_game)
	print("System tree ready...")
	await _tree.process_frame
	started_or_about_to_start = true
	state_changed.emit()
	about_to_start_simulator.emit(is_new_game)
	IVGlobal.close_admin_popups_required.emit() # main menu possible
	await _tree.process_frame
	allow_run(self)
	await _tree.process_frame
	IVGlobal.ui_dirty.emit()
	await _tree.process_frame
	started = true
	if !_objects_holding_splash_screen:
		show_splash_screen = false
	state_changed.emit()
	simulator_started.emit()


func _stop_simulator() -> void:
	# Project must ensure that state does not change during stop (in
	# particular, persist vars during save/load).
	print("Stop simulator")
	assert(!DPRINT or IVDebug.dprint("Threads state: REQUIRED_TO_STOP"))
	threads_state = ThreadsState.REQUIRED_TO_STOP
	threads_state_changed.emit(threads_state)
	threads_required_to_stop.emit()
	running = false
	if _tree.paused:
		paused_changed.emit(true, paused_by_user)
	else:
		_tree.paused = true # emits paused_changed via _notification()
	state_changed.emit()
	run_state_changed.emit(false)


func _run_simulator() -> void:
	print("Run simulator")
	running = true
	if paused_by_user == _tree.paused:
		paused_changed.emit(paused_by_user, paused_by_user)
	else:
		_tree.paused = paused_by_user # emits paused_changed via _notification()
	state_changed.emit()
	run_state_changed.emit(true)
	assert(!DPRINT or IVDebug.dprint("Threads state: ALLOWED"))
	threads_state = ThreadsState.ALLOWED
	threads_state_changed.emit(threads_state)
	threads_allowed.emit()


func _on_ui_dirty() -> void:
	paused_changed.emit(paused_tree, paused_by_user)
