# Lean 4 model and proofs

A model of the `tdigest` crate in Lean 4, proofs of its correctness, and an
executable that the Rust implementation is compared against bit for bit.
Core Lean only (no Mathlib, no network dependencies); the toolchain is pinned
in [`lean-toolchain`](lean-toolchain).

What is proved, what is not, and how the Rust code is connected to this model
is explained in [`docs/verification.md`](../docs/verification.md).

```bash
lake build                                         # checks every proof, runs the axiom audit, builds tdigest-model
.lake/build/bin/tdigest-model trace.txt            # replays an operation trace (format below)
```

A clean build takes about ten seconds. From the repository root,
`./scripts/verify.sh` builds this project and then runs the Rust test suite
with the differential test required.

## One model, two number types

[`TDigest/Model.lean`](TDigest/Model.lean) is written once, generic in the
number type `α`:

* at **`Float`** (IEEE-754 binary64, the same arithmetic as Rust's `f64`) it is
  the executable `tdigest-model`, which must reproduce the Rust crate's output
  bit for bit;
* at **`Rat`** (exact rational arithmetic) it is what the theorems are about.
  Every finite `f64` is a rational number, so this is the arithmetic the
  floating-point code approximates.

The theorems in `Size.lean` hold for every number type, `Float` included.

## Files

| File | Contents |
| --- | --- |
| `TDigest/Scalar.lean` | `F64Ops` (`is_finite`, `is_nan`, `is_sign_negative`, `total_cmp`, `-0.0`); the `Float` instance with `total_cmp` on bit patterns, and the `Rat` instance. |
| `TDigest/Model.lean` | Executable model: `Centroid` (`merge`, `add`), `interpolate`, `fractionBetween`, `kToQ`, `weightLimit`, `compress`, `Digest` with `empty`, `new`, `mergeSorted`, `mergeUnsorted`, `push`, `flush`, `extendValues`, `mergeDigests`, and the queries: `estimateQuantile` with `scanRight`, `boundary` (and `knot`, `secant`, `knotSlope`), `profile`, `interpolateQuantile`, `clampTo`; `quantiles` with `rightStarts` and `partitionPoint`; `estimateRank`, `trimmedMean`, `mean`. Mirrors `src/lib.rs` statement by statement. |
| `TDigest/Arith.lean` | The overflow and rounding guards compute the textbook formula in exact arithmetic: `interpolate_eq`, `fractionBetween_eq`, `merge_weight`, `merge_mean`, `merge_moment`, `merge_mean_mem`, `add_spec`, `sumValues_eq`. |
| `TDigest/Scale.lean` | `kToQ_zero`, `kToQ_self`, `kToQ_half`, `kToQ_symm`, `kToQ_mono`, `kToQ_mem`, `weightLimit_mono`. |
| `TDigest/Size.lean` | Generic in the number type: `compress_length_le` (at most `max_size` centroids), `Bounded` and its preservation by every operation (`bounded_push` keeps the buffer below its flush threshold). |
| `TDigest/Compress.lean` | `compress_conserves` (weights, first moment), `compress_means`, `compress_sorted`, `sortCentroids_means` (the final sort only reorders equal means). |
| `TDigest/Ingest.lean` | `Summarizes`, `Extrema`, `Inv`, `BufInv`, `Represents`; `inv_empty`, `inv_new`, `inv_mergeSorted`, `inv_mergeUnsorted`, `bufInv_push`, `inv_flush`, `bufInv_extendValues`, `inv_mergeDigests`. |
| `TDigest/Knots.lean` | `before` (prefix weights), `scanRight_spec`, `scan_spec` (the loop of `estimate_quantile` finds the centroid whose rank interval contains the rank, and the weight before it). |
| `TDigest/Quantile.lean` | `profile_mono` (every profile is non-decreasing), `boundary_mem`, `boundary_mono`, `boundary_range` (boundary values run from `min` to `max` without decreasing), `interpolateQuantile_mono`, `interpolateQuantile_mem`, `estimateQuantile_spec` (the estimate interpolates within the centroid that contains the rank), `estimateQuantile_mono`, `estimateQuantile_mem`, `estimateQuantile_of_nonpos`, `estimateQuantile_of_one_le`, `estimateQuantile_eq_none_iff`, `quantiles_eq_map`. |
| `TDigest/Rank.lean` | `estimateRank_mem`, `estimateRank_mono`, `estimateRank_of_lt_min`, `estimateRank_of_max_le`, `estimateRank_eq_none_iff`. |
| `TDigest/Mean.lean` | `BufInv.mean_eq`, `trimmedMean_mem`, `trimmedMean_full`. |
| `TDigest/Reach.lean` | `Reachable` (any sequence of public operations), `Reachable.bufInv`, `Reachable.inv`, `Reachable.bounded`, `Reachable.stats`, `Reachable.mean`, `Reachable.conserves`, `reachable_*` query theorems. |
| `TDigest/Audit.lean` | Build-time check that the 78 headline theorems use only `propext`, `Classical.choice` and `Quot.sound`. |
| `Main.lean` | `tdigest-model`: replays an operation trace through the model at `Float`. |

## Trace format of `tdigest-model`

One operation per line. Every `f64` is written as the 16 lowercase hexadecimal
digits of its bit pattern (`f64::to_bits`), every NaN as `7ff8000000000000`
(the form `Float.toBits` gives every NaN), `-` stands for `None`, and digests
live in numbered slots.

```text
new   S N                         slot S := TDigest::new_with_size(N)
ctor  S N SUM COUNT MAX MIN K M₁ W₁ … M_K W_K
                                  slot S := TDigest::new(centroids, SUM, COUNT, MAX, MIN, N)
push  S V                         slot S .push(V)
flush S                           slot S .flush()
ms    D S K V₁ … V_K              slot D := slot S .merge_sorted(values)
mu    D S K V₁ … V_K              slot D := slot S .merge_unsorted(values)
md    D K S₁ … S_K                slot D := TDigest::merge_digests(slots)
q     S Q                         print  q <estimate_quantile(Q)>
qs    S K Q₁ … Q_K                print  qs <quantiles(…)>…
rank  S V                         print  rank <estimate_rank(V)>
tm    S LO HI                     print  tm <trimmed_mean(LO, HI)>
mean  S                           print  mean <mean()>
stats S                           print  stats <count> <sum> <min> <max> <max_size>
cents S                           print  cents <len> <mean₁> <weight₁> …
add   M W SUM WEIGHT              print  add <mean> <weight> <returned sum> of Centroid::add
```

[`tests/lean_differential.rs`](../tests/lean_differential.rs) writes such
traces, computes the expected output with the Rust crate, runs the model, and
compares the two line by line.
