/-
# t-digest: verified model

A Lean 4 model of the `tdigest` crate (`src/lib.rs`) and proofs of its correctness. What is
proved, what is not, and how the Rust code is tied to this model are described in
`docs/verification.md`.

* `Scalar`   – the number type: IEEE-754 `Float` (executable, bit-exact with Rust's `f64`) or
               exact `Rat` (the theorems)
* `Model`    – executable transcription of `src/lib.rs`, generic in the number type
* `Arith`    – the numeric helpers in exact arithmetic (`interpolate`, `Centroid::merge`, …)
* `Scale`    – the scale function `k_to_q` and the bucket limits
* `Size`     – bounded memory, for *every* number type
* `Compress` – one compression pass conserves weight and mean and keeps means sorted
* `Ingest`   – every constructor and ingestion operation preserves the digest invariant
* `Knots`    – index arithmetic: the loop of `estimate_quantile` finds the centroid whose rank
               interval contains the rank
* `Quantile` – `estimate_quantile` is monotone, in range, and agrees with `quantiles`
* `Rank`     – `estimate_rank` is monotone and in `[0, 1]`
* `Mean`     – `mean` and `trimmed_mean`
* `Reach`    – all of the above for arbitrary sequences of public operations
* `Audit`    – axiom audit of the headline theorems
-/
import TDigest.Scalar
import TDigest.Model
import TDigest.Arith
import TDigest.Scale
import TDigest.Size
import TDigest.Compress
import TDigest.Ingest
import TDigest.Knots
import TDigest.Quantile
import TDigest.Rank
import TDigest.Mean
import TDigest.Reach
import TDigest.Audit
