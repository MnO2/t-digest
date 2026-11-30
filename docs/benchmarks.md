# Benchmarks

All numbers on this page were measured on one machine and are meant to be
reproduced on yours; the commands are given with each table.

* **Machine:** Apple M4 Pro (12 cores), 24 GB RAM, macOS 27.0.1, with an
  ordinary desktop background load (load average about 3.5 to 4.5 during the
  measurements of sections 1 and 3, and 3 to 9 for section 5).
* **Toolchain:** rustc 1.97.0, `--release`.
* **Everything is single-threaded.**
* **Versions.** "Unreleased" is this repository: the faster ingestion and the
  new quantile interpolation of the [changelog](../CHANGELOG.md)'s Unreleased
  section. "1.0.1" is the release before both. Sections 1 and 3 measure the two
  one after the other in one session; section 5 is the earlier analysis of the
  ingestion change.

Contents:

1. [Throughput of this crate](#1-throughput-of-this-crate)
2. [Accuracy of this crate](#2-accuracy-of-this-crate)
3. [Comparison with other Rust quantile sketches](#3-comparison-with-other-rust-quantile-sketches)
4. [What the numbers say](#4-what-the-numbers-say)
5. [Where 1.0.1 lost time against 0.2.3](#5-where-101-lost-time-against-023)

## 1. Throughput of this crate

```bash
cargo bench
```

[`benches/tdigest.rs`](../benches/tdigest.rs) uses Criterion with fixed seeds.
Values are uniform in `[-1e6, 1e6)`, and the compression size is 100 unless
stated otherwise. The table gives Criterion's median time for 1.0.1 and for
this repository, measured one after the other in the same session; throughput
is derived from the unreleased time.

| Benchmark | Input | 1.0.1 | Unreleased | Throughput |
| --- | --- | ---: | ---: | ---: |
| `merge_sorted` into an empty digest | 10 000 sorted values | 20.8 µs | 11.5 µs | 871 M values/s |
| | 100 000 | 191 µs | 108 µs | 929 M values/s |
| | 1 000 000 | 1.83 ms | 1.08 ms | 927 M values/s |
| `merge_unsorted` into an empty digest | 10 000 values | 93.2 µs | 83.3 µs | 120 M values/s |
| | 100 000 | 1.10 ms | 982 µs | 102 M values/s |
| | 1 000 000 | 14.0 ms | 12.8 ms | 78 M values/s |
| one value at a time, `push` + `flush` | 10 000 values | 109 µs | 100 µs | 100 M values/s |
| one value at a time, `merge_unsorted(vec![v])` | 10 000 values | 2.70 ms | 2.08 ms | 4.8 M values/s |
| `merge_sorted` of a small batch | 1 / 10 / 100 values | 34 / 57 / 292 ns | 34 / 54 / 231 ns | |
| `flush` into a digest of 10 000 values | 1 / 100 / 499 pending values | 260 / 831 / 3 680 ns | 208 / 762 / 3 470 ns | |
| `merge_digests` | 10 digests of 1 000 values | 15.1 µs | 14.1 µs | |
| | 100 digests of 1 000 values | 210 µs | 157 µs | |
| `estimate_quantile` on 100 000 values | p50 / p99 | 19.6 / 4.1 ns | 25.6 / 14.3 ns | |
| | 100 quantiles, one call each | 1.29 µs | 4.49 µs | 44.9 ns per quantile |
| `quantiles` | 100 quantiles at once | 762 ns | 1.79 µs | 17.9 ns per quantile |
| | none / p50 / p99 | 3.3 / 35.7 / 18.0 ns | 3.7 / 42.3 / 27.7 ns | |
| `merge_sorted` of 100 000 sorted values | compression 50 / 100 / 500 | 175 / 177 / 185 µs | 108 / 106 / 112 µs | |

The timed closure includes copying the input vector, which is one reason
why `merge_sorted` of one million values takes 1.08 ms here and 0.96 ms
(1045 M values/s) in section 3.

* Ingestion is faster because `compress_sorted` accumulates the sum inside its
  pass and folds long runs of values two buckets at a time
  ([section 5](#5-where-101-lost-time-against-023)); its results are the same
  as 1.0.1's, bit for bit. Queries are slower because of the new
  interpolation ([section 4](#4-what-the-numbers-say)).
* Buffered `push` is 21 times faster than inserting one value at a time
  through the immutable API, which recompresses on every call.
* `estimate_quantile` walks from the largest centroid down: p99 visits a
  handful of centroids, p50 half of them and p1 nearly all. One direction for
  every `q` is what makes the estimate monotone in floating point; 1.0.1
  walked from the nearer end. Every query then computes the two boundary
  values of its centroid from four secants and three slopes of the monotone
  cubic, and its profile. That is why p99 now takes 14 instead of 4 ns, and why
  single queries spread over the whole range cost about 3.5 times as much.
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
| exact (sort a `Vec`) | 76.6 | 85.0 | n/a | 12.1 ms | 0.59 ns | n/a |
| **tdigest, unreleased** | 75.6 | 76.9 | 1045 | 145 µs | 34.0 ns | 13.0 ns |
| tdigest 1.0.1 | 78.0 | 72.0 | 590 | 202 µs | 17.7 ns | 10.2 ns |
| tdigest 0.2.3 | 4.31 | 69.1 | 1035 | 187 µs | 12.9 ns | n/a |
| tdigests 1.0.1 | n/a | 36.3 | 131 | 1.92 ms | 69.8 ns | n/a |
| pdatastructs 0.7.0 | 38.6 | n/a | n/a | n/a | 28.3 ns | n/a |
| datasketches t-digest | 40.0 | n/a | n/a | 305 µs | 46.4 ns | 2.28 ns |
| sketches-ddsketch | 179 | n/a | n/a | 29.2 µs | 162 ns | n/a |
| quantiles CKMS | 1.09 | n/a | n/a | 726 ms | 1.96 ms | n/a |
| quantiles GK | 3.85 | n/a | n/a | n/a | 107 ns | n/a |
| datasketches KLL | 36.8 | n/a | n/a | 300 µs | 2.81 µs | 12.3 ns |

The rows come from one run of the comparison on this repository, which prints
itself as `tdigest 1.0.1`, the version in `Cargo.toml`. The row of the 1.0.1
release comes from the same harness run on the 1.0.1 source right after it;
the 0.2.3 rows of the two runs agree within 6% (sorted batch 1035 and 1097 M
values/s, query 12.9 and 13.2 ns).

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

**Speed and size.** `push` ingests about 76 million values per second, the
fastest single-value insertion among the t-digests here and 18 times faster
than 0.2's one-value merges. Only DDSketch, which updates a bin and never
compresses, is faster. A sorted batch goes in at about one billion values per
second, merging 100 digests takes 0.15 ms, and the state is 1.6 kB for any
input size.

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
* *Query speed.* A single `estimate_quantile` takes 14.3 instead of 4.1 ns at
  p99 and 25.6 instead of 19.6 ns at p50; over the whole range of quantiles
  34.0 instead of 17.7 ns, and 13.0 instead of 10.2 ns per quantile in bulk.
  The single scan direction makes low quantiles walk all centroids, and every
  query computes the two boundary values of its centroid.

**Streaming costs accuracy.** One value at a time through `push` is 5 to 110
times less accurate (maximum rank error) than one batch; with 1.0.1 it was 4
to 15 times. Most likely this is because the buffer is compressed in batches
of `5 × max_size` values, each time together with centroids that already
summarize everything before, so the same centroids are recompressed over and
over and end up overlapping. Merging 100 independently built digests lies in
between. Larger batches give better digests.

**Against 0.2.3.** In 1.0.1, `merge_sorted` ingested 615 against 1126 million
values per second, and a single `estimate_quantile` took 17.8 against 12.4 ns.
Section 5 has the profile of both. `merge_sorted` is as fast as 0.2.3 again
(1045 against 1035 million values per second in the same run), with results
unchanged. Queries are slower than in 0.2.3 (34.0 against 12.9 ns over the
whole range of quantiles), almost entirely because of the new interpolation
above; the ingestion changes touch no query code.

**Elsewhere.** Merging CKMS sketches from the `quantiles` crate with `+=`
yields a rank error of 0.16 on every input; merging the chunks of
`0..100 000` gives a median of 39 029. This looks like a bug in that crate.

## 5. Where 1.0.1 lost time against 0.2.3

This analysis was made before the new interpolation was merged. Its "now"
columns are 1.0.1 with the faster ingestion, and its query paragraph is about
the 1.0.1 interpolation, which the new one replaced; section 1 has the current
query times. The new `interpolate_quantile` is `#[inline]`; marking it
`#[inline(always)]` made no measurable difference.

Measured with a scratch harness that linked 1.0.1, 0.2.3 and this repository
into one binary and ran them alternately on the same data (one million uniform
values, compression 100) and, for queries, on the same centroids. The harness
also timed variants of the hot loops and read their disassembly. On this
machine, a chain of single instructions gives these latencies: `fadd` 2
cycles, `fmul` 3, `fdiv` 10, with about one independent `fdiv` per cycle. All
changes keep every result bit for bit, which the differential test against the
Lean model checks.

**`merge_sorted`.** Of 1.62 ms for one million sorted values:

* 0.47 ms (29%) went to `sorted_values.iter().sum()`, a separate pass and a
  chain of dependent additions.
* The rest was the compression pass. Every value updates the open centroid with
  the overflow-safe mean `m (1 − f) + x f`, a multiplication and an addition
  that depend on the previous mean: five cycles per value, and the loop ran at
  that bound. 0.2.3 only added each value to a running sum, a two-cycle chain.
* The division in every merge, suspected beforehand, is computed from weights
  alone, off that chain, and pipelines: a copy of the loop without it was not
  faster. The extra branches of the merge are predictable.

The sum is now accumulated in the compression pass, in the same order and
from the same `-0.0`. The values before each existing centroid are walked
directly instead of through `Peekable` iterators. Values after the last
existing centroid are folded two buckets at a time: while the running weight
is an exact integer, every value adds exactly one, so bucket boundaries follow
from integer arithmetic. The run is split at a boundary near its middle into
two lanes that are built side by side, and the sum follows the values in
order. Two lanes pay from about 12 values per bucket on; this was measured for
compression sizes 2 to 1000, and below that the plain loop is used.

Criterion (`cargo bench`), median, the lower of two runs of each version,
alternating:

| Benchmark | 1.0.1 | now | Speed-up |
| --- | ---: | ---: | ---: |
| `merge_sorted`, 10 000 / 100 000 / 1 000 000 sorted values | 19.0 µs / 177 µs / 1.77 ms | 11.8 µs / 108 µs / 1.08 ms | 1.61 / 1.64 / 1.63 |
| `merge_sorted` of 100 000 values, compression 50 / 100 / 500 | 179 / 177 / 183 µs | 108 / 108 / 112 µs | 1.65 / 1.64 / 1.63 |
| `merge_sorted` of a small batch, 1 / 10 / 100 values | 33.9 / 55.1 / 297 ns | 33.4 / 50.1 / 231 ns | 1.01 / 1.10 / 1.29 |
| `merge_unsorted`, 10 000 / 100 000 / 1 000 000 values | 92.3 µs / 1.08 ms / 13.9 ms | 83.9 µs / 1.01 ms / 13.0 ms | 1.10 / 1.07 / 1.06 |
| one value at a time, `merge_unsorted(vec![v])`, 10 000 values | 2.64 ms | 2.10 ms | 1.26 |
| one value at a time, `push` + `flush`, 10 000 values | 110 µs | 105 µs | 1.05 |
| `flush`, 1 / 100 / 499 pending values | 250 / 841 / 3 720 ns | 206 / 758 / 3 530 ns | 1.21 / 1.11 / 1.05 |
| `merge_digests`, 10 / 100 digests | 15.3 / 209 µs | 14.1 / 160 µs | 1.08 / 1.31 |
| `estimate_quantile` p50 / p99 | 19.5 / 4.10 ns | 19.4 / 4.14 ns | 1.00 / 0.99 |
| `estimate_quantile`, 100 quantiles, one call each | 1.29 µs | 1.31 µs | 0.98 |
| `quantiles`, 100 quantiles / p50 / p99 | 766 / 35.9 / 18.1 ns | 770 / 39.4 / 19.8 ns | 0.99 / 0.91 / 0.91 |

The comparison (`cd comparison && cargo run --release`), two alternating runs
of each version under a load average of 5 to 9; 0.2.3 is measured in the same
runs:

| | 1.0.1 | now | 0.2.3 |
| --- | ---: | ---: | ---: |
| sorted batch | 545–619 M values/s | 974–1008 M values/s | 980–1076 M values/s |
| merge of 100 | 200–229 µs | 154–156 µs | 185–229 µs |
| query | 17.2–18.6 ns | 16.1–16.9 ns | 12.8–13.7 ns |

In the first pair of runs, 0.2.3 ingested sorted values at 1076 and 1019
million per second, and this repository at 1008. In the second pair, 0.2.3 ran
at 980 and 998, and this repository at 974. The plain loop, which runs below
12 values per bucket, is itself faster than 1.0.1's (the small batches
above).

**`estimate_quantile`.** Both versions visit 33.8 of the 100 centroids per
query on average, and the scan alone takes about 13 ns. After the scan,
0.2.3's interpolation adds almost nothing. 1.0's monotone interpolation adds a
second weight fraction, two clamps and an overflow-safe interpolation, about
15 more cycles of dependent work, and it was a call that the compiler did not
inline. It is now always inlined, which gains 1.1 to 1.7 ns per query in the
comparison above. In the scratch harness, which runs all three versions in one
binary on the same centroids, over the comparison's 1000 quantiles:

| Mean time per quantile | 1.0.1 | now | 0.2.3 |
| --- | ---: | ---: | ---: |
| sorted quantiles, as in the comparison | 15.8–16.4 ns | 14.4–15.0 ns | 12.4 ns |
| shuffled quantiles | 18.6–19.1 ns | 15.5–16.4 ns | 17.3–17.6 ns |

Criterion's query benchmarks repeat one quantile, or walk 100 quantiles that
include 0 and 1, and show no difference. A `quantiles` call with a single
quantile became 1.7 to 3.5 ns slower, through code layout rather than work;
for one quantile, `estimate_quantile` is the cheaper call anyway.

The rest of the gap on sorted quantiles is the longer interpolation that the
model specifies. These variants were measured and not kept:

* choosing the neighbour without a branch: slower on shuffled quantiles;
* a clamp built from independent comparisons: no difference;
* a scan that adds four integer weights per dependent addition: 2–3 ns less
  latency, but no gain on sorted quantiles.
