# Benchmarks

All numbers on this page were measured on one machine and are meant to be
reproduced on yours; the commands are given with each table.

* **Machine:** Apple M4 Pro (12 cores), 24 GB RAM, macOS 27.0.1, with an
  ordinary desktop background load (load average about 3.7, and 4 to 5 for the
  measurements of the new interpolation).
* **Toolchain:** rustc 1.97.0, `--release`.
* **Everything is single-threaded.**
* **Versions.** "Unreleased" is this repository with the quantile
  interpolation of the [changelog](../CHANGELOG.md)'s Unreleased section;
  "1.0.1" is the release before it, measured on the same machine in the same
  session. The interpolation does not change ingestion, so the ingestion rows
  of section 1 were measured once, before it.

Contents:

1. [Throughput of this crate](#1-throughput-of-this-crate)
2. [Accuracy of this crate](#2-accuracy-of-this-crate)
3. [Comparison with other Rust quantile sketches](#3-comparison-with-other-rust-quantile-sketches)
4. [What the numbers say](#4-what-the-numbers-say)

## 1. Throughput of this crate

```bash
cargo bench
```

[`benches/tdigest.rs`](../benches/tdigest.rs) uses Criterion with fixed seeds.
Values are uniform in `[-1e6, 1e6)`, and the compression size is 100 unless
stated otherwise. The table gives Criterion's median time; throughput is
derived from it.

| Benchmark | Input | Time | Throughput |
| --- | --- | ---: | ---: |
| `merge_sorted` into an empty digest | 10 000 sorted values | 18.2 µs | 549 M values/s |
| | 100 000 | 172 µs | 580 M values/s |
| | 1 000 000 | 1.75 ms | 572 M values/s |
| `merge_unsorted` into an empty digest | 10 000 values | 89.4 µs | 112 M values/s |
| | 100 000 | 1.11 ms | 90 M values/s |
| | 1 000 000 | 13.5 ms | 74 M values/s |
| one value at a time, `push` + `flush` | 10 000 values | 107 µs | 93 M values/s |
| one value at a time, `merge_unsorted(vec![v])` | 10 000 values | 2.53 ms | 4.0 M values/s |
| `merge_sorted` of a small batch | 1 / 10 / 100 values | 35 / 57 / 292 ns | |
| `flush` into a digest of 10 000 values | 1 / 100 / 499 pending values | 274 ns / 874 ns / 3.76 µs | |
| `merge_digests` | 10 digests of 1 000 values | 15.2 µs | |
| | 100 digests of 1 000 values | 210 µs | |
| `estimate_quantile` on 100 000 values | p50 / p99 | 25.0 / 14.1 ns | |
| | 100 quantiles, one call each | 4.36 µs | 43.6 ns per quantile |
| `quantiles` | 100 quantiles at once | 1.73 µs | 17.3 ns per quantile |
| | none / p50 / p99 | 3.7 / 46.2 / 30.8 ns | |
| `merge_sorted` of 100 000 sorted values | compression 50 / 100 / 500 | 180 / 180 / 181 µs | |

Queries before and after the interpolation changed, measured in the same
session (`cargo bench -- estimate_quantile`):

| Benchmark | 1.0.1 | unreleased |
| --- | ---: | ---: |
| `estimate_quantile`, p50 | 20.8 ns | 25.0 ns |
| `estimate_quantile`, p99 | 4.3 ns | 14.1 ns |
| 100 quantiles, one call each | 1.42 µs | 4.36 µs |
| `quantiles`, 100 quantiles at once | 813 ns | 1.73 µs |
| `quantiles`, none / p50 / p99 | 3.4 / 41.0 / 20.3 ns | 3.7 / 46.2 / 30.8 ns |

* Buffered `push` is 24 times faster than inserting one value at a time
  through the immutable API, which recompresses on every call.
* `estimate_quantile` walks from the largest centroid down: p99 visits a
  handful of centroids, p50 half of them and p1 nearly all. One direction for
  every `q` is what makes the estimate monotone in floating point; 1.0.1
  walked from the nearer end. Every query then computes the two boundary
  values of its centroid from four secants and three slopes of the monotone
  cubic, and its profile. That is why p99 now takes 14 instead of 4 ns, and why
  single queries spread over the whole range cost three times as much.
* `quantiles` computes the starts of the rank intervals and every boundary
  value once and binary-searches the starts, so it wins from a few quantiles
  on; for a single quantile it pays for the result vector.
* Ingestion of sorted data hardly depends on the compression size: the cost
  is the per-value merge loop, not the number of centroids.

## 2. Accuracy of this crate

```bash
cargo run --release --example accuracy
```

[`examples/accuracy.rs`](../examples/accuracy.rs) compares estimates with the
exact quantiles of one million deterministic samples. `single` ingests one
sorted batch; `streamed` merges 100 digests of 10 000 samples each. The
reference is the sorted sample at index `round(q · (n − 1))`. Relative errors
at compression 100, 1.0.1 → unreleased:

| Distribution | Mode | p50 | p99 | p99.9 | p99.95 | p99.99 |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| uniform(0, 1) | single | 0.014% → 0.013% | 0.0011% → 0.0008% | 0.0001% → 0.0001% | exact → 0.0001% | 0.0001% → 0.0002% |
| | streamed | 0.010% → 0.0079% | 0.0015% → 0.0020% | 0.0037% → 0.0039% | 0.0032% → 0.0032% | 0.0024% → 0.0032% |
| normal(0, 1) | single | (abs. 6.8e-5 → 1.2e-4) | 0.22% → 0.053% | 1.2% → 0.12% | 0.60% → 0.38% | 1.1% → 0.29% |
| | streamed | (abs. 3.9e-5 → 8.0e-5) | 0.23% → 0.071% | 1.1% → 0.071% | 0.50% → 0.33% | 0.36% → 1.2% |
| lognormal(0, 1) | single | 0.054% → 0.023% | 0.66% → 0.12% | 5.4% → 0.77% | 2.5% → 2.6% | 8.6% → 3.9% |
| | streamed | 0.069% → 0.039% | 0.63% → 0.084% | 5.6% → 1.2% | 2.4% → 2.0% | 5.2% → 0.91% |
| exponential(1) | single | 0.035% → 0.0050% | 0.31% → 0.074% | 1.9% → 0.18% | 0.87% → 0.84% | 2.3% → 0.30% |
| | streamed | 0.031% → 0.0005% | 0.30% → 0.063% | 1.9% → 0.30% | 0.75% → 0.82% | 1.3% → 1.2% |
| bimodal | single | (abs. 4.1e-3 → 5.2e-3) | 0.087% → 0.012% | 0.71% → 0.076% | 0.27% → 0.27% | 1.2% → 0.29% |
| | streamed | (abs. 2.5e-3 → 3.2e-3) | 0.083% → 0.0076% | 0.71% → 0.11% | 0.20% → 0.27% | 0.51% → 0.30% |
| adversarial | single, streamed | 0.0001% | exact | exact | exact | exact |

The medians of the normal and bimodal samples are close to zero, so their
absolute errors are given. The adversarial input is the ramp `1..=600 000`
followed by 400 000 copies of `1e6`: estimates on the ramp are off by half a
rank, and the plateau is exact. These are observations for these samples,
not error bounds; the t-digest has no distribution-independent error bound.

At p99, p99.9 and p99.99 the unreleased interpolation is up to 16 times more
accurate than 1.0.1 on the normal, lognormal, exponential and bimodal samples,
except for the streamed normal p99.99 (0.36% → 1.2%) and the streamed
exponential p99.99, which is about unchanged. On the uniform sample, whose
quantile function is a straight line, both stay within 0.004%. p99.95, which
lies at the centre of the second-to-last centroid, is about as accurate as
before (section 4).

## 3. Comparison with other Rust quantile sketches

```bash
cd comparison && cargo run --release
```

[`comparison/`](../comparison) is a separate package that runs this crate and
other quantile sketches from crates.io on the same data and prints Markdown
tables. Its [README](../comparison/README.md) describes the rules: same data
generated up front, ordinary public APIs only, comparable parameters
(compression 100 for every t-digest, α = 1% for DDSketch, ε = 0.001 for
CKMS and Greenwald-Khanna, k = 200 for KLL), best of several runs.

| Sketch | Algorithm | Parameters |
| --- | --- | --- |
| `tdigest`, unreleased (this repository) | t-digest after folly, buffered `push`, interpolation that reproduces the centroid means | `new_with_size(100)` |
| `tdigest` 1.0.1 | the same with linear interpolation between centroid means | `new_with_size(100)` |
| `tdigest` 0.2.3 | the previous release line of this crate | `new_with_size(100)` |
| `tdigests` 1.0.1 | t-digest, built from batches | `compress(100)` |
| `pdatastructs` 0.7.0 | merging t-digest, scale function k1 | `K1::new(100.0)`, backlog 500 |
| `datasketches` 0.7.0 t-digest | MergingDigest of Dunning and Ertl | `TDigestMut::new(100)` |
| `sketches-ddsketch` 0.4.2 | DDSketch | defaults: α = 1%, at most 2048 bins |
| `quantiles` 0.7.1 CKMS | biased quantiles, rank error ε q n | ε = 0.001 |
| `quantiles` 0.7.1 GK | Greenwald-Khanna, rank error ε n | ε = 0.001 |
| `datasketches` 0.7.0 KLL | randomized compaction | k = 200 |

One million values per distribution. `stream` inserts one value at a time,
`batch` hands over the whole vector, `merge of 100` merges 100 partial
sketches.

### Maximum rank error over q = 0.001, 0.01, 0.1, 0.5, 0.9, 0.99, 0.999

The rank error of an estimate is the distance between `q` and the fraction of
samples it lies above, so `1e-3` means "off by 0.1% of the data". It is the
metric to compare across sketches.

| Sketch | Ingestion | uniform | normal | lognormal | exponential | bimodal | adversarial |
|---|---|---:|---:|---:|---:|---:|---:|
| **tdigest, unreleased** | stream | 2.9e-3 | 3.1e-4 | 1.3e-3 | 2.6e-3 | 2.0e-3 | 0 |
| **tdigest, unreleased** | batch | 7.4e-5 | 6.2e-5 | 9.5e-5 | 3.7e-5 | 1.8e-5 | 0 |
| **tdigest, unreleased** | merge of 100 | 3.3e-4 | 2.8e-4 | 1.6e-4 | 2.0e-4 | 2.5e-4 | 0 |
| tdigest 1.0.1 | stream | 1.0e-3 | 5.1e-4 | 1.5e-3 | 2.3e-3 | 1.5e-3 | 0 |
| tdigest 1.0.1 | batch | 7.7e-5 | 1.4e-4 | 2.0e-4 | 1.5e-4 | 1.2e-4 | 0 |
| tdigest 1.0.1 | merge of 100 | 3.1e-4 | 2.1e-4 | 2.7e-4 | 2.6e-4 | 1.7e-4 | 0 |
| tdigest 0.2.3 | stream | 1.6e-3 | 1.9e-4 | 1.2e-3 | 1.8e-3 | 8.8e-4 | 3.2e-4 |
| tdigest 0.2.3 | batch | 5.2e-5 | 6.4e-5 | 3.9e-5 | 1.1e-4 | 1.5e-3 | 5.0e-5 |
| tdigest 0.2.3 | merge of 100 | 3.1e-4 | 1.9e-4 | 1.5e-4 | 2.4e-4 | 4.5e-4 | 4.5e-5 |
| tdigests 1.0.1 | batch | 7.7e-5 | 1.5e-4 | 2.1e-4 | 1.4e-4 | 1.3e-4 | 0 |
| tdigests 1.0.1 | merge of 100 | 1.1e-4 | 1.5e-4 | 2.7e-4 | 1.4e-4 | 1.2e-4 | 0 |
| pdatastructs 0.7.0 | stream | 4.6e-4 | 2.4e-4 | 6.9e-4 | 5.4e-4 | 3.3e-4 | 0 |
| datasketches t-digest | stream | 5.0e-4 | 1.4e-4 | 1.1e-3 | 5.1e-4 | 2.6e-4 | 0 |
| datasketches t-digest | merge of 100 | 4.9e-4 | 3.7e-4 | 2.1e-3 | 1.5e-3 | 5.3e-4 | 0 |
| sketches-ddsketch | stream, merge | 8.9e-3 | 4.3e-4 | 4.0e-3 | 1.6e-3 | 2.3e-3 | 4.0e-1 |
| quantiles CKMS | stream | 8.4e-4 | 7.6e-4 | 7.7e-4 | 8.2e-4 | 9.3e-4 | 4.8e-4 |
| quantiles CKMS | merge of 100 | 1.6e-1 | 1.6e-1 | 1.6e-1 | 1.6e-1 | 1.6e-1 | 1.6e-2 |
| quantiles GK | stream | 1.0e-3 | 1.0e-3 | 1.0e-3 | 1.0e-3 | 1.0e-3 | 8.5e-4 |
| datasketches KLL | stream | 3.2e-3 | 2.9e-3 | 4.4e-3 | 1.1e-2 | 3.2e-3 | 2.3e-3 |
| datasketches KLL | merge of 100 | 8.1e-4 | 7.1e-3 | 2.5e-3 | 2.0e-3 | 2.5e-3 | 1.4e-3 |

KLL is randomized; its rows change from run to run.

### Relative value error at p99.9

| Sketch | Ingestion | uniform | normal | lognormal | exponential | bimodal | adversarial |
|---|---|---:|---:|---:|---:|---:|---:|
| **tdigest, unreleased** | stream | 0.012% | 0.12% | 4.9% | 0.066% | 0.11% | 0 |
| **tdigest, unreleased** | batch | 0.00012% | 0.12% | 0.77% | 0.18% | 0.076% | 0 |
| **tdigest, unreleased** | merge of 100 | 0.015% | 0.28% | 0.35% | 0.21% | 0.033% | 0 |
| tdigest 1.0.1 | stream | 0.011% | 1.3% | 9.6% | 1.8% | 0.52% | 0 |
| tdigest 1.0.1 | batch | 0.000072% | 1.2% | 5.4% | 1.9% | 0.71% | 0 |
| tdigest 1.0.1 | merge of 100 | 0.014% | 0.72% | 4.8% | 1.4% | 0.48% | 0 |
| tdigest 0.2.3 | stream | 0.010% | 0.17% | 2.2% | 0.53% | 0.12% | 0 |
| tdigest 0.2.3 | batch | 0.0000071% | 0.091% | 0.79% | 0.15% | 0.058% | 0 |
| tdigest 0.2.3 | merge of 100 | 0.014% | 0.40% | 0.38% | 0.30% | 0.20% | 0 |
| tdigests 1.0.1 | batch | 0.00016% | 1.3% | 5.7% | 2.1% | 0.76% | 0 |
| pdatastructs 0.7.0 | stream | 0.0098% | 0.18% | 4.8% | 4.5% | 0.28% | 0 |
| datasketches t-digest | stream | 0.0010% | 0.058% | 0.13% | 0.13% | 0.0032% | 0 |
| datasketches t-digest | merge of 100 | 0.00056% | 0.072% | 0.33% | 0.016% | 0.037% | 0 |
| sketches-ddsketch | stream, merge | 0.90% | 0.23% | 0.10% | 0.83% | 0.050% | 0.51% |
| quantiles CKMS | stream | 0.085% | 5.7% | 14% | 8.2% | 2.0% | 0 |
| quantiles GK | stream | 0.10% | 59% | 385% | 83% | 35% | 0 |
| datasketches KLL | stream | 0.10% | 14% | 27% | 21% | 7.2% | 0 |

Exact p99.9: 0.999 (uniform), 3.09 (normal), 22.0 (lognormal), 6.83
(exponential), 5.87 (bimodal), 1 000 000 (adversarial). The comparison also
prints the errors at p50 and p99.

### Speed on the uniform data

| Sketch | stream (M values/s) | batch (M values/s) | sorted batch (M values/s) | merge of 100 | query | bulk query (per quantile) |
|---|---:|---:|---:|---:|---:|---:|
| exact (sort a `Vec`) | 72.0 | 81.0 | n/a | 11.9 ms | 0.646 ns | n/a |
| **tdigest, unreleased** | 78.6 | 74.9 | 562 | 207 µs | 37.0 ns | 14.1 ns |
| tdigest 1.0.1 | 74.5 | 69.9 | 543 | 215 µs | 17.7 ns | 10.8 ns |
| tdigest 0.2.3 | 4.22 | 68.8 | 997 | 215 µs | 13.6 ns | n/a |
| tdigests 1.0.1 | n/a | 36.4 | 121 | 2.00 ms | 76.6 ns | n/a |
| pdatastructs 0.7.0 | 36.6 | n/a | n/a | n/a | 30.3 ns | n/a |
| datasketches t-digest | 39.3 | n/a | n/a | 276 µs | 46.4 ns | 2.58 ns |
| sketches-ddsketch | 173 | n/a | n/a | 28.7 µs | 169 ns | n/a |
| quantiles CKMS | 1.09 | n/a | n/a | 768 ms | 2.00 ms | n/a |
| quantiles GK | 3.79 | n/a | n/a | n/a | 112 ns | n/a |
| datasketches KLL | 36.4 | n/a | n/a | 313 µs | 2.83 µs | 12.6 ns |

Queries are the mean over the 1000 quantiles `(i + 0.5) / 1000`.

### Retained size after one million values

| Sketch | Entries (largest over the six inputs) | Bytes |
|---|---:|---:|
| exact | 1 000 000 | 8.00 MB |
| **tdigest**, unreleased and 1.0.1 | 100 centroids | 1.60 kB |
| tdigests 1.0.1 | 100 centroids | 1.60 kB |
| pdatastructs 0.7.0 | 73 centroids | 1.17 kB |
| datasketches t-digest | 159 centroids | 2.54 kB |
| sketches-ddsketch | 1 664 bins | 13.3 kB |
| quantiles CKMS | 423 716 samples | 6.78 MB |
| quantiles GK | 804 tuples | 19.3 kB |
| datasketches KLL | 614 items | 4.91 kB |

Struct headers, spare capacity and ingestion buffers are not counted; this
crate's push buffer adds `5 × max_size` values (4 kB) once `push` is used.
`tdigest` 0.2.3 has no centroid accessor.

## 4. What the numbers say

**Speed and size.** `push` ingests about 79 million values per second, the
fastest single-value insertion among the t-digests here and 19 times faster
than 0.2's one-value merges. Only DDSketch, which updates a bin and never
compresses, is faster. Merging 100 digests takes 0.2 ms, and the state is
1.6 kB for any input size.

**Accuracy in the body of the distribution.** After one batch, this crate's
largest rank error is below 10⁻⁴ on every input (1.0.1: 2 × 10⁻⁴), on par with
the other t-digests and better than the rank-error sketches at their settings.
DDSketch is the only sketch with a relative-value-error guarantee; it pays for
it on the uniform data and on the adversarial input, whose plateau it cannot
place (rank error 0.4).

**Tail accuracy.** 1.0 interpolated linearly between the means of
neighbouring centroids. That is monotone, but biased wherever the quantile
function is curved: in a convex tail a centroid's mean lies above the value at
the centre of its rank interval, and the straight line between two means lies
above the curve. On the lognormal batch, p99.9 was off by 5.4%. 0.2.3's local
slope across both neighbours, which can step backwards at bucket boundaries,
reached 0.79% on the same centroids. The unreleased interpolation reproduces
every centroid's mean as the average of a monotone curve over its rank
interval ([architecture.md](architecture.md#estimate_quantile----querying));
on the same centroids p99.9 is off by 0.77%, and by 0.35% after a merge of
100 digests and 4.9% (against 9.6%) when streamed. The exponential, normal and
bimodal tails improve by 2.6 to 27 times at p99.9. It remains monotone, as proved
in [verification.md](verification.md#queries), and now also in floating point.
The DataSketches t-digest is still more accurate in the far tail of the
lognormal data (0.13%), with 1.6 times as many centroids and a scale function
that makes the tail centroids smaller.

**Where the new interpolation is worse.**

* *Rank error with one value at a time, and after merging.* The largest rank
  error grows for three of the six inputs when streamed (uniform 1.0e-3 →
  2.9e-3, exponential 2.3e-3 → 2.6e-3, bimodal 1.5e-3 → 2.0e-3) and for three
  after a merge of 100 (uniform 3.1e-4 → 3.3e-4, normal 2.1e-4 → 2.8e-4,
  bimodal 1.7e-4 → 2.5e-4); the streamed uniform median is off by 0.58%
  instead of 0.20%. The centroids of these digests overlap: a recompression
  can leave a small centroid between two large ones whose samples come from a
  wider range than its rank interval. Its mean is then not the average over
  its interval, and treating it as one passes its error on to the
  neighbouring centroids. Linear interpolation between means is less
  sensitive to this. After one batch, where the centroids partition the
  sorted data, the rank error shrinks on every input.
* *p99.95.* With compression 100 it lies at the centre of the second-to-last
  centroid. There the new interpolation is about as accurate as 1.0.1 in the
  accuracy example (lognormal batch 2.5% → 2.6%), and worse on heavier tails:
  on one million Pareto values with tail index 3, in one sorted batch, it went
  from 2.8% to 7.2% in our checks, while p99.9 improved from 6.1% to 0.68%. The
  boundary value between the last two centroids, estimated from their means
  by the monotone cubic, is too high where the tail is strongly convex, and
  reproducing the mean then puts the centre of the centroid too low.
* *Query speed.* A single `estimate_quantile` takes 14.1 instead of 4.3 ns at
  p99 and 25.0 instead of 20.8 ns at p50; over the whole range of quantiles
  37.0 instead of 17.7 ns, and 14.1 instead of 10.8 ns per quantile in bulk.
  The single scan direction makes low quantiles walk all centroids, and every
  query computes the two boundary values of its centroid.

**Streaming costs accuracy.** One value at a time through `push` is 5 to 110
times less accurate (maximum rank error) than one batch; with 1.0.1 it was 4
to 15 times. Most likely this is because the buffer is compressed in batches
of `5 × max_size` values, each time together with centroids that already
summarize everything before, so the same centroids are recompressed over and
over and end up overlapping. Merging 100 independently built digests lies in
between. Larger batches give better digests.

**Regressions against 0.2.3.** `merge_sorted` ingests 562 against 997 million
values per second, and a single `estimate_quantile` takes 37.0 against
13.6 ns. For queries the main cause is the interpolation above; for
`merge_sorted` the likely causes, not profiled, are the separate pass over the
input for its sum and the division in every centroid update of 1.0's
overflow-safe `Centroid::merge`.

**Elsewhere.** Merging CKMS sketches from the `quantiles` crate with `+=`
yields a rank error of 0.16 on every input; merging the chunks of
`0..100 000` gives a median of 39 029. This looks like a bug in that crate.
