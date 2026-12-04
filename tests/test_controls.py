"""Ear-detection pause, low-battery warnings and the extra AAP controls."""
import ast
import pathlib
import types
import unittest

SOURCE = pathlib.Path(__file__).resolve().parents[1] / "bin/podbay-daemon"
tree = ast.parse(SOURCE.read_text())

WANTED = {"ANC3", "ANC4", "MODELS", "MODE_BYTE", "MODE_NAME", "CONTROL_ID", "CONTROL_NAME",
          "ADAPTIVE_LEVEL_ID", "_H2", "FEATURES", "EAR_PAUSE", "BOTH_OUT_SETTLE", "LOW_BATTERY",
          "LOW_BATTERY_RESET", "AAP_HEADER"}
body = [n for n in tree.body if isinstance(n, ast.Assign)
        and any(isinstance(t, ast.Name) and t.id in WANTED for t in n.targets)]
body += [n for n in tree.body if isinstance(n, (ast.ClassDef, ast.FunctionDef))
         and n.name in ("EarPause", "BatteryLatch", "worn_count")]
ns = {}
exec(compile(ast.Module(body=body, type_ignores=[]), str(SOURCE), "exec"), ns)
EarPause, BatteryLatch, worn_count = ns["EarPause"], ns["BatteryLatch"], ns["worn_count"]


def method(name):
    cls = next(n for n in tree.body if isinstance(n, ast.ClassDef) and n.name == "Daemon")
    fn = next(n for n in cls.body if isinstance(n, ast.FunctionDef) and n.name == name)
    exec(compile(ast.Module(body=[fn], type_ignores=[]), str(SOURCE), "exec"), ns)
    return ns[name]


class EarPauseTest(unittest.TestCase):
    def run_steps(self, behavior, steps):
        ear, out = EarPause(), []
        for worn, now in steps:
            out.append(ear.change(worn, behavior, now))
        return ear, out

    def test_first_report_does_nothing(self):
        for start in (0, 1, 2):
            self.assertEqual(self.run_steps("one", [(start, 0)])[1], [None])

    def test_one_pauses_on_first_bud_out_and_resumes_when_both_back(self):
        _, out = self.run_steps("one", [(2, 0), (1, 1), (0, 2), (1, 3), (2, 4)])
        self.assertEqual(out, [None, "pause", "pause", None, "resume"])

    def test_both_waits_and_cancels_when_a_bud_returns(self):
        ear, out = self.run_steps("both", [(2, 0), (1, 1), (0, 2)])
        self.assertEqual(out, [None, None, None])
        self.assertIsNone(ear.due(2.5))
        self.assertEqual(ear.change(1, "both", 2.6), "resume")  # back from none
        self.assertIsNone(ear.due(10))

    def test_both_pauses_after_settle(self):
        ear, _ = self.run_steps("both", [(2, 0), (0, 1)])
        self.assertIsNone(ear.due(1.5))
        self.assertEqual(ear.due(2.3), "pause")
        self.assertIsNone(ear.due(5))  # once

    def test_off_never_pauses(self):
        _, out = self.run_steps("off", [(2, 0), (1, 1), (0, 2)])
        self.assertEqual(out, [None, None, None])

    def test_worn_count(self):
        self.assertEqual(worn_count(["ear", "case"]), 1)
        self.assertEqual(worn_count(["ear", "ear", "ear"]), 2)
        self.assertEqual(worn_count(None), 0)


class BatteryLatchTest(unittest.TestCase):
    def test_warns_once_until_rearmed(self):
        latch = BatteryLatch()
        self.assertEqual(latch.due({"left": 11, "right": 50}, {}), [])
        self.assertEqual(latch.due({"left": 10, "right": 50}, {}), [("left", 10)])
        self.assertEqual(latch.due({"left": 5, "right": 50}, {}), [])
        self.assertEqual(latch.due({"left": 14}, {}), [])          # hysteresis
        self.assertEqual(latch.due({"left": 15}, {}), [])          # re-armed
        self.assertEqual(latch.due({"left": 9}, {}), [("left", 9)])

    def test_charging_never_warns_and_rearms(self):
        latch = BatteryLatch()
        self.assertEqual(latch.due({"single": 5}, {"single": True}), [])
        self.assertEqual(latch.due({"single": 5}, {}), [("single", 5)])
        latch.due({"single": 6}, {"single": True})
        self.assertEqual(latch.due({"single": 6}, {}), [("single", 6)])


class FakeDaemon:
    def __init__(self):
        self.live, self.events, self.ears = {}, [], []
        self.batt_latch = {}

    def emit(self):
        pass

    def event(self, what, **kw):
        self.events.append((what, kw))

    def _title(self, path):
        return "AirPods"

    def _on_ear(self, path, ear):
        self.ears.append(list(ear))


class AapParseTest(unittest.TestCase):
    on_aap = staticmethod(method("on_aap"))

    def setUp(self):
        ns["BatteryLatch"] = BatteryLatch
        self.d = FakeDaemon()

    def feed(self, hexstr):
        self.on_aap(self.d, "/p", bytes.fromhex(hexstr))
        return self.d.live["/p"]

    def test_conversation_and_one_bud(self):
        self.assertIs(self.feed("04000400090028010000 00".replace(" ", ""))["conversation"], True)
        self.assertIs(self.feed("0400040009002802000000")["conversation"], False)
        self.assertIs(self.feed("040004000900 1b 01 000000".replace(" ", ""))["oneBudAnc"], True)

    def test_adaptive_level_in_range_only(self):
        self.assertEqual(self.feed("040004000900 2e 32 000000".replace(" ", ""))["adaptiveLevel"], 50)
        self.assertEqual(self.feed("040004000900 2e c8 000000".replace(" ", ""))["adaptiveLevel"], 50)

    def test_packet_from_previous_channel_cannot_recreate_live_state(self):
        self.d.aap = {"/p": object()}
        packet = bytes.fromhex("0400040009002801000000")
        self.on_aap(self.d, "/p", packet, object())
        self.assertEqual(self.d.live, {})
        self.on_aap(self.d, "/p", packet, self.d.aap["/p"])
        self.assertIs(self.d.live["/p"]["conversation"], True)

    def test_ear_report_reaches_policy(self):
        self.feed("0400040006000001")
        self.assertEqual(self.d.ears, [["ear", "out"]])
        self.feed("04000400060000ff")
        self.assertEqual(self.d.ears, [["ear", "out"]])

    def test_low_battery_event(self):
        # one component: right bud, 8 %, discharging (status 2)
        self.feed("040004000400 01 02 01 08 02 01")
        self.assertEqual(self.d.events, [("lowbattery", {"title": "AirPods", "part": "right", "level": 8})])


class FeaturesTest(unittest.TestCase):
    def test_capabilities_follow_pods(self):
        F = ns["FEATURES"]
        self.assertEqual(set(F[0x202D]), {"adaptiveLevel", "conversation"})   # Max 2
        self.assertEqual(set(F[0x200E]), {"oneBudAnc"})                       # Pro (1st)
        self.assertEqual(set(F[0x2024]), {"adaptiveLevel", "conversation", "oneBudAnc"})
        self.assertNotIn(0x200A, F)                                           # Max (Lightning)
        self.assertNotIn("off", ns["MODELS"][0x2027][2])                      # Pro 3 ignores Off


if __name__ == "__main__":
    unittest.main()
