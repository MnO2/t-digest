# Improvement plans

Execution-ready plans for improving the `tdigest` crate. Each file is a self-contained
workstream that one agent can pick up and execute end to end.

## Workstreams

All six workstreams have been carried out; the plans record the reasoning and,
where it mattered, the measured outcome ("Execution result"). The
[CHANGELOG](../../CHANGELOG.md) lists what shipped in which release.

| # | Plan | Status |
|---|------|--------|
| 1 | [benchmarks.md](benchmarks.md) — criterion suite + accuracy harness | Done in 1.0.0 |
| 2 | [mutable-api.md](mutable-api.md) — buffered mutable ingestion API | Done in 1.0.0 |
| 3 | [correctness.md](correctness.md) — NaN policy, `estimate_rank`, edge cases | Done in 1.0.0 and 1.0.1 |
| 4 | [testing.md](testing.md) — property tests, fuzzing, tighter assertions | Done in 1.0.0 and 1.0.1 |
| 5 | [performance.md](performance.md) — micro-optimizations | Done in 1.0.0 and 1.0.1; item 7 after 1.0.1 (unreleased) |
| 6 | [packaging.md](packaging.md) — feature rename, no_std, docs, CI | Done in 1.0.0 |

Since then the algorithm has been verified in Lean 4 and compared with other
crates ([verification.md](../verification.md),
[benchmarks.md](../benchmarks.md)). Two open questions of these plans are
settled by that work:

- **The trailing re-sort** (performance item 3): in exact arithmetic the
  compressed means are already sorted, so the sort only orders equal means by
  weight (Lean: `compress_sorted`, `sortCentroids_means`). In floating point it
  can also repair a mean that rounding moved below its predecessor, which is
  one more reason it was kept.
- **`quantiles` versus `estimate_quantile`** (performance item 6): the bulk
  query returns what the scalar one returns (Lean: `quantiles_eq_map`), and
  since the interpolation of the Unreleased section both compute the same
  bits, also with fractional weights.

## Future work

In order of expected value; none has a plan yet.

- **Interpolation for overlapping centroids.** The interpolation of the
  Unreleased section reproduces each centroid's mean, which made tail
  estimates several times more accurate and is monotone in floating point by
  construction (see [benchmarks.md](../benchmarks.md#4-what-the-numbers-say)
  and [verification.md](../verification.md#6-exact-arithmetic-and-floating-point)).
  Where centroids overlap, after streaming or merging, a mean is not the
  average over its rank interval, and the rank error in the body can grow
  (uniform stream: 1.0e-3 → 2.9e-3). A rule that trusts small centroids
  squeezed between large ones less would help, if it can stay monotone.
- **The boundary between the last two centroids.** It is estimated from the
  means by a monotone cubic and is too high in strongly convex tails, which
  makes p99.95 (at compression 100) no better or worse than before; the
  DataSketches t-digest still reaches 0.13% at p99.9 on the lognormal data
  with smaller tail centroids.
- **Query throughput.** `estimate_quantile` walks from the largest centroid
  down for every `q` and computes two boundary values per query: p99 takes 14
  instead of 4 ns, and queries spread over the whole range cost about twice as
  much as in 1.0.1 (34 against 18 ns in the comparison). `merge_sorted` is as
  fast as in 0.2.3 again (performance item 7). For digests with integer
  weights the scan itself could add four weights per dependent addition,
  exactly; on the 1.0.1 interpolation a prototype cut 2–3 ns of latency but
  nothing on sorted-quantile throughput
  ([benchmarks.md](../benchmarks.md#5-where-101-lost-time-against-023)).
  Profile before changing anything; results must stay bit for bit the same as
  the Lean model's.
- **Streaming accuracy.** `push` is 5–110 times less accurate (maximum rank
  error) than one batch, most likely because every flush recompresses the
  existing centroids; a larger or adaptive buffer would trade memory for
  accuracy.
- **Selectable scale functions (k0/k1/k2/k3):** `k_to_q` hardcodes one scale
  function; the t-digest paper's alternatives trade tail accuracy vs. centroid
  budget. API design question (const generic? enum field?) — needs a plan.
- **CI benchmark regression tracking** (codspeed / bencher.dev).
- **`Centroid::add` API cleanup** (leaks internal running-sum detail) — semver
  break, batch for 2.0.

## Ground rules for all workstreams

These come from `CLAUDE.md` and existing conventions — do not deviate:

- Single-file library: all library code stays in `src/lib.rs`; tests are inline
  `#[cfg(test)]` at the bottom.
- Existing immutable API (`merge_sorted`, `merge_unsorted` taking `&self` and
  returning a new `TDigest`) must not break. This crate is 1.0 — no semver-major
  changes unless a plan explicitly says the change is additive.
- `Option<f64>` for fallible queries, never NaN sentinels.
- `#[must_use]` on methods returning new values; `#[non_exhaustive]` on public structs.
- `debug_assert` for invariant checks unless a plan says otherwise.
- No new runtime dependencies by default. Dev-dependencies (criterion, proptest,
  rand) are fine.
- Format with rustfmt (`max_width = 120`); run `cargo fmt --all -- --check`,
  `cargo test --all-features`, and `cargo check --all-features` before finishing.
- MSRV is 1.62 — verify any new syntax/APIs against it (CI has an MSRV job).
