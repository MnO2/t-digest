import TDigest.Arith
import TDigest.Size

/-!
# One compression pass, in exact arithmetic

`compress` walks a stream of centroids and greedily merges neighbours while the running weight
stays within the current bucket limit. Whatever the limits are, every merge combines a contiguous
run of the stream into its weighted mean. Hence:

* `compress_conserves` — positive weights stay positive, and the total weight and the first
  moment `Σ weight · mean` are unchanged: compression loses no mass and does not move the mean.
* `compress_means` — every resulting mean lies in any interval that contains all input means.
* `compress_sorted` — a stream sorted by mean yields centroids sorted by mean.
* `sortCentroids_means` — so the final `compressed.sort()` of `compress_sorted` and
  `merge_digests` only reorders centroids with *equal* means; the sequence of means is unchanged.
-/

namespace TDigest

/-- Total weight `Σ weight`. -/
def wsum (cs : List (Centroid Rat)) : Rat := rsum (cs.map (·.weight))

/-- First moment `Σ weight · mean`. -/
def msum (cs : List (Centroid Rat)) : Rat := rsum (cs.map fun c => c.weight * c.mean)

@[simp] theorem wsum_nil : wsum [] = 0 := rfl
@[simp] theorem wsum_cons (c : Centroid Rat) (cs : List (Centroid Rat)) :
    wsum (c :: cs) = c.weight + wsum cs := rfl
@[simp] theorem wsum_append (xs ys : List (Centroid Rat)) : wsum (xs ++ ys) = wsum xs + wsum ys := by
  simp [wsum]
theorem wsum_perm {xs ys : List (Centroid Rat)} (h : xs.Perm ys) : wsum xs = wsum ys :=
  rsum_perm (h.map _)

@[simp] theorem msum_nil : msum [] = 0 := rfl
@[simp] theorem msum_cons (c : Centroid Rat) (cs : List (Centroid Rat)) :
    msum (c :: cs) = c.weight * c.mean + msum cs := rfl
@[simp] theorem msum_append (xs ys : List (Centroid Rat)) : msum (xs ++ ys) = msum xs + msum ys := by
  simp [msum]
theorem msum_perm {xs ys : List (Centroid Rat)} (h : xs.Perm ys) : msum xs = msum ys :=
  rsum_perm (h.map _)

/-- The weight-one centroids `merge_sorted` makes of the incoming values. -/
def unitCentroids (vs : List Rat) : List (Centroid Rat) := vs.map fun v => ⟨v, 1⟩

@[simp] theorem wsum_unitCentroids (vs : List Rat) : wsum (unitCentroids vs) = vs.length := by
  induction vs with
  | nil => rfl
  | cons v vs ih =>
    simp only [unitCentroids, List.map_cons, wsum_cons, List.length_cons] at ih ⊢
    rw [ih]; simp; grind

@[simp] theorem msum_unitCentroids (vs : List Rat) : msum (unitCentroids vs) = rsum vs := by
  induction vs with
  | nil => rfl
  | cons v vs ih =>
    simp only [unitCentroids, List.map_cons, msum_cons, rsum_cons] at ih ⊢
    rw [ih]; grind

/-- All weights are positive. -/
def WeightsPos (cs : List (Centroid Rat)) : Prop := ∀ c ∈ cs, 0 < c.weight

/-- All means lie in `[lo, hi]`. -/
def MeansIn (lo hi : Rat) (cs : List (Centroid Rat)) : Prop := ∀ c ∈ cs, lo ≤ c.mean ∧ c.mean ≤ hi

/-- Sorted by mean. -/
abbrev SortedByMean (cs : List (Centroid Rat)) : Prop := cs.Pairwise fun a b => a.mean ≤ b.mean

/-! ## The greedy loop -/

theorem compressFrom_conserves (maxSize : Nat) (count : Rat) :
    ∀ (xs : List (Centroid Rat)) (curr : Centroid Rat) (w : Rat) (limit : Option Rat) (k : Nat),
      0 < curr.weight → WeightsPos xs →
      WeightsPos (compressFrom maxSize count xs curr w limit k) ∧
        wsum (compressFrom maxSize count xs curr w limit k) = curr.weight + wsum xs ∧
        msum (compressFrom maxSize count xs curr w limit k) = curr.weight * curr.mean + msum xs
  | [], curr, _, _, _, hc, _ => by
    refine ⟨fun c hc' => ?_, ?_, ?_⟩
    · simp [compressFrom] at hc'; subst hc'; exact hc
    · simp [compressFrom]
    · simp [compressFrom]
  | next :: rest, curr, w, limit, k, hc, hxs => by
    have hn : 0 < next.weight := hxs next (by simp)
    have hrest : WeightsPos rest := fun x hx => hxs x (by simp [hx])
    simp only [compressFrom]
    split
    · have hm : 0 < (curr.merge next.mean next.weight).weight := by simp; grind
      obtain ⟨h1, h2, h3⟩ := compressFrom_conserves maxSize count rest _ (w + next.weight) limit k hm hrest
      refine ⟨h1, ?_, ?_⟩
      · rw [h2]; simp; grind
      · rw [h3, Centroid.merge_moment _ _ _ (by grind)]; simp; grind
    · obtain ⟨h1, h2, h3⟩ := compressFrom_conserves maxSize count rest next (w + next.weight)
        (weightLimit k maxSize count) (k + 1) hn hrest
      refine ⟨fun c hc' => ?_, ?_, ?_⟩
      · rcases List.mem_cons.1 hc' with rfl | hc'
        · exact hc
        · exact h1 c hc'
      · simp [h2]
      · simp [h3]

theorem compressFrom_means (maxSize : Nat) (count lo hi : Rat) :
    ∀ (xs : List (Centroid Rat)) (curr : Centroid Rat) (w : Rat) (limit : Option Rat) (k : Nat),
      0 < curr.weight → WeightsPos xs → lo ≤ curr.mean ∧ curr.mean ≤ hi → MeansIn lo hi xs →
      MeansIn lo hi (compressFrom maxSize count xs curr w limit k)
  | [], curr, _, _, _, _, _, hcurr, _ => by
    intro c hc; simp [compressFrom] at hc; subst hc; exact hcurr
  | next :: rest, curr, w, limit, k, hc, hxs, hcurr, hm => by
    have hn : 0 < next.weight := hxs next (by simp)
    have hrest : WeightsPos rest := fun x hx => hxs x (by simp [hx])
    have hmrest : MeansIn lo hi rest := fun x hx => hm x (by simp [hx])
    have hnext := hm next (by simp)
    simp only [compressFrom]
    split
    · exact compressFrom_means maxSize count lo hi rest _ _ limit k (by simp; grind) hrest
        (Centroid.merge_mean_mem curr (Rat.le_of_lt hc) hn hcurr hnext) hmrest
    · intro c hc'
      rcases List.mem_cons.1 hc' with rfl | hc'
      · exact hcurr
      · exact compressFrom_means maxSize count lo hi rest next _ _ _ hn hrest hnext hmrest c hc'

theorem compressFrom_sorted (maxSize : Nat) (count : Rat) :
    ∀ (xs : List (Centroid Rat)) (curr : Centroid Rat) (w : Rat) (limit : Option Rat) (k : Nat),
      0 < curr.weight → WeightsPos xs → SortedByMean xs → (∀ x ∈ xs, curr.mean ≤ x.mean) →
      SortedByMean (compressFrom maxSize count xs curr w limit k) ∧
        ∀ c ∈ compressFrom maxSize count xs curr w limit k, curr.mean ≤ c.mean
  | [], curr, _, _, _, _, _, _, _ => by simp [compressFrom]
  | next :: rest, curr, w, limit, k, hc, hxs, hs, hle => by
    have hn : 0 < next.weight := hxs next (by simp)
    have hrest : WeightsPos rest := fun x hx => hxs x (by simp [hx])
    have hnext : curr.mean ≤ next.mean := hle next (by simp)
    obtain ⟨hnr, hsr⟩ := List.pairwise_cons.1 hs
    simp only [compressFrom]
    split
    · -- The merged mean lies between `curr.mean` and `next.mean`, hence below everything after.
      have hbetween := Centroid.merge_mean_mem curr (Rat.le_of_lt hc) hn ⟨Rat.le_refl, hnext⟩
        ⟨hnext, Rat.le_refl⟩
      obtain ⟨h1, h2⟩ := compressFrom_sorted maxSize count rest _ (w + next.weight) limit k
        (by simp; grind) hrest hsr (fun x hx => Rat.le_trans hbetween.2 (hnr x hx))
      exact ⟨h1, fun c hc' => Rat.le_trans hbetween.1 (h2 c hc')⟩
    · obtain ⟨h1, h2⟩ := compressFrom_sorted maxSize count rest next (w + next.weight)
        (weightLimit k maxSize count) (k + 1) hn hrest hsr hnr
      refine ⟨List.pairwise_cons.2 ⟨fun c hc' => Rat.le_trans hnext (h2 c hc'), h1⟩, ?_⟩
      intro c hc'
      rcases List.mem_cons.1 hc' with rfl | hc'
      · exact Rat.le_refl
      · exact Rat.le_trans hnext (h2 c hc')

/-! ## One pass -/

theorem compress_conserves (maxSize : Nat) (count : Rat) {xs : List (Centroid Rat)} (h : WeightsPos xs) :
    WeightsPos (compress maxSize count xs) ∧ wsum (compress maxSize count xs) = wsum xs ∧
      msum (compress maxSize count xs) = msum xs := by
  cases xs with
  | nil => simp [compress, WeightsPos]
  | cons first rest =>
    have := compressFrom_conserves maxSize count rest first first.weight (weightLimit 1 maxSize count) 2
      (h first (by simp)) (fun x hx => h x (by simp [hx]))
    simpa [compress] using this

theorem compress_means (maxSize : Nat) (count : Rat) {lo hi : Rat} {xs : List (Centroid Rat)}
    (h : WeightsPos xs) (hm : MeansIn lo hi xs) : MeansIn lo hi (compress maxSize count xs) := by
  cases xs with
  | nil => simp [compress, MeansIn]
  | cons first rest =>
    exact compressFrom_means maxSize count lo hi rest first _ _ _ (h first (by simp))
      (fun x hx => h x (by simp [hx])) (hm first (by simp)) (fun x hx => hm x (by simp [hx]))

theorem compress_sorted (maxSize : Nat) (count : Rat) {xs : List (Centroid Rat)} (h : WeightsPos xs)
    (hs : SortedByMean xs) : SortedByMean (compress maxSize count xs) := by
  cases xs with
  | nil => simp [compress]
  | cons first rest =>
    obtain ⟨hnr, hsr⟩ := List.pairwise_cons.1 hs
    exact (compressFrom_sorted maxSize count rest first _ _ _ (h first (by simp))
      (fun x hx => h x (by simp [hx])) hsr hnr).1

/-! ## Sorting centroids -/

theorem centroidLe_mean {a b : Centroid Rat} (h : centroidLe a b = true) : a.mean ≤ b.mean := by
  unfold centroidLe at h
  simp only [totalLe_rat] at h
  split at h
  · rename_i h'; simp at h'; exact h'.1
  · simpa using h

theorem centroidLe_total (a b : Centroid Rat) : (centroidLe a b || centroidLe b a) = true := by
  unfold centroidLe
  simp only [totalLe_rat]
  split <;> split <;> simp_all <;> grind

theorem centroidLe_trans (a b c : Centroid Rat) (h₁ : centroidLe a b = true) (h₂ : centroidLe b c = true) :
    centroidLe a c = true := by
  unfold centroidLe at *
  simp only [totalLe_rat] at *
  split at h₁ <;> split at h₂ <;> split <;> simp_all <;> grind

theorem sortCentroids_perm (cs : List (Centroid Rat)) : (sortCentroids cs).Perm cs :=
  List.mergeSort_perm _ _

theorem sortCentroids_sorted (cs : List (Centroid Rat)) : SortedByMean (sortCentroids cs) :=
  (List.pairwise_mergeSort centroidLe_trans centroidLe_total cs).imp centroidLe_mean

theorem WeightsPos.perm {xs ys : List (Centroid Rat)} (h : WeightsPos xs) (hp : ys.Perm xs) : WeightsPos ys :=
  fun c hc => h c (hp.mem_iff.1 hc)

theorem MeansIn.perm {lo hi : Rat} {xs ys : List (Centroid Rat)} (h : MeansIn lo hi xs) (hp : ys.Perm xs) :
    MeansIn lo hi ys :=
  fun c hc => h c (hp.mem_iff.1 hc)

/-- Two sorted permutations of a list of rationals are equal. -/
theorem eq_of_perm_of_sorted : ∀ {l₁ l₂ : List Rat}, l₁.Perm l₂ → l₁.Pairwise (· ≤ ·) →
    l₂.Pairwise (· ≤ ·) → l₁ = l₂
  | [], l₂, hp, _, _ => hp.nil_eq
  | a :: l₁, [], hp, _, _ => absurd hp.symm.nil_eq (by simp)
  | a :: l₁, b :: l₂, hp, h₁, h₂ => by
    obtain ⟨ha, t₁⟩ := List.pairwise_cons.1 h₁
    obtain ⟨hb, t₂⟩ := List.pairwise_cons.1 h₂
    have hab : a ≤ b := by
      rcases List.mem_cons.1 (hp.mem_iff.2 (List.mem_cons_self (a := b) (l := l₂))) with h | h
      · exact h ▸ Rat.le_refl
      · exact ha b h
    have hba : b ≤ a := by
      rcases List.mem_cons.1 (hp.mem_iff.1 (List.mem_cons_self (a := a) (l := l₁))) with h | h
      · exact h ▸ Rat.le_refl
      · exact hb a h
    have := Rat.le_antisymm hab hba
    subst this
    rw [eq_of_perm_of_sorted (List.perm_cons a |>.1 hp) t₁ t₂]

/-- **The final sort only reorders centroids with equal means**: applied to the output of a
compression pass over a sorted stream, it leaves the sequence of means unchanged. -/
theorem sortCentroids_means {cs : List (Centroid Rat)} (hs : SortedByMean cs) :
    (sortCentroids cs).map (·.mean) = cs.map (·.mean) :=
  eq_of_perm_of_sorted ((sortCentroids_perm cs).map _) (List.pairwise_map.2 (sortCentroids_sorted cs))
    (List.pairwise_map.2 hs)

end TDigest
