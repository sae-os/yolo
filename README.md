# YOLO — Your Orchestrator for Linked Operations

YOLO reads integration test suites for multi-repository distributions.
You can validate a configuration, list its commands, and optionally ask MESS
to verify the distribution lockfile offline. No suite commands run in this
stage. Checkout creation, test execution and hosting providers
are future work.

## Try it

```sh
nix run . -- validate --config examples/yolo.sexp
nix run . -- list --config examples/yolo.sexp
```

Run `yolo validate` or `yolo list` in a directory containing `yolo.sexp`.
Use `--config FILE` to select another file. See the
[format guide](docs/configuration.md) and [example](examples/yolo.sexp).

For `yolo validate --locked`, put a compatible `mess` executable on
`PATH` and keep the distribution's `manifest.sexp` and `manifest.lock`
beside the configuration. The standalone example only declares suites.

Use `yolo plan` to inspect the verified baseline and `yolo plan NAME` to
select integration changes. See [offline planning](docs/planning.md) for
MESS requirements, source conflicts, strict mode and replay limits.

## Development

```sh
nix develop
make
make run ARGS="list --config examples/yolo.sexp"
make check
```

Make uses your current environment. Outside the development shell, install
GHC, Cabal, the packages in `yolo.cabal` (including Aeson and QuickCheck),
GNU Make, Fourmolu and REUSE. Cabal builds offline against installed packages.

| Target | Purpose |
| --- | --- |
| `make`, `make build` | Build the CLI |
| `make run ARGS="..."` | Run the CLI with trusted shell arguments |
| `make test` | Run all tests |
| `make test-unit`, `make test-property`, `make test-integration` | Run one group |
| `make fmt`, `make fmt-check` | Format or check Haskell sources |
| `make lint` | Check REUSE licensing |
| `make check` | Build, test, check formatting and lint |
| `make clean`, `make help` | Clean Cabal outputs or list targets |

The flake supports x86-64 and AArch64 Linux. Run `nix flake check`
for sandboxed checks and `nix build` for `result/bin/yolo`.

## License

[AGPL-3.0-only](LICENSE)
