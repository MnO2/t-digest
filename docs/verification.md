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
sign test in `interpolate`, the halving in `fraction_between`, the
`is_finite` test in `mean`, and the clamps of the quantile interpolation.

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
| `clampTo`, `profile` | `clamp_to`, `profile` |
| `scanRight`, `knot`, `secant`, `knotSlope`, `boundary`, `interpolateQuantile`, `estimateQuantile` | the loop of `estimate_quantile`, `knot`, `secant`, `slope_between`, `inner_boundary` and `boundaries_of`, `interpolate_quantile` |
| `rightStarts`, `partitionPoint`, `quantiles` | `quantiles` |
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
  return the same index on a partitioned slice, which the starts of the rank
  intervals always are for non-negative weights.
* `estimate_quantile` computes the slope at the centre of its centroid once for
  both boundary values, and `quantiles` computes every secant, slope and
  boundary value once; the model computes each boundary value with `boundary`.
  The values are the same.
* `BUFFER_FACTOR.saturating_mul(max_size)` does not saturate; it differs only
  for `max_size` above `usize::MAX / 5`.
* Rust panics on states that violate the invariants (a zero `max_size`,
  `unwrap` of a missing `min` on a non-empty digest, `clamp` with
  `min > max`). The model returns a default value there instead, and the
  invariant `Inv` below rules these states out.

## 3. What is proved

All statements are excerpts; the exact forms are in the files named, and
`lean/TDigest/Audit.lean` lists the 78 headline theorems (section 4).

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
| `estimateQuantile_spec` | For `0 < q < 1`, `estimate_quantile(q)` is `interpolate_quantile` in the centroid `i` whose rank interval `[before i, before (i + 1))` contains the rank `q · count`, between the centroid's boundary values `boundary i` and `boundary (i + 1)`. |
| `scan_spec` | The loop of `estimate_quantile`, which subtracts weights from `count` from the last centroid down, finds that centroid and the weight before it. |
| `profile_mono` | Every profile is non-decreasing on `[0, 1]`, wherever the centroid's mean lies between its boundary values. |
| `boundary_mem`, `boundary_mono`, `boundary_range` | The value at the boundary between two centroids lies between their means; so the boundary values run from `min` to `max` without ever decreasing. |
| `interpolateQuantile_mono`, `interpolateQuantile_mem` | Within a centroid's rank interval, the estimate is non-decreasing in the rank and stays between the centroid's boundary values. |
| `estimateQuantile_mono` | `q₁ ≤ q₂ → estimate_quantile(q₁) ≤ estimate_quantile(q₂)`. |
| `estimateQuantile_mem` | Every estimate lies within the range of the samples. |
| `estimateQuantile_of_nonpos`, `_of_one_le` | `q ≤ 0` gives `min`, `q ≥ 1` gives `max`. |
| `estimateQuantile_eq_none_iff` | `None` exactly when no samples were ingested. |
| `quantiles_eq_map` | `quantiles(qs)` returns `estimate_quantile(q)` for every `q`, in order. |
| `estimateRank_mono` | `v₁ ≤ v₂ → estimate_rank(v₁) ≤ estimate_rank(v₂)`: the estimated CDF is monotone, equal centroid means included. |
| `estimateRank_mem` | Every rank lies in `[0, 1]` (for every digest). |
| `estimateRank_of_lt_min`, `_of_max_le` | Below the least sample the rank is `0`; from the greatest sample on it is `1`. |
| `trimmedMean_mem` | Every trimmed mean lies within the range of the samples. |
| `trimmedMean_full` | `trimmed_mean(0, 1)` is the exact mean of the samples, hence equal to `mean()`. |

The interpolation itself is described in
[architecture.md](architecture.md#estimate_quantile----querying): within its
rank interval, each centroid is a monotone *profile* between two boundary
values, and the profile's average is the centroid's mean. That the profiles
reproduce the means, and that a digest of single samples interpolates linearly
between them, are design properties checked by tests
(`tests/quantile_regressions.rs`), not theorems.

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
`lake build` and fails the build if any of the 78 headline theorems depends
on anything other than Lean's three standard axioms, `propext`,
`Classical.choice` and `Quot.sound` — in particular on `sorry` or on
`native_decide`:

```text
info: TDigest/Audit.lean: 11 theorems checked: standard axioms only    -- bounded memory
info: TDigest/Audit.lean: 8 theorems checked: standard axioms only     -- numeric helpers
info: TDigest/Audit.lean: 7 theorems checked: standard axioms only     -- scale function
info: TDigest/Audit.lean: 5 theorems checked: standard axioms only     -- compression
info: TDigest/Audit.lean: 8 theorems checked: standard axioms only     -- ingestion
info: TDigest/Audit.lean: 22 theorems checked: standard axioms only    -- queries
info: TDigest/Audit.lean: 17 theorems checked: standard axioms only    -- operation sequences
```

## 5. What is not proved

* **That the Rust code implements the model.** There is no mechanical
  translation from Rust to Lean. The link is the differential test of
  section 7: strong evidence, not proof.
* **Floating-point properties beyond bounded memory.** Monotonicity, ranges
  and conservation are proved in exact arithmetic. Section 6 describes how
  far they carry over to `f64`; for quantile estimates the argument there is
  informal and backed by tests.
* **Accuracy.** Nothing is proved about how close an estimate is to the true
  quantile; the t-digest has no distribution-independent error bound. That
  the interpolation reproduces each centroid's mean is tested, not proved. The
  measured accuracy is in [benchmarks.md](benchmarks.md).
* **Serialization.** The serde implementation and its validation are covered
  by Rust tests only (`tests/audit_regressions.rs`).
* **Contract violations.** NaN and infinite inputs, unsorted input to
  `merge_sorted`, queries on unflushed digests, and `TDigest::new` arguments
  that do not describe the same samples are outside the theorems, as they are
  outside the documented API contract.

## 6. Exact arithmetic and floating point

The theorems hold in exact arithmetic. Proving them made two things about the
floating-point behaviour of the 1.0 interpolation precise. Both were
measured, and the interpolation was then redesigned so that neither can
happen.

**What the proofs revealed about 1.0.** The 1.0 interpolation searched for the
centroid from the left for `q <= 0.5` and from the right above, and computed
the two halves of each segment between neighbouring centroid centres with
different formulas.

* The two searches agree only when `count` equals the total centroid weight,
  which `Inv` requires. `TDigest::new` does not check the relation, and
  deserialization accepts a relative mismatch of up to `1e-9`. With such a
  mismatch the estimate could *decrease* across `q = 0.5`: in 200 000 random
  digests with 2–7 fractional centroids and a `count` off by at most `9e-10`
  relative, it did for 97 478 of them, by about the size of the mismatch.
* At a boundary between two centroids the two formulas could differ in the
  last bits. Probing every centroid boundary and centre, and two ulps either
  side, 4 of 3 000 digests built with `merge_sorted` had a decrease (at most
  `1.6e-16` relative, one ulp), and so had 174 of 3 000 digests built with
  `TDigest::new` from fractional weights (at most `6.5e-15`).
* For the same reason `quantiles`, which searched with running totals from the
  left, could differ from `estimate_quantile` in the last bit above the median
  when weights were fractional.

**Monotone in floating point by construction.** The current interpolation is
non-decreasing in `q` in IEEE-754 arithmetic too, for every digest whose
centroids are sorted by mean, have positive weights and means within
`[min, max]`, fractional weights and any `count` included. The argument uses
only that correctly rounded operations are monotone in each argument:

1. `rank = q * count` does not decrease when `q` grows.
2. Every `q` uses the same loop, which subtracts weights from `count` from the
   last centroid down. So every rank interval has exactly one start, whatever
   the rounding, and the starts do not decrease from the first centroid to the
   last. The centroid found is the last one whose start is at or below
   `rank`, which cannot move down when `rank` grows. `quantiles` computes the
   same starts and finds the same centroid by binary search.
3. Within a centroid, every step is a non-decreasing function of the previous
   one: the relative position `(rank - start) / weight`, clamped to `[0, 1]`;
   the profile, each branch of which combines the position only through
   non-decreasing operations on non-negative factors; `interpolate` between the
   two boundary values, which is non-decreasing in its fraction in both of its
   branches; and the final clamp to the two boundary values.
4. Across centroids, each centroid's estimates lie between its two boundary
   values, and the computed boundary values never decrease: each one is
   clamped to the means of the two centroids it separates, and the first and
   the last are `min` and `max`.

This argument is not mechanized: the Lean theorems are about exact
arithmetic, and the differential test shows that Rust and the model compute
the same bits, not that those bits are monotone. Regression tests in
[`tests/quantile_regressions.rs`](../tests/quantile_regressions.rs) check it
where 1.0 failed. They probe every centroid boundary and centre, and two ulps
either side, of 3 000 digests built with `merge_sorted` and of 3 000 digests
with fractional weights; probe around `q = 0.5` 20 000 digests whose `count`
is off by up to `9e-10` relative, and a deserialized one; and require in all
cases that `quantiles` returns the bits `estimate_quantile` returns. Each of
these tests fails on the 1.0 interpolation.

The theorems still need `count` to equal the total centroid weight, as `Inv`
requires: only then is the estimate the one section 3 describes.
Floating-point monotonicity does not need it.

## 7. Differential testing

[`lean/Main.lean`](../lean/Main.lean) builds `tdigest-model`, which replays an
operation trace through the model at `Float`.
[`tests/lean_differential.rs`](../tests/lean_differential.rs) generates random
traces, runs them through the real `TDigest`, and compares the executable's
output with its own, line by line. The trace format is documented in
[`lean/README.md`](../lean/README.md#trace-format-of-tdigest-model); every
`f64` is written as its bit pattern, so the comparison is exact, down to
signed zeros. The one exception is NaN, whose sign and payload IEEE 754 leaves
to the platform: x86-64 produces NaNs with the sign bit set, AArch64 without,
and Lean's `Float.toBits` writes every NaN as `0x7ff8000000000000`. Both sides
therefore write NaN in that one form, and only "NaN or not" is compared. NaN
occurs as the `sum` of a digest whose values overflowed in both directions.

Each scenario keeps four digests with compression sizes drawn from 1 to 500
and applies a random mix of `merge_sorted`, `merge_unsorted`, runs of `push`,
`flush`, `merge_digests` of up to five digests (empty and repeated ones
included), `TDigest::new` with fractional, unsorted and too many centroids,
`Centroid::add`, and resets. Batches have 1 to 3 000 values. After queries
it compares the summary statistics (also before flushing), every centroid,
23 scalar quantiles (including `q` just around `0.5`, negative and above one,
and infinite) and the quantiles at the start and the centre of the rank
intervals of the three outermost centroids at either end, with the next
larger `f64`, four bulk `quantiles` calls, ranks at centroid means, samples,
interpolated values and infinities, eleven trimmed-mean intervals (including
empty, reversed and NaN bounds), and `mean`.

Values come from nine distributions: small integers (many exact ties), uniform
values, random bit patterns over every finite exponent including subnormals,
`±f64::MAX` and other extremes (sums overflow, so the overflow guards of
`merge`, `interpolate`, `fraction_between` and `mean` run), tight clusters
(near-ties) and heavy-tailed values. The suite runs 240 scenarios with about
1.32 million values and compares 126 975 outputs. It takes about three seconds
in release mode, and also passes in debug mode, where every `debug_assert!` of
the crate is active.

**The test catches small changes.** Each of the following one-token
mutations of the model's quantile interpolation makes it fail: `∧` instead of
`∨` in the single-sample test of `boundary`; `+` instead of `-` before the
second slope term of the Hermite polynomial; the two weights of the
Fritsch–Butland mean swapped; `pos == 1` instead of `pos == 0` for the first
centroid; `<` instead of `≤` in the single-sample test of
`interpolateQuantile`; `<` instead of `≤` in the loop of `estimate_quantile`;
the detached maximum in the first instead of the last centroid; `<` instead
of `≤` in the sign test of the parabola; and a search result in `quantiles`
that is not decremented. The four mutations that survive do not change a
result, or only on inputs that rounding almost never produces: `∨` instead of
`∧` in the test of `knotSlope` (with sorted means no secant is negative, and
a zero secant makes the harmonic mean zero as well), `≤` instead of `<` at the
centre of a single sample (both branches give the mean there), `<` instead of
`≤` in the upper test of `clampTo` (both give the upper bound), and `≤` instead
of `<` in the lower-third test of the profile (the two shapes differ only by
rounding, and only when `3 t` rounds to exactly one). Elsewhere in the model,
these mutations make it fail too: `<=` instead of `<` in the two-way merge of
`compress_sorted`; `>` instead of `>=` in the last-bucket test of
`weight_limit`; starting `k_limit` at 1 instead of 2; a buffer of four instead
of five times the compression; the opposite formula in `interpolate`; and
removing the `is_finite` guard of `mean` or of `fraction_between`.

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
