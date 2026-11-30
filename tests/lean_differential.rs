//! Differential test against the verified Lean model.
//!
//! The theorems in `lean/TDigest` are about a model of the algorithm, not about this crate's
//! code. This test ties the two together. It generates random operation traces, runs them
//! through the real [`TDigest`] and through `tdigest-model` (the Lean model compiled to a native
//! executable, evaluating the very definitions the theorems are about at IEEE-754 `Float`), and
//! requires the two outputs to be identical **bit for bit**: every centroid mean and weight,
//! every summary statistic, and every quantile, rank, trimmed-mean and mean estimate.
//!
//! Build the model first:
//!
//! ```text
//! (cd lean && lake build)
//! cargo test --release --test lean_differential -- --nocapture
//! ```
//!
//! If the executable is missing, the test is skipped (it passes with a notice) unless
//! `TDIGEST_REQUIRE_LEAN_MODEL=1` is set. `TDIGEST_LEAN_MODEL` may point to the executable.

use std::fmt::Write as _;
use std::path::PathBuf;
use std::process::Command;

use tdigest::{Centroid, TDigest};

fn model_path() -> Option<PathBuf> {
    let path = match std::env::var_os("TDIGEST_LEAN_MODEL") {
        Some(path) => PathBuf::from(path),
        None => PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("lean/.lake/build/bin/tdigest-model"),
    };
    if path.is_file() {
        return Some(path);
    }
    if std::env::var_os("TDIGEST_REQUIRE_LEAN_MODEL").is_some() {
        panic!("Lean model executable not found at {}", path.display());
    }
    eprintln!(
        "SKIPPED: Lean model executable not found at {} (run `lake build` in lean/)",
        path.display()
    );
    None
}

/// SplitMix64: small, fast, and reproducible across platforms.
struct Rng(u64);

impl Rng {
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }

    /// Uniform in `0..n` for `n < 2^32`.
    fn below(&mut self, n: usize) -> usize {
        (((self.next() >> 32) * n as u64) >> 32) as usize
    }

    /// Uniform in `[0, 1)`.
    fn unit(&mut self) -> f64 {
        (self.next() >> 11) as f64 * (1.0 / (1u64 << 53) as f64)
    }

    fn pick<T: Copy>(&mut self, items: &[T]) -> T {
        items[self.below(items.len())]
    }
}

/// Where the sample values of a scenario come from.
#[derive(Clone, Copy, Debug)]
enum Dist {
    /// Integers below the bound: many exact ties.
    SmallInt(u32),
    /// Uniform in `[-1e6, 1e6)`.
    Uniform,
    /// Random bit patterns over every finite exponent, including subnormals.
    Wide,
    /// `±f64::MAX` and friends: sums overflow, overflow guards engage.
    Extreme,
    /// A few tight clusters: near-ties that stress rounding.
    Clustered,
    /// Exponentially distributed magnitudes with mixed signs.
    Heavy,
}

const DISTS: [Dist; 9] = [
    Dist::SmallInt(1),
    Dist::SmallInt(4),
    Dist::SmallInt(50),
    Dist::Uniform,
    Dist::Uniform,
    Dist::Wide,
    Dist::Extreme,
    Dist::Clustered,
    Dist::Heavy,
];

const MAX_SIZES: [usize; 13] = [1, 2, 3, 4, 5, 7, 10, 16, 25, 50, 100, 200, 500];

/// A finite value that is never `-0.0` (Rust's `f64::min`/`max` may return either zero when
/// both are present, so the input avoids that unspecified case).
fn sample(rng: &mut Rng, dist: Dist) -> f64 {
    let value = match dist {
        Dist::SmallInt(bound) => rng.below(bound as usize + 1) as f64,
        Dist::Uniform => rng.unit() * 2e6 - 1e6,
        Dist::Wide => loop {
            let bits = rng.next();
            let value = f64::from_bits(bits);
            if value.is_finite() {
                break value;
            }
        },
        Dist::Extreme => rng.pick(&[
            f64::MAX,
            -f64::MAX,
            f64::MAX / 2.0,
            -f64::MAX / 3.0,
            1e308,
            -1e307,
            f64::MIN_POSITIVE,
            f64::from_bits(1),
            0.0,
            1.0,
            -1.0,
        ]),
        Dist::Clustered => {
            let center = rng.pick(&[-1000.0, 0.0, 1.0, 1e9]);
            center + (rng.unit() - 0.5) * 1e-6
        }
        Dist::Heavy => {
            let magnitude = (-rng.unit().max(1e-300).ln() * 20.0).exp();
            if rng.below(2) == 0 {
                magnitude
            } else {
                -magnitude
            }
        }
    };
    if value == 0.0 {
        0.0
    } else {
        value
    }
}

/// The bit pattern of `x`, with every NaN written as `0x7ff8000000000000`.
///
/// IEEE 754 leaves the sign and payload of a NaN result to the platform: the default NaN of
/// x86-64 has the sign bit set, that of AArch64 does not. Lean's `Float.toBits` writes every NaN
/// as `0x7ff8000000000000`, so between the two implementations only "NaN or not" is comparable.
/// (A sum of finite values can be NaN: `inf + -inf` after overflow in both directions.)
fn hex(x: f64) -> String {
    let bits = if x.is_nan() { 0x7ff8_0000_0000_0000 } else { x.to_bits() };
    format!("{bits:016x}")
}

fn hex_opt(x: Option<f64>) -> String {
    x.map_or_else(|| "-".to_string(), hex)
}

const SLOTS: usize = 4;

/// One scenario: the trace for the model and the output the Rust implementation produced.
struct Scenario {
    rng: Rng,
    dist: Dist,
    digests: Vec<TDigest>,
    trace: String,
    expected: String,
    /// For each output line, the trace line that produced it.
    sources: Vec<usize>,
    lines: usize,
    values: usize,
    queries: usize,
}

impl Scenario {
    fn new(seed: u64) -> Self {
        let mut rng = Rng(seed);
        let dist = rng.pick(&DISTS);
        let mut scenario = Scenario {
            rng,
            dist,
            digests: Vec::new(),
            trace: String::new(),
            expected: String::new(),
            sources: Vec::new(),
            lines: 0,
            values: 0,
            queries: 0,
        };
        for slot in 0..SLOTS {
            let max_size = scenario.rng.pick(&MAX_SIZES);
            scenario.digests.push(TDigest::new_with_size(max_size));
            scenario.op(format!("new {slot} {max_size}"));
        }
        scenario
    }

    fn op(&mut self, line: String) {
        self.trace.push_str(&line);
        self.trace.push('\n');
        self.lines += 1;
    }

    fn output(&mut self, line: String) {
        self.expected.push_str(&line);
        self.expected.push('\n');
        self.sources.push(self.lines - 1);
        self.queries += 1;
    }

    fn values(&mut self, len: usize) -> Vec<f64> {
        self.values += len;
        let dist = self.dist;
        (0..len).map(|_| sample(&mut self.rng, dist)).collect()
    }

    fn batch_len(&mut self) -> usize {
        match self.rng.below(4) {
            0 => 1 + self.rng.below(4),
            1 => 1 + self.rng.below(40),
            2 => 1 + self.rng.below(400),
            _ => 1 + self.rng.below(3000),
        }
    }

    fn flush(&mut self, slot: usize) {
        self.digests[slot].flush();
        self.op(format!("flush {slot}"));
    }

    fn merge_batch(&mut self, sorted: bool) {
        let dst = self.rng.below(SLOTS);
        let src = self.rng.below(SLOTS);
        let len = self.batch_len();
        let mut values = self.values(len);
        if sorted {
            values.sort_by(f64::total_cmp);
        }
        self.flush(src);
        let mut line = format!("{} {dst} {src} {}", if sorted { "ms" } else { "mu" }, values.len());
        for value in &values {
            write!(line, " {}", hex(*value)).unwrap();
        }
        self.op(line);
        self.digests[dst] = if sorted {
            self.digests[src].merge_sorted(values)
        } else {
            self.digests[src].merge_unsorted(values)
        };
    }

    fn push_values(&mut self) {
        let slot = self.rng.below(SLOTS);
        let len = self.batch_len();
        for value in self.values(len) {
            self.digests[slot].push(value);
            self.op(format!("push {slot} {}", hex(value)));
        }
        // Summary statistics are available before flushing.
        self.stats(slot);
        self.mean(slot);
    }

    fn merge_digests(&mut self) {
        let dst = self.rng.below(SLOTS);
        let inputs: Vec<usize> = (0..self.rng.below(SLOTS + 2)).map(|_| self.rng.below(SLOTS)).collect();
        for &slot in &inputs {
            self.flush(slot);
        }
        let mut line = format!("md {dst} {}", inputs.len());
        for slot in &inputs {
            write!(line, " {slot}").unwrap();
        }
        self.op(line);
        self.digests[dst] = TDigest::merge_digests(inputs.iter().map(|&slot| self.digests[slot].clone()).collect());
    }

    /// `TDigest::new` with fractional weights, unsorted centroids, and possibly more centroids
    /// than `max_size`.
    fn construct(&mut self) {
        let dst = self.rng.below(SLOTS);
        let max_size = self.rng.pick(&MAX_SIZES);
        let len = self.rng.below(3 * max_size.min(100) + 2);
        let means = self.values(len);
        let centroids: Vec<Centroid> = means
            .iter()
            .map(|&mean| {
                let weight = match self.rng.below(3) {
                    0 => 1.0,
                    1 => (1 + self.rng.below(20)) as f64,
                    _ => self.rng.unit() * 10.0 + 1e-3,
                };
                Centroid::new(mean, weight)
            })
            .collect();
        let count: f64 = centroids.iter().map(Centroid::weight).sum();
        let sum: f64 = centroids.iter().map(|c| c.mean() * c.weight()).sum();
        let min = means.iter().copied().reduce(f64::min);
        let max = means.iter().copied().reduce(f64::max);
        let mut line = format!(
            "ctor {dst} {max_size} {} {} {} {} {}",
            hex(sum),
            hex(count),
            hex_opt(max),
            hex_opt(min),
            centroids.len()
        );
        for c in &centroids {
            write!(line, " {} {}", hex(c.mean()), hex(c.weight())).unwrap();
        }
        self.op(line);
        self.digests[dst] = TDigest::new(centroids, sum, count, max, min, max_size);
    }

    fn stats(&mut self, slot: usize) {
        self.op(format!("stats {slot}"));
        let d = &self.digests[slot];
        let line = format!(
            "stats {} {} {} {} {}",
            hex(d.count()),
            hex(d.sum()),
            hex_opt(d.min()),
            hex_opt(d.max()),
            d.max_size()
        );
        self.output(line);
    }

    fn mean(&mut self, slot: usize) {
        self.op(format!("mean {slot}"));
        let line = format!("mean {}", hex_opt(self.digests[slot].mean()));
        self.output(line);
    }

    fn quantile_args(&mut self, slot: usize) -> Vec<f64> {
        let mut qs = vec![
            0.0,
            1e-9,
            0.001,
            0.01,
            0.1,
            0.25,
            0.4999,
            0.5,
            0.5001,
            0.75,
            0.9,
            0.99,
            0.999,
            1.0 - 1e-9,
            1.0,
        ];
        for _ in 0..6 {
            qs.push(self.rng.unit());
        }
        qs.push(self.rng.unit() * 2.0 - 0.5);
        qs.push(self.rng.pick(&[f64::NEG_INFINITY, -1.0, 1.5, f64::INFINITY]));
        // The start and the centre of the rank intervals of the three outermost centroids at
        // either end, and the next larger quantile: where the interpolation passes from one
        // centroid to the next, or through a single sample.
        let digest = &self.digests[slot];
        let (count, len) = (digest.count(), digest.centroids().len());
        let mut start = count;
        for (k, centroid) in digest.centroids().iter().enumerate().rev() {
            start -= centroid.weight();
            if k < 3 || k + 3 >= len {
                for rank in [start, start + centroid.weight() / 2.0] {
                    let q = rank / count;
                    if q > 0.0 && q < 1.0 {
                        qs.extend([q, f64::from_bits(q.to_bits() + 1)]);
                    }
                }
            }
        }
        qs
    }

    /// Every query on a flushed digest.
    fn queries(&mut self, slot: usize) {
        self.flush(slot);
        self.stats(slot);
        self.mean(slot);

        self.op(format!("cents {slot}"));
        let mut line = format!("cents {}", self.digests[slot].centroids().len());
        for c in self.digests[slot].centroids() {
            write!(line, " {} {}", hex(c.mean()), hex(c.weight())).unwrap();
        }
        self.output(line);

        let qs = self.quantile_args(slot);
        for &q in &qs {
            self.op(format!("q {slot} {}", hex(q)));
            let line = format!("q {}", hex_opt(self.digests[slot].estimate_quantile(q)));
            self.output(line);
        }
        // The bulk query, on all of them, on a shuffled subset, and on zero or one quantile.
        let subsets: Vec<Vec<f64>> = vec![
            qs.clone(),
            qs.iter().copied().filter(|_| self.rng.below(2) == 0).rev().collect(),
            Vec::new(),
            vec![self.rng.pick(&qs)],
        ];
        for subset in subsets {
            let mut line = format!("qs {slot} {}", subset.len());
            for q in &subset {
                write!(line, " {}", hex(*q)).unwrap();
            }
            self.op(line);
            let mut out = String::from("qs");
            for estimate in self.digests[slot].quantiles(&subset) {
                write!(out, " {}", hex_opt(estimate)).unwrap();
            }
            self.output(out);
        }

        let mut probes: Vec<f64> = self.digests[slot].centroids().iter().map(Centroid::mean).collect();
        probes.truncate(12);
        let dist = self.dist;
        for _ in 0..8 {
            probes.push(sample(&mut self.rng, dist));
        }
        let (min, max) = (self.digests[slot].min(), self.digests[slot].max());
        probes.extend(min.into_iter().chain(max));
        if let (Some(min), Some(max)) = (min, max) {
            for _ in 0..4 {
                let t = self.rng.unit();
                probes.push(min + (max - min) * t);
            }
        }
        probes.push(self.rng.pick(&[f64::NEG_INFINITY, f64::INFINITY]));
        for value in probes.into_iter().filter(|value| !value.is_nan()) {
            self.op(format!("rank {slot} {}", hex(value)));
            let line = format!("rank {}", hex_opt(self.digests[slot].estimate_rank(value)));
            self.output(line);
        }

        let mut intervals = vec![
            (0.0, 1.0),
            (0.1, 0.9),
            (0.25, 0.75),
            (-1.0, 2.0),
            (0.5, 0.5),
            (0.9, 0.1),
            (f64::NAN, 1.0),
            (0.0, 1e-9),
        ];
        for _ in 0..3 {
            let (a, b) = (self.rng.unit(), self.rng.unit());
            intervals.push((a.min(b), a.max(b)));
        }
        for (lo, hi) in intervals {
            self.op(format!("tm {slot} {} {}", hex(lo), hex(hi)));
            let line = format!("tm {}", hex_opt(self.digests[slot].trimmed_mean(lo, hi)));
            self.output(line);
        }
    }

    fn centroid_add(&mut self) {
        let dist = self.dist;
        let mean = sample(&mut self.rng, dist);
        let weight = self.rng.pick(&[0.0, 1.0, 2.5, 1e-300, 1e300]);
        let sum = if self.rng.below(4) == 0 {
            0.0
        } else {
            sample(&mut self.rng, dist)
        };
        let added = self.rng.pick(&[0.0, 1.0, 3.0, 0.25, 1e-300]);
        self.op(format!("add {} {} {} {}", hex(mean), hex(weight), hex(sum), hex(added)));
        let mut centroid = Centroid::new(mean, weight);
        let returned = centroid.add(sum, added);
        let line = format!(
            "add {} {} {}",
            hex(centroid.mean()),
            hex(centroid.weight()),
            hex(returned)
        );
        self.output(line);
    }

    fn run(&mut self, steps: usize) {
        for _ in 0..steps {
            match self.rng.below(16) {
                0..=2 => self.merge_batch(true),
                3..=5 => self.merge_batch(false),
                6..=8 => self.push_values(),
                9 => {
                    let slot = self.rng.below(SLOTS);
                    self.flush(slot)
                }
                10 => self.merge_digests(),
                11 => self.construct(),
                12 => self.centroid_add(),
                13 => {
                    let slot = self.rng.below(SLOTS);
                    let max_size = self.rng.pick(&MAX_SIZES);
                    self.digests[slot] = TDigest::new_with_size(max_size);
                    self.op(format!("new {slot} {max_size}"));
                }
                _ => {
                    let slot = self.rng.below(SLOTS);
                    self.queries(slot)
                }
            }
        }
        for slot in 0..SLOTS {
            self.queries(slot);
        }
    }
}

#[test]
fn rust_digest_matches_lean_model() {
    let model = match model_path() {
        Some(model) => model,
        None => return,
    };
    let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR"));
    let scenarios = 240;
    let (mut lines, mut values, mut queries) = (0, 0, 0);
    for index in 0..scenarios {
        let seed = 0x7D16_E57A + index as u64;
        let mut scenario = Scenario::new(seed);
        scenario.run(12 + index % 24);
        lines += scenario.lines;
        values += scenario.values;
        queries += scenario.queries;

        let path = dir.join(format!("tdigest-trace-{index}.txt"));
        std::fs::write(&path, &scenario.trace).unwrap();
        let output = Command::new(&model)
            .arg(&path)
            .output()
            .expect("failed to run the Lean model");
        assert!(
            output.status.success(),
            "model failed on scenario {index}: {}",
            String::from_utf8_lossy(&output.stderr)
        );
        let actual = String::from_utf8(output.stdout).unwrap();
        if actual != scenario.expected {
            let line = actual
                .lines()
                .zip(scenario.expected.lines())
                .position(|(a, e)| a != e)
                .unwrap_or_else(|| actual.lines().count().min(scenario.expected.lines().count()));
            let source = scenario.sources.get(line).copied().unwrap_or(0);
            panic!(
                "Rust and Lean diverge in scenario {index} (seed {seed:#x}, {:?}) at output line {line}:\n  \
                 op:    {}\n  rust:  {}\n  lean:  {}\n  trace: {}",
                scenario.dist,
                scenario.trace.lines().nth(source).unwrap_or("<missing>"),
                scenario.expected.lines().nth(line).unwrap_or("<missing>"),
                actual.lines().nth(line).unwrap_or("<missing>"),
                path.display()
            );
        }
        let _ = std::fs::remove_file(&path);
    }
    assert!(values > 1_000_000, "only {values} values");
    assert!(queries > 50_000, "only {queries} queries");
    eprintln!(
        "{scenarios} scenarios, {lines} trace lines, {values} values, {queries} compared outputs: Rust and Lean agree"
    );
}
