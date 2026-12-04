import ast
import json
import os
from pathlib import Path
import re
import stat
import tempfile
import types
import unittest
from unittest.mock import Mock, patch


SOURCE = Path(__file__).resolve().parents[1] / "bin/podbay-daemon"
tree = ast.parse(SOURCE.read_text())
ns = dict(json=json, os=os, re=re, tempfile=tempfile, log=Mock())
body = [n for n in tree.body if getattr(n, "name", "") in ("Audio", "save_private_json")]
d = next(n for n in tree.body if getattr(n, "name", "") == "Daemon")
body += [n for n in d.body if getattr(n, "name", "") in ("_load_keys", "_restore_audio")]
body += [n for n in tree.body if isinstance(n, ast.Assign) and n.targets[0].id == "ADDRESS_RE"]
exec(compile(ast.Module(body=body, type_ignores=[]), str(SOURCE), "exec"), ns)


class StateTests(unittest.TestCase):
    def test_partial_key_file_preserves_valid_entries(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "keys.json"
            path.write_text(json.dumps({"aa:bb:cc:dd:ee:ff": "ff" * 16, "01:02:03:04:05:06": [],
                                        "not an address": "ee" * 16}))
            with patch.dict(ns, KEYS_FILE=str(path)):
                self.assertEqual(ns["_load_keys"](None), {"AA:BB:CC:DD:EE:FF": b"\xff" * 16})

    def test_state_write_produces_a_private_file_and_cleans_up(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "state.json"
            path.write_text("old")
            path.chmod(0o644)
            ns["save_private_json"](path, {"value": True})
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
            self.assertEqual(json.loads(path.read_text()), {"value": True})
            self.assertEqual(list(Path(folder).iterdir()), [path])

    def test_invalid_audio_state_uses_defaults_and_failed_restore_keeps_state(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "audio.json"
            path.write_text("[]")
            audio_cls = ns["Audio"]
            with patch.object(audio_cls, "STATE", path):
                audio = audio_cls()
                self.assertEqual(audio.previous, {})
                audio.previous = {"sink": "speaker"}
                audio._node = Mock(return_value=(17, "speaker"))
                audio._default = Mock(return_value="bluez_output.AA_BB_CC_DD_EE_FF")
                audio._set = Mock(side_effect=(False, True))
                self.assertFalse(audio.give_back())
                self.assertEqual(json.loads(path.read_text()), {"sink": "speaker"})
                self.assertTrue(audio.give_back())
                self.assertEqual(json.loads(path.read_text()), {})

    def test_scheduled_restore_does_not_reroute_a_new_connection(self):
        d = types.SimpleNamespace(audio=Mock(), _connected_airpods=lambda: ["new"])
        self.assertFalse(ns["_restore_audio"](d))
        d.audio.give_back.assert_not_called()
