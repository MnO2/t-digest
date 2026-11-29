import TDigest.Ingest

/-!
# Index arithmetic for the query proofs

`before cs i` is the weight of the first `i` centroids. With positive weights it is strictly
increasing, so every rank `r ∈ [0, total)` falls into exactly one centroid: the `i` with
`before i ≤ r < before (i + 1)`. Both loops of `estimate_quantile` (left to right for `q <= 0.5`,
right to left for `q > 0.5`) find this `i`, and so does the binary search of `quantiles`.
-/

namespace TDigest

open Digest

/-- Weight of the first `i` centroids. -/
def before (cs : List (Centroid Rat)) (i : Nat) : Rat := wsum (cs.take i)

@[simp] theorem before_zero (cs : List (Centroid Rat)) : before cs 0 = 0 := by simp [before]

theorem before_cons_succ (c : Centroid Rat) (cs : List (Centroid Rat)) (i : Nat) :
    before (c :: cs) (i + 1) = c.weight + before cs i := by
  simp [before]

theorem centroidAt_eq {cs : List (Centroid Rat)} {i : Nat} (h : i < cs.length) : centroidAt cs i = cs[i] := by
  simp [centroidAt, List.getD_eq_getElem?_getD, h]

theorem centroidAt_mem {cs : List (Centroid Rat)} {i : Nat} (h : i < cs.length) : centroidAt cs i ∈ cs := by
  rw [centroidAt_eq h]; exact List.getElem_mem h

@[simp] theorem centroidAt_cons_zero (c : Centroid Rat) (cs : List (Centroid Rat)) :
    centroidAt (c :: cs) 0 = c := rfl

@[simp] theorem centroidAt_cons_succ (c : Centroid Rat) (cs : List (Centroid Rat)) (i : Nat) :
    centroidAt (c :: cs) (i + 1) = centroidAt cs i := rfl

theorem before_succ {cs : List (Centroid Rat)} {i : Nat} (h : i < cs.length) :
    before cs (i + 1) = before cs i + (centroidAt cs i).weight := by
  induction cs generalizing i with
  | nil => simp at h
  | cons c cs ih =>
    cases i with
    | zero => simp [before]; grind
    | succ i =>
      rw [before_cons_succ, before_cons_succ, ih (by simp at h; omega)]
      simp; grind

theorem before_length (cs : List (Centroid Rat)) : before cs cs.length = wsum cs := by
  simp [before]

theorem before_of_length_le {cs : List (Centroid Rat)} {i : Nat} (h : cs.length ≤ i) : before cs i = wsum cs := by
  simp [before, List.take_of_length_le h]

theorem before_nonneg {cs : List (Centroid Rat)} (hw : WeightsPos cs) (i : Nat) : 0 ≤ before cs i := by
  induction cs generalizing i with
  | nil => simp [before]
  | cons c cs ih =>
    cases i with
    | zero => simp
    | succ i =>
      rw [before_cons_succ]
      have := ih (fun x hx => hw x (by simp [hx])) i
      have := hw c (by simp)
      grind

theorem before_lt_succ {cs : List (Centroid Rat)} (hw : WeightsPos cs) {i : Nat} (h : i < cs.length) :
    before cs i < before cs (i + 1) := by
  rw [before_succ h]
  have := hw _ (centroidAt_mem h)
  grind

theorem before_mono {cs : List (Centroid Rat)} (hw : WeightsPos cs) {i j : Nat} (hij : i ≤ j) :
    before cs i ≤ before cs j := by
  obtain ⟨k, rfl⟩ := Nat.exists_eq_add_of_le hij
  induction k with
  | zero => exact Rat.le_refl
  | succ k ih =>
    have ih := ih (by omega)
    by_cases hk : i + k < cs.length
    · have := before_lt_succ hw hk
      rw [← Nat.add_assoc]; grind
    · rw [← Nat.add_assoc, before_of_length_le (by omega : cs.length ≤ i + k + 1)]
      rw [before_of_length_le (by omega : cs.length ≤ i + k)] at ih
      exact ih

theorem before_strictMono {cs : List (Centroid Rat)} (hw : WeightsPos cs) {i j : Nat} (hij : i < j)
    (hj : j ≤ cs.length) : before cs i < before cs j := by
  have := before_lt_succ hw (show i < cs.length by omega)
  have := before_mono hw (show i + 1 ≤ j by omega)
  grind

/-- At most one centroid contains a given rank. -/
theorem pos_unique {cs : List (Centroid Rat)} (hw : WeightsPos cs) {r : Rat} {i j : Nat}
    (h₁ : before cs i ≤ r ∧ r < before cs (i + 1)) (h₂ : before cs j ≤ r ∧ r < before cs (j + 1)) :
    i = j := by
  rcases Nat.lt_trichotomy i j with h | h | h
  · have := before_mono hw (show i + 1 ≤ j by omega); grind
  · exact h
  · have := before_mono hw (show j + 1 ≤ i by omega); grind

/-! ## The two loops of `estimate_quantile` -/

theorem scanLeft_spec (rank : Rat) (dflt : Nat) :
    ∀ (cs : List (Centroid Rat)) (k : Nat) (t : Rat), WeightsPos cs → t ≤ rank → rank < t + wsum cs →
      ∃ i < cs.length, scanLeft rank dflt cs k t = (k + i, t + before cs i) ∧
        before cs i ≤ rank - t ∧ rank - t < before cs (i + 1)
  | [], _, t, _, h₁, h₂ => by simp at h₂; grind
  | c :: cs, k, t, hw, h₁, h₂ => by
    simp only [scanLeft]
    split
    · exact ⟨0, by simp, by simp; grind, by simp; grind, by simp [before]; grind⟩
    · rename_i hge
      have hc := hw c (by simp)
      obtain ⟨i, hi, he, hb₁, hb₂⟩ := scanLeft_spec rank dflt cs (k + 1) (t + c.weight)
        (fun x hx => hw x (by simp [hx])) (by grind) (by simp at h₂; grind)
      refine ⟨i + 1, by simp; omega, ?_, ?_, ?_⟩
      · rw [he, before_cons_succ]; simp; constructor <;> grind
      · rw [before_cons_succ]; grind
      · rw [before_cons_succ]; grind

theorem scanRight_spec (rank : Rat) :
    ∀ (rs : List (Centroid Rat)) (k : Nat) (t : Rat), WeightsPos rs → t - wsum rs ≤ rank → rank < t →
      k + 1 = rs.length →
      ∃ j < rs.length, scanRight rank rs k t = (k - j, t - wsum (rs.take (j + 1))) ∧
        t - wsum (rs.take (j + 1)) ≤ rank ∧ rank < t - wsum (rs.take j)
  | [], _, _, _, _, _, h => by simp at h
  | r :: rs, k, t, hw, h₁, h₂, hk => by
    simp only [scanRight]
    split
    · exact ⟨0, by simp, by simp; grind, by simp; grind, by simp; grind⟩
    · rename_i hlt
      have hr := hw r (by simp)
      have hne : rs ≠ [] := by rintro rfl; simp at h₁; grind
      have hlen : 0 < rs.length := List.length_pos_iff.2 hne
      obtain ⟨j, hj, he, hb₁, hb₂⟩ := scanRight_spec rank rs (k - 1) (t - r.weight)
        (fun x hx => hw x (by simp [hx])) (by simp at h₁; grind) (by grind) (by simp at hk; omega)
      refine ⟨j + 1, by simp; omega, ?_, ?_, ?_⟩
      · rw [he]; simp only [List.take_succ_cons, wsum_cons]; simp; constructor
        · omega
        · grind
      · simp only [List.take_succ_cons, wsum_cons]; grind
      · simp only [List.take_succ_cons, wsum_cons]; grind

/-- The weight of the last `j` centroids. -/
theorem wsum_take_reverse (cs : List (Centroid Rat)) (j : Nat) :
    wsum (cs.reverse.take j) = wsum cs - before cs (cs.length - j) := by
  rw [List.take_reverse, wsum_perm (List.reverse_perm _)]
  have := congrArg wsum (List.take_append_drop (cs.length - j) cs)
  rw [wsum_append] at this
  simp only [before]
  grind

/-- **Both loops find the same centroid**: the one whose rank interval contains `rank`, and the
weight before it. -/
theorem scan_spec {cs : List (Centroid Rat)} (hw : WeightsPos cs) {rank : Rat} (h₀ : 0 ≤ rank)
    (h₁ : rank < wsum cs) :
    ∃ i < cs.length, before cs i ≤ rank ∧ rank < before cs (i + 1) ∧
      scanLeft rank (cs.length - 1) cs 0 0 = (i, before cs i) ∧
      scanRight rank cs.reverse (cs.length - 1) (wsum cs) = (i, before cs i) := by
  obtain ⟨i, hi, hl, hb₁, hb₂⟩ := scanLeft_spec rank (cs.length - 1) cs 0 0 hw (by grind) (by grind)
  have hne : cs ≠ [] := by rintro rfl; simp at h₁; grind
  have hlen : 0 < cs.length := List.length_pos_iff.2 hne
  obtain ⟨j, hj, hr, hc₁, hc₂⟩ := scanRight_spec rank cs.reverse (cs.length - 1) (wsum cs)
    (fun x hx => hw x (List.mem_reverse.1 hx)) (by rw [wsum_perm (List.reverse_perm _)]; grind) h₁
    (by simp; omega)
  simp only [List.length_reverse] at hj
  rw [wsum_take_reverse cs _] at hr hc₁
  rw [wsum_take_reverse cs _] at hc₂
  have hsub : cs.length - (j + 1) = cs.length - 1 - j := by omega
  rw [hsub] at hr hc₁
  have hsub' : cs.length - j = cs.length - 1 - j + 1 := by omega
  rw [hsub'] at hc₂
  have hij : i = cs.length - 1 - j :=
    pos_unique hw (r := rank) ⟨by grind, by grind⟩ ⟨by grind, by grind⟩
  refine ⟨i, hi, by grind, by grind, by rw [hl]; simp only [Nat.zero_add, Prod.mk.injEq, true_and]; grind, ?_⟩
  rw [hr, hij]
  simp; grind

end TDigest
