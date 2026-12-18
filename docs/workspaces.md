# Preparing an integration workspace

Use Linux with procfs, Git, Python 3.11+ and a MESS build whose
`mess init --help` lists both `--commit` and `--overrides`. The Nix
package includes Python and a Git fallback. Supply MESS on PATH. The
Haskell executable embeds a Python helper for locking, filesystem
operations and subprocesses. Inspection uses only the Haskell decoder.

## Direct preparation

From the distribution checkout, select changes exactly as for
[planning](planning.md). Commit and publish the distribution inputs first.
The origin must use HTTPS or ssh:// and provide the pinned commit.

```sh
yolo prepare
yolo prepare getrandom -j 4
yolo prepare --all --source kernel=alice --dest ../debug-saeos
yolo prepare --config ../dist/yolo.sexp --overrides ../changes.sexp getrandom
```

Each call prepares a new independent clone. With no selection, all projects
use their locked pins. Direct planning is strict. Development plans remain
inspectable but cannot be prepared. Use -j or --jobs with 1 through 64
workers (default 4). Suite commands are data and never run.

## Import

Write the plan outside the checkout so the output file cannot dirty it.

```sh
yolo plan getrandom --strict --json > ../plan.json
yolo inspect --plan ../plan.json
yolo prepare --plan ../plan.json --trust-plan --json
```

Keep the exact canonical JSON from YOLO, at most 16 MiB including the
optional final newline. Inspection reconstructs the selection, sources,
suites and both hashes offline. Reformatting or adding fields invalidates
the input. Review every remote and revision and verify the sender before
trusting it. Hashes cannot establish authorship. Trust authorizes fetching
from the listed origins with your Git environment. Selection and config
flags cannot accompany an import.

MESS checks out the distribution detached, installs only differing pins
and remotes in private metadata, then syncs all projects after YOLO checks
the locked inventory against the plan. YOLO verifies each origin, path,
commit and detached HEAD. The distribution manifest and lock stay intact.
Use `mess status --check` inside the result. MESS blocks updates in
workspaces with overrides. Prepare a fresh workspace to change the plan.

## Ownership and recovery

```sh
yolo workspaces --json
yolo resume ID --jobs 2
yolo clean ID --dry-run
yolo clean ID
yolo clean ID --force
```

Use the full UUID printed on stderr when preparation starts. Add --json
for schema 1 reports on stdout. Reports identify the workspace, path,
ownership, distribution, phase and plan and execution hashes. Listing
returns a workspaces array. Failures use stderr and exits 1 for lock
inconsistency, 2 for input or trust, 3 for conflicts, 4 for operational
failures and 5 for contention.

Managed work lives under $XDG_DATA_HOME/yolo (default ~/.local/share/yolo).
Each private ID directory stores the verified plan, journal and a lock.
Phases advance through registered, initializing, syncing, verifying,
publishing and ready. Resume checks recorded identities and the saved plan.
After an interruption, restore connectivity and resume the same ID.
Some downloads may repeat. Avoid editing staging. If evidence conflicts,
inspect both locations and back up any work before manual recovery.
An interruption before recording directory identity may require manual
inspection. Never fabricate journal data to bypass an ownership check.

An explicit destination needs an existing real parent outside repositories
and an absent final path. YOLO stages beside it and publishes using Linux
renameat2 with no replacement. After handoff the checkout belongs to you.
Resume can recognize a completed rename. Cleanup never targets the
explicit destination. Retired IDs can retain a small lock directory.

Stop editors and other Git activity before cleanup. The dry run compares
the whole tree including ignored files, refs, reflogs and Git objects.
This reads the entire checkout. Routine Git maintenance can also change
the fingerprint. Recovered managed trees are conservatively protected.
Back up changes first. Force discards changed content without prompting,
but cannot override a busy lock, unknown identity, mount boundary or
linked worktree. Preserve the record on interruption and retry cleanup
after inspecting it. The tool assumes private local metadata and
cooperating processes. It cannot prevent arbitrary concurrent filesystem edits.

## Offline verification

Run `make check` for default coverage and `make test-lifecycle` with both
tools installed for local SSH transport fixtures. The latter exercises a
nested fork, repeat synchronization, interrupted fetch, destination races,
operation locks and both ownership modes without contacting a server.
