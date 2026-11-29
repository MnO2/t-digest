# Contributing

Bug reports, measurements on other hardware and distributions, and pull
requests are welcome.

## Before you open a pull request

```bash
./scripts/verify.sh
```

checks the Lean proofs, audits their axioms, checks formatting, lints and
documentation, and runs every Rust test in debug and release builds,
including the differential test against the Lean model. It needs a Rust
toolchain and [elan](https://github.com/leanprover/elan); the Lean version is
pinned in `lean/lean-toolchain` and fetched automatically.

CI additionally checks the minimum supported Rust version (1.62) and semver
compatibility. To check the MSRV locally:

```bash
rustup toolchain install 1.62
cargo +1.62 check --all-features
```

## Ground rules

- **No runtime dependencies by default.** serde stays behind the `serde`
  feature. Anything that needs other crates — such as the comparison with
  other quantile sketches — belongs in [`comparison/`](comparison), which is a
  separate package.
- **The library is one file**, [`src/lib.rs`](src/lib.rs), and must build
  without `std` on Rust 1.62.
- **The Lean model is the specification.** A change to what the digest
  *computes* (bucket limits, merge order, interpolation, rank or trimmed-mean
  rules) goes into `src/lib.rs` and `lean/TDigest/Model.lean` together, and the
  proofs have to be repaired. See
  [`docs/verification.md`](docs/verification.md#8-keeping-model-and-code-in-sync).
  Changes to *how* it computes it (allocation, capacity, assertions) need no
  change to the model; the differential test tells you whether that is so.
- **No `sorry`, no new axioms.** `lake build` enforces this through
  `lean/TDigest/Audit.lean`.
- **Contracts are `debug_assert!`s.** Finite inputs, ascending input to
  `merge_sorted`, and flushed digests for queries and immutable merges are
  checked in debug builds only. Queries that need data return `Option`.
- **Accuracy and performance claims come with numbers.** Say what you ran
  (`cargo bench`, `cargo run --release --example accuracy`, or the comparison
  in `comparison/`), on what machine, before and after. See
  [`docs/benchmarks.md`](docs/benchmarks.md).

## Where things are

| Path | Contents |
| --- | --- |
| `src/lib.rs` | The library, unit tests and property tests. |
| `tests/` | Public-API regression tests and the differential test against the Lean model. |
| `lean/` | The Lean 4 model, the proofs and the `tdigest-model` executable. |
| `benches/`, `examples/` | Criterion benchmarks and the accuracy harness. |
| `comparison/` | Benchmark against other Rust quantile-sketch crates (separate package). |
| `fuzz/` | cargo-fuzz target (separate package, nightly). |
| `docs/` | Design, verification and benchmark documentation. |
| `scripts/verify.sh` | Everything CI checks, except the MSRV and semver jobs. |
