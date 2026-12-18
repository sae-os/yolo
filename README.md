# YOLO — Your Orchestrator for Linked Operations

YOLO is a Haskell project for cross-repository integration testing with MESS.
The bootstrap executable currently prints `Hello, World!`.

## Development

```sh
nix develop
make
make run
make check
```

`make test` checks the executable's output. `make lint` checks REUSE compliance.
`make check` runs both, and `make clean` removes Cabal build artifacts.

## Standalone build

```sh
nix build
nix run .
nix flake check
```

The flake supports x86-64 and AArch64 Linux.

## License

[AGPL-3.0-only](LICENSE)
