# Testing working changes

From a distribution checkout, edit the kernel and libc, then preview and run the same suite.

```sh
yolo plan --local --suite boot
yolo run --trust-execution --suite boot
yolo run --trust-execution --suite boot --snapshot
```

In-place runs can write to your checkout. Both modes run trusted commands with your credentials and network access. Local orchestration uses offline inspection and never syncs or updates projects. A snapshot separates files but provides no security isolation.

The nearest ancestor yolo.sexp wins across Git boundaries. Use `--config /path/to/yolo.sexp` to choose the distribution from inside a project with its own configuration. Its directory becomes the root. Plain `yolo plan` still plans the locked baseline. Use `yolo run --fresh getrandom --trust-execution` for named changes. [Saved plans and managed runs](running.md) remain available.

## Inputs

```scheme
(yolo (format 1)
  (inputs (include ".config") (include "configs") (exclude "configs/cache"))
  (suite "boot" (command "make" "boot-test")))
```

Use distinct relative paths to existing files or recursive directories. Exclusions take priority. The configuration itself is always included. Globs, traversal and Git or MESS metadata are forbidden. Declare ignored build inputs explicitly. Keep YOLO's data directory outside the source tree.

* Plain directories work without Git or MESS. Without inclusions, only in-place runs are available and the source fingerprint is unknown.
* Git roots include tracked files and nonignored untracked files. Partially staged files supply their current working bytes. The fingerprint also records HEAD, branch, index identities, modes, deletions and changed content.
* Initialized MESS roots include nested projects. Local branches and edits are welcome. Resolve conflicts, incomplete syncs and checkout mismatches first. Use `--allow-unlocked` only for a missing or stale manifest.lock. Invalid metadata still blocks execution.

## Reports and recovery

Use `--json` to inspect the inventory. The local source hash describes observed inputs and cannot replay a build. Reports compare source hashes before and after execution. A null inputs_changed means comparison was unavailable. Suite results remain independent of changes. Snapshot runs separately report snapshot_changed, including generated files.

Snapshots copy verified files without hardlinks or repository metadata. Use in-place mode for Git-dependent commands. Absolute links and snapshot link targets containing .. are unsupported. Successful snapshots are removed. Failed, timed out or cancelled runs retain their copy. Inspect the reported path before cleanup.

```sh
yolo report RUN_ID
yolo clean --snapshot RUN_ID --dry-run
yolo clean --snapshot RUN_ID
```

Later edits block deletion unless you pass `--force`. Ownership checks still apply. Reports and logs survive cleanup.
