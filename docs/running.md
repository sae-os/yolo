# Running trusted local suites

YOLO runs the configured commands with your user permissions,
environment, credentials and network access. A prepared checkout separates
build files from your source tree. It provides no sandbox. Review the
distribution, selected commits, forks and commands first. Do not use this
runner for untrusted pull requests or on a host with secrets available to
untrusted code.

## Choose the inputs

The default runs in place. See [local execution](local.md) for discovery, snapshots and input reports.

```sh
yolo run --trust-execution
yolo run --fresh getrandom --trust-execution --suite build --suite boot
yolo run --workspace WORKSPACE_ID --trust-execution --suite boot
yolo inspect --plan ../plan.json
yolo run --plan ../plan.json --trust-plan --trust-execution
```

Every invocation requires explicit execution consent. Fresh runs accept
the selection and configuration options from [planning](planning.md).
Fresh and imported runs prepare a new managed workspace. Imports require
both trust flags. Jobs (-j or --jobs) control preparation only.

Supply a full ready workspace UUID from `yolo workspaces` for a rerun.
Use the stored plan without additional planning or preparation options.
The runner checks workspace ownership, repository origins and MESS state.
Local edits, ignored output and Git metadata changes can mark a run as
modified. In that case the fingerprints describe the original plan and
cannot reproduce all local inputs. The commands still come from the saved
plan. Prepare again to pick up changes to suite definitions.

YOLO holds the workspace and MESS operation locks during execution.
Avoid concurrent edits and commands that need to acquire these locks.
Contributor-owned destinations are outside this workflow.

## Execution

The default is all suites. Repeat --suite NAME to select a subset.
Names must be unique and present in the plan. Suites run sequentially in
declaration order in the same distribution root. Build targets supply
their own prerequisites. Earlier suites may leave files for later ones.

Commands receive literal arguments and no interactive stdin. Use --quiet
to hide live output and keep the summary. Use --json for the final schema
1 report on stdout. Diagnostics and preparation progress go to stderr.
Each stream has a separate log. The runner preserves binary output.

```sh
yolo run --fresh getrandom --trust-execution --keep-going --timeout 1800 --json
```

There is no default deadline. The optional timeout applies separately to
each command in seconds. A nonzero exit or timeout skips remaining suites
unless --keep-going is set. Operational errors and cancellation stop the
run. On Linux, YOLO supervises the process group and reaps orphaned
descendants, including helpers that started a new session. A hard kill
can prevent cleanup. Check for remaining processes before rerunning.

| Exit | Meaning |
| --- | --- |
| 0 | All selected suites passed |
| 1 | Suite failed, timed out or the preparatory lock check failed |
| 2 | Invalid arguments, input or missing consent |
| 3 | Workspace or plan conflict |
| 4 | Operational failure such as a missing executable |
| 5 | Workspace busy |
| 130 | Interrupted suite |

## History

```sh
yolo runs --json
yolo report RUN_ID
yolo report RUN_ID --json
yolo logs RUN_ID SUITE
```

Use the run UUID for reports and logs. The workspace UUID identifies the
checkout for reruns or cleanup. Logs replay to their original streams.
Skipped suites have no output. A run includes both plan fingerprints,
start time, durations in milliseconds, workspace modification status,
timeout and failure policy. Each suite records its name, outcome, elapsed
time and applicable exit code, signal or error. A report left running
without a writer is displayed as interrupted. No command restarts it.

Private files under `$XDG_DATA_HOME/yolo/runs/<run-id>/` include
`report.json` and `suites/<name>/stdout.log` and `stderr.log`. The default
data root is ~/.local/share. Logs may contain secrets and are not redacted.
Managed runs keep their workspaces, including failed runs. Use `yolo clean ID --dry-run`
before [workspace cleanup](workspaces.md). History remains after cleanup.
Monitor disk usage because there is no automatic retention limit.
