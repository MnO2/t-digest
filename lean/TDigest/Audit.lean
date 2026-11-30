/-
# Axiom audit

`lake build` fails here if any headline theorem depends on an axiom other than Lean's three
standard ones (`propext`, `Classical.choice`, `Quot.sound`); in particular, none of them can depend
on `sorry` or on `native_decide`.
-/
import Lean
import TDigest.Reach
import TDigest.Scale

open Lean Elab Command

private def standardAxioms : List Name := [``propext, ``Classical.choice, ``Quot.sound]

/-- Fails unless every listed theorem depends only on the standard axioms. -/
elab "assert_standard_axioms " ids:ident+ : command => do
  let mut checked : Nat := 0
  for id in ids do
    let name ← liftCoreM <| realizeGlobalConstNoOverloadWithInfo id
    let axioms ← collectAxioms name
    let bad := axioms.filter fun a => !standardAxioms.contains a
    unless bad.isEmpty do
      throwErrorAt id "{name} depends on non-standard axioms: {bad}"
    checked := checked + 1
  logInfo m!"{checked} theorems checked: standard axioms only"

open TDigest Digest

-- Bounded memory, for every scalar type (in particular IEEE-754 `Float`).
assert_standard_axioms compress_length_le compress_ne_nil bounded_empty bounded_mergeSorted
  bounded_mergeUnsorted bounded_flush bounded_push bounded_extendValues bounded_mergeDigests bounded_new
  le_mergedMaxSize

-- Exact arithmetic of the numeric helpers.
assert_standard_axioms interpolate_eq fractionBetween_eq sumValues_eq Centroid.merge_weight
  Centroid.merge_mean Centroid.merge_moment Centroid.merge_mean_mem Centroid.add_spec

-- The scale function.
assert_standard_axioms kToQ_zero kToQ_self kToQ_half kToQ_symm kToQ_mono kToQ_mem weightLimit_mono

-- One compression pass.
assert_standard_axioms compress_conserves compress_means compress_sorted sortCentroids_sorted
  sortCentroids_means

-- Ingestion.
assert_standard_axioms inv_empty inv_mergeSorted inv_mergeUnsorted inv_flush bufInv_push
  bufInv_extendValues inv_mergeDigests inv_new

-- Queries.
assert_standard_axioms scan_spec profile_mono boundary_mem boundary_mono boundary_range
  interpolateQuantile_mono interpolateQuantile_mem estimateQuantile_spec estimateQuantile_mono
  estimateQuantile_mem estimateQuantile_eq_none_iff estimateQuantile_of_nonpos estimateQuantile_of_one_le
  quantiles_eq_map estimateRank_mem estimateRank_mono estimateRank_of_lt_min estimateRank_of_max_le
  estimateRank_eq_none_iff BufInv.mean_eq trimmedMean_mem trimmedMean_full

-- Arbitrary operation sequences.
assert_standard_axioms Reachable.bufInv Reachable.inv Reachable.inv_flush Reachable.bounded Reachable.stats
  Reachable.mean Reachable.conserves reachable_quantile_mono reachable_quantile_mem reachable_quantile_none
  reachable_quantile_nonpos reachable_quantile_one_le reachable_quantiles reachable_rank_mono
  reachable_rank_mem reachable_trimmedMean_mem reachable_trimmedMean_full
