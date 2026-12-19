# Local reliability and performance checks

Run these commands in the Linux development shell. A compatible MESS executable
must be on PATH for the lifecycle and repository profiles. The CLI has no new
runtime requirements. CI keeps the short deterministic regressions in
`make check`. Run longer checks locally.

## Reproduce a failure

```sh
make test-lifecycle
make stress SEED=42 ITERATIONS=100
```

Stress runs in a private temporary directory. The first six cases cover a
detached child interrupted by SIGINT, a failing suite, a replaced directory,
edits inside a copy, edits in place and SIGTERM. Later cases use the seed.
The helper signals readiness before cancellation. The harness checks process
exit, report recovery, input hashes, lock contention and cleanup protection.
Replay a failure with the printed seed and iteration count on the same revision
and Python version. The harness uses assertions and bounds individual commands.

The storage tests inject failure after a partial write and immediately before
publication, without filling a disk. They verify that the old file survives.
The snapshot tests change contents and replace paths between inspection and
cleanup. Successful deletion moves the owned directory to a private sibling
called `deleting` and checks its identity and digest again. After interruption,
rerun `yolo clean --snapshot ID --dry-run` and inspect the reported path first.
Stop writers before cleanup. Processes with open descriptors can still edit a
detached directory. This is not a filesystem transaction.

Local fingerprints now cover all selected working bytes, including files
hidden by Git index flags. Expect old local hashes to differ. If a report would
exceed the history reader limit, YOLO omits its inventory and records
`inventory_omitted: true`. A report still over the limit fails explicitly.

## Compare builds

```sh
make bench > /tmp/bench.jsonl
make bench PROFILES='repos:10 files:10000' REPEATS=3
# Larger profiles are opt-in. Check free space first.
make bench PROFILES='repos:1000 files:100000'
```

The default profiles use 10 and 100 managed projects with nested checkouts
and a separate Git tree with 10,000 generated files. A local SSH substitute
serves fixture repositories. Setup and compilation are outside the timer.
The fixture changes one file in the edited case. Discard one warm-up and
compare the median and min–max range of three samples on the same host.
The first line identifies the revision, Git version, kernel and filesystem.

Each sample measures the whole CLI command with a trivial suite. Snapshot
time includes copying, verification, execution and automatic disposal.
Cleanup measures explicit deletion of a failed snapshot prepared outside
the timer. A wrapper counts Git invocations in both programs and adds some
startup overhead. Peak KiB comes from Linux wait4 and measures the largest
resident set, not a sum across processes. Read characters count logical reads
including subprocesses, pipes and measurement overhead, not physical disk I/O.
Keep raw samples for comparisons. Avoid CI timing thresholds.

See the [Stage 6 results](stage6.md) for timings and raw samples.
