# TaskMan

A fast, open-source, Windows Task Manager–style system monitor for macOS (Apple Silicon, macOS 26+).

Work in progress. [SPEC.md](SPEC.md) defines v1, [AGENTS.md](AGENTS.md) says how to work on it, and [docs/spikes.md](docs/spikes.md) has the Phase 0 findings.

## Building

```sh
make test         # unit tests
make bench        # budget P5: sampler passes back to back (SPEC.md §5)
make bench-1hz    # the same at the app's 1 s rhythm, for information
```

## Licence

GPL-3.0-only. See [LICENSE](LICENSE).
