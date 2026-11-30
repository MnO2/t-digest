import TDigest.Knots

/-!
# Quantile estimation

Every centroid stands for samples spread over its *rank interval*, from `before i` to
`before (i + 1)`. `estimate_quantile(q)` finds the centroid whose interval contains the rank
`q · count` (`estimateQuantile_spec`) and evaluates `interpolate_quantile` there: a *profile*
of the centroid, a monotone function of the relative position in the interval, between the
*boundary values* at the two ends of the interval.

* `profile_mono`: every profile is non-decreasing on `[0, 1]`;
* `boundary_mem`, `boundary_mono`: the boundary values run from `min` to `max` without ever
  decreasing, because each one is clamped to the means of the two centroids it separates;
* `interpolateQuantile_mono`, `interpolateQuantile_mem`: within a centroid the estimate is
  non-decreasing in the rank and stays between the centroid's boundary values.

Hence the estimate is monotone in `q` (`estimateQuantile_mono`) and never leaves `[min, max]`
(`estimateQuantile_mem`), and `quantiles` returns exactly what `estimate_quantile` returns for
each argument (`quantiles_eq_map`).
-/

namespace TDigest

open Digest

/-! ## `clamp_to` -/

theorem clampTo_of_mem {x lo hi : Rat} (h1 : lo ≤ x) (h2 : x ≤ hi) : clampTo x lo hi = x := by
  simp [clampTo, h1, h2]

theorem clampTo_mem {x lo hi : Rat} (h : lo ≤ hi) : lo ≤ clampTo x lo hi ∧ clampTo x lo hi ≤ hi := by
  unfold clampTo; split <;> (try split) <;> grind

theorem clampTo_mono {x y lo hi : Rat} (h : lo ≤ hi) (hxy : x ≤ y) : clampTo x lo hi ≤ clampTo y lo hi := by
  unfold clampTo; split <;> split <;> (try split) <;> (try split) <;> grind

theorem clampTo_unit (x : Rat) : 0 ≤ clampTo x 0 1 ∧ clampTo x 0 1 ≤ 1 := clampTo_mem (by decide)

/-! ## Profiles -/

theorem mul_le_mul_nonneg {a b c d : Rat} (hab : a ≤ b) (hcd : c ≤ d) (ha : 0 ≤ a) (hc : 0 ≤ c) :
    a * c ≤ b * d :=
  Rat.le_trans (Rat.mul_le_mul_of_nonneg_left hcd ha)
    (Rat.mul_le_mul_of_nonneg_right hab (Rat.le_trans hc hcd))

theorem sq_le_sq' {a b : Rat} (ha : 0 ≤ a) (hab : a ≤ b) : a * a ≤ b * b := mul_le_mul_nonneg hab hab ha ha

/-- **Every profile is non-decreasing** on `[0, 1]`, for the mean anywhere in `[0, 1]`. -/
theorem profile_mono (single first last : Bool) {t x y : Rat} (ht₀ : 0 ≤ t) (ht₁ : t ≤ 1) (hx : 0 ≤ x)
    (hxy : x ≤ y) (hy : y ≤ 1) : profile single first last t x ≤ profile single first last t y := by
  unfold profile
  split
  · -- A single sample: straight lines to the centre and on to the upper boundary.
    split <;> split
    · exact Rat.mul_le_mul_of_nonneg_right (by grind) ht₀
    · have h1 : 2 * x * t ≤ 1 * t := Rat.mul_le_mul_of_nonneg_right (by grind) ht₀
      have h2 : 0 ≤ (1 - t) * (2 * y - 1) := Rat.mul_nonneg (by grind) (by grind)
      grind
    · grind
    · have := Rat.mul_le_mul_of_nonneg_left (show 2 * x - 1 ≤ 2 * y - 1 by grind) (show 0 ≤ 1 - t by grind)
      grind
  · split
    · split
      · exact Rat.mul_le_mul_of_nonneg_left (sq_le_sq' hx hxy) (by grind)
      · dsimp only
        split <;> split
        · exact Rat.le_refl
        · have := clampTo_unit ((y - (1 - 3 * t)) / (3 * t))
          exact Rat.mul_nonneg this.1 this.1
        · grind
        · have h3 : 0 < 3 * t := by grind
          have hq : (x - (1 - 3 * t)) / (3 * t) ≤ (y - (1 - 3 * t)) / (3 * t) :=
            (le_div_iff' h3).2 (by rw [Rat.div_mul_cancel (by grind)]; grind)
          exact sq_le_sq' (clampTo_unit _).1 (clampTo_mono (by decide) hq)
    · split
      · split
        · dsimp only
          have h1 : 0 ≤ 1 - y := by grind
          have := Rat.mul_le_mul_of_nonneg_left (sq_le_sq' h1 (show 1 - y ≤ 1 - x by grind))
            (show 0 ≤ 3 - 3 * t by grind)
          grind
        · dsimp only
          split <;> split
          · exact Rat.le_refl
          · grind
          · have := clampTo_unit ((3 - 3 * t - x) / (3 - 3 * t))
            have := Rat.mul_nonneg this.1 this.1
            grind
          · have h3 : 0 < 3 - 3 * t := by grind
            have hq : (3 - 3 * t - y) / (3 - 3 * t) ≤ (3 - 3 * t - x) / (3 - 3 * t) :=
              (le_div_iff' h3).2 (by rw [Rat.div_mul_cancel (by grind)]; grind)
            have := sq_le_sq' (clampTo_unit _).1 (clampTo_mono (by decide) hq)
            grind
      · dsimp only
        split
        · have h1 : 1 + (6 * t - 3) * (1 - x) ≤ 1 + (6 * t - 3) * (1 - y) := by
            have := Rat.mul_le_mul_of_nonneg_left (show x - y ≤ 0 by grind) (show 0 ≤ -(6 * t - 3) by grind)
            grind
          exact mul_le_mul_nonneg hxy (clampTo_mono (by decide) h1) hx (clampTo_unit _).1
        · have h1 : 1 - (6 * t - 3) * y ≤ 1 - (6 * t - 3) * x := by
            have := Rat.mul_le_mul_of_nonneg_left hxy (show 0 ≤ 6 * t - 3 by grind)
            grind
          have := mul_le_mul_nonneg (show 1 - y ≤ 1 - x by grind) (clampTo_mono (by decide) h1) (by grind)
            (clampTo_unit _).1
          grind

/-! ## Digests -/

/-- The facts about a nonempty valid digest that the query proofs use. -/
structure Ready (d : Digest Rat) (lo hi : Rat) : Prop where
  ne_nil : d.centroids ≠ []
  min_eq : d.min = some lo
  max_eq : d.max = some hi
  weight_pos : WeightsPos d.centroids
  sorted : SortedByMean d.centroids
  mean_mem : MeansIn lo hi d.centroids
  count_eq : d.count = wsum d.centroids

theorem Inv.ready {d : Digest Rat} {xs : List Rat} (h : Inv d xs) (hne : xs ≠ []) :
    ∃ lo hi, Ready d lo hi ∧ lo ∈ xs ∧ hi ∈ xs ∧ ∀ x ∈ xs, lo ≤ x ∧ x ≤ hi := by
  obtain ⟨lo, hi, hlo, hhi, hl, hh, hb⟩ := h.extrema.exists_some hne
  refine ⟨lo, hi, ⟨?_, hlo, hhi, h.summarizes.weight_pos, h.sorted, h.mean_mem hlo hhi, ?_⟩, hl, hh, hb⟩
  · exact fun hc => hne (h.summarizes.eq_nil_iff.1 hc)
  · rw [h.count_eq, h.summarizes.weight_eq]

section
variable {d : Digest Rat} {lo hi : Rat}

theorem Ready.lo_le_hi (hr : Ready d lo hi) : lo ≤ hi := by
  obtain ⟨c, hc⟩ := List.exists_mem_of_ne_nil _ hr.ne_nil
  exact Rat.le_trans (hr.mean_mem c hc).1 (hr.mean_mem c hc).2

theorem Ready.length_pos (hr : Ready d lo hi) : 0 < d.centroids.length :=
  List.length_pos_iff.2 hr.ne_nil

theorem Ready.weight_at (hr : Ready d lo hi) {i : Nat} (h : i < d.centroids.length) :
    0 < (centroidAt d.centroids i).weight :=
  hr.weight_pos _ (centroidAt_mem h)

theorem Ready.mean_at (hr : Ready d lo hi) {i : Nat} (h : i < d.centroids.length) :
    lo ≤ (centroidAt d.centroids i).mean ∧ (centroidAt d.centroids i).mean ≤ hi :=
  hr.mean_mem _ (centroidAt_mem h)

theorem Ready.mean_mono (hr : Ready d lo hi) {i j : Nat} (hij : i ≤ j) (hj : j < d.centroids.length) :
    (centroidAt d.centroids i).mean ≤ (centroidAt d.centroids j).mean := by
  rcases Nat.lt_or_eq_of_le hij with h | rfl
  · rw [centroidAt_eq (by omega), centroidAt_eq hj]
    exact List.pairwise_iff_getElem.1 hr.sorted i j (by omega) hj h
  · exact Rat.le_refl

theorem Ready.count_pos (hr : Ready d lo hi) : 0 < d.count := by
  rw [hr.count_eq]; exact wsum_pos hr.weight_pos hr.ne_nil

/-! ## Boundary values -/

theorem boundary_zero (hr : Ready d lo hi) : d.boundary 0 = lo := by
  simp [boundary, hr.min_eq]

theorem boundary_length (hr : Ready d lo hi) : d.boundary d.centroids.length = hi := by
  have : d.centroids.length ≠ 0 := Nat.pos_iff_ne_zero.1 hr.length_pos
  simp [boundary, this, hr.max_eq]

/-- **An interior boundary value lies between the means of the two centroids it separates.** -/
theorem boundary_mem (hr : Ready d lo hi) {i : Nat} (h₀ : 0 < i) (h₁ : i < d.centroids.length) :
    (centroidAt d.centroids (i - 1)).mean ≤ d.boundary i ∧ d.boundary i ≤ (centroidAt d.centroids i).mean := by
  have hne : i ≠ 0 := by omega
  have hne' : i ≠ d.centroids.length := by omega
  simp only [boundary, hne, hne', ↓reduceIte]
  exact clampTo_mem (hr.mean_mono (by omega) h₁)

/-- The boundary values on either side of a centroid enclose its mean. -/
theorem boundary_around (hr : Ready d lo hi) {i : Nat} (h : i < d.centroids.length) :
    d.boundary i ≤ (centroidAt d.centroids i).mean ∧ (centroidAt d.centroids i).mean ≤ d.boundary (i + 1) := by
  constructor
  · cases i with
    | zero => rw [boundary_zero hr]; exact (hr.mean_at h).1
    | succ k => exact (boundary_mem hr (by omega) h).2
  · by_cases hl : i + 1 = d.centroids.length
    · rw [hl, boundary_length hr]; exact (hr.mean_at h).2
    · have := (boundary_mem hr (i := i + 1) (by omega) (by omega)).1
      simpa using this

/-- **The boundary values never decrease.** -/
theorem boundary_mono (hr : Ready d lo hi) {i j : Nat} (hij : i ≤ j) (hj : j ≤ d.centroids.length) :
    d.boundary i ≤ d.boundary j := by
  obtain ⟨k, rfl⟩ := Nat.exists_eq_add_of_le hij
  induction k with
  | zero => exact Rat.le_refl
  | succ k ih =>
    have h := boundary_around hr (i := i + k) (by omega)
    have := ih (by omega) (by omega)
    rw [← Nat.add_assoc]; exact Rat.le_trans this (Rat.le_trans h.1 h.2)

/-- Every boundary value lies between `min` and `max`. -/
theorem boundary_range (hr : Ready d lo hi) {i : Nat} (h : i ≤ d.centroids.length) :
    lo ≤ d.boundary i ∧ d.boundary i ≤ hi := by
  have a := boundary_mono hr (Nat.zero_le i) h
  have b := boundary_mono hr h (Nat.le_refl _)
  rw [boundary_zero hr] at a
  rw [boundary_length hr] at b
  exact ⟨a, b⟩

end

/-! ## `interpolate_quantile` -/

/-- **Within a centroid, the estimate stays between its boundary values.** -/
theorem interpolateQuantile_mem (d : Digest Rat) (pos : Nat) {rank weightBefore lower upper : Rat}
    (h : lower ≤ upper) :
    lower ≤ d.interpolateQuantile pos rank weightBefore lower upper ∧
      d.interpolateQuantile pos rank weightBefore lower upper ≤ upper := by
  unfold interpolateQuantile
  split
  · exact clampTo_mem h
  · exact ⟨Rat.le_refl, h⟩

/-- **Within a centroid, the estimate is non-decreasing in the rank.** -/
theorem interpolateQuantile_mono (d : Digest Rat) (pos : Nat) {r₁ r₂ weightBefore lower upper : Rat}
    (hw : 0 < (centroidAt d.centroids pos).weight) (h : r₁ ≤ r₂) :
    d.interpolateQuantile pos r₁ weightBefore lower upper ≤ d.interpolateQuantile pos r₂ weightBefore lower upper := by
  unfold interpolateQuantile
  split
  · rename_i hlu
    dsimp only
    generalize (centroidAt d.centroids pos).weight = w at hw ⊢
    have hp : (r₁ - weightBefore) / w ≤ (r₂ - weightBefore) / w :=
      (le_div_iff' hw).2 (by rw [Rat.div_mul_cancel (by grind)]; grind)
    have hu₁ := clampTo_unit ((r₁ - weightBefore) / w)
    have hu₂ := clampTo_unit ((r₂ - weightBefore) / w)
    have ht := clampTo_unit (fractionBetween (centroidAt d.centroids pos).mean lower upper)
    have hf := clampTo_mono (by decide : (0 : Rat) ≤ 1)
      (profile_mono (decide (w ≤ 1)) (pos == 0) (pos + 1 == d.centroids.length) ht.1 ht.2 hu₁.1
        (clampTo_mono (by decide) hp) hu₂.2)
    rw [interpolate_eq, interpolate_eq]
    apply clampTo_mono (Rat.le_of_lt hlu)
    have := Rat.mul_le_mul_of_nonneg_left hf (show 0 ≤ upper - lower by grind)
    grind
  · exact Rat.le_refl

/-! ## `estimate_quantile` -/

/-- **`estimate_quantile` interpolates within the centroid whose rank interval contains the rank**
`q · count`, between that centroid's boundary values. -/
theorem estimateQuantile_spec {d : Digest Rat} {lo hi : Rat} (hr : Ready d lo hi) {q : Rat} (h₀ : 0 < q)
    (h₁ : q < 1) :
    ∃ i < d.centroids.length, before d.centroids i ≤ q * d.count ∧ q * d.count < before d.centroids (i + 1) ∧
      d.estimateQuantile q =
        some (d.interpolateQuantile i (q * d.count) (before d.centroids i) (d.boundary i) (d.boundary (i + 1))) := by
  have hN := hr.count_pos
  have hrank0 : 0 < q * d.count := Rat.mul_pos h₀ hN
  have hrank1 : q * d.count < wsum d.centroids := by
    rw [← hr.count_eq]
    have := Rat.mul_lt_mul_of_pos_right h₁ hN
    grind
  obtain ⟨i, hi, hb₁, hb₂, hs⟩ := scan_spec hr.weight_pos (Rat.le_of_lt hrank0) hrank1
  refine ⟨i, hi, hb₁, hb₂, ?_⟩
  rw [← hr.count_eq] at hs
  have hne : d.centroids.isEmpty = false := by simp [hr.ne_nil]
  have hq0 : ¬ q ≤ 0 := fun h => by grind
  have hq1 : ¬ 1 ≤ q := fun h => by grind
  simp only [estimateQuantile, hne, Bool.false_eq_true, ↓reduceIte, hq0, hq1, hs]

theorem estimateQuantile_eq_none_iff {d : Digest Rat} {xs : List Rat} (hd : Inv d xs) (q : Rat) :
    d.estimateQuantile q = none ↔ xs = [] := by
  constructor
  · intro h
    by_cases hne : xs = []
    · exact hne
    · obtain ⟨lo, hi, hr, -⟩ := hd.ready hne
      have hne' : d.centroids.isEmpty = false := by simp [hr.ne_nil]
      simp only [estimateQuantile, hne', Bool.false_eq_true, ↓reduceIte] at h
      split at h
      · rw [hr.min_eq] at h; simp at h
      · split at h
        · rw [hr.max_eq] at h; simp at h
        · simp at h
  · intro hx
    have : d.centroids = [] := hd.summarizes.eq_nil_iff.2 hx
    simp [estimateQuantile, this]

/-- Quantiles at or below zero return `min`. -/
theorem estimateQuantile_of_nonpos {d : Digest Rat} {xs : List Rat} (hd : Inv d xs) {q : Rat} (hq : q ≤ 0) :
    d.estimateQuantile q = d.min := by
  by_cases hne : xs = []
  · rw [(estimateQuantile_eq_none_iff hd q).2 hne, (hd.extrema.eq_none hne).1]
  · obtain ⟨lo, hi, hr, -⟩ := hd.ready hne
    have hne' : d.centroids.isEmpty = false := by simp [hr.ne_nil]
    simp [estimateQuantile, hne', hq]

/-- Quantiles at or above one return `max`. -/
theorem estimateQuantile_of_one_le {d : Digest Rat} {xs : List Rat} (hd : Inv d xs) {q : Rat} (hq : 1 ≤ q) :
    d.estimateQuantile q = d.max := by
  by_cases hne : xs = []
  · rw [(estimateQuantile_eq_none_iff hd q).2 hne, (hd.extrema.eq_none hne).2]
  · obtain ⟨lo, hi, hr, -⟩ := hd.ready hne
    have hne' : d.centroids.isEmpty = false := by simp [hr.ne_nil]
    have : ¬ q ≤ 0 := fun h => by grind
    simp [estimateQuantile, hne', this, hq]

/-- Every estimate lies between `min` and `max`. -/
theorem Ready.estimateQuantile_mem {d : Digest Rat} {lo hi : Rat} (hr : Ready d lo hi) {xs : List Rat}
    (hd : Inv d xs) {q v : Rat} (h : d.estimateQuantile q = some v) : lo ≤ v ∧ v ≤ hi := by
  by_cases h₀ : q ≤ 0
  · rw [estimateQuantile_of_nonpos hd h₀, hr.min_eq] at h
    cases h; exact ⟨Rat.le_refl, hr.lo_le_hi⟩
  by_cases h₁ : 1 ≤ q
  · rw [estimateQuantile_of_one_le hd h₁, hr.max_eq] at h
    cases h; exact ⟨hr.lo_le_hi, Rat.le_refl⟩
  obtain ⟨i, hi, -, -, he⟩ := estimateQuantile_spec hr (Rat.not_le.1 h₀) (Rat.not_le.1 h₁)
  rw [he] at h
  cases h
  have hm := interpolateQuantile_mem d i (rank := q * d.count) (weightBefore := before d.centroids i)
    (boundary_mono hr (Nat.le_succ i) hi)
  exact ⟨Rat.le_trans (boundary_range hr (Nat.le_of_lt hi)).1 hm.1, Rat.le_trans hm.2 (boundary_range hr hi).2⟩

/-- **Every quantile estimate lies within the range of the samples.** -/
theorem estimateQuantile_mem {d : Digest Rat} {xs : List Rat} (hd : Inv d xs) {q v : Rat}
    (h : d.estimateQuantile q = some v) : InHull v xs := by
  have hne : xs ≠ [] := fun hx => by rw [(estimateQuantile_eq_none_iff hd q).2 hx] at h; simp at h
  obtain ⟨lo, hi, hr, hl, hh, -⟩ := hd.ready hne
  have := hr.estimateQuantile_mem hd h
  intro a b hab
  exact ⟨Rat.le_trans (hab lo hl).1 this.1, Rat.le_trans this.2 (hab hi hh).2⟩

/-- **`estimate_quantile` is monotone in `q`.** -/
theorem estimateQuantile_mono {d : Digest Rat} {xs : List Rat} (hd : Inv d xs) {q₁ q₂ v₁ v₂ : Rat}
    (hq : q₁ ≤ q₂) (h₁ : d.estimateQuantile q₁ = some v₁) (h₂ : d.estimateQuantile q₂ = some v₂) :
    v₁ ≤ v₂ := by
  have hne : xs ≠ [] := fun hx => by rw [(estimateQuantile_eq_none_iff hd q₁).2 hx] at h₁; simp at h₁
  obtain ⟨lo, hi, hr, -⟩ := hd.ready hne
  have m₁ := hr.estimateQuantile_mem hd h₁
  have m₂ := hr.estimateQuantile_mem hd h₂
  by_cases a : q₁ ≤ 0
  · rw [estimateQuantile_of_nonpos hd a, hr.min_eq] at h₁; cases h₁; exact m₂.1
  by_cases b : 1 ≤ q₂
  · rw [estimateQuantile_of_one_le hd b, hr.max_eq] at h₂; cases h₂; exact m₁.2
  have a' : 0 < q₁ := Rat.not_le.1 a
  have b' : q₂ < 1 := Rat.not_le.1 b
  obtain ⟨i, hi, hx₁, hy₁, he₁⟩ := estimateQuantile_spec hr a' (by grind)
  obtain ⟨j, hj, hx₂, hy₂, he₂⟩ := estimateQuantile_spec hr (by grind) b'
  rw [he₁] at h₁
  rw [he₂] at h₂
  cases h₁; cases h₂
  have hr12 : q₁ * d.count ≤ q₂ * d.count := Rat.mul_le_mul_of_nonneg_right hq (Rat.le_of_lt hr.count_pos)
  rcases Nat.lt_trichotomy i j with hij | rfl | hij
  · -- Different centroids: the estimates are separated by the boundary values in between.
    have u := (interpolateQuantile_mem d i (rank := q₁ * d.count) (weightBefore := before d.centroids i)
      (boundary_mono hr (Nat.le_succ i) hi)).2
    have v := (interpolateQuantile_mem d j (rank := q₂ * d.count) (weightBefore := before d.centroids j)
      (boundary_mono hr (Nat.le_succ j) hj)).1
    exact Rat.le_trans u (Rat.le_trans (boundary_mono hr hij (Nat.le_of_lt hj)) v)
  · exact interpolateQuantile_mono d i (hr.weight_at hi) hr12
  · -- Impossible: centroid `j` ends before centroid `i` begins.
    have := before_mono hr.weight_pos (show j + 1 ≤ i by omega)
    grind

/-! ## `quantiles` -/

theorem rightStarts_length (t : Rat) : ∀ cs : List (Centroid Rat), (rightStarts cs t).length = cs.length
  | [] => rfl
  | c :: cs => by simp [rightStarts, rightStarts_length t cs]

/-- The `k`-th start is `t` minus the weight from centroid `k` on. -/
theorem rightStarts_getD (t : Rat) :
    ∀ (cs : List (Centroid Rat)) (k : Nat), k < cs.length → (rightStarts cs t).getD k 0 = t - wsum (cs.drop k)
  | [], _, h => by simp at h
  | c :: cs, 0, _ => by
    have hhead : (rightStarts cs t).headD t = t - wsum cs := by
      cases cs with
      | nil => simp [rightStarts]; grind
      | cons c' cs' =>
        have := rightStarts_getD t (c' :: cs') 0 (by simp)
        simp only [List.getD_eq_getElem?_getD, List.drop_zero] at this
        cases hl : rightStarts (c' :: cs') t with
        | nil => simp [rightStarts] at hl
        | cons s ss => rw [hl] at this; simpa using this
    simp only [rightStarts, List.getD_cons_zero, hhead, List.drop_zero, wsum_cons]; grind
  | c :: cs, k + 1, h => by
    have := rightStarts_getD t cs k (by simp at h; omega)
    simpa [rightStarts] using this

/-- `partition_point` on a list whose first `n` elements satisfy the predicate and whose
`n`-th does not. -/
theorem partitionPoint_eq {p : Rat → Bool} :
    ∀ (L : List Rat) (n : Nat), n ≤ L.length → (∀ k < n, p (L.getD k 0) = true) →
      (n < L.length → p (L.getD n 0) = false) → partitionPoint p L = n
  | [], n, h, _, _ => by simp at h; simp [partitionPoint, h]
  | x :: xs, 0, _, _, hf => by simp at hf; simp [partitionPoint, hf]
  | x :: xs, n + 1, h, ht, hf => by
    have hx : p x = true := by simpa using ht 0 (by omega)
    have := partitionPoint_eq xs n (by simp at h; omega) (fun k hk => by simpa using ht (k + 1) (by omega))
      (fun hn => by simpa using hf (by simp; omega))
    simp [partitionPoint, hx, this]

/-- **`quantiles` returns `estimate_quantile` of each argument.** -/
theorem quantiles_eq_map {d : Digest Rat} {xs : List Rat} (hd : Inv d xs) (qs : List Rat) :
    d.quantiles qs = qs.map d.estimateQuantile := by
  by_cases hne : xs = []
  · have hc : d.centroids = [] := hd.summarizes.eq_nil_iff.2 hne
    simp only [quantiles, hc, List.isEmpty_nil, ↓reduceIte]
    exact List.map_congr_left fun q _ => ((estimateQuantile_eq_none_iff hd q).2 hne).symm
  obtain ⟨lo, hi, hr, -⟩ := hd.ready hne
  have hne' : d.centroids.isEmpty = false := by simp [hr.ne_nil]
  simp only [quantiles, hne', Bool.false_eq_true, ↓reduceIte]
  split
  · rfl
  apply List.map_congr_left
  intro q _
  by_cases h₀ : q ≤ 0
  · simp [h₀, estimateQuantile_of_nonpos hd h₀]
  by_cases h₁ : 1 ≤ q
  · simp [h₀, h₁, estimateQuantile_of_one_le hd h₁]
  simp only [h₀, h₁, ↓reduceIte]
  obtain ⟨i, hi, hb₁, hb₂, he⟩ := estimateQuantile_spec hr (Rat.not_le.1 h₀) (Rat.not_le.1 h₁)
  rw [he]
  -- The starts are the weights before each centroid.
  have hstart : ∀ k < d.centroids.length, (rightStarts d.centroids d.count).getD k 0 = before d.centroids k := by
    intro k hk
    rw [rightStarts_getD _ _ k hk, hr.count_eq]
    have := congrArg wsum (List.take_append_drop k d.centroids)
    rw [wsum_append] at this
    simp only [before]
    grind
  have hpp : partitionPoint (fun s => decide (s ≤ q * d.count)) (rightStarts d.centroids d.count) = i + 1 := by
    apply partitionPoint_eq
    · rw [rightStarts_length]; omega
    · intro k hk
      rw [hstart k (by omega)]
      have := before_mono hr.weight_pos (show k ≤ i by omega)
      simp; grind
    · intro hk
      rw [rightStarts_length] at hk
      rw [hstart (i + 1) hk]
      simp; grind
  rw [hpp, Nat.add_sub_cancel, hstart i hi]

end TDigest
