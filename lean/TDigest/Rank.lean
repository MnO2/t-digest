import TDigest.Quantile

/-!
# Rank estimation

`estimate_rank(value)` is the inverse construction of `estimate_quantile`: it interpolates
linearly in *value* space between the knots `(min, 0)`, `(mean i, centre i)` and `(max, count)`,
then divides by `count`. The results:

* `estimateRank_mem` — every rank lies in `[0, 1]`;
* `estimateRank_of_lt_min`, `estimateRank_of_max_le` — `0` below the least sample, `1` from the
  greatest sample on;
* `estimateRank_mono` — **the estimated CDF is monotone**, ties between centroid means included.

The proof walks the loop over `centroids.windows(2)` by induction: within a pair of neighbours the
rank is an increasing affine function of the value (a constant if their means are equal), it never
leaves the interval between the two centres, and the walk only moves on to the next pair for larger
values.
-/

namespace TDigest

open Digest

theorem frac_mem {v l r : Rat} (hlr : l < r) (h₁ : l ≤ v) (h₂ : v ≤ r) : 0 ≤ (v - l) / (r - l) ∧ (v - l) / (r - l) ≤ 1 :=
  ⟨div_nonneg' (by grind) (by grind), div_le_one' (by grind) (by grind)⟩

theorem frac_mono {v₁ v₂ l r : Rat} (hlr : l < r) (hv : v₁ ≤ v₂) : (v₁ - l) / (r - l) ≤ (v₂ - l) / (r - l) :=
  (le_div_iff' (by grind)).2 (by rw [Rat.div_mul_cancel (by grind)]; grind)

/-- `a + f * w` for `f ∈ [0, 1]` lies in `[a, a + w]`, and grows with `f`. -/
theorem affine_rank_mem {a w f : Rat} (hw : 0 ≤ w) (hf : 0 ≤ f ∧ f ≤ 1) : a ≤ a + f * w ∧ a + f * w ≤ a + w := by
  have h1 : 0 ≤ f * w := Rat.mul_nonneg hf.1 hw
  have h2 : 0 ≤ (1 - f) * w := Rat.mul_nonneg (by grind) hw
  constructor <;> grind

theorem affine_rank_mono {a w f₁ f₂ : Rat} (hw : 0 ≤ w) (hf : f₁ ≤ f₂) : a + f₁ * w ≤ a + f₂ * w := by
  have := Rat.mul_le_mul_of_nonneg_right hf hw
  grind

section Walk
variable (count max : Rat)

/-- The walk returns at least the centre of the centroid it starts at. -/
theorem rankWalk_ge : ∀ (cs : List (Centroid Rat)) (c : Centroid Rat) (B v : Rat), WeightsPos (c :: cs) →
    count = B + wsum (c :: cs) → c.mean ≤ v → B + c.weight / 2 ≤ rankWalk count max v B (c :: cs)
  | [], c, B, v, hw, hN, hv => by
    have hc := hw c (by simp)
    simp at hN
    simp only [rankWalk, fractionBetween_eq]
    split
    · rename_i hpos
      have hf := div_nonneg' (show 0 ≤ v - c.mean by grind) hpos
      have := Rat.mul_nonneg hf (show 0 ≤ count - (count - c.weight / 2) by grind)
      grind
    · grind
  | c' :: cs, c, B, v, hw, hN, hv => by
    have hc := hw c (by simp)
    have hc' := hw c' (by simp)
    simp only [rankWalk, fractionBetween_eq]
    split
    · split
      · rename_i _ hpos
        have hf := div_nonneg' (show 0 ≤ v - c.mean by grind) hpos
        have := Rat.mul_nonneg hf (show 0 ≤ B + c.weight + c'.weight / 2 - (B + c.weight / 2) by grind)
        grind
      · grind
    · rename_i hgt
      have := rankWalk_ge cs c' (B + c.weight) v (fun x hx => hw x (by simp_all)) (by simp at hN ⊢; grind)
        (Rat.le_of_lt (Rat.not_le.1 hgt))
      grind

/-- The walk is monotone in the value, from the mean it starts at to `max`. -/
theorem rankWalk_mono : ∀ (cs : List (Centroid Rat)) (c : Centroid Rat) (B v₁ v₂ : Rat), WeightsPos (c :: cs) →
    count = B + wsum (c :: cs) → c.mean ≤ v₁ → v₁ ≤ v₂ →
    rankWalk count max v₁ B (c :: cs) ≤ rankWalk count max v₂ B (c :: cs)
  | [], c, B, v₁, v₂, hw, _, h₁, h₁₂ => by
    have hc := hw c (by simp)
    simp only [rankWalk, fractionBetween_eq]
    split
    · exact affine_rank_mono (by grind) (frac_mono (by grind) h₁₂)
    · exact Rat.le_refl
  | c' :: cs, c, B, v₁, v₂, hw, hN, h₁, h₁₂ => by
    have hc := hw c (by simp)
    have hc' := hw c' (by simp)
    have hrest := fun v hv => rankWalk_ge count max cs c' (B + c.weight) v (fun x hx => hw x (by simp_all))
      (by simp at hN ⊢; grind) hv
    simp only [rankWalk, fractionBetween_eq]
    by_cases a₂ : v₂ ≤ c'.mean
    · have a₁ : v₁ ≤ c'.mean := Rat.le_trans h₁₂ a₂
      simp only [a₁, a₂, ↓reduceIte]
      split
      · exact affine_rank_mono (by grind) (frac_mono (by grind) h₁₂)
      · exact Rat.le_refl
    · by_cases a₁ : v₁ ≤ c'.mean
      · -- `v₁` is in this pair, `v₂` beyond it: compare both with the next centre.
        simp only [a₁, a₂, ↓reduceIte]
        have hge := hrest v₂ (Rat.le_of_lt (Rat.not_le.1 a₂))
        split
        · rename_i hpos
          have := (affine_rank_mem (a := B + c.weight / 2) (show 0 ≤ B + c.weight + c'.weight / 2 - (B + c.weight / 2) by grind)
            (frac_mem (by grind) h₁ a₁)).2
          rw [Rat.mul_comm] at this
          grind
        · grind
      · simp only [a₁, a₂, ↓reduceIte]
        exact rankWalk_mono cs c' (B + c.weight) v₁ v₂ (fun x hx => hw x (by simp_all)) (by simp at hN ⊢; grind)
          (Rat.le_of_lt (Rat.not_le.1 a₁)) h₁₂

end Walk

/-! ## `estimate_rank` -/

/-- The unnormalized rank of a value strictly between `min` and `max`. -/
def rawRank (d : Digest Rat) (lo : Rat) (first : Centroid Rat) (rest : List (Centroid Rat)) (hi v : Rat) : Rat :=
  if v < first.mean then
    (if 0 < first.mean - lo then fractionBetween v lo first.mean * first.weight / 2 else 0)
  else rankWalk d.count hi v 0 (first :: rest)

theorem estimateRank_eq_none_iff {d : Digest Rat} {xs : List Rat} (hd : Inv d xs) (v : Rat) :
    d.estimateRank v = none ↔ xs = [] := by
  constructor
  · intro h
    cases hc : d.centroids with
    | nil => exact hd.summarizes.eq_nil_iff.1 hc
    | cons first rest =>
      simp only [estimateRank, hc] at h
      split at h
      · simp at h
      · split at h
        · simp at h
        · split at h
          · simp at h
          · split at h <;> simp at h
  · intro hx
    simp [estimateRank, hd.summarizes.eq_nil_iff.2 hx]

/-- The branches of `estimate_rank` for a digest with centroids. -/
theorem estimateRank_cons {d : Digest Rat} {first : Centroid Rat} {rest : List (Centroid Rat)}
    (hc : d.centroids = first :: rest) (v : Rat) :
    d.estimateRank v =
      if (d.min.getD 0 == d.max.getD 0) = true then some (if d.max.getD 0 ≤ v then 1 else 0)
      else if v ≤ d.min.getD 0 then some 0
      else if d.max.getD 0 ≤ v then some 1
      else some (clamp (rawRank d (d.min.getD 0) first rest (d.max.getD 0) v / d.count) 0 1) := by
  simp only [estimateRank, hc, rawRank]
  split <;> (try split) <;> (try split) <;> (try split) <;> simp_all

/-- Every estimated rank lies in `[0, 1]` (for any digest). -/
theorem estimateRank_mem {d : Digest Rat} {v r : Rat} (h : d.estimateRank v = some r) : 0 ≤ r ∧ r ≤ 1 := by
  have h01 : (0 : Rat) ≤ 1 := by grind
  cases hc : d.centroids with
  | nil => simp [estimateRank, hc] at h
  | cons first rest =>
    rw [estimateRank_cons hc] at h
    split at h
    · cases h; split <;> grind
    split at h
    · cases h; grind
    split at h
    · cases h; grind
    · cases h; exact clamp_mem h01

theorem Ready.estimateRank_eq {d : Digest Rat} {lo hi : Rat} (hr : Ready d lo hi) {first : Centroid Rat}
    {rest : List (Centroid Rat)} (hc : d.centroids = first :: rest) (v : Rat) :
    d.estimateRank v =
      if lo = hi then some (if hi ≤ v then 1 else 0)
      else if v ≤ lo then some 0
      else if hi ≤ v then some 1
      else some (clamp (rawRank d lo first rest hi v / d.count) 0 1) := by
  rw [estimateRank_cons hc, hr.min_eq, hr.max_eq]
  simp only [Option.getD_some, beq_iff_eq]

/-- Values below the least sample have rank `0`. -/
theorem estimateRank_of_lt_min {d : Digest Rat} {xs : List Rat} (hd : Inv d xs) {lo v : Rat} (hlo : d.min = some lo)
    (hv : v < lo) : d.estimateRank v = some 0 := by
  have hne : xs ≠ [] := fun hx => by rw [(hd.extrema.eq_none hx).1] at hlo; simp at hlo
  obtain ⟨l, u, hr, -⟩ := hd.ready hne
  have e : l = lo := by have := hr.min_eq; rw [hlo] at this; exact (Option.some.inj this).symm
  cases hc : d.centroids with
  | nil => exact absurd hc hr.ne_nil
  | cons first rest =>
    rw [hr.estimateRank_eq hc]
    have hlu := hr.lo_le_hi
    by_cases h : l = u
    · have : ¬ u ≤ v := fun h' => by grind
      simp [h, this]
    · have : v ≤ l := by grind
      simp [h, this]

/-- Values at or above the greatest sample have rank `1`. -/
theorem estimateRank_of_max_le {d : Digest Rat} {xs : List Rat} (hd : Inv d xs) {hi v : Rat} (hhi : d.max = some hi)
    (hv : hi ≤ v) : d.estimateRank v = some 1 := by
  have hne : xs ≠ [] := fun hx => by rw [(hd.extrema.eq_none hx).2] at hhi; simp at hhi
  obtain ⟨l, u, hr, -⟩ := hd.ready hne
  have e : u = hi := by have := hr.max_eq; rw [hhi] at this; exact (Option.some.inj this).symm
  cases hc : d.centroids with
  | nil => exact absurd hc hr.ne_nil
  | cons first rest =>
    rw [hr.estimateRank_eq hc]
    have hlu := hr.lo_le_hi
    by_cases h : l = u
    · have : u ≤ v := by grind
      simp [h, this]
    · have h1 : ¬ v ≤ l := fun h' => by grind
      have h2 : u ≤ v := by grind
      simp [h, h1, h2]

theorem rawRank_mono {d : Digest Rat} {lo hi : Rat} (hr : Ready d lo hi) {first : Centroid Rat}
    {rest : List (Centroid Rat)} (hc : d.centroids = first :: rest) {v₁ v₂ : Rat} (h₁ : lo < v₁) (h₁₂ : v₁ ≤ v₂) :
    rawRank d lo first rest hi v₁ ≤ rawRank d lo first rest hi v₂ := by
  have hw : WeightsPos (first :: rest) := hc ▸ hr.weight_pos
  have hf := hw first (by simp)
  have hN : d.count = 0 + wsum (first :: rest) := by rw [hr.count_eq, hc]; grind
  have hwalk := fun v (hv : first.mean ≤ v) => rankWalk_ge d.count hi rest first 0 v hw hN hv
  simp only [rawRank, fractionBetween_eq]
  by_cases a₂ : v₂ < first.mean
  · have a₁ : v₁ < first.mean := by grind
    simp only [a₁, a₂, ↓reduceIte]
    split
    · have := Rat.mul_le_mul_of_nonneg_right (frac_mono (l := lo) (r := first.mean) (by grind) h₁₂)
        (Rat.le_of_lt hf)
      grind
    · exact Rat.le_refl
  · simp only [a₂, ↓reduceIte]
    by_cases a₁ : v₁ < first.mean
    · simp only [a₁, ↓reduceIte]
      have hge := hwalk v₂ (Rat.not_lt.1 a₂)
      split
      · rename_i hpos
        have := (frac_mem (by grind) (Rat.le_of_lt h₁) (Rat.le_of_lt a₁)).2
        have := Rat.mul_le_mul_of_nonneg_right this (Rat.le_of_lt hf)
        grind
      · grind
    · simp only [a₁, ↓reduceIte]
      exact rankWalk_mono d.count hi rest first 0 v₁ v₂ hw hN (Rat.not_lt.1 a₁) h₁₂

/-- **`estimate_rank` is monotone**: the estimated CDF never decreases. -/
theorem estimateRank_mono {d : Digest Rat} {xs : List Rat} (hd : Inv d xs) {v₁ v₂ r₁ r₂ : Rat} (hv : v₁ ≤ v₂)
    (h₁ : d.estimateRank v₁ = some r₁) (h₂ : d.estimateRank v₂ = some r₂) : r₁ ≤ r₂ := by
  have hne : xs ≠ [] := fun hx => by rw [(estimateRank_eq_none_iff hd v₁).2 hx] at h₁; simp at h₁
  obtain ⟨lo, hi, hr, -⟩ := hd.ready hne
  have m₁ := estimateRank_mem h₁
  have m₂ := estimateRank_mem h₂
  have hN := hr.count_pos
  cases hc : d.centroids with
  | nil => exact absurd hc hr.ne_nil
  | cons first rest =>
    rw [hr.estimateRank_eq hc] at h₁ h₂
    by_cases heq : lo = hi
    · simp only [heq, ↓reduceIte, Option.some.injEq] at h₁ h₂
      subst h₁; subst h₂
      split <;> split <;> grind
    simp only [heq, ↓reduceIte] at h₁ h₂
    -- Values at or below `min` and at or above `max` take the ends of `[0, 1]`.
    by_cases b₁ : v₁ ≤ lo
    · simp only [b₁, ↓reduceIte, Option.some.injEq] at h₁; subst h₁; exact m₂.1
    by_cases c₂ : hi ≤ v₂
    · have : ¬ v₂ ≤ lo := fun h => by grind
      simp only [this, c₂, ↓reduceIte, Option.some.injEq] at h₂; subst h₂; exact m₁.2
    have b₂ : ¬ v₂ ≤ lo := fun h => by grind
    have c₁ : ¬ hi ≤ v₁ := fun h => by grind
    simp only [b₁, b₂, c₁, c₂, ↓reduceIte, Option.some.injEq] at h₁ h₂
    subst h₁; subst h₂
    -- Strictly inside: both are `clamp (rawRank / count) 0 1`.
    have hmono := rawRank_mono hr hc (Rat.not_le.1 b₁) hv
    apply clamp_mono (by grind)
    exact (le_div_iff' hN).2 (by rw [Rat.div_mul_cancel (by grind)]; exact hmono)

end TDigest
