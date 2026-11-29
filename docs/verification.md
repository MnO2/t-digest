# Verification

This document says precisely what is proved about the t-digest, what is only
tested, and how the two are connected. The short version:

* The **algorithm** is modelled in Lean 4 and its correctness properties are
  **proved** for arbitrary sequences of operations: bounded memory, exact
  summary statistics, conservation of weight and mean by compression, and
  quantile and rank estimates that are monotone and stay within the range of
  the data.
* The **Rust code** is **not** verified. It is tied to the Lean model by
  differential testing: the model is compiled to an executable, and on
  random operation traces the two must agree **bit for bit** on every
  centroid and every estimate.
* The theorems are about **exact arithmetic**. The bit-for-bit agreement holds
  in **IEEE-754 arithmetic**, which is what makes it a strong link: the same
  Lean definitions run at both number types. Section 6 lists what the proofs
  revealed about the floating-point behaviour.

This is the approach known as verification-guided development, used for
example by AWS Cedar: a proved model plus differential testing of the
production implementation against it.

Contents:

1. [Reproducing everything](#1-reproducing-everything)
2. [The model](#2-the-model)
3. [What is proved](#3-what-is-proved)
4. [Axioms](#4-axioms)
5. [What is not proved](#5-what-is-not-proved)
6. [Exact arithmetic and floating point](#6-exact-arithmetic-and-floating-point)
7. [Differential testing](#7-differential-testing)
8. [Keeping model and code in sync](#8-keeping-model-and-code-in-sync)

## 1. Reproducing everything

```bash
./scripts/verify.sh
```

This runs `lake build` in [`lean/`](../lean) (checks every proof, runs the
axiom audit, builds the `tdigest-model` executable) and then the complete Rust
test suite, with the differential test required rather than optional.

Requirements: a Rust toolchain and
[elan](https://github.com/leanprover/elan), which fetches the Lean version
pinned in `lean/lean-toolchain`. The Lean project uses core Lean only — no
Mathlib, no network dependencies — and builds from scratch in about ten
seconds. It has about 3 200 lines.

## 2. The model

[`lean/TDigest/Model.lean`](../lean/TDigest/Model.lean) is an executable,
purely functional transcription of [`src/lib.rs`](../src/lib.rs). Every
definition names the Rust item it models and follows it statement by
statement, including the branches that only matter for floating-point
overflow and rounding: `Centroid::merge`'s fallback to `interpolate`, the
sign test in `interpolate`, the halving in `fraction_between`, and the
`is_finite` test in `mean`.

One function evaluates the same operations in a different order.
`compress_sorted` accumulates the sum of the new values inside its pass,
rather than in a separate pass as `merge_sorted` did before, and it folds
long runs of values two buckets at a time. Bucket limits depend only on weights,
so while the running weight is an exact integer the boundaries follow from
integer arithmetic, and two buckets can be built side by side. Every bucket
still merges the same elements in the same order, so the results are the
same bit for bit. The header of `Model.lean` lists this with the other
deliberate differences, and the differential test (section 7) checks it.

### One model, two number types

The model is generic in its number type `α`. Arithmetic and comparisons come
from Lean's standard classes; the remaining `f64` methods (`is_finite`,
`is_nan`, `is_sign_negative`, `total_cmp`, and the `-0.0` that
`Iterator::sum` starts from) from a small class `F64Ops`.

| Instance | Used for |
| --- | --- |
| `Float` | IEEE-754 binary64, the arithmetic of Rust's `f64`. `total_cmp` is implemented on the bit patterns. The executable `tdigest-model` runs at this type. |
| `Rat` | Exact rational arithmetic. Every theorem is stated at this type. Every finite `f64` is a rational number, so this is the arithmetic the floating-point code approximates. |

Because the definitions are shared, the differential test of section 7
exercises the very functions the theorems are about, not a second
transcription.

| Model | Rust |
| --- | --- |
| `Centroid`, `Centroid.merge`, `Centroid.add` | `Centroid`, `Centroid::merge`, `Centroid::add` |
| `interpolate`, `fractionBetween`, `fmin`, `fmax`, `clamp` | `interpolate`, `fraction_between`, `f64::min`, `f64::max`, `f64::clamp` |
| `kToQ`, `weightLimit`, `withinLimit` | `k_to_q`, `weight_limit`, `weight_so_far <= limit` in `Greedy::push` |
| `compress`, `compressFrom` | `Greedy`, the greedy pass shared by `compress_sorted` and `merge_digests`, and its two-lane form `fold_values` |
| `sumValues` | the sum of the new values, accumulated inside `compress_sorted` |
| `sortCentroids`, `sortValues` | `centroids.sort()`, `values.sort_unstable_by(f64::total_cmp)` |
| `Digest`, `Digest.empty`, `Digest.new` | `TDigest`, `new_with_size`, `new` |
| `mergeSorted`, `mergeUnsorted`, `compressSorted` | `merge_sorted`, `merge_unsorted`, `compress_sorted` |
| `record`, `push`, `flush`, `extendValues` | `push` (split in two), `flush`, `extend_values` |
| `mergeStep`, `mergedMaxSize`, `mergeDigests` | the loop and the size rule of `merge_digests` |
| `scanLeft`, `scanRight`, `neighbor`, `interpolateQuantile`, `estimateQuantile` | the two loops of `estimate_quantile`, `interpolate_quantile` |
| `cumulativeWeights`, `partitionPoint`, `quantiles` | `quantiles` |
| `rankWalk`, `estimateRank` | `estimate_rank` and its loop over `windows(2)` |
| `trimLoop`, `trimmedMean`, `mean` | `trimmed_mean`, `mean` |

Deliberate differences, none of which changes a result:

* `Vec` is `List`, and sorting uses `List.mergeSort` with the same total
  order. Elements that compare equal under `f64::total_cmp` are identical, so
  Rust's stable and unstable sorts and `List.mergeSort` produce the same list.
* The infinite limit of the last bucket is `none`, which every weight is
  below. In Rust `x <= f64::INFINITY` holds for every non-NaN `x`, and a sum of
  finite non-negative weights is never NaN.
* The bucket counter `k_limit` is a natural number instead of an `f64` that
  counts `1.0, 2.0, …`; both are exact below `2^53`.
* `slice::partition_point` is a linear scan instead of a binary search. Both
  return the same index on a partitioned slice, which the running totals of
  non-negative weights always are.
* `BUFFER_FACTOR.saturating_mul(max_size)` does not saturate; it differs only
  for `max_size` above `usize::MAX / 5`.
* Rust panics on states that violate the invariants (a zero `max_size`,
  `unwrap` of a missing `min` on a non-empty digest, `clamp` with
  `min > max`). The model returns a default value there instead, and the
  invariant `Inv` below rules these states out.

## 3. What is proved

All statements are excerpts; the exact forms are in the files named, and
`lean/TDigest/Audit.lean` lists the 71 headline theorems (section 4).

### The invariant

Everything is stated in terms of the samples a digest has ingested. For a
list of centroids `cs` and samples `xs`:

```lean
/-- The centroids are an exact summary of the samples `xs`. -/
structure Summarizes (cs : List (Centroid Rat)) (xs : List Rat) : Prop where
  weight_pos : ∀ c ∈ cs, 0 < c.weight
  weight_eq  : wsum cs = xs.length                     -- Σ weight = number of samples
  moment_eq  : msum cs = rsum xs                       -- Σ weight · mean = sum of samples
  mean_mem   : ∀ c ∈ cs, InHull c.mean xs              -- every mean within the samples' range

/-- `min` and `max` are the least and greatest sample, or both `None`. -/
def Extrema : Option Rat → Option Rat → List Rat → Prop

/-- The invariant of a flushed digest that has ingested `xs`. -/
structure Inv (d : Digest Rat) (xs : List Rat) : Prop where
  summarizes  : Summarizes d.centroids xs
  sorted      : d.centroids.Pairwise (·.mean ≤ ·.mean)
  length_le   : d.centroids.length ≤ d.maxSize
  maxSize_pos : 0 < d.maxSize
  buffer_nil  : d.buffer = []
  count_eq    : d.count = xs.length
  sum_eq      : d.sum = rsum xs
  extrema     : Extrema d.min d.max xs
```

`BufInv d xs` is the version for a digest with buffered values: the centroids
summarize the samples that have been flushed, the buffer holds the others, and
`count`, `sum`, `min` and `max` already cover all of `xs`.

### Arbitrary operation sequences

`Reachable d xs` ([`Reach.lean`](../lean/TDigest/Reach.lean)) holds for every
digest obtainable from `new_with_size` — or from a `TDigest::new` whose
arguments summarize some samples — by **any** sequence of `push`, `flush`,
`merge_sorted` (of ascending values), `merge_unsorted` and `merge_digests`
(of flushed digests), with `xs` the ghost list of all ingested samples.
`Extend<f64>` and `extend_values` are repeated `push`es; `FromIterator<f64>`
is `extend_values` on the default digest followed by `flush`.

```lean
theorem Reachable.bufInv    (h : Reachable d xs) : BufInv d xs
theorem Reachable.inv       (h : Reachable d xs) (hb : d.buffer = []) : Inv d xs
theorem Reachable.inv_flush (h : Reachable d xs) : Inv d.flush xs

/-- Bounded memory. -/
theorem Reachable.bounded (h : Reachable d xs) : Bounded d
  -- 0 < max_size, centroids.length ≤ max_size, buffer.length < 5 · max_size

/-- Exact summary statistics, buffered values included. -/
theorem Reachable.stats (h : Reachable d xs) :
    d.count = xs.length ∧ d.sum = rsum xs ∧ Extrema d.min d.max xs
theorem Reachable.mean  (h : Reachable d xs) (hne : xs ≠ []) :
    d.mean = some (rsum xs / xs.length)

/-- No mass is lost and the mean does not move. -/
theorem Reachable.conserves (h : Reachable d xs) (hb : d.buffer = []) :
    wsum d.centroids = xs.length ∧ msum d.centroids = rsum xs
```

So in exact arithmetic a digest is a *clustering* of its samples: positive
weights that count them, means whose weighted sum is their sum, and no mean
outside their range — however the samples were split into batches, buffered,
or merged.

### Queries

For every digest with `Inv d xs` (in particular every flushed reachable one):

| Theorem | Statement |
| --- | --- |
| `estimateQuantile_spec` | For `0 < q < 1`, `estimate_quantile(q)` is the piecewise-linear interpolation, at rank `q · count`, through the knots `(0, min)`, `(before i + weight i / 2, mean i)` for every centroid `i`, and `(count, max)`. The two inner `clamp`s of `interpolate_quantile` never change a value. |
| `estimateQuantile_mono` | `q₁ ≤ q₂ → estimate_quantile(q₁) ≤ estimate_quantile(q₂)`. |
| `estimateQuantile_mem` | Every estimate lies within the range of the samples. |
| `estimateQuantile_of_nonpos`, `_of_one_le` | `q ≤ 0` gives `min`, `q ≥ 1` gives `max`. |
| `estimateQuantile_eq_none_iff` | `None` exactly when no samples were ingested. |
| `quantiles_eq_map` | `quantiles(qs)` returns `estimate_quantile(q)` for every `q`, in order. |
| `scan_spec` | The left-to-right loop (`q <= 0.5`) and the right-to-left loop (`q > 0.5`) of `estimate_quantile` find the same centroid and the same weight before it. |
| `estimateRank_mono` | `v₁ ≤ v₂ → estimate_rank(v₁) ≤ estimate_rank(v₂)`: the estimated CDF is monotone, equal centroid means included. |
| `estimateRank_mem` | Every rank lies in `[0, 1]` (for every digest). |
| `estimateRank_of_lt_min`, `_of_max_le` | Below the least sample the rank is `0`; from the greatest sample on it is `1`. |
| `trimmedMean_mem` | Every trimmed mean lies within the range of the samples. |
| `trimmedMean_full` | `trimmed_mean(0, 1)` is the exact mean of the samples, hence equal to `mean()`. |

### Ingestion, one operation at a time

| Theorem | Statement |
| --- | --- |
| `inv_empty` | `new_with_size(n)` with `n > 0` satisfies `Inv` for no samples. |
| `inv_new` | `TDigest::new` from centroids that summarize `xs`, with matching statistics, satisfies `Inv` for `xs`, whether or not it recompresses. |
| `inv_mergeSorted` | `Inv d xs → ascending vs → Inv (d.merge_sorted vs) (xs ++ vs)`. Ascending input is needed only for `min` and `max`. |
| `inv_mergeUnsorted` | `Inv d xs → Inv (d.merge_unsorted vs) (xs ++ vs)`. |
| `bufInv_push`, `bufInv_extendValues` | `push` and `extend_values` preserve `BufInv`, including the automatic flush. |
| `inv_flush` | `BufInv d xs → Inv d.flush xs`. |
| `inv_mergeDigests` | Inputs that summarize `xs₁, …, xs_k` merge into a digest with `Inv` for `xs₁ ++ … ++ xs_k`; the inputs need not be sorted or bounded. |

### Bounded memory, for every number type

[`Size.lean`](../lean/TDigest/Size.lean) is generic in `α`, with no assumption
about its arithmetic or its order, so it holds for the `Float` instance too —
that is, for the computation the differential test compares with Rust,
rounding included.

```lean
theorem compress_length_le (h : 0 < maxSize) (count : α) (xs : List (Centroid α)) :
    (compress maxSize count xs).length ≤ maxSize

structure Bounded (d : Digest α) : Prop where
  maxSize_pos : 0 < d.maxSize
  length_le   : d.centroids.length ≤ d.maxSize
  buffer_lt   : d.buffer.length < bufferCapacity d.maxSize
```

`bounded_mergeSorted`, `bounded_mergeUnsorted`, `bounded_push`,
`bounded_flush`, `bounded_extendValues`, `bounded_mergeDigests` (bounded by the
largest input size, whatever the inputs) and `bounded_new` (for any number of
input centroids) show that every operation keeps a digest `Bounded`. The
reason is structural: closing a bucket advances the counter `k_limit`, and the
bucket opened when it reaches `max_size` has an infinite limit — the "final
bucket absorbs the remaining weight" rule. No assumption about `count` is
needed.

### Compression and the scale function

| Theorem | Statement |
| --- | --- |
| `compress_conserves` | One pass keeps weights positive and conserves the total weight and the first moment. |
| `compress_means` | Every resulting mean lies in any interval that contains all input means. |
| `compress_sorted` | A stream sorted by mean is compressed into centroids sorted by mean. |
| `sortCentroids_means` | Consequently the final `compressed.sort()` in `compress_sorted` and `merge_digests` only reorders centroids with *equal* means; the sequence of means is unchanged. |
| `merge_moment`, `merge_mean`, `interpolate_eq`, `fractionBetween_eq` | The overflow guards compute the plain formulas in exact arithmetic; `Centroid::merge` is the exact weighted mean. |
| `add_spec` | `Centroid::add` returns the combined sum and leaves the combined weight and weighted mean. |
| `kToQ_zero`, `kToQ_self`, `kToQ_half`, `kToQ_symm`, `kToQ_mono`, `kToQ_mem` | `k_to_q` is a monotone map of `[0, d]` onto `[0, 1]`, symmetric about `d / 2`. |
| `weightLimit_mono` | The bucket limits increase and stay below `count`, until the last, infinite one. |

## 4. Axioms

[`lean/TDigest/Audit.lean`](../lean/TDigest/Audit.lean) runs as part of
`lake build` and fails the build if any of the 71 headline theorems depends
on anything other than Lean's three standard axioms, `propext`,
`Classical.choice` and `Quot.sound` — in particular on `sorry` or on
`native_decide`:

```text
info: TDigest/Audit.lean: 11 theorems checked: standard axioms only    -- bounded memory
info: TDigest/Audit.lean: 8 theorems checked: standard axioms only     -- numeric helpers
info: TDigest/Audit.lean: 7 theorems checked: standard axioms only     -- scale function
info: TDigest/Audit.lean: 5 theorems checked: standard axioms only     -- compression
info: TDigest/Audit.lean: 8 theorems checked: standard axioms only     -- ingestion
info: TDigest/Audit.lean: 15 theorems checked: standard axioms only    -- queries
info: TDigest/Audit.lean: 17 theorems checked: standard axioms only    -- operation sequences
```

## 5. What is not proved

* **That the Rust code implements the model.** There is no mechanical
  translation from Rust to Lean. The link is the differential test of
  section 7: strong evidence, not proof.
* **Floating-point properties beyond bounded memory.** Monotonicity, ranges
  and conservation are proved in exact arithmetic. Section 6 describes how
  far they carry over to `f64`.
* **Accuracy.** Nothing is proved about how close an estimate is to the true
  quantile; the t-digest has no distribution-independent error bound. The
  measured accuracy is in [benchmarks.md](benchmarks.md).
* **Serialization.** The serde implementation and its validation are covered
  by Rust tests only (`tests/audit_regressions.rs`).
* **Contract violations.** NaN and infinite inputs, unsorted input to
  `merge_sorted`, queries on unflushed digests, and `TDigest::new` arguments
  that do not describe the same samples are outside the theorems, as they are
  outside the documented API contract.

## 6. Exact arithmetic and floating point

The theorems hold in exact arithmetic. Proving them made two things about the
floating-point implementation precise, and both were then measured.

**The quantile theorems need `count` to equal the total centroid weight.**
`Inv` requires it, and it holds exactly for every digest built by ingestion:
integer weights are summed without rounding below `2^53`. `TDigest::new`
does not check the relation, and deserialization accepts a relative mismatch
of up to `1e-9` to allow for rounding in fractional weights. With such a
mismatch the two loops of `estimate_quantile` — one counts weight up from
zero, the other down from `count` — no longer agree, and the estimate can
*decrease* across `q = 0.5`. In 200 000 random digests with 2–7 fractional
centroids and a `count` off by at most `9e-10` relative, `estimate_quantile`
decreased somewhere on a grid around `q = 0.5` for 97 478 of them, e.g.
`estimate_quantile(0.5) = 59.99863145554587` but
`estimate_quantile(0.500000000001) = 59.99863129130635`. The drop is of the
size of the mismatch.

**Monotonicity holds up to rounding.** In exact arithmetic the estimate at a
boundary between two centroids is the same from both sides. In `f64` the two
sides compute it with different formulas, and the results can differ in the
last bits. Probing every centroid boundary and centre, and two ulps either
side, of 3 000 digests built with `merge_sorted` (integer weights), 4 had a
decrease, the largest `1.6e-16` relative (one ulp); of 3 000 digests built
with `TDigest::new` from fractional weights, 174 had a decrease, the largest
`6.5e-15` relative. The property tests and the fuzz target check monotonicity
on fixed quantile grids, which do not hit these points.

For the same reason, `quantiles` and `estimate_quantile` agree bit for bit on
digests with integer weights (the fuzz target checks this), but can differ in
the last bit for `q > 0.5` when weights are fractional.

These are rounding effects of the size of a few ulps — or of the tolerated
count mismatch — and not errors of the algorithm. Both could be removed by
interpolating each segment between two knots with a single formula clamped to
the segment's end values, with one scan direction for all `q`; that change is
not part of this verification.

## 7. Differential testing

[`lean/Main.lean`](../lean/Main.lean) builds `tdigest-model`, which replays an
operation trace through the model at `Float`.
[`tests/lean_differential.rs`](../tests/lean_differential.rs) generates random
traces, runs them through the real `TDigest`, and compares the executable's
output with its own, line by line. The trace format is documented in
[`lean/README.md`](../lean/README.md#trace-format-of-tdigest-model); every
`f64` is written as its bit pattern, so the comparison is exact, down to
signed zeros.

Each scenario keeps four digests with compression sizes drawn from 1 to 500
and applies a random mix of `merge_sorted`, `merge_unsorted`, runs of `push`,
`flush`, `merge_digests` of up to five digests (empty and repeated ones
included), `TDigest::new` with fractional, unsorted and too many centroids,
`Centroid::add`, and resets. Batches have 1 to 3 000 values. After queries
it compares the summary statistics (also before flushing), every centroid,
23 scalar quantiles (including `q` just around `0.5`, negative and above one,
and infinite), four bulk `quantiles` calls, ranks at centroid means, samples,
interpolated values and infinities, eleven trimmed-mean intervals (including
empty, reversed and NaN bounds), and `mean`.

Values come from nine distributions: small integers (many exact ties), uniform
values, random bit patterns over every finite exponent including subnormals,
`±f64::MAX` and other extremes (sums overflow, so the overflow guards of
`merge`, `interpolate`, `fraction_between` and `mean` run), tight clusters
(near-ties) and heavy-tailed values. The suite runs 240 scenarios with about
1.45 million values and compares 103 787 outputs. It takes about three seconds
in release mode, and also passes in debug mode, where every `debug_assert!` of
the crate is active.

**The test catches small changes.** Each of the following one-token
mutations of the model makes it fail: `<=` instead of `<` in the
two-way merge of `compress_sorted`; `>` instead of `>=` in the last-bucket
test of `weight_limit`; starting `k_limit` at 1 instead of 2; `>` instead of
`>=` in the right-to-left loop of `estimate_quantile`; a buffer of four
instead of five times the compression; the opposite formula in `interpolate`;
and removing the `is_finite` guard of `mean` or of `fraction_between`. The
mutations that survive are equivalent: `k_to_q` returns exactly `0.5` from
either branch at `k / d = 0.5`, the early `break` of `trimmed_mean` only skips
centroids with no overlap, and the equal-means shortcut of `Centroid::merge`
returns the same mean as the general path (`interpolate(m, m, f) = m`).

Without the executable the test is skipped with a notice, so that
`cargo test` works without Lean. `TDIGEST_REQUIRE_LEAN_MODEL=1` turns the
skip into a failure; CI sets it in the job that builds the model.

## 8. Keeping model and code in sync

A change to the algorithm in `src/lib.rs` has to be made in
`lean/TDigest/Model.lean` as well, followed by whatever proofs break.
`./scripts/verify.sh` then fails until the two agree bit for bit and the
proofs go through again. Changes that do not affect results — allocation,
capacity reservations, `debug_assert!`s, the order in which independent
operations are evaluated, documentation — need no change to the model. When in
doubt, change the Rust code alone and run the differential test: if it still
passes, the model did not need to change.
