import TDigest.Compress

/-!
# Ingestion preserves the digest invariant

A digest that has ingested the samples `xs` (in any order and through any mix of the batch,
buffered and merge APIs) satisfies `Inv d xs`:

* its centroids `Summarizes` the samples: positive weights adding up to the number of samples,
  a first moment `Σ weight · mean` equal to the sum of the samples, and every mean within the
  range of the samples;
* they are sorted by mean and there are at most `max_size` of them;
* `count`, `sum`, `min` and `max` are exactly the count, sum, least and greatest sample.

`BufInv d xs` is the same for a digest with buffered values: the centroids summarize the
flushed samples, the buffer holds the rest, and the statistics already cover all of them.

The theorems of this file establish these invariants for every constructor and every ingestion
operation. Note what is *not* needed: `merge_sorted` needs sorted input only to get `min` and
`max` right, and nothing depends on how values are split into batches or how digests are merged.
-/

namespace TDigest

/-- `m` lies in every interval that contains all the samples `xs`. -/
def InHull (m : Rat) (xs : List Rat) : Prop :=
  ∀ lo hi, (∀ x ∈ xs, lo ≤ x ∧ x ≤ hi) → lo ≤ m ∧ m ≤ hi

theorem InHull.mono {m : Rat} {xs ys : List Rat} (h : InHull m xs) (hsub : ∀ x ∈ xs, x ∈ ys) :
    InHull m ys :=
  fun lo hi hb => h lo hi fun x hx => hb x (hsub x hx)

theorem inHull_of_mem {x : Rat} {xs : List Rat} (h : x ∈ xs) : InHull x xs := fun _ _ hb => hb x h

/-- The centroids are an exact summary of the samples `xs`. -/
structure Summarizes (cs : List (Centroid Rat)) (xs : List Rat) : Prop where
  weight_pos : WeightsPos cs
  weight_eq : wsum cs = xs.length
  moment_eq : msum cs = rsum xs
  mean_mem : ∀ c ∈ cs, InHull c.mean xs

/-- `min` and `max` are the least and the greatest sample, and both are `None` without samples. -/
def Extrema : Option Rat → Option Rat → List Rat → Prop
  | some lo, some hi, xs => lo ∈ xs ∧ hi ∈ xs ∧ ∀ x ∈ xs, lo ≤ x ∧ x ≤ hi
  | none, none, xs => xs = []
  | _, _, _ => False

/-- **The invariant of a flushed digest** that has ingested the samples `xs`. -/
structure Inv (d : Digest Rat) (xs : List Rat) : Prop where
  summarizes : Summarizes d.centroids xs
  sorted : SortedByMean d.centroids
  length_le : d.centroids.length ≤ d.maxSize
  maxSize_pos : 0 < d.maxSize
  buffer_nil : d.buffer = []
  count_eq : d.count = xs.length
  sum_eq : d.sum = rsum xs
  extrema : Extrema d.min d.max xs

/-- **The invariant of a digest with buffered values**: the centroids summarize the samples
`ys` that have been flushed, the buffer holds the others. -/
structure BufInv (d : Digest Rat) (xs : List Rat) : Prop where
  sorted : SortedByMean d.centroids
  length_le : d.centroids.length ≤ d.maxSize
  maxSize_pos : 0 < d.maxSize
  count_eq : d.count = xs.length
  sum_eq : d.sum = rsum xs
  extrema : Extrema d.min d.max xs
  flushed : ∃ ys, xs.Perm (ys ++ d.buffer) ∧ Summarizes d.centroids ys

/-- What `merge_digests` and `TDigest::new` need of their input: like `Inv`, but the centroids need
be neither sorted nor at most `max_size`. -/
structure Represents (d : Digest Rat) (xs : List Rat) : Prop where
  summarizes : Summarizes d.centroids xs
  maxSize_pos : 0 < d.maxSize
  count_eq : d.count = xs.length
  sum_eq : d.sum = rsum xs
  extrema : Extrema d.min d.max xs

/-! ## Basic facts -/

theorem Summarizes.nil : Summarizes [] [] :=
  ⟨fun _ h => by simp at h, by simp, rfl, fun _ h => by simp at h⟩

theorem Summarizes.perm {cs : List (Centroid Rat)} {xs ys : List Rat} (h : Summarizes cs xs)
    (hp : xs.Perm ys) : Summarizes cs ys :=
  ⟨h.weight_pos, hp.length_eq ▸ h.weight_eq, rsum_perm hp ▸ h.moment_eq,
    fun c hc => (h.mean_mem c hc).mono fun _ hx => hp.mem_iff.1 hx⟩

theorem Summarizes.perm_left {cs ds : List (Centroid Rat)} {xs : List Rat} (h : Summarizes cs xs)
    (hp : ds.Perm cs) : Summarizes ds xs :=
  ⟨h.weight_pos.perm hp, wsum_perm hp ▸ h.weight_eq, msum_perm hp ▸ h.moment_eq,
    fun c hc => h.mean_mem c (hp.mem_iff.1 hc)⟩

theorem Summarizes.append {cs ds : List (Centroid Rat)} {xs ys : List Rat} (h₁ : Summarizes cs xs)
    (h₂ : Summarizes ds ys) : Summarizes (cs ++ ds) (xs ++ ys) where
  weight_pos c hc := by
    rcases List.mem_append.1 hc with hc | hc
    · exact h₁.weight_pos c hc
    · exact h₂.weight_pos c hc
  weight_eq := by simp [h₁.weight_eq, h₂.weight_eq]
  moment_eq := by simp [h₁.moment_eq, h₂.moment_eq]
  mean_mem c hc := by
    rcases List.mem_append.1 hc with hc | hc
    · exact (h₁.mean_mem c hc).mono fun _ hx => List.mem_append_left _ hx
    · exact (h₂.mean_mem c hc).mono fun _ hx => List.mem_append_right _ hx

theorem Summarizes.units (vs : List Rat) : Summarizes (unitCentroids vs) vs where
  weight_pos c hc := by
    simp only [unitCentroids, List.mem_map] at hc
    obtain ⟨_, _, rfl⟩ := hc
    show (0 : Rat) < 1
    grind
  weight_eq := by simp
  moment_eq := by simp
  mean_mem c hc := by
    simp only [unitCentroids, List.mem_map] at hc
    obtain ⟨v, hv, rfl⟩ := hc
    exact inHull_of_mem hv

theorem Summarizes.compress {cs : List (Centroid Rat)} {xs : List Rat} (h : Summarizes cs xs)
    (maxSize : Nat) (count : Rat) : Summarizes (TDigest.compress maxSize count cs) xs := by
  obtain ⟨h1, h2, h3⟩ := compress_conserves maxSize count h.weight_pos
  refine ⟨h1, h2 ▸ h.weight_eq, h3 ▸ h.moment_eq, fun c hc lo hi hb => ?_⟩
  exact compress_means maxSize count h.weight_pos (fun c' hc' => h.mean_mem c' hc' lo hi hb) c hc

theorem Summarizes.sort {cs : List (Centroid Rat)} {xs : List Rat} (h : Summarizes cs xs) :
    Summarizes (sortCentroids cs) xs :=
  h.perm_left (sortCentroids_perm cs)

theorem wsum_pos {cs : List (Centroid Rat)} (h : WeightsPos cs) (hne : cs ≠ []) : 0 < wsum cs := by
  induction cs with
  | nil => exact absurd rfl hne
  | cons c cs ih =>
    simp only [wsum_cons]
    have hc := h c (by simp)
    by_cases hcs : cs = []
    · subst hcs; simp; grind
    · have := ih (fun x hx => h x (by simp [hx])) hcs
      grind

/-- A summary is empty exactly when there are no samples. -/
theorem Summarizes.eq_nil_iff {cs : List (Centroid Rat)} {xs : List Rat} (h : Summarizes cs xs) :
    cs = [] ↔ xs = [] := by
  constructor
  · intro hc
    have := h.weight_eq
    rw [hc] at this
    simpa [eq_comm] using this
  · intro hx
    cases cs with
    | nil => rfl
    | cons c cs =>
      have := wsum_pos h.weight_pos (List.cons_ne_nil c cs)
      rw [h.weight_eq, hx] at this
      simp at this

theorem Extrema.perm {lo hi : Option Rat} {xs ys : List Rat} (h : Extrema lo hi xs) (hp : xs.Perm ys) :
    Extrema lo hi ys := by
  match lo, hi, h with
  | some _, some _, ⟨h1, h2, h3⟩ =>
    exact ⟨hp.mem_iff.1 h1, hp.mem_iff.1 h2, fun x hx => h3 x (hp.mem_iff.2 hx)⟩
  | none, none, h =>
    simp only [Extrema] at h ⊢
    subst h
    exact hp.nil_eq.symm

/-- With samples, both extrema are present. -/
theorem Extrema.exists_some {lo hi : Option Rat} {xs : List Rat} (h : Extrema lo hi xs) (hne : xs ≠ []) :
    ∃ l u, lo = some l ∧ hi = some u ∧ l ∈ xs ∧ u ∈ xs ∧ ∀ x ∈ xs, l ≤ x ∧ x ≤ u := by
  match lo, hi, h with
  | some l, some u, ⟨h1, h2, h3⟩ => exact ⟨l, u, rfl, rfl, h1, h2, h3⟩
  | none, none, h => exact absurd h hne

/-- Without samples, both extrema are `None`. -/
theorem Extrema.eq_none {lo hi : Option Rat} {xs : List Rat} (h : Extrema lo hi xs) (hx : xs = []) :
    lo = none ∧ hi = none := by
  match lo, hi, h with
  | some _, some _, ⟨h1, _, _⟩ => subst hx; simp at h1
  | none, none, _ => exact ⟨rfl, rfl⟩

/-- Appending one sample, as `push` does. -/
theorem extrema_record {d : Digest Rat} {xs : List Rat} (h : Extrema d.min d.max xs) (v : Rat) :
    Extrema (d.record v).min (d.record v).max (xs ++ [v]) := by
  rcases d with ⟨cs, n, s, c, hi, lo, b⟩
  simp only at h
  simp only [Digest.record]
  cases lo <;> cases hi
  · simp only [Extrema] at h
    subst h
    show Extrema (some v) (some v) ([] ++ [v])
    exact ⟨by simp, by simp, fun x hx => by simp at hx; subst hx; exact ⟨Rat.le_refl, Rat.le_refl⟩⟩
  · simp [Extrema] at h
  · simp [Extrema] at h
  · rename_i l u
    obtain ⟨hl, hu, hb⟩ := h
    show Extrema (some (fmin l v)) (some (fmax u v)) (xs ++ [v])
    refine ⟨?_, ?_, fun x hx => ?_⟩
    · rcases fmin_eq_or l v with e | e <;> rw [e] <;> simp [hl]
    · rcases fmax_eq_or u v with e | e <;> rw [e] <;> simp [hu]
    · rcases List.mem_append.1 hx with hx | hx
      · exact ⟨Rat.le_trans (fmin_le_left _ _) (hb x hx).1, Rat.le_trans (hb x hx).2 (le_fmax_left _ _)⟩
      · simp at hx; subst hx; exact ⟨fmin_le_right _ _, le_fmax_right _ _⟩

/-- Appending a nonempty batch with extrema `l` and `u`, as `merge_digests` does. -/
theorem extrema_mergeStep {acc : Digest.MergeAcc Rat} {xs ys : List Rat} {d : Digest Rat}
    (ha : Extrema acc.min acc.max xs) {l u : Rat} (hlo : d.min = some l) (hhi : d.max = some u)
    (hl : l ∈ ys) (hu : u ∈ ys) (hb : ∀ y ∈ ys, l ≤ y ∧ y ≤ u) (hpos : 0 < d.count) :
    Extrema (Digest.mergeStep acc d).min (Digest.mergeStep acc d).max (xs ++ ys) := by
  rcases acc with ⟨cs, c, s, amin, amax⟩
  simp only at ha
  simp only [Digest.mergeStep, hpos, ↓reduceIte, hlo, hhi, Option.getD_some]
  cases amin <;> cases amax
  · simp only [Extrema] at ha
    subst ha
    show Extrema (some l) (some u) ([] ++ ys)
    exact ⟨by simpa using hl, by simpa using hu, fun x hx => hb x (by simpa using hx)⟩
  · simp [Extrema] at ha
  · simp [Extrema] at ha
  · rename_i l' u'
    obtain ⟨hl', hu', hb'⟩ := ha
    show Extrema (some (fmin l' l)) (some (fmax u' u)) (xs ++ ys)
    refine ⟨?_, ?_, fun x hx => ?_⟩
    · rcases fmin_eq_or l' l with e | e <;> rw [e] <;> simp [hl, hl']
    · rcases fmax_eq_or u' u with e | e <;> rw [e] <;> simp [hu, hu']
    · rcases List.mem_append.1 hx with hx | hx
      · exact ⟨Rat.le_trans (fmin_le_left _ _) (hb' x hx).1, Rat.le_trans (hb' x hx).2 (le_fmax_left _ _)⟩
      · exact ⟨Rat.le_trans (fmin_le_right _ _) (hb x hx).1, Rat.le_trans (hb x hx).2 (le_fmax_right _ _)⟩

theorem Inv.represents {d : Digest Rat} {xs : List Rat} (h : Inv d xs) : Represents d xs :=
  ⟨h.summarizes, h.maxSize_pos, h.count_eq, h.sum_eq, h.extrema⟩

theorem Inv.perm {d : Digest Rat} {xs ys : List Rat} (h : Inv d xs) (hp : xs.Perm ys) : Inv d ys :=
  ⟨h.summarizes.perm hp, h.sorted, h.length_le, h.maxSize_pos, h.buffer_nil, hp.length_eq ▸ h.count_eq,
    rsum_perm hp ▸ h.sum_eq, h.extrema.perm hp⟩

theorem Inv.bufInv {d : Digest Rat} {xs : List Rat} (h : Inv d xs) : BufInv d xs :=
  ⟨h.sorted, h.length_le, h.maxSize_pos, h.count_eq, h.sum_eq, h.extrema,
    ⟨xs, by simp [h.buffer_nil], h.summarizes⟩⟩

/-- Every centroid mean lies between `min` and `max`. -/
theorem Inv.mean_mem {d : Digest Rat} {xs : List Rat} (h : Inv d xs) {lo hi : Rat} (hlo : d.min = some lo)
    (hhi : d.max = some hi) : ∀ c ∈ d.centroids, lo ≤ c.mean ∧ c.mean ≤ hi := by
  have he := h.extrema
  rw [hlo, hhi] at he
  exact fun c hc => h.summarizes.mean_mem c hc lo hi he.2.2

/-! ## Construction -/

theorem inv_empty {maxSize : Nat} (h : 0 < maxSize) : Inv (Digest.empty maxSize) [] :=
  ⟨Summarizes.nil, List.Pairwise.nil, by simp [Digest.empty], h, rfl, by simp [Digest.empty], rfl, rfl⟩

/-- The common core of `merge_sorted` and `flush`. -/
theorem inv_compressSorted {d : Digest Rat} {ys vs xs : List Rat} {count sum : Rat}
    {min max : Option Rat} (hpos : 0 < d.maxSize) (hs : Summarizes d.centroids ys)
    (hperm : xs.Perm (ys ++ vs)) (hc : count = xs.length) (hsum : sum = rsum xs) (he : Extrema min max xs) :
    Inv (d.compressSorted vs count min max sum) xs where
  summarizes := by
    have hstream := (hs.append (Summarizes.units vs)).perm_left
      (List.merge_perm_append (fun (c x : Centroid Rat) => decide (c.mean < x.mean)))
    exact ((hstream.compress d.maxSize count).sort).perm hperm.symm
  sorted := sortCentroids_sorted _
  length_le := Digest.compressSorted_length_le d hpos ..
  maxSize_pos := hpos
  buffer_nil := rfl
  count_eq := hc
  sum_eq := hsum
  extrema := he

theorem sorted_head_le {a : Rat} {l : List Rat} (h : (a :: l).Pairwise (· ≤ ·)) :
    ∀ x ∈ a :: l, a ≤ x := by
  intro x hx
  rcases List.mem_cons.1 hx with rfl | hx
  · exact Rat.le_refl
  · exact List.rel_of_pairwise_cons h hx

theorem sorted_le_getLast : ∀ {l : List Rat} (_ : l.Pairwise (· ≤ ·)) (hne : l ≠ []), ∀ x ∈ l, x ≤ l.getLast hne
  | [a], _, _, x, hx => by simp at hx; subst hx; exact Rat.le_refl
  | a :: b :: t, h, _, x, hx => by
    rw [List.getLast_cons (by simp)]
    rcases List.mem_cons.1 hx with rfl | hx
    · exact List.rel_of_pairwise_cons h (List.getLast_mem _)
    · exact sorted_le_getLast (List.pairwise_cons.1 h).2 (by simp) x hx

theorem extrema_append_sorted {lo hi : Option Rat} {xs : List Rat} {first : Rat} {rest : List Rat}
    (he : Extrema lo hi xs) (hs : (first :: rest).Pairwise (· ≤ ·)) (count : Rat)
    (hcount : count = xs.length) :
    Extrema (some (if 0 < count then fmin (lo.getD 0) first else first))
      (some (if 0 < count then fmax (hi.getD 0) ((first :: rest).getLast (List.cons_ne_nil _ _)) else
        (first :: rest).getLast (List.cons_ne_nil _ _)))
      (xs ++ first :: rest) := by
  have hhead := sorted_head_le hs
  have hlast := sorted_le_getLast hs (List.cons_ne_nil _ _)
  have hmem := List.getLast_mem (List.cons_ne_nil first rest)
  by_cases hx : xs = []
  · subst hx
    have : ¬ (0 < count) := by simp [hcount]
    simp only [this, ↓reduceIte, List.nil_append, Extrema]
    exact ⟨by simp, hmem, fun x hx => ⟨hhead x hx, hlast x hx⟩⟩
  · have hpos : 0 < count := by
      rw [hcount]; exact Rat.natCast_pos.2 (List.length_pos_iff.2 hx)
    simp only [hpos, ↓reduceIte]
    match lo, hi, he with
    | some l, some h, ⟨hl, hh, hb⟩ =>
      refine ⟨?_, ?_, fun x hx' => ?_⟩
      · rcases fmin_eq_or l first with e | e <;> rw [Option.getD_some, e] <;> simp [hl]
      · rcases fmax_eq_or h ((first :: rest).getLast (List.cons_ne_nil _ _)) with e | e <;>
          rw [Option.getD_some, e]
        · simp [hh]
        · exact List.mem_append_right _ hmem
      · simp only [Option.getD_some]
        rcases List.mem_append.1 hx' with hx' | hx'
        · exact ⟨Rat.le_trans (fmin_le_left _ _) (hb x hx').1, Rat.le_trans (hb x hx').2 (le_fmax_left _ _)⟩
        · exact ⟨Rat.le_trans (fmin_le_right _ _) (hhead x hx'),
            Rat.le_trans (hlast x hx') (le_fmax_right _ _)⟩
    | none, none, h => exact absurd h hx

/-- **`merge_sorted`** of ascending values. -/
theorem inv_mergeSorted {d : Digest Rat} {xs vs : List Rat} (hd : Inv d xs) (hs : vs.Pairwise (· ≤ ·)) :
    Inv (d.mergeSorted vs) (xs ++ vs) := by
  cases vs with
  | nil => simpa [Digest.mergeSorted] using hd
  | cons first rest =>
    simp only [Digest.mergeSorted]
    apply inv_compressSorted hd.maxSize_pos hd.summarizes (List.Perm.refl _)
    · rw [hd.count_eq]; simp
    · rw [hd.sum_eq, sumValues_eq]; simp
    · exact extrema_append_sorted hd.extrema hs d.count hd.count_eq

theorem sortValues_perm (vs : List Rat) : (sortValues vs).Perm vs := List.mergeSort_perm _ _

theorem sortValues_sorted (vs : List Rat) : (sortValues vs).Pairwise (· ≤ ·) := by
  have := List.pairwise_mergeSort (le := F64Ops.totalLe) (fun a b c h₁ h₂ => by simp at *; grind)
    (fun a b => by simp; grind) vs
  exact this.imp fun h => by simpa using h

/-- **`merge_unsorted`**. -/
theorem inv_mergeUnsorted {d : Digest Rat} {xs : List Rat} (hd : Inv d xs) (vs : List Rat) :
    Inv (d.mergeUnsorted vs) (xs ++ vs) :=
  (inv_mergeSorted hd (sortValues_sorted vs)).perm ((sortValues_perm vs).append_left xs)

/-- **`flush`** turns the buffered invariant into the flushed one. -/
theorem inv_flush {d : Digest Rat} {xs : List Rat} (hd : BufInv d xs) : Inv d.flush xs := by
  obtain ⟨ys, hp, hs⟩ := hd.flushed
  unfold Digest.flush
  split
  · rename_i hb
    rw [hb, List.append_nil] at hp
    exact ⟨hs.perm hp.symm, hd.sorted, hd.length_le, hd.maxSize_pos, hb, hd.count_eq, hd.sum_eq,
      hd.extrema⟩
  · exact inv_compressSorted hd.maxSize_pos hs (hp.trans ((sortValues_perm _).symm.append_left ys))
      hd.count_eq hd.sum_eq hd.extrema

theorem bufInv_record {d : Digest Rat} {xs : List Rat} (hd : BufInv d xs) (v : Rat) :
    BufInv (d.record v) (xs ++ [v]) where
  sorted := hd.sorted
  length_le := hd.length_le
  maxSize_pos := hd.maxSize_pos
  count_eq := by simp [Digest.record, hd.count_eq]
  sum_eq := by simp [Digest.record, hd.sum_eq]; grind
  extrema := extrema_record hd.extrema v
  flushed := by
    obtain ⟨ys, hp, hs⟩ := hd.flushed
    exact ⟨ys, by simpa [Digest.record] using hp.append_right [v], hs⟩

/-- **`push`**. -/
theorem bufInv_push {d : Digest Rat} {xs : List Rat} (hd : BufInv d xs) (v : Rat) :
    BufInv (d.push v) (xs ++ [v]) := by
  simp only [Digest.push]
  split
  · exact (inv_flush (bufInv_record hd v)).bufInv
  · exact bufInv_record hd v

/-- **`extend_values`** (and `Extend<f64>`, which calls it). -/
theorem bufInv_extendValues {d : Digest Rat} {xs : List Rat} (hd : BufInv d xs) (vs : List Rat) :
    BufInv (d.extendValues vs) (xs ++ vs) := by
  induction vs generalizing d xs with
  | nil => simpa [Digest.extendValues] using hd
  | cons v vs ih =>
    have := ih (bufInv_push hd v)
    simpa [Digest.extendValues] using this

/-! ## Merging digests -/

/-- The invariant of the accumulator of `merge_digests`. -/
structure AccInv (acc : Digest.MergeAcc Rat) (xs : List Rat) : Prop where
  summarizes : Summarizes acc.centroids xs
  count_eq : acc.count = xs.length
  sum_eq : acc.sum = rsum xs
  extrema : Extrema acc.min acc.max xs

theorem accInv_step {acc : Digest.MergeAcc Rat} {xs ys : List Rat} {d : Digest Rat} (ha : AccInv acc xs)
    (hd : Represents d ys) : AccInv (Digest.mergeStep acc d) (xs ++ ys) := by
  unfold Digest.mergeStep
  split
  · rename_i hpos
    have hys : ys ≠ [] := by
      intro h; rw [hd.count_eq, h] at hpos; simp at hpos
    obtain ⟨l, u, hlo, hhi, hl, hu, hb⟩ := hd.extrema.exists_some hys
    have hex := extrema_mergeStep ha.extrema hlo hhi hl hu hb hpos
    simp only [Digest.mergeStep, hpos, ↓reduceIte] at hex
    exact ⟨ha.summarizes.append hd.summarizes, by simp [ha.count_eq, hd.count_eq],
      by simp [ha.sum_eq, hd.sum_eq], hex⟩
  · rename_i hpos
    have hys : ys = [] := by
      have h0 : (ys.length : Rat) = 0 := by
        rw [← hd.count_eq]
        have : 0 ≤ d.count := by rw [hd.count_eq]; exact Rat.natCast_nonneg
        grind
      simpa using h0
    subst hys
    simpa using ha

theorem accInv_foldl (ps : List (Digest Rat × List Rat)) (h : ∀ p ∈ ps, Represents p.1 p.2) :
    ∀ (acc : Digest.MergeAcc Rat) (xs : List Rat), AccInv acc xs →
      AccInv ((ps.map Prod.fst).foldl Digest.mergeStep acc) (xs ++ (ps.map Prod.snd).flatten) := by
  induction ps with
  | nil => intro acc xs ha; simpa using ha
  | cons p ps ih =>
    intro acc xs ha
    have := ih (fun q hq => h q (by simp [hq])) _ _ (accInv_step ha (h p (by simp)))
    simpa using this

theorem nat_sum_eq_zero : ∀ {l : List Nat}, l.sum = 0 → ∀ x ∈ l, x = 0
  | [], _, _, hx => by simp at hx
  | a :: l, h, x, hx => by
    simp only [List.sum_cons] at h
    rcases List.mem_cons.1 hx with rfl | hx
    · omega
    · exact nat_sum_eq_zero (by omega) x hx

/-- **`merge_digests`**: the merged digest summarizes all the samples of its inputs, which need
not be sorted or bounded themselves. -/
theorem inv_mergeDigests (ps : List (Digest Rat × List Rat)) (h : ∀ p ∈ ps, Represents p.1 p.2) :
    Inv (Digest.mergeDigests (ps.map Prod.fst)) (ps.map Prod.snd).flatten := by
  have hpos : 0 < Digest.mergedMaxSize (ps.map Prod.fst) :=
    Digest.mergedMaxSize_pos fun d hd => by
      obtain ⟨p, hp, rfl⟩ := List.mem_map.1 hd
      exact (h p hp).maxSize_pos
  have hacc := accInv_foldl ps h ⟨[], 0, 0, none, none⟩ [] ⟨Summarizes.nil, rfl, rfl, rfl⟩
  simp only [List.nil_append] at hacc
  unfold Digest.mergeDigests
  split
  · rename_i hzero
    -- No input has centroids, so no input has samples.
    have : (ps.map Prod.snd).flatten = [] := by
      simp only [List.flatten_eq_nil_iff, List.mem_map]
      rintro l ⟨p, hp, rfl⟩
      have hcs : p.1.centroids = [] := by
        have := nat_sum_eq_zero hzero p.1.centroids.length
          (List.mem_map.2 ⟨p.1, List.mem_map.2 ⟨p, hp, rfl⟩, rfl⟩)
        simpa using this
      exact (h p hp).summarizes.eq_nil_iff.1 hcs
    rw [this]
    exact inv_empty hpos
  · exact ⟨(hacc.summarizes.sort.compress _ _).sort, sortCentroids_sorted _,
      by simp only [length_sortCentroids]; exact compress_length_le hpos _ _, hpos, rfl, hacc.count_eq,
      hacc.sum_eq, hacc.extrema⟩

/-- **`TDigest::new`** from centroids that summarize the samples `xs` and matching statistics.
Note the Rust argument order: `max` before `min`. -/
theorem inv_new {cs : List (Centroid Rat)} {xs : List Rat} {sum count : Rat} {max min : Option Rat}
    {maxSize : Nat} (hpos : 0 < maxSize) (hs : Summarizes cs xs) (hc : count = xs.length)
    (hsum : sum = rsum xs) (he : Extrema min max xs) : Inv (Digest.new cs sum count max min maxSize) xs := by
  simp only [Digest.new]
  split
  · have := inv_mergeDigests [({ centroids := sortCentroids cs, maxSize, sum, count, max, min, buffer := [] }, xs)]
      (fun p hp => by simp at hp; subst hp; exact ⟨hs.sort, hpos, hc, hsum, he⟩)
    simpa using this
  · rename_i hle
    exact ⟨hs.sort, sortCentroids_sorted _, by simpa using hle, hpos, rfl, hc, hsum, he⟩

end TDigest
