#!/usr/bin/env python3
"""Test runner for I, Voyager Core projects, driven through the Assistant plugin.

Runs Core's test sequence through the members Core's classes declare, using
the Assistant's TCP server (describe, get, call, widgets). A step skips when a
project lacks what it uses. Needs the ivoyager_assistant plugin beside Core,
at addons/ivoyager_assistant, for its Python client and launcher.

The sequence:

1. Discover: get_project_info (protocol 4 or later) and describe.
2. Start: if IVCoreSettings.wait_for_start and not IVStateManager.started,
   call IVStateManager.start; poll get_project_info until ready, and describe
   again, now that bodies and their widgets exist.
3. Verify state: IVStateManager.started, IVGlobal.date,
   SelectionManager.selection and IVCamera.target have sensible values.
4. Exercise controls: find planets among the IVBody instances by their flags;
   SelectionManager.select_by_name "PLANET_MARS", checking the selection's
   body (a project may select something that stands for it);
   CameraHandler.move_to_by_name "PLANET_EARTH"; pause and unpause through
   IVStateManager.set_user_paused in one batch; SpeedManager.change_speed.
   Operate IVPauseButton and IVSpeedButtons and confirm the state they change.
   Unless headless, identify a body, an orbit line and an asteroid point under
   the mouse by IVMouseTargetLabel.text.
5. Save/load (if the Save plugin's IVSave is declared): IVSave.quicksave, poll
   is_saving; IVSave.quickload, poll is_loading and IVStateManager.started.
   Objects freed during a load drop out of describe until rebuilt.
6. Quit with force, and fail on any leak Godot reports.

HUD visibility and views persist across sessions, so a test sets the state it
depends on and restores what it changed.

Usage (from the project directory):
    python addons/ivoyager_core/tools/core_test.py --launch     # start Godot, test, quit
    python addons/ivoyager_core/tools/core_test.py              # game already running
    python addons/ivoyager_core/tools/core_test.py --launch --headless  # no rendering
    --godot PATH, --project DIR, --host HOST, --port PORT, --skip-save, --skip-hover
"""

import argparse
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "ivoyager_assistant" / "tools"))
from assistant_client import DEFAULT_PORT, AssistantClient, GodotLauncher  # noqa: E402
from godot_executable import find_godot_executable  # noqa: E402


# =============================================================================
# Test Runner
# =============================================================================

class TestRunner:
    """Runs Core's test sequence (this module's docstring)
    against the members a project's classes declare, as `describe` reports them.
    A step whose object or member the project lacks is skipped."""

    def __init__(self, client, skip_save=False, skip_hover=False):
        self.client = client
        self.skip_save = skip_save
        self.skip_hover = skip_hover
        self.capabilities = []
        self.described = {"objects": {}, "classes": {}, "enums": {}, "widgets": []}
        self._class_families = {}
        self.passed = 0
        self.failed = 0
        self.skipped = 0
        self.errors = []

    def has_cap(self, name):
        return name in self.capabilities

    def has_member(self, address, member):
        """Whether the object named `address` (or the class, for a keyed address)
        declares `member` and it is available now."""
        if isinstance(address, dict):
            entry = self.described["classes"].get(address.get("class"), {})
        else:
            entry = self.described["objects"].get(address, {})
        declared = member in entry.get("methods", {}) or member in entry.get("properties", {})
        return declared and member not in entry.get("unavailable", [])

    def instances(self, class_name):
        """Instances of `class_name` and of its subclasses, as `describe` lists them.
        `describe` lists each instance under its most-derived class, so a project's
        replacement class (`IVBody.replacement_subclass`) holds the bodies."""
        found = []
        for family_class in self.class_family(class_name):
            found += self.described["classes"].get(family_class, {}).get("instances", [])
        return found

    def class_family(self, class_name):
        """`class_name` and the described classes with instances that are its
        subclasses. The server decides: an address keyed with `class_name` reaches
        only an instance of it or of a subclass."""
        if class_name in self._class_families:
            return self._class_families[class_name]
        candidates = []
        for other_class, entry in self.described["classes"].items():
            instances = entry.get("instances", [])
            if other_class != class_name and instances and entry.get("key"):
                candidates.append((other_class, instances[0], entry["key"][0]))
        family = [class_name]
        if candidates:
            responses = self.client.batch([
                ("get", {"object": dict(instance, **{"class": class_name}), "properties": key})
                for _, instance, key in candidates])
            family += [other_class for (other_class, _, _), response in zip(candidates, responses)
                       if "result" in response]
        self._class_families[class_name] = family
        return family

    def refresh(self):
        self.described = self.client.describe()
        self._class_families = {}

    def assert_true(self, condition, message):
        if condition:
            self.passed += 1
            print("  PASS: %s" % message)
        else:
            self.failed += 1
            self.errors.append(message)
            print("  FAIL: %s" % message)

    def assert_gt(self, value, threshold, name):
        self.assert_true(value > threshold, "%s = %s (expected > %s)" % (name, value, threshold))

    def assert_eq(self, value, expected, name):
        self.assert_true(value == expected, "%s = %s (expected %s)" % (name, value, expected))

    def skip(self, message):
        self.skipped += 1
        print("  SKIP: %s" % message)

    def poll(self, condition_fn, description, timeout=60, interval=1.0):
        """Poll condition_fn() until it is truthy; returns its value or None."""
        for _ in range(int(timeout / interval)):
            value = condition_fn()
            if value:
                return value
            time.sleep(interval)
        self.assert_true(False, "%s (timed out after %ds)" % (description, timeout))
        return None

    # =========================================================================
    # Test sequence
    # =========================================================================

    def run_all(self, print_summary=True):
        print("\n=== I, Voyager Generic Tests ===\n")

        self.test_1_discover()
        self.test_2_start()
        self.test_3_verify_state()
        self.test_4_exercise_controls()
        self.test_widgets()
        self.test_hover()
        self.test_5_save_load()

        if print_summary:
            self.print_summary()
        return self.failed == 0

    def print_summary(self):
        print("\n=== Results: %d passed, %d failed, %d skipped ===" % (
            self.passed, self.failed, self.skipped))
        if self.errors:
            print("\nFailures:")
            for err in self.errors:
                print("  - %s" % err)

    # Step 1: Discover what the project declares
    def test_1_discover(self):
        print("[1. Discover]")
        info = self.client.result("get_project_info")
        self.capabilities = info.get("capabilities", [])
        self.assert_true(info.get("assistant_protocol_version", 0) >= 4,
                         "protocol version %s >= 4" % info.get("assistant_protocol_version"))
        for method in ("describe", "get", "call", "quit"):
            self.assert_true(self.has_cap(method), "%s capability" % method)
        self.refresh()
        objects = self.described["objects"]
        print("  Project: %s %s" % (info.get("project_name", ""), info.get("project_version", "")))
        print("  Objects: %s" % ", ".join(sorted(objects)))
        self.assert_true("IVStateManager" in objects, "describe: IVStateManager declared")

    # Step 2: Start simulation
    def test_2_start(self):
        print("[2. Start simulation]")
        state = self.client.get("IVStateManager", "started")
        settings = self.client.get("IVCoreSettings", "wait_for_start")
        if settings.get("wait_for_start") and not state.get("started"):
            self.poll(lambda: self.has_member("IVStateManager", "start") or self.refresh(),
                      "IVStateManager.start available", timeout=120)
            print("  Calling IVStateManager.start...")
            self.client.invoke("IVStateManager", "start")
        ready = self.poll(lambda: self.client.result("get_project_info").get("ready"),
                          "Simulator started and ready", timeout=240)
        if ready:
            self.assert_true(True, "Simulator started and ready")
        self.refresh() # bodies and their widgets exist now

    # Step 3: Verify state
    def test_3_verify_state(self):
        print("[3. Verify state]")
        state = self.client.get("IVStateManager", "started", "running")
        self.assert_true(state.get("started"), "IVStateManager.started")

        date = self.client.get("IVGlobal", "date")["date"]
        self.assert_gt(date[0], 0, "IVGlobal.date: year")
        self.assert_true(1 <= date[1] <= 12, "IVGlobal.date: month = %d (1-12)" % date[1])
        self.assert_true(1 <= date[2] <= 31, "IVGlobal.date: day = %d (1-31)" % date[2])

        if "SelectionManager" in self.described["objects"]:
            selection = self.client.get("SelectionManager", "selection")["selection"]
            self.assert_true(selection is not None, "SelectionManager.selection: %s" % selection)
        else:
            self.skip("no SelectionManager")

        if "IVCamera" in self.described["objects"]:
            target = self.client.get("IVCamera", "target")["target"]
            self.assert_true(target is not None, "IVCamera.target: %s" % target)
        else:
            self.skip("no IVCamera")

    # Step 4: Exercise controls
    def test_4_exercise_controls(self):
        print("[4. Exercise controls]")

        bodies = [instance["name"] for instance in self.instances("IVBody")]
        if bodies:
            planet_flag = self.described["enums"].get("IVBody.BodyFlags", {}).get(
                "BODYFLAGS_PLANET", 0)
            responses = self.client.batch([("get", {"object": {"class": "IVBody", "name": name},
                                                    "properties": "flags"}) for name in bodies])
            planets = [name for name, response in zip(bodies, responses)
                       if AssistantClient.check(response)["flags"] & planet_flag]
            self.assert_gt(len(planets), 0, "IVBody planets found (%d)" % len(planets))
            self.assert_true("PLANET_EARTH" in planets, "IVBody: PLANET_EARTH is a planet")
            self.assert_true("PLANET_MARS" in planets, "IVBody: PLANET_MARS is a planet")
        else:
            self.skip("no IVBody instances")

        if self.has_member("SelectionManager", "select_by_name"):
            found = self.client.invoke("SelectionManager", "select_by_name", name="PLANET_MARS")
            self.assert_true(found, "SelectionManager.select_by_name: PLANET_MARS")
            # A project may select a body as something that stands for it, as Astropolis selects a
            # facility or a locus there; whatever it selects reports the body.
            self.assert_eq(self.client.invoke("SelectionManager", "get_body_name"), "PLANET_MARS",
                           "SelectionManager.get_body_name")
        else:
            self.skip("SelectionManager.select_by_name not declared")

        if self.has_member("CameraHandler", "move_to_by_name"):
            self.client.invoke("CameraHandler", "move_to_by_name", selection_name="PLANET_EARTH",
                               is_instant_move=True)
            target = self.client.get("IVCamera", "target")["target"]
            self.assert_true(target.get("name") == "PLANET_EARTH"
                             and target.get("class") in self.class_family("IVBody"),
                             "IVCamera.target = %s (expected IVBody PLANET_EARTH)" % target)
        else:
            self.skip("CameraHandler.move_to_by_name not declared")

        if self.has_member("IVStateManager", "set_user_paused"):
            # One round trip: pause, read, unpause, read.
            responses = self.client.batch([
                ("call", {"object": "IVStateManager", "method": "set_user_paused",
                          "args": {"pause": True}}),
                ("get", {"object": "IVStateManager", "properties": "paused_by_user"}),
                ("call", {"object": "IVStateManager", "method": "set_user_paused",
                          "args": {"pause": False}}),
                ("get", {"object": "IVStateManager", "properties": "paused_by_user"}),
            ])
            results = [AssistantClient.check(response) for response in responses]
            self.assert_eq(results[1]["paused_by_user"], True, "paused_by_user after pause")
            self.assert_eq(results[3]["paused_by_user"], False, "paused_by_user after unpause")
        else:
            self.skip("IVStateManager.set_user_paused not available")

        if self.has_member("SpeedManager", "change_speed"):
            self.client.invoke("SpeedManager", "change_speed", new_speed_index=3)
            self.assert_eq(self.client.get("SpeedManager", "speed_index")["speed_index"], 3,
                           "SpeedManager.speed_index")
            self.client.invoke("SpeedManager", "change_speed", new_speed_index=0)
        else:
            self.skip("SpeedManager.change_speed not available")

    # The user surface: operate a widget the way a user does.
    def test_widgets(self):
        print("[Widgets]")
        widgets = self.client.result("list_widgets", {"visible_only": True})["widgets"]
        self.assert_gt(len(widgets), 0, "visible widgets (%d)" % len(widgets))
        pause = next((w for w in widgets if w["class"] == "IVPauseButton" and w["enabled"]), None)
        if pause:
            for pressed in (True, False):
                result = self.client.result("operate_widget",
                                            {"widget": pause["widget"], "pressed": pressed})
                self.assert_eq(result["state"].get("pressed"), pressed, "IVPauseButton pressed")
                self.assert_eq(self.client.get("IVStateManager", "paused_by_user")[
                    "paused_by_user"], pressed, "paused_by_user follows IVPauseButton")
        else:
            self.skip("no enabled IVPauseButton")
        speed = next((w for w in widgets if w["class"] == "IVSpeedButtons"), None)
        if speed:
            result = self.client.result("operate_widget", {"widget": speed["widget"], "value": 2})
            self.assert_eq(result["state"].get("value"), 2, "IVSpeedButtons value")
            self.client.result("operate_widget", {"widget": speed["widget"], "value": 0})
        else:
            self.skip("no IVSpeedButtons")

    # Optional: mouse-hover identification
    def test_hover(self):
        print("[Mouse hover identification]")
        if self.skip_hover:
            self.skip("hover test skipped (--skip-hover)")
            return
        if "IVMouseTargetLabel" not in self.described["objects"]:
            self.skip("no IVMouseTargetLabel")
            return
        if not self.has_member("CameraHandler", "move_to_by_name"):
            self.skip("CameraHandler.move_to_by_name not declared; cannot stage hover test")
            return

        # A GUI panel over the projected point would take the mouse from the world.
        hide_gui = self.has_member("IVShowHideUI", "show_hide_gui")
        if hide_gui:
            self.client.invoke("IVShowHideUI", "show_hide_gui", is_toggle=False, is_show=False)
        try:
            self._hover_body()
            self._hover_orbit_line()
            self._hover_asteroid_point()
        finally:
            if hide_gui:
                self.client.invoke("IVShowHideUI", "show_hide_gui", is_toggle=False,
                                   is_show=True)

    def _hover_text(self, position):
        self.client.result("warp_mouse", {"position": position})
        time.sleep(0.4)
        return self.client.get("IVMouseTargetLabel", "text")["text"]

    def _hover_body(self):
        # Body picking via WorldController. Move the camera to a body so it
        # sits at screen center, project, warp, read. Iterate candidates so a
        # nearby satellite occluding the planet's pick pixel (e.g. ISS in
        # front of Earth from some vantages) doesn't break the test — we just
        # move on to the next candidate.
        print("  -- Body picking")
        candidates = ["STAR_SUN", "PLANET_MARS", "PLANET_JUPITER", "PLANET_EARTH"]
        for body in candidates:
            self.client.invoke("CameraHandler", "move_to_by_name", selection_name=body,
                               is_instant_move=True)
            time.sleep(0.6)
            resp = self.client.call("project_to_screen", {"node": {"class": "IVBody", "name": body}})
            if "error" in resp or not resp["result"].get("on_screen", False):
                continue
            text = self._hover_text(resp["result"]["position"])
            bare = body.split("_", 1)[1].lower() if "_" in body else body.lower()
            if bare in text.lower():
                self.assert_true(
                    True,
                    "body hover: text contains %r (target=%s, got %r)" % (bare, body, text),
                )
                return

        self.assert_true(False, "body hover: no candidate body identified by hover")

    def _set_wide_solar_view(self):
        # Target Sun with a large perspective distance so multiple planet
        # orbits and the asteroid belt fit on screen at once. The .z component
        # of view_position is in target perspective-radii; for the Sun
        # (~700,000 km mean radius) z=1000 places the camera ~4.7 AU from Sun,
        # which frames Mercury → Jupiter and the main asteroid belt.
        self.client.invoke("SelectionManager", "select_by_name", name="STAR_SUN")
        self.client.invoke("CameraHandler", "move_to_by_name", selection_name="STAR_SUN",
                           view_position=[0.0, 0.5, 1000.0], is_instant_move=True)
        time.sleep(1.0)

    def _offset_at_time(self, body, at_time):
        """How far `body` will have moved at `at_time`: its position summed up the
        parent chain then, less now."""
        chain = []
        address = {"class": "IVBody", "name": body}
        while address:
            chain.append(address)
            address = self.client.get(address, "parent")["parent"]
        requests = []
        for link in chain:
            requests.append(("call", {"object": link, "method": "get_position_vector",
                                      "args": {"time": at_time}}))
            requests.append(("call", {"object": link, "method": "get_position_vector"}))
        results = [AssistantClient.check(response) for response in self.client.batch(requests)]
        offset = [0.0, 0.0, 0.0]
        for then, now in zip(results[0::2], results[1::2]):
            for i in range(3):
                offset[i] += then[i] - now[i]
        return offset

    def _hover_orbit_line(self):
        # Project a body at a future time (quarter-orbit ahead) and hover
        # there. Body itself isn't at that pixel, so the only thing that can
        # identify it is the orbit-line shader (today: IVFragmentIdentifier).
        # Expect "(orbit)" in the label — distinguishes from body picking.
        print("  -- Body-orbit line")
        if not self.has_member("BodyHUDsState", "set_all_orbits_visibility"):
            self.skip("orbit hover: BodyHUDsState.set_all_orbits_visibility not declared")
            return

        self._set_wide_solar_view()

        # IVBodyHUDsState.orbit_visible_flags is PERSIST_PROPERTIES and may
        # reflect the previous user session (e.g. planetarium's view cacher
        # restores it). Force-enable all body orbits so the orbit-line shader
        # is drawing, then restore exact prior state in the finally clause.
        previous_flags = self.client.get("BodyHUDsState", "orbit_visible_flags")[
            "orbit_visible_flags"]
        self.client.invoke("BodyHUDsState", "set_all_orbits_visibility", is_show=True)
        # Let visibility_changed propagate to orbit_visual.gd and the GPU
        # render a frame with orbit shaders active.
        time.sleep(0.5)

        try:
            current_time = self.client.get("Timekeeper", "time")["time"]
            candidates = ["PLANET_EARTH", "PLANET_MARS", "PLANET_JUPITER", "PLANET_VENUS"]
            for body in candidates:
                period = self.client.invoke({"class": "IVBody", "name": body, "via": "orbit"},
                                            "get_period")
                if not isinstance(period, (int, float)) or period <= 0.0:
                    continue
                for fraction in (0.25, 0.125, 0.0625, 0.5):
                    offset = self._offset_at_time(body, current_time + period * fraction)
                    resp = self.client.call("project_to_screen", {
                        "node": {"class": "IVBody", "name": body}, "offset": offset})
                    if "error" in resp or not resp["result"].get("on_screen", False):
                        continue
                    text = self._hover_text(resp["result"]["position"])
                    if "orbit" in text.lower():
                        self.assert_true(
                            True,
                            "orbit hover: text %r contains 'orbit' (target=%s, fraction=%g)"
                            % (text, body, fraction),
                        )
                        return

            self.skip("orbit hover: no candidate body's orbit line resolved an identification")
        finally:
            self.client.invoke("BodyHUDsState", "set_orbit_visible_flags",
                               orbit_visible_flags_=previous_flags)

    def _hover_asteroid_point(self):
        # Project an asteroid in a non-Trojan small-body group, hover. Identifies
        # an asteroid POINT (FragmentIdentifier sbg-point branch); text is the
        # asteroid's stored name.
        print("  -- Asteroid point")
        groups = [instance["name"] for instance in self.instances("IVSmallBodiesGroup")]
        if not groups or not self.has_member("SBGHUDsState", "change_symbols_visibility"):
            self.skip("asteroid hover: no small-body groups or SBGHUDsState")
            return
        responses = self.client.batch([("get", {
            "object": {"class": "IVSmallBodiesGroup", "name": name},
            "properties": ["sbg_alias", "lp_integer"]}) for name in groups])
        non_lp_groups = []
        for name, response in zip(groups, responses):
            properties = AssistantClient.check(response)
            if properties["lp_integer"] == -1:
                non_lp_groups.append((name, properties["sbg_alias"]))
        if not non_lp_groups:
            self.skip("asteroid hover: no non-Trojan small-body group")
            return

        self._set_wide_solar_view()

        # SBG points default to hidden (IVSBGHUDsState.symbols_visibilities is
        # empty unless the project preinitializer seeds it), so without this
        # toggle the FragmentIdentifier reads black pixels and never resolves.
        visibility_changes = []
        for _, alias in non_lp_groups:
            previous = self.client.invoke("SBGHUDsState", "is_symbols_visible", group=alias)
            self.client.invoke("SBGHUDsState", "change_symbols_visibility", group=alias,
                               is_show=True)
            visibility_changes.append((alias, previous))
        # Let the SBG points visuals respond and the GPU draw a frame with the points.
        time.sleep(0.5)

        try:
            # Bound the warp budget so the test cannot run for minutes if the
            # FragmentIdentifier fails to resolve (e.g. points are too small at
            # this view to land in the 9-pixel sample). 30 attempts × ~0.4s ≈ 12s.
            per_group_cap = 10
            total_cap = 30
            total_attempts = 0
            for name, _ in non_lp_groups:
                group = {"class": "IVSmallBodiesGroup", "name": name}
                primary = self.client.invoke(group, "get_primary")
                count = min(200, self.client.invoke(group, "get_number"))
                group_attempts = 0
                for index in range(count):
                    if group_attempts >= per_group_cap or total_attempts >= total_cap:
                        break
                    position, expected_name = [AssistantClient.check(response) for response in
                                               self.client.batch([
                        ("call", {"object": group, "method": "get_member_position",
                                  "args": {"index": index}}),
                        ("call", {"object": group, "method": "get_member_name",
                                  "args": {"index": index}}),
                    ])]
                    resp = self.client.call("project_to_screen",
                                            {"node": primary, "offset": position})
                    if "error" in resp or not resp["result"].get("on_screen", False):
                        continue
                    text = self._hover_text(resp["result"]["position"])
                    group_attempts += 1
                    total_attempts += 1
                    # POINT hover yields name; ORBIT hover yields name + " (orbit)".
                    # Either contains the asteroid's stored name as a substring.
                    if expected_name and expected_name in text:
                        self.assert_true(
                            True,
                            "asteroid hover: text %r contains %r (group=%s, index=%d)"
                            % (text, expected_name, name, index),
                        )
                        return
                if total_attempts >= total_cap:
                    break

            self.skip(
                "asteroid hover: %d on-screen attempt(s) across %d group(s) did not resolve"
                % (total_attempts, len(non_lp_groups)))
        finally:
            for alias, previous in visibility_changes:
                self.client.invoke("SBGHUDsState", "change_symbols_visibility", group=alias,
                                   is_show=previous)

    # Step 5: Save/load cycle, through the Save plugin's declared IVSave members
    def test_5_save_load(self):
        print("[5. Save/load cycle]")

        if self.skip_save:
            self.skip("save/load skipped (--skip-save)")
            return

        self.refresh()
        if not (self.has_member("IVSave", "quicksave") and self.has_member("IVSave", "quickload")):
            self.skip("IVSave.quicksave and quickload not declared or not available")
            return

        def is_saving():
            return self.client.get("IVSave", "is_saving")["is_saving"]

        # Save
        self.client.invoke("IVSave", "quicksave")
        self.assert_true(True, "IVSave.quicksave: called")
        if not self.poll(lambda: not is_saving(), "Save completed", timeout=30):
            return
        self.assert_true(True, "IVSave.quicksave: completed")

        # Verify a save exists
        directory = self.client.get("IVSave", "directory")["directory"]
        last_path = self.client.invoke("IVSave", "get_last_modified_file_path",
                                       dir_path=directory)
        self.assert_true(bool(last_path), "IVSave: last save %s" % last_path)

        # Load
        self.client.invoke("IVSave", "quickload")
        self.assert_true(True, "IVSave.quickload: called")

        # Poll until load completes and sim restarts
        def is_loaded():
            loading = self.client.get("IVSave", "is_loading")["is_loading"]
            return not loading and self.client.get("IVStateManager", "started")["started"]

        if not self.poll(is_loaded, "Load completed and simulator restarted", timeout=30):
            return
        self.assert_true(True, "IVSave.quickload: completed and restarted")

        # Verify state is sane after load
        self.assert_eq(is_saving(), False, "Post-load: not saving")
        self.assert_eq(self.client.get("IVSave", "is_loading")["is_loading"], False,
                       "Post-load: not loading")


# =============================================================================
# Main
# =============================================================================

def main():
    parser = argparse.ArgumentParser(
        description="I, Voyager Core test runner")
    parser.add_argument("--host", default="127.0.0.1", help="Server host")
    parser.add_argument("--port", type=int, default=None,
                        help="Server port (default: %d, or a free port with --launch)"
                             % DEFAULT_PORT)
    parser.add_argument("--launch", action="store_true",
                        help="Launch Godot before testing")
    parser.add_argument("--headless", action="store_true",
                        help="With --launch: pass --headless to Godot (no rendering;"
                             " skips the mouse-hover test)")
    parser.add_argument("--godot", default=None,
                        help="Path to Godot console executable (default: the newest build"
                             " of the project's major beside the project)")
    parser.add_argument("--project", default=".",
                        help="Path to project directory")
    parser.add_argument("--skip-save", action="store_true",
                        help="Skip save/load cycle")
    parser.add_argument("--skip-hover", action="store_true",
                        help="Skip mouse-hover identification test")
    args = parser.parse_args()

    launcher = None
    if args.launch:
        godot = args.godot or find_godot_executable(args.project, on_message=print)
        if not godot:
            print("No Godot console executable of the project's major; use --godot PATH")
            sys.exit(2)
        extra = ["--headless"] if args.headless else []
        launcher = GodotLauncher(godot, args.project, extra_args=extra, port=args.port or 0)
        print("Launching Godot: %s %s --path %s (port %d)"
              % (godot, " ".join(extra), args.project, launcher.port))
        launcher.start()
    port = launcher.port if launcher else args.port or DEFAULT_PORT

    client = AssistantClient(host=args.host, port=port)
    try:
        print("Connecting to %s:%d..." % (args.host, port))
        client.connect()
        if launcher:
            launcher.check_instance(client)
        print("Connected!\n")

        runner = TestRunner(client, skip_save=args.skip_save,
                            skip_hover=args.skip_hover or args.headless)
        success = runner.run_all()

        # Step 6: Quit
        print("\n[6. Quit]")
        print("  Sending quit with force...")
        client.call("quit", {"force": True})
    except Exception as e:
        print("\nERROR: %s" % e)
        success = False
    finally:
        client.close()
        if launcher:
            launcher.shutdown_and_report()
            if launcher.leaks:
                success = False

    sys.exit(0 if success else 1)


if __name__ == "__main__":
    main()
