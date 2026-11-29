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
  query finds the same centroid as the scalar one (Lean: `quantiles_eq_map`);
  with fractional weights the two can differ in the last bit above the median.

## Future work

In order of expected value; none has a plan yet.

- **Monotone and tail-accurate interpolation.** The 1.0 interpolation is
  proved monotone but is less accurate in the far tail of skewed data than
  0.2.3's (lognormal p99.9: 5.4% against 0.79%; see
  [benchmarks.md](../benchmarks.md#4-what-the-numbers-say)). Dunning's
  reference implementation treats singleton centroids at the tails specially;
  the DataSketches t-digest reaches 0.13%. Any candidate can be checked for
  monotonicity in the Lean model before it is measured.
- **Exact floating-point monotonicity.** The estimate can decrease by a few
  ulps at centroid boundaries, and by the size of a tolerated `count`/weight
  mismatch across `q = 0.5` ([verification.md](../verification.md#6-exact-arithmetic-and-floating-point)).
  Interpolating each segment with one formula clamped to its end values, from
  one scan direction, removes both.
- **Scalar-query latency.** Performance item 7 made `merge_sorted` as fast as
  in 0.2.3 again (1008 against 1019 M values/s in the same run), but a single
  `estimate_quantile` is still about 2.5 ns slower (16.1 against 13.6 ns):
  after the scan, 1.0's monotone interpolation is a longer chain of dependent
  operations. For digests with integer weights, the scan
  itself could add four weights per dependent addition, exactly. In a prototype
  that cut 2–3 ns of latency, but it brought nothing on sorted-quantile
  throughput
  ([benchmarks.md](../benchmarks.md#5-where-101-lost-time-against-023)).
- **Streaming accuracy.** `push` is 4–15 times less accurate than one batch,
  most likely because every flush recompresses the existing centroids; a
  larger or adaptive buffer would trade memory for accuracy.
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
