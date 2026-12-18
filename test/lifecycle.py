"""Offline packaged MESS + YOLO lifecycle. Supply both programs on PATH."""
import fcntl
import json
import os
from pathlib import Path
import subprocess
import tempfile


def run(*args, code=0):
    p = subprocess.run(args, capture_output=True, text=True, timeout=45)
    assert p.returncode == code, (args, p)
    return p.stdout.strip()


def yolo(*args, **kw):
    return json.loads(run("yolo", *args, "--json", **kw))


def commit():
    run("git", "add", ".")
    run("git", "commit", "-qm", "fixture")
    return run("git", "rev-parse", "HEAD")


with tempfile.TemporaryDirectory() as tmp:
    home = Path(tmp).resolve()
    for k in list(os.environ):
        if k.startswith("GIT_"):
            del os.environ[k]
    os.environ.update(HOME=str(home), XDG_DATA_HOME=str(home/"data"),
                      XDG_CONFIG_HOME=str(home), GIT_CONFIG_NOSYSTEM="1",
                      GIT_AUTHOR_NAME="Example", GIT_AUTHOR_EMAIL="a@example.org",
                      GIT_COMMITTER_NAME="Example", GIT_COMMITTER_EMAIL="a@example.org",
                      GIT_SSH_COMMAND='bash "$HOME/ssh"')
    (home / "ssh").write_text("""set -eu
if [[ "$1" == -G ]]; then exit 0; fi
case "${!#}" in
 "git-upload-pack '/parent'") repo=parent ;;
 "git-upload-pack '/child'") repo=child ;;
 "git-upload-pack '/fork'") repo=fork ;;
 "git-upload-pack '/dist'") repo=dist ;;
 *) exit 30 ;;
esac
test ! -e "$HOME/fail-$repo" || exit 20
exec git upload-pack "$HOME/$repo"
""")
    for name in ("parent", "child", "fork", "dist"):
        repo = home/name
        repo.mkdir()
        os.chdir(repo)
        run("git", "init", "-q", "-b", "main")
        Path("file").write_text(name)
        Path(".gitignore").write_text("/src/\n/child/\n/build/\n")
        oid = commit()
        if name == "fork":
            fork = oid
    run("git", "remote", "add", "origin", "ssh://git@host/dist")
    Path("manifest.sexp").write_text("""(workspace (format 1) (name "Distribution")
(project "child" (parent "parent") (path "src/child") (remote "ssh://git@host/child") (branch "main"))
(project "parent" (path "src") (remote "ssh://git@host/parent") (branch "main")))""")
    Path("yolo.sexp").write_text('(yolo (format 1)(suite "never" (command "false")))')
    Path("integration.sexp").write_text(f'(integration (format 1)(change "patch" (project "child")(remote "ssh://git@host/fork")(commit "{fork}")))')
    run("mess", "init")
    run("mess", "update")
    commit()
    saved = home/"plan"
    saved.write_text(run("yolo", "plan", "patch", "--strict", "--json"))
    direct = yolo("prepare", "patch")
    tree = Path(direct["path"])
    assert (tree/"src/child/file").read_text() == "fork"
    assert run("git", "-C", tree/"src/child", "rev-parse", "HEAD") == fork
    os.chdir(tree)
    run("mess", "sync")
    run("mess", "status", "--check")
    run("mess", "update", code=3)
    os.chdir(home)
    key = direct["id"]
    with open(home/"data"/"yolo"/key/"lock", "r+") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        run("yolo", "clean", key, code=5)
        run("yolo", "resume", key, code=5)
    assert not yolo("clean", key, "--dry-run")["protected"]
    with open(tree/".mess/operation.lock", "r+") as f:
        fcntl.lockf(f, fcntl.LOCK_EX)
        run("yolo", "clean", key, "--force", code=5)
    (tree/"build").mkdir()
    (tree/"build/private").write_text("keep")
    run("yolo", "clean", key, code=3)
    run("yolo", "clean", key, "--force")
    assert not tree.exists()
    saved_run = yolo("prepare", "--plan", saved, "--trust-plan")
    assert saved_run["execution_sha256"] == direct["execution_sha256"]
    os.chdir(Path(saved_run["path"])/"src")
    initial = run("git", "rev-parse", "HEAD")
    Path("file").write_text("local work")
    commit()
    run("git", "checkout", "-q", "--detach", initial)
    os.chdir(home)
    run("yolo", "clean", saved_run["id"], code=3)
    run("yolo", "clean", saved_run["id"], "--force")
    dest = home/"publish"
    args = ["prepare", "--plan", saved, "--dest", dest]
    run("yolo", *args, code=2)
    (home/"fail-fork").touch()
    failed = subprocess.run(["yolo", *args, "--trust-plan"], capture_output=True, timeout=45)
    assert failed.returncode and not dest.exists()
    (home/"fail-fork").unlink()
    pending, = yolo("workspaces")["workspaces"]
    staging = home / (".yolo-" + pending["id"])
    swapped = home / "swapped"
    staging.rename(swapped)
    staging.mkdir(mode=0o700)
    run("yolo", "clean", pending["id"], "--force", code=3)
    staging.rmdir()
    swapped.rename(staging)
    assert pending["phase"] == "syncing", failed
    dest.mkdir()
    run("yolo", "resume", pending["id"], code=3)
    dest.rmdir()
    resumed = yolo("resume", pending["id"])
    assert resumed["plan_sha256"] == direct["plan_sha256"]
    run("yolo", "clean", pending["id"], "--force", code=3)
    assert (dest/"src/child/file").read_text() == "fork"
    assert not yolo("workspaces")["workspaces"]
    print("Offline lifecycle passed")
