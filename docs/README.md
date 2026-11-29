# Documentation

| Document | What it covers |
| --- | --- |
| [architecture.md](architecture.md) | How the crate works: centroids, the scale function, compression, merging, quantile and rank estimation, the buffered ingestion API, time and space costs, serde, `no_std`, error handling. |
| [verification.md](verification.md) | The Lean 4 model, every theorem with its statement, the axioms the proofs depend on, what is *not* proved, what the proofs revealed about floating point, and how the Rust code is tied to the model by differential testing. |
| [benchmarks.md](benchmarks.md) | Throughput of this crate, its accuracy on six distributions, a comparison with eight other Rust quantile sketches on the same data, and what the numbers say. |
| [plans/](plans/README.md) | The improvement plans that led to 1.0 and 1.0.1, with their status, and the work that remains. |

API documentation is generated from the source:

```bash
cargo doc --no-deps --open
```

Related READMEs: [the repository](../README.md) ([繁體中文](../README.zh-TW.md)),
[the Lean development](../lean/README.md),
[the comparison benchmark](../comparison/README.md), and
[fuzzing](../fuzz/README.md).
