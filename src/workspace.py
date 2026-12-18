"""Local workspace operations. Plan decoding always goes through Yolo.Saved."""
import json
import argparse
import ctypes
import errno
import fcntl
import os
import stat
import tempfile
import uuid
import hashlib
from contextlib import contextmanager, nullcontext
from pathlib import Path
import subprocess
import sys


class Failure(Exception):
    def __init__(self, message, code=3):
        super().__init__(message)
        self.code = code


def plan_input(binary, args, saved, trusted):
    if saved is not None:
        if args or not trusted:
            raise Failure("saved plans require --trust-plan and no selection options", 2)
        cmd = ["inspect", "--plan", saved]
    else:
        if trusted or "--help" in args:
            raise Failure("unexpected planning arguments", 2)
        cmd = ["plan", "--strict", *args]
    result = subprocess.run([binary, *cmd, "--json"], stdout=subprocess.PIPE)
    if result.returncode:
        raise Failure("plan verification failed", result.returncode if result.returncode > 0 else 4)
    if not json.loads(result.stdout)["reproducible"]:
        raise Failure("preparation requires a reproducible distribution")
    return result.stdout


def require(condition, message="workspace identity mismatch"):
    if not condition:
        raise Failure(message)


def identity(path, private=False):
    st = path.lstat()
    require(stat.S_ISDIR(st.st_mode) and path.resolve() == path)
    if private:
        require(st.st_uid == os.getuid() and stat.S_IMODE(st.st_mode) == 0o700)
    return [st.st_dev, st.st_ino]


def sync_dir(path):
    fd = os.open(path, os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def write(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        f.write(data)
        f.flush()
        os.fsync(f)
    os.replace(f.name, path)
    sync_dir(path.parent)


def read(path, limit=16777217):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as f:
        st = os.fstat(fd)
        require(stat.S_ISREG(st.st_mode) and st.st_size <= limit)
        data = f.read(limit + 1)
        require(len(data) <= limit)
        return data


@contextmanager
def lock(path, mess=False, removing=False):
    fd = os.open(path, os.O_NOFOLLOW | os.O_RDWR | os.O_CREAT, 0o600)
    try:
        st = os.fstat(fd)
        require(stat.S_ISREG(st.st_mode) and st.st_uid == os.getuid() and st.st_nlink == 1)
        try:
            (fcntl.lockf if mess else fcntl.flock)(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise Failure("workspace busy", 5)
        yield st
        if not removing:
            require(os.path.samestat(st, path.lstat()))
    finally:
        os.close(fd)


def registry():
    base = Path(os.getenv("XDG_DATA_HOME") or Path.home() / ".local/share")
    require(base.is_absolute(), "expected absolute XDG_DATA_HOME")
    root = base / "yolo"
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    identity(root, True)
    return root


def record_path(key):
    try:
        if str(uuid.UUID(key, version=4)) != key:
            raise ValueError
    except ValueError:
        raise Failure("invalid workspace ID", 2)
    return registry() / key


def save(record, j, phase):
    j["phase"] = phase
    payload = json.dumps(j, sort_keys=True).encode()
    write(record / "journal", hashlib.sha256(payload).hexdigest().encode() + b"\n" + payload)


def register(record, raw, dest, imported):
    plan = json.loads(raw)
    managed = dest is None
    target = record / "tree" if managed else dest
    parent = target.parent
    stage = parent / (".yolo-" + record.name)
    j = dict(schema=1, id=record.name, record=identity(record, True),
             parent=identity(parent), managed=managed, path=str(target),
             stage=None, tree=None, imported=imported,
             distribution=plan["execution"]["distribution"],
             plan_sha256=plan["plan_sha256"], execution_sha256=plan["execution_sha256"],
             snapshot=hashlib.sha256(raw).hexdigest())
    write(record / "plan.json", raw)
    save(record, j, "registered")
    stage.mkdir(0o700)
    sync_dir(parent)
    j["stage"] = identity(stage, True)
    save(record, j, "initializing")
    return j


def load(record):
    current = identity(record, True)
    checksum, payload = read(record / "journal").split(b"\n", 1)
    require(checksum == hashlib.sha256(payload).hexdigest().encode(), "damaged workspace journal")
    j = json.loads(payload)
    require(j["schema"] == 1 and j["record"] == current and j["id"] == record.name)
    target = Path(j["path"])
    require(target.is_absolute() and identity(target.parent) == j["parent"])
    require(j["managed"] == (target == record / "tree"))
    require(hashlib.sha256(read(record / "plan.json")).hexdigest() == j["snapshot"])
    return j


def run(root, *args):
    env = {k: v for k, v in os.environ.items()
           if not k.startswith("GIT_") or k in {"GIT_SSH_COMMAND", "GIT_SSH", "GIT_ASKPASS"}}
    env.update(GIT_NO_REPLACE_OBJECTS="1", GIT_NO_LAZY_FETCH="1", GIT_OPTIONAL_LOCKS="0")
    proc = subprocess.run(args, cwd=root, env=env, stdout=subprocess.PIPE)
    if proc.returncode:
        code = proc.returncode if args[0] == "mess" and 1 <= proc.returncode <= 5 else 4
        raise Failure(f"{args[0]} {args[1]} failed: {proc.stdout[:1024]!r}", code)
    return proc.stdout


def git(root, *args):
    return run(root, "git", "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", *args)


def overlay(plan):
    rows = []
    for p in plan["execution"]["projects"]:
        old = plan["baseline"][p["id"]]
        if any(p[k] != old[k] for k in ("remote", "commit")):
            name, url, oid = (json.dumps(p[k], ensure_ascii=False) for k in ("id", "remote", "commit"))
            rows.append(f"(project {name} (remote {url}) (commit {oid}))")
    if rows:
        return ("(overrides (format 1)\n" + "\n".join(rows) + ")\n").encode()


def repository(path, expected):
    identity(path)
    identity(path / ".git")
    require(git(path, "rev-parse", "--absolute-git-dir").rstrip(b"\n") == os.fsencode(path / ".git"))
    require(git(path, "config", "--get-all", "remote.origin.url") == expected["remote"].encode() + b"\n",
            "unexpected origin")
    require(git(path, "rev-parse", "HEAD") == expected["commit"].encode() + b"\n"
            and git(path, "rev-parse", "--abbrev-ref", "HEAD") == b"HEAD\n", "unexpected HEAD")


def baseline(tree, plan):
    distribution = plan["execution"]["distribution"]
    repository(tree, distribution)
    require(not git(tree, "status", "--porcelain=v1", "-uno"), "distribution checkout changed")
    identity(tree / ".mess")
    for name in ("manifest.sexp", "manifest.lock"):
        require(read(tree / name) == git(tree, "show", "HEAD:" + name), "changed distribution inputs")
    expected = overlay(plan)
    path = tree / ".mess/overrides.sexp"
    require((read(path) == expected) if expected else not os.path.lexists(path), "incorrect overrides")
    listing = json.loads(run(tree, "mess", "list", "--locked", "--json"))
    rows = [{**p, **plan["baseline"][p["id"]]} for p in plan["execution"]["projects"]]
    require(listing["schema"] == 1 and listing["locked"] and listing["success"]
            and listing["workspace"] == distribution["workspace"] and listing["object_format"] == "sha1"
            and sorted(listing["projects"], key=lambda p: p["id"]) == rows, "distribution lock mismatch")


def verify(tree, plan):
    baseline(tree, plan)
    status = json.loads(run(tree, "mess", "status", "--check", "--json"))
    projects = plan["execution"]["projects"]
    require(status["synchronized"] and sorted(p["id"] for p in status["projects"]) ==
            [p["id"] for p in projects], "incomplete checkout")
    for p in projects:
        repository(tree / p["path"], p)


def materialize(record, j, tree, plan, jobs):
    if j["phase"] == "initializing":
        if j["tree"] is not None:
            require(identity(tree) == j["tree"])
        if not os.path.lexists(tree):
            d = j["distribution"]
            args = ["mess", "init", "--commit", d["commit"]]
            data = overlay(plan)
            if data:
                write(record / "overrides", data)
                args += ["--overrides", str(record / "overrides")]
            run(tree.parent, *args, d["remote"], str(tree))
        elif j["tree"] is None:
            baseline(tree, plan)
        j["tree"] = identity(tree)
        save(record, j, "initializing")
        baseline(tree, plan)
        save(record, j, "syncing")
    require(identity(tree) == j["tree"])
    if j["phase"] == "syncing":
        baseline(tree, plan)
        run(tree, "mess", "sync", "--json", "-j", str(jobs))
        save(record, j, "verifying")
    verify(tree, plan)


def publish(src, dst):
    rename = getattr(ctypes.CDLL(None, use_errno=True), "renameat2", None)
    if rename is None:
        raise Failure("renameat2 required", 4)
    if rename(-100, os.fsencode(src), -100, os.fsencode(dst), 1):
        code = ctypes.get_errno()
        if code == errno.EEXIST:
            raise Failure("destination already exists")
        raise OSError(code, os.strerror(code))
    sync_dir(dst.parent)
    sync_dir(src.parent)


def destination(path):
    target = Path(os.path.abspath(path))
    require(target.name not in ("", ".git", ".mess") and not os.path.lexists(target),
            "destination must be absent")
    identity(target.parent)
    for parent in target.parents:
        require(parent != registry() and parent.name not in (".git", ".mess")
                and not any(os.path.lexists(parent / name) for name in (".git", ".mess")),
                "destination overlaps a workspace")
    return target


def report(j):
    return dict(schema=1, id=j["id"], phase=j["phase"], path=j["path"],
                distribution=j["distribution"], plan_sha256=j["plan_sha256"],
                execution_sha256=j["execution_sha256"],
                ownership="contributor" if j["phase"] == "handoff" else "managed" if j["managed"] else "staging")


def show(result, machine):
    if machine:
        print(json.dumps(result, sort_keys=True))
    else:
        print("  ".join(f"{k}={v}" for k, v in result.items() if k != "schema"))


def stage_path(record, j):
    target = Path(j["path"])
    require(identity(target.parent) == j["parent"])
    stage = target.parent / (".yolo-" + record.name)
    require(identity(stage, True) == j["stage"])
    return stage


def complete(record, j, plan, jobs):
    stage = stage_path(record, j)
    tree = stage / "tree"
    target = Path(j["path"])
    require(not os.path.lexists(target), "destination occupied")
    materialize(record, j, tree, plan, jobs)
    require(set(os.listdir(stage)) == {"tree"}, "unexpected staging content")
    with lock(tree / ".mess/operation.lock", True, removing=True) as held:
        require(identity(tree) == j["tree"] and stage_path(record, j) == stage)
        if not j["managed"]:
            destination(target)
        fingerprint = scan(tree, j["tree"])
        require(j.get("initial", fingerprint) == fingerprint, "staged checkout changed")
        j["initial"] = fingerprint
        save(record, j, "publishing")
        require(os.path.samestat(held, (tree / ".mess/operation.lock").lstat()))
        publish(tree, target)
    finish(record, j, stage)


def retire(record):
    (record / "journal").unlink()
    sync_dir(record)
    for name in ("plan.json", "overrides"):
        (record / name).unlink(missing_ok=True)
    sync_dir(record)


def finish(record, j, stage):
    require(identity(Path(j["path"])) == j["tree"])
    if os.path.lexists(stage):
        require(stage_path(record, j) == stage)
        stage.rmdir()
    save(record, j, "ready" if j["managed"] else "handoff")
    if not j["managed"]:
        retire(record)


def resume(binary, record, j, jobs):
    raw = plan_input(binary, [], str(record / "plan.json"), True)
    plan = json.loads(raw)
    require(hashlib.sha256(raw).hexdigest() == j["snapshot"] and
            plan["execution"]["distribution"] == j["distribution"] and
            all(plan[k] == j[k] for k in ("plan_sha256", "execution_sha256")))
    target = Path(j["path"])
    stage = target.parent / (".yolo-" + record.name)
    if j["phase"] in ("publishing", "handoff") and os.path.lexists(target):
        require(not os.path.lexists(stage / "tree"))
        finish(record, j, stage)
        return
    require(not os.path.lexists(target), "destination occupied or already published")
    if j["phase"] == "registered":
        stage.mkdir(0o700)
        j["stage"] = identity(stage, True)
        save(record, j, "initializing")
    require(j["phase"] in ("initializing", "syncing", "verifying", "publishing"))
    j["recovered"] = True
    complete(record, j, plan, jobs)


def mount(fd):
    return next(line for line in Path(f"/proc/self/fdinfo/{fd}").read_text().splitlines()
                if line.startswith("mnt_id:"))


@contextmanager
def directory(name, parent=None):
    fd = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
    try:
        if parent is not None:
            require(mount(fd) == mount(parent), "refusing to cross mount")
        yield fd
    finally:
        os.close(fd)


def scan(path, expected, remove=False):
    """Fingerprint files, Git internals and ignored content without following links."""
    digest = hashlib.sha256()

    def walk(fd, prefix):
        for name in sorted(os.listdir(fd)):
            st = os.stat(name, dir_fd=fd, follow_symlinks=False)
            rel = prefix + (name,)
            folder = stat.S_ISDIR(st.st_mode)
            if name == ".git":
                require(folder, "external Git directory")
            if prefix[-1:] == (".git",):
                require(name not in ("worktrees", "commondir", "gitdir"), "linked worktree")
            digest.update(repr((rel, st.st_mode)).encode())
            if rel == (".mess", "operation.lock"):
                require(stat.S_ISREG(st.st_mode) and st.st_nlink == 1 and st.st_size == 0)
            if folder:
                with directory(name, fd) as child:
                    walk(child, rel)
                if remove:
                    os.rmdir(name, dir_fd=fd)
                continue
            if stat.S_ISLNK(st.st_mode):
                digest.update(repr(os.readlink(name, dir_fd=fd)).encode())
            else:
                require(stat.S_ISREG(st.st_mode), "special file")
                # Closing another descriptor for this inode releases a POSIX lock.
                if rel != (".mess", "operation.lock") and not remove:
                    with os.fdopen(os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK,
                                           dir_fd=fd), "rb") as source:
                        require(mount(source.fileno()) == mount(fd))
                        digest.update(hashlib.file_digest(source, "sha256").digest())
            if remove and rel != (".mess", "operation.lock"):
                os.unlink(name, dir_fd=fd)
        if remove and prefix == (".mess",) and "operation.lock" in os.listdir(fd):
            os.unlink("operation.lock", dir_fd=fd)

    require(identity(path) == expected)
    with directory(path.parent) as parent:
        with directory(path.name, parent) as fd:
            st = os.fstat(fd)
            require([st.st_dev, st.st_ino] == expected)
            walk(fd, ())
        if remove:
            require(identity(path) == expected)
            os.rmdir(path.name, dir_fd=parent)
            os.fsync(parent)
    return digest.hexdigest()


def cleanup(record, j, opts):
    target = Path(j["path"])
    published = j["managed"] and j["phase"] in ("publishing", "ready", "cleaning") and os.path.lexists(target)
    if j["phase"] == "cleaning" and not os.path.lexists(target if j["managed"] else target.parent / (".yolo-" + record.name)):
        require(not os.path.lexists(target.parent / (".yolo-" + record.name)), "inspect interrupted staging")
        if not opts.dry_run:
            retire(record)
        return dict(report(j), phase="removed")
    stage = None if published else stage_path(record, j)
    tree = target if published else stage / "tree"
    require(j["managed"] or tree != target)
    if stage:
        require(set(os.listdir(stage)) <= {"tree"}, "unexpected staging files")
    present = os.path.lexists(tree)
    if present:
        require(identity(tree) == j["tree"], "unverified checkout")
        identity(tree / ".mess")
    with lock(tree / ".mess/operation.lock", True, removing=True) if present else nullcontext() as held:
        changed = present and (scan(tree, j["tree"]) != j.get("initial") or j.get("recovered", False))
        if changed:
            print("Checkout recovered, changed or incomplete. Local work may be lost.", file=sys.stderr)
        if opts.dry_run:
            return dict(report(j), protected=changed, dry_run=True)
        require(not changed or opts.force, "preserve local changes or use --force")
        require(load(record) == j)
        if stage:
            stage_path(record, j)
        save(record, j, "cleaning")
        if present:
            require(os.path.samestat(held, (tree / ".mess/operation.lock").lstat()))
            scan(tree, j["tree"], remove=True)
        if stage:
            stage.rmdir()
        retire(record)
        return dict(report(j), phase="removed", protected=changed)


def existing(binary, command, parser, args):
    if command == "workspaces":
        opts = parser.parse_args(args)
        rows = []
        for record in sorted(registry().iterdir()):
            if os.path.lexists(record / "journal"):
                require(record_path(record.name) == record)
                rows.append(report(load(record)))
        if opts.json:
            show(dict(schema=1, workspaces=rows), True)
        else:
            for row in rows:
                show(row, False)
        return
    parser.add_argument("id")
    if command == "clean":
        parser.add_argument("--dry-run", action="store_true")
        parser.add_argument("--force", action="store_true")
        opts = parser.parse_args(args)
        record = record_path(opts.id)
        require(record.is_dir() and os.path.lexists(record / "journal"), "unknown workspace")
        identity(record, True)
        with lock(record / "lock"):
            show(cleanup(record, load(record), opts), opts.json)
        return
    parser.add_argument("-j", "--jobs", type=int, default=4)
    opts = parser.parse_args(args)
    if not 1 <= opts.jobs <= 64:
        parser.error("jobs must be between 1 and 64")
    record = record_path(opts.id)
    require(record.is_dir() and os.path.lexists(record / "journal"), "unknown workspace")
    identity(record, True)
    with lock(record / "lock"):
        j = load(record)
        resume(binary, record, j, opts.jobs)
        show(report(j), opts.json)


def main(binary, command, args):
    os.umask(0o077)
    parser = argparse.ArgumentParser(prog="yolo " + command, allow_abbrev=False)
    parser.add_argument("--json", action="store_true")
    if command != "prepare":
        return existing(binary, command, parser, args)
    parser.add_argument("-j", "--jobs", type=int, default=4)
    if any(args.count(k) > 1 for k in ("--plan", "--trust-plan", "--dest", "--json")):
        parser.error("duplicate option")
    parser.add_argument("--plan")
    parser.add_argument("--trust-plan", action="store_true")
    parser.add_argument("--dest")
    opts, rest = parser.parse_known_args(args)
    if not 1 <= opts.jobs <= 64:
        parser.error("jobs must be between 1 and 64")
    raw = plan_input(binary, rest, opts.plan, opts.trust_plan)
    if len(raw) > 16777216:
        raise Failure("plan too large for recovery", 2)
    dest = destination(opts.dest) if opts.dest is not None else None
    record = record_path(str(uuid.uuid4()))
    record.mkdir(0o700)
    sync_dir(record.parent)
    with lock(record / "lock"):
        j = register(record, raw, dest, opts.plan is not None)
        print("Preparing", record.name, file=sys.stderr)
        complete(record, j, json.loads(raw), opts.jobs)
        show(report(j), opts.json)


if __name__ == "__main__":
    try:
        main(*sys.argv[1:3], sys.argv[3:])
    except Failure as error:
        sys.exit(print(error, file=sys.stderr) or error.code)
    except (OSError, ValueError, KeyError, TypeError, KeyboardInterrupt) as error:
        print("workspace operation failed:", error, file=sys.stderr)
        sys.exit(4)
