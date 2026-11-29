/-
# Scalars

The model in `TDigest/Model.lean` is generic in its number type `α`. Ordinary arithmetic and
comparisons come from Lean's standard type classes (`+`, `-`, `*`, `/`, `<`, `≤`, `==`); the few
`f64` methods the Rust code uses beyond that are collected in `F64Ops`.

Two instances matter:

* `Float`, Lean's IEEE-754 binary64 type, the same arithmetic as Rust's `f64`. The executable
  model (`Main.lean`) runs at this type, and `tests/lean_differential.rs` compares its output bit
  for bit with the Rust implementation.
* `Rat`, exact rational arithmetic. The theorems are stated at this type: every finite `f64` is a
  rational number, so `Rat` is the arithmetic the floating-point code approximates.

Because both instances use the *same* definitions, the differential test checks the very
functions the theorems are about, not a second transcription.
-/

namespace TDigest

/-- The `f64` methods used by the Rust implementation besides arithmetic and comparisons. -/
class F64Ops (α : Type) where
  /-- `f64::is_finite`. -/
  isFinite : α → Bool
  /-- `f64::is_nan`. -/
  isNaN : α → Bool
  /-- `f64::is_sign_negative`. -/
  isSignNegative : α → Bool
  /-- `a.total_cmp(&b) != Ordering::Greater`: the order used for sorting. -/
  totalLe : α → α → Bool
  /-- `-0.0`, the value Rust's `Iterator::sum` for `f64` starts from. -/
  negZero : α

/-! ## IEEE-754 doubles -/

/-- `usize as f64`. Exact below `2^53`, which covers every length and index in practice. -/
instance : NatCast Float := ⟨fun n => n.toUInt64.toFloat⟩

/-- The key that orders `Float`s like Rust's `f64::total_cmp`, as an unsigned integer: negative
values (sign bit set) have all bits flipped, non-negative values only the sign bit. -/
def Float.totalKey (x : Float) : UInt64 :=
  let bits := x.toBits
  if bits >>> 63 == 1 then ~~~bits else bits ^^^ 0x8000000000000000

instance : F64Ops Float where
  isFinite := Float.isFinite
  isNaN := Float.isNaN
  isSignNegative x := x.toBits >>> 63 == 1
  totalLe a b := decide (Float.totalKey a ≤ Float.totalKey b)
  negZero := -0.0

/-! ## Exact rationals

A rational number is never infinite, never NaN, and has no negative zero. `isSignNegative` only
selects between two formulas of `interpolate` that agree in exact arithmetic, so its value at `0`
is irrelevant. -/

instance : F64Ops Rat where
  isFinite _ := true
  isNaN _ := false
  isSignNegative x := decide (x < 0)
  totalLe a b := decide (a ≤ b)
  negZero := 0

@[simp] theorem isFinite_rat (x : Rat) : F64Ops.isFinite x = true := rfl
@[simp] theorem isNaN_rat (x : Rat) : F64Ops.isNaN x = false := rfl
@[simp] theorem totalLe_rat (a b : Rat) : F64Ops.totalLe a b = decide (a ≤ b) := rfl
@[simp] theorem negZero_rat : (F64Ops.negZero : Rat) = 0 := rfl

end TDigest
