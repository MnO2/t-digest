#!/bin/sh
# Rebuilds and re-checks everything:
#   1. the Lean proofs, the axiom audit and the executable model,
#   2. formatting, lints and documentation,
#   3. the Rust tests in debug and release builds, with the differential test
#      against the Lean model required rather than optional,
#   4. the no_std builds.
set -eu
cd "$(dirname "$0")/.."

echo "== Lean: proofs, axiom audit, model executable"
(cd lean && lake build)

echo "== Rust: formatting, lints, documentation"
cargo fmt --all -- --check
cargo fmt --manifest-path fuzz/Cargo.toml -- --check
cargo fmt --manifest-path comparison/Cargo.toml -- --check
cargo clippy --all-features --all-targets -- -D warnings
RUSTDOCFLAGS="-D warnings" cargo doc --all-features --no-deps

echo "== Rust: tests (including the differential test against the Lean model)"
TDIGEST_REQUIRE_LEAN_MODEL=1 cargo test --all-features
TDIGEST_REQUIRE_LEAN_MODEL=1 cargo test --release --all-features

echo "== Rust: no_std"
cargo check --no-default-features
cargo check --no-default-features --features serde

echo "== OK"
