# Comparison with other Rust quantile sketches

A small standalone benchmark that runs `tdigest` and other quantile sketches
from crates.io on the same data, and prints Markdown tables of their accuracy,
speed and size.

It is a separate Cargo package (not a workspace member) so that the library
itself stays free of dependencies.

| Crate | Data structure | Error guarantee | One value at a time | Whole vector | Merge |
|---|---|---|:---:|:---:|:---:|
| `tdigest` 1.0.1 (this repository) | t-digest after folly | none, empirical | yes | yes | yes |
| [`tdigest`](https://crates.io/crates/tdigest/0.2.3) 0.2.3 | the same, previous release line | none, empirical | one `merge_unsorted` per value | yes | yes |
| [`tdigests`](https://crates.io/crates/tdigests) 1.0.1 | t-digest | none, empirical | no | yes | yes |
| [`pdatastructs`](https://crates.io/crates/pdatastructs) 0.7.0 | merging t-digest, scale function k1 | none, empirical | yes | no | no |
| [`datasketches`](https://crates.io/crates/datasketches) 0.7.0, `tdigest` | t-digest, MergingDigest of Dunning and Ertl | none, empirical | yes | no | yes |
| [`sketches-ddsketch`](https://crates.io/crates/sketches-ddsketch) 0.4.2 | DDSketch | relative value error α | yes | no | yes |
| [`quantiles`](https://crates.io/crates/quantiles) 0.7.1, `ckms` | CKMS biased quantiles | rank error ε q n | yes | no | yes, but see below |
| [`quantiles`](https://crates.io/crates/quantiles) 0.7.1, `greenwald_khanna` | Greenwald-Khanna | rank error ε n | yes | no | no |
| [`datasketches`](https://crates.io/crates/datasketches) 0.7.0, `kll` | KLL | rank error, with high probability | yes | no | yes |

An exact reference (all values in a sorted `Vec<f64>`) runs alongside.

## Running it

```bash
cargo run --release
```

runs with one million values per distribution. Value counts can be given
explicitly, and each gets its own set of tables:

```bash
cargo run --release -- 100000 10000000
```

The output starts with the configuration, which does not depend on the
machine: the crate versions (read from `Cargo.lock`), the parameters, and the
calls used for every operation. On an Apple M4 Pro the default run takes about
half a minute and 110 MB of memory. Both grow at least linearly with the value
count, and most of the time goes into the CKMS rows.

## What is measured

Six distributions of `n` values each, from the generators of
[`examples/accuracy.rs`](../examples/accuracy.rs): uniform(0, 1), standard
normal, lognormal(0, 1), exponential(1), a bimodal mix that alternates draws
from normal(-3, 1) and normal(3, 1), and an adversarial input, the ascending
ramp `1, 2, ..., 0.6 n` followed by `0.4 n` copies of `n` (for one million
values: 1..=600 000, then 400 000 copies of 1e6).

For every sketch, every distribution and every way of feeding it:

* **maximum rank error** over q = 0.001, 0.01, 0.1, 0.5, 0.9, 0.99 and 0.999.
  The rank error of an estimate x is the distance from q to the interval
  `[F(x-), F(x)]` of empirical CDF values that x occupies, both ends found by
  binary search in the sorted data. For an x that is not one of the values it
  is `|F(x) - q|`; for a value repeated many times, as in the adversarial
  input, any correct q-quantile scores zero, where `|F(x) - q|` would not;
* **relative value error** `|x - x_q| / |x_q|` at p50, p99 and p99.9, against
  the exact nearest-rank quantile `x_q = sorted[ceil(q n) - 1]`. The values of
  `x_q` are printed under each table;
* **retained size**: entries (centroids, bins, samples, tuples or items) as
  the crate reports them, after feeding it through its primary path, and the
  bytes they take.

And on the uniform data, with one thread:

* **stream**: million values per second inserted one at a time, including
  creating the sketch and preparing it for queries (`flush`, `freeze`);
* **batch** and **sorted batch**: million values per second handed over as one
  vector, in random or ascending order;
* **merge of 100**: the time to merge 100 partial sketches of `n / 100`
  values each;
* **query**: the mean time per quantile over the 1000 quantiles
  `(i + 0.5) / 1000`, one call each, and **bulk query**, the same quantiles
  through the crate's several-quantiles call.

## Rules of the comparison

* **Same data, generated up front.** Generating and sorting the data is never
  timed.
* **Ordinary public API.** Each crate is used through the calls its
  documentation shows; the output lists them. `stream` uses the single-value
  insertion API; `batch` the whole-vector API; `merge of 100` builds 100
  partial sketches from consecutive slices through the crate's primary path
  (`stream`, else `batch`) and merges them with the crate's merge call.
* **No emulation.** A crate without an operation gets `n/a` rather than an
  emulation: `tdigests` cannot add values to an existing digest, and
  `pdatastructs` and Greenwald-Khanna cannot merge. The one exception is
  `tdigest` 0.2.3, whose streaming row is one `merge_unsorted(vec![v])` per
  value, the way 0.2 users had to stream and the baseline that 1.0's `push`
  replaced. It is more than ten times slower than `push` but still linear in
  `n`, so it is measured on the full input rather than extrapolated.
* **Comparable parameters.** Each crate gets its default or the value of its
  own examples, picked so that one family shares one setting: compression 100
  for every t-digest (`new_with_size(100)`, `compress(100)`, `K1::new(100.0)`,
  `TDigestMut::new(100)`), DDSketch's defaults (α = 1%, at most 2048 bins),
  ε = 0.001 for CKMS (the value of its examples) and for Greenwald-Khanna
  (whose example uses 0.01), and KLL's default k = 200.
  `pdatastructs` gets a backlog of 500 values, which is this crate's buffer
  (5 × compression); its documentation example uses 10, which makes ingestion
  several times slower.
* **Best of several runs.** Ingestion is the best of three passes. Merging is
  the best of up to five merges of the same partial sketches, which are built
  untimed and copied before the clock starts. Queries are the best of five
  passes, each repeated until it lasts 2 ms. The CPU is kept busy for half a
  second before the first measurement.
* **Size as the crates report it.** Entry counts come from each crate
  (`centroids().len()`, `num_retained()`, `length()`, `s()`, or the length of
  CKMS's `into_vec()`), times the size of one entry. Struct headers, spare
  capacity and ingestion buffers are not counted; for this crate the push
  buffer adds `5 × compression` values (4 kB) once `push` has been used.
  `tdigest` 0.2.3 has no accessor for its centroids, so its size is `n/a`.

The full description is in the header comment of [`src/main.rs`](src/main.rs).

## Reading the table

* Rank error is the metric to compare across sketches. Relative value errors
  depend on where the quantile lies: the medians of the normal and bimodal
  inputs are close to zero (see the exact values under the p50 table), so
  every sketch whose error is bounded in rank shows huge relative errors
  there.
* "Compression 100" does not mean the same size everywhere: at one million
  values this crate and `tdigests` keep 100 centroids, `pdatastructs` about
  60 and `datasketches` about 155. Read the accuracy tables together with the
  size table.
* `tdigest` 1.0.1 and 0.2.3 build the same centroids from one batch (up to
  rounding) on every input except the adversarial one. On those five, the
  differences between their `batch` rows come from how quantiles are
  interpolated between centroids, which 1.0 changed to make estimates
  monotonic (see the [changelog](../CHANGELOG.md)). Fed one value at a time,
  both versions are mostly less accurate than when built from one batch.
* DDSketch bounds the error of the value, not of the rank. Near 1 on the
  uniform input a 1% value error is about 1% of rank. On the adversarial
  input with one million values its answer for p99 lies 0.5% below the
  repeated value 1e6, which in rank terms is the 60th percentile, hence a
  rank error of 0.4. Its merge is exact, so its two rows agree.
* The CKMS `+=` of `quantiles` re-inserts each retained sample of the
  right-hand sketch as a single value (see its `AddAssign` implementation),
  so the merged sketch loses the weights of the samples and its `merge of
  100` row is far off. CKMS with ε = 0.001 also retains a sizeable fraction of
  its input, and its queries scan the retained samples through an index that
  walks its block list from the start, which is why they are slow (from
  reading its source, not profiled).
* Greenwald-Khanna keeps its promise of a rank error of at most ε = 0.001,
  but at p99.9 that allows any answer between p99.8 and the maximum, which
  on heavy tails is a large value error.
* KLL is randomized, and `datasketches` seeds its generator anew in every
  process, so its rows change from run to run. Its single-quantile call
  builds a sorted view of the sketch each time; the bulk call builds it once.
* Speed depends on the machine; run the benchmark on the machine you care
  about. Accuracy and size do not, apart from KLL.

Further crates found on crates.io and not included: other DDSketch
implementations (`libdd-ddsketch`, `ddsketchy`, `sketches-rust`,
`quantile-sketch`) and the UDDSketch variant `uddsketch-rs`, because one
DDSketch row represents the algorithm; the REQ sketches (`datasketches`
`req`, `reqsketch`), which are accurate at one end of the rank domain chosen
at construction and so do not fit tables that score both tails; `hdrhistogram`,
which records values of a configured range at a fixed precision rather than
sketching arbitrary `f64`; and `tdigest-rs`, `kll-rs` and `quantogram`, which
have few users (under 25 000 downloads each in November 2026). All crates
in the table above build with Rust 1.97; none had to be left out for failing
to build.
