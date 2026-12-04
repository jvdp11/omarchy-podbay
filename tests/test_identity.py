"""Which pair a proximity advert comes from: only adverts our pair's IRK
resolves count as ours; someone else's AirPods of the same model do not."""
import ast
import pathlib
import re
import types
import unittest

SOURCE = pathlib.Path(__file__).resolve().parents[1] / "bin/podbay-daemon"
tree = ast.parse(SOURCE.read_text())
WANT = {"_aes_tables", "_xtime", "aes128_encrypt", "rpa_matches", "parse_keys", "is_airpods",
        "pid_from_modalias", "AES_SBOX", "GUESS_RSSI", "RPA_CACHE_MAX", "ADDRESS_RE"}
body = [n for n in tree.body if (isinstance(n, ast.FunctionDef) and n.name in WANT)
        or (isinstance(n, ast.Assign) and any(getattr(t, "id", None) in WANT for t in n.targets))]
ns = {"re": re}
exec(compile(ast.Module(body=body, type_ignores=[]), str(SOURCE), "exec"), ns)


def method(name):
    cls = next(n for n in tree.body if isinstance(n, ast.ClassDef) and n.name == "Daemon")
    fn = next(n for n in cls.body if isinstance(n, ast.FunctionDef) and n.name == name)
    exec(compile(ast.Module(body=[fn], type_ignores=[]), str(SOURCE), "exec"), ns)
    return ns[name]


IRK = bytes.fromhex("ec0234a357c8ad05341010a60a397d9b")   # Core spec Vol 3 Part H, D.7
OURS = "70:81:94:0D:FB:AA"          # prand 708194, hash 0dfbaa under IRK
STRANGER = "70:81:94:0D:FB:AB"
MODALIAS = "bluetooth:v004Cp2027d0A01"


class CryptoTests(unittest.TestCase):
    def test_aes_fips197(self):
        out = ns["aes128_encrypt"](bytes(range(16)), bytes.fromhex("00112233445566778899aabbccddeeff"))
        self.assertEqual(out.hex(), "69c4e0d86a7b0430d8cdb78070b4c55a")

    def test_rpa(self):
        m = ns["rpa_matches"]
        self.assertTrue(m(OURS, IRK))
        self.assertTrue(m(OURS, IRK[::-1]))           # little-endian key as sent over the air
        self.assertFalse(m(STRANGER, IRK))
        self.assertFalse(m("F0:81:94:0D:FB:AA", IRK))  # not a resolvable private address
        self.assertFalse(m("nonsense", IRK))

    def test_parse_keys(self):
        pkt = bytes.fromhex("04000400310002" "01001000") + IRK + bytes.fromhex("04001000") + bytes(16)
        self.assertEqual(ns["parse_keys"](pkt), {1: IRK, 4: bytes(16)})
        self.assertEqual(ns["parse_keys"](pkt[:20]), {})   # truncated: nothing half-read


class OwnerTests(unittest.TestCase):
    def fake(self, irks):
        d = types.SimpleNamespace(
            devices={"/mine": {"Paired": True, "Address": "AA:BB:CC:DD:EE:FF", "Modalias": MODALIAS},
                     "/adv": {"Address": OURS}, "/other": {"Address": STRANGER}},
            irks=irks, rpa_owner={}, nearby={})
        for name in ("_owner", "_near", "_path_for"):
            setattr(d, name, types.MethodType(method(name), d))
        return d

    def test_stranger_is_not_ours_once_we_have_the_key(self):
        d = self.fake({"AA:BB:CC:DD:EE:FF": IRK})
        self.assertEqual(d._owner("/adv", d.devices["/adv"]), "/mine")
        self.assertIsNone(d._owner("/other", d.devices["/other"]))
        d.nearby[("?", 0x2027)] = {"model": 0x2027, "rssi": -30}   # someone else's, right next to us
        self.assertEqual(d._near("/mine", 0x2027), (None, None))
        d.nearby["/mine"] = {"model": 0x2027, "rssi": -80}
        self.assertEqual(d._near("/mine", 0x2027)[0], "/mine")

    def test_without_key_only_close_adverts_count(self):
        d = self.fake({})
        self.assertIsNone(d._owner("/adv", d.devices["/adv"]))
        d.nearby[("?", 0x2027)] = {"model": 0x2027, "rssi": -75}
        self.assertEqual(d._near("/mine", 0x2027), (None, None))
        d.nearby[("?", 0x2027)]["rssi"] = -50
        self.assertEqual(d._near("/mine", 0x2027)[0], ("?", 0x2027))


if __name__ == "__main__":
    unittest.main()
