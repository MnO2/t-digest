import TDigest.Rank

/-!
# Means

* `BufInv.mean_eq` — `mean()` is the exact mean of the samples, also with values still buffered.
* `trimmedMean_mem` — every trimmed mean lies within the range of the samples.
* `trimmedMean_full` — the trimmed mean over `[0, 1]` is the exact mean of the samples: the
  centroids conserve the first moment, and the loop weights each centroid by its full weight.
-/

namespace TDigest

open Digest

theorem rsum_mem {xs : List Rat} {lo hi : Rat} (h : ∀ x ∈ xs, lo ≤ x ∧ x ≤ hi) :
    xs.length * lo ≤ rsum xs ∧ rsum xs ≤ xs.length * hi := by
  induction xs with
  | nil => simp
  | cons x xs ih =>
    have hx := h x (by simp)
    have := ih fun y hy => h y (by simp [hy])
    simp only [List.length_cons, Rat.natCast_add, rsum_cons]
    constructor <;> grind

/-- The mean of nonempty samples lies within their range. -/
theorem average_inHull {xs : List Rat} (hne : xs ≠ []) : InHull (rsum xs / xs.length) xs := by
  intro lo hi hb
  have hn : (0 : Rat) < xs.length := Rat.natCast_pos.2 (List.length_pos_iff.2 hne)
  have := rsum_mem hb
  constructor
  · exact (le_div_iff' hn).2 (by rw [Rat.mul_comm]; exact this.1)
  · exact (div_le_iff' hn).2 (by rw [Rat.mul_comm]; exact this.2)

/-- **`mean()` is the exact mean of the samples**, buffered ones included. -/
theorem BufInv.mean_eq {d : Digest Rat} {xs : List Rat} (hd : BufInv d xs) (hne : xs ≠ []) :
    d.mean = some (rsum xs / xs.length) := by
  have hn : (0 : Rat) < xs.length := Rat.natCast_pos.2 (List.length_pos_iff.2 hne)
  simp [Digest.mean, hd.count_eq, hd.sum_eq, hn]

theorem BufInv.mean_eq_none_iff {d : Digest Rat} {xs : List Rat} (hd : BufInv d xs) : d.mean = none ↔ xs = [] := by
  constructor
  · intro h
    by_cases hne : xs = []
    · exact hne
    · rw [hd.mean_eq hne] at h; simp at h
  · intro hx
    simp [Digest.mean, hd.count_eq, hx]

/-! ## `trimmed_mean` -/

theorem trimLoop_mem (lower upper lo hi : Rat) :
    ∀ (cs : List (Centroid Rat)) (cum : Rat) (avg : Centroid Rat), MeansIn lo hi cs → 0 ≤ avg.weight →
      (0 < avg.weight → lo ≤ avg.mean ∧ avg.mean ≤ hi) →
      0 ≤ (trimLoop lower upper cs cum avg).weight ∧
        (0 < (trimLoop lower upper cs cum avg).weight →
          lo ≤ (trimLoop lower upper cs cum avg).mean ∧ (trimLoop lower upper cs cum avg).mean ≤ hi)
  | [], _, _, _, h₁, h₂ => ⟨h₁, h₂⟩
  | c :: cs, cum, avg, hm, h₁, h₂ => by
    have hc := hm c (by simp)
    have hrest : MeansIn lo hi cs := fun x hx => hm x (by simp [hx])
    -- The accumulator after this centroid satisfies the invariant.
    have step : ∀ overlap : Rat,
        0 ≤ (if 0 < overlap then avg.merge c.mean overlap else avg).weight ∧
          (0 < (if 0 < overlap then avg.merge c.mean overlap else avg).weight →
            lo ≤ (if 0 < overlap then avg.merge c.mean overlap else avg).mean ∧
              (if 0 < overlap then avg.merge c.mean overlap else avg).mean ≤ hi) := by
      intro overlap
      split
      · rename_i hov
        refine ⟨by simp; grind, fun _ => ?_⟩
        by_cases h0 : avg.weight = 0
        · rw [Centroid.merge_mean, h0]
          have : overlap / (0 + overlap) = 1 := by grind
          rw [this]; grind
        · exact Centroid.merge_mean_mem avg h₁ hov (h₂ (by grind)) hc
      · exact ⟨h₁, h₂⟩
    simp only [trimLoop]
    split
    · exact step _
    · exact trimLoop_mem lower upper lo hi cs _ _ hrest (step _).1 (step _).2

/-- **Every trimmed mean lies within the range of the samples.** -/
theorem trimmedMean_mem {d : Digest Rat} {xs : List Rat} (hd : Inv d xs) {a b m : Rat}
    (h : d.trimmedMean a b = some m) : InHull m xs := by
  have hne : xs ≠ [] := by
    intro hx
    have : d.centroids = [] := hd.summarizes.eq_nil_iff.2 hx
    simp [trimmedMean, this] at h
  obtain ⟨lo, hi, hr, hl, hh, -⟩ := hd.ready hne
  have key := trimLoop_mem (clamp a 0 1 * d.count) (clamp b 0 1 * d.count) lo hi d.centroids 0 ⟨0, 0⟩
    hr.mean_mem (Rat.le_refl) (fun h => by simp at h)
  simp only [trimmedMean] at h
  split at h
  · simp at h
  · split at h
    · simp at h
    · split at h
      · rename_i hpos
        cases h
        have := key.2 hpos
        intro a' b' hab
        exact ⟨Rat.le_trans (hab lo hl).1 this.1, Rat.le_trans this.2 (hab hi hh).2⟩
      · simp at h

theorem wsum_eq_zero {cs : List (Centroid Rat)} (hw : WeightsPos cs) (h : wsum cs = 0) : cs = [] := by
  cases cs with
  | nil => rfl
  | cons c cs => have := wsum_pos hw (List.cons_ne_nil c cs); grind

/-- Over `[0, count]`, the loop absorbs every centroid with its full weight. -/
theorem trimLoop_full (N : Rat) :
    ∀ (cs : List (Centroid Rat)) (cum : Rat) (avg : Centroid Rat), WeightsPos cs → 0 ≤ cum →
      cum + wsum cs = N → avg.weight = cum →
      (trimLoop 0 N cs cum avg).weight = N ∧
        (trimLoop 0 N cs cum avg).weight * (trimLoop 0 N cs cum avg).mean = avg.weight * avg.mean + msum cs
  | [], cum, avg, _, _, hN, hw => by simp at hN; simp [trimLoop]; grind
  | c :: cs, cum, avg, hpos, h0, hN, hw => by
    have hc := hpos c (by simp)
    have hrest : WeightsPos cs := fun x hx => hpos x (by simp [hx])
    have hcs := before_nonneg hrest cs.length
    rw [before_length] at hcs
    simp only [wsum_cons] at hN
    have hmin : fmin (cum + c.weight) N = cum + c.weight := by unfold fmin; split <;> grind
    have hmax : fmax cum 0 = cum := by unfold fmax; split <;> grind
    have hov : fmin (cum + c.weight) N - fmax cum 0 = c.weight := by rw [hmin, hmax]; grind
    have hmerge : (avg.merge c.mean c.weight).weight = cum + c.weight := by simp [hw]
    have hmoment := Centroid.merge_moment avg c.mean c.weight (by grind)
    simp only [trimLoop, hov]
    have hpos' : (0 : Rat) < c.weight := hc
    simp only [hpos', ↓reduceIte]
    split
    · -- This was the last centroid.
      have : cs = [] := wsum_eq_zero hrest (by grind)
      subst this
      simp only [msum_cons, msum_nil]
      constructor <;> grind
    · have := trimLoop_full N cs (cum + c.weight) (avg.merge c.mean c.weight) hrest (by grind) (by grind) hmerge
      simp only [msum_cons]
      constructor
      · exact this.1
      · rw [this.2, hmoment]; grind

/-- **The trimmed mean over the whole range is the exact mean of the samples.** -/
theorem trimmedMean_full {d : Digest Rat} {xs : List Rat} (hd : Inv d xs) (hne : xs ≠ []) :
    d.trimmedMean 0 1 = some (rsum xs / xs.length) := by
  obtain ⟨lo, hi, hr, -⟩ := hd.ready hne
  have hN := hr.count_pos
  have hne' : d.centroids.isEmpty = false := by simp [hr.ne_nil]
  have h0 : clamp (0 : Rat) 0 1 = 0 := clamp_of_mem Rat.le_refl (by grind)
  have h1 : clamp (1 : Rat) 0 1 = 1 := clamp_of_mem (by grind) Rat.le_refl
  have hfull := trimLoop_full d.count d.centroids 0 ⟨0, 0⟩ hr.weight_pos Rat.le_refl
    (by rw [hr.count_eq]; grind) rfl
  have hnle : ¬ (1 : Rat) ≤ 0 := by grind
  simp only [trimmedMean, hne', isNaN_rat, Bool.or_false, hnle, decide_false, Bool.false_eq_true, ↓reduceIte, h0,
    h1]
  have hzero : (0 : Rat) * d.count = 0 := by grind
  have hone : (1 : Rat) * d.count = d.count := by grind
  rw [hzero, hone]
  have : ¬ d.count ≤ 0 := by grind
  simp only [this, ↓reduceIte]
  rw [hfull.1]
  simp only [hN, ↓reduceIte, Option.some.injEq]
  have hm := hfull.2
  rw [hfull.1, hd.summarizes.moment_eq] at hm
  simp only at hm
  have hc := hd.count_eq
  grind

end TDigest
