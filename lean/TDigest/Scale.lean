import TDigest.Arith

/-!
# The scale function

`k_to_q(k, d)` maps a centroid index `k ∈ [0, d]` to the quantile up to which the first `k`
buckets may reach: `2 (k/d)²` on the lower half and `1 - 2 (1 - k/d)²` on the upper half. It is
a continuous, increasing bijection of `[0, d]` onto `[0, 1]`, symmetric about `d / 2`, and flat
at both ends, which is what makes the buckets at the tails small.
-/

namespace TDigest

private theorem div_mono {a b d : Rat} (hd : 0 < d) (h : a ≤ b) : a / d ≤ b / d :=
  (le_div_iff' hd).2 (by rw [Rat.div_mul_cancel (by grind)]; exact h)

theorem kToQ_zero (d : Rat) : kToQ 0 d = 0 := by
  have : (0 : Rat) / d = 0 := by grind
  simp only [kToQ, this]
  split <;> grind

theorem kToQ_self {d : Rat} (hd : 0 < d) : kToQ d d = 1 := by
  have : d / d = 1 := by grind
  simp only [kToQ, this]
  split <;> grind

theorem kToQ_half {d : Rat} (hd : 0 < d) : kToQ (d / 2) d = 1 / 2 := by
  have : d / 2 / d = 1 / 2 := by grind
  simp only [kToQ, this]
  split <;> grind

/-- Symmetry about the median: `k_to_q(d - k) = 1 - k_to_q(k)`. -/
theorem kToQ_symm {k d : Rat} (hd : 0 < d) : kToQ (d - k) d = 1 - kToQ k d := by
  have : (d - k) / d = 1 - k / d := by grind
  simp only [kToQ, this]
  generalize k / d = x
  split <;> split
  · have hx : x = 1 / 2 := by grind
    subst hx; grind
  all_goals grind

/-- `k_to_q` is monotone on `[0, d]`. -/
theorem kToQ_mono {k₁ k₂ d : Rat} (hd : 0 < d) (h0 : 0 ≤ k₁) (h : k₁ ≤ k₂) (h1 : k₂ ≤ d) :
    kToQ k₁ d ≤ kToQ k₂ d := by
  have hx0 : 0 ≤ k₁ / d := div_nonneg' h0 hd
  have hxy : k₁ / d ≤ k₂ / d := div_mono hd h
  have hy1 : k₂ / d ≤ 1 := div_le_one' hd h1
  simp only [kToQ]
  generalize k₁ / d = x at hx0 hxy ⊢
  generalize k₂ / d = y at hxy hy1 ⊢
  have p1 : x * x ≤ x * y := Rat.mul_le_mul_of_nonneg_left hxy hx0
  have p2 : x * y ≤ y * y := Rat.mul_le_mul_of_nonneg_right hxy (by grind)
  have p3 : (1 - y) * (1 - y) ≤ (1 - y) * (1 - x) := Rat.mul_le_mul_of_nonneg_left (by grind) (by grind)
  have p4 : (1 - y) * (1 - x) ≤ (1 - x) * (1 - x) := Rat.mul_le_mul_of_nonneg_right (by grind) (by grind)
  split <;> split
  · grind
  · grind
  · -- `x < 1/2 ≤ y`: both values are on either side of `1/2`.
    have q1 : x * x ≤ x * (1 / 2) := Rat.mul_le_mul_of_nonneg_left (by grind) hx0
    have q2 : (1 - y) * (1 - y) ≤ (1 - y) * (1 / 2) := Rat.mul_le_mul_of_nonneg_left (by grind) (by grind)
    grind
  · grind

/-- `k_to_q` maps `[0, d]` into `[0, 1]`. -/
theorem kToQ_mem {k d : Rat} (hd : 0 < d) (h0 : 0 ≤ k) (h1 : k ≤ d) : 0 ≤ kToQ k d ∧ kToQ k d ≤ 1 :=
  ⟨kToQ_zero d ▸ kToQ_mono hd Rat.le_refl h0 h1, kToQ_self hd ▸ kToQ_mono hd h0 h1 Rat.le_refl⟩

/-- The bucket limits `weight_limit(1), weight_limit(2), …` increase, and all but the last
(infinite) one are at most `count`. -/
theorem weightLimit_mono {k₁ k₂ maxSize : Nat} {count : Rat} (hc : 0 ≤ count) (h : k₁ ≤ k₂)
    (h₂ : k₂ < maxSize) :
    ∃ l₁ l₂, weightLimit k₁ maxSize count = some l₁ ∧ weightLimit k₂ maxSize count = some l₂ ∧
      l₁ ≤ l₂ ∧ l₂ ≤ count := by
  have hd : (0 : Rat) < maxSize := by
    have : (0 : Rat) < ((maxSize : Nat) : Rat) := by
      rw [show (0 : Rat) = ((0 : Nat) : Rat) from rfl, Rat.natCast_lt_natCast]; omega
    exact this
  have c1 : ((k₁ : Nat) : Rat) ≤ k₂ := Rat.natCast_le_natCast.2 h
  have c2 : ((k₂ : Nat) : Rat) ≤ maxSize := Rat.natCast_le_natCast.2 (by omega)
  have c0 : (0 : Rat) ≤ k₁ := Rat.natCast_nonneg
  refine ⟨kToQ (k₁ : Rat) maxSize * count, kToQ (k₂ : Rat) maxSize * count, by simp [weightLimit]; omega,
    by simp [weightLimit]; omega, ?_, ?_⟩
  · exact Rat.mul_le_mul_of_nonneg_right (kToQ_mono hd c0 c1 c2) hc
  · have := (kToQ_mem hd (Rat.le_trans c0 c1) c2).2
    have := Rat.mul_le_mul_of_nonneg_right this hc
    grind

end TDigest
