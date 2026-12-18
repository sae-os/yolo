# Offline integration planning

Use a MESS build supporting `mess list --locked --json`. Put it on PATH.
Run at the distribution root with yolo.sexp, manifest.sexp and manifest.lock.
Use `--config FILE` to choose the config and its containing directory instead.
YOLO checks the lock through MESS once. A locked listing may use up to
32 MiB on stdout and 1 MiB on stderr. The validation summary retains its
1 MiB limit.

```sh
yolo plan
yolo plan random-tool
yolo plan --all --overrides ./review.sexp
yolo plan random-tool --strict --json > ../plan.json
```

The first command ignores integration.sexp. Naming changes or using
`--all` loads it beside the config unless you pass an explicit file.
Save output outside the distribution because shell redirection creates
files before the program starts.

## Example integration.sexp

```scheme
(integration
  (format 1)
  (change "getrandom"
    (project "kernel")
    (remote "https://example.org/alice/kernel.git")
    (commit "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    (test-with "libc-random"))
  (change "libc-random"
    (project "libsaeos")
    (commit "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"))
  (change "random-tool"
    (project "coreutils")
    (commit "cccccccccccccccccccccccccccccccccccccccc")
    (depends-on "libc-random")))
```

Use existing project IDs and real lowercase, full SHA-1 commits in place
of these examples. Each unique change name matches [a-z][a-z0-9._-]*.
Supply exactly one project and commit. Optional HTTPS or explicit ssh://
remotes replace the project source for this plan only. Credentials in
HTTPS URLs, passwords, fragments and query strings are forbidden.
The [reader rules](configuration.md) apply.

Repeat depends-on or test-with for distinct targets. Forward references
work. Unknown references and self references fail. Selecting getrandom or
libc-random includes both. Selecting random-tool adds both as well.
Test links work in either direction, including through chains. Only
prerequisites determine order. The planner rejects selected dependency
cycles and picks the smallest available name first. A checkout parent
only describes nesting. Unaffected projects keep their pins.

## Conflicts

Two selected changes for the same project must specify the same commit.
When only their remotes differ, choose the source of a selected change.

```sh
yolo plan getrandom entropy --source kernel=getrandom
```

Equivalently add `(resolve-source "kernel" (from "getrandom"))` inside
the integration form. Repeat for different projects. Both choices must
agree when resolving the same conflict. Inactive file resolutions are
ignored. An unused CLI choice fails. No choice can change a commit.

## JSON schema 1

The execution object contains the distribution identity, project layout,
effective remotes and commits, and ordered suites with literal arguments.
The remaining fields record baseline pins and selectors, selected changes
and their links, roots, order, source decisions, reproducibility and reasons.
No commands run and no objects are fetched. A later checkout must verify
every retrieved commit. Review sources and commands before trusting a plan.

For SHA-256, sort JSON object keys and project IDs, sort sets, retain
ordered arrays and encode compact UTF-8 with Aeson string escaping.
Prefix the execution object with `yolo:execution:1` and a newline for
execution_sha256. Prefix the full document without either digest field
with `yolo:plan:1` and a newline for plan_sha256. No timestamps or host
checkout paths participate. Hashes do not authenticate a plan.

Local Git inspection checks HEAD, origin, tracked inputs and working tree
status. Use a credential-free HTTPS or ssh:// origin. Missing Git, unknown
identity or local edits trigger a warning and reproducible=false. Private
.mess metadata and untracked managed checkout contents are excluded.
Git-ignored build inputs are outside this check. Development plans omit
local patches and must not be reused as CI cache entries. Strict mode
rejects incomplete plans. Even a clean plan depends on remote object
availability and the eventual build environment.

On error stdout stays empty. Exit 1 means a missing or inconsistent lock,
2 invalid inputs, 3 a conflict or failed strict check, and 4 operational
or protocol failure.
