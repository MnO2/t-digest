import TDigest.Mean

/-!
# Arbitrary operation sequences

`Reachable d xs` holds for every digest `d` obtainable from `TDigest::new_with_size` (or from a
valid `TDigest::new`) by **any** sequence of public operations that respects the documented
contracts: ascending input for `merge_sorted`, and flushed digests for the immutable merges. `xs`
is the ghost list of all samples ingested so far. (`Extend<f64>` and `extend_values` are
repeated `push`es; `FromIterator<f64>` is `extend_values` on the default digest followed by
`flush`; `Default` is `new_with_size(100)`.)

The headline theorems, for every reachable digest:

* `Reachable.bounded` — at most `max_size` centroids and a buffer below its flush threshold;
* `Reachable.stats` — `count`, `sum`, `min`, `max` are exactly those of the samples, also with
  values buffered, and `Reachable.mean` — `mean()` is their exact mean;
* `Reachable.inv` — once flushed, the full invariant `Inv`, and hence every query theorem:
  `reachable_quantile_mono`, `reachable_quantile_mem`, `reachable_quantiles`,
  `reachable_rank_mono`, `reachable_trimmedMean_full`, … below.
-/

namespace TDigest

open Digest

/-- Digests reachable through the public API, with the samples they have ingested. -/
inductive Reachable : Digest Rat → List Rat → Prop
  /-- `TDigest::new_with_size(n)` (and `Default`, with `n = 100`). -/
  | empty {n : Nat} (h : 0 < n) : Reachable (Digest.empty n) []
  /-- `TDigest::new(centroids, sum, count, max, min, n)` from a valid summary of `xs`. -/
  | new {cs : List (Centroid Rat)} {xs : List Rat} {sum count : Rat} {max min : Option Rat} {n : Nat}
      (h : 0 < n) (hs : Summarizes cs xs) (hc : count = xs.length) (hsum : sum = rsum xs)
      (he : Extrema min max xs) : Reachable (Digest.new cs sum count max min n) xs
  /-- `push(v)`. -/
  | push {d : Digest Rat} {xs : List Rat} (h : Reachable d xs) (v : Rat) : Reachable (d.push v) (xs ++ [v])
  /-- `flush()`. -/
  | flush {d : Digest Rat} {xs : List Rat} (h : Reachable d xs) : Reachable d.flush xs
  /-- `merge_sorted(values)` of a flushed digest, with ascending values. -/
  | mergeSorted {d : Digest Rat} {xs : List Rat} (h : Reachable d xs) (hb : d.buffer = []) {vs : List Rat}
      (hs : vs.Pairwise (· ≤ ·)) : Reachable (d.mergeSorted vs) (xs ++ vs)
  /-- `merge_unsorted(values)` of a flushed digest. -/
  | mergeUnsorted {d : Digest Rat} {xs : List Rat} (h : Reachable d xs) (hb : d.buffer = [])
      (vs : List Rat) : Reachable (d.mergeUnsorted vs) (xs ++ vs)
  /-- `TDigest::merge_digests(digests)` of flushed digests. -/
  | mergeDigests (ps : List (Digest Rat × List Rat)) (h : ∀ p ∈ ps, Reachable p.1 p.2)
      (hb : ∀ p ∈ ps, p.1.buffer = []) : Reachable (Digest.mergeDigests (ps.map Prod.fst)) (ps.map Prod.snd).flatten

theorem flush_of_buffer_nil {d : Digest Rat} (h : d.buffer = []) : d.flush = d := by
  unfold Digest.flush; split
  · rfl
  · rename_i hb; exact absurd h hb

theorem BufInv.inv {d : Digest Rat} {xs : List Rat} (hd : BufInv d xs) (hb : d.buffer = []) : Inv d xs :=
  flush_of_buffer_nil hb ▸ inv_flush hd

/-- **Every reachable digest satisfies the buffered invariant.** -/
theorem Reachable.bufInv {d : Digest Rat} {xs : List Rat} (h : Reachable d xs) : BufInv d xs := by
  induction h with
  | empty h => exact (inv_empty h).bufInv
  | new h hs hc hsum he => exact (inv_new h hs hc hsum he).bufInv
  | push _ v ih => exact bufInv_push ih v
  | flush _ ih => exact (inv_flush ih).bufInv
  | mergeSorted _ hb hs ih => exact (inv_mergeSorted (ih.inv hb) hs).bufInv
  | mergeUnsorted _ hb vs ih => exact (inv_mergeUnsorted (ih.inv hb) vs).bufInv
  | mergeDigests ps _ hb ih =>
    exact (inv_mergeDigests ps fun p hp => ((ih p hp).inv (hb p hp)).represents).bufInv

/-- **A flushed reachable digest satisfies the full invariant.** -/
theorem Reachable.inv {d : Digest Rat} {xs : List Rat} (h : Reachable d xs) (hb : d.buffer = []) : Inv d xs :=
  h.bufInv.inv hb

/-- Flushing any reachable digest yields one that satisfies the full invariant. -/
theorem Reachable.inv_flush {d : Digest Rat} {xs : List Rat} (h : Reachable d xs) : Inv d.flush xs :=
  TDigest.inv_flush h.bufInv

/-- **Bounded memory**: at most `max_size` centroids, and a buffer below its flush threshold. -/
theorem Reachable.bounded {d : Digest Rat} {xs : List Rat} (h : Reachable d xs) : Bounded d := by
  induction h with
  | empty h => exact bounded_empty h
  | new h => exact bounded_new _ _ _ _ _ h
  | push _ v ih => exact bounded_push ih v
  | flush _ ih => exact bounded_flush ih
  | mergeSorted _ _ _ ih => exact bounded_mergeSorted ih _
  | mergeUnsorted _ _ vs ih => exact bounded_mergeUnsorted ih vs
  | mergeDigests ps _ _ ih =>
    exact bounded_mergeDigests fun d hd => by
      obtain ⟨p, hp, rfl⟩ := List.mem_map.1 hd
      exact (ih p hp).maxSize_pos

/-- **Exact summary statistics**, buffered values included. -/
theorem Reachable.stats {d : Digest Rat} {xs : List Rat} (h : Reachable d xs) :
    d.count = xs.length ∧ d.sum = rsum xs ∧ Extrema d.min d.max xs :=
  ⟨h.bufInv.count_eq, h.bufInv.sum_eq, h.bufInv.extrema⟩

/-- **`mean()` is the exact mean of the samples**, buffered values included. -/
theorem Reachable.mean {d : Digest Rat} {xs : List Rat} (h : Reachable d xs) (hne : xs ≠ []) :
    d.mean = some (rsum xs / xs.length) :=
  h.bufInv.mean_eq hne

/-- The centroids conserve the number of samples and their sum (the first moment). -/
theorem Reachable.conserves {d : Digest Rat} {xs : List Rat} (h : Reachable d xs) (hb : d.buffer = []) :
    wsum d.centroids = xs.length ∧ msum d.centroids = rsum xs :=
  ⟨(h.inv hb).summarizes.weight_eq, (h.inv hb).summarizes.moment_eq⟩

/-! ## Queries on reachable digests -/

section
variable {d : Digest Rat} {xs : List Rat}

theorem reachable_quantile_mono (h : Reachable d xs) (hb : d.buffer = []) {q₁ q₂ v₁ v₂ : Rat} (hq : q₁ ≤ q₂)
    (h₁ : d.estimateQuantile q₁ = some v₁) (h₂ : d.estimateQuantile q₂ = some v₂) : v₁ ≤ v₂ :=
  estimateQuantile_mono (h.inv hb) hq h₁ h₂

theorem reachable_quantile_mem (h : Reachable d xs) (hb : d.buffer = []) {q v : Rat}
    (hv : d.estimateQuantile q = some v) : InHull v xs :=
  estimateQuantile_mem (h.inv hb) hv

theorem reachable_quantile_none (h : Reachable d xs) (hb : d.buffer = []) (q : Rat) :
    d.estimateQuantile q = none ↔ xs = [] :=
  estimateQuantile_eq_none_iff (h.inv hb) q

theorem reachable_quantile_nonpos (h : Reachable d xs) (hb : d.buffer = []) {q : Rat} (hq : q ≤ 0) :
    d.estimateQuantile q = d.min :=
  estimateQuantile_of_nonpos (h.inv hb) hq

theorem reachable_quantile_one_le (h : Reachable d xs) (hb : d.buffer = []) {q : Rat} (hq : 1 ≤ q) :
    d.estimateQuantile q = d.max :=
  estimateQuantile_of_one_le (h.inv hb) hq

theorem reachable_quantiles (h : Reachable d xs) (hb : d.buffer = []) (qs : List Rat) :
    d.quantiles qs = qs.map d.estimateQuantile :=
  quantiles_eq_map (h.inv hb) qs

theorem reachable_rank_mono (h : Reachable d xs) (hb : d.buffer = []) {v₁ v₂ r₁ r₂ : Rat} (hv : v₁ ≤ v₂)
    (h₁ : d.estimateRank v₁ = some r₁) (h₂ : d.estimateRank v₂ = some r₂) : r₁ ≤ r₂ :=
  estimateRank_mono (h.inv hb) hv h₁ h₂

theorem reachable_rank_mem {v r : Rat} (hr : d.estimateRank v = some r) : 0 ≤ r ∧ r ≤ 1 :=
  estimateRank_mem hr

theorem reachable_trimmedMean_mem (h : Reachable d xs) (hb : d.buffer = []) {a b m : Rat}
    (hm : d.trimmedMean a b = some m) : InHull m xs :=
  trimmedMean_mem (h.inv hb) hm

theorem reachable_trimmedMean_full (h : Reachable d xs) (hb : d.buffer = []) (hne : xs ≠ []) :
    d.trimmedMean 0 1 = d.mean :=
  (trimmedMean_full (h.inv hb) hne).trans (h.mean hne).symm

end

end TDigest
