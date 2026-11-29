import TDigest.Model

/-!
# Bounded memory, for every scalar type

The centroid count never exceeds `max_size`, and the ingestion buffer never reaches its flush
threshold. Both facts are structural: they hold for *every* scalar type `α`, with no assumption
on its arithmetic or order. In particular they hold for the `Float` instance, i.e. for the
IEEE-754 computation the differential test compares with the Rust code, rounding included.

The only place arithmetic could matter is the comparison with the last bucket's infinite limit.
The model represents that limit by `none`, which every weight is below; in Rust,
`weight_so_far <= f64::INFINITY` holds for every non-NaN weight sum, and a sum of finite
non-negative weights is never NaN.

The bound comes from the bucket counter: closing a bucket advances `k`, and the bucket opened
when `k` reaches `max_size` has no limit, so at most `max_size` buckets are ever opened.
-/

namespace TDigest

set_option linter.unusedSectionVars false

variable {α : Type} [Add α] [Sub α] [Mul α] [Div α] [Neg α] [LT α] [LE α] [DecidableLT α]
  [DecidableLE α] [BEq α] [OfNat α 0] [OfNat α 1] [OfNat α 2] [NatCast α] [F64Ops α]

/-- The number of centroids `compressFrom` can still emit with the given limit and counter. -/
def emitBound (maxSize : Nat) : Option α → Nat → Nat
  | none, _ => 1
  | some _, k => maxSize + 2 - k

theorem compressFrom_length_le (maxSize : Nat) (count : α) :
    ∀ (xs : List (Centroid α)) (curr : Centroid α) (w : α) (limit : Option α) (k : Nat),
      (limit.isSome → k ≤ maxSize) →
      (compressFrom maxSize count xs curr w limit k).length ≤ emitBound maxSize limit k
  | [], _, _, limit, k, h => by
    cases limit with
    | none => simp [compressFrom, emitBound]
    | some _ => simp [compressFrom, emitBound] at h ⊢; omega
  | next :: rest, curr, w, limit, k, h => by
    simp only [compressFrom]
    split
    · exact compressFrom_length_le maxSize count rest _ _ limit k h
    · rename_i hw
      cases limit with
      | none => simp [withinLimit] at hw
      | some l =>
        have hk : k ≤ maxSize := h rfl
        simp only [List.length_cons, emitBound]
        by_cases hlast : maxSize ≤ k
        · have hnone : weightLimit k maxSize count = none := by simp [weightLimit, hlast]
          rw [hnone]
          have ih := compressFrom_length_le maxSize count rest next (w + next.weight) none (k + 1)
            (by simp)
          simp only [emitBound] at ih
          omega
        · have hsome : (weightLimit k maxSize count).isSome := by simp [weightLimit, hlast]
          cases hwl : weightLimit k maxSize count with
          | none => simp [hwl] at hsome
          | some l' =>
            have ih := compressFrom_length_le maxSize count rest next (w + next.weight) (some l')
              (k + 1) (fun _ => by omega)
            simp only [emitBound] at ih
            omega

theorem compressFrom_ne_nil (maxSize : Nat) (count : α) :
    ∀ (xs : List (Centroid α)) (curr : Centroid α) (w : α) (limit : Option α) (k : Nat),
      compressFrom maxSize count xs curr w limit k ≠ []
  | [], _, _, _, _ => by simp [compressFrom]
  | _ :: rest, _, _, _, _ => by
    simp only [compressFrom]
    split
    · exact compressFrom_ne_nil maxSize count rest _ _ _ _
    · simp

/-- **One compression pass emits at most `max_size` centroids**, whatever the input. -/
theorem compress_length_le {maxSize : Nat} (h : 0 < maxSize) (count : α) (xs : List (Centroid α)) :
    (compress maxSize count xs).length ≤ maxSize := by
  cases xs with
  | nil => simp [compress]
  | cons first rest =>
    simp only [compress]
    by_cases h1 : maxSize ≤ 1
    · have hnone : weightLimit 1 maxSize count = none := by simp [weightLimit, h1]
      rw [hnone]
      have := compressFrom_length_le maxSize count rest first first.weight none 2 (by simp)
      simp only [emitBound] at this
      omega
    · cases hwl : weightLimit 1 maxSize count with
      | none => simp [weightLimit] at hwl; omega
      | some l =>
        have := compressFrom_length_le maxSize count rest first first.weight (some l) 2
          (fun _ => by omega)
        simp only [emitBound] at this
        omega

theorem compress_ne_nil (maxSize : Nat) (count : α) {xs : List (Centroid α)} (h : xs ≠ []) :
    compress maxSize count xs ≠ [] := by
  cases xs with
  | nil => exact absurd rfl h
  | cons first rest => exact compressFrom_ne_nil maxSize count rest _ _ _ _

@[simp] theorem length_sortCentroids (cs : List (Centroid α)) : (sortCentroids cs).length = cs.length :=
  List.length_mergeSort _

/-! ## Every operation keeps the digest bounded -/

theorem bufferCapacity_pos (maxSize : Nat) : 0 < bufferCapacity maxSize :=
  Nat.lt_of_lt_of_le Nat.one_pos (Nat.le_max_right _ _)

/-- A positive compression size, at most `max_size` centroids, and a buffer below its flush
threshold. -/
structure Bounded (d : Digest α) : Prop where
  maxSize_pos : 0 < d.maxSize
  length_le : d.centroids.length ≤ d.maxSize
  buffer_lt : d.buffer.length < bufferCapacity d.maxSize

namespace Digest

theorem bounded_empty {maxSize : Nat} (h : 0 < maxSize) : Bounded (empty maxSize : Digest α) :=
  ⟨h, by simp [empty], by simpa [empty] using bufferCapacity_pos maxSize⟩

theorem compressSorted_length_le (d : Digest α) (h : 0 < d.maxSize) (values : List α) (count : α)
    (min max : Option α) (sum : α) :
    (d.compressSorted values count min max sum).centroids.length ≤ d.maxSize := by
  simp only [compressSorted, length_sortCentroids]
  exact compress_length_le h _ _

theorem bounded_compressSorted (d : Digest α) (h : 0 < d.maxSize) (values : List α) (count : α)
    (min max : Option α) (sum : α) : Bounded (d.compressSorted values count min max sum) :=
  ⟨h, compressSorted_length_le d h .., by simpa [compressSorted] using bufferCapacity_pos d.maxSize⟩

theorem bounded_mergeSorted {d : Digest α} (hd : Bounded d) (values : List α) :
    Bounded (d.mergeSorted values) := by
  cases values with
  | nil => exact hd
  | cons _ _ => exact bounded_compressSorted d hd.maxSize_pos ..

theorem bounded_mergeUnsorted {d : Digest α} (hd : Bounded d) (values : List α) :
    Bounded (d.mergeUnsorted values) :=
  bounded_mergeSorted hd _

/-- `flush` needs no bound on the buffer it empties. -/
theorem bounded_flush' {d : Digest α} (h1 : 0 < d.maxSize) (h2 : d.centroids.length ≤ d.maxSize) :
    Bounded d.flush := by
  unfold flush
  split
  · rename_i hb
    exact ⟨h1, h2, by simpa [hb] using bufferCapacity_pos d.maxSize⟩
  · exact bounded_compressSorted d h1 ..

theorem bounded_flush {d : Digest α} (hd : Bounded d) : Bounded d.flush :=
  bounded_flush' hd.maxSize_pos hd.length_le

theorem flush_buffer (d : Digest α) : d.flush.buffer = [] := by
  unfold flush
  split
  · assumption
  · rfl

@[simp] theorem record_maxSize (d : Digest α) (v : α) : (d.record v).maxSize = d.maxSize := rfl
@[simp] theorem record_centroids (d : Digest α) (v : α) : (d.record v).centroids = d.centroids := rfl
@[simp] theorem record_buffer (d : Digest α) (v : α) : (d.record v).buffer = d.buffer ++ [v] := rfl

/-- After `push`, the buffer is still below the flush threshold: a full buffer is compressed at
once. -/
theorem bounded_push {d : Digest α} (hd : Bounded d) (value : α) : Bounded (d.push value) := by
  simp only [push]
  split
  · exact bounded_flush' hd.maxSize_pos hd.length_le
  · rename_i hfull
    exact ⟨hd.maxSize_pos, hd.length_le, by simpa using hfull⟩

theorem bounded_extendValues {d : Digest α} (hd : Bounded d) (values : List α) :
    Bounded (d.extendValues values) := by
  induction values generalizing d with
  | nil => exact hd
  | cons v vs ih => exact ih (bounded_push hd v)

theorem le_foldl_max (l : List (Digest α)) (m : Nat) : m ≤ l.foldl (fun m d => Nat.max m d.maxSize) m := by
  induction l generalizing m with
  | nil => exact Nat.le_refl m
  | cons e l ih => exact Nat.le_trans (Nat.le_max_left m e.maxSize) (ih _)

theorem le_foldl_max_of_mem {l : List (Digest α)} {d : Digest α} (h : d ∈ l) (m : Nat) :
    d.maxSize ≤ l.foldl (fun m d => Nat.max m d.maxSize) m := by
  induction l generalizing m with
  | nil => simp at h
  | cons e l ih =>
    simp only [List.foldl_cons]
    rcases List.mem_cons.1 h with rfl | h
    · exact Nat.le_trans (Nat.le_max_right m d.maxSize) (le_foldl_max l _)
    · exact ih h _

/-- Every input's size is at most the merged size. -/
theorem le_mergedMaxSize {ds : List (Digest α)} {d : Digest α} (h : d ∈ ds) : d.maxSize ≤ mergedMaxSize ds := by
  match ds, h with
  | _ :: _, h => exact le_foldl_max_of_mem h 0

theorem mergedMaxSize_pos {ds : List (Digest α)} (h : ∀ d ∈ ds, 0 < d.maxSize) : 0 < mergedMaxSize ds := by
  match ds with
  | [] => simp [mergedMaxSize]
  | d :: ds => exact Nat.lt_of_lt_of_le (h d (by simp)) (le_mergedMaxSize (by simp))

/-- `merge_digests` is bounded by the largest input size, whatever the inputs. -/
theorem bounded_mergeDigests {ds : List (Digest α)} (h : ∀ d ∈ ds, 0 < d.maxSize) :
    Bounded (mergeDigests ds) := by
  have hpos := mergedMaxSize_pos h
  unfold mergeDigests
  split
  · exact bounded_empty hpos
  · exact ⟨hpos, by simp only [length_sortCentroids]; exact compress_length_le hpos _ _,
      by simpa using bufferCapacity_pos _⟩

/-- `TDigest::new` is bounded for a positive size, however many centroids it is given. -/
theorem bounded_new (cs : List (Centroid α)) (sum count : α) (max min : Option α) {maxSize : Nat}
    (h : 0 < maxSize) : Bounded (new cs sum count max min maxSize) := by
  simp only [new]
  split
  · exact bounded_mergeDigests (by simpa using h)
  · rename_i hle
    exact ⟨h, by simpa using hle, by simpa using bufferCapacity_pos _⟩

end Digest

end TDigest
