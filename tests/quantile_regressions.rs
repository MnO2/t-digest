//! Regression tests for the quantile interpolation: monotonicity in floating point, digests whose
//! `count` differs from the total centroid weight, agreement of `quantiles` with
//! `estimate_quantile`, and the properties the interpolation is designed to have.

use tdigest::{Centroid, TDigest};

/// SplitMix64, as in the differential test.
struct Rng(u64);

impl Rng {
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }

    fn below(&mut self, n: usize) -> usize {
        (((self.next() >> 32) * n as u64) >> 32) as usize
    }

    fn unit(&mut self) -> f64 {
        (self.next() >> 11) as f64 * (1.0 / (1u64 << 53) as f64)
    }
}

/// `x` moved by `steps` units in the last place (for positive `x`).
fn ulps(x: f64, steps: i64) -> f64 {
    f64::from_bits((x.to_bits() as i64 + steps) as u64)
}

/// Quantiles at the start and the centre of every centroid's rank interval, computed both by
/// adding weights from the left and by subtracting them from `count`, each with two ulps on
/// either side: the places where rounding could make an estimate decrease.
fn boundary_probes(digest: &TDigest) -> Vec<f64> {
    let count = digest.count();
    let mut ranks = Vec::new();
    let mut from_left = 0.0;
    for centroid in digest.centroids() {
        ranks.push(from_left);
        ranks.push(from_left + centroid.weight() / 2.0);
        from_left += centroid.weight();
    }
    let mut from_right = count;
    for centroid in digest.centroids().iter().rev() {
        ranks.push(from_right);
        from_right -= centroid.weight();
        ranks.push(from_right + centroid.weight() / 2.0);
    }
    let mut qs = vec![0.5];
    for rank in ranks {
        let q = rank / count;
        if q > 0.0 && q < 1.0 {
            qs.extend((-2..=2).map(|steps| ulps(q, steps)));
        }
    }
    qs.extend((-3..=3).map(|steps| ulps(0.5, steps)));
    qs.retain(|q| *q > 0.0 && *q < 1.0);
    qs.sort_by(f64::total_cmp);
    qs
}

/// Asserts that the estimates at the sorted `qs` never decrease, stay within `[min, max]`, and
/// that `quantiles` returns the same bits as `estimate_quantile`.
fn assert_monotone(digest: &TDigest, qs: &[f64], label: &str) {
    let scalar: Vec<f64> = qs.iter().map(|q| digest.estimate_quantile(*q).unwrap()).collect();
    let (min, max) = (digest.min().unwrap(), digest.max().unwrap());
    for (pair, q) in scalar.windows(2).zip(qs.windows(2)) {
        assert!(
            pair[0] <= pair[1],
            "{label}: estimate_quantile({:e}) = {:e} > estimate_quantile({:e}) = {:e} for {digest:?}",
            q[0],
            pair[0],
            q[1],
            pair[1]
        );
    }
    assert!(
        scalar.iter().all(|v| min <= *v && *v <= max),
        "{label}: estimate out of range"
    );
    let bulk = digest.quantiles(qs);
    for ((q, s), b) in qs.iter().zip(&scalar).zip(bulk) {
        assert_eq!(
            s.to_bits(),
            b.unwrap().to_bits(),
            "{label}: quantiles differs at q = {q:e}"
        );
    }
}

fn sample(rng: &mut Rng, kind: usize) -> f64 {
    match kind {
        0 => rng.below(20) as f64,
        1 => rng.unit() * 1e3 - 500.0,
        2 => (rng.unit() * 6.0 - 3.0).exp(),
        _ => (rng.unit() - 0.5) * 1e-6 + 1.0,
    }
}

/// Before the interpolation used one formula per segment, estimates could decrease by an ulp at
/// centroid boundaries: in 4 of 3 000 digests with integer weights.
#[test]
fn estimates_never_decrease_at_centroid_boundaries_with_integer_weights() {
    let mut rng = Rng(0xB0D1);
    for _ in 0..3000 {
        let max_size = [1, 2, 3, 5, 10, 25, 100][rng.below(7)];
        let kind = rng.below(4);
        let scale = [3, 30, 300][rng.below(3)];
        let len = 1 + rng.below(1 + scale);
        let mut values: Vec<f64> = (0..len).map(|_| sample(&mut rng, kind)).collect();
        values.sort_by(f64::total_cmp);
        let digest = TDigest::new_with_size(max_size).merge_sorted(values);
        assert_monotone(&digest, &boundary_probes(&digest), "merge_sorted");
    }
}

/// With fractional weights, decreases happened in 174 of 3 000 digests, by up to `6.5e-15`
/// relative, and `quantiles` could differ from `estimate_quantile` in the last bit.
#[test]
fn estimates_never_decrease_at_centroid_boundaries_with_fractional_weights() {
    let mut rng = Rng(0xF7AC);
    for _ in 0..3000 {
        let len = 1 + rng.below(40);
        let kind = rng.below(4);
        let centroids: Vec<Centroid> = (0..len)
            .map(|_| Centroid::new(sample(&mut rng, kind), rng.unit() * 10.0 + 1e-3))
            .collect();
        let count: f64 = centroids.iter().map(Centroid::weight).sum();
        let sum: f64 = centroids.iter().map(|c| c.mean() * c.weight()).sum();
        let min = centroids.iter().map(Centroid::mean).fold(f64::INFINITY, f64::min);
        let max = centroids.iter().map(Centroid::mean).fold(f64::NEG_INFINITY, f64::max);
        let digest = TDigest::new(centroids, sum, count, Some(max), Some(min), 1000);
        assert_monotone(&digest, &boundary_probes(&digest), "fractional");
    }
}

/// `TDigest::new` does not check that `count` equals the total centroid weight, and
/// deserialization tolerates a relative difference of `1e-9`. With one loop from the left for
/// `q <= 0.5` and one from the right above, such digests had estimates that decreased across
/// `q = 0.5`: 97 478 of 200 000 random digests on a grid around the median.
#[test]
fn count_mismatch_keeps_estimates_monotone_across_the_median() {
    let mut rng = Rng(0xC0DE);
    let mut grid: Vec<f64> = (-50..=50).map(|k| 0.5 + f64::from(k) * 1e-12).collect();
    grid.extend((-8..=8).map(|steps| ulps(0.5, steps)));
    for _ in 0..20_000 {
        let len = 2 + rng.below(6);
        let mut means: Vec<f64> = (0..len).map(|_| rng.unit() * 100.0).collect();
        means.sort_by(f64::total_cmp);
        let centroids: Vec<Centroid> = means
            .iter()
            .map(|&mean| Centroid::new(mean, rng.unit() * 10.0 + 1e-3))
            .collect();
        let total: f64 = centroids.iter().map(Centroid::weight).sum();
        let count = total * (1.0 + (rng.unit() * 2.0 - 1.0) * 9e-10);
        let digest = TDigest::new(centroids, 0.0, count, Some(means[len - 1]), Some(means[0]), 100);
        let mut qs = grid.clone();
        qs.extend(boundary_probes(&digest));
        qs.sort_by(f64::total_cmp);
        assert_monotone(&digest, &qs, "count mismatch");
    }
}

#[cfg(feature = "serde")]
#[test]
fn deserialized_count_mismatch_keeps_estimates_monotone() {
    let json = r#"{"centroids":[{"mean":10.0,"weight":0.7},{"mean":20.0,"weight":1.9},
        {"mean":59.99,"weight":3.3},{"mean":60.0,"weight":2.1},{"mean":90.0,"weight":0.4}],
        "max_size":100,"sum":0.0,"count":8.400000007,"max":95.0,"min":5.0}"#;
    let digest: TDigest = serde_json::from_str(json).unwrap();
    assert!(digest.count() != digest.centroids().iter().map(Centroid::weight).sum::<f64>());
    let mut qs: Vec<f64> = (0..=2000).map(|i| f64::from(i) / 2000.0).collect();
    qs.extend((-2000..=2000).map(|k| 0.5 + f64::from(k) * 1e-12));
    qs.extend(boundary_probes(&digest));
    qs.retain(|q| *q > 0.0 && *q < 1.0);
    qs.sort_by(f64::total_cmp);
    assert_monotone(&digest, &qs, "deserialized");
}

/// A digest of single samples interpolates linearly between them, each sample at the centre of
/// its rank: the median of four values is the mean of the middle two.
#[test]
fn single_samples_interpolate_linearly() {
    let digest = TDigest::default().merge_sorted(vec![1.0, 2.0, 3.0, 10.0]);
    assert!(digest.centroids().iter().all(|c| c.weight() == 1.0));
    assert_eq!(digest.estimate_quantile(0.5), Some(2.5));
    assert_eq!(digest.estimate_quantile(0.125), Some(1.0));
    assert_eq!(digest.estimate_quantile(0.625), Some(3.0));
    assert_eq!(digest.estimate_quantile(0.875), Some(10.0));
    assert_eq!(digest.estimate_quantile(0.75), Some(6.5));

    let mut rng = Rng(0x5A3E);
    for _ in 0..200 {
        let len = 2 + rng.below(60);
        let mut values: Vec<f64> = (0..len).map(|_| rng.unit() * 100.0).collect();
        values.sort_by(f64::total_cmp);
        let digest = TDigest::new_with_size(100).merge_sorted(values.clone());
        for i in 0..1000 {
            let q = (f64::from(i) + 0.5) / 1000.0;
            let rank = q * len as f64 - 0.5;
            let expected = if rank <= 0.0 {
                values[0]
            } else if rank >= (len - 1) as f64 {
                values[len - 1]
            } else {
                let k = rank.floor() as usize;
                values[k] + (values[k + 1] - values[k]) * (rank - k as f64)
            };
            let estimate = digest.estimate_quantile(q).unwrap();
            assert!(
                (estimate - expected).abs() <= 1e-12 * (1.0 + expected.abs()),
                "q = {q}: {estimate} against {expected} for {values:?}"
            );
        }
    }
}

/// Integrated over a centroid's rank interval, the estimate reproduces the centroid's mean.
#[test]
fn estimates_reproduce_the_centroid_means() {
    let mut rng = Rng(0x3EA7);
    for kind in 0..3 {
        let mut values: Vec<f64> = (0..50_000)
            .map(|_| match kind {
                0 => rng.unit(),
                1 => (rng.unit() * 8.0 - 4.0).exp(),
                _ => -(1.0 - rng.unit()).ln(),
            })
            .collect();
        values.sort_by(f64::total_cmp);
        let digest = TDigest::new_with_size(50).merge_sorted(values);
        let count = digest.count();
        let mut before = 0.0;
        for centroid in digest.centroids() {
            let steps = 2000;
            let average = (0..steps)
                .map(|k| {
                    let rank = before + centroid.weight() * (f64::from(k) + 0.5) / f64::from(steps);
                    digest.estimate_quantile(rank / count).unwrap()
                })
                .sum::<f64>()
                / f64::from(steps);
            let low = digest.estimate_quantile((before + 1e-9) / count).unwrap();
            let high = digest
                .estimate_quantile((before + centroid.weight() - 1e-9) / count)
                .unwrap();
            assert!(
                (average - centroid.mean()).abs() <= 1e-3 * (high - low) + 1e-12 * centroid.mean().abs(),
                "kind {kind}: centroid {centroid:?} averages {average}, spread {low}..{high}"
            );
            before += centroid.weight();
        }
    }
}

/// The interpolation corrects the bias that linear interpolation between centroid means has where
/// the quantile function is curved, which is largest in the tails of skewed data (one sorted batch
/// of 200 000 values, compression 100; the Pareto distribution has tail index 3).
#[test]
fn tail_quantiles_of_skewed_data_are_accurate() {
    let mut rng = Rng(0x7A11);
    for name in ["lognormal", "exponential", "pareto"] {
        let mut values: Vec<f64> = (0..200_000)
            .map(|_| {
                let u = 1.0 - rng.unit();
                match name {
                    // Box-Muller, with a second uniform for the angle.
                    "lognormal" => {
                        let angle = std::f64::consts::TAU * rng.unit();
                        ((-2.0 * u.ln()).sqrt() * angle.cos()).exp()
                    }
                    "exponential" => -u.ln(),
                    _ => u.powf(-1.0 / 3.0),
                }
            })
            .collect();
        values.sort_by(f64::total_cmp);
        let digest = TDigest::new_with_size(100).merge_sorted(values.clone());
        // Before, p99.9 was off by 3.6% (lognormal), 2.6% (exponential) and 6.5% (Pareto).
        for (q, limit) in [(0.99, 0.01), (0.995, 0.01), (0.999, 0.015)] {
            let exact = values[(q * values.len() as f64).ceil() as usize - 1];
            let estimate = digest.estimate_quantile(q).unwrap();
            let error = (estimate - exact).abs() / exact;
            assert!(
                error < limit,
                "{name} p{}: {estimate} against {exact}, error {error:.4}",
                q * 100.0
            );
        }
    }
}
