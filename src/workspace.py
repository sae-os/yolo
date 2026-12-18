"""Local workspace operations. Plan decoding always goes through Yolo.Saved."""
import json
import fcntl
import os
import stat
import tempfile
import uuid
import hashlib
from contextlib import contextmanager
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
def lock(path, mess=False):
    fd = os.open(path, os.O_NOFOLLOW | os.O_RDWR | os.O_CREAT, 0o600)
    try:
        st = os.fstat(fd)
        require(stat.S_ISREG(st.st_mode) and st.st_uid == os.getuid() and st.st_nlink == 1)
        try:
            (fcntl.lockf if mess else fcntl.flock)(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise Failure("workspace busy", 5)
        yield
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
    write(record / "journal", json.dumps(j, sort_keys=True).encode())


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
    j = json.loads(read(record / "journal"))
    require(j["schema"] == 1 and j["record"] == current and j["id"] == record.name)
    target = Path(j["path"])
    require(target.is_absolute() and identity(target.parent) == j["parent"])
    require(j["managed"] == (target == record / "tree"))
    require(hashlib.sha256(read(record / "plan.json")).hexdigest() == j["snapshot"])
    return j
