"""agy sessions: SidePulse's name for them, and one reporter per session (SidePulse's own hook or this plugin)."""
import json
import os
import unittest
from unittest.mock import patch

from tests.helpers import activate, clear_kinds, idle, make_coordinator, rows, scope, short_tmpdir, snapshot, waiting, working
from tests.test_doctor import settings_for

from tern_sidepulse.agy import AgyHook
from tern_sidepulse.doctor import run_doctor
from tern_sidepulse.paths import agy_hooks_path

HANDLER = {"type": "command", "command": "python hook_entry.py --provider antigravity --event Stop --log x ; true"}


def agy(observation: dict) -> dict:
    return {**observation, "agent": "agy"}


class AgyHookTest(unittest.TestCase):
    def setUp(self):
        self.path = short_tmpdir("tsp-agy-") / "hooks.json"
        self.hook = AgyHook(self.path)

    def write(self, groups: object) -> None:
        self.path.write_text(json.dumps(groups), encoding="utf-8")

    def test_follows_the_group_as_it_is_installed_turned_off_and_removed(self):
        self.assertFalse(self.hook.active(), "no hooks.json")
        self.write({"coding-agents": {"PreInvocation": [HANDLER]}})
        self.assertFalse(self.hook.active(), "another tool's hooks")
        self.write({"coding-agents": {}, "sidepulse": {"Stop": [HANDLER]}})
        self.assertTrue(self.hook.active())
        self.write({"sidepulse": {"enabled": False, "Stop": [HANDLER]}})
        self.assertFalse(self.hook.active(), "turned off")
        self.write({"sidepulse": {"enabled": True, "Stop": [HANDLER]}})
        self.assertTrue(self.hook.active())
        self.write({"sidepulse": {"Stop": []}})
        self.assertFalse(self.hook.active(), "a group without handlers reports nothing")
        self.write({"sidepulse": {"Stop": [HANDLER]}})
        self.assertTrue(self.hook.active())
        self.path.unlink()
        self.assertFalse(self.hook.active(), "removed")

    def test_a_file_caught_mid_write_keeps_the_last_answer_and_is_read_again(self):
        self.write({"sidepulse": {"Stop": [HANDLER]}})
        self.assertTrue(self.hook.active())
        self.path.write_text('{"sidepulse": {"ena', encoding="utf-8")
        self.assertTrue(self.hook.active())
        self.write({"sidepulse": {"enabled": False, "Stop": [HANDLER]}})
        self.assertFalse(self.hook.active())

    def test_unexpected_shapes_mean_no_hook(self):
        for groups in ([], "sidepulse", {"sidepulse": []}, {"sidepulse": None}):
            self.write(groups)
            self.assertFalse(AgyHook(self.path).active(), groups)

    def test_default_path_and_override(self):
        with patch.dict(os.environ, {"HOME": "/Users/someone"}):
            os.environ.pop("TERN_SIDEPULSE_AGY_HOOKS", None)
            self.assertEqual(str(agy_hooks_path()), "/Users/someone/.gemini/config/hooks.json")
        with patch.dict(os.environ, {"TERN_SIDEPULSE_AGY_HOOKS": str(self.path)}):
            self.assertEqual(agy_hooks_path(), self.path)


class OneReporterTest(unittest.TestCase):
    def setUp(self):
        self.hooked = False
        self.c, self.clock, self.sender, _, _ = make_coordinator(agy_hooked=lambda: self.hooked)
        self.generation, self.epoch = activate(self.c, [])
        self.seq = 1

    def see(self, *observations: dict) -> None:
        self.clock.advance(5)
        self.seq += 1
        ack = snapshot(self.c, self.generation, self.epoch, self.seq, list(observations))
        self.assertTrue(ack["ok"], ack)

    def test_agy_rows_carry_tern_s_state_and_sidepulse_s_name_for_agy(self):
        self.see(agy(waiting(1, label="Fix the parser")), agy(working(2)), working(3))
        self.assertEqual(self.sender.shown(), {
            scope(1): ("blocked", "Fix the parser"),
            scope(2): ("working", "Antigravity in Tern"),
            scope(3): ("working", "OMP in Tern"),
        })
        self.see(agy(idle(1, "n1", "done")), agy({"pane": 2, "state": "exited"}), working(3))
        self.assertEqual(self.sender.shown()[scope(1)][0], "done")
        self.assertNotIn(scope(2), self.sender.shown())
        self.assertEqual(clear_kinds(self.sender.reports), ["SessionClosed"], "a session that ended is closed, not just cleared")

    def test_sidepulse_s_hook_keeps_this_mac_s_agy_only(self):
        self.hooked = True
        self.see(agy(working(1)), agy(working(2, host="studio")), working(3), {**working(4), "agent": "acp"})
        self.assertEqual([(host, pane) for host, pane, _, _ in rows(self.c)], [("local", "3"), ("local", "4"), ("studio", "2")])
        self.assertEqual(self.c.status()["agy_left_to_sidepulse"], 1)

    def test_turning_the_hook_off_or_on_hands_the_sessions_over_without_a_new_snapshot(self):
        self.hooked = True
        self.see(agy(working(1)))
        self.assertEqual(self.sender.shown(), {})
        self.hooked = False
        self.c.tick()
        self.assertEqual(self.sender.shown(), {scope(1): ("working", "Antigravity in Tern")})
        self.assertEqual(self.c.status()["agy_left_to_sidepulse"], 0)
        self.hooked = True
        self.c.tick()
        self.assertEqual(self.sender.shown(), {}, "SidePulse's own row takes over")

    def test_unknown_agent_is_refused(self):
        ack = snapshot(self.c, self.generation, self.epoch, 2, [{**working(1), "agent": "hal"}])
        self.assertEqual((ack["ok"], ack["error"]), (False, "bad_request"))

    def test_an_observation_without_an_agent_is_omp_s(self):
        self.see(working(1))
        self.assertEqual(self.c.rows[0].agent, "omp")


class DoctorTest(unittest.TestCase):
    def test_says_when_sidepulse_s_hook_has_the_agy_sessions(self):
        settings = settings_for(short_tmpdir("tsp-agy-doctor-"))
        for left, expected in ((0, []), (2, [("warn", "2 agy session(s)")])):
            status = {"observers": [], "rows": {}, "transport": {"rows": 0}, "agy_left_to_sidepulse": left}
            with patch("tern_sidepulse.doctor.request", return_value={"ok": True, "status": status}):
                checks = [check for check in run_doctor(settings)["checks"] if check["id"] == "agy"]
            self.assertEqual([(check["level"], check["detail"][:16]) for check in checks], expected)
            if checks:
                self.assertIn("hooks.json", checks[0]["remedy"])


if __name__ == "__main__":
    unittest.main()
