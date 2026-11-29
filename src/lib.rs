#![no_std]
#![deny(missing_docs)]

//! T-Digest algorithm in rust
//!
//! ## Installation
//!
//! Add this to your `Cargo.toml`:
//!
//! ```toml
//! [dependencies]
//! tdigest = "1.0"
//! ```
//!
//! ## Example
//!
//! ```rust
//! use tdigest::TDigest;
//!
//! let t = TDigest::new_with_size(100);
//! let values: Vec<f64> = (1..=1_000_000).map(f64::from).collect();
//!
//! let t = t.merge_sorted(values);
//!
//! let ans = t.estimate_quantile(0.99).unwrap();
//! let expected: f64 = 990_000.0;
//!
//! let percentage: f64 = (expected - ans).abs() / expected;
//! assert!(percentage < 0.01);
//! ```
//!
//! ## Handling of non-finite values
//!
//! NaN and positive or negative infinity are contract violations. Public
//! ingestion methods check this in debug builds, but estimates are unspecified
//! if non-finite values are supplied to a release build.
//!
//! ## Verification
//!
//! The algorithm is modelled in Lean 4. For any sequence of operations that
//! respects the contracts above, the proofs show, in exact arithmetic, that a
//! digest keeps at most `max_size` centroids, that `count`, `sum`, `min`,
//! `max` and `mean` are exactly those of the inserted values, that compression
//! conserves the total weight and the mean, and that quantile and rank
//! estimates are monotone and stay within the range of the data. A
//! differential test checks that this crate computes exactly what the model
//! computes in IEEE-754 arithmetic. The precise statements, and how far they
//! carry over to floating point, are in
//! [`docs/verification.md`](https://github.com/MnO2/t-digest/blob/master/docs/verification.md).

extern crate alloc;

#[cfg(test)]
extern crate std;

use alloc::vec;
use alloc::vec::Vec;
use core::cmp::Ordering;
use core::iter::FromIterator;
use core::mem;

#[cfg(feature = "serde")]
use serde::{Deserialize, Serialize};

/// Centroid implementation to the cluster mentioned in the paper.
#[derive(Debug, Clone, Copy)]
#[cfg_attr(feature = "serde", derive(Serialize))]
#[non_exhaustive]
pub struct Centroid {
    mean: f64,
    weight: f64,
}

impl PartialEq for Centroid {
    fn eq(&self, other: &Self) -> bool {
        self.cmp(other) == Ordering::Equal
    }
}

impl PartialOrd for Centroid {
    fn partial_cmp(&self, other: &Centroid) -> Option<Ordering> {
        Some(self.cmp(other))
    }
}

impl Ord for Centroid {
    fn cmp(&self, other: &Centroid) -> Ordering {
        self.mean
            .total_cmp(&other.mean)
            .then_with(|| self.weight.total_cmp(&other.weight))
    }
}

impl Eq for Centroid {}

impl Centroid {
    /// Create a centroid with the given mean and weight.
    #[must_use]
    pub fn new(mean: f64, weight: f64) -> Self {
        debug_assert!(mean.is_finite() && weight.is_finite(), "mean and weight must be finite");
        Centroid { mean, weight }
    }

    #[inline]
    /// Return this centroid's mean.
    #[must_use]
    pub fn mean(&self) -> f64 {
        self.mean
    }

    #[inline]
    /// Return the number of samples represented by this centroid.
    #[must_use]
    pub fn weight(&self) -> f64 {
        self.weight
    }

    /// Add a weighted `sum` and `weight`, returning the combined sum.
    ///
    /// Adding zero sum and zero weight leaves the centroid unchanged. The
    /// returned sum can overflow even when the updated mean remains finite.
    pub fn add(&mut self, sum: f64, weight: f64) -> f64 {
        if sum == 0.0 && weight == 0.0 {
            return self.weight * self.mean;
        }
        let new_sum: f64 = sum + self.weight * self.mean;
        let new_weight: f64 = self.weight + weight;
        if weight > 0.0 && (sum / weight).is_finite() {
            self.merge(sum / weight, weight);
            return new_sum;
        }
        self.weight = new_weight;
        self.mean = new_sum / new_weight;
        new_sum
    }

    // Absorb `weight` samples with the given mean. In exact arithmetic every
    // branch yields the weighted mean (Lean: `Centroid.merge_mean`,
    // `Centroid.merge_moment`); the fallback to `interpolate` only catches
    // overflow of `combined` and rounding outside the two means.
    fn merge(&mut self, mean: f64, weight: f64) {
        let new_weight = self.weight + weight;
        if self.mean == mean {
            self.weight = new_weight;
            return;
        }
        let added_fraction = weight / new_weight;
        let combined = self.mean * (1.0 - added_fraction) + mean * added_fraction;
        self.mean = if !combined.is_finite()
            || (combined < self.mean && combined < mean)
            || (combined > self.mean && combined > mean)
        {
            interpolate(self.mean, mean, added_fraction)
        } else {
            combined
        };
        self.weight = new_weight;
    }
}

// Interpolate finite endpoints without overflowing their difference or losing
// the convex bound to rounding when both endpoints are close to f64::MAX. All
// three branches compute `left + (right - left) * fraction` in exact
// arithmetic (Lean: `interpolate_eq`).
fn interpolate(left: f64, right: f64, fraction: f64) -> f64 {
    if left == right {
        left
    } else if left.is_sign_negative() == right.is_sign_negative() {
        left + (right - left) * fraction
    } else {
        left * (1.0 - fraction) + right * fraction
    }
}

// `(value - left) / (right - left)`, halving the operands when the width
// overflows (Lean: `fractionBetween_eq`).
fn fraction_between(value: f64, left: f64, right: f64) -> f64 {
    let width = right - left;
    if width.is_finite() {
        (value - left) / width
    } else {
        (value / 2.0 - left / 2.0) / (right / 2.0 - left / 2.0)
    }
}

// `value` clamped to `[lower, upper]`, and `lower` if `value` is NaN. Unlike
// `f64::clamp` it never panics, and unlike `f64::max` it treats NaN the same way
// as the Lean model's comparisons do.
fn clamp_to(value: f64, lower: f64, upper: f64) -> f64 {
    if lower <= value {
        if value <= upper {
            value
        } else {
            upper
        }
    } else {
        lower
    }
}

// How a centroid's samples are spread over its rank interval: at relative
// position `x` in `[0, 1]` of the interval, the fraction of the way from the
// value at its lower boundary to the value at its upper boundary. `t` is the
// position of the centroid's mean in the same terms. Except for single samples,
// the profile's average over `[0, 1]` is `t`: the estimate reproduces every
// centroid's mean, which is what corrects the bias of interpolating between
// means where the quantile function is curved.
//
// * A single sample is placed at the centre of its interval, with straight
//   lines to both boundaries, so that a digest of single samples interpolates
//   linearly between them.
// * With the mean in the middle third, a parabola from 0 to 1.
// * With the mean in the lower third, the profile is flat at 0 and then rises
//   to 1 as a parabola that starts with zero slope. In the last centroid it is
//   instead a parabola from 0 with zero slope that ends at `3 t`, below 1: the
//   maximum, a single sample, is left at the very end of the rank range. The
//   upper third is symmetric, with the first centroid and the minimum.
//
// Every branch is non-decreasing in `x`, in floating point too: each combines
// `x` only through non-decreasing operations on non-negative factors, which
// rounding preserves (Lean: `profile_mono`).
fn profile(single: bool, first: bool, last: bool, t: f64, x: f64) -> f64 {
    if single {
        if x < 0.5 {
            (2.0 * x) * t
        } else {
            t + (1.0 - t) * (2.0 * x - 1.0)
        }
    } else if 3.0 * t < 1.0 {
        if last {
            (3.0 * t) * (x * x)
        } else {
            let start = 1.0 - 3.0 * t;
            if x <= start {
                0.0
            } else {
                let u = clamp_to((x - start) / (3.0 * t), 0.0, 1.0);
                u * u
            }
        }
    } else if 3.0 * t > 2.0 {
        if first {
            let s = 1.0 - x;
            1.0 - (3.0 - 3.0 * t) * (s * s)
        } else {
            let end = 3.0 - 3.0 * t;
            if x >= end {
                1.0
            } else {
                let u = clamp_to((end - x) / end, 0.0, 1.0);
                1.0 - u * u
            }
        }
    } else {
        // `x (1 + a (1 - x))` with `a = 6 t - 3` in `[-1, 1]`, written so that
        // both factors are non-decreasing (`a <= 0`) or non-increasing (`a > 0`).
        let a = 6.0 * t - 3.0;
        if a <= 0.0 {
            x * clamp_to(1.0 + a * (1.0 - x), 0.0, 1.0)
        } else {
            1.0 - (1.0 - x) * clamp_to(1.0 - a * x, 0.0, 1.0)
        }
    }
}

// The slope of the monotone cubic at a knot, from the slopes and spacings of
// the secants on either side: their weighted harmonic mean (Fritsch and
// Butland), or zero where the knots are level on either side (Lean:
// `knotSlope`).
fn slope_between(left: (f64, f64), right: (f64, f64)) -> f64 {
    let (left_slope, left_spacing) = left;
    let (right_slope, right_spacing) = right;
    if left_slope > 0.0 && right_slope > 0.0 {
        let left_weight = 2.0 * right_spacing + left_spacing;
        let right_weight = right_spacing + 2.0 * left_spacing;
        (left_weight + right_weight) / (left_weight / left_slope + right_weight / right_slope)
    } else {
        0.0
    }
}

impl Default for Centroid {
    fn default() -> Self {
        Centroid { mean: 0.0, weight: 1.0 }
    }
}

/// T-Digest to be operated on.
///
/// Call [`TDigest::flush`] before centroid-based queries or serialization after
/// using the mutable ingestion API. The pending buffer is deliberately omitted
/// from serde output, so serializing an unflushed digest produces an incomplete
/// digest.
///
/// With the `serde` feature, deserialization validates centroid ordering,
/// positive weights, extrema, and count consistency before constructing a digest.
///
/// Queries that need data return `None` when the digest is empty. Summary
/// accessors such as [`TDigest::count`] and [`TDigest::sum`] return zero.
#[derive(Debug, PartialEq, Clone)]
#[cfg_attr(feature = "serde", derive(Serialize))]
#[non_exhaustive]
pub struct TDigest {
    centroids: Vec<Centroid>,
    max_size: usize,
    sum: f64,
    count: f64,
    max: Option<f64>,
    min: Option<f64>,
    #[cfg_attr(feature = "serde", serde(skip, default))]
    buffer: Vec<f64>,
}

#[cfg(feature = "serde")]
impl<'de> Deserialize<'de> for Centroid {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: serde::Deserializer<'de>,
    {
        #[derive(Deserialize)]
        #[serde(rename = "Centroid")]
        struct Fields {
            mean: f64,
            weight: f64,
        }

        let fields = Fields::deserialize(deserializer)?;
        if !fields.mean.is_finite() || !fields.weight.is_finite() || fields.weight < 0.0 {
            return Err(serde::de::Error::custom(
                "centroid mean and weight must be finite, and weight must be nonnegative",
            ));
        }
        Ok(Centroid {
            mean: fields.mean,
            weight: fields.weight,
        })
    }
}

#[cfg(feature = "serde")]
impl<'de> Deserialize<'de> for TDigest {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: serde::Deserializer<'de>,
    {
        #[derive(Deserialize)]
        #[serde(rename = "TDigest")]
        struct Fields {
            centroids: Vec<Centroid>,
            max_size: usize,
            sum: f64,
            count: f64,
            max: Option<f64>,
            min: Option<f64>,
        }

        let fields = Fields::deserialize(deserializer)?;
        if fields.max_size == 0 {
            return Err(serde::de::Error::custom("max_size must be greater than zero"));
        }
        if !fields.count.is_finite() || fields.count < 0.0 {
            return Err(serde::de::Error::custom("count must be finite and nonnegative"));
        }

        if fields.centroids.is_empty() {
            if fields.count != 0.0 || fields.sum != 0.0 || fields.min.is_some() || fields.max.is_some() {
                return Err(serde::de::Error::custom(
                    "empty digest must have zero count and sum and no extrema",
                ));
            }
        } else {
            let (min, max) = match (fields.min, fields.max) {
                (Some(min), Some(max)) if min.is_finite() && max.is_finite() && min <= max => (min, max),
                _ => {
                    return Err(serde::de::Error::custom(
                        "non-empty digest must have finite ordered extrema",
                    ))
                }
            };
            if fields.count == 0.0 {
                return Err(serde::de::Error::custom("non-empty digest must have positive count"));
            }
            if fields
                .centroids
                .iter()
                .any(|centroid| centroid.weight <= 0.0 || centroid.mean < min || centroid.mean > max)
            {
                return Err(serde::de::Error::custom(
                    "digest centroids must have positive weights and means within the extrema",
                ));
            }
            if fields
                .centroids
                .windows(2)
                .any(|pair| pair[0].mean.total_cmp(&pair[1].mean) == Ordering::Greater)
            {
                return Err(serde::de::Error::custom("digest centroids must be sorted by mean"));
            }
            let weight_sum: f64 = fields.centroids.iter().map(|centroid| centroid.weight).sum();
            // Count and centroid weights can be accumulated in different orders.
            // A relative tolerance admits floating-point roundoff for fractional
            // weights while rejecting meaningful discrepancies at any scale.
            if !weight_sum.is_finite() || !(1.0 - 1e-9..=1.0 + 1e-9).contains(&(weight_sum / fields.count)) {
                return Err(serde::de::Error::custom("count must match the total centroid weight"));
            }
        }

        // A valid finite input stream can overflow its sum, so non-finite sums
        // are deliberately accepted for non-empty digests.
        Ok(TDigest {
            centroids: fields.centroids,
            max_size: fields.max_size,
            sum: fields.sum,
            count: fields.count,
            max: fields.max,
            min: fields.min,
            buffer: Vec::new(),
        })
    }
}

const BUFFER_FACTOR: usize = 5;

impl TDigest {
    /// Create an empty digest with the requested compression size.
    ///
    /// Larger sizes retain more centroids and generally improve accuracy.
    ///
    /// # Panics
    ///
    /// Panics if `max_size` is zero.
    ///
    /// ```
    /// use tdigest::TDigest;
    ///
    /// let digest = TDigest::new_with_size(200);
    /// assert_eq!(digest.max_size(), 200);
    /// ```
    #[must_use]
    pub fn new_with_size(max_size: usize) -> Self {
        assert!(max_size > 0, "max_size must be greater than zero");
        TDigest {
            centroids: Vec::new(),
            max_size,
            sum: 0.0,
            count: 0.0,
            max: None,
            min: None,
            buffer: Vec::new(),
        }
    }

    /// Construct a digest from existing centroids and summary statistics.
    ///
    /// Centroids are sorted by mean. If there are more centroids than
    /// `max_size`, they are recompressed using the requested size.
    /// The supplied statistics must describe the same samples as the centroids.
    ///
    /// # Panics
    ///
    /// Panics if `max_size` is zero. Debug builds also check the extrema.
    #[must_use]
    pub fn new(
        mut centroids: Vec<Centroid>,
        sum: f64,
        count: f64,
        max: Option<f64>,
        min: Option<f64>,
        max_size: usize,
    ) -> Self {
        assert!(max_size > 0, "max_size must be greater than zero");
        debug_assert!(
            centroids.is_empty() || (min.is_some() && max.is_some()),
            "non-empty digest must have min and max"
        );
        debug_assert!(min.map_or(true, f64::is_finite), "min must be finite");
        debug_assert!(max.map_or(true, f64::is_finite), "max must be finite");

        centroids.sort();
        let digest = TDigest {
            centroids,
            max_size,
            sum,
            count,
            max,
            min,
            buffer: Vec::new(),
        };
        if digest.centroids.len() > max_size {
            Self::merge_digests(vec![digest])
        } else {
            digest
        }
    }

    #[inline]
    #[must_use]
    /// Return the arithmetic mean, or `None` when the digest is empty.
    ///
    /// If the stored sum overflows, this uses a weighted mean of the centroids
    /// and buffered values. That fallback is approximate and takes linear time
    /// in the number of retained centroids and pending values.
    pub fn mean(&self) -> Option<f64> {
        if self.count > 0.0 {
            if self.sum.is_finite() {
                Some(self.sum / self.count)
            } else {
                let mut average = Centroid { mean: 0.0, weight: 0.0 };
                for centroid in &self.centroids {
                    average.merge(centroid.mean(), centroid.weight());
                }
                for value in &self.buffer {
                    average.merge(*value, 1.0);
                }
                Some(average.mean())
            }
        } else {
            None
        }
    }

    #[inline]
    /// Return the sum of all inserted values.
    ///
    /// This ordinary `f64` accumulator may overflow to infinity or NaN even
    /// when every inserted value is finite.
    #[must_use]
    pub fn sum(&self) -> f64 {
        self.sum
    }

    #[inline]
    /// Return the number of inserted values as an `f64`.
    ///
    /// Integer counts are represented exactly up to 2^53.
    #[must_use]
    pub fn count(&self) -> f64 {
        self.count
    }

    #[inline]
    /// Return the greatest inserted value, or `None` when empty.
    #[must_use]
    pub fn max(&self) -> Option<f64> {
        self.max
    }

    #[inline]
    /// Return the least inserted value, or `None` when empty.
    #[must_use]
    pub fn min(&self) -> Option<f64> {
        self.min
    }

    #[inline]
    #[must_use]
    /// Return whether no values have been inserted.
    pub fn is_empty(&self) -> bool {
        self.count == 0.0
    }

    #[inline]
    /// Return the configured compression size.
    #[must_use]
    pub fn max_size(&self) -> usize {
        self.max_size
    }

    #[inline]
    #[must_use]
    /// Return the compressed centroids in ascending mean order.
    ///
    /// Call [`TDigest::flush`] first after mutable ingestion.
    pub fn centroids(&self) -> &[Centroid] {
        debug_assert!(self.buffer.is_empty(), "flush buffered values before reading centroids");
        &self.centroids
    }
}

impl Default for TDigest {
    fn default() -> Self {
        Self::new_with_size(100)
    }
}

impl Extend<f64> for TDigest {
    fn extend<T: IntoIterator<Item = f64>>(&mut self, iter: T) {
        self.extend_values(iter);
    }
}

impl FromIterator<f64> for TDigest {
    fn from_iter<T: IntoIterator<Item = f64>>(iter: T) -> Self {
        let mut digest = TDigest::default();
        digest.extend_values(iter);
        digest.flush();
        digest
    }
}

impl TDigest {
    // The quadratic scale function: the first `k` of `d` buckets may reach up to
    // quantile `2 (k/d)²` below the median and `1 - 2 (1 - k/d)²` above it. It
    // maps `[0, d]` monotonically onto `[0, 1]` and is flat at both ends, which
    // keeps the buckets at the tails small (Lean: `kToQ_mono`, `kToQ_symm`).
    fn k_to_q(k: f64, d: f64) -> f64 {
        let k_div_d = k / d;
        if k_div_d >= 0.5 {
            let base = 1.0 - k_div_d;
            1.0 - 2.0 * base * base
        } else {
            2.0 * k_div_d * k_div_d
        }
    }

    fn weight_limit(k: f64, max_size: usize, count: f64) -> f64 {
        if k >= max_size as f64 {
            // The final bucket must absorb the remaining weight even when
            // count and accumulated centroid weights differ by roundoff. This
            // alone bounds a compression pass by `max_size` centroids, whatever
            // the weights and `count` (Lean: `compress_length_le`).
            f64::INFINITY
        } else {
            Self::k_to_q(k, max_size as f64) * count
        }
    }

    /// Insert one value into this digest.
    ///
    /// Values are buffered and compressed automatically. Call [`TDigest::flush`]
    /// before estimating quantiles or reading centroids.
    ///
    /// ```
    /// use tdigest::TDigest;
    ///
    /// let mut digest = TDigest::new_with_size(100);
    /// digest.push(1.0);
    /// digest.push(2.0);
    /// digest.flush();
    /// assert_eq!(digest.estimate_quantile(0.5), Some(1.5));
    /// ```
    pub fn push(&mut self, value: f64) {
        debug_assert!(value.is_finite(), "input values must be finite");
        self.count += 1.0;
        self.sum += value;
        self.min = Some(self.min.map_or(value, |current| current.min(value)));
        self.max = Some(self.max.map_or(value, |current| current.max(value)));
        if self.buffer.capacity() == 0 {
            self.buffer.reserve(BUFFER_FACTOR.saturating_mul(self.max_size));
        }
        self.buffer.push(value);

        // A full buffer is compressed at once, so it never holds more than
        // `5 * max_size - 1` values between calls (Lean: `bounded_push`).
        if self.buffer.len() >= BUFFER_FACTOR.saturating_mul(self.max_size).max(1) {
            self.flush();
        }
    }

    /// Insert several values using the mutable buffered ingestion path.
    pub fn extend_values(&mut self, values: impl IntoIterator<Item = f64>) {
        for value in values {
            self.push(value);
        }
    }

    /// Compress pending buffered values into this digest's centroids.
    ///
    /// This is a no-op when the buffer is empty.
    pub fn flush(&mut self) {
        if self.buffer.is_empty() {
            return;
        }

        let mut buffer = mem::take(&mut self.buffer);
        buffer.sort_unstable_by(f64::total_cmp);
        let mut result = self.compress_sorted(&buffer, self.count, self.min, self.max, self.sum);
        buffer.clear();
        result.buffer = buffer;
        *self = result;
    }

    /// Merge unsorted values into a new digest, sorting them internally.
    ///
    /// ```
    /// use tdigest::TDigest;
    ///
    /// let digest = TDigest::default().merge_unsorted(vec![3.0, 1.0, 2.0]);
    /// assert_eq!(digest.estimate_quantile(0.5), Some(2.0));
    /// ```
    #[must_use]
    pub fn merge_unsorted(&self, unsorted_values: Vec<f64>) -> TDigest {
        debug_assert!(self.buffer.is_empty(), "flush buffered values before immutable merges");
        debug_assert!(
            unsorted_values.iter().all(|value| value.is_finite()),
            "input values must be finite"
        );
        let mut sorted_values = unsorted_values;
        sorted_values.sort_unstable_by(f64::total_cmp);
        self.merge_sorted(sorted_values)
    }

    /// Merge ascending values into a new digest.
    ///
    /// ```
    /// use tdigest::TDigest;
    ///
    /// let digest = TDigest::default().merge_sorted(vec![1.0, 2.0, 3.0]);
    /// assert_eq!(digest.count(), 3.0);
    /// ```
    #[must_use]
    pub fn merge_sorted(&self, sorted_values: Vec<f64>) -> TDigest {
        debug_assert!(self.buffer.is_empty(), "flush buffered values before immutable merges");
        debug_assert!(
            sorted_values.iter().all(|value| value.is_finite()),
            "input values must be finite"
        );
        if sorted_values.is_empty() {
            return self.clone();
        }

        let maybe_min = *sorted_values.first().unwrap();
        let maybe_max = *sorted_values.last().unwrap();
        let (min, max) = if self.count() > 0.0 {
            (
                Some(self.min.unwrap().min(maybe_min)),
                Some(self.max.unwrap().max(maybe_max)),
            )
        } else {
            (Some(maybe_min), Some(maybe_max))
        };

        self.compress_sorted(
            &sorted_values,
            self.count() + sorted_values.len() as f64,
            min,
            max,
            self.sum + sorted_values.iter().sum::<f64>(),
        )
    }

    // Merge the ascending `sorted_values`, as weight-one centroids, into the
    // existing centroids and compress the combined stream in one greedy pass:
    // a neighbour is absorbed while the running weight stays within the current
    // bucket limit. Each emitted centroid is the weighted mean of a contiguous
    // run of the stream, so the pass conserves the total weight and the first
    // moment and keeps every mean within the input range (Lean:
    // `compress_conserves`, `compress_means`, `inv_compressSorted`).
    fn compress_sorted(
        &self,
        sorted_values: &[f64],
        count: f64,
        min: Option<f64>,
        max: Option<f64>,
        sum: f64,
    ) -> TDigest {
        let mut result = TDigest::new_with_size(self.max_size());
        result.count = count;
        result.min = min;
        result.max = max;

        let capacity = self
            .max_size
            .min(self.centroids.len().saturating_add(sorted_values.len()));
        let mut compressed: Vec<Centroid> = Vec::with_capacity(capacity);

        let mut k_limit: f64 = 1.0;
        let mut q_limit_times_count: f64 = Self::weight_limit(k_limit, self.max_size, result.count);
        k_limit += 1.0;

        let mut iter_centroids = self.centroids.iter().peekable();
        let mut iter_sorted_values = sorted_values.iter().peekable();

        // Two-way merge: an existing centroid goes first only if its mean is
        // strictly smaller than the next value.
        let mut curr: Centroid = if let Some(c) = iter_centroids.peek() {
            let curr = **iter_sorted_values.peek().unwrap();
            if c.mean() < curr {
                *iter_centroids.next().unwrap()
            } else {
                Centroid::new(*iter_sorted_values.next().unwrap(), 1.0)
            }
        } else {
            Centroid::new(*iter_sorted_values.next().unwrap(), 1.0)
        };

        let mut weight_so_far: f64 = curr.weight();

        while iter_centroids.peek().is_some() || iter_sorted_values.peek().is_some() {
            let next: Centroid = if let Some(c) = iter_centroids.peek() {
                if iter_sorted_values.peek().is_none() || c.mean() < **iter_sorted_values.peek().unwrap() {
                    *iter_centroids.next().unwrap()
                } else {
                    Centroid::new(*iter_sorted_values.next().unwrap(), 1.0)
                }
            } else {
                Centroid::new(*iter_sorted_values.next().unwrap(), 1.0)
            };

            weight_so_far += next.weight();

            if weight_so_far <= q_limit_times_count {
                curr.merge(next.mean(), next.weight());
            } else {
                compressed.push(curr);
                q_limit_times_count = Self::weight_limit(k_limit, self.max_size, result.count);
                k_limit += 1.0;
                curr = next;
            }
        }

        compressed.push(curr);
        // In exact arithmetic the means are already non-decreasing, so this
        // sort only orders equal means by weight (Lean: `compress_sorted`,
        // `sortCentroids_means`); in floating point it also repairs means that
        // rounding moved below their predecessor.
        compressed.sort();

        result.centroids = compressed;
        result.sum = sum;
        result
    }

    /// Merge several digests into one.
    ///
    /// The result uses the largest `max_size` among the inputs. With no inputs,
    /// this returns a digest with the default size of 100.
    ///
    /// ```
    /// use tdigest::TDigest;
    ///
    /// let left = TDigest::default().merge_sorted(vec![1.0, 2.0]);
    /// let right = TDigest::default().merge_sorted(vec![3.0, 4.0]);
    /// let merged = TDigest::merge_digests(vec![left, right]);
    /// assert_eq!(merged.count(), 4.0);
    /// ```
    #[must_use]
    pub fn merge_digests(digests: Vec<TDigest>) -> TDigest {
        debug_assert!(
            digests.iter().all(|digest| digest.buffer.is_empty()),
            "flush buffered values before merging digests"
        );
        let max_size = digests.iter().map(TDigest::max_size).max().unwrap_or(100);
        let n_centroids: usize = digests.iter().map(|d| d.centroids.len()).sum();
        if n_centroids == 0 {
            return TDigest::new_with_size(max_size);
        }

        let mut centroids: Vec<Centroid> = Vec::with_capacity(n_centroids);

        let mut count: f64 = 0.0;
        let mut sum: f64 = 0.0;
        let mut min: Option<f64> = None;
        let mut max: Option<f64> = None;

        for digest in digests.into_iter() {
            let curr_count: f64 = digest.count();
            if curr_count > 0.0 {
                min = Some(match min {
                    Some(v) => v.min(digest.min.unwrap()),
                    None => digest.min.unwrap(),
                });
                max = Some(match max {
                    Some(v) => v.max(digest.max.unwrap()),
                    None => digest.max.unwrap(),
                });
                count += curr_count;
                sum += digest.sum();
                for centroid in digest.centroids {
                    centroids.push(centroid);
                }
            }
        }

        // The same greedy pass as `compress_sorted`, over the centroids of all
        // inputs: whatever their sizes and however the samples were split, the
        // result keeps at most `max_size` centroids that conserve the total
        // weight and the mean (Lean: `inv_mergeDigests`, `bounded_mergeDigests`).
        centroids.sort();

        let mut result = TDigest::new_with_size(max_size);
        let compressed_capacity = max_size.min(n_centroids);
        let mut compressed: Vec<Centroid> = Vec::with_capacity(compressed_capacity);

        let mut k_limit: f64 = 1.0;
        let mut q_limit_times_count: f64 = Self::weight_limit(k_limit, max_size, count);
        k_limit += 1.0;

        let mut iter_centroids = centroids.iter_mut();
        let mut curr = iter_centroids.next().unwrap();
        let mut weight_so_far: f64 = curr.weight();
        for centroid in iter_centroids {
            weight_so_far += centroid.weight();

            if weight_so_far <= q_limit_times_count {
                curr.merge(centroid.mean(), centroid.weight());
            } else {
                compressed.push(*curr);
                q_limit_times_count = Self::weight_limit(k_limit, max_size, count);
                k_limit += 1.0;
                curr = centroid;
            }
        }

        compressed.push(*curr);
        debug_assert!(compressed.len() <= compressed_capacity);
        compressed.sort();

        result.count = count;
        result.sum = sum;
        result.min = min;
        result.max = max;
        result.centroids = compressed;
        result
    }

    /// Estimate the value at quantile `q` (0.0 to 1.0).
    /// Returns `None` if the digest is empty. Values at or below zero return the
    /// minimum; values at or above one return the maximum.
    ///
    /// Every centroid stands for samples spread over an interval of ranks as
    /// wide as its weight. The estimate reconstructs how they are spread: on
    /// each interval a monotone curve whose average is the centroid's mean (a
    /// parabola, or a curve that is flat at one end and quadratic at the other
    /// when the mean lies close to one end), between values at the interval
    /// boundaries that a monotone cubic through the means provides. The
    /// minimum and maximum are single samples at the ends of the rank range. A
    /// centroid of a single sample is placed at the centre of its interval, so
    /// a digest of single samples interpolates linearly between them.
    ///
    /// The result lies between [`TDigest::min`] and [`TDigest::max`] and is
    /// non-decreasing in `q`, exactly, also in floating point.
    ///
    /// ```
    /// use tdigest::TDigest;
    ///
    /// let digest = TDigest::default().merge_sorted(vec![1.0, 2.0, 3.0]);
    /// assert_eq!(digest.estimate_quantile(0.5), Some(2.0));
    /// ```
    #[must_use]
    pub fn estimate_quantile(&self, q: f64) -> Option<f64> {
        debug_assert!(
            self.buffer.is_empty(),
            "flush buffered values before estimating quantiles"
        );
        debug_assert!(!q.is_nan(), "quantile must not be NaN");
        if self.centroids.is_empty() {
            return None;
        }
        if q <= 0.0 {
            return self.min;
        }
        if q >= 1.0 {
            return self.max;
        }

        let rank: f64 = q * self.count;

        // Find the centroid whose rank interval contains `rank`, and where the
        // interval starts, by subtracting weights from `count`. The same loop
        // for every `q`, which `quantiles` repeats, gives every rank interval
        // one start, so that the estimate is monotone in floating point too
        // (Lean: `scan_spec`, `estimateQuantile_spec`, `estimateQuantile_mono`).
        let mut pos = 0;
        let mut weight_before = self.count;
        for (k, centroid) in self.centroids.iter().enumerate().rev() {
            weight_before -= centroid.weight();
            if rank >= weight_before {
                pos = k;
                break;
            }
        }

        let (lower, upper) = self.boundaries_of(pos);
        Some(self.interpolate_quantile(pos, rank, weight_before, lower, upper))
    }

    /// Estimate several quantiles with one pass over the centroids.
    ///
    /// Quantiles do not need to be sorted. Each result is exactly what
    /// [`TDigest::estimate_quantile`] returns for the same quantile.
    ///
    /// ```
    /// use tdigest::TDigest;
    ///
    /// let digest = TDigest::default().merge_sorted(vec![1.0, 2.0, 3.0]);
    /// assert_eq!(digest.quantiles(&[0.0, 0.5, 1.0]), vec![Some(1.0), Some(2.0), Some(3.0)]);
    /// ```
    #[must_use]
    pub fn quantiles(&self, qs: &[f64]) -> Vec<Option<f64>> {
        debug_assert!(
            self.buffer.is_empty(),
            "flush buffered values before estimating quantiles"
        );
        debug_assert!(qs.iter().all(|q| !q.is_nan()), "quantiles must not contain NaN");
        if self.centroids.is_empty() {
            return vec![None; qs.len()];
        }
        if qs.len() <= 1 {
            return qs.iter().map(|q| self.estimate_quantile(*q)).collect();
        }

        // The starts of the rank intervals, computed exactly as in
        // `estimate_quantile`, and every boundary value once, from every secant
        // and every slope of the monotone cubic computed once.
        let len = self.centroids.len();
        let mut starts = vec![0.0; len];
        let mut weight_before = self.count;
        for (k, centroid) in self.centroids.iter().enumerate().rev() {
            weight_before -= centroid.weight();
            starts[k] = weight_before;
        }
        let secants: Vec<(f64, f64)> = (0..=len).map(|j| self.secant(j)).collect();
        let slopes: Vec<f64> = (0..=len)
            .map(|j| {
                if j == 0 {
                    0.0
                } else {
                    slope_between(secants[j - 1], secants[j])
                }
            })
            .collect();
        let mut boundaries = Vec::with_capacity(len + 1);
        boundaries.push(self.min.unwrap());
        boundaries.extend((1..len).map(|i| self.inner_boundary(i, || (slopes[i], slopes[i + 1]))));
        boundaries.push(self.max.unwrap());

        // The binary search finds the centroid the scalar loop finds (Lean:
        // `quantiles_eq_map`).
        qs.iter()
            .map(|q| {
                if *q <= 0.0 {
                    return self.min;
                }
                if *q >= 1.0 {
                    return self.max;
                }

                let rank = *q * self.count;
                let pos = starts.partition_point(|start| *start <= rank).saturating_sub(1);
                Some(self.interpolate_quantile(pos, rank, starts[pos], boundaries[pos], boundaries[pos + 1]))
            })
            .collect()
    }

    // Knot `j` of the monotone cubic that provides the boundary values: the
    // minimum at rank zero (`j == 0`), the mean of centroid `j - 1` at the centre
    // of its rank interval, and the maximum at `count` (`j == len + 1`). Returns
    // the value and the weight of the knot's centroid, zero at the two ends.
    fn knot(&self, j: usize) -> (f64, f64) {
        if j == 0 {
            (self.min.unwrap(), 0.0)
        } else if j <= self.centroids.len() {
            let centroid = &self.centroids[j - 1];
            (centroid.mean(), centroid.weight())
        } else {
            (self.max.unwrap(), 0.0)
        }
    }

    // The slope between knots `j` and `j + 1`, and the distance between them:
    // half of each knot's weight. Weights are added before halving, so that
    // subnormal weights do not vanish.
    fn secant(&self, j: usize) -> (f64, f64) {
        let (left, left_weight) = self.knot(j);
        let (right, right_weight) = self.knot(j + 1);
        let spacing = (left_weight + right_weight) / 2.0;
        ((right - left) / spacing, spacing)
    }

    // The value at the boundary between centroids `i - 1` and `i`, for
    // `0 < i < len`: the cubic Hermite polynomial between their centres, with the
    // slopes of the monotone cubic at their knots `i` and `i + 1` (computed only
    // when needed), or the straight line between the two means if either
    // centroid is a single sample. Clamping to the two means makes the boundary
    // values non-decreasing from `min` to `max` (Lean: `boundary`,
    // `boundary_mono`).
    fn inner_boundary(&self, i: usize, slopes: impl FnOnce() -> (f64, f64)) -> f64 {
        let left = &self.centroids[i - 1];
        let right = &self.centroids[i];
        let total = left.weight() + right.weight();
        let t = left.weight() / total;
        let value = if left.weight() <= 1.0 || right.weight() <= 1.0 {
            interpolate(left.mean(), right.mean(), t)
        } else {
            let (left_slope, right_slope) = slopes();
            let s = 1.0 - t;
            left.mean()
                + (right.mean() - left.mean()) * (t * t * (3.0 - 2.0 * t))
                + total / 2.0 * (t * s * s * left_slope - t * t * s * right_slope)
        };
        clamp_to(value, left.mean(), right.mean())
    }

    // The boundary values at either end of centroid `pos`'s rank interval:
    // `min` before the first centroid, `max` after the last one, and between
    // centroids `inner_boundary`. The two share the secants between knots `pos`
    // and `pos + 2` and the slope at knot `pos + 1`, which are computed once.
    fn boundaries_of(&self, pos: usize) -> (f64, f64) {
        let len = self.centroids.len();
        let left = self.secant(pos);
        let right = self.secant(pos + 1);
        let middle = slope_between(left, right);
        let lower = if pos == 0 {
            self.min.unwrap()
        } else {
            self.inner_boundary(pos, || (slope_between(self.secant(pos - 1), left), middle))
        };
        let upper = if pos + 1 == len {
            self.max.unwrap()
        } else {
            self.inner_boundary(pos + 1, || (middle, slope_between(right, self.secant(pos + 2))))
        };
        (lower, upper)
    }

    // The estimate at `rank` in the rank interval of centroid `pos`, which starts
    // at `weight_before` and has the boundary values `lower` and `upper`. It is
    // non-decreasing in `rank` and stays within `[lower, upper]` (Lean:
    // `interpolateQuantile_mono`, `interpolateQuantile_mem`), in floating point
    // too: every step is a non-decreasing function of the previous one, and
    // `interpolate` is non-decreasing in its fraction when `lower < upper`.
    #[inline]
    fn interpolate_quantile(&self, pos: usize, rank: f64, weight_before: f64, lower: f64, upper: f64) -> f64 {
        if lower < upper {
            let centroid = &self.centroids[pos];
            let position = clamp_to((rank - weight_before) / centroid.weight(), 0.0, 1.0);
            let mean_at = clamp_to(fraction_between(centroid.mean(), lower, upper), 0.0, 1.0);
            let fraction = clamp_to(
                profile(
                    centroid.weight() <= 1.0,
                    pos == 0,
                    pos + 1 == self.centroids.len(),
                    mean_at,
                    position,
                ),
                0.0,
                1.0,
            );
            clamp_to(interpolate(lower, upper, fraction), lower, upper)
        } else {
            lower
        }
    }

    /// Estimate the rank (CDF) of `value` by interpolating centroid midpoints.
    ///
    /// Returns `None` if the digest is empty. Values at or below the minimum
    /// return zero; values at or above the maximum return one. For a constant
    /// digest, the rank is one at the constant value. This is a smooth estimate,
    /// rather than an exact count of samples at repeated values. The result
    /// lies in `[0, 1]` and is non-decreasing in `value` up to floating-point
    /// rounding.
    ///
    /// ```
    /// use tdigest::TDigest;
    ///
    /// let digest = TDigest::default().merge_sorted((1..=100).map(f64::from).collect());
    /// let median_rank = digest.estimate_rank(50.0).unwrap();
    /// assert!((median_rank - 0.5).abs() < 0.05);
    /// ```
    #[must_use]
    pub fn estimate_rank(&self, value: f64) -> Option<f64> {
        debug_assert!(self.buffer.is_empty(), "flush buffered values before estimating ranks");
        debug_assert!(!value.is_nan(), "value must not be NaN");
        if self.centroids.is_empty() {
            return None;
        }

        let min = self.min.unwrap();
        let max = self.max.unwrap();
        if min == max {
            return Some(if value >= max { 1.0 } else { 0.0 });
        }
        if value <= min {
            return Some(0.0);
        }
        if value >= max {
            return Some(1.0);
        }

        let first = &self.centroids[0];
        if value < first.mean() {
            let width = first.mean() - min;
            let rank = if width > 0.0 {
                fraction_between(value, min, first.mean()) * first.weight() / 2.0
            } else {
                0.0
            };
            return Some((rank / self.count).clamp(0.0, 1.0));
        }

        // Interpolate in value space between the centres of neighbouring
        // centroids. A value reaches the pair `(i, i + 1)` only if it exceeds
        // mean `i`, so the rank never decreases, equal means included (Lean:
        // `estimateRank_mono`).
        let mut weight_before = 0.0;
        for pair in self.centroids.windows(2) {
            let left = &pair[0];
            let right = &pair[1];
            let left_rank = weight_before + left.weight() / 2.0;
            let right_rank = weight_before + left.weight() + right.weight() / 2.0;
            if value <= right.mean() {
                let width = right.mean() - left.mean();
                let rank = if width > 0.0 {
                    left_rank + fraction_between(value, left.mean(), right.mean()) * (right_rank - left_rank)
                } else {
                    right_rank
                };
                return Some((rank / self.count).clamp(0.0, 1.0));
            }
            weight_before += left.weight();
        }

        let last = self.centroids.last().unwrap();
        let last_rank = self.count - last.weight() / 2.0;
        let width = max - last.mean();
        let rank = if width > 0.0 {
            last_rank + fraction_between(value, last.mean(), max) * (self.count - last_rank)
        } else {
            self.count
        };
        Some((rank / self.count).clamp(0.0, 1.0))
    }

    /// Estimate the mean of values between quantiles `lo` and `hi`.
    ///
    /// Quantiles are clamped to `[0.0, 1.0]`. Returns `None` if the digest is
    /// empty, either bound is NaN, or the resulting interval is empty. Up to
    /// floating-point rounding, the result lies between [`TDigest::min`] and
    /// [`TDigest::max`], and over `[0.0, 1.0]` it is the mean of all values.
    ///
    /// ```
    /// use tdigest::TDigest;
    ///
    /// let digest = TDigest::default().merge_sorted((1..=100).map(f64::from).collect());
    /// assert!((digest.trimmed_mean(0.1, 0.9).unwrap() - 50.5).abs() < 1.0);
    /// ```
    #[must_use]
    pub fn trimmed_mean(&self, lo: f64, hi: f64) -> Option<f64> {
        debug_assert!(
            self.buffer.is_empty(),
            "flush buffered values before estimating trimmed means"
        );
        if self.centroids.is_empty() || lo.is_nan() || hi.is_nan() || lo >= hi {
            return None;
        }

        let lower = lo.clamp(0.0, 1.0) * self.count;
        let upper = hi.clamp(0.0, 1.0) * self.count;
        if lower >= upper {
            return None;
        }

        let mut cumulative = 0.0;
        let mut average = Centroid { mean: 0.0, weight: 0.0 };
        for centroid in &self.centroids {
            let start = cumulative;
            let end = start + centroid.weight();
            let overlap = end.min(upper) - start.max(lower);
            if overlap > 0.0 {
                average.merge(centroid.mean(), overlap);
            }
            cumulative = end;
            if cumulative >= upper {
                break;
            }
        }

        if average.weight() > 0.0 {
            Some(average.mean())
        } else {
            None
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn assert_relative_error(digest: &TDigest, q: f64, expected: f64, max_error: f64) {
        let estimate = digest.estimate_quantile(q).unwrap();
        let relative_error = (expected - estimate).abs() / expected.abs();
        assert!(
            relative_error < max_error,
            "q={q}, expected={expected}, estimate={estimate}, relative_error={relative_error}"
        );
    }

    #[test]
    fn test_centroid_addition_regression() {
        //https://github.com/MnO2/t-digest/pull/1

        let vals = vec![1.0, 1.0, 1.0, 2.0, 1.0, 1.0];
        let mut t = TDigest::new_with_size(10);

        for v in vals {
            t = t.merge_unsorted(vec![v]);
        }

        let ans = t.estimate_quantile(0.5).unwrap();
        let expected: f64 = 1.0;
        let percentage: f64 = (expected - ans).abs() / expected;
        assert!(percentage < 0.01);

        let ans = t.estimate_quantile(0.95).unwrap();
        let expected: f64 = 2.0;
        let percentage: f64 = (expected - ans).abs() / expected;
        assert!(percentage < 0.01);
    }

    #[test]
    fn test_merge_sorted_against_uniform_distro() {
        let values: Vec<f64> = (1..=1_000_000).map(f64::from).collect();
        let digest = TDigest::new_with_size(100).merge_sorted(values);

        assert_eq!(digest.estimate_quantile(0.0), Some(1.0));
        assert_relative_error(&digest, 0.01, 10_000.0, 0.002);
        assert_relative_error(&digest, 0.5, 500_000.0, 0.0003);
        assert_relative_error(&digest, 0.99, 990_000.0, 0.0001);
        assert_eq!(digest.estimate_quantile(1.0), Some(1_000_000.0));
    }

    #[test]
    fn test_merge_unsorted_against_uniform_distro() {
        let values: Vec<f64> = (1..=1_000_000).map(f64::from).collect();
        let digest = TDigest::new_with_size(100).merge_unsorted(values);

        assert_eq!(digest.estimate_quantile(0.0), Some(1.0));
        assert_relative_error(&digest, 0.01, 10_000.0, 0.002);
        assert_relative_error(&digest, 0.5, 500_000.0, 0.0003);
        assert_relative_error(&digest, 0.99, 990_000.0, 0.0001);
        assert_eq!(digest.estimate_quantile(1.0), Some(1_000_000.0));
    }

    #[test]
    fn test_merge_sorted_against_skewed_distro() {
        let mut values: Vec<f64> = (1..=600_000).map(f64::from).collect();
        values.resize(1_000_000, 1_000_000.0);

        let digest = TDigest::new_with_size(100).merge_sorted(values);
        assert_relative_error(&digest, 0.01, 10_000.0, 0.002);
        assert_relative_error(&digest, 0.5, 500_000.0, 0.0003);
        assert_eq!(digest.estimate_quantile(0.99), Some(1_000_000.0));
    }

    #[test]
    fn test_merge_unsorted_against_skewed_distro() {
        let mut values: Vec<f64> = (1..=600_000).map(f64::from).collect();
        values.resize(1_000_000, 1_000_000.0);

        let digest = TDigest::new_with_size(100).merge_unsorted(values);
        assert_relative_error(&digest, 0.01, 10_000.0, 0.002);
        assert_relative_error(&digest, 0.5, 500_000.0, 0.0003);
        assert_eq!(digest.estimate_quantile(0.99), Some(1_000_000.0));
    }

    #[test]
    fn test_merge_digests() {
        let mut digests: Vec<TDigest> = Vec::new();

        for _ in 1..=100 {
            let t = TDigest::new_with_size(100);
            let values: Vec<f64> = (1..=1_000).map(f64::from).collect();
            let t = t.merge_sorted(values);
            digests.push(t)
        }

        let t = TDigest::merge_digests(digests);

        assert_eq!(t.estimate_quantile(1.0), Some(1_000.0));
        assert_relative_error(&t, 0.99, 990.0, 0.001);

        let ans = t.estimate_quantile(0.01).unwrap();
        let expected: f64 = 10.0;

        let percentage: f64 = (expected - ans).abs() / expected;
        assert!(percentage < 0.2);

        assert_eq!(t.estimate_quantile(0.0), Some(1.0));
        assert_relative_error(&t, 0.5, 500.0, 0.003);
    }

    #[test]
    fn test_merge_digests_matches_merge_sorted() {
        // Regression test for k_limit off-by-one in merge_digests.
        // The bug caused the first centroid bucket to absorb more weight
        // than intended because k_limit was not incremented after the
        // initial q_limit_times_count computation.
        let mut digests: Vec<TDigest> = Vec::new();
        let all_values: Vec<f64> = (1..=10_000).map(f64::from).collect();

        // Build 10 small digests
        for chunk in all_values.chunks(1000) {
            let t = TDigest::new_with_size(100);
            let t = t.merge_sorted(chunk.to_vec());
            digests.push(t);
        }

        let merged = TDigest::merge_digests(digests);

        // Build one big digest from all values
        let single = TDigest::new_with_size(100);
        let single = single.merge_sorted(all_values);

        // Compare the weight of the first centroid. The off-by-one bug
        // causes merge_digests to use k_limit=1 twice, so its first
        // bucket absorbs more weight than merge_sorted's first bucket.
        let merged_first_weight = merged.centroids().first().unwrap().weight();
        let single_first_weight = single.centroids().first().unwrap().weight();

        let weight_ratio = merged_first_weight / single_first_weight;
        assert!(
            weight_ratio < 1.5,
            "First centroid weight divergence too high: merge_digests={}, merge_sorted={}, ratio={:.2}",
            merged_first_weight,
            single_first_weight,
            weight_ratio
        );

        // Also verify quantile estimates are close
        for q in &[0.1, 0.25, 0.5, 0.75, 0.9, 0.99] {
            let merged_est = merged.estimate_quantile(*q).unwrap();
            let single_est = single.estimate_quantile(*q).unwrap();
            let pct = (merged_est - single_est).abs() / single_est;
            assert!(
                pct < 0.05,
                "Quantile {} divergence too high: merge_digests={}, merge_sorted={}, diff={:.2}%",
                q,
                merged_est,
                single_est,
                pct * 100.0
            );
        }
    }

    #[test]
    fn test_empty_digest() {
        let t = TDigest::new_with_size(100);
        assert!(t.is_empty());
        assert_eq!(t.count(), 0.0);
        assert_eq!(t.sum(), 0.0);
        assert_eq!(t.min(), None);
        assert_eq!(t.max(), None);
        assert_eq!(t.mean(), None);
        assert_eq!(t.estimate_quantile(0.5), None);
        assert_eq!(t.centroids().len(), 0);
    }

    #[test]
    fn test_single_value() {
        let t = TDigest::new_with_size(100);
        let t = t.merge_sorted(vec![42.0]);
        assert!(!t.is_empty());
        assert_eq!(t.count(), 1.0);
        assert_eq!(t.min(), Some(42.0));
        assert_eq!(t.max(), Some(42.0));
        assert_eq!(t.mean(), Some(42.0));
        assert_eq!(t.estimate_quantile(0.0), Some(42.0));
        assert_eq!(t.estimate_quantile(0.5), Some(42.0));
        assert_eq!(t.estimate_quantile(1.0), Some(42.0));
    }

    #[test]
    fn test_negative_values() {
        let t = TDigest::new_with_size(100);
        let values: Vec<f64> = (-500..=500).map(f64::from).collect();
        let t = t.merge_sorted(values);

        assert_eq!(t.min(), Some(-500.0));
        assert_eq!(t.max(), Some(500.0));

        let median = t.estimate_quantile(0.5).unwrap();
        assert!((median - 0.0).abs() < 10.0, "Median should be near 0, got {}", median);
    }

    #[test]
    fn test_quantile_monotonicity() {
        let t = TDigest::new_with_size(100);
        let values: Vec<f64> = (1..=10_000).map(f64::from).collect();
        let t = t.merge_sorted(values);

        let quantiles = [0.0, 0.1, 0.25, 0.5, 0.75, 0.9, 1.0];
        let estimates: Vec<f64> = quantiles.iter().map(|q| t.estimate_quantile(*q).unwrap()).collect();

        for i in 1..estimates.len() {
            assert!(
                estimates[i] >= estimates[i - 1],
                "Quantile estimates not monotonic: q={} -> {}, q={} -> {}",
                quantiles[i - 1],
                estimates[i - 1],
                quantiles[i],
                estimates[i]
            );
        }
    }

    #[test]
    fn test_bulk_quantiles_match_individual_queries() {
        let digest = TDigest::new_with_size(100).merge_sorted((1..=100_000).map(f64::from).collect());
        let qs = [1.0, 0.001, 0.5, 0.999, 0.0];
        let expected: Vec<Option<f64>> = qs.iter().map(|q| digest.estimate_quantile(*q)).collect();
        assert_eq!(digest.quantiles(&qs), expected);

        let empty = TDigest::default();
        assert_eq!(empty.quantiles(&qs), vec![None; qs.len()]);
    }

    #[cfg(debug_assertions)]
    #[test]
    #[should_panic(expected = "non-empty digest must have min and max")]
    fn test_new_panics_on_missing_min_max() {
        let centroids = vec![Centroid::new(1.0, 1.0)];
        let _ = TDigest::new(centroids, 1.0, 1.0, None, None, 100);
    }

    #[test]
    fn test_merge_digests_empty_preserves_max_size() {
        let digests: Vec<TDigest> = vec![TDigest::new_with_size(200), TDigest::new_with_size(200)];
        let result = TDigest::merge_digests(digests);
        assert_eq!(result.max_size(), 200);
    }

    #[cfg(debug_assertions)]
    #[test]
    #[should_panic(expected = "input values must be finite")]
    fn test_merge_unsorted_rejects_nan_in_debug_builds() {
        let _ = TDigest::default().merge_unsorted(vec![1.0, f64::NAN]);
    }

    #[cfg(debug_assertions)]
    #[test]
    #[should_panic(expected = "input values must be finite")]
    fn test_merge_sorted_rejects_infinity_in_debug_builds() {
        let _ = TDigest::default().merge_sorted(vec![1.0, f64::INFINITY]);
    }

    #[test]
    fn test_estimate_rank_uniform_and_round_trip() {
        let values: Vec<f64> = (1..=1_000_000).map(f64::from).collect();
        let digest = TDigest::new_with_size(100).merge_sorted(values);
        assert!((digest.estimate_rank(500_000.0).unwrap() - 0.5).abs() < 0.01);
        assert_eq!(digest.estimate_rank(1.0), Some(0.0));
        assert_eq!(digest.estimate_rank(1_000_000.0), Some(1.0));

        for q in [0.01, 0.25, 0.5, 0.75, 0.99] {
            let value = digest.estimate_quantile(q).unwrap();
            let rank = digest.estimate_rank(value).unwrap();
            assert!((rank - q).abs() < 0.03, "q={q}, rank={rank}");
        }
    }

    #[test]
    fn test_estimate_rank_single_value() {
        let digest = TDigest::default().merge_sorted(vec![42.0]);
        assert_eq!(digest.estimate_rank(41.0), Some(0.0));
        assert_eq!(digest.estimate_rank(42.0), Some(1.0));
        assert_eq!(digest.estimate_rank(43.0), Some(1.0));
        assert_eq!(TDigest::default().estimate_rank(42.0), None);
    }

    #[test]
    fn test_trimmed_mean() {
        let values: Vec<f64> = (1..=100_000).map(f64::from).collect();
        let digest = TDigest::new_with_size(100).merge_sorted(values);
        let exact = 50_000.5;
        let trimmed = digest.trimmed_mean(0.1, 0.9).unwrap();
        assert!((trimmed - exact).abs() / exact < 0.01);
        assert!((digest.trimmed_mean(0.0, 1.0).unwrap() - digest.mean().unwrap()).abs() < 1e-9);
        assert_eq!(digest.trimmed_mean(0.5, 0.5), None);
        assert_eq!(TDigest::default().trimmed_mean(0.0, 1.0), None);
    }

    #[test]
    fn test_merge_digests_uses_largest_max_size() {
        let small = TDigest::new_with_size(100).merge_sorted((1..=1_000).map(f64::from).collect());
        let large = TDigest::new_with_size(500).merge_sorted((1_001..=2_000).map(f64::from).collect());
        let merged = TDigest::merge_digests(vec![small, large]);
        assert_eq!(merged.max_size(), 500);
        assert!(merged.centroids().len() <= 500);
    }

    #[test]
    fn test_push_uniform_values() {
        let mut digest = TDigest::new_with_size(100);
        for value in 1..=1_000_000 {
            digest.push(f64::from(value));
        }
        digest.flush();

        for (q, expected) in [(0.01, 10_000.0), (0.5, 500_000.0), (0.99, 990_000.0)] {
            let estimate = digest.estimate_quantile(q).unwrap();
            assert!(
                (estimate - expected).abs() / expected < 0.02,
                "q={q}, expected={expected}, estimate={estimate}"
            );
        }
    }

    #[test]
    fn test_push_matches_batch_ingestion() {
        let values: Vec<f64> = (1..=100_000).map(f64::from).collect();
        let batch = TDigest::new_with_size(100).merge_sorted(values.clone());
        let mut streamed = TDigest::new_with_size(100);
        streamed.extend_values(values);
        streamed.flush();

        for q in [0.01, 0.5, 0.99] {
            let expected = batch.estimate_quantile(q).unwrap();
            let estimate = streamed.estimate_quantile(q).unwrap();
            assert!((estimate - expected).abs() / expected < 0.01);
        }
    }

    #[test]
    fn test_push_buffer_boundary_and_eager_summaries() {
        let max_size = 10;
        let capacity = BUFFER_FACTOR * max_size;
        let mut digest = TDigest::new_with_size(max_size);
        for value in 1..=capacity {
            digest.push(value as f64);
            assert_eq!(digest.count(), value as f64);
            assert_eq!(digest.min(), Some(1.0));
            assert_eq!(digest.max(), Some(value as f64));
        }
        assert!(digest.buffer.is_empty());

        digest.push((capacity + 1) as f64);
        assert_eq!(digest.buffer.len(), 1);
        assert_eq!(digest.count(), (capacity + 1) as f64);
        assert_eq!(digest.min(), Some(1.0));
        assert_eq!(digest.max(), Some((capacity + 1) as f64));
    }

    #[test]
    fn test_mutable_collection_traits() {
        let mut extended = TDigest::default();
        extended.extend([1.0, 2.0, 3.0]);
        assert_eq!(extended.count(), 3.0);
        extended.flush();
        assert_eq!(extended.estimate_quantile(0.5), Some(2.0));

        let collected: TDigest = [1.0, 2.0, 3.0].into_iter().collect();
        assert_eq!(collected.count(), 3.0);
        assert_eq!(collected.estimate_quantile(0.5), Some(2.0));
    }

    #[test]
    fn test_unflushed_summary_queries() {
        let mut digest = TDigest::default();
        digest.extend_values([1.0, 2.0, 3.0, 4.0]);
        assert_eq!(digest.count(), 4.0);
        assert_eq!(digest.sum(), 10.0);
        assert_eq!(digest.mean(), Some(2.5));
        assert_eq!(digest.min(), Some(1.0));
        assert_eq!(digest.max(), Some(4.0));
        assert!(!digest.is_empty());
    }

    #[test]
    fn test_identical_values_have_exact_quantiles() {
        let digest = TDigest::new_with_size(100).merge_sorted(vec![42.0; 1_000]);
        for q in [0.0, 0.01, 0.5, 0.99, 1.0] {
            assert_eq!(digest.estimate_quantile(q), Some(42.0));
        }
    }

    #[test]
    fn test_small_max_sizes_are_bounded_and_monotonic() {
        let values: Vec<f64> = (1..=10_000).map(f64::from).collect();
        for max_size in [1, 2] {
            let digest = TDigest::new_with_size(max_size).merge_sorted(values.clone());
            let estimates: Vec<f64> = [0.0, 0.01, 0.5, 0.99, 1.0]
                .iter()
                .map(|q| digest.estimate_quantile(*q).unwrap())
                .collect();
            assert!(estimates.windows(2).all(|pair| pair[0] <= pair[1]));
            assert!(estimates
                .iter()
                .all(|estimate| *estimate >= 1.0 && *estimate <= 10_000.0));
        }
    }

    #[test]
    fn test_two_value_interpolation() {
        let digest = TDigest::new_with_size(100).merge_sorted(vec![1.0, 2.0]);
        assert_eq!(digest.estimate_quantile(0.25), Some(1.0));
        assert_eq!(digest.estimate_quantile(0.5), Some(1.5));
        assert_eq!(digest.estimate_quantile(0.75), Some(2.0));
    }

    #[test]
    fn test_large_finite_values_keep_quantiles_monotonic() {
        let values = vec![
            -2.8628752183724026e47,
            -1.7976929533361517e308,
            1.09617609205896e-309,
            -1.3683081283749273e304,
            0.0,
        ];
        let digest = TDigest::new_with_size(2).merge_unsorted(values);
        let estimates: Vec<f64> = [0.0, 0.5, 1.0]
            .iter()
            .map(|q| digest.estimate_quantile(*q).unwrap())
            .collect();
        assert!(estimates.iter().all(|estimate| estimate.is_finite()));
        assert!(estimates.windows(2).all(|pair| pair[0] <= pair[1]));
    }

    #[cfg(feature = "serde")]
    #[test]
    fn test_serde_round_trip() {
        let t = TDigest::new_with_size(100);
        let values: Vec<f64> = (1..=1_000).map(f64::from).collect();
        let t = t.merge_sorted(values);

        let serialized = serde_json::to_string(&t).unwrap();
        let deserialized: TDigest = serde_json::from_str(&serialized).unwrap();

        assert_eq!(t.count(), deserialized.count());
        assert_eq!(t.min(), deserialized.min());
        assert_eq!(t.max(), deserialized.max());
        assert_eq!(t.centroids().len(), deserialized.centroids().len());

        for q in &[0.1, 0.5, 0.9, 0.99] {
            assert_eq!(t.estimate_quantile(*q), deserialized.estimate_quantile(*q));
        }
    }

    #[cfg(feature = "serde")]
    #[test]
    fn test_serde_skips_pending_buffer() {
        let mut digest = TDigest::default();
        digest.extend_values([1.0, 2.0, 3.0]);
        let unflushed = serde_json::to_string(&digest).unwrap();
        assert!(!unflushed.contains("buffer"));

        digest.flush();
        let serialized = serde_json::to_string(&digest).unwrap();
        let deserialized: TDigest = serde_json::from_str(&serialized).unwrap();
        assert_eq!(digest, deserialized);
    }

    mod proptests {
        use super::*;
        use proptest::prelude::*;
        use std::format;

        fn finite_values() -> impl Strategy<Value = Vec<f64>> {
            prop::collection::vec(-1e9f64..1e9, 1..2000)
        }

        proptest! {
            #![proptest_config(ProptestConfig { cases: 64, .. ProptestConfig::default() })]

            #[test]
            fn quantile_estimates_are_monotonic(values in finite_values()) {
                let digest = TDigest::new_with_size(100).merge_unsorted(values);
                let quantiles = [0.0, 0.01, 0.1, 0.25, 0.5, 0.75, 0.9, 0.99, 1.0];
                let estimates: Vec<f64> = quantiles
                    .iter()
                    .map(|q| digest.estimate_quantile(*q).unwrap())
                    .collect();
                prop_assert!(estimates.windows(2).all(|pair| pair[0] <= pair[1]));
            }

            #[test]
            fn quantile_estimates_stay_within_bounds(values in finite_values()) {
                let digest = TDigest::new_with_size(100).merge_unsorted(values);
                let min = digest.min().unwrap();
                let max = digest.max().unwrap();
                for q in [0.0, 0.01, 0.5, 0.99, 1.0] {
                    let estimate = digest.estimate_quantile(q).unwrap();
                    prop_assert!(estimate >= min && estimate <= max);
                }
                prop_assert_eq!(digest.estimate_quantile(0.0), Some(min));
                prop_assert_eq!(digest.estimate_quantile(1.0), Some(max));
            }

            #[test]
            fn chunked_merges_conserve_count_and_sum(
                values in finite_values(),
                chunk_size in 1usize..128,
            ) {
                let expected_sum: f64 = values.iter().sum();
                let absolute_scale: f64 = values.iter().map(|value| value.abs()).sum::<f64>().max(1.0);
                let mut digest = TDigest::new_with_size(100);
                for chunk in values.chunks(chunk_size) {
                    digest = digest.merge_unsorted(chunk.to_vec());
                }
                prop_assert_eq!(digest.count(), values.len() as f64);
                prop_assert!((digest.sum() - expected_sum).abs() <= 1e-6 * absolute_scale);
            }

            #[test]
            fn merge_paths_have_similar_medians(
                values in finite_values(),
                chunk_size in 1usize..128,
            ) {
                let whole = TDigest::new_with_size(100).merge_unsorted(values.clone());
                let partials = values
                    .chunks(chunk_size)
                    .map(|chunk| TDigest::new_with_size(100).merge_unsorted(chunk.to_vec()))
                    .collect();
                let merged = TDigest::merge_digests(partials);
                let expected = whole.estimate_quantile(0.5).unwrap();
                let estimate = merged.estimate_quantile(0.5).unwrap();
                let range = whole.max().unwrap() - whole.min().unwrap();
                let scale = expected.abs().max(range * 0.1).max(1.0);
                prop_assert!((estimate - expected).abs() <= scale * 0.1);
            }

            #[test]
            fn rank_quantile_round_trip(
                values in finite_values(),
                q in 0.05f64..=0.95,
            ) {
                let digest = TDigest::new_with_size(100).merge_unsorted(values);
                prop_assume!(digest.count() >= 10.0 && digest.min() != digest.max());
                let estimate = digest.estimate_quantile(q).unwrap();
                let rank = digest.estimate_rank(estimate).unwrap();
                prop_assert!((rank - q).abs() <= 0.1);
            }

            #[cfg(feature = "serde")]
            #[test]
            fn serde_round_trip_preserves_estimates(values in finite_values()) {
                let digest = TDigest::new_with_size(100).merge_unsorted(values);
                let serialized = serde_json::to_string(&digest).unwrap();
                let restored: TDigest = serde_json::from_str(&serialized).unwrap();
                for q in [0.01, 0.5, 0.99] {
                    let expected = digest.estimate_quantile(q).unwrap();
                    let estimate = restored.estimate_quantile(q).unwrap();
                    prop_assert!((estimate - expected).abs() <= expected.abs().max(1.0) * 1e-12);
                }
            }
        }
    }
}
