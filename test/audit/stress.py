"""Reproduce local operations with a seed. All writes live under a disposable root."""
import argparse
import json
import os
import random
import signal
import subprocess
import tempfile
import time
from pathlib import Path


def cli(*args, expected=0):
    p = subprocess.run(["yolo", *args], capture_output=True, timeout=15)
    if p.returncode != expected:
        raise RuntimeError((args, p.returncode, p.stderr))
    if "--json" in args and not expected:
        return json.loads(p.stdout)


def interrupt(sig):
    marker = Path(os.environ["HOME"]) / "ready"
    marker.unlink(missing_ok=True)
    cmd = ["yolo", "run", "--snapshot", "--trust-execution", "--json"]
    with subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as child:
        try:
            deadline = time.monotonic() + 10
            while not marker.exists():
                if time.monotonic() > deadline or child.poll() is not None:
                    raise RuntimeError("helper never signalled readiness")
                time.sleep(.01)
            pid = int(marker.read_text())
            cli("plan", "--local", expected=5)
            child.send_signal(sig)
            out, err = child.communicate(timeout=10)
            assert child.returncode == 130, (out, err)
            assert not Path(f"/proc/{pid}").exists(), "detached child survived"
            report = json.loads(out)
            assert report["status"] == "cancelled"
            return report
        finally:
            if child.poll() is None:
                child.kill()
                child.wait()


def exercise(op, value):
    source = Path("input")
    source.write_text(value)
    signals = {"interrupt": signal.SIGINT, "terminate": signal.SIGTERM}
    script = {
        "interrupt": "setsid sh -c 'echo $$ > $HOME/pid; mv $HOME/pid $HOME/ready; exec sleep 30' & wait",
        "fail": "exit 1",
        "swap": "exit 1",
        "copy": "echo output > input",
        "edit": "echo changed > input",
    }["interrupt" if op in signals else op]
    Path("yolo.sexp").write_text(
        '(yolo (format 1)(inputs (include "input"))'
        f'(suite "test" (command "sh" "-c" "{script}")))')
    first = cli("plan", "--local", "--json")["source_sha256"]
    source.write_text(value[::-1] + "x")
    assert first != cli("plan", "--local", "--json")["source_sha256"]
    source.write_text(value)
    if op in signals:
        report = interrupt(signals[op])
    else:
        args = ["run", "--trust-execution", "--json"]
        if op != "edit":
            args.append("--snapshot")
        p = subprocess.run(["yolo", *args], capture_output=True, timeout=15)
        assert p.returncode == int(op in ("fail", "swap")), p.stderr
        report = json.loads(p.stdout)
    assert report["source_sha256"] == first
    assert report["inputs_changed"] == (op == "edit")
    assert source.read_text() == ("changed\n" if op == "edit" else value)
    if op == "copy":
        assert report["snapshot_changed"]
    rid = report["id"]
    if "snapshot_path" in report:
        tree = Path(report["snapshot_path"])
        clean = ["clean", "--snapshot", rid]
        if op == "swap":
            moved = tree.with_name("saved")
            tree.rename(moved)
            tree.mkdir(mode=0o700)
            cli(*clean, "--force", expected=3)
            tree.rmdir()
            moved.rename(tree)
        (tree / "late").write_text(value)
        cli(*clean, expected=3)
        assert (tree / "late").read_text() == value
        cli(*clean, "--force")
        assert not tree.exists()
    assert cli("report", rid, "--json") == report


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--iterations", type=int, default=100)
    args = parser.parse_args()
    if args.iterations < 1 or not __debug__:
        parser.error("positive iterations and enabled assertions required")
    rng = random.Random(args.seed)
    ops = []
    with tempfile.TemporaryDirectory() as home:
        os.environ.update(HOME=home, XDG_DATA_HOME=home + "/data")
        root = Path(home) / "tree"
        root.mkdir()
        os.chdir(root)
        choices = ["interrupt", "fail", "swap", "copy", "edit", "terminate"]
        for i in range(args.iterations):
            op = choices[i] if i < len(choices) else rng.choice(choices)
            ops.append(op)
            try:
                exercise(op, str(rng.getrandbits(128)))
            except Exception:
                print(ops, f"Replay: make stress SEED={args.seed} ITERATIONS={i+1}")
                raise
    print(f"Passed {len(ops)} iterations with seed {args.seed}")


if __name__ == "__main__":
    main()
