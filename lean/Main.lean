import TDigest.Model

/-!
# `tdigest-model`: replay an operation trace through the model at `Float`

```
tdigest-model <tracefile>
```

The trace is a text file with one operation per line. Every `f64` is written as the 16 lowercase
hexadecimal digits of its bit pattern (`f64::to_bits`), every NaN as `7ff8000000000000` (which is
what `Float.toBits` gives for any NaN), `-` stands for `None`, and digests live in numbered slots:

```
new   S N                         slot S := TDigest::new_with_size(N)
ctor  S N SUM COUNT MAX MIN K M₁ W₁ … M_K W_K
                                  slot S := TDigest::new(centroids, SUM, COUNT, MAX, MIN, N)
push  S V                         slot S .push(V)
flush S                           slot S .flush()
ms    D S K V₁ … V_K              slot D := slot S .merge_sorted(values)
mu    D S K V₁ … V_K              slot D := slot S .merge_unsorted(values)
md    D K S₁ … S_K                slot D := TDigest::merge_digests(slots)
q     S Q                         print  q <estimate_quantile(Q)>
qs    S K Q₁ … Q_K                print  qs <quantiles(…)>…
rank  S V                         print  rank <estimate_rank(V)>
tm    S LO HI                     print  tm <trimmed_mean(LO, HI)>
mean  S                           print  mean <mean()>
stats S                           print  stats <count> <sum> <min> <max> <max_size>
cents S                           print  cents <len> <mean₁> <weight₁> …
add   M W SUM WEIGHT              print  add <mean> <weight> <returned sum> of Centroid::add
```

The operations are the definitions of `TDigest/Model.lean` instantiated at `Float`, i.e. the very
functions the theorems are about. `tests/lean_differential.rs` writes such traces, computes the
expected output with the Rust implementation, and compares.
-/

open TDigest

/-- Sixteen lowercase hexadecimal digits. -/
def hex16 (x : UInt64) : String :=
  let digits := Nat.toDigits 16 x.toNat
  String.ofList (List.replicate (16 - digits.length) '0' ++ digits)

def fmt (x : Float) : String := hex16 x.toBits

def fmtOpt : Option Float → String
  | none => "-"
  | some x => fmt x

def hexDigit (c : Char) : Option Nat :=
  if '0' ≤ c ∧ c ≤ '9' then some (c.toNat - '0'.toNat)
  else if 'a' ≤ c ∧ c ≤ 'f' then some (c.toNat - 'a'.toNat + 10)
  else none

def parseFloat (s : String) : Except String Float :=
  if s.length != 16 then .error s!"not a 16-digit hex float: '{s}'"
  else
    match s.toList.foldlM (fun acc c => (hexDigit c).map (acc * 16 + ·)) 0 with
    | some n => .ok (Float.ofBits n.toUInt64)
    | none => .error s!"not a hex float: '{s}'"

def parseOpt (s : String) : Except String (Option Float) :=
  if s == "-" then .ok none else some <$> parseFloat s

def parseNat (s : String) : Except String Nat :=
  match s.toNat? with
  | some n => .ok n
  | none => .error s!"not a natural number: '{s}'"

/-- Parse `k` floats from the front of `tokens`. -/
def takeFloats : Nat → List String → Except String (List Float × List String)
  | 0, rest => .ok ([], rest)
  | k + 1, t :: rest => do
    let x ← parseFloat t
    let (xs, rest) ← takeFloats k rest
    return (x :: xs, rest)
  | _ + 1, [] => .error "missing operand"

/-- Parse `k` slot numbers from the front of `tokens`. -/
def takeNats : Nat → List String → Except String (List Nat × List String)
  | 0, rest => .ok ([], rest)
  | k + 1, t :: rest => do
    let x ← parseNat t
    let (xs, rest) ← takeNats k rest
    return (x :: xs, rest)
  | _ + 1, [] => .error "missing operand"

/-- Parse `k` centroids, each a mean and a weight. -/
def takeCentroids : Nat → List String → Except String (List (Centroid Float) × List String)
  | 0, rest => .ok ([], rest)
  | k + 1, m :: w :: rest => do
    let mean ← parseFloat m
    let weight ← parseFloat w
    let (cs, rest) ← takeCentroids k rest
    return (⟨mean, weight⟩ :: cs, rest)
  | _ + 1, _ => .error "missing centroid operand"

abbrev Slots := Array (Digest Float)

def get (slots : Slots) (s : Nat) : Except String (Digest Float) :=
  match slots[s]? with
  | some d => .ok d
  | none => .error s!"slot {s} is not defined"

def set (slots : Slots) (s : Nat) (d : Digest Float) : Slots :=
  if s < slots.size then slots.set! s d
  else (slots ++ Array.replicate (s - slots.size) (Digest.empty 100)).push d

def noRest : List String → Except String Unit
  | [] => .ok ()
  | t :: _ => .error s!"unexpected operand '{t}'"

/-- Execute one trace line; returns the new slots and the output line, if any. -/
def step (slots : Slots) (line : String) : Except String (Slots × Option String) := do
  match (line.splitOn " ").filter (!·.isEmpty) with
  | [] => return (slots, none)
  | op :: args =>
    match op, args with
    | "new", [s, n] => return (set slots (← parseNat s) (Digest.empty (← parseNat n)), none)
    | "ctor", s :: n :: sum :: count :: max :: min :: k :: rest =>
      let (cs, rest) ← takeCentroids (← parseNat k) rest
      noRest rest
      let d := Digest.new cs (← parseFloat sum) (← parseFloat count) (← parseOpt max) (← parseOpt min)
        (← parseNat n)
      return (set slots (← parseNat s) d, none)
    | "push", [s, v] =>
      let s ← parseNat s
      return (set slots s ((← get slots s).push (← parseFloat v)), none)
    | "flush", [s] =>
      let s ← parseNat s
      return (set slots s (← get slots s).flush, none)
    | "ms", dst :: src :: k :: rest =>
      let (vs, rest) ← takeFloats (← parseNat k) rest
      noRest rest
      return (set slots (← parseNat dst) ((← get slots (← parseNat src)).mergeSorted vs), none)
    | "mu", dst :: src :: k :: rest =>
      let (vs, rest) ← takeFloats (← parseNat k) rest
      noRest rest
      return (set slots (← parseNat dst) ((← get slots (← parseNat src)).mergeUnsorted vs), none)
    | "md", dst :: k :: rest =>
      let (ss, rest) ← takeNats (← parseNat k) rest
      noRest rest
      let ds ← ss.mapM (get slots)
      return (set slots (← parseNat dst) (Digest.mergeDigests ds), none)
    | "q", [s, q] =>
      let d ← get slots (← parseNat s)
      return (slots, some s!"q {fmtOpt (d.estimateQuantile (← parseFloat q))}")
    | "qs", s :: k :: rest =>
      let (qs, rest) ← takeFloats (← parseNat k) rest
      noRest rest
      let d ← get slots (← parseNat s)
      return (slots, some (" ".intercalate ("qs" :: (d.quantiles qs).map fmtOpt)))
    | "rank", [s, v] =>
      let d ← get slots (← parseNat s)
      return (slots, some s!"rank {fmtOpt (d.estimateRank (← parseFloat v))}")
    | "tm", [s, lo, hi] =>
      let d ← get slots (← parseNat s)
      return (slots, some s!"tm {fmtOpt (d.trimmedMean (← parseFloat lo) (← parseFloat hi))}")
    | "mean", [s] =>
      let d ← get slots (← parseNat s)
      return (slots, some s!"mean {fmtOpt d.mean}")
    | "stats", [s] =>
      let d ← get slots (← parseNat s)
      return (slots, some s!"stats {fmt d.count} {fmt d.sum} {fmtOpt d.min} {fmtOpt d.max} {d.maxSize}")
    | "cents", [s] =>
      let d ← get slots (← parseNat s)
      let fields := d.centroids.flatMap fun c => [fmt c.mean, fmt c.weight]
      return (slots, some (" ".intercalate ("cents" :: toString d.centroids.length :: fields)))
    | "add", [m, w, sum, weight] =>
      let c : Centroid Float := ⟨← parseFloat m, ← parseFloat w⟩
      let (c, ret) := c.add (← parseFloat sum) (← parseFloat weight)
      return (slots, some s!"add {fmt c.mean} {fmt c.weight} {fmt ret}")
    | _, _ => .error s!"malformed line: {line}"

def main (args : List String) : IO UInt32 := do
  let [path] := args
    | IO.eprintln "usage: tdigest-model <tracefile>"; return 2
  let text ← IO.FS.readFile path
  let stdout ← IO.getStdout
  let mut slots : Slots := #[]
  let mut lineNo := 0
  for line in text.splitOn "\n" do
    lineNo := lineNo + 1
    match step slots line with
    | .ok (s, out) =>
      slots := s
      if let some out := out then stdout.putStrLn out
    | .error e =>
      IO.eprintln s!"line {lineNo}: {e}"
      return 1
  return 0
