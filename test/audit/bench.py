"""Linux offline benchmark. Emit a JSON record for each measured operation."""
import argparse
import json
import os
import platform
import shutil
import statistics
import subprocess
import tempfile
import time
from pathlib import Path


def command(*args, timeout=600):
    return subprocess.check_output(args, timeout=timeout, text=True)


def repository(path):
    command("git", "init", "-q", "-b", "main", path)
    if path.name == "origin":
        (path / ".gitignore").write_text("/p*/\n")
    (path / "input").write_text("original\n")
    command("git", "-C", path, "add", ".")
    command("git", "-C", path, "commit", "-qm", "fixture")


def setup(home, kind, count):
    for key in list(os.environ):
        if key.startswith("GIT_"):
            del os.environ[key]
    os.environ.update(HOME=str(home), XDG_DATA_HOME=str(home / "data"),
                      XDG_CONFIG_HOME=str(home), GIT_CONFIG_NOSYSTEM="1",
                      GIT_AUTHOR_NAME="Fixture", GIT_AUTHOR_EMAIL="test@example.org",
                      GIT_COMMITTER_NAME="Fixture", GIT_COMMITTER_EMAIL="test@example.org",
                      GIT_AUTHOR_DATE="2024-01-01T00:00:00Z",
                      GIT_COMMITTER_DATE="2024-01-01T00:00:00Z")
    root = home / "tree"
    root.mkdir()
    os.chdir(root)
    Path("yolo.sexp").write_text('(yolo (format 1)(suite "noop" (command "true")))')
    if kind == "files":
        for i in range(count):
            Path(f"f{i}").write_text("original\n")
        repository(root)
        return Path("f0")
    repository(home / "origin")
    Path(".gitignore").write_text("/src/\n")
    rows = ['(workspace (format 1)(name "Bench")']
    for i in range(count):
        path = 'src' if not i else f'src/p{i}'
        parent = '' if not i else '(parent "p0")'
        rows.append(f'(project "p{i}" {parent}(path "{path}")'
                    f'(remote "ssh://git@fixture/p{i}")(branch "main"))')
    Path("manifest.sexp").write_text("\n".join(rows) + ")")
    repository(root)
    (home / "ssh").write_text('if [ "$1" = -G ]; then exit 0; fi\n'
                              'exec git upload-pack "$HOME/origin"\n')
    os.environ.update(GIT_SSH_COMMAND='sh "$HOME/ssh"')
    for op in ("init", "update", "sync"):
        command("mess", op, timeout=7200)
    os.environ["GIT_SSH_COMMAND"] = "false"
    return Path("src/input")


def io_count():
    return int(Path("/proc/self/io").read_text().splitlines()[0].split()[1])


def measure(args, log):
    log.write_bytes(b"")
    with tempfile.TemporaryFile() as out, tempfile.TemporaryFile() as err:
        start_io = io_count()
        start = time.monotonic_ns()
        with subprocess.Popen(["timeout","-k","5","600","yolo", *args], stdout=out, stderr=err) as p:
            # Bound the command even if it hangs. Drain diagnostics to a file
            # instead of a pipe for large error reports.
            _, status, usage = os.wait4(p.pid, 0)
            p.returncode = os.waitstatus_to_exitcode(status)
            elapsed = (time.monotonic_ns() - start) / 1e6
            reads = io_count() - start_io
            if p.returncode:
                err.seek(0)
                raise RuntimeError(err.read())
        out.seek(0)
        doc = json.load(out) if "--json" in args else {}
    return doc, dict(ms=round(elapsed, 2), peak_kib=usage.ru_maxrss,
                     git=log.stat().st_size, read_chars=reads)


def profile(spec, repeats):
    kind, size = spec.split(":")
    assert kind in ("files", "repos") and int(size) > 0
    with tempfile.TemporaryDirectory() as tmp:
        home = Path(tmp)
        edit = setup(home, kind, int(size))
        log = home / "calls"
        wrapper = home / "git"
        wrapper.write_text(f'#!{shutil.which("sh")}\nprintf x >> "$HOME/calls"\n'
                           'exec "$BENCH_GIT" "$@"\n')
        wrapper.chmod(0o700)
        os.environ.update(BENCH_GIT=shutil.which("git"),
                          PATH=str(home) + os.pathsep + os.environ["PATH"])
        for state in ("clean", "edited"):
            if state == "edited":
                edit.write_text("modified\n")
            for op in ("preview", "run", "snapshot", "cleanup"):
                records = []
                for trial in range(repeats + 1):
                    args = ["run", "--trust-execution", "--json"]
                    if op == "preview":
                        args = ["plan", "--local", "--json"]
                    elif op == "snapshot":
                        args.append("--snapshot")
                    elif op == "cleanup":
                        # Retain a failed copy outside the timed region.
                        cfg = Path("yolo.sexp")
                        old = cfg.read_text()
                        cfg.write_text(old.replace('"true"', '"false"'))
                        try:
                            result = subprocess.run(["yolo", *args, "--snapshot"],
                                                    capture_output=True, timeout=600)
                            assert result.returncode == 1, result.stderr
                            args = ["clean", "--snapshot", json.loads(result.stdout)["id"]]
                        finally:
                            cfg.write_text(old)
                    _, record = measure(args, log)
                    if trial:
                        records.append(record)
                print(json.dumps(dict(profile=spec, state=state, operation=op,
                                      samples=records, median_ms=statistics.median(
                                          r["ms"] for r in records))), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--profiles", nargs="+", default=["repos:10", "repos:100", "files:10000"])
    parser.add_argument("--repeats", type=int, default=3)
    args = parser.parse_args()
    print(json.dumps(dict(revision=command("git","rev-parse","HEAD").strip(),
                          host=platform.platform(), git=command("git","--version").strip(),
                          fs=command("stat","-f","-c","%T", tempfile.gettempdir()).strip())), flush=True)
    for spec in args.profiles:
        if args.repeats < 1:
            parser.error("positive repeat count required")
        before, environment = Path.cwd(), os.environ.copy()
        try:
            profile(spec, args.repeats)
        finally:
            os.chdir(before)
            os.environ.clear()
            os.environ.update(environment)
