# exposure_manager.gd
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
class_name IVExposureManager
extends Node

## Physical light with a software compensating camera: per-frame CPU metering
## drives a relative exposure so bodies filling a significant screen fraction
## are correctly exposed while stars and the Milky Way dim (or vanish) exactly
## as a real camera's image would.
##
## The photometric frame is the star field's: catalog V magnitudes through the
## camera PSF model ([IVPSFSettings]), anchored by
## [constant IVPhotometry.MAG0_ILLUMINANCE]. One member welds everything else to
## that frame - [member background_peak_magnitude_per_arcsec2], the surface
## brightness of the background panorama's brightest texel - from which this
## node derives [member sky_energy] (the panorama's physical energy_multiplier)
## and [member gain] (rendered units per unit luminance). Sunlight, the sun
## disc, ambient and emission then follow from catalog data with no per-source
## tuning.[br][br]
##
## [member exposure] is RELATIVE: 1.0 is the authored empty-sky look, and the
## camera RESTS fully dark-adapted at 2^[member exposure_max_ev] above it -
## the empty-sky and deep-night state. Metering only ever pulls exposure DOWN
## from that rest: sunlit bodies pull hardest (stars vanish over inner-system
## bodies), dim outer bodies less, starlit night terrain barely or not at all.
## The lit and dark portions of a body meter as separate candidates, each with
## its own surface luminance weighted by its own share of screen area, so
## adaptation responds to how much lit surface is in the view - not to phase
## geometry, and not to the star, whose disc clips white at any scene exposure
## and so meters only when it grows into the subject. A project meters content
## of its own through [method add_metering_provider].[br][br]
##
## Metering and adaptation produce [member auto_exposure_ev]; what is applied
## is 2^([member auto_exposure_ev] or [member manual_exposure_ev], per
## [member auto], plus [member exposure_adjustment_ev]). The defaults - auto,
## no adjustment - make [member exposure] the metered result itself.[br][br]
##
## Writers and readers, one frame-consistent set per frame:[br]
## - Writes the [code]iv_exposure[/code] shader global, which every photometric
##   shader multiplies into its self-luminous output (stars, sun point and
##   disc, sky panorama) - and [code]iv_emission_luminance_scale[/code]
##   ([member exposure] x [member gain]), which renders an emission map at the
##   cd/m^2 its shells.tsv emission_luminance column asserts, paired with
##   [code]iv_emission_energy_scale[/code] (0.0 while active), which retires
##   the by-eye emission_energy_multiplier channel, and [code]iv_limb_scale[/code]
##   (0.0 while active, 1.0 otherwise), the gate on the atmosphere shells' by-eye
##   taste multipliers: the physical parameters alone render under physical light.[br]
## - Drives the Environment ambient energy per frame (starlight level x
##   [member exposure]), on the [WorldEnvironment] that
##   [member IVCoreInitializer.tree_program_nodes] indexes as
##   [code]WorldEnvironment[/code]: engine ambient then compensates StandardMaterial3D
##   craft models, and [IVSunOcclusionManager]'s ambient_light feed hands the
##   same value to the custom body shaders, which rebuild it with no further
##   exposure factor.[br]
## - [IVDynamicLight] reads the statics to carry exposure in
##   [code]light_energy[/code], so lit surfaces need no shader term (and
##   unshaded HUD elements are untouched by construction).[br]
## - [IVShellsModel] sun-mode reads the statics for the disc's physical
##   surface brightness and the disc/point handoff.[br]
## - On activation this node captures and replaces the by-eye scene values it
##   supersedes (starmap energy, Environment ambient, and the Compatibility
##   tonemap_exposure offset, which post-multiplies HUD and is retired while
##   active); deactivation restores the captured values.[br][br]
##
## Processes at priority -1, BEFORE the camera, lights and body visuals (0):
## metering consumes only camera-relative distances (origin-shift invariant),
## and this ordering hands lights, sun visuals, and the shader global one
## consistent exposure for the same rendered frame. The cost is metering on the
## previous frame's settled geometry - the same one-frame-lag convention as
## [IVDynamicLight]'s occlusion factor.[br][br]
##
## Gating: [member IVCoreSettings.enable_physical_light] false (default) erases
## this node from [IVCoreInitializer] - zero cost, statics stay inert. When the
## node exists, the cached user setting [code]&"physical_light"[/code] toggles
## the system at runtime. Activation requires
## [member IVCoreSettings.dynamic_lights].[br][br]
##
## Caveat, single star: metering illuminates every body from the camera's
## star, consistent with the one-star limit documented in
## [code]_sun_occlusion.gdshaderinc[/code].[br][br]
##
## Caveat, icon capture: [code]iv_exposure[/code] is a rendering-server global,
## so [IVBody2DCaptureManager] SubViewport captures are exposed by it too.
## Toggle the physical_light user setting off before capturing icons (dev tool;
## inert outside source runs).[br][br]
##
## A viewer overrides metering through [member auto], [member manual_exposure_ev]
## and [member exposure_adjustment_ev], or asks for a body to be shown properly
## with [method set_exposure]. See [i]The viewer's exposure[/i] in
## PHOTOMETRIC_MODEL.md.

## Emitted when [member auto], [member manual_exposure_ev] or
## [member exposure_adjustment_ev] changes, whatever changed it, so a control
## showing them stays true.
signal overrides_changed()

## Default [member background_peak_magnitude_per_arcsec2], separated out so
## [method compute_sky_energy] can be called without this node.
const DEFAULT_BACKGROUND_PEAK_MAGNITUDE_PER_ARCSEC2 := 20.0
## The fixed exposure with physical light off, and 2^[member exposure_max_ev] at
## its default - so a project running without the compensating camera renders
## every self-luminous source at the same level this one rests at, and toggling
## the system changes what the camera RESPONDS to rather than how bright the sky
## is. Duplicated as the [code]iv_exposure[/code] default in ivoyager_core.cfg,
## which is what a project gets with this node erased; the two must agree.
const INACTIVE_EXPOSURE := 2.0
## The range of [member exposure_adjustment_ev], in EV.
const ADJUSTMENT_MIN_EV := -6.0
const ADJUSTMENT_MAX_EV := 6.0

const AUTOMATION_USER_METHODS: Array[StringName] = [&"set_exposure"]
const AUTOMATION_METHODS: Array[StringName] = [&"get_body_exposure_ev", &"get_exposure_ev"]
const AUTOMATION_PROPERTIES: Array[StringName] = [
	&"auto",
	&"manual_exposure_ev",
	&"exposure_adjustment_ev",
	&"reset_overrides_on_camera_move",
]

## Current relative exposure; the value written to the [code]iv_exposure[/code]
## shader global. [constant INACTIVE_EXPOSURE] whenever inactive. Read-only.
static var exposure := INACTIVE_EXPOSURE
## The metered and adapted auto exposure, in EV relative to the authored sky
## look (log2 of the exposure it alone would apply): rests at
## [member exposure_max_ev] fully dark-adapted and falls as metering pulls
## exposure down. Updated every frame while active, whether or not
## [member auto] is true. Read-only.
static var auto_exposure_ev := 0.0
## True while the system is applied (core setting + user setting + activation
## requirements all satisfied). Read-only.
static var physical_active := false
## Rendered units per unit internal luminance, derived from [IVPSFSettings]
## and the anchor; 0.0 until first activation. Read-only.
static var gain := 0.0
## The background panorama's physical energy_multiplier (at exposure 1.0),
## derived from [IVPSFSettings] and the anchor; 0.0 until first activation.
## Read-only.
static var sky_energy := 0.0

## If false, [member manual_exposure_ev] replaces the metered result. Metering
## runs either way, so [member auto_exposure_ev] stays live and a return to
## auto resumes without a settling delay. Setting it false folds
## [member exposure_adjustment_ev] into [member manual_exposure_ev], which leaves
## the exposure in force unchanged.
var auto := true:
	set(value):
		if auto == value:
			return
		auto = value
		if !auto and exposure_adjustment_ev != 0.0:
			manual_exposure_ev += exposure_adjustment_ev # emits
			exposure_adjustment_ev = 0.0 # emits
		overrides_changed.emit()
## The exposure applied while [member auto] is false, in EV relative to the
## authored sky look; ignored otherwise. A GUI taking manual control should
## seed this from [member auto_exposure_ev] so the view does not jump.
var manual_exposure_ev := 0.0:
	set(value):
		if manual_exposure_ev == value:
			return
		manual_exposure_ev = value
		overrides_changed.emit()
## Added to [member auto_exposure_ev], within [constant ADJUSTMENT_MIN_EV] and
## [constant ADJUSTMENT_MAX_EV]. This is the viewer's exposure compensation
## rather than something the camera adapts to, so it applies instantly. Held at
## 0.0 while [member auto] is false: a manual exposure is set whole, in
## [member manual_exposure_ev].
var exposure_adjustment_ev := 0.0:
	set(value):
		value = clampf(value, ADJUSTMENT_MIN_EV, ADJUSTMENT_MAX_EV) if auto else 0.0
		if exposure_adjustment_ev == value:
			return
		exposure_adjustment_ev = value
		overrides_changed.emit()
## If true, [member auto] and [member exposure_adjustment_ev] return to their
## defaults whenever the camera begins a move ([signal IVCamera.move_started]: a
## selection, a view, a composition, a change of tracking or up lock), so a
## viewer's override lasts for the view it was made in. The camera's own drags,
## keys and nudges don't end it. False by default. Where true, the user setting
## [code]&"auto_exposure_on_move"[/code] (the Options row "Auto Exposure on Move",
## default on) lets the user opt out.
var reset_overrides_on_camera_move := false

## The absolute anchor: V surface brightness (mag/arcsec^2) represented by the
## background panorama's brightest texel (value 1.0). Initial value from
## photographic photometry of the brightest extended bulge patches (Sgr/Sct
## star clouds, ~19.5-20.5) pending measured refinement against LMC/SMC/M31
## levels in the shipped map.
var background_peak_magnitude_per_arcsec2 := DEFAULT_BACKGROUND_PEAK_MAGNITUDE_PER_ARCSEC2
## Rendered value a fully-metered body's mean luminance lands at (mid-exposure
## target, in [0, 1] display terms).
var metering_key := 0.5
## Screen-area fraction at which a body begins to influence metering. The
## weight ramp runs in LOG fraction space between here and
## [member meter_fraction_full], so the transition spreads evenly across the
## decades between the two edges (approach distance factor
## sqrt(full/start)) rather than bunching against the upper edge.
var meter_fraction_start := 1e-5
## Screen-area fraction at which a body fully drives metering (this is the
## "how much screen before the camera fully compensates" knob).
var meter_fraction_full := 0.005
## Screen-area fraction at which the star's disc begins to influence metering
## (with [member star_meter_fraction_full], a much later ramp than the body
## one). The star's disc clips white at any scene exposure, so it is never
## "lit surface" to adapt to; it meters only once it grows into the subject
## of the view. Without the later onset, a sun speck in (or near) frame
## black-crushes the scene: Mercury's day side metered ~5 EV under its own
## target, and night-side approaches stayed dark until the sun crossed the
## limb, then jumped.
var star_meter_fraction_start := 0.005
## Screen-area fraction at which the star's disc fully drives metering (a
## deliberate close approach; VIEW_ZOOM framing is ~0.2).
var star_meter_fraction_full := 0.2
## Screen-area fraction at which an atmosphere limb begins to hold its shell's
## [code]limb_exposure_ceiling[/code] (with [member limb_meter_fraction_full],
## a far later ramp than the body one). The fraction is the limb shell's own
## on-screen area scaled by the share of the limb that is sunlit, forward-scattering
## and inside the frame, so what it measures is the LIMB as a subject and not the
## body: zoom inside the ring, pan it out of frame, or swing round to where the sun
## is behind the camera, and the ceiling releases entirely.
## The late ramp is the "how much more readily than a disc may a limb clip"
## knob - the camera compensates for a limb only where the limb is the view.
var limb_meter_fraction_start := 0.05
## Screen-area fraction at which an atmosphere limb fully holds its shell's
## [code]limb_exposure_ceiling[/code]; see [member limb_meter_fraction_start].
## Roughly the body framed at the default view zoom with its lit limb in frame.
var limb_meter_fraction_full := 0.5
## The screen-edge gate on a body's DISC candidates: a body's own surface influences
## exposure only while its disc is actually inside the frame, ramping from zero
## as the disc crosses the frame edge to full influence when its center is this
## fraction of the frame dimension inside. Panning toward a bright body, it
## enters the frame still overexposed and compensation completes as it moves
## in; an off-frame sun cannot black-crush the view. A candidate for something
## that stands OUTSIDE the disc — a ring, a limb — carries its own gate on its
## own geometry instead, so such a body still meters with its disc off frame.
var meter_edge_fraction := 0.15
## The screen-edge gate on the limb ring's own samples (taken at the limb's
## foot), standing in for
## [member meter_edge_fraction] on that one candidate: how far inside the frame
## a piece of lit limb must sit to count in full. Wider than the body gate
## because it does a second job - centrality, which is half of what makes a
## limb the subject of a view rather than something at its corner. At 0.5 only
## a ring through the middle of the frame counts at all.
var limb_meter_edge_fraction := 0.25
## Exposure adaptation rate (EV/s) when darkening (a bright body entering).
## In WALL-CLOCK seconds, not [IVUnits]: an adaptation rate describes the
## viewer's eye, not the simulation, so [method _process] divides its delta by
## [member Engine.time_scale] and this rate is measured against that. Scaling it
## by [constant IVUnits.SECOND] would be the bug, not the fix.
var adapt_darken_ev_per_second := 16.0
## Exposure adaptation rate (EV/s) when brightening (bright body leaving); see
## [member adapt_darken_ev_per_second] for why this is not an [IVUnits] quantity.
var adapt_brighten_ev_per_second := 8.0
## Target jumps larger than this (EV) apply instantly - camera teleports and
## view restores snap rather than adapt.
var snap_ev_threshold := 6.0
## Albedo assumed for bodies without an [code]albedo[/code] table value.
var default_albedo := 0.3
## The LIT ring face's metering level: the bright ring's SCATTERING STRENGTH,
## times the ring system's [code]scattering_scale[/code]. The candidate
## multiplies it by CPU mirrors of the ring shader's slab geometry and phase
## function, whose product near opposition well exceeds any Lambert sphere's
## albedo - which is why lit rings clip white when only the globe meters.
## Anchored at the bright-ring level rather than the ring mean so metering
## protects the B-ring highlights; the fainter rings then render mid-dim, as
## real photographs show them. Derived from the shipped Saturn assets by
## dividing the brightest radiance the shader produces over the whole radial
## profile by the geometry term the manager uses - for this face the SATURATED
## LIMIT, the term being monotone in optical depth, which makes the number nearly
## independent of opening angle (1.173 to 1.210 across the whole range the
## openness ramp below gives the candidate weight, so one number costs 0.02 EV at
## worst). Re-derive it with scratch/rings/meter_albedos.py whenever the asset,
## [code]scattering_scale[/code] or [code]unlit_level[/code] moves: it is not a
## property of the rings but of the built file, and a stale pair is a flat
## exposure error with nothing to announce it.
var ring_meter_albedo := 1.19
## The same for the UNLIT face, whose term has an interior peak instead. The peak
## sits at optical depth mu, so as the rings close it walks out of the outer B ring
## and into the C ring and the implied anchor swings with it: 1.515 at 26.7 deg,
## 0.898 at 16, and about 1.05 from 12 down. One number therefore costs 0.38 EV at
## worst on this face, which the openness ramp does NOT cover - both extremes sit
## at full weight - so the value is the minimax over that range rather than a
## median, and the alternative to accepting it is a per-mu table. It is comparable
## with the lit face's, which is not the accident it looks: both faces take the
## same phase term, and an unlit view is only reachable at a large phase angle, so
## the phase level is what makes that face dim. The unlit face needs its own
## candidate at all because it is not the faint object it looks like from the lit
## side - an optically thin ring transmits nearly as much as it reflects, so the C
## ring and the Cassini Division come through bright there while the B ring goes
## dark.
var ring_meter_unlit_albedo := 1.17
## Ring openness - the sine of the camera's elevation above the ring plane -
## below which the rings begin to hand the meter back, and above which they hold
## it in full. A ring system closing toward edge-on is the same problem as a
## planet going to crescent, and takes the same two-part answer: its screen AREA
## is already in the ramp above, and this is the SHAPE term beside it, the exact
## counterpart of [member nightside_onset_lit_fraction]. Area alone cannot do the
## job - it carries only one power of the foreshortening against a ramp that
## spans decades: measured with this ramp disabled, and the globe out of frame so
## the rings alone hold the meter, the exposure sits within half a stop of its
## metered value from a 12 deg opening down to 0.5 and then dumps 13.9 stops
## between 0.2 deg and the plane, which is the flash. With the ramp the same 17.6
## stops run from 8 deg to 1.5. Purely a taste setting: a ring at a low opening is
## a bright line, and this is how readily the camera stops the whole frame down
## for one.
var ring_meter_onset_openness := 0.2
## Ring openness below which the rings hold no metering at all; see
## [member ring_meter_onset_openness], whose ramp ends here. The default spans
## one decade, 11.5 deg of opening down to 1.15.
var ring_meter_full_openness := 0.02
## The camera's fully dark-adapted exposure, in EV above the authored sky
## look (exposure 1.0): the RESTING exposure with nothing metered - the empty
## sky far from any body - and the bound that night-side metering rides to,
## so deep night and deep space are one continuous state. Metering only ever
## pulls exposure DOWN from here. 0.0 rests at the authored sky look (night
## sides stay black); the physical camera would keep adapting until starlit
## terrain is mid-exposed (~9-11 EV depending on albedo), blowing out the
## Milky Way on the way.
var exposure_max_ev := 1.0
## Shapes the exposure path across the metering weight ramp: 1.0 spends EV
## uniformly across the (log-space) screen-fraction ramp, which reads as
## instant saturation on zoom-out - a fully-metered body has only ~1 EV of
## headroom before clipping white while the stars need the last several EV, so
## the body blows out in a tick of the wheel and stars then crawl in. Higher
## values hold near the metered exposure longer (a gradual climb into
## overexposure) and spend the star-revealing EV quickly at the small-fraction
## end.
var meter_transition_exponent := 2.0
## Visible lit disc fraction below which night adaptation begins. With more
## lit surface than this in view, the lit surface fully holds its daylight
## exposure; below it, the hold releases (in log space) down to
## [member nightside_full_lit_fraction], so exposure responds to how much lit
## surface remains in view and dark-side terrain and stars emerge while the
## sun is still well above the limb. The default begins the walk into night
## right past half phase.
var nightside_onset_lit_fraction := 0.5
## Visible lit disc fraction below which the camera is fully dark-adapted (at
## [member exposure_max_ev]) and the remaining crescent overexposes freely.
## The default reaches full night while the sun is still a few degrees above
## the limb at low altitude.
var nightside_full_lit_fraction := 0.05
## Angular width of the horizon fade on a body's visible lit area: close in,
## the lit crescent sinks behind the horizon just past the terminator, and
## this is how much orbital travel spans that geometric cutoff. It trims the
## tail of the night transition - most of the adaptation comes earlier, from
## the lit fraction falling through the ramp above.
var nightside_twilight_angle := 20.0 * IVUnits.DEG
## Integrated starlight illuminance for ambient, in internal units
## (~2e-4 lux; sky-integrated V-band starlight). Also the illuminance floor of
## body metering: a fully dark body meters as starlit terrain, which is what
## exposure rides toward (up to [member exposure_max_ev]) on a night side.
var ambient_starlight_illuminance := 2e-4 * IVUnits.CANDELA / IVUnits.METER ** 2
## A project's own luminances for a body's lit and dark surfaces, for one that draws bodies
## in a band other than V. Called as [code]override.call(body, illuminance, shadow_fraction)[/code]
## with the star's illuminance at the body and the share of it not eclipsed, it returns
## [code]Vector2(lit, dark)[/code] in the units [method get_candidate_exposure_ev] takes, or a
## negative [code]x[/code] for a body to meter as Core meters it, by its albedo. Each candidate
## keeps its own weighting; only the luminances change. Unset, every body meters by its albedo.
var body_luminance_override := Callable()

var _camera: Camera3D
var _star: IVBody
var _world_environment: WorldEnvironment
var _starmap_material: ShaderMaterial # exists only after assets_preloaded
var _transition_dirty := true # settings are cached before _ready; apply on first frame
var _snap_next := false
var _warned_off_nominal := false
var _captured_starmap_energy := NAN
var _captured_ambient_energy := NAN
var _captured_tonemap_exposure := NAN
var _ambient_energy_base := 0.0 # Environment ambient at exposure 1.0; x exposure per frame
var _ring_meter_data: Dictionary[StringName, Vector2] = {} # body name -> (inner, outer) radius
var _ring_photometry: Dictionary[StringName, PackedFloat64Array] = {} # -> the shader's own cells
var _ring_meter_data_built := false
var _limb_geometry: Dictionary[StringName, Vector2] = {} # body name -> (disc, shell) radius
var _exposure_ceilings: Dictionary[StringName, Array] = {} # body name -> [(shell radius, ceiling)]
var _limb_ceilings: Dictionary[StringName, float] = {} # body name -> limb_exposure_ceiling
# Bodies with a candidate reaching outside their own disc; see _get_metering_target().
var _wide_candidate_bodies: Dictionary[StringName, bool] = {}
var _shell_meter_data_built := false
var _metering_providers: Array[Callable] = []


func _ready() -> void:
	process_priority = -1 # before camera/lights/visuals (0); see class doc
	_world_environment = IVGlobal.program.get(&"WorldEnvironment")
	IVGlobal.current_camera_changed.connect(_on_current_camera_changed)
	IVGlobal.camera_tree_changed.connect(_on_camera_tree_changed)
	IVStateManager.about_to_free_procedural_nodes.connect(_clear_procedural)
	IVStateManager.assets_preloaded.connect(_on_assets_preloaded)
	IVSettingsManager.changed.connect(_settings_listener)
	var psf_settings := _get_psf_settings()
	if psf_settings:
		psf_settings.changed.connect(_on_psf_settings_changed)


func _exit_tree() -> void:
	_deactivate()


func _process(delta: float) -> void:
	# Activation/deactivation applies here rather than in the settings listener:
	# a toggle while a PAUSABLE-universe project is paused must not write into a
	# scene whose lights and visuals are frozen.
	if _transition_dirty:
		_apply_transition()
	if !physical_active:
		return
	var time_scale := Engine.time_scale
	if time_scale > 0.0:
		delta /= time_scale # adaptation rates are wall-clock
	_update_auto_exposure(_get_metering_target(), delta)
	_apply_exposure()


# *****************************************************************************
# The viewer's exposure

## Returns the exposure in force, in EV relative to the authored sky look:
## [member auto_exposure_ev] or [member manual_exposure_ev], per [member auto],
## plus [member exposure_adjustment_ev]. [member exposure] is 2 to this power
## from the next frame.
func get_exposure_ev() -> float:
	return (auto_exposure_ev if auto else manual_exposure_ev) + exposure_adjustment_ev


## Returns the exposure, in EV relative to the authored sky look, that renders
## [param body]'s sunlit surface at the metering key, as auto exposure renders a
## lit body that fills the view; for a star, its disc. NAN while physical light
## is inactive.
func get_body_exposure_ev(body: IVBody) -> float:
	const LOG_2 := 0.6931471805599453
	if !physical_active or !_star or gain <= 0.0:
		return NAN
	var star_absolute_magnitude := _get_star_absolute_magnitude()
	if is_nan(star_absolute_magnitude):
		return NAN
	var luminance := 0.0
	if body.flags & IVBody.BodyFlags.BODYFLAGS_STAR:
		luminance = IVPhotometry.get_star_disc_luminance(
				star_absolute_magnitude + body.image_magnitude_offset, body.mean_radius)
	else:
		var star_vector := _star.global_position - body.global_position
		var star_distance := star_vector.length()
		var illuminance := IVPhotometry.get_illuminance_from_apparent_magnitude(
				IVPhotometry.get_apparent_magnitude(star_absolute_magnitude, star_distance))
		var shadow_fraction := IVSunOcclusionManager.get_parent_shadow_fraction(body, _star,
				star_vector, star_distance)
		luminance = _get_body_luminances(body, illuminance, shadow_fraction).x
	if luminance <= 0.0:
		return NAN
	return log(metering_key / (luminance * gain)) / LOG_2


## Sets the camera's exposure as a viewer asks for it. With [param expose_for],
## a body's name, it holds the exposure that shows that body's sunlit surface
## properly ([method get_body_exposure_ev]), as for a thin crescent or a body at
## the edge of the view, which auto exposure lets blow out on purpose. With ""
## (the default) the camera meters the view itself. [param adjustment_ev] is added
## either way, in stops from -6 to 6: + brighter, - darker; held for a body, it
## is folded into the manual exposure. Each call sets the whole exposure, so pass
## the body again to brighten or darken one held for it. Where
## [member reset_overrides_on_camera_move] is set, the camera meters again,
## unadjusted, from its next move to a new view.[br][br]
##
## Returns [code]{"auto": bool, "exposure_ev": float, "adjustment_ev": float}[/code]:
## whether the camera meters, the exposure in force in EV relative to the
## authored sky look ([method get_exposure_ev]), and the adjustment on top of
## metering (0.0 when held for a body).
func set_exposure(expose_for := &"", adjustment_ev := 0.0) -> Dictionary:
	adjustment_ev = clampf(adjustment_ev, ADJUSTMENT_MIN_EV, ADJUSTMENT_MAX_EV)
	if expose_for:
		var body: IVBody = IVBody.bodies.get(expose_for)
		if !body:
			return {"_error": {"code": 3, "message": "No body named '%s'" % expose_for}}
		var body_ev := get_body_exposure_ev(body)
		if is_nan(body_ev):
			return {"_error": {"code": 5,
					"message": "Exposure is fixed while physical light is off"}}
		exposure_adjustment_ev = 0.0
		manual_exposure_ev = body_ev + adjustment_ev
		auto = false
	else:
		auto = true
		exposure_adjustment_ev = adjustment_ev
	return {"auto": auto, "exposure_ev": snappedf(get_exposure_ev(), 0.01),
			"adjustment_ev": exposure_adjustment_ev}


## Whether an automation client may use [param member] now: exposure is the
## camera's only while physical light is active.
func is_automation_available(member: StringName) -> bool:
	match member:
		&"set_exposure", &"get_body_exposure_ev", &"get_exposure_ev":
			return physical_active
	return true


## Adds a metering input for content of a project's own, which the candidates here (bodies,
## their rings, shell ceilings) cannot see: a swarm, a local scene. [param provider] takes the
## camera this node meters and its viewport size, and returns a [PackedFloat64Array] of
## triples, each a candidate surface: its luminance, in internal units; the share of the
## frame's area it covers; and its view factor, from 0.0 to 1.0, how far inside the frame it
## sits, as a body's disc has one ([member meter_edge_fraction]). This node meters each triple
## as it does a body's lit surface, the view factor times the weight on the
## [member meter_fraction_start] - [member meter_fraction_full] ramp, the lowest exposure of all
## candidates winning: so a small surface, or one at the frame's edge, blows out as a body does.
## A surface sampled as the ring and limb candidates are passes its in-frame share as the
## fraction and 1.0. A ceiling asserted rather than metered is the luminance
## [code]metering_key / (exposure * gain)[/code].[br][br]
##
## Called on the main thread once a frame while physical light is active, inside metering:
## keep it cheap, and do expensive work elsewhere. See [i]A project's own lighting[/i] in
## PHOTOMETRIC_MODEL.md.
func add_metering_provider(provider: Callable) -> void:
	if !_metering_providers.has(provider):
		_metering_providers.append(provider)


## Removes a provider [method add_metering_provider] added.
func remove_metering_provider(provider: Callable) -> void:
	_metering_providers.erase(provider)


## Returns the exposure, in EV relative to the authored sky look, that one candidate surface
## alone meters the camera to, given as [method add_metering_provider] takes it: the
## dark-adapted rest, [member exposure_max_ev], where it is too dim, too small or too far out
## of the frame to pull exposure down. NAN while physical light is inactive.
func get_candidate_exposure_ev(luminance: float, screen_fraction: float, view_factor := 1.0
		) -> float:
	const LOG_2 := 0.6931471805599453
	if !physical_active or gain <= 0.0:
		return NAN
	var rest_exposure := 2.0 ** exposure_max_ev
	return log(_get_surface_exposure(luminance, screen_fraction, view_factor, log(rest_exposure),
			rest_exposure)) / LOG_2


# *****************************************************************************
# Transitions & derived photometry


func _apply_transition() -> void:
	_transition_dirty = false
	var activate: bool = IVSettingsManager.get_setting(&"physical_light")
	if activate == physical_active:
		return
	if activate:
		if !IVCoreSettings.dynamic_lights:
			push_warning("IVExposureManager: physical light requires IVCoreSettings.dynamic_lights"
					+ "; staying inactive")
			return
		if !_recompute_photometry():
			return
		_build_ring_meter_data()
		_build_shell_meter_data()
		_capture_and_apply_scene_values()
		# The atmosphere's output is I/F riding light_energy like a surface; no rebase. The
		# global only gates the shells' nonphysical taste multipliers off (see _atmosphere.gdshaderinc).
		RenderingServer.global_shader_parameter_set(&"iv_limb_scale", 0.0)
		RenderingServer.global_shader_parameter_set(&"iv_emission_energy_scale", 0.0)
		_snap_next = true
		physical_active = true
	else:
		_deactivate()


func _deactivate() -> void:
	if physical_active:
		_restore_scene_values()
		physical_active = false
	exposure = INACTIVE_EXPOSURE
	auto_exposure_ev = 0.0
	_neutralize_shader_globals()


## Returns false (with warning) if prerequisites are missing.
func _recompute_photometry() -> bool:
	var psf_settings := _get_psf_settings()
	if !psf_settings:
		push_warning("IVExposureManager: no PSFSettings in IVGlobal.program; staying inactive")
		return false
	if !_warned_off_nominal and (psf_settings.intensity_gamma != 1.0
			or psf_settings.fov_compensation != 1.0):
		_warned_off_nominal = true
		push_warning("IVExposureManager: IVPSFSettings intensity_gamma/fov_compensation differ "
				+ "from 1.0; the physical calibration assumes the photometric values")
	sky_energy = compute_sky_energy(background_peak_magnitude_per_arcsec2)
	var anchor_luminance := IVPhotometry.get_luminance_from_surface_brightness(
			background_peak_magnitude_per_arcsec2)
	gain = sky_energy / anchor_luminance
	return true


func _capture_and_apply_scene_values() -> void:
	if _world_environment and _world_environment.environment:
		var environment := _world_environment.environment
		if is_nan(_captured_ambient_energy):
			_captured_ambient_energy = environment.ambient_light_energy
		if IVGlobal.is_gl_compatibility and is_nan(_captured_tonemap_exposure):
			# The by-eye Compatibility brightness offset is a post-tonemap stage
			# that also brightens HUD; the physical chain replaces it.
			_captured_tonemap_exposure = environment.tonemap_exposure
			environment.tonemap_exposure = 1.0
		_apply_ambient()
	_apply_starmap_energy()


func _restore_scene_values() -> void:
	if _world_environment and _world_environment.environment:
		var environment := _world_environment.environment
		if !is_nan(_captured_ambient_energy):
			environment.ambient_light_energy = _captured_ambient_energy
			_captured_ambient_energy = NAN
		if !is_nan(_captured_tonemap_exposure):
			environment.tonemap_exposure = _captured_tonemap_exposure
			_captured_tonemap_exposure = NAN
	if _starmap_material and !is_nan(_captured_starmap_energy):
		_starmap_material.set_shader_parameter(&"energy_multiplier", _captured_starmap_energy)
		_captured_starmap_energy = NAN


func _apply_ambient() -> void:
	# The Environment is the single ambient authority while active: the
	# occlusion manager re-reads it each frame and feeds the ambient_light
	# uniform to the custom body shaders, and engine ambient delivers the same
	# value to StandardMaterial3D craft models. The energy therefore carries
	# exposure itself (rewritten each frame in _apply_exposure) - the fed
	# uniform is applied by receivers with NO further exposure factor. Color is
	# left as authored (a chromaticity choice, not a level).
	_ambient_energy_base = ambient_starlight_illuminance / PI * gain
	if _world_environment and _world_environment.environment:
		_world_environment.environment.ambient_light_energy = _ambient_energy_base * exposure


## Lazy: the starmap sky exists only after assets_preloaded, and only if the
## project adds one at all.
func _apply_starmap_energy() -> void:
	if !_starmap_material:
		_find_starmap_material()
		if !_starmap_material:
			return
	var current_var: Variant = _starmap_material.get_shader_parameter(&"energy_multiplier")
	if is_nan(_captured_starmap_energy) and typeof(current_var) == TYPE_FLOAT:
		var current: float = current_var
		_captured_starmap_energy = current
	_starmap_material.set_shader_parameter(&"energy_multiplier", sky_energy)


## Ring metering geometry from rings.tsv, built once on first activation
## (tables are fully postprocessed long before any runtime toggle).
func _build_ring_meter_data() -> void:
	if _ring_meter_data_built:
		return
	_ring_meter_data_built = true
	if !IVTableData.table_n_rows.has(&"rings"):
		return
	for row in IVTableData.get_n_rows(&"rings"):
		var inner_radius := IVTableData.get_db_float(&"rings", &"inner_radius", row)
		var outer_radius := IVTableData.get_db_float(&"rings", &"outer_radius", row)
		# The same cells rings.gdshader takes, so the mirror cannot drift from the render.
		var photometry := PackedFloat64Array([
			IVTableData.get_db_float(&"rings", &"back_phase", row),
			IVTableData.get_db_float(&"rings", &"forward_phase", row),
			IVTableData.get_db_float(&"rings", &"forward_level", row),
			IVTableData.get_db_float(&"rings", &"opposition_surge", row),
			IVTableData.get_db_float(&"rings", &"opposition_width", row),
			IVTableData.get_db_float(&"rings", &"clumping", row),
		])
		var ring_bodies: Array[StringName] = IVTableData.get_db_array(&"rings", &"bodies", row)
		for ring_body_name: StringName in ring_bodies:
			_ring_meter_data[ring_body_name] = Vector2(inner_radius, outer_radius)
			_ring_photometry[ring_body_name] = photometry
			_wide_candidate_bodies[ring_body_name] = true


func _build_shell_meter_data() -> void:
	# What the camera needs per shell, from one walk of the shells table (the tables, not
	# IVAssetPreloader, which holds a lazily modelled body's resources only once it is
	# seen): every shell's exposure_ceiling, and, for a body with an atmosphere limb shell,
	# its disc and shell radii and that shell's limb_exposure_ceiling, which rides on those
	# rather than on the body.
	if _shell_meter_data_built:
		return
	_shell_meter_data_built = true
	if !IVTableData.table_n_rows.has(&"shells"):
		return
	for table in IVCoreSettings.body_tables:
		for row in IVTableData.get_n_rows(table):
			var shell_tags: Array = IVTableData.get_db_array(table, &"shells", row)
			if shell_tags.is_empty():
				continue
			var body_name := IVTableData.get_db_entity_name(table, row)
			var mean_radius := IVTableData.get_db_float(table, &"mean_radius", row)
			if !(mean_radius > 0.0):
				continue
			var surface_scale := 1.0
			var limb_row := -1
			var limb_scale := 1.0
			var ceilings: Array[Vector2] = []
			for tag: String in shell_tags:
				var shell_row := IVTableData.get_row(StringName("SHELL_%s_%s" % [body_name, tag]))
				if shell_row == -1:
					continue
				var shell_scale := 1.0
				if IVTableData.db_has_value(&"shells", &"scale", shell_row):
					shell_scale = IVTableData.get_db_float(&"shells", &"scale", shell_row)
				if IVTableData.get_db_bool(&"shells", &"shell0", shell_row):
					surface_scale = shell_scale
				elif IVTableData.get_db_string_name(&"shells", &"shader", shell_row) == &"atmosphere_limb_shader":
					limb_row = shell_row
					limb_scale = shell_scale
				if IVTableData.db_has_value(&"shells", &"exposure_ceiling", shell_row):
					ceilings.append(Vector2(mean_radius * shell_scale,
							IVTableData.get_db_float(&"shells", &"exposure_ceiling", shell_row)))
			if ceilings:
				_exposure_ceilings[body_name] = ceilings
				_wide_candidate_bodies[body_name] = true
			if limb_row == -1:
				continue
			_limb_geometry[body_name] = Vector2(mean_radius * surface_scale,
					mean_radius * limb_scale)
			# The Off tier of Atmosphere Quality draws no limb to hold a ceiling for.
			if (IVTableData.db_has_value(&"shells", &"limb_exposure_ceiling", limb_row)
					and !IVGraphicsManager.is_atmosphere_off_session):
				_limb_ceilings[body_name] = IVTableData.get_db_float(&"shells",
						&"limb_exposure_ceiling", limb_row)
				_wide_candidate_bodies[body_name] = true


func _find_starmap_material() -> void:
	if !_world_environment or !_world_environment.environment:
		return
	var sky := _world_environment.environment.sky
	if !sky:
		return
	var sky_material := sky.sky_material
	if sky_material is ShaderMaterial:
		_starmap_material = sky_material


## The background panorama's [code]energy_multiplier[/code] at exposure 1.0, from
## [IVPSFSettings] and [param peak_magnitude_per_arcsec2]. This is the star field's
## own photometry evaluated on the panorama, so it is what puts the two on one
## brightness scale - a sky authored by eye instead sits at whatever factor against
## the stars it was picked at, and moves out of agreement whenever a PSF value does.
## Static and self-resolving so a project running WITHOUT physical light can still
## author its sky here ([IVWorldEnvironment]); the default argument is what such a
## caller gets, this node's own anchor being unreachable when the node is erased.
static func compute_sky_energy(
		peak_magnitude_per_arcsec2 := DEFAULT_BACKGROUND_PEAK_MAGNITUDE_PER_ARCSEC2) -> float:
	# The star chain's fov/resolution compensation is exactly the inverse pixel
	# solid angle of the PSF (a fixed-f-number camera), so the panorama's level
	# reduces to the star photometry evaluated at the map's per-texel equivalent
	# magnitude - the anchor minus 2.5*log10 of the reference pixel's arcsec^2.
	# omega_ref uses the same reference fov and viewport height the star
	# shaders compensate against, which is what makes the result view-invariant.
	var psf_settings := _get_psf_settings()
	if !psf_settings:
		return 0.0
	var arcsec_per_pixel := (psf_settings.fov_reference_deg * 3600.0
			/ IVBodyPSF.get_reference_viewport_height())
	var omega_ref := arcsec_per_pixel * arcsec_per_pixel
	var psf_area := TAU * psf_settings.psf_sigma * psf_settings.psf_sigma
	return (psf_settings.intensity_scale * psf_area * omega_ref
			* 10.0 ** (0.4 * (psf_settings.intensity_faint_mag - peak_magnitude_per_arcsec2)))


static func _get_psf_settings() -> IVPSFSettings:
	var psf_settings_var: Variant = IVGlobal.program.get(&"PSFSettings")
	if psf_settings_var is IVPSFSettings:
		return psf_settings_var
	return null


# *****************************************************************************
# Metering


## Returns the target exposure for the current frame's view: the dark-adapted
## rest 2^exposure_max_ev with nothing metered, pulled down toward the
## strongest weighted candidate otherwise.
func _get_metering_target() -> float:
	var rest_exposure := 2.0 ** exposure_max_ev
	if !_camera or !_star:
		return rest_exposure
	var star_absolute_magnitude := _get_star_absolute_magnitude()
	if is_nan(star_absolute_magnitude) or gain <= 0.0:
		return rest_exposure
	var viewport := _camera.get_viewport()
	if !viewport:
		return rest_exposure
	var view_size := viewport.get_visible_rect().size
	if view_size.x <= 0.0 or view_size.y <= 0.0:
		return rest_exposure
	var tan_half_fov := tan(deg_to_rad(_camera.fov) * 0.5)
	var aspect := view_size.x / view_size.y
	# Disc area over screen area: PI * theta^2 / (4 * tan^2(fov/2) * aspect).
	var fraction_per_theta_sq := PI / (4.0 * tan_half_fov * tan_half_fov * aspect)
	var star_position := _star.global_position
	var camera_position := _camera.global_position
	var log_rest := log(rest_exposure)
	var min_exposure := rest_exposure
	for body_name: StringName in IVBody.bodies:
		var body := IVBody.bodies[body_name]
		if !body.visible or body.mean_radius <= 0.0:
			continue
		var camera_vector := body.global_position - camera_position
		var camera_distance := camera_vector.length()
		if camera_distance <= 0.0:
			continue
		var angular_radius := minf(body.mean_radius / camera_distance, 1.0)
		var screen_fraction := fraction_per_theta_sq * angular_radius * angular_radius
		if body.flags & IVBody.BodyFlags.BODYFLAGS_STAR:
			if body != _star:
				continue
			# A star hidden behind a body must not meter (on a night side the
			# sun is occluded by the planet itself); an area term (one-frame
			# lag, same convention as IVDynamicLight).
			var star_weight := _get_ramp_weight(
					screen_fraction * IVSunOcclusionManager.camera_sun_visible_fraction,
					star_meter_fraction_start, star_meter_fraction_full)
			if star_weight > 0.0: # the screen-edge gate (below), paid only where it can matter
				star_weight *= _get_view_factor(body.global_position, angular_radius,
						view_size, tan_half_fov, aspect)
			if star_weight <= 0.0:
				continue
			var disc_luminance := IVPhotometry.get_star_disc_luminance(
					star_absolute_magnitude + body.image_magnitude_offset, body.mean_radius)
			min_exposure = minf(min_exposure, _get_candidate_exposure(disc_luminance,
					star_weight, log_rest, rest_exposure))
			continue
		# Both disc candidates ramp on a share of this fraction, so a disc under the ramp's
		# start meters nothing, and needs neither the projection below nor any photometry -
		# which is most bodies in any view.
		var is_wide_candidate := _wide_candidate_bodies.has(body_name)
		if screen_fraction <= meter_fraction_start and !is_wide_candidate:
			continue
		# Screen-edge gate (a weight factor on every candidate): metering
		# responds only to what is in the frame. A body behind the camera or
		# beyond a frame edge - the sun above and behind, most of all - must
		# not drag exposure, and a body panning IN arrives still overexposed,
		# completing compensation meter_edge_fraction inside the frame.
		var view_factor := _get_view_factor(body.global_position, angular_radius,
				view_size, tan_half_fov, aspect)
		# This gate is the DISC's, and every candidate below multiplies by it or by a gate
		# of its own, so it can only skip the body outright where nothing of it reaches
		# outside that disc. A ring stands more than twice the globe's radius out and an
		# atmosphere shell stands above it, and skipping here on the disc alone is what
		# kept Saturn's rings from metering with the rings filling the frame and the globe
		# panned off the side.
		if view_factor <= 0.0 and !is_wide_candidate:
			continue
		var star_vector := star_position - body.global_position
		var star_distance := star_vector.length()
		if star_distance <= 0.0:
			continue
		# The lit and dark portions meter as separate candidates: each with
		# the luminance OF that surface (not a disc average diluted by phase)
		# weighted by ITS OWN screen area. Exposure therefore responds to how
		# much lit surface is in view: the lit candidate holds daylight
		# exposure only while lit area holds significant screen fraction, and
		# releases along the same ramp as any shrinking body - well before
		# the sun reaches the limb - while never overexposing a half-lit
		# face the way disc-average metering does.
		var lit_visible := _get_lit_visible_fraction(body, star_vector, star_distance,
				camera_vector, camera_distance)
		var apparent_magnitude := IVPhotometry.get_apparent_magnitude(
				star_absolute_magnitude, star_distance)
		var illuminance := IVPhotometry.get_illuminance_from_apparent_magnitude(
				apparent_magnitude)
		var shadow_fraction := IVSunOcclusionManager.get_parent_shadow_fraction(body, _star,
				star_vector, star_distance)
		# Ambient starlight is the floor of both candidates: eclipse shadow
		# removes sunlight, not starlight, matching the shaders.
		var luminances := _get_body_luminances(body, illuminance, shadow_fraction)
		var lit_luminance := luminances.x
		# The lit candidate's hold weakens as the lit share of the disc falls
		# (the nightside_*_lit_fraction ramp): lit AREA alone collapses within
		# a few degrees of the terminator, which read as an abrupt plunge;
		# the lit disc FRACTION falls gradually across the whole back swing.
		var lit_hold := _get_ramp_weight(lit_visible, nightside_full_lit_fraction,
				nightside_onset_lit_fraction)
		var lit_weight := view_factor * lit_hold * _get_ramp_weight(
				screen_fraction * lit_visible, meter_fraction_start, meter_fraction_full)
		if lit_weight > 0.0 and lit_luminance > 0.0:
			min_exposure = minf(min_exposure, _get_candidate_exposure(lit_luminance,
					lit_weight, log_rest, rest_exposure))
		var dark_luminance := luminances.y
		var dark_weight := view_factor * _get_ramp_weight(screen_fraction * (1.0 - lit_visible),
				meter_fraction_start, meter_fraction_full)
		if dark_weight > 0.0 and dark_luminance > 0.0:
			min_exposure = minf(min_exposure, _get_candidate_exposure(dark_luminance,
					dark_weight, log_rest, rest_exposure))
		if _ring_meter_data.has(body_name):
			min_exposure = minf(min_exposure, _get_ring_candidate_exposure(body,
					_ring_meter_data[body_name], _ring_photometry[body_name], camera_vector,
					camera_distance, star_vector, star_distance, illuminance, shadow_fraction,
					fraction_per_theta_sq, view_size, log_rest, rest_exposure))
		if _exposure_ceilings.has(body_name):
			var ceilings: Array[Vector2] = _exposure_ceilings[body_name]
			for shell in ceilings:
				min_exposure = minf(min_exposure, _get_ceiling_candidate_exposure(body, shell,
						camera_distance, fraction_per_theta_sq, view_size, tan_half_fov,
						aspect, log_rest, rest_exposure))
		if _limb_ceilings.has(body_name):
			min_exposure = minf(min_exposure, _get_limb_ceiling_candidate_exposure(body,
					_limb_geometry[body_name], _limb_ceilings[body_name], camera_vector,
					camera_distance, star_vector, star_distance, fraction_per_theta_sq,
					view_size, log_rest, rest_exposure))
	for provider in _metering_providers:
		if !provider.is_valid():
			continue
		var surfaces: PackedFloat64Array = provider.call(_camera, view_size)
		for index in range(0, surfaces.size() - 2, 3):
			min_exposure = minf(min_exposure, _get_surface_exposure(surfaces[index],
					surfaces[index + 1], surfaces[index + 2], log_rest, rest_exposure))
	return min_exposure


## Weight ramp in LOG fraction space: candidate fractions span decades, so a
## linear smoothstep collapses the whole transition against the upper edge
## and deadens the start knob.
func _get_ramp_weight(screen_fraction: float, fraction_start: float,
		fraction_full: float) -> float:
	if screen_fraction <= fraction_start:
		return 0.0
	var log_span := log(fraction_full / fraction_start)
	if log_span <= 0.0:
		return 1.0
	return smoothstep(0.0, 1.0, log(screen_fraction / fraction_start) / log_span)


## Log-domain blend from the dark-adapted rest down to the candidate's full
## metering target, weighted by screen fraction; the transition exponent
## front-loads the hold near the metered exposure and releases the final
## (star-revealing) EV quickly; see meter_transition_exponent.
func _get_candidate_exposure(luminance: float, weight: float, log_rest: float,
		rest_exposure: float) -> float:
	return _blend_candidate_exposure(metering_key / (luminance * gain), weight, log_rest,
			rest_exposure)


## A project's candidate surface (see [method add_metering_provider]); rest_exposure when it
## doesn't meter.
func _get_surface_exposure(luminance: float, screen_fraction: float, view_factor: float,
		log_rest: float, rest_exposure: float) -> float:
	var weight := view_factor * _get_ramp_weight(screen_fraction, meter_fraction_start,
			meter_fraction_full)
	if weight <= 0.0 or luminance <= 0.0:
		return rest_exposure
	return _get_candidate_exposure(luminance, weight, log_rest, rest_exposure)


## The blend itself, for a candidate whose fully-metered exposure is asserted rather than
## derived from a luminance (see [method _get_ceiling_candidate_exposure]).
func _blend_candidate_exposure(full_exposure: float, weight: float, log_rest: float,
		rest_exposure: float) -> float:
	full_exposure = minf(full_exposure, rest_exposure)
	var shaped_weight := 1.0 - (1.0 - weight) ** meter_transition_exponent
	return exp(lerpf(log_rest, log(full_exposure), shaped_weight))


## The screen-edge metering gate (see [member meter_edge_fraction]): 0.0 with
## the disc fully outside the frame, 1.0 once its center is
## meter_edge_fraction of the frame dimension inside. Positions come from the
## previous frame's camera (this node processes before it; the class-doc lag
## convention).
func _get_view_factor(global_position: Vector3, angular_radius: float, view_size: Vector2,
		tan_half_fov: float, aspect: float) -> float:
	if _camera.is_position_behind(global_position):
		return 0.0
	var screen_position := _camera.unproject_position(global_position)
	# The disc's angular radius (in frame-height and frame-width fractions;
	# small-angle, undistorted - a gate doesn't need edge-exact projection)
	# credits penetration, so a disc larger than the fade zone holds full
	# weight while any of it is in frame, and a small disc's limb crossing the
	# edge is what starts the ramp.
	var radius_fraction_y := angular_radius / (2.0 * tan_half_fov)
	var radius_fraction_x := radius_fraction_y / aspect
	var position_x := screen_position.x / view_size.x
	var position_y := screen_position.y / view_size.y
	var penetration_x := minf(position_x, 1.0 - position_x) + radius_fraction_x
	var penetration_y := minf(position_y, 1.0 - position_y) + radius_fraction_y
	var penetration := minf(penetration_x, penetration_y)
	if penetration <= 0.0:
		return 0.0
	return smoothstep(0.0, maxf(meter_edge_fraction, 1e-4), penetration)


## Metering candidate for a ring face (rings.tsv bodies): a flat annulus whose
## screen fraction is its area foreshortened by the camera's elevation from the
## ring plane, at [member ring_meter_albedo] (or
## [member ring_meter_unlit_albedo]) times CPU mirrors of the ring shader's two
## photometric terms - the single-scattering slab's geometry at the two
## elevations, and the phase function with its opposition surge.[br][br]
##
## What holds it is the ring's OWN geometry, in two parts, exactly as a body's lit
## candidate is held by its lit area and then again by its lit fraction. The annulus is
## sampled in azimuth and radius and each sample counts by how far inside the frame it
## sits ([member meter_edge_fraction]); their share scales the annulus' screen area, so
## the rings meter whenever the rings are the view - filling the frame with the globe
## panned off the side, which a gate on the globe's own disc position cannot see - and
## release as the camera flies inside them. Then the openness ramp
## ([member ring_meter_onset_openness]), which is the shape term the area cannot supply:
## area carries one power of the foreshortening against a ramp spanning decades, so on
## area alone the rings held full weight to within a fraction of a degree of the plane
## and released across it in a step.[br][br]
##
## BOTH faces meter. The unlit face is not the faint object it looks like from
## the other side: an optically thin ring transmits nearly as much as it
## reflects, so at a low opening angle the C ring and the Cassini Division come
## through bright while the B ring goes dark, and a camera metered on the globe
## alone clips them. The two branches also MEET at the plane rather than
## switching, because each takes the slab term's own maximum over optical depth
## and those converge as the camera approaches grazing (measured: 0.998 lit
## against 0.988 unlit at 0.05 deg) - a thin ring really does look the same from
## either side. Returns rest_exposure when the ring doesn't meter.
func _get_ring_candidate_exposure(body: IVBody, ring_radii: Vector2,
		ring_photometry: PackedFloat64Array, camera_vector: Vector3, camera_distance: float,
		star_vector: Vector3, star_distance: float, illuminance: float,
		shadow_fraction: float, fraction_per_theta_sq: float, view_size: Vector2,
		log_rest: float, rest_exposure: float) -> float:
	var axis := body.rotation_axis
	var sin_camera_elevation := -camera_vector.dot(axis) / camera_distance
	var sin_sun_elevation := star_vector.dot(axis) / star_distance
	var mu := absf(sin_camera_elevation)
	var mu0 := absf(sin_sun_elevation)
	var annulus_theta_sq := (ring_radii.y * ring_radii.y - ring_radii.x * ring_radii.x) \
			* mu / (camera_distance * camera_distance)
	# Both gates before the screen scan, which costs 48 camera projections: the openness
	# ramp needs only `mu`, and the whole annulus' screen area bounds what the scan can
	# return, its visible share being at most 1. A ring at another planet's distance fails
	# that bound by orders of magnitude, which is most frames ever rendered.
	var openness_weight := _get_ramp_weight(mu, ring_meter_full_openness,
			ring_meter_onset_openness)
	var ring_bound := fraction_per_theta_sq * annulus_theta_sq
	if openness_weight <= 0.0 or _get_ramp_weight(ring_bound, meter_fraction_start,
			meter_fraction_full) <= 0.0:
		return rest_exposure
	var ring_fraction := ring_bound * _get_ring_visible_fraction(body, ring_radii,
			camera_vector, camera_distance, view_size)
	var ring_weight := openness_weight * _get_ramp_weight(ring_fraction,
			meter_fraction_start, meter_fraction_full)
	if ring_weight <= 0.0:
		return rest_exposure
	# The slab geometry term's own maximum over optical depth, which is where the brightest
	# ring sits at this geometry. On the LIT face the term is monotone in tau, so that
	# maximum is the saturated limit and no optical depth has to cross into this file; on
	# the unlit one it has an interior peak, which the helper scans for.
	var geometry: float
	var ring_albedo: float
	if sin_camera_elevation * sin_sun_elevation > 0.0:
		geometry = mu0 / maxf(mu + mu0, 1e-6) # monotone in tau, so this is its saturated limit
		ring_albedo = ring_meter_albedo
	else:
		geometry = _get_ring_transmission_peak(mu, mu0, ring_photometry[5])
		ring_albedo = ring_meter_unlit_albedo
	# Phase mirror of the shader's level: a straight line in magnitudes between the two lit
	# profiles' own phase angles, plus the narrow opposition surge. The cells come from
	# rings.tsv, which is also what the shader reads, so the two cannot drift apart. The
	# shader evaluates phase per FRAGMENT, so close in it lights only the opposition spot
	# where this lights the whole annulus; the error is toward under-exposure and vanishes
	# with distance.
	var to_sun := (star_vector + camera_vector).normalized() # camera -> sun
	var phase := acos(clampf(to_sun.dot(-camera_vector / camera_distance), -1.0, 1.0))
	var phase_fraction := (phase - ring_photometry[0]) \
			/ maxf(ring_photometry[1] - ring_photometry[0], 1e-4)
	var level := maxf(ring_photometry[2], 1e-6) ** phase_fraction
	level *= 1.0 + ring_photometry[3] * exp(-phase / maxf(ring_photometry[4], 1e-6))
	var ring_luminance := ring_albedo * geometry * level * (illuminance * shadow_fraction
			+ ambient_starlight_illuminance) / PI
	if ring_luminance <= 0.0:
		return rest_exposure
	return _get_candidate_exposure(ring_luminance, ring_weight, log_rest, rest_exposure)


## The share of the ring annulus that is inside the frame, sampled on its own geometry:
## azimuths at radii spaced by equal AREA, so every sample stands for the same amount of
## ring, each counted by how far inside the frame it lands ([member meter_edge_fraction]).
## Follows [method _get_limb_ceiling_candidate_exposure], and for the same reason - a ring
## is not a disc, so its body's screen position says little about whether it is the view.
func _get_ring_visible_fraction(body: IVBody, ring_radii: Vector2, camera_vector: Vector3,
		camera_distance: float, view_size: Vector2) -> float:
	const AZIMUTHS := 16
	const ANNULI := 3
	var axis := body.rotation_axis
	# The camera's own in-plane direction, so the samples sit symmetrically about the near
	# and far points of the annulus and do not walk in azimuth as the camera moves.
	var sample_axis := -camera_vector / camera_distance
	sample_axis -= axis * sample_axis.dot(axis)
	if sample_axis.length_squared() < 1e-12: # camera on the axis: any azimuth will do
		sample_axis = axis.cross(Vector3.UP if absf(axis.y) < 0.9 else Vector3.RIGHT)
	sample_axis = sample_axis.normalized()
	var crosswise_axis := axis.cross(sample_axis)
	var center := body.global_position
	var offsets: Array[Vector3] = []
	offsets.resize(AZIMUTHS)
	for index in AZIMUTHS:
		var azimuth := TAU * (index + 0.5) / AZIMUTHS
		offsets[index] = sample_axis * cos(azimuth) + crosswise_axis * sin(azimuth)
	var visible := 0.0
	for annulus in ANNULI:
		var radius := sqrt(ring_radii.x * ring_radii.x + (annulus + 0.5) / ANNULI
				* (ring_radii.y * ring_radii.y - ring_radii.x * ring_radii.x))
		for index in AZIMUTHS:
			var point := center + offsets[index] * radius
			if _camera.is_position_behind(point):
				continue
			var screen_position := _camera.unproject_position(point)
			var position_x := screen_position.x / view_size.x
			var position_y := screen_position.y / view_size.y
			var penetration := minf(minf(position_x, 1.0 - position_x),
					minf(position_y, 1.0 - position_y))
			if penetration <= 0.0:
				continue
			visible += smoothstep(0.0, maxf(meter_edge_fraction, 1e-4), penetration)
	return visible / (AZIMUTHS * ANNULI)


## Maximum over optical depth of the slab's transmitted term - the optical depth that looks
## brightest through a ring at this geometry, which is the C ring and the Cassini Division
## at a wide opening and the B ring itself once the camera is near the plane.
##
## Scanned rather than solved. The homogeneous form peaks at the closed
## [code]tau = ln(b/a)/(b-a)[/code], but the CLUMPY one the shader uses has no such form, and
## a scan cannot drift from whatever the shader does the way a second closed form would. 24
## logarithmic samples cost nothing once a frame.
##
## HAZARD: the span must cover the optical depths a ring actually has, or the scan returns a
## point on the rising side rather than the peak — and [member ring_meter_unlit_albedo] is
## derived through this scan, so a short span looks calibrated at the geometry it was
## derived at and nowhere else. The shader clamps transmission at 0.001, i.e. tau 6.91.
func _get_ring_transmission_peak(mu: float, mu0: float, clumping: float) -> float:
	var a := 1.0 / maxf(mu0, 1e-4)
	var b := 1.0 / maxf(mu, 1e-4)
	var span := b - a
	var is_limit := absf(span) < 1e-4 * maxf(a, b)
	var peak := 0.0
	var tau := 0.002 # walks to 10 by a constant ratio; see the doc
	var step := 5000.0 ** (1.0 / 23.0)
	for index in 24:
		var value: float
		if is_limit:
			# The a == b limit is the transmission's own derivative there.
			value = b * tau * _get_ring_beam_transmission(tau, a, clumping)
			if clumping <= 1e4:
				value /= 1.0 + a * tau / maxf(clumping, 1e-4)
		else:
			value = b * (_get_ring_beam_transmission(tau, a, clumping)
					- _get_ring_beam_transmission(tau, b, clumping)) / span
		peak = maxf(peak, value)
		tau *= step
	return peak


## The ring layer's transmission at [param rate] through the beam, mirroring
## [code]ring_beam_transmission()[/code] in rings.gdshader: optical depth taken as
## gamma-distributed about its mean with shape [param clumping], whose large-clumping limit
## is exactly [code]exp(-rate * tau)[/code].
func _get_ring_beam_transmission(tau: float, rate: float, clumping: float) -> float:
	if clumping > 1e4:
		return exp(-rate * tau)
	return (1.0 + rate * tau / clumping) ** -clumping


## Metering candidate for a shell that asserts an [code]exposure_ceiling[/code] in
## shells.tsv: the exposure the camera may not exceed while that shell is in view, held
## by the shell's own screen area on the same ramp and screen-edge gate as every other
## candidate, and by nothing else - no phase, no lit fraction, no luminance. What a
## rendered atmosphere should cost the rest of the frame is not a photometric question
## (a real camera exposed for a body's disc DOES blow its limb out, and the reference
## photographs that show limb structure are exposed for the limb and show no stars), so
## the ceiling is asserted per shell rather than metered. Lower candidates still win:
## a ceiling never brightens a view its body's own disc has already metered down.
## Returns rest_exposure when the shell doesn't meter.
func _get_ceiling_candidate_exposure(body: IVBody, shell: Vector2, camera_distance: float,
		fraction_per_theta_sq: float, view_size: Vector2, tan_half_fov: float, aspect: float,
		log_rest: float, rest_exposure: float) -> float:
	var angular_radius := minf(shell.x / camera_distance, 1.0)
	var shell_fraction := fraction_per_theta_sq * angular_radius * angular_radius
	var view_factor := _get_view_factor(body.global_position, angular_radius, view_size,
			tan_half_fov, aspect)
	var weight := view_factor * _get_ramp_weight(shell_fraction, meter_fraction_start,
			meter_fraction_full)
	if weight <= 0.0:
		return rest_exposure
	return _blend_candidate_exposure(shell.y, weight, log_rest, rest_exposure)


## Metering candidate for an atmosphere limb that asserts a
## [code]limb_exposure_ceiling[/code] in shells.tsv. Like
## [method _get_ceiling_candidate_exposure] the exposure itself is asserted rather than
## metered, for the same reason; what differs is what holds it. A limb is a ring, not a
## disc, so the camera compensates for one only while that ring is the view.[br][br]
##
## The ring is sampled in azimuth on the DISC's silhouette circle - the limb's own foot,
## which is where its light is and where a viewer sees it - and each sample carries the
## limb's whole height above that foot, up to the limb shell. A sample counts by three
## things.[br]
## - How much of that height is SUNLIT: the shadow is the disc's own cylinder, so at a foot
##   whose solar zenith is past 90 deg the shadow stands at radius
##   [code]disc / sin(zenith)[/code] and only the limb above it is still in daylight - full
##   credit at the terminator, falling to none where the shadow tops the shell.[br]
## - Whether the sample FORWARD-SCATTERS toward the camera, which is what makes a limb
##   bright enough to be a subject at all: the cosine of its scattering angle, the sun's
##   direction against the sample's own line to the camera, clamped at zero. A limb lit
##   from the camera's own side is not a ring anyone is looking at, and the body's disc
##   meters that view by itself.[br]
## - How far INSIDE THE FRAME the foot sits ([member limb_meter_edge_fraction]).[br]
## Their share of the ring scales the SHELL's screen area, on the limb's own late
## ramp.[br][br]
##
## The two physical terms are both needed and neither substitutes: a lit-height measure
## alone credits a twilight limb coming out of a night side exactly as it credits a blazing
## backlit one, because those are the same shadow geometry seen from opposite phases, and
## at fixed shadow the ring's own radiance runs about two orders of magnitude between them.
## A forward-scatter measure alone credits a fully shadowed limb at high phase. So zooming
## past the ring, or panning it out of frame, releases the ceiling and hands back the fully
## dark-adapted exposure; a backlit twilight limb holds it in proportion to the lit height
## that remains; and a limb that is either in the body's shadow or lit from behind the
## camera never held it at all. Returns rest_exposure when the limb doesn't meter.
func _get_limb_ceiling_candidate_exposure(body: IVBody, limb: Vector2, ceiling: float,
		camera_vector: Vector3, camera_distance: float, star_vector: Vector3,
		star_distance: float, fraction_per_theta_sq: float, view_size: Vector2,
		log_rest: float, rest_exposure: float) -> float:
	const RING_SAMPLES := 32
	var disc_radius := limb.x
	var shell_radius := limb.y
	var limb_height := shell_radius - disc_radius
	if limb_height <= 0.0 or camera_distance <= disc_radius:
		return rest_exposure
	var camera_position := body.global_position - camera_vector
	var to_camera := -camera_vector / camera_distance
	var to_star := star_vector / star_distance
	# A sphere's silhouette circle is smaller than the sphere and offset toward the camera,
	# and both terms run away close in - which is what takes the ring off screen, and the
	# ceiling with it, exactly where the camera is flying inside the limb's own annulus.
	var ring_radius := disc_radius * sqrt(maxf(1.0 - disc_radius * disc_radius
			/ (camera_distance * camera_distance), 0.0))
	var ring_center := body.global_position + to_camera * (disc_radius * disc_radius
			/ camera_distance)
	var sunward_axis := to_star - to_camera * to_star.dot(to_camera)
	if sunward_axis.length_squared() < 1e-12: # sun behind or ahead; the ring is symmetric
		sunward_axis = to_camera.cross(Vector3.UP if absf(to_camera.y) < 0.9 else Vector3.RIGHT)
	sunward_axis = sunward_axis.normalized()
	var crosswise_axis := to_camera.cross(sunward_axis)
	var visible_lit := 0.0
	for i in RING_SAMPLES:
		var azimuth := TAU * (i + 0.5) / RING_SAMPLES
		var point := ring_center + (sunward_axis * cos(azimuth)
				+ crosswise_axis * sin(azimuth)) * ring_radius
		var solar_cosine := (point - body.global_position).dot(to_star) / disc_radius
		var lit := 1.0
		if solar_cosine < 0.0: # past the terminator: the shadow rises into the limb
			var sin_zenith := sqrt(maxf(1.0 - solar_cosine * solar_cosine, 1e-12))
			lit = clampf((shell_radius - disc_radius / sin_zenith) / limb_height, 0.0, 1.0)
		# Per sample rather than from the body's phase: close in, the ring spans a wide range
		# of scattering angles, and the samples in frame are rarely the ones the phase names.
		var to_viewer := (camera_position - point).normalized()
		lit *= maxf(-to_star.dot(to_viewer), 0.0)
		if lit <= 0.0 or _camera.is_position_behind(point):
			continue
		var screen_position := _camera.unproject_position(point)
		var position_x := screen_position.x / view_size.x
		var position_y := screen_position.y / view_size.y
		var penetration := minf(minf(position_x, 1.0 - position_x),
				minf(position_y, 1.0 - position_y))
		if penetration <= 0.0:
			continue
		visible_lit += lit * smoothstep(0.0, maxf(limb_meter_edge_fraction, 1e-4), penetration)
	if visible_lit <= 0.0:
		return rest_exposure
	var angular_radius := minf(shell_radius / camera_distance, 1.0)
	var ring_fraction := fraction_per_theta_sq * angular_radius * angular_radius
	var limb_fraction := ring_fraction * visible_lit / RING_SAMPLES
	var weight := _get_ramp_weight(limb_fraction, limb_meter_fraction_start,
			limb_meter_fraction_full)
	if weight <= 0.0:
		return rest_exposure
	return _blend_candidate_exposure(ceiling, weight, log_rest, rest_exposure)


## Fraction of the body's visible disc that is sunlit. camera_vector points
## camera -> body. A body with an atmosphere shell hands this its LIMB geometry:
## the fraction is still the surface's, but the horizon cutoff that ends it
## follows air that is lit past the terminator and seen from farther round.
func _get_lit_visible_fraction(body: IVBody, star_vector: Vector3, star_distance: float,
		camera_vector: Vector3, camera_distance: float) -> float:
	var phase_cos := -star_vector.dot(camera_vector) / (star_distance * camera_distance)
	var lit := (1.0 + phase_cos) * 0.5
	# Horizon correction: close in, the lit crescent sinks behind the horizon
	# just past the terminator, while the disc phase model above keeps
	# crediting sunlit surface no observer at this altitude can see. Lit
	# surface is geometrically visible only while the phase angle is under
	# 90 deg + the visible-cap half angle acos(radius / camera_distance)
	# (-> 180 deg far away, recovering the disc model; -> 90 deg at the
	# surface, where crossing the terminator is crossing into night).
	var phase_angle := acos(clampf(phase_cos, -1.0, 1.0))
	var lit_radius := body.mean_radius
	var terminator := PI / 2.0
	if _limb_geometry.has(body.name):
		# A body with an atmosphere is lit past its own terminator: the shadow is a cylinder
		# of the DISC's radius, so air at the limb shell's top keeps the sun until its foot
		# point's solar zenith angle reaches PI - asin(disc / shell). Dawn reaches the air
		# before the ground, and coming round from a night side that is what the camera sees
		# first - so the adaptation follows the atmosphere's geometry even though the
		# luminance it adapts TO is still the surface's albedo. Far away both terms saturate
		# and this is moot; from low altitude it starts the transition tens of degrees of
		# phase earlier.
		var limb: Vector2 = _limb_geometry[body.name]
		lit_radius = limb.y
		terminator = PI - asin(clampf(limb.x / limb.y, 0.0, 1.0))
	var lit_visible_cutoff := terminator + acos(clampf(lit_radius / camera_distance, 0.0, 1.0))
	lit *= 1.0 - smoothstep(lit_visible_cutoff - nightside_twilight_angle,
			lit_visible_cutoff, phase_angle)
	return clampf(lit, 0.0, 1.0)


func _get_star_absolute_magnitude() -> float:
	if !_star:
		return NAN
	var magnitude_var: Variant = _star.characteristics.get(&"absolute_magnitude")
	if typeof(magnitude_var) == TYPE_FLOAT:
		var magnitude: float = magnitude_var
		return magnitude
	return NAN


func _get_lit_luminance(albedo: float, illuminance: float, shadow_fraction: float) -> float:
	return albedo * (illuminance * shadow_fraction + ambient_starlight_illuminance) / PI


# (lit, dark): body_luminance_override's, or the albedo's in the star's light and starlight.
func _get_body_luminances(body: IVBody, illuminance: float, shadow_fraction: float) -> Vector2:
	if body_luminance_override.is_valid():
		var luminances: Vector2 = body_luminance_override.call(body, illuminance,
				shadow_fraction)
		if luminances.x >= 0.0:
			return luminances
	var albedo := _get_albedo(body)
	return Vector2(_get_lit_luminance(albedo, illuminance, shadow_fraction),
			albedo * ambient_starlight_illuminance / PI)


func _get_albedo(body: IVBody) -> float:
	# meter_albedo first: metering wants the reflectance the camera actually sees,
	# which is the catalog albedo only where a body's map is all there is to see.
	# A body whose shells add light over that map - an atmosphere drawn across the
	# disc - returns more, and nothing else in the metering path can say so.
	var albedo := _get_albedo_characteristic(body, &"meter_albedo")
	if albedo > 0.0:
		return albedo
	albedo = _get_albedo_characteristic(body, &"albedo")
	if albedo > 0.0:
		return albedo
	return default_albedo


# Returns a non-positive value where the field is absent or its cell empty: an empty
# table cell reaches characteristics as a non-positive float (not a missing key), and
# a 0 albedo would zero the body's luminance and silently remove it from metering - so
# only a positive value counts as known.
func _get_albedo_characteristic(body: IVBody, field: StringName) -> float:
	var albedo_var: Variant = body.characteristics.get(field)
	if typeof(albedo_var) != TYPE_FLOAT:
		return 0.0
	var albedo: float = albedo_var
	return albedo


# *****************************************************************************
# Exposure adaptation & apply


func _update_auto_exposure(target: float, delta: float) -> void:
	const LOG_2 := 0.6931471805599453
	var target_ev := log(target) / LOG_2
	if _snap_next or target_ev == auto_exposure_ev:
		_snap_next = false
		auto_exposure_ev = target_ev
		return
	var diff := target_ev - auto_exposure_ev
	if absf(diff) > snap_ev_threshold:
		auto_exposure_ev = target_ev
		return
	# Negative diff = darkening (exposure falling toward a bright body).
	var rate := adapt_darken_ev_per_second if diff < 0.0 else adapt_brighten_ev_per_second
	var step := rate * delta
	if absf(diff) <= step:
		auto_exposure_ev = target_ev
	else:
		auto_exposure_ev += signf(diff) * step


func _apply_exposure() -> void:
	exposure = 2.0 ** get_exposure_ev()
	RenderingServer.global_shader_parameter_set(&"iv_exposure", exposure)
	RenderingServer.global_shader_parameter_set(&"iv_emission_luminance_scale",
			exposure * gain)
	# Ambient carries exposure in the Environment itself (see _apply_ambient),
	# reaching StandardMaterial3D craft models and the occlusion manager's
	# ambient_light feed alike. Ordering: this node runs at -1, the occlusion
	# manager at +100, so the feed reads this frame's value.
	if _world_environment and _world_environment.environment:
		_world_environment.environment.ambient_light_energy = _ambient_energy_base * exposure


# *****************************************************************************
# Signal handlers


func _on_current_camera_changed(camera: Camera3D) -> void:
	if is_instance_valid(_camera) and _camera is IVCamera:
		var old_camera: IVCamera = _camera
		if old_camera.move_started.is_connected(_on_camera_move_started):
			old_camera.move_started.disconnect(_on_camera_move_started)
	_camera = camera
	if camera is IVCamera:
		var ivcamera: IVCamera = camera
		if !ivcamera.move_started.is_connected(_on_camera_move_started):
			ivcamera.move_started.connect(_on_camera_move_started)
	_snap_next = true


func _on_camera_move_started(_to_node3d: Node3D, _is_camera_lock: bool) -> void:
	if !reset_overrides_on_camera_move or !IVSettingsManager.get_setting(&"auto_exposure_on_move"):
		return
	auto = true
	exposure_adjustment_ev = 0.0


func _on_camera_tree_changed(_camera_node: Camera3D, _parent: Node3D, _star_orbiter: Node3D,
		star: Node3D) -> void:
	_star = star as IVBody


func _on_assets_preloaded() -> void:
	if physical_active:
		_apply_starmap_energy()


func _on_psf_settings_changed() -> void:
	if !physical_active:
		return
	_recompute_photometry()
	_apply_ambient()
	_apply_starmap_energy()


func _settings_listener(setting: StringName, _value: Variant) -> void:
	if setting == &"physical_light":
		_transition_dirty = true


func _clear_procedural() -> void:
	_camera = null
	_star = null
	_snap_next = true
	if !physical_active:
		return
	# Physical light is a user setting and outlives the tree (an exit to the splash screen, a
	# game load), so its atmosphere and emission gates stay shut; only the view goes. Rested
	# here rather than by the next metering, which a paused tree may not run before the next
	# session starts.
	auto_exposure_ev = exposure_max_ev
	_apply_exposure()


func _neutralize_shader_globals() -> void:
	RenderingServer.global_shader_parameter_set(&"iv_exposure", INACTIVE_EXPOSURE)
	RenderingServer.global_shader_parameter_set(&"iv_emission_energy_scale", 1.0)
	RenderingServer.global_shader_parameter_set(&"iv_emission_luminance_scale", 0.0)
	RenderingServer.global_shader_parameter_set(&"iv_limb_scale", 1.0)
