import runpy
import unittest

api = runpy.run_path("src/workspace.py")


class Tests(unittest.TestCase):
    def test_trust(self):
        for args, trusted in [([], False), (["x"], True)]:
            with self.assertRaises(api["Failure"]):
                api["plan_input"]("absent", args, "plan", trusted)


if __name__ == "__main__":
    unittest.main()
