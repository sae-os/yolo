import runpy
import tempfile
import json
from pathlib import Path
import unittest

api = runpy.run_path("src/workspace.py")


class Tests(unittest.TestCase):
    def test_journal(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d).resolve()
            raw = json.dumps(dict(execution=dict(distribution={}), plan_sha256="p", execution_sha256="e")).encode()
            api["register"](root, raw, None, True)
            journal = root / "journal"
            journal.write_bytes(journal.read_bytes().replace(b"initializing", b"ready"))
            with self.assertRaises(api["Failure"]):
                api["load"](root)

    def test_scan(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d).resolve()
            tree = root / "tree"
            tree.mkdir()
            other = root / "keep"
            other.write_text("local")
            (tree/"link").symlink_to(other)
            ident = api["identity"](tree)
            initial = api["scan"](tree, ident)
            (tree/"ignored").write_text("changed")
            self.assertNotEqual(initial, api["scan"](tree, ident))
            api["scan"](tree, ident, True)
            self.assertEqual(other.read_text(), "local")

    def test_handoff_after_rename(self):
        with tempfile.TemporaryDirectory() as d:
            parent = Path(d).resolve()
            record = parent / "record"
            record.mkdir(0o700)
            target = parent / "target"
            raw = json.dumps(dict(execution=dict(distribution={}), plan_sha256="p", execution_sha256="e")).encode()
            j = api["register"](record, raw, target, True)
            stage = api["stage_path"](record, j)
            tree = stage / "tree"
            tree.mkdir()
            j["tree"] = api["identity"](tree)
            api["save"](record, j, "publishing")
            api["publish"](tree, target)
            api["finish"](record, j, stage)
            self.assertTrue(target.exists())
            self.assertFalse((record / "journal").exists())

    def test_publish(self):
        with tempfile.TemporaryDirectory() as d:
            src, dst = Path(d)/"src", Path(d)/"dst"
            src.mkdir()
            dst.mkdir()
            with self.assertRaises(api["Failure"]):
                api["publish"](src, dst)
            dst.rmdir()
            api["publish"](src, dst)
            self.assertTrue(dst.is_dir())

    def test_overrides(self):
        p = dict(id="x", remote="https://host/a", commit="a"*40)
        plan = dict(execution=dict(projects=[p]), baseline=dict(x=p.copy()))
        self.assertIsNone(api["overlay"](plan))
        p["remote"] = 'https://fork/"x'
        self.assertIn(b'fork/\\"x', api["overlay"](plan))

    def test_registration(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d).resolve()
            raw = json.dumps(dict(execution=dict(distribution={}), plan_sha256="p", execution_sha256="e")).encode()
            with api["lock"](root/"lock"):
                with self.assertRaises(api["Failure"]):
                    with api["lock"](root/"lock"):
                        self.fail()
                j = api["register"](root, raw, None, True)
                self.assertEqual(api["load"](root), j)
                (root/"plan.json").write_bytes(b"{}")
                with self.assertRaises(api["Failure"]):
                    api["load"](root)

    def test_trust(self):
        for args, trusted in [([], False), (["x"], True)]:
            with self.assertRaises(api["Failure"]):
                api["plan_input"]("absent", args, "plan", trusted)


if __name__ == "__main__":
    unittest.main()
