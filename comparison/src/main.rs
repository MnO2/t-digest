//! Side-by-side comparison of `tdigest` and other Rust quantile sketches.
//!
//! ```text
//! cargo run --release                     # 1 000 000 values per distribution
//! cargo run --release -- 100000 10000000  # explicit value counts
//! ```
//!
//! The configuration (crate versions, parameters and the API used for each
//! operation) is printed once. Then, for every value count `n`, Markdown
//! tables give the accuracy of every sketch on six distributions (one row
//! per ingestion path), its speed, and its retained size.
//!
//! # Methodology
//!
//! * **Data.** Six distributions of `n` values each, made by the generators
//!   of `examples/accuracy.rs` (`rand` 0.8.5 `StdRng`, seed `0x5eed + i` for
//!   the `i`th distribution): uniform(0, 1), standard normal, lognormal(0, 1),
//!   exponential(1), a bimodal mix that alternates draws from normal(-3, 1)
//!   and normal(3, 1), and an adversarial input that is the ascending ramp
//!   `1, 2, ..., 0.6 n` followed by `0.4 n` copies of `n` (for one million
//!   values exactly the example's 1..=600 000 and 400 000 copies of 1e6).
//!   Values are generated, and sorted for the reference, before anything is
//!   timed.
//! * **Parameters.** Every crate gets its documented default or the value
//!   its own examples use, chosen so that sketches of one family are
//!   comparable: compression 100 for every t-digest, a relative accuracy of
//!   1% for DDSketch (its defaults), ε = 0.001 for CKMS (as in its examples)
//!   and for Greenwald-Khanna (whose example uses 0.01), and the default
//!   k = 200 for KLL. `pdatastructs` is given a backlog of 500 values, the
//!   size of this crate's ingestion buffer (its example uses 10).
//! * **Ingestion paths.** `stream` inserts one value at a time through the
//!   crate's single-value API, then does what the crate needs before a query
//!   (`flush`, `freeze`, a backlog merge). `batch` hands over the whole
//!   vector, where the crate has such an API. `merge of 100` builds 100
//!   partial sketches from consecutive slices of `n / 100` values through the
//!   crate's primary path (`stream`, else `batch`) and combines them with the
//!   crate's merge API.
//! * **Accuracy.** At q = 0.001, 0.01, 0.1, 0.5, 0.9, 0.99 and 0.999 each
//!   estimate x is scored by its *rank error*: the distance from q to the
//!   interval `[F(x-), F(x)]` of empirical CDF values that x occupies, both
//!   ends found by binary search in the sorted data. When x is not one of
//!   the values this is `|F(x) - q|`; when x is a value repeated many times
//!   (the adversarial input), any correct q-quantile scores zero. The tables
//!   give the largest rank error over the seven quantiles, and the
//!   *relative value error* `|x - x_q| / |x_q|` at p50, p99 and p99.9, where
//!   `x_q = sorted[ceil(q n) - 1]` is the exact nearest-rank quantile; the
//!   values `x_q` are printed under each table, because a relative error is
//!   large wherever `x_q` is close to zero. Every sketch except KLL is
//!   deterministic; KLL compacts at random, from a generator that its crate
//!   seeds anew in every process, so its rows change from run to run.
//! * **Speed** is measured on the uniform data with one thread, after the
//!   CPU has been kept busy for half a second. Ingestion through either path
//!   is the best of three passes, in million values per second, and includes
//!   creating and finalizing the sketch; input vectors that the API consumes
//!   are copied before the clock starts. Merging is the best of up to five
//!   merges of the same 100 partial sketches, which are built untimed and
//!   copied before the clock starts; no further merge starts once they took
//!   a second in total. Queries are the mean time per quantile
//!   over the 1000 quantiles `(i + 0.5) / 1000`, asked of a sketch built
//!   through the primary path; the best of five passes counts, each pass
//!   repeated until it lasts 2 ms (a pass that alone lasts half a second is
//!   timed once). `bulk` asks the crate's several-quantiles call for the same
//!   1000 quantiles at once.
//! * **Size** is the number of retained entries (centroids, bins, samples,
//!   tuples or items) after the primary path, as reported by the crate,
//!   times the size of one entry. Struct headers, spare vector capacity and
//!   ingestion buffers are not counted. `tdigest` 0.2.3 has no accessor for
//!   its centroids, so its size is `n/a`.
//!
//! Each crate is driven through its public API only; the configuration
//! tables printed first list the calls used for every operation.
//!
//! What this does not measure: concurrent use, serialization, other
//! compression settings, and the speed of input orders other than random.

use std::cmp::Ordering;
use std::hint::black_box;
use std::time::{Duration, Instant};

use datasketches::common::SearchCriteria;
use datasketches::kll::{KllFloat, KllSketch};
use datasketches::tdigest::{TDigest as DsTDigest, TDigestMut as DsTDigestMut};
use pdatastructs::tdigest::{TDigest as PdTDigest, K1};
use quantiles::ckms::CKMS;
use quantiles::greenwald_khanna::{Stream as GkStream, Tuple as GkTuple};
use rand::rngs::StdRng;
use rand::{Rng, SeedableRng};
use rand_distr::{Distribution, Exp, LogNormal, Normal, StandardNormal};
use sketches_ddsketch::{Config as DdConfig, DDSketch};

/// Compression of every t-digest.
const COMPRESSION: usize = 100;
/// Rank-error parameter of CKMS and Greenwald-Khanna.
const EPSILON: f64 = 0.001;
/// KLL's `k`, the crate's default.
const KLL_K: u16 = 200;
/// `pdatastructs` backlog: the size of this crate's ingestion buffer.
const PDATASTRUCTS_BACKLOG: usize = 5 * COMPRESSION;

/// Quantiles at which accuracy is measured.
const QUANTILES: [f64; 7] = [0.001, 0.01, 0.1, 0.5, 0.9, 0.99, 0.999];
/// Quantiles whose relative value error gets a table of its own.
const VALUE_ERROR_AT: [(f64, &str); 3] = [(0.5, "p50"), (0.99, "p99"), (0.999, "p99.9")];
/// The distributions, in generation order; the index is also the seed offset.
const DISTRIBUTIONS: [&str; 6] = [
    "uniform",
    "normal",
    "lognormal",
    "exponential",
    "bimodal",
    "adversarial",
];
/// Seed of the first distribution, as in `examples/accuracy.rs`.
const SEED: u64 = 0x5eed;

/// Number of partial sketches in the merge path.
const PARTS: usize = 100;
/// Quantiles per query pass.
const QUERIES: usize = 1000;
/// Timed ingestion passes; the best one counts.
const INGEST_PASSES: usize = 3;
/// Timed merge and query passes; the best one counts.
const FAST_PASSES: usize = 5;
/// No further merge pass is started once the timed ones took this long.
const MERGE_BUDGET: Duration = Duration::from_secs(1);
/// A query pass shorter than this is repeated within one timing.
const MIN_PASS: Duration = Duration::from_millis(2);
/// A query pass at least this long is timed only once.
const LONG_PASS: Duration = Duration::from_millis(500);
/// How long to keep the CPU busy before the first measurement.
const WARM_UP: Duration = Duration::from_millis(500);

/// This package's lockfile, from which the compiled versions are printed.
const LOCKFILE: &str = include_str!("../Cargo.lock");

/// Version of the package `name` in the lockfile: the path dependency if
/// `path_dependency`, else the copy from crates.io.
fn locked_version(name: &str, path_dependency: bool) -> &'static str {
    LOCKFILE
        .split("[[package]]")
        .find_map(|package| {
            let field = |key: &str| {
                package
                    .lines()
                    .find_map(|line| line.strip_prefix(key)?.strip_prefix(" = \"")?.strip_suffix('"'))
            };
            if field("name") == Some(name) && field("source").is_none() == path_dependency {
                field("version")
            } else {
                None
            }
        })
        .unwrap_or_else(|| panic!("{name} is not in Cargo.lock"))
}

/// One input distribution, in insertion order and sorted.
struct Dataset {
    values: Vec<f64>,
    sorted: Vec<f64>,
}

impl Dataset {
    /// The `index`th distribution with `n` values, made by the generators of
    /// `examples/accuracy.rs`.
    fn new(index: usize, n: usize) -> Self {
        let mut rng = StdRng::seed_from_u64(SEED + index as u64);
        let values: Vec<f64> = match DISTRIBUTIONS[index] {
            "uniform" => (0..n).map(|_| rng.gen_range(0.0..1.0)).collect(),
            "normal" => (0..n).map(|_| StandardNormal.sample(&mut rng)).collect(),
            "lognormal" => {
                let distribution = LogNormal::new(0.0, 1.0).unwrap();
                (0..n).map(|_| distribution.sample(&mut rng)).collect()
            }
            "exponential" => {
                let distribution = Exp::new(1.0).unwrap();
                (0..n).map(|_| distribution.sample(&mut rng)).collect()
            }
            "bimodal" => {
                let left = Normal::new(-3.0, 1.0).unwrap();
                let right = Normal::new(3.0, 1.0).unwrap();
                (0..n)
                    .map(|index| {
                        if index % 2 == 0 {
                            left.sample(&mut rng)
                        } else {
                            right.sample(&mut rng)
                        }
                    })
                    .collect()
            }
            "adversarial" => {
                let mut values: Vec<f64> = (1..=n * 3 / 5).map(|value| value as f64).collect();
                values.resize(n, n as f64);
                values
            }
            _ => unreachable!(),
        };
        let mut sorted = values.clone();
        sorted.sort_unstable_by(f64::total_cmp);
        Dataset { values, sorted }
    }
}

/// The exact nearest-rank q-quantile: the smallest value whose empirical
/// CDF is at least `q`.
fn exact_quantile(sorted: &[f64], q: f64) -> f64 {
    let n = sorted.len();
    let rank = (q * n as f64).ceil() as usize;
    sorted[rank.clamp(1, n) - 1]
}

/// Distance from `q` to the interval `[F(x-), F(x)]` of empirical CDF
/// values occupied by `estimate`.
fn rank_error(sorted: &[f64], q: f64, estimate: f64) -> f64 {
    if estimate.is_nan() {
        return f64::NAN;
    }
    let n = sorted.len() as f64;
    let below = sorted.partition_point(|&value| value < estimate) as f64 / n;
    let at_or_below = sorted.partition_point(|&value| value <= estimate) as f64 / n;
    (below - q).max(q - at_or_below).max(0.0)
}

/// Accuracy of one sketch on one distribution.
#[derive(Clone, Copy)]
struct Errors {
    /// Largest rank error over [`QUANTILES`].
    max_rank: f64,
    /// Relative value error at each quantile of [`VALUE_ERROR_AT`].
    value: [f64; 3],
}

fn score<S: Sketch>(sketch: &S, dataset: &Dataset) -> Errors {
    let mut max_rank = 0.0f64;
    for q in QUANTILES {
        let error = rank_error(&dataset.sorted, q, sketch.estimate(q));
        if error.is_nan() || error > max_rank {
            max_rank = error;
        }
    }
    let value = VALUE_ERROR_AT.map(|(q, _)| {
        let exact = exact_quantile(&dataset.sorted, q);
        (sketch.estimate(q) - exact).abs() / exact.abs()
    });
    Errors { max_rank, value }
}

/// A single quantile query, dispatched statically so that the timed query
/// loop is compiled for each sketch type.
trait Sketch {
    fn estimate(&self, q: f64) -> f64;
}

/// The exact reference: every value, sorted.
#[derive(Clone)]
struct Exact(Vec<f64>);

impl Sketch for Exact {
    fn estimate(&self, q: f64) -> f64 {
        exact_quantile(&self.0, q)
    }
}

impl Sketch for tdigest::TDigest {
    fn estimate(&self, q: f64) -> f64 {
        self.estimate_quantile(q).expect("digest is not empty")
    }
}

impl Sketch for tdigest_02::TDigest {
    fn estimate(&self, q: f64) -> f64 {
        self.estimate_quantile(q)
    }
}

impl Sketch for tdigests::TDigest {
    fn estimate(&self, q: f64) -> f64 {
        self.estimate_quantile(q)
    }
}

impl Sketch for PdTDigest<K1> {
    fn estimate(&self, q: f64) -> f64 {
        self.quantile(q)
    }
}

impl Sketch for DsTDigest {
    fn estimate(&self, q: f64) -> f64 {
        self.quantile(q).expect("rank in [0, 1]").expect("digest is not empty")
    }
}

impl Sketch for DDSketch {
    fn estimate(&self, q: f64) -> f64 {
        self.quantile(q).expect("q in [0, 1]").expect("sketch is not empty")
    }
}

impl Sketch for CKMS<f64> {
    fn estimate(&self, q: f64) -> f64 {
        self.query(q).expect("sketch is not empty").1
    }
}

impl Sketch for GkStream<TotalF64> {
    fn estimate(&self, q: f64) -> f64 {
        self.quantile(q).0
    }
}

impl Sketch for KllSketch<KllFloat<f64>> {
    fn estimate(&self, q: f64) -> f64 {
        self.quantile(q, SearchCriteria::Inclusive)
            .expect("rank in [0, 1]")
            .expect("sketch is not empty")
            .into_inner()
    }
}

/// An `f64` ordered by `total_cmp`, because `quantiles::greenwald_khanna`
/// needs items that implement `Ord`.
#[derive(Clone, Copy, Debug)]
struct TotalF64(f64);

impl PartialEq for TotalF64 {
    fn eq(&self, other: &Self) -> bool {
        self.cmp(other) == Ordering::Equal
    }
}

impl Eq for TotalF64 {}

impl PartialOrd for TotalF64 {
    fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
        Some(self.cmp(other))
    }
}

impl Ord for TotalF64 {
    fn cmp(&self, other: &Self) -> Ordering {
        self.0.total_cmp(&other.0)
    }
}

/// The calls used for each operation, for the configuration table.
struct Api {
    stream: &'static str,
    batch: &'static str,
    merge: &'static str,
    query: &'static str,
}

/// Everything about a subject that does not depend on its sketch type.
struct Info {
    /// Row label.
    name: String,
    /// Where it comes from.
    source: &'static str,
    /// The data structure, in a few words.
    algorithm: &'static str,
    /// How it is created.
    parameters: String,
    api: Api,
    /// Bytes per retained entry.
    entry_bytes: usize,
    /// Every path gives the same, exact answers, so one accuracy row suffices.
    exact: bool,
}

/// How to merge sketches of type `S`.
struct Merge<S> {
    /// Copies a partial sketch, because `merge` consumes its inputs.
    copy: fn(&S) -> S,
    /// Combines partial sketches into one.
    merge: fn(Vec<S>) -> S,
}

/// One sketch under test: how to build, merge and query it.
struct Subject<S> {
    info: Info,
    /// Inserts the values one at a time and returns a sketch ready for queries.
    stream: Option<fn(&[f64]) -> S>,
    /// Builds a sketch from a vector in any order.
    batch: Option<fn(Vec<f64>) -> S>,
    /// Builds a sketch from a vector in ascending order.
    batch_sorted: Option<fn(Vec<f64>) -> S>,
    merge: Option<Merge<S>>,
    /// Estimates several quantiles in one call and returns their sum.
    bulk: Option<fn(&S, &[f64]) -> f64>,
    /// Number of retained entries.
    retained: Option<fn(&S) -> usize>,
}

/// How a sketch was fed.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Path {
    Stream,
    Batch,
    Merge,
}

impl Path {
    fn label(self) -> &'static str {
        match self {
            Path::Stream => "stream",
            Path::Batch => "batch",
            Path::Merge => "merge of 100",
        }
    }
}

/// Accuracy of one subject on one distribution.
struct Accuracy {
    /// One entry per ingestion path.
    rows: Vec<(Path, Errors)>,
    /// Retained entries after the primary path.
    retained: Option<usize>,
}

/// Speed of one subject on the uniform data.
struct Speed {
    /// Values per second, one at a time.
    stream: Option<f64>,
    /// Values per second, one unsorted vector.
    batch: Option<f64>,
    /// Values per second, one sorted vector.
    batch_sorted: Option<f64>,
    /// Seconds to merge [`PARTS`] partial sketches.
    merge: Option<f64>,
    /// Seconds per quantile, one call each.
    query: f64,
    /// Seconds per quantile, [`QUERIES`] quantiles in one call.
    bulk: Option<f64>,
}

/// Type-erased access to a [`Subject`], so that subjects with different
/// sketch types fit in one list.
trait Evaluate {
    fn info(&self) -> &Info;
    fn accuracy(&self, dataset: &Dataset) -> Accuracy;
    fn speed(&self, dataset: &Dataset) -> Speed;
}

impl<S: Sketch> Subject<S> {
    /// The path the crate is meant to be fed through: one value at a time,
    /// or one batch if it has no single-value API.
    fn primary(&self) -> Path {
        if self.stream.is_some() {
            Path::Stream
        } else {
            Path::Batch
        }
    }

    /// The ingestion paths this crate supports.
    fn paths(&self) -> Vec<Path> {
        [
            (self.stream.is_some(), Path::Stream),
            (self.batch.is_some(), Path::Batch),
            (self.merge.is_some(), Path::Merge),
        ]
        .into_iter()
        .filter_map(|(supported, path)| supported.then_some(path))
        .collect()
    }

    /// A sketch of `values`, fed through `path`.
    fn build(&self, path: Path, values: &[f64]) -> S {
        match path {
            Path::Stream => (self.stream.expect("single-value API"))(values),
            Path::Batch => (self.batch.expect("batch API"))(values.to_vec()),
            Path::Merge => (self.merge.as_ref().expect("merge API").merge)(self.partials(values)),
        }
    }

    /// [`PARTS`] partial sketches of consecutive slices of `values`, fed
    /// through the primary path.
    fn partials(&self, values: &[f64]) -> Vec<S> {
        values
            .chunks(values.len().div_ceil(PARTS))
            .map(|chunk| self.build(self.primary(), chunk))
            .collect()
    }
}

impl<S: Sketch> Evaluate for Subject<S> {
    fn info(&self) -> &Info {
        &self.info
    }

    fn accuracy(&self, dataset: &Dataset) -> Accuracy {
        let paths = if self.info.exact {
            vec![self.primary()]
        } else {
            self.paths()
        };
        let mut rows = Vec::new();
        let mut retained = None;
        for path in paths {
            let sketch = self.build(path, &dataset.values);
            if path == self.primary() {
                retained = self.retained.map(|count| count(&sketch));
            }
            rows.push((path, score(&sketch, dataset)));
        }
        Accuracy { rows, retained }
    }

    fn speed(&self, dataset: &Dataset) -> Speed {
        let values = &dataset.values[..];
        let n = values.len() as f64;
        let ingest = |setup: &dyn Fn() -> Vec<f64>, batch: fn(Vec<f64>) -> S| {
            n / best_of(INGEST_PASSES, Duration::MAX, setup, batch)
        };
        let stream = self
            .stream
            .map(|stream| n / best_of(INGEST_PASSES, Duration::MAX, || (), |()| stream(values)));
        let batch = self.batch.map(|batch| ingest(&|| values.to_vec(), batch));
        let batch_sorted = self.batch_sorted.map(|batch| ingest(&|| dataset.sorted.clone(), batch));
        let merge = self.merge.as_ref().map(|merge| {
            let parts = self.partials(values);
            best_of(
                FAST_PASSES,
                MERGE_BUDGET,
                || parts.iter().map(merge.copy).collect(),
                merge.merge,
            )
        });

        let sketch = self.build(self.primary(), values);
        let quantiles: Vec<f64> = (0..QUERIES).map(|i| (i as f64 + 0.5) / QUERIES as f64).collect();
        let query = per_operation(QUERIES, || {
            quantiles.iter().map(|&q| sketch.estimate(black_box(q))).sum::<f64>()
        });
        let bulk = self
            .bulk
            .map(|bulk| per_operation(QUERIES, || bulk(&sketch, black_box(&quantiles))));
        Speed {
            stream,
            batch,
            batch_sorted,
            merge,
            query,
            bulk,
        }
    }
}

/// Keeps the core busy for [`WARM_UP`], so that frequency scaling has
/// settled before anything is timed.
fn warm_up() {
    let start = Instant::now();
    let mut x = 0u64;
    while start.elapsed() < WARM_UP {
        for _ in 0..10_000 {
            x = black_box(x.wrapping_mul(0x5851_F42D_4C95_7F2D).wrapping_add(1));
        }
    }
    black_box(x);
}

/// The shortest of up to `passes` timed runs of `run`, in seconds, each on a
/// fresh input from `setup`. Neither `setup` nor dropping the result is
/// timed. No further run starts once the timed runs took `budget` in total.
fn best_of<I, R>(passes: usize, budget: Duration, mut setup: impl FnMut() -> I, mut run: impl FnMut(I) -> R) -> f64 {
    let mut best = f64::INFINITY;
    let mut total = Duration::ZERO;
    for _ in 0..passes {
        let input = setup();
        let start = Instant::now();
        let result = run(black_box(input));
        let elapsed = start.elapsed();
        black_box(result);
        best = best.min(elapsed.as_secs_f64());
        total += elapsed;
        if total >= budget {
            break;
        }
    }
    best
}

/// Seconds per operation of `pass`, which performs `operations` of them:
/// the best of [`FAST_PASSES`] timings, each repeating `pass` until it lasts
/// [`MIN_PASS`]. A pass that alone lasts [`LONG_PASS`] is timed once.
fn per_operation(operations: usize, mut pass: impl FnMut() -> f64) -> f64 {
    let start = Instant::now();
    black_box(pass());
    let once = start.elapsed();
    if once >= LONG_PASS {
        return once.as_secs_f64() / operations as f64;
    }
    let repeats = ((MIN_PASS.as_secs_f64() / once.as_secs_f64().max(1e-9)).ceil() as usize).max(1);
    let mut best = f64::INFINITY;
    for _ in 0..FAST_PASSES {
        let start = Instant::now();
        for _ in 0..repeats {
            black_box(pass());
        }
        best = best.min(start.elapsed().as_secs_f64() / repeats as f64);
    }
    best / operations as f64
}

/// The reference: collect every value and sort.
fn exact() -> Subject<Exact> {
    Subject {
        info: Info {
            name: "exact".to_string(),
            source: "standard library",
            algorithm: "every value in a sorted `Vec<f64>`",
            parameters: "none".to_string(),
            api: Api {
                stream: "`Vec::push`, then `sort_unstable_by(f64::total_cmp)`",
                batch: "sort the vector",
                merge: "concatenate, then sort",
                query: "`sorted[ceil(q n) - 1]` / none",
            },
            entry_bytes: size_of::<f64>(),
            exact: true,
        },
        stream: Some(|values| {
            let mut all = Vec::new();
            for &value in values {
                all.push(value);
            }
            all.sort_unstable_by(f64::total_cmp);
            Exact(all)
        }),
        batch: Some(|mut values| {
            values.sort_unstable_by(f64::total_cmp);
            Exact(values)
        }),
        batch_sorted: None,
        merge: Some(Merge {
            copy: Exact::clone,
            merge: |parts| {
                let mut all = Vec::with_capacity(parts.iter().map(|part| part.0.len()).sum());
                for part in parts {
                    all.extend_from_slice(&part.0);
                }
                all.sort_unstable_by(f64::total_cmp);
                Exact(all)
            },
        }),
        bulk: None,
        retained: Some(|exact| exact.0.len()),
    }
}

/// This repository's crate.
fn this_crate() -> Subject<tdigest::TDigest> {
    Subject {
        info: Info {
            name: format!("tdigest {}", locked_version("tdigest", true)),
            source: "`tdigest`, this repository",
            algorithm: "t-digest after folly, buffered pushes",
            parameters: format!("`TDigest::new_with_size({COMPRESSION})`"),
            api: Api {
                stream: "`push`, then `flush`",
                batch: "`merge_unsorted`; `merge_sorted`",
                merge: "`TDigest::merge_digests`",
                query: "`estimate_quantile` / `quantiles`",
            },
            entry_bytes: size_of::<tdigest::Centroid>(),
            exact: false,
        },
        stream: Some(|values| {
            let mut digest = tdigest::TDigest::new_with_size(COMPRESSION);
            for &value in values {
                digest.push(value);
            }
            digest.flush();
            digest
        }),
        batch: Some(|values| tdigest::TDigest::new_with_size(COMPRESSION).merge_unsorted(values)),
        batch_sorted: Some(|values| tdigest::TDigest::new_with_size(COMPRESSION).merge_sorted(values)),
        merge: Some(Merge {
            copy: tdigest::TDigest::clone,
            merge: tdigest::TDigest::merge_digests,
        }),
        bulk: Some(|digest, qs| {
            digest
                .quantiles(qs)
                .into_iter()
                .map(|estimate| estimate.expect("digest is not empty"))
                .sum()
        }),
        retained: Some(|digest| digest.centroids().len()),
    }
}

/// The previous release line of this crate, which has no single-value API:
/// streaming means one `merge_unsorted` per value.
fn previous_release() -> Subject<tdigest_02::TDigest> {
    Subject {
        info: Info {
            name: format!("tdigest {}", locked_version("tdigest", false)),
            source: "`tdigest` from crates.io, previous release line",
            algorithm: "t-digest after folly, immutable API",
            parameters: format!("`TDigest::new_with_size({COMPRESSION})`"),
            api: Api {
                stream: "`digest = digest.merge_unsorted(vec![v])` per value",
                batch: "`merge_unsorted`; `merge_sorted`",
                merge: "`TDigest::merge_digests`",
                query: "`estimate_quantile` / none",
            },
            entry_bytes: size_of::<tdigest_02::Centroid>(),
            exact: false,
        },
        stream: Some(|values| {
            let mut digest = tdigest_02::TDigest::new_with_size(COMPRESSION);
            for &value in values {
                digest = digest.merge_unsorted(vec![value]);
            }
            digest
        }),
        batch: Some(|values| tdigest_02::TDigest::new_with_size(COMPRESSION).merge_unsorted(values)),
        batch_sorted: Some(|values| tdigest_02::TDigest::new_with_size(COMPRESSION).merge_sorted(values)),
        merge: Some(Merge {
            copy: tdigest_02::TDigest::clone,
            merge: tdigest_02::TDigest::merge_digests,
        }),
        bulk: None,
        // 0.2 has no accessor for its centroids.
        retained: None,
    }
}

/// `tdigests`: digests are built from whole vectors and merged; it has no
/// way to add values to an existing digest.
fn tdigests_subject() -> Subject<tdigests::TDigest> {
    fn from_values(values: Vec<f64>) -> tdigests::TDigest {
        let mut digest = tdigests::TDigest::from_values(values);
        digest.compress(COMPRESSION);
        digest
    }
    Subject {
        info: Info {
            name: format!("tdigests {}", locked_version("tdigests", false)),
            source: "`tdigests`",
            algorithm: "t-digest, built from batches",
            parameters: format!("`compress({COMPRESSION})` after building or merging"),
            api: Api {
                stream: "none (no single-value API)",
                batch: "`TDigest::from_values`, then `compress`",
                merge: "`merge` pairwise, then `compress`",
                query: "`estimate_quantile` / none",
            },
            entry_bytes: size_of::<tdigests::Centroid>(),
            exact: false,
        },
        stream: None,
        batch: Some(from_values),
        batch_sorted: Some(from_values),
        merge: Some(Merge {
            copy: tdigests::TDigest::clone,
            merge: |parts| {
                let mut parts = parts.into_iter();
                let first = parts.next().expect("at least one part");
                let mut merged = parts.fold(first, |merged, part| merged.merge(&part));
                merged.compress(COMPRESSION);
                merged
            },
        }),
        bulk: None,
        retained: Some(|digest| digest.centroids().len()),
    }
}

/// `pdatastructs`' t-digest, which can neither merge nor take batches.
fn pdatastructs_subject() -> Subject<PdTDigest<K1>> {
    Subject {
        info: Info {
            name: format!("pdatastructs {}", locked_version("pdatastructs", false)),
            source: "`pdatastructs`, module `tdigest`",
            algorithm: "merging t-digest, scale function k1",
            parameters: format!("`TDigest::new(K1::new({COMPRESSION}.0), {PDATASTRUCTS_BACKLOG})`"),
            api: Api {
                stream: "`insert`, then `n_centroids` (merges the backlog)",
                batch: "none",
                merge: "none",
                query: "`quantile` / none",
            },
            // Its private `Centroid` holds a sum and a count, two `f64`.
            entry_bytes: 16,
            exact: false,
        },
        stream: Some(|values| {
            let mut digest = PdTDigest::new(K1::new(COMPRESSION as f64), PDATASTRUCTS_BACKLOG);
            for &value in values {
                digest.insert(value);
            }
            // Queries would merge the backlog lazily; do it now, as a flush.
            black_box(digest.n_centroids());
            digest
        }),
        batch: None,
        batch_sorted: None,
        merge: None,
        bulk: None,
        retained: Some(|digest| digest.n_centroids()),
    }
}

/// Apache DataSketches' t-digest.
fn datasketches_tdigest() -> Subject<DsTDigest> {
    Subject {
        info: Info {
            name: format!("datasketches {} t-digest", locked_version("datasketches", false)),
            source: "`datasketches` (Apache DataSketches), feature `tdigest`",
            algorithm: "t-digest, MergingDigest of Dunning and Ertl",
            parameters: format!("`TDigestMut::new({COMPRESSION})`"),
            api: Api {
                stream: "`update`, then `freeze`",
                batch: "none",
                merge: "`unfreeze`, `collect::<TDigestMut>()`, `freeze`",
                query: "`quantile` / `quantiles` on the frozen digest",
            },
            // Its private `Centroid` holds an `f64` mean and a `NonZeroU64` weight.
            entry_bytes: 16,
            exact: false,
        },
        stream: Some(|values| {
            let mut digest = DsTDigestMut::new(COMPRESSION as u16).expect("valid k");
            for &value in values {
                digest.update(value);
            }
            digest.freeze()
        }),
        batch: None,
        batch_sorted: None,
        merge: Some(Merge {
            copy: DsTDigest::clone,
            merge: |parts| {
                parts
                    .into_iter()
                    .map(DsTDigest::unfreeze)
                    .collect::<DsTDigestMut>()
                    .freeze()
            },
        }),
        bulk: Some(|digest, qs| {
            digest
                .quantiles(qs)
                .expect("ranks in [0, 1]")
                .expect("digest is not empty")
                .into_iter()
                .sum()
        }),
        retained: Some(|digest| digest.num_retained()),
    }
}

/// DDSketch with its default configuration: 1% relative accuracy.
fn ddsketch() -> Subject<DDSketch> {
    Subject {
        info: Info {
            name: format!("sketches-ddsketch {}", locked_version("sketches-ddsketch", false)),
            source: "`sketches-ddsketch`",
            algorithm: "DDSketch, collapsing dense store",
            parameters: "`Config::defaults()`: α = 1%, at most 2048 bins, values within 1e-9 of 0 count as 0"
                .to_string(),
            api: Api {
                stream: "`add`",
                batch: "none",
                merge: "`merge`",
                query: "`quantile` / none",
            },
            entry_bytes: size_of::<u64>(),
            exact: false,
        },
        stream: Some(|values| {
            let mut sketch = DDSketch::new(DdConfig::defaults());
            for &value in values {
                sketch.add(value);
            }
            sketch
        }),
        batch: None,
        batch_sorted: None,
        merge: Some(Merge {
            copy: DDSketch::clone,
            merge: |parts| {
                let mut parts = parts.into_iter();
                let mut merged = parts.next().expect("at least one part");
                for part in parts {
                    merged.merge(&part).expect("same configuration");
                }
                merged
            },
        }),
        bulk: None,
        retained: Some(|sketch| sketch.length()),
    }
}

/// CKMS from `quantiles`: biased quantiles, rank error at most ε q n.
fn ckms() -> Subject<CKMS<f64>> {
    Subject {
        info: Info {
            name: format!("quantiles {} CKMS", locked_version("quantiles", false)),
            source: "`quantiles`, module `ckms`",
            algorithm: "CKMS biased quantiles, rank error ε q n",
            parameters: format!("`CKMS::new({EPSILON})`"),
            api: Api {
                stream: "`insert`",
                batch: "none",
                merge: "`+=`",
                query: "`query` / none",
            },
            // Its private `Entry` holds two `u32` and the `f64`.
            entry_bytes: 16,
            exact: false,
        },
        stream: Some(|values| {
            let mut sketch = CKMS::new(EPSILON);
            for &value in values {
                sketch.insert(value);
            }
            sketch
        }),
        batch: None,
        batch_sorted: None,
        merge: Some(Merge {
            copy: CKMS::clone,
            merge: |parts| {
                let mut parts = parts.into_iter();
                let mut merged = parts.next().expect("at least one part");
                for part in parts {
                    merged += part;
                }
                merged
            },
        }),
        bulk: None,
        retained: Some(|sketch| sketch.clone().into_vec().len()),
    }
}

/// Greenwald-Khanna from `quantiles`: rank error at most ε n.
fn greenwald_khanna() -> Subject<GkStream<TotalF64>> {
    Subject {
        info: Info {
            name: format!("quantiles {} GK", locked_version("quantiles", false)),
            source: "`quantiles`, module `greenwald_khanna`",
            algorithm: "Greenwald-Khanna, rank error ε n",
            parameters: format!("`Stream::new({EPSILON})`"),
            api: Api {
                stream: "`insert` of an `f64` newtype ordered by `total_cmp`",
                batch: "none",
                merge: "none",
                query: "`quantile` / none",
            },
            entry_bytes: size_of::<GkTuple<TotalF64>>(),
            exact: false,
        },
        stream: Some(|values| {
            let mut sketch = GkStream::new(EPSILON);
            for &value in values {
                sketch.insert(TotalF64(value));
            }
            sketch
        }),
        batch: None,
        batch_sorted: None,
        merge: None,
        bulk: None,
        retained: Some(|sketch| sketch.s()),
    }
}

/// Apache DataSketches' KLL sketch with its default `k`.
fn kll() -> Subject<KllSketch<KllFloat<f64>>> {
    let rank_error = KllSketch::<KllFloat<f64>>::new(KLL_K)
        .expect("valid k")
        .normalized_rank_error();
    Subject {
        info: Info {
            name: format!("datasketches {} KLL", locked_version("datasketches", false)),
            source: "`datasketches` (Apache DataSketches), feature `kll`",
            algorithm: "KLL, randomized compaction (results vary between runs)",
            parameters: format!(
                "`KllSketch::new({KLL_K})`, normalized rank error {:.2}%",
                rank_error * 100.0
            ),
            api: Api {
                stream: "`update(KllFloat::new(v)?)`",
                batch: "none",
                merge: "`merge`",
                query: "`quantile` / `quantiles`, both `Inclusive`",
            },
            entry_bytes: size_of::<KllFloat<f64>>(),
            exact: false,
        },
        stream: Some(|values| {
            let mut sketch = KllSketch::new(KLL_K).expect("valid k");
            for &value in values {
                sketch.update(KllFloat::<f64>::new(value).expect("not NaN"));
            }
            sketch
        }),
        batch: None,
        batch_sorted: None,
        merge: Some(Merge {
            copy: KllSketch::clone,
            merge: |parts| {
                let mut parts = parts.into_iter();
                let mut merged = parts.next().expect("at least one part");
                for part in parts {
                    merged.merge(&part);
                }
                merged
            },
        }),
        bulk: Some(|sketch, qs| {
            sketch
                .quantiles(qs, SearchCriteria::Inclusive)
                .expect("ranks in [0, 1]")
                .expect("sketch is not empty")
                .into_iter()
                .map(KllFloat::into_inner)
                .sum()
        }),
        retained: Some(|sketch| sketch.num_retained()),
    }
}

/// `n` with thousands separators.
fn grouped(n: usize) -> String {
    let digits = n.to_string();
    let mut out = String::new();
    for (i, digit) in digits.chars().enumerate() {
        if i > 0 && (digits.len() - i).is_multiple_of(3) {
            out.push(',');
        }
        out.push(digit);
    }
    out
}

/// Decimal places that show `x` with `digits` significant digits, taken from
/// the exponent of `x` after rounding, so that 0.9998 becomes 1.00, not 1.000.
fn decimals(x: f64, digits: usize) -> usize {
    let scientific = format!("{:.*e}", digits - 1, x.abs());
    let exponent: i32 = scientific
        .split_once('e')
        .and_then(|(_, exponent)| exponent.parse().ok())
        .unwrap_or(0);
    (digits as i32 - 1 - exponent).clamp(0, 9) as usize
}

/// `x` with three significant digits.
fn significant(x: f64) -> String {
    if x == 0.0 || !x.is_finite() {
        return format!("{x}");
    }
    format!("{x:.*}", decimals(x, 3))
}

/// A rank error in scientific notation with two significant digits.
fn rank_cell(error: f64) -> String {
    if error == 0.0 {
        "0".to_string()
    } else {
        format!("{error:.1e}")
    }
}

/// A relative error as a percentage with two significant digits.
fn percent_cell(error: f64) -> String {
    if error == 0.0 || !error.is_finite() {
        return format!("{error}");
    }
    let percent = error * 100.0;
    format!("{percent:.*}%", decimals(percent, 2))
}

/// A duration with a unit and three significant digits.
fn duration_cell(seconds: f64) -> String {
    let (value, unit) = if seconds >= 1.0 {
        (seconds, "s")
    } else if seconds >= 1e-3 {
        (seconds * 1e3, "ms")
    } else if seconds >= 1e-6 {
        (seconds * 1e6, "µs")
    } else {
        (seconds * 1e9, "ns")
    };
    format!("{} {unit}", significant(value))
}

/// A byte count in decimal units.
fn bytes_cell(bytes: usize) -> String {
    let b = bytes as f64;
    if b >= 1e9 {
        format!("{} GB", significant(b / 1e9))
    } else if b >= 1e6 {
        format!("{} MB", significant(b / 1e6))
    } else if b >= 1e3 {
        format!("{} kB", significant(b / 1e3))
    } else {
        format!("{bytes} B")
    }
}

/// `n/a` for a missing value.
fn or_na<T>(value: Option<T>, format: impl Fn(T) -> String) -> String {
    value.map_or_else(|| "n/a".to_string(), format)
}

/// Prints the machine-independent configuration.
fn print_configuration(subjects: &[Box<dyn Evaluate>], counts: &[usize]) {
    let counts: Vec<String> = counts.iter().map(|&n| grouped(n)).collect();
    let quantiles: Vec<String> = QUANTILES.iter().map(f64::to_string).collect();
    println!("# Quantile sketch comparison\n");
    println!(
        "Values per distribution: {}. Distributions: uniform(0, 1), normal(0, 1), lognormal(0, 1), \
         exponential(1), bimodal (draws from normal(-3, 1) and normal(3, 1) alternate), adversarial \
         (1, 2, ..., 0.6 n ascending, then 0.4 n copies of n); generated with `rand` {} `StdRng` from \
         seed {SEED:#x} + i. Accuracy is measured at q = {}.\n",
        counts.join(", "),
        locked_version("rand", false),
        quantiles.join(", "),
    );
    println!("| sketch | crate | algorithm | parameters |");
    println!("|---|---|---|---|");
    for subject in subjects {
        let info = subject.info();
        println!(
            "| {} | {} | {} | {} |",
            info.name, info.source, info.algorithm, info.parameters
        );
    }
    println!();
    println!("| sketch | stream | batch | merge | query / bulk query |");
    println!("|---|---|---|---|---|");
    for subject in subjects {
        let info = subject.info();
        let api = &info.api;
        println!(
            "| {} | {} | {} | {} | {} |",
            info.name, api.stream, api.batch, api.merge, api.query
        );
    }
    println!();
    println!(
        "Rank error: distance from q to the interval [F(x-), F(x)] of empirical CDF values that the \
         estimate x occupies. Relative value error: |x - x_q| / |x_q| for the exact nearest-rank \
         quantile x_q = sorted[ceil(q n) - 1]. `stream`: one value at a time, then finalized for \
         queries; `batch`: the whole vector at once; `merge of 100`: 100 partial sketches of \
         consecutive slices of n / 100 values, built through `stream` (`batch` where there is no \
         single-value API) and merged. Speed: uniform data, one thread; ingestion is the best of \
         {INGEST_PASSES} passes, merging the best of up to {FAST_PASSES} merges of the same partial \
         sketches (no further merge after {} s of merging), and query time the mean over {QUERIES} \
         quantiles (i + 0.5) / {QUERIES}, best of {FAST_PASSES} passes. Size: retained entries after \
         the primary path (`stream`, else `batch`) times the bytes of one entry.\n",
        MERGE_BUDGET.as_secs(),
    );
}

/// Measures every subject with `n` values per distribution and prints the tables.
fn run(n: usize, subjects: &[Box<dyn Evaluate>]) {
    let uniform = Dataset::new(0, n);
    let speeds: Vec<Speed> = subjects.iter().map(|subject| subject.speed(&uniform)).collect();
    drop(uniform);

    // accuracy[subject][distribution]
    let mut accuracy: Vec<Vec<Accuracy>> = subjects.iter().map(|_| Vec::new()).collect();
    // exact_values[distribution][i]: the exact quantile at VALUE_ERROR_AT[i].
    let mut exact_values = Vec::new();
    for index in 0..DISTRIBUTIONS.len() {
        let dataset = Dataset::new(index, n);
        exact_values.push(VALUE_ERROR_AT.map(|(q, _)| exact_quantile(&dataset.sorted, q)));
        for (subject, results) in subjects.iter().zip(&mut accuracy) {
            results.push(subject.accuracy(&dataset));
        }
    }

    println!("## {} values per distribution\n", grouped(n));
    let distributions = DISTRIBUTIONS.join(" | ");
    let alignment = "---:|".repeat(DISTRIBUTIONS.len());
    let accuracy_table = |title: &str, cell: &dyn Fn(&Errors) -> String| {
        println!("### {title}\n");
        println!("| sketch | ingestion | {distributions} |");
        println!("|---|---|{alignment}");
        for (subject, results) in subjects.iter().zip(&accuracy) {
            let info = subject.info();
            for (row, (path, _)) in results[0].rows.iter().enumerate() {
                let path = if info.exact { "any" } else { path.label() };
                let cells: Vec<String> = results.iter().map(|result| cell(&result.rows[row].1)).collect();
                println!("| {} | {path} | {} |", info.name, cells.join(" | "));
            }
        }
        println!();
    };
    accuracy_table(
        &format!("Maximum rank error over the {} quantiles", QUANTILES.len()),
        &|errors| rank_cell(errors.max_rank),
    );
    for (index, (_, label)) in VALUE_ERROR_AT.iter().enumerate() {
        accuracy_table(&format!("Relative value error at {label}"), &|errors| {
            percent_cell(errors.value[index])
        });
        let values: Vec<String> = DISTRIBUTIONS
            .iter()
            .zip(&exact_values)
            .map(|(name, values)| format!("{} ({name})", significant(values[index])))
            .collect();
        println!("Exact {label}: {}.\n", values.join(", "));
    }

    println!("### Speed on the uniform data, one thread\n");
    println!(
        "| sketch | stream (M values/s) | batch (M values/s) | sorted batch (M values/s) | merge of 100 \
         | query | bulk query (per quantile) |"
    );
    println!("|---|---:|---:|---:|---:|---:|---:|");
    for (subject, speed) in subjects.iter().zip(&speeds) {
        let rate = |per_second| significant(per_second / 1e6);
        println!(
            "| {} | {} | {} | {} | {} | {} | {} |",
            subject.info().name,
            or_na(speed.stream, rate),
            or_na(speed.batch, rate),
            or_na(speed.batch_sorted, rate),
            or_na(speed.merge, duration_cell),
            duration_cell(speed.query),
            or_na(speed.bulk, duration_cell),
        );
    }
    println!();

    println!("### Retained size after the primary path\n");
    println!("| sketch | bytes per entry | {distributions} | largest |");
    println!("|---|---:|{alignment}---:|");
    for (subject, results) in subjects.iter().zip(&accuracy) {
        let info = subject.info();
        let counts: Vec<String> = results.iter().map(|result| or_na(result.retained, grouped)).collect();
        let largest = results.iter().filter_map(|result| result.retained).max();
        println!(
            "| {} | {} | {} | {} |",
            info.name,
            info.entry_bytes,
            counts.join(" | "),
            or_na(largest, |count| bytes_cell(count * info.entry_bytes)),
        );
    }
    println!();
}

fn main() {
    let counts: Vec<usize> = std::env::args()
        .skip(1)
        .map(|arg| {
            arg.replace('_', "")
                .parse()
                .unwrap_or_else(|_| panic!("not a value count: {arg}"))
        })
        .collect();
    let counts = if counts.is_empty() { vec![1_000_000] } else { counts };
    assert!(counts.iter().all(|&n| n > 0), "value counts must be positive");

    let subjects: Vec<Box<dyn Evaluate>> = vec![
        Box::new(exact()),
        Box::new(this_crate()),
        Box::new(previous_release()),
        Box::new(tdigests_subject()),
        Box::new(pdatastructs_subject()),
        Box::new(datasketches_tdigest()),
        Box::new(ddsketch()),
        Box::new(ckms()),
        Box::new(greenwald_khanna()),
        Box::new(kll()),
    ];
    print_configuration(&subjects, &counts);
    warm_up();
    for n in counts {
        run(n, &subjects);
    }
}
