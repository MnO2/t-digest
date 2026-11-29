import TDigest.Model

/-!
# Exact arithmetic

The numeric helpers of the model, evaluated in `Rat`. The branches that guard against
floating-point overflow and rounding (`interpolate`'s sign test, `fraction_between`'s halving,
`Centroid::merge`'s fallback and its equal-means shortcut) all compute the same value in exact
arithmetic, so each helper reduces to its textbook formula:

* `interpolate l r f = l + (r - l) * f`
* `fractionBetween v l r = (v - l) / (r - l)`
* `(c.merge m w).weight = c.weight + w` and
  `(c.merge m w).mean = c.mean + (m - c.mean) * (w / (c.weight + w))`, i.e. the weighted mean.
-/

namespace TDigest

/-! ## Ordered-field facts not in core -/

theorem div_nonneg' {a b : Rat} (ha : 0 ≤ a) (hb : 0 < b) : 0 ≤ a / b := by
  rw [Rat.div_def]
  exact Rat.mul_nonneg ha (Rat.le_of_lt (Rat.inv_pos.2 hb))

theorem div_pos' {a b : Rat} (ha : 0 < a) (hb : 0 < b) : 0 < a / b := by
  rw [Rat.div_def]
  exact Rat.mul_pos ha (Rat.inv_pos.2 hb)

theorem div_le_iff' {a b c : Rat} (hb : 0 < b) : a / b ≤ c ↔ a ≤ c * b := by
  constructor
  · intro h
    exact Rat.not_lt.1 fun h' => Rat.not_lt.2 h ((Rat.lt_div_iff hb).2 h')
  · intro h
    exact Rat.not_lt.1 fun h' => Rat.not_lt.2 h ((Rat.lt_div_iff hb).1 h')

theorem le_div_iff' {a b c : Rat} (hc : 0 < c) : a ≤ b / c ↔ a * c ≤ b := by
  constructor
  · intro h
    exact Rat.not_lt.1 fun h' => Rat.not_lt.2 h ((Rat.div_lt_iff hc).2 h')
  · intro h
    exact Rat.not_lt.1 fun h' => Rat.not_lt.2 h ((Rat.div_lt_iff hc).1 h')

theorem div_le_one' {a b : Rat} (hb : 0 < b) (h : a ≤ b) : a / b ≤ 1 :=
  (div_le_iff' hb).2 (by grind)

/-- A convex combination of two points of `[lo, hi]` lies in `[lo, hi]`. -/
theorem affine_mem {x y f lo hi : Rat} (hx : lo ≤ x ∧ x ≤ hi) (hy : lo ≤ y ∧ y ≤ hi)
    (hf : 0 ≤ f ∧ f ≤ 1) : lo ≤ x + (y - x) * f ∧ x + (y - x) * f ≤ hi := by
  have h1 : 0 ≤ (x - lo) * (1 - f) := Rat.mul_nonneg (by grind) (by grind)
  have h2 : 0 ≤ (y - lo) * f := Rat.mul_nonneg (by grind) hf.1
  have h3 : 0 ≤ (hi - x) * (1 - f) := Rat.mul_nonneg (by grind) (by grind)
  have h4 : 0 ≤ (hi - y) * f := Rat.mul_nonneg (by grind) hf.1
  constructor <;> grind

/-- `x + (y - x) * f` moves from `x` towards `y`. -/
theorem affine_between {x y f : Rat} (hxy : x ≤ y) (hf : 0 ≤ f ∧ f ≤ 1) :
    x ≤ x + (y - x) * f ∧ x + (y - x) * f ≤ y :=
  affine_mem ⟨Rat.le_refl, hxy⟩ ⟨hxy, Rat.le_refl⟩ hf

/-! ## `fmin`, `fmax`, `clamp` -/

theorem fmin_le_left (a b : Rat) : fmin a b ≤ a := by
  unfold fmin; split <;> grind

theorem fmin_le_right (a b : Rat) : fmin a b ≤ b := by
  unfold fmin; split <;> grind

theorem fmin_eq_or (a b : Rat) : fmin a b = a ∨ fmin a b = b := by
  unfold fmin; split <;> simp

theorem le_fmax_left (a b : Rat) : a ≤ fmax a b := by
  unfold fmax; split <;> grind

theorem le_fmax_right (a b : Rat) : b ≤ fmax a b := by
  unfold fmax; split <;> grind

theorem fmax_eq_or (a b : Rat) : fmax a b = a ∨ fmax a b = b := by
  unfold fmax; split <;> simp

theorem clamp_of_mem {x lo hi : Rat} (h1 : lo ≤ x) (h2 : x ≤ hi) : clamp x lo hi = x := by
  unfold clamp; split <;> (try split) <;> grind

theorem clamp_mem {x lo hi : Rat} (h : lo ≤ hi) : lo ≤ clamp x lo hi ∧ clamp x lo hi ≤ hi := by
  unfold clamp; split <;> (try split) <;> grind

theorem clamp_mono {x y lo hi : Rat} (h : lo ≤ hi) (hxy : x ≤ y) : clamp x lo hi ≤ clamp y lo hi := by
  unfold clamp; split <;> split <;> (try split) <;> (try split) <;> grind

/-! ## `interpolate`, `fraction_between`, `sum` -/

theorem interpolate_eq (l r f : Rat) : interpolate l r f = l + (r - l) * f := by
  unfold interpolate
  split
  · rename_i h
    have : l = r := by simpa using h
    subst this; grind
  · split <;> grind

theorem fractionBetween_eq (v l r : Rat) : fractionBetween v l r = (v - l) / (r - l) := by
  simp [fractionBetween]

/-- The sum of a list of rationals. -/
def rsum : List Rat → Rat
  | [] => 0
  | x :: xs => x + rsum xs

@[simp] theorem rsum_nil : rsum [] = 0 := rfl
@[simp] theorem rsum_cons (x : Rat) (xs : List Rat) : rsum (x :: xs) = x + rsum xs := rfl

@[simp] theorem rsum_append (xs ys : List Rat) : rsum (xs ++ ys) = rsum xs + rsum ys := by
  induction xs with
  | nil => simp; grind
  | cons x xs ih => simp [ih]; grind

theorem rsum_perm {xs ys : List Rat} (h : xs.Perm ys) : rsum xs = rsum ys := by
  induction h with
  | nil => rfl
  | cons x _ ih => simp [ih]
  | swap x y l => simp; grind
  | trans _ _ ih₁ ih₂ => exact ih₁.trans ih₂

theorem foldl_add_eq (xs : List Rat) (a : Rat) : xs.foldl (· + ·) a = a + rsum xs := by
  induction xs generalizing a with
  | nil => simp; grind
  | cons x xs ih => simp [ih]; grind

/-- Rust's `iter().sum::<f64>()` is the exact sum. -/
theorem sumValues_eq (xs : List Rat) : sumValues xs = rsum xs := by
  simp [sumValues, foldl_add_eq]; grind

/-! ## `Centroid::merge` and `Centroid::add` -/

namespace Centroid

@[simp] theorem merge_weight (c : Centroid Rat) (m w : Rat) : (c.merge m w).weight = c.weight + w := by
  unfold merge; split <;> simp

theorem merge_mean (c : Centroid Rat) (m w : Rat) :
    (c.merge m w).mean = c.mean + (m - c.mean) * (w / (c.weight + w)) := by
  unfold merge
  split
  · rename_i h
    have : c.mean = m := by simpa using h
    subst this; grind
  · dsimp only
    split
    · rw [interpolate_eq]
    · grind

/-- Merging conserves the first moment `weight * mean`. -/
theorem merge_moment (c : Centroid Rat) (m w : Rat) (h : c.weight + w ≠ 0) :
    (c.merge m w).weight * (c.merge m w).mean = c.weight * c.mean + w * m := by
  rw [merge_weight, merge_mean]; grind

/-- The merged mean lies between the two means. -/
theorem merge_mean_mem (c : Centroid Rat) {m w lo hi : Rat} (hc : 0 ≤ c.weight) (hw : 0 < w)
    (h1 : lo ≤ c.mean ∧ c.mean ≤ hi) (h2 : lo ≤ m ∧ m ≤ hi) :
    lo ≤ (c.merge m w).mean ∧ (c.merge m w).mean ≤ hi := by
  rw [merge_mean]
  have hpos : 0 < c.weight + w := by grind
  exact affine_mem h1 h2 ⟨Rat.le_of_lt (div_pos' hw hpos), div_le_one' hpos (by grind)⟩

/-- `Centroid::add` (for a non-negative weight and a positive added weight) returns the combined
sum and leaves the centroid with the combined weight and the weighted mean. -/
theorem add_spec (c : Centroid Rat) (sum w : Rat) (hc : 0 ≤ c.weight) (hw : 0 < w) :
    (c.add sum w).2 = sum + c.weight * c.mean ∧ (c.add sum w).1.weight = c.weight + w ∧
      (c.add sum w).1.weight * (c.add sum w).1.mean = c.weight * c.mean + sum := by
  have hw0 : (w == 0) = false := by simp; grind
  have hpos : c.weight + w ≠ 0 := by grind
  have hadd : c.add sum w = (c.merge (sum / w) w, sum + c.weight * c.mean) := by
    simp [add, hw0, hw]
  rw [hadd]
  refine ⟨rfl, merge_weight .., ?_⟩
  rw [merge_moment _ _ _ hpos]
  grind

end Centroid

end TDigest
