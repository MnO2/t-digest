import TDigest.Knots

/-!
# Quantile estimation

Place each centroid's mean at the centre of its rank interval,
`before i + weight i / 2`, and add `(0, min)` and `(count, max)` at the ends. These are the
*knots* `(knotX s, knotY s)`, `s = 0, …, n + 1`. In exact arithmetic `estimate_quantile(q)` is
the piecewise-linear interpolation through the knots, evaluated at rank `q · count`
(`estimateQuantile_spec`); the two inner `clamp`s of `interpolate_quantile` never change a value.

The knots' ranks increase strictly and their values weakly, so the estimate is monotone in `q`
(`estimateQuantile_mono`) and never leaves `[min, max]` (`estimateQuantile_mem`).
`quantiles` returns exactly what `estimate_quantile` returns for each argument
(`quantiles_eq_map`).
-/

namespace TDigest

open Digest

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

theorem Ready.lo_le_hi {d : Digest Rat} {lo hi : Rat} (hr : Ready d lo hi) : lo ≤ hi := by
  obtain ⟨c, hc⟩ := List.exists_mem_of_ne_nil _ hr.ne_nil
  exact Rat.le_trans (hr.mean_mem c hc).1 (hr.mean_mem c hc).2

theorem Ready.length_pos {d : Digest Rat} {lo hi : Rat} (hr : Ready d lo hi) : 0 < d.centroids.length :=
  List.length_pos_iff.2 hr.ne_nil

theorem Ready.weight_at {d : Digest Rat} {lo hi : Rat} (hr : Ready d lo hi) {i : Nat}
    (h : i < d.centroids.length) : 0 < (centroidAt d.centroids i).weight :=
  hr.weight_pos _ (centroidAt_mem h)

theorem Ready.mean_at {d : Digest Rat} {lo hi : Rat} (hr : Ready d lo hi) {i : Nat}
    (h : i < d.centroids.length) : lo ≤ (centroidAt d.centroids i).mean ∧ (centroidAt d.centroids i).mean ≤ hi :=
  hr.mean_mem _ (centroidAt_mem h)

theorem Ready.mean_mono {d : Digest Rat} {lo hi : Rat} (hr : Ready d lo hi) {i j : Nat} (hij : i ≤ j)
    (hj : j < d.centroids.length) : (centroidAt d.centroids i).mean ≤ (centroidAt d.centroids j).mean := by
  rcases Nat.lt_or_eq_of_le hij with h | rfl
  · rw [centroidAt_eq (by omega), centroidAt_eq hj]
    exact List.pairwise_iff_getElem.1 hr.sorted i j (by omega) hj h
  · exact Rat.le_refl

theorem Ready.count_pos {d : Digest Rat} {lo hi : Rat} (hr : Ready d lo hi) : 0 < d.count := by
  rw [hr.count_eq]; exact wsum_pos hr.weight_pos hr.ne_nil

/-! ## Knots -/

/-- The rank of knot `s`: `0`, then the centre of each centroid, then the total weight. -/
def knotX (d : Digest Rat) : Nat → Rat
  | 0 => 0
  | i + 1 =>
    if i < d.centroids.length then before d.centroids i + (centroidAt d.centroids i).weight / 2
    else wsum d.centroids

/-- The value of knot `s`: `min`, then the mean of each centroid, then `max`. -/
def knotY (d : Digest Rat) (lo hi : Rat) : Nat → Rat
  | 0 => lo
  | i + 1 => if i < d.centroids.length then (centroidAt d.centroids i).mean else hi

/-- The line through `(x₀, y₀)` and `(x₁, y₁)`, evaluated at `r`. -/
def lerp (x₀ y₀ x₁ y₁ r : Rat) : Rat := y₀ + (y₁ - y₀) * ((r - x₀) / (x₁ - x₀))

/-- The interpolation on segment `s`, between knots `s` and `s + 1`. -/
def segment (d : Digest Rat) (lo hi : Rat) (s : Nat) (r : Rat) : Rat :=
  lerp (knotX d s) (knotY d lo hi s) (knotX d (s + 1)) (knotY d lo hi (s + 1)) r

theorem lerp_mem {x₀ y₀ x₁ y₁ r : Rat} (hx : x₀ < x₁) (h₀ : x₀ ≤ r) (h₁ : r ≤ x₁) (hy : y₀ ≤ y₁) :
    y₀ ≤ lerp x₀ y₀ x₁ y₁ r ∧ lerp x₀ y₀ x₁ y₁ r ≤ y₁ := by
  have hpos : 0 < x₁ - x₀ := by grind
  exact affine_between hy ⟨div_nonneg' (by grind) hpos, div_le_one' hpos (by grind)⟩

theorem lerp_mono {x₀ y₀ x₁ y₁ r r' : Rat} (hx : x₀ < x₁) (hy : y₀ ≤ y₁) (hr : r ≤ r') :
    lerp x₀ y₀ x₁ y₁ r ≤ lerp x₀ y₀ x₁ y₁ r' := by
  have hpos : 0 < x₁ - x₀ := by grind
  have hf : (r - x₀) / (x₁ - x₀) ≤ (r' - x₀) / (x₁ - x₀) :=
    (le_div_iff' hpos).2 (by rw [Rat.div_mul_cancel (by grind)]; grind)
  have := Rat.mul_le_mul_of_nonneg_left hf (show 0 ≤ y₁ - y₀ by grind)
  unfold lerp; grind

section
variable {d : Digest Rat} {lo hi : Rat}

theorem knotX_lt (hr : Ready d lo hi) {i : Nat} (hi : i ≤ d.centroids.length) : knotX d i < knotX d (i + 1) := by
  have hn := hr.length_pos
  cases i with
  | zero =>
    have := hr.weight_at hn
    simp [knotX, hn]; grind
  | succ k =>
    have hk : k < d.centroids.length := by omega
    have hw := hr.weight_at hk
    have hb := before_succ hk
    by_cases hk1 : k + 1 < d.centroids.length
    · have hw' := hr.weight_at hk1
      simp only [knotX, hk, hk1, ↓reduceIte]
      rw [hb]; grind
    · have hlen : k + 1 = d.centroids.length := by omega
      simp only [knotX, hk, hk1, ↓reduceIte]
      rw [← before_length, ← hlen, hb]; grind

theorem knotX_mono (hr : Ready d lo hi) {i j : Nat} (hij : i ≤ j) (hj : j ≤ d.centroids.length + 1) :
    knotX d i ≤ knotX d j := by
  obtain ⟨k, rfl⟩ := Nat.exists_eq_add_of_le hij
  induction k with
  | zero => exact Rat.le_refl
  | succ k ih =>
    have := knotX_lt hr (i := i + k) (by omega)
    have := ih (by omega)
    rw [← Nat.add_assoc]; grind

theorem knotY_mem (hr : Ready d lo hi) (i : Nat) : lo ≤ knotY d lo hi i ∧ knotY d lo hi i ≤ hi := by
  cases i with
  | zero => exact ⟨Rat.le_refl, hr.lo_le_hi⟩
  | succ k =>
    simp only [knotY]
    split
    · exact hr.mean_at (by assumption)
    · exact ⟨hr.lo_le_hi, Rat.le_refl⟩

theorem knotY_mono (hr : Ready d lo hi) {i j : Nat} (hij : i ≤ j) : knotY d lo hi i ≤ knotY d lo hi j := by
  cases i with
  | zero => exact (knotY_mem hr j).1
  | succ k =>
    cases j with
    | zero => omega
    | succ l =>
      simp only [knotY]
      split <;> split
      · exact hr.mean_mono (by omega) (by assumption)
      · exact (hr.mean_at (by assumption)).2
      · omega
      · exact Rat.le_refl

theorem segment_mem (hr : Ready d lo hi) {s : Nat} {r : Rat} (hs : s ≤ d.centroids.length)
    (h₀ : knotX d s ≤ r) (h₁ : r ≤ knotX d (s + 1)) :
    knotY d lo hi s ≤ segment d lo hi s r ∧ segment d lo hi s r ≤ knotY d lo hi (s + 1) :=
  lerp_mem (knotX_lt hr hs) h₀ h₁ (knotY_mono hr (Nat.le_succ s))

/-- **Piecewise-linear interpolation through the knots is monotone.** -/
theorem segment_mono (hr : Ready d lo hi) {s₁ s₂ : Nat} {r₁ r₂ : Rat} (hs₁ : s₁ ≤ d.centroids.length)
    (hs₂ : s₂ ≤ d.centroids.length) (h₁ : knotX d s₁ ≤ r₁ ∧ r₁ < knotX d (s₁ + 1))
    (h₂ : knotX d s₂ ≤ r₂ ∧ r₂ < knotX d (s₂ + 1)) (hr12 : r₁ ≤ r₂) :
    segment d lo hi s₁ r₁ ≤ segment d lo hi s₂ r₂ := by
  rcases Nat.lt_trichotomy s₁ s₂ with hs | rfl | hs
  · have a := (segment_mem hr hs₁ h₁.1 (Rat.le_of_lt h₁.2)).2
    have b := knotY_mono hr (show s₁ + 1 ≤ s₂ by omega) (lo := lo) (hi := hi)
    have c := (segment_mem hr hs₂ h₂.1 (Rat.le_of_lt h₂.2)).1
    grind
  · exact lerp_mono (knotX_lt hr hs₁) (knotY_mono hr (Nat.le_succ _)) hr12
  · -- Impossible: segment `s₂` ends before segment `s₁` begins.
    have := knotX_mono hr (show s₂ + 1 ≤ s₁ by omega) (by omega)
    grind

end

/-! ## `interpolate_quantile` is the segment interpolation -/

theorem offset_neg_iff {r B w : Rat} (hw : 0 < w) : (r - B) / w - 1 / 2 < 0 ↔ r < B + w / 2 := by
  constructor <;> intro h
  · have := (Rat.div_lt_iff hw).1 (by grind : (r - B) / w < 1 / 2)
    grind
  · have : (r - B) / w < 1 / 2 := (Rat.div_lt_iff hw).2 (by grind)
    grind

/-- The value `interpolate_quantile` returns, once its fraction is known to lie in `[0, 1]` and the
interpolated value to lie in `[min, max]`. -/
theorem interpolateQuantile_eq_of {d : Digest Rat} {lo hi : Rat} (hr : Ready d lo hi) {pos : Nat}
    {rank B o f : Rat} {c : Centroid Rat} {nb : Rat × Rat} (hc : centroidAt d.centroids pos = c)
    (ho : (rank - B) / c.weight - 1 / 2 = o) (hnb : d.neighbor pos o = nb)
    (hf : (if o < 0 then -o else o) * 2 * nb.2 = f) (hf01 : 0 ≤ f ∧ f ≤ 1)
    (hv : lo ≤ c.mean + (nb.1 - c.mean) * f ∧ c.mean + (nb.1 - c.mean) * f ≤ hi) :
    d.interpolateQuantile pos rank B = c.mean + (nb.1 - c.mean) * f := by
  simp only [interpolateQuantile, hc, ho, hnb, hr.min_eq, hr.max_eq, Option.getD_some]
  rw [hf, clamp_of_mem hf01.1 hf01.2, interpolate_eq, clamp_of_mem hv.1 hv.2]

section
variable {d : Digest Rat} {lo hi : Rat}

/-- Left half of the first centroid: between `(0, min)` and its centre. -/
theorem iq_left_first (hr : Ready d lo hi) {rank : Rat} (h₀ : 0 < rank)
    (hlt : rank < (centroidAt d.centroids 0).weight / 2) :
    d.interpolateQuantile 0 rank (before d.centroids 0) = segment d lo hi 0 rank := by
  obtain ⟨c, hc⟩ : ∃ c, centroidAt d.centroids 0 = c := ⟨_, rfl⟩
  rw [hc] at hlt
  have hw : 0 < c.weight := hc ▸ hr.weight_at hr.length_pos
  have hm : lo ≤ c.mean ∧ c.mean ≤ hi := hc ▸ hr.mean_at hr.length_pos
  obtain ⟨o, ho⟩ : ∃ o, (rank - before d.centroids 0) / c.weight - 1 / 2 = o := ⟨_, rfl⟩
  have hneg : o < 0 := by rw [← ho, before_zero]; exact (offset_neg_iff hw).2 (by grind)
  have hnb : d.neighbor 0 o = (lo, 1) := by simp [neighbor, hneg, hr.min_eq]
  have hq : 0 ≤ rank / c.weight := div_nonneg' (Rat.le_of_lt h₀) hw
  have hq2 : rank / c.weight < 1 / 2 := (Rat.div_lt_iff hw).2 (by grind)
  have hf01 : 0 ≤ -o * 2 * 1 ∧ -o * 2 * 1 ≤ 1 := by
    rw [← ho, before_zero]; constructor <;> grind
  rw [interpolateQuantile_eq_of hr hc ho hnb (by simp [hneg]) hf01
    (affine_mem hm ⟨Rat.le_refl, hr.lo_le_hi⟩ hf01)]
  simp only [segment, lerp, knotX, knotY, hr.length_pos, ↓reduceIte, before_zero, hc]
  rw [← ho, before_zero]
  grind

/-- Left half of centroid `p + 1`: between the centres of `p` and `p + 1`. -/
theorem iq_left (hr : Ready d lo hi) {p : Nat} (hp : p + 1 < d.centroids.length) {rank : Rat}
    (hb : before d.centroids (p + 1) ≤ rank)
    (hlt : rank < before d.centroids (p + 1) + (centroidAt d.centroids (p + 1)).weight / 2) :
    d.interpolateQuantile (p + 1) rank (before d.centroids (p + 1)) = segment d lo hi (p + 1) rank := by
  obtain ⟨c, hc⟩ : ∃ c, centroidAt d.centroids (p + 1) = c := ⟨_, rfl⟩
  obtain ⟨c', hc'⟩ : ∃ c, centroidAt d.centroids p = c := ⟨_, rfl⟩
  obtain ⟨B, hB⟩ : ∃ B, before d.centroids (p + 1) = B := ⟨_, rfl⟩
  rw [hc, hB] at hlt
  rw [hB] at hb
  have hw : 0 < c.weight := hc ▸ hr.weight_at hp
  have hw' : 0 < c'.weight := hc' ▸ hr.weight_at (by omega)
  have hm : lo ≤ c.mean ∧ c.mean ≤ hi := hc ▸ hr.mean_at hp
  have hm' : lo ≤ c'.mean ∧ c'.mean ≤ hi := hc' ▸ hr.mean_at (by omega)
  have hBp : B = before d.centroids p + c'.weight := by rw [← hB, before_succ (by omega), hc']
  obtain ⟨o, ho⟩ : ∃ o, (rank - B) / c.weight - 1 / 2 = o := ⟨_, rfl⟩
  have hneg : o < 0 := by rw [← ho]; exact (offset_neg_iff hw).2 hlt
  have hnb : d.neighbor (p + 1) o = (c'.mean, c.weight / (c'.weight + c.weight)) := by
    simp [neighbor, hneg, hc, hc']
  have hf01 : 0 ≤ -o * 2 * (c.weight / (c'.weight + c.weight)) ∧
      -o * 2 * (c.weight / (c'.weight + c.weight)) ≤ 1 := by
    have e : -o * 2 * (c.weight / (c'.weight + c.weight)) =
        (c.weight - 2 * (rank - B)) / (c'.weight + c.weight) := by rw [← ho]; grind
    rw [e]
    exact ⟨div_nonneg' (by grind) (by grind), div_le_one' (by grind) (by grind)⟩
  rw [hB, interpolateQuantile_eq_of hr hc ho hnb (by simp [hneg]) hf01 (affine_mem hm hm' hf01)]
  simp only [segment, lerp, knotX, knotY, hp, show p < d.centroids.length by omega, ↓reduceIte, hc, hc', hB]
  rw [← ho, hBp]
  grind

/-- Right half of the last centroid: between its centre and `(count, max)`. -/
theorem iq_right_last (hr : Ready d lo hi) {pos : Nat} (hpos : pos + 1 = d.centroids.length) {rank : Rat}
    (hge : before d.centroids pos + (centroidAt d.centroids pos).weight / 2 ≤ rank)
    (hlt : rank < before d.centroids (pos + 1)) :
    d.interpolateQuantile pos rank (before d.centroids pos) = segment d lo hi (pos + 1) rank := by
  have hp : pos < d.centroids.length := by omega
  obtain ⟨c, hc⟩ : ∃ c, centroidAt d.centroids pos = c := ⟨_, rfl⟩
  obtain ⟨B, hB⟩ : ∃ B, before d.centroids pos = B := ⟨_, rfl⟩
  rw [hc, hB] at hge
  have hBs : before d.centroids (pos + 1) = B + c.weight := by rw [before_succ hp, hc, hB]
  rw [hBs] at hlt
  have hw : 0 < c.weight := hc ▸ hr.weight_at hp
  have hm : lo ≤ c.mean ∧ c.mean ≤ hi := hc ▸ hr.mean_at hp
  obtain ⟨o, ho⟩ : ∃ o, (rank - B) / c.weight - 1 / 2 = o := ⟨_, rfl⟩
  have hnn : ¬ o < 0 := fun h => by rw [← ho] at h; have := (offset_neg_iff hw).1 h; grind
  have hnb : d.neighbor pos o = (hi, 1) := by simp [neighbor, hnn, hpos, hr.max_eq]
  have hq : (rank - B) / c.weight < 1 := (Rat.div_lt_iff hw).2 (by grind)
  have hf01 : 0 ≤ o * 2 * 1 ∧ o * 2 * 1 ≤ 1 := by
    have := Rat.not_lt.1 hnn
    rw [← ho] at this ⊢; constructor <;> grind
  rw [hB, interpolateQuantile_eq_of hr hc ho hnb (by simp [hnn]) hf01
    (affine_mem hm ⟨hr.lo_le_hi, Rat.le_refl⟩ hf01)]
  simp only [segment, lerp, knotX, knotY, hp, show ¬ pos + 1 < d.centroids.length by omega, ↓reduceIte, hc, hB]
  rw [← before_length, ← hpos, hBs, ← ho]
  grind

/-- Right half of centroid `pos`, not the last: between the centres of `pos` and `pos + 1`. -/
theorem iq_right (hr : Ready d lo hi) {pos : Nat} (hpos : pos + 1 < d.centroids.length) {rank : Rat}
    (hge : before d.centroids pos + (centroidAt d.centroids pos).weight / 2 ≤ rank)
    (hlt : rank < before d.centroids (pos + 1)) :
    d.interpolateQuantile pos rank (before d.centroids pos) = segment d lo hi (pos + 1) rank := by
  have hp : pos < d.centroids.length := by omega
  obtain ⟨c, hc⟩ : ∃ c, centroidAt d.centroids pos = c := ⟨_, rfl⟩
  obtain ⟨c', hc'⟩ : ∃ c, centroidAt d.centroids (pos + 1) = c := ⟨_, rfl⟩
  obtain ⟨B, hB⟩ : ∃ B, before d.centroids pos = B := ⟨_, rfl⟩
  rw [hc, hB] at hge
  have hBs : before d.centroids (pos + 1) = B + c.weight := by rw [before_succ hp, hc, hB]
  rw [hBs] at hlt
  have hw : 0 < c.weight := hc ▸ hr.weight_at hp
  have hw' : 0 < c'.weight := hc' ▸ hr.weight_at hpos
  have hm : lo ≤ c.mean ∧ c.mean ≤ hi := hc ▸ hr.mean_at hp
  have hm' : lo ≤ c'.mean ∧ c'.mean ≤ hi := hc' ▸ hr.mean_at hpos
  obtain ⟨o, ho⟩ : ∃ o, (rank - B) / c.weight - 1 / 2 = o := ⟨_, rfl⟩
  have hnn : ¬ o < 0 := fun h => by rw [← ho] at h; have := (offset_neg_iff hw).1 h; grind
  have hne : pos + 1 ≠ d.centroids.length := by omega
  have hnb : d.neighbor pos o = (c'.mean, c.weight / (c.weight + c'.weight)) := by
    simp [neighbor, hnn, hne, hc, hc']
  have hf01 : 0 ≤ o * 2 * (c.weight / (c.weight + c'.weight)) ∧
      o * 2 * (c.weight / (c.weight + c'.weight)) ≤ 1 := by
    have e : o * 2 * (c.weight / (c.weight + c'.weight)) =
        (2 * (rank - B) - c.weight) / (c.weight + c'.weight) := by rw [← ho]; grind
    rw [e]
    exact ⟨div_nonneg' (by grind) (by grind), div_le_one' (by grind) (by grind)⟩
  rw [hB, interpolateQuantile_eq_of hr hc ho hnb (by simp [hnn]) hf01 (affine_mem hm hm' hf01)]
  simp only [segment, lerp, knotX, knotY, hp, hpos, ↓reduceIte, hc, hc', hB, hBs]
  rw [← ho]
  grind

/-- **`interpolate_quantile` interpolates linearly between two adjacent knots**: for the centroid
`pos` whose rank interval contains `rank`, it evaluates the segment to the left of the centroid's
centre if `rank` is below it, and the segment to the right otherwise. -/
theorem interpolateQuantile_spec (hr : Ready d lo hi) {pos : Nat} {rank : Rat}
    (hpos : pos < d.centroids.length) (h₀ : 0 < rank) (hb₁ : before d.centroids pos ≤ rank)
    (hb₂ : rank < before d.centroids (pos + 1)) :
    ∃ s ≤ d.centroids.length, knotX d s ≤ rank ∧ rank < knotX d (s + 1) ∧
      d.interpolateQuantile pos rank (before d.centroids pos) = segment d lo hi s rank := by
  have hw := hr.weight_at hpos
  have hBs := before_succ hpos
  by_cases hlt : rank < before d.centroids pos + (centroidAt d.centroids pos).weight / 2
  · refine ⟨pos, Nat.le_of_lt hpos, ?_, ?_, ?_⟩
    · cases pos with
      | zero => simp [knotX]; grind
      | succ p =>
        have hp : p < d.centroids.length := by omega
        have := hr.weight_at hp
        have := before_succ hp
        simp only [knotX, hp, ↓reduceIte]
        grind
    · simp only [knotX, hpos, ↓reduceIte]; exact hlt
    · cases pos with
      | zero => exact iq_left_first hr h₀ (by simp at hlt; grind)
      | succ p => exact iq_left hr hpos hb₁ hlt
  · have hge : before d.centroids pos + (centroidAt d.centroids pos).weight / 2 ≤ rank := Rat.not_lt.1 hlt
    refine ⟨pos + 1, by omega, ?_, ?_, ?_⟩
    · simp only [knotX, hpos, ↓reduceIte]; exact hge
    · by_cases hlast : pos + 1 < d.centroids.length
      · have := hr.weight_at hlast
        have := before_succ hlast
        simp only [knotX, hlast, ↓reduceIte]
        grind
      · simp only [knotX, hlast, ↓reduceIte]
        rw [← before_length, show d.centroids.length = pos + 1 by omega]
        exact hb₂
    · by_cases hlast : pos + 1 < d.centroids.length
      · exact iq_right hr hlast hge hb₂
      · exact iq_right_last hr (by omega) hge hb₂

end

/-! ## `estimate_quantile` -/

/-- **`estimate_quantile` is piecewise-linear interpolation through the knots.** -/
theorem estimateQuantile_spec {d : Digest Rat} {lo hi : Rat} (hr : Ready d lo hi) {q : Rat} (h₀ : 0 < q)
    (h₁ : q < 1) :
    ∃ s ≤ d.centroids.length, knotX d s ≤ q * d.count ∧ q * d.count < knotX d (s + 1) ∧
      d.estimateQuantile q = some (segment d lo hi s (q * d.count)) := by
  have hN := hr.count_pos
  have hrank0 : 0 < q * d.count := Rat.mul_pos h₀ hN
  have hrank1 : q * d.count < wsum d.centroids := by
    rw [← hr.count_eq]
    have := Rat.mul_lt_mul_of_pos_right h₁ hN
    grind
  obtain ⟨i, hi, hb₁, hb₂, hl, hrt⟩ := scan_spec hr.weight_pos (Rat.le_of_lt hrank0) hrank1
  obtain ⟨s, hs, hx₀, hx₁, he⟩ := interpolateQuantile_spec hr hi hrank0 hb₁ hb₂
  refine ⟨s, hs, hx₀, hx₁, ?_⟩
  have hne : d.centroids.isEmpty = false := by simp [hr.ne_nil]
  simp only [estimateQuantile, hne, Bool.false_eq_true, ↓reduceIte]
  split
  · have : ¬ 1 ≤ q := fun h => by grind
    simp only [this, ↓reduceIte, hr.count_eq ▸ hrt, hr.count_eq]
    rw [← hr.count_eq, he]
  · have : ¬ q ≤ 0 := fun h => by grind
    simp only [this, ↓reduceIte, hl, he]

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
      · split at h
        · rw [hr.max_eq] at h; simp at h
        · simp at h
      · split at h
        · rw [hr.min_eq] at h; simp at h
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
    have : ¬ (1 / 2 : Rat) < q := fun h => by grind
    simp [estimateQuantile, hne', this, hq]

/-- Quantiles at or above one return `max`. -/
theorem estimateQuantile_of_one_le {d : Digest Rat} {xs : List Rat} (hd : Inv d xs) {q : Rat} (hq : 1 ≤ q) :
    d.estimateQuantile q = d.max := by
  by_cases hne : xs = []
  · rw [(estimateQuantile_eq_none_iff hd q).2 hne, (hd.extrema.eq_none hne).2]
  · obtain ⟨lo, hi, hr, -⟩ := hd.ready hne
    have hne' : d.centroids.isEmpty = false := by simp [hr.ne_nil]
    have : (1 / 2 : Rat) < q := by grind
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
  obtain ⟨s, hs, hx₀, hx₁, he⟩ := estimateQuantile_spec hr (Rat.not_le.1 h₀) (Rat.not_le.1 h₁)
  rw [he] at h
  cases h
  have := segment_mem hr hs hx₀ (Rat.le_of_lt hx₁)
  exact ⟨Rat.le_trans (knotY_mem hr s).1 this.1, Rat.le_trans this.2 (knotY_mem hr (s + 1)).2⟩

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
  obtain ⟨s₁, hs₁, hx₁, hy₁, he₁⟩ := estimateQuantile_spec hr a' (by grind)
  obtain ⟨s₂, hs₂, hx₂, hy₂, he₂⟩ := estimateQuantile_spec hr (by grind) b'
  rw [he₁] at h₁
  rw [he₂] at h₂
  cases h₁; cases h₂
  exact segment_mono hr hs₁ hs₂ ⟨hx₁, hy₁⟩ ⟨hx₂, hy₂⟩ (Rat.mul_le_mul_of_nonneg_right hq (Rat.le_of_lt hr.count_pos))

/-! ## `quantiles` -/

theorem scanLeft_eq_partitionPoint (rank : Rat) (dflt : Nat) :
    ∀ (cs : List (Centroid Rat)) (k : Nat) (t : Rat), t ≤ rank → rank < t + wsum cs →
      scanLeft rank dflt cs k t =
        (k + partitionPoint (fun w => decide (w ≤ rank)) (cumulativeWeights cs t),
          let p := partitionPoint (fun w => decide (w ≤ rank)) (cumulativeWeights cs t)
          if p = 0 then t else (cumulativeWeights cs t).getD (p - 1) 0)
  | [], _, t, h₁, h₂ => by simp at h₂; grind
  | c :: cs, k, t, h₁, h₂ => by
    simp only [scanLeft, cumulativeWeights, partitionPoint]
    by_cases h : rank < t + c.weight
    · have : ¬ (t + c.weight ≤ rank) := fun h' => by grind
      simp [h, this]
    · have h' : t + c.weight ≤ rank := Rat.not_lt.1 h
      simp only [h, ↓reduceIte]
      rw [scanLeft_eq_partitionPoint rank dflt cs (k + 1) (t + c.weight) h' (by simp at h₂; grind)]
      simp only [h', decide_true, ↓reduceIte, Nat.add_one_ne_zero, Nat.add_sub_cancel]
      generalize partitionPoint (fun w => decide (w ≤ rank)) (cumulativeWeights cs (t + c.weight)) = p
      cases p with
      | zero => simp
      | succ m => simp; omega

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
  have hN := hr.count_pos
  have hrank0 : 0 < q * d.count := Rat.mul_pos (Rat.not_le.1 h₀) hN
  have hrank1 : q * d.count < wsum d.centroids := by
    rw [← hr.count_eq]
    have := Rat.mul_lt_mul_of_pos_right (Rat.not_le.1 h₁) hN
    grind
  obtain ⟨i, hi, hb₁, hb₂, hl, -⟩ := scan_spec hr.weight_pos (Rat.le_of_lt hrank0) hrank1
  have hpp := scanLeft_eq_partitionPoint (q * d.count) (d.centroids.length - 1) d.centroids 0 0
    (Rat.le_of_lt hrank0) (by grind)
  rw [hl] at hpp
  simp only [Nat.zero_add, Prod.mk.injEq] at hpp
  obtain ⟨hpi, hpb⟩ := hpp
  have hmin : Nat.min (partitionPoint (fun w => decide (w ≤ q * d.count)) (cumulativeWeights d.centroids 0))
      (d.centroids.length - 1) = i := by rw [← hpi]; exact Nat.min_eq_left (by omega)
  rw [hmin]
  have hwb : (if i = 0 then (0 : Rat) else (cumulativeWeights d.centroids 0).getD (i - 1) 0) =
      before d.centroids i := by rw [hpb, hpi]
  rw [hwb]
  obtain ⟨s, hs, hx₀, hx₁, he⟩ := estimateQuantile_spec hr (Rat.not_le.1 h₀) (Rat.not_le.1 h₁)
  rw [he]
  obtain ⟨s', hs', hx₀', hx₁', he'⟩ := interpolateQuantile_spec hr hi hrank0 hb₁ hb₂
  rw [he']
  -- Both are the segment containing the rank.
  have : s = s' := by
    rcases Nat.lt_trichotomy s s' with h | h | h
    · have := knotX_mono hr (show s + 1 ≤ s' by omega) (by omega); grind
    · exact h
    · have := knotX_mono hr (show s' + 1 ≤ s by omega) (by omega); grind
  rw [this]

end TDigest
