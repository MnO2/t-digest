import TDigest.Scalar

/-!
# The executable model

A purely functional transcription of `src/lib.rs`, generic in the scalar type `α`. Every
definition names the Rust item it models and follows it statement by statement, including the
branches that only matter for floating-point overflow and rounding (`Centroid::merge`'s fallback,
`interpolate`'s sign test, `fraction_between`'s halving). In exact arithmetic those branches
agree with the plain formulas, which `TDigest/Arith.lean` proves.

Deliberate differences from the Rust code, none of which changes a result:

* `Vec` is `List`; sorting uses `List.mergeSort` with the same total order. Rust's sorts and
  `List.mergeSort` produce the same list, because elements that compare equal under
  `f64::total_cmp` are identical.
* The infinite weight limit of the last bucket (`f64::INFINITY`) is `none`; "below the limit" is
  then always true, as `x <= INFINITY` is in Rust for every non-NaN `x`.
* The bucket counter `k_limit` is a natural number instead of an `f64` that counts `1.0, 2.0, …`;
  both are exact below `2^53`.
* `slice::partition_point` is a linear scan instead of a binary search; both return the same
  index on a partitioned slice, which the starts of the rank intervals are for non-negative
  weights.
* `quantiles` computes every boundary value once before answering the queries; the model calls
  `boundary` for every query. Both are the same function of the digest.
* Rust panics (zero `max_size`, `unwrap` on `None`, out-of-range index, `clamp` with
  `min > max`) only on states that violate the invariants; the model returns a default value
  there instead. The theorems show these situations cannot arise from valid states.
* `compress_sorted` evaluates the same operations in another order. It accumulates `sumValues`
  inside its pass instead of in a separate one, and it folds long runs of weight-one values two
  buckets at a time: bucket limits depend only on weights, so while the running weight is an
  exact integer the boundaries follow from integer arithmetic, and two buckets' chains of
  `Centroid.merge` can run side by side. Each bucket still merges the same elements in the same
  order, and the sum adds the values in order from `-0.0`, so every result is the same, bit for
  bit; the differential test checks it.
-/

namespace TDigest

variable {α : Type} [Add α] [Sub α] [Mul α] [Div α] [Neg α] [LT α] [LE α] [DecidableLT α]
  [DecidableLE α] [BEq α] [OfNat α 0] [OfNat α 1] [OfNat α 2] [OfNat α 3] [OfNat α 6] [NatCast α]
  [F64Ops α]

/-- `struct Centroid { mean, weight }`. -/
structure Centroid (α : Type) where
  mean : α
  weight : α

/-! ## Numeric helpers -/

/-- `fn interpolate(left, right, fraction)`: `left + (right - left) * fraction`, arranged so that
finite endpoints near `±f64::MAX` neither overflow nor leave the interval through rounding. -/
def interpolate (left right fraction : α) : α :=
  if left == right then left
  else if F64Ops.isSignNegative left == F64Ops.isSignNegative right then
    left + (right - left) * fraction
  else
    left * (1 - fraction) + right * fraction

/-- `fn fraction_between(value, left, right)`: `(value - left) / (right - left)`, halving the
operands when the width overflows. -/
def fractionBetween (value left right : α) : α :=
  let width := right - left
  if F64Ops.isFinite width then (value - left) / width
  else (value / 2 - left / 2) / (right / 2 - left / 2)

/-- `f64::min` (for non-NaN arguments). -/
def fmin (a b : α) : α := if b < a then b else a

/-- `f64::max` (for non-NaN arguments). -/
def fmax (a b : α) : α := if a < b then b else a

/-- `f64::clamp(self, lo, hi)`. Rust panics unless `lo <= hi`. -/
def clamp (x lo hi : α) : α := if x < lo then lo else if hi < x then hi else x

/-- `clamp_to(value, lower, upper)`: `value` clamped to `[lower, upper]`, and `lower` if `value` is
NaN (every comparison with NaN is false, in Lean as in Rust). Never panics. -/
def clampTo (x lo hi : α) : α := if lo ≤ x then (if x ≤ hi then x else hi) else lo

/-- `profile(single, first, last, t, x)`: how a centroid's samples are spread over its rank
interval, as the fraction of the way from its lower to its upper boundary value at relative
position `x`; `t` is the position of the centroid's mean in the same terms. A single sample sits
at the centre; otherwise a parabola (mean in the middle third), or flat and then quadratic, or, in
the first and last centroid, a parabola that leaves the minimum or maximum as a single sample at
the end of the rank range. -/
def profile (single first last : Bool) (t x : α) : α :=
  if single then
    if x < 1 / 2 then (2 * x) * t else t + (1 - t) * (2 * x - 1)
  else if 3 * t < 1 then
    if last then (3 * t) * (x * x)
    else
      let start := 1 - 3 * t
      if x ≤ start then 0
      else
        let u := clampTo ((x - start) / (3 * t)) 0 1
        u * u
  else if 2 < 3 * t then
    if first then
      let s := 1 - x
      1 - (3 - 3 * t) * (s * s)
    else
      let stop := 3 - 3 * t
      if stop ≤ x then 1
      else
        let u := clampTo ((stop - x) / stop) 0 1
        1 - u * u
  else
    let a := 6 * t - 3
    if a ≤ 0 then x * clampTo (1 + a * (1 - x)) 0 1
    else 1 - (1 - x) * clampTo (1 - a * x) 0 1

/-- `values.iter().sum::<f64>()`, which folds from `-0.0`; `compress_sorted` accumulates it in this
order inside its pass. -/
def sumValues (values : List α) : α := values.foldl (· + ·) F64Ops.negZero

namespace Centroid

/-- `Centroid::merge(&mut self, mean, weight)`: absorb `weight` samples with the given mean. -/
def merge (c : Centroid α) (mean weight : α) : Centroid α :=
  let newWeight := c.weight + weight
  if c.mean == mean then ⟨c.mean, newWeight⟩
  else
    let addedFraction := weight / newWeight
    let combined := c.mean * (1 - addedFraction) + mean * addedFraction
    let outside := !F64Ops.isFinite combined || (decide (combined < c.mean) && decide (combined < mean))
      || (decide (c.mean < combined) && decide (mean < combined))
    ⟨if outside then interpolate c.mean mean addedFraction else combined, newWeight⟩

/-- `Centroid::add(&mut self, sum, weight) -> f64`: the updated centroid and the returned sum. -/
def add (c : Centroid α) (sum weight : α) : Centroid α × α :=
  if sum == 0 && weight == 0 then (c, c.weight * c.mean)
  else
    let newSum := sum + c.weight * c.mean
    let newWeight := c.weight + weight
    if decide (0 < weight) && F64Ops.isFinite (sum / weight) then (c.merge (sum / weight) weight, newSum)
    else (⟨newSum / newWeight, newWeight⟩, newSum)

end Centroid

/-! ## Sorting -/

/-- `impl Ord for Centroid` (`mean.total_cmp(..).then_with(|| weight.total_cmp(..))`), as a
"less than or equal" test. -/
def centroidLe (a b : Centroid α) : Bool :=
  if F64Ops.totalLe a.mean b.mean && F64Ops.totalLe b.mean a.mean then F64Ops.totalLe a.weight b.weight
  else F64Ops.totalLe a.mean b.mean

/-- `centroids.sort()`. -/
def sortCentroids (cs : List (Centroid α)) : List (Centroid α) := cs.mergeSort centroidLe

/-- `values.sort_unstable_by(f64::total_cmp)`. -/
def sortValues (values : List α) : List α := values.mergeSort F64Ops.totalLe

/-! ## Compression -/

/-- `TDigest::k_to_q(k, d)`: the quadratic scale function, `2 (k/d)²` below `d/2` and
`1 - 2 (1 - k/d)²` above. -/
def kToQ (k d : α) : α :=
  let kDivD := k / d
  if 1 / 2 ≤ kDivD then
    let base := 1 - kDivD
    1 - 2 * base * base
  else
    2 * kDivD * kDivD

/-- `TDigest::weight_limit(k, max_size, count)`; `none` stands for `f64::INFINITY`. -/
def weightLimit (k maxSize : Nat) (count : α) : Option α :=
  if maxSize ≤ k then none else some (kToQ (k : α) (maxSize : α) * count)

/-- `weight_so_far <= q_limit_times_count`. -/
def withinLimit (weight : α) : Option α → Bool
  | none => true
  | some limit => decide (weight ≤ limit)

/-- The greedy loop shared by `compress_sorted` and `merge_digests`: `curr` is the centroid being
built, `weightSoFar` the weight consumed so far, `limit` the current bucket limit, and `k` the
index of the next limit (`k_limit`). Returns the emitted centroids in order. -/
def compressFrom (maxSize : Nat) (count : α) :
    List (Centroid α) → Centroid α → α → Option α → Nat → List (Centroid α)
  | [], curr, _, _, _ => [curr]
  | next :: rest, curr, weightSoFar, limit, k =>
    let weightSoFar := weightSoFar + next.weight
    if withinLimit weightSoFar limit then
      compressFrom maxSize count rest (curr.merge next.mean next.weight) weightSoFar limit k
    else
      curr :: compressFrom maxSize count rest next weightSoFar (weightLimit k maxSize count) (k + 1)

/-- One compression pass over a stream of centroids: the first one starts the first bucket,
whose limit is `weight_limit(1, …)`. -/
def compress (maxSize : Nat) (count : α) : List (Centroid α) → List (Centroid α)
  | [] => []
  | first :: rest => compressFrom maxSize count rest first first.weight (weightLimit 1 maxSize count) 2

/-! ## The digest -/

/-- `struct TDigest`. -/
structure Digest (α : Type) where
  centroids : List (Centroid α)
  maxSize : Nat
  sum : α
  count : α
  max : Option α
  min : Option α
  buffer : List α

/-- `BUFFER_FACTOR.saturating_mul(max_size).max(1)`, the buffer length that triggers a flush. -/
def bufferCapacity (maxSize : Nat) : Nat := Nat.max (5 * maxSize) 1

namespace Digest

/-- `TDigest::new_with_size(max_size)`. Rust panics if `max_size == 0`. -/
def empty (maxSize : Nat) : Digest α :=
  { centroids := [], maxSize, sum := 0, count := 0, max := none, min := none, buffer := [] }

/-- `TDigest::compress_sorted`: merge the sorted `values`, as weight-one centroids, into the
existing centroids (a centroid goes first only if its mean is strictly smaller), compress, and
sort the result. -/
def compressSorted (d : Digest α) (values : List α) (count : α) (min max : Option α) (sum : α) :
    Digest α :=
  let stream := d.centroids.merge (values.map fun v => ⟨v, 1⟩) fun c x => decide (c.mean < x.mean)
  { centroids := sortCentroids (compress d.maxSize count stream), maxSize := d.maxSize, sum, count,
    max, min, buffer := [] }

/-- `TDigest::merge_sorted`. -/
def mergeSorted (d : Digest α) (values : List α) : Digest α :=
  match values with
  | [] => d
  | first :: rest =>
    let last := (first :: rest).getLast (List.cons_ne_nil _ _)
    let lo := if 0 < d.count then fmin (d.min.getD 0) first else first
    let hi := if 0 < d.count then fmax (d.max.getD 0) last else last
    d.compressSorted (first :: rest) (d.count + ((first :: rest).length : α)) (some lo) (some hi)
      (d.sum + sumValues (first :: rest))

/-- `TDigest::merge_unsorted`. -/
def mergeUnsorted (d : Digest α) (values : List α) : Digest α := d.mergeSorted (sortValues values)

/-- `TDigest::flush`. -/
def flush (d : Digest α) : Digest α :=
  match d.buffer with
  | [] => d
  | buffer => d.compressSorted (sortValues buffer) d.count d.min d.max d.sum

/-- The first part of `TDigest::push`: update the summary statistics and buffer the value. -/
def record (d : Digest α) (value : α) : Digest α :=
  { d with
    count := d.count + 1
    sum := d.sum + value
    min := some (match d.min with | none => value | some m => fmin m value)
    max := some (match d.max with | none => value | some m => fmax m value)
    buffer := d.buffer ++ [value] }

/-- `TDigest::push`: record the value, and flush when the buffer is full. -/
def push (d : Digest α) (value : α) : Digest α :=
  let d := d.record value
  if bufferCapacity d.maxSize ≤ d.buffer.length then d.flush else d

/-- `TDigest::extend_values`. -/
def extendValues (d : Digest α) (values : List α) : Digest α := values.foldl push d

/-- The accumulator of the loop over the inputs of `merge_digests`. -/
structure MergeAcc (α : Type) where
  centroids : List (Centroid α)
  count : α
  sum : α
  min : Option α
  max : Option α

/-- One iteration of that loop: digests with a positive count contribute their centroids and
statistics. -/
def mergeStep (acc : MergeAcc α) (d : Digest α) : MergeAcc α :=
  if 0 < d.count then
    { centroids := acc.centroids ++ d.centroids
      count := acc.count + d.count
      sum := acc.sum + d.sum
      min := some (match acc.min with | some v => fmin v (d.min.getD 0) | none => d.min.getD 0)
      max := some (match acc.max with | some v => fmax v (d.max.getD 0) | none => d.max.getD 0) }
  else acc

/-- The largest `max_size` of the inputs, or 100 for none. -/
def mergedMaxSize (ds : List (Digest α)) : Nat :=
  match ds with
  | [] => 100
  | _ => ds.foldl (fun m d => Nat.max m d.maxSize) 0

/-- `TDigest::merge_digests`. -/
def mergeDigests (ds : List (Digest α)) : Digest α :=
  let maxSize := mergedMaxSize ds
  if (ds.map fun d => d.centroids.length).sum = 0 then empty maxSize
  else
    let acc := ds.foldl mergeStep ⟨[], 0, 0, none, none⟩
    { centroids := sortCentroids (compress maxSize acc.count (sortCentroids acc.centroids)), maxSize,
      sum := acc.sum, count := acc.count, max := acc.max, min := acc.min, buffer := [] }

/-- `TDigest::new(centroids, sum, count, max, min, max_size)`: sort the centroids and recompress
them if there are more than `max_size`. -/
def new (centroids : List (Centroid α)) (sum count : α) (max min : Option α) (maxSize : Nat) :
    Digest α :=
  let d : Digest α :=
    { centroids := sortCentroids centroids, maxSize, sum, count, max, min, buffer := [] }
  if maxSize < d.centroids.length then mergeDigests [d] else d

/-! ## Queries -/

/-- The centroid at index `i` (`self.centroids[i]`). -/
def centroidAt (cs : List (Centroid α)) (i : Nat) : Centroid α := cs.getD i ⟨0, 0⟩

/-- The loop of `estimate_quantile`, over the centroids in reverse order: subtract weights from
the count until `rank >= t`. Returns the index found and the start `t` of its rank interval;
without a match, index `0` and the start of the first interval. -/
def scanRight (rank : α) : List (Centroid α) → Nat → α → Nat × α
  | [], _, t => (0, t)
  | c :: cs, k, t =>
    let t := t - c.weight
    if t ≤ rank then (k, t) else scanRight rank cs (k - 1) t

/-- `TDigest::knot(j)`: the value and the weight of knot `j` of the monotone cubic that provides
the boundary values: `min` for `j = 0`, the mean and weight of centroid `j - 1`, and `max` for
`j = len + 1`; the two ends have weight zero. -/
def knot (d : Digest α) (j : Nat) : α × α :=
  if j = 0 then (d.min.getD 0, 0)
  else if j ≤ d.centroids.length then
    let c := centroidAt d.centroids (j - 1)
    (c.mean, c.weight)
  else (d.max.getD 0, 0)

/-- `TDigest::secant(j)`: the slope between knots `j` and `j + 1`, and the distance between them,
half of each knot's weight. -/
def secant (d : Digest α) (j : Nat) : α × α :=
  let l := d.knot j
  let r := d.knot (j + 1)
  let spacing := (l.2 + r.2) / 2
  ((r.1 - l.1) / spacing, spacing)

/-- `TDigest::knot_slope(j)`: the slope of the monotone cubic at knot `j`, the weighted harmonic
mean of the slopes on either side (Fritsch and Butland), or zero. -/
def knotSlope (d : Digest α) (j : Nat) : α :=
  let l := d.secant (j - 1)
  let r := d.secant j
  if 0 < l.1 ∧ 0 < r.1 then
    let lw := 2 * r.2 + l.2
    let rw := r.2 + 2 * l.2
    (lw + rw) / (lw / l.1 + rw / r.1)
  else 0

/-- `TDigest::boundary(i)`: the value at the lower boundary of centroid `i`'s rank interval:
`min` for `i = 0`, `max` for `i = len`, and in between the cubic Hermite polynomial between the
centres of centroids `i - 1` and `i` (or the straight line, if either is a single sample),
clamped to their means. -/
def boundary (d : Digest α) (i : Nat) : α :=
  if i = 0 then d.min.getD 0
  else if i = d.centroids.length then d.max.getD 0
  else
    let l := centroidAt d.centroids (i - 1)
    let r := centroidAt d.centroids i
    let total := l.weight + r.weight
    let t := l.weight / total
    let value :=
      if l.weight ≤ 1 ∨ r.weight ≤ 1 then interpolate l.mean r.mean t
      else
        let s := 1 - t
        l.mean + (r.mean - l.mean) * (t * t * (3 - 2 * t))
          + total / 2 * (t * s * s * d.knotSlope i - t * t * s * d.knotSlope (i + 1))
    clampTo value l.mean r.mean

/-- `TDigest::interpolate_quantile(pos, rank, weight_before, lower, upper)`: the estimate at `rank`
in the rank interval of centroid `pos`, which starts at `weightBefore` and has the boundary
values `lower` and `upper`. -/
def interpolateQuantile (d : Digest α) (pos : Nat) (rank weightBefore lower upper : α) : α :=
  if lower < upper then
    let c := centroidAt d.centroids pos
    let position := clampTo ((rank - weightBefore) / c.weight) 0 1
    let meanAt := clampTo (fractionBetween c.mean lower upper) 0 1
    let fraction :=
      clampTo (profile (decide (c.weight ≤ 1)) (pos == 0) (pos + 1 == d.centroids.length) meanAt position) 0 1
    clampTo (interpolate lower upper fraction) lower upper
  else lower

/-- `TDigest::estimate_quantile(q)`. -/
def estimateQuantile (d : Digest α) (q : α) : Option α :=
  if d.centroids.isEmpty then none
  else if q ≤ 0 then d.min
  else if 1 ≤ q then d.max
  else
    let rank := q * d.count
    let r := scanRight rank d.centroids.reverse (d.centroids.length - 1) d.count
    some (d.interpolateQuantile r.1 rank r.2 (d.boundary r.1) (d.boundary (r.1 + 1)))

/-- The starts of the rank intervals, subtracting weights from `count` (`starts` in `quantiles`). -/
def rightStarts : List (Centroid α) → α → List α
  | [], _ => []
  | c :: cs, count =>
    let rest := rightStarts cs count
    (rest.headD count - c.weight) :: rest

/-- `slice::partition_point(pred)` as a linear scan: the length of the longest prefix whose
elements satisfy `pred`. -/
def partitionPoint (pred : α → Bool) : List α → Nat
  | [] => 0
  | x :: xs => if pred x then partitionPoint pred xs + 1 else 0

/-- `TDigest::quantiles(qs)`: one pass to build the starts, then a search per query. (Rust also
computes every boundary value once; they are the values `boundary` returns.) -/
def quantiles (d : Digest α) (qs : List α) : List (Option α) :=
  if d.centroids.isEmpty then qs.map fun _ => none
  else if qs.length ≤ 1 then qs.map d.estimateQuantile
  else
    let starts := rightStarts d.centroids d.count
    qs.map fun q =>
      if q ≤ 0 then d.min
      else if 1 ≤ q then d.max
      else
        let rank := q * d.count
        let pos := partitionPoint (fun s => decide (s ≤ rank)) starts - 1
        some (d.interpolateQuantile pos rank (starts.getD pos 0) (d.boundary pos) (d.boundary (pos + 1)))


/-- The loop of `estimate_rank` over `centroids.windows(2)`, then the segment after the last
centroid. Returns the rank before normalization. -/
def rankWalk (count max value : α) : α → List (Centroid α) → α
  | weightBefore, left :: right :: rest =>
    let leftRank := weightBefore + left.weight / 2
    let rightRank := weightBefore + left.weight + right.weight / 2
    if value ≤ right.mean then
      if 0 < right.mean - left.mean then
        leftRank + fractionBetween value left.mean right.mean * (rightRank - leftRank)
      else rightRank
    else rankWalk count max value (weightBefore + left.weight) (right :: rest)
  | _, [last] =>
    let lastRank := count - last.weight / 2
    if 0 < max - last.mean then lastRank + fractionBetween value last.mean max * (count - lastRank)
    else count
  | _, [] => count

/-- `TDigest::estimate_rank(value)`. -/
def estimateRank (d : Digest α) (value : α) : Option α :=
  match d.centroids with
  | [] => none
  | first :: rest =>
    let min := d.min.getD 0
    let max := d.max.getD 0
    if min == max then some (if max ≤ value then 1 else 0)
    else if value ≤ min then some 0
    else if max ≤ value then some 1
    else if value < first.mean then
      let rank := if 0 < first.mean - min then fractionBetween value min first.mean * first.weight / 2 else 0
      some (clamp (rank / d.count) 0 1)
    else some (clamp (rankWalk d.count max value 0 (first :: rest) / d.count) 0 1)

/-- The loop of `trimmed_mean`: weight each centroid's mean by its overlap with
`[lower, upper]` in rank space. -/
def trimLoop (lower upper : α) : List (Centroid α) → α → Centroid α → Centroid α
  | [], _, average => average
  | c :: cs, cumulative, average =>
    let start := cumulative
    let stop := start + c.weight
    let overlap := fmin stop upper - fmax start lower
    let average := if 0 < overlap then average.merge c.mean overlap else average
    if upper ≤ stop then average else trimLoop lower upper cs stop average

/-- `TDigest::trimmed_mean(lo, hi)`. -/
def trimmedMean (d : Digest α) (lo hi : α) : Option α :=
  if d.centroids.isEmpty || F64Ops.isNaN lo || F64Ops.isNaN hi || decide (hi ≤ lo) then none
  else
    let lower := clamp lo 0 1 * d.count
    let upper := clamp hi 0 1 * d.count
    if upper ≤ lower then none
    else
      let average := trimLoop lower upper d.centroids 0 ⟨0, 0⟩
      if 0 < average.weight then some average.mean else none

/-- `TDigest::mean()`: `sum / count`, or a weighted mean of the retained data if the sum is not
finite. -/
def mean (d : Digest α) : Option α :=
  if 0 < d.count then
    if F64Ops.isFinite d.sum then some (d.sum / d.count)
    else
      let average := d.centroids.foldl (fun (a : Centroid α) c => a.merge c.mean c.weight) ⟨0, 0⟩
      some (d.buffer.foldl (fun (a : Centroid α) v => a.merge v 1) average).mean
  else none

end Digest

end TDigest
