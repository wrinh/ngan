// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

// Target-aware 64-bit lane shuffles for `V128` (`f64x2`).
//
// On Wasm/WasmGC, `@simd.i8x16_shuffle` lowers to a single `i8x16.shuffle`
// instruction. On the native C backend, `moonbit_simd.h` only enables the
// hardware `Moonbit_simd_i8x16_shuffle` macro under `#ifdef __SSSE3__`, which
// MSVC never defines and GCC/Clang leave off at default `-march=x86-64`,
// causing every shuffle to fall back to a heap-allocating scalar MoonBit loop.
// Expressing 64-bit lane shuffles via `f64x2_extract_lane`/`f64x2_replace_lane`
// on `native` lowers directly to SSE2 (`_mm_unpacklo/hi_epi64`) / NEON
// instructions with zero allocations on every platform.

///|
/// Return `(a[0], b[0])`.
#cfg(not(target="native"))
#inline
fn f64x2_lo_lo(a : V128, b : V128) -> V128 {
  @simd.i8x16_shuffle(
    a, b, 0, 1, 2, 3, 4, 5, 6, 7, 16, 17, 18, 19, 20, 21, 22, 23,
  )
}

///|
/// Return `(a[0], b[0])`.
#cfg(target="native")
#inline
fn f64x2_lo_lo(a : V128, b : V128) -> V128 {
  @simd.f64x2_replace_lane(a, @simd.f64x2_extract_lane(b, 0), 1)
}

///|
/// Return `(a[1], b[1])`.
#cfg(not(target="native"))
#inline
fn f64x2_hi_hi(a : V128, b : V128) -> V128 {
  @simd.i8x16_shuffle(
    a, b, 8, 9, 10, 11, 12, 13, 14, 15, 24, 25, 26, 27, 28, 29, 30, 31,
  )
}

///|
/// Return `(a[1], b[1])`.
#cfg(target="native")
#inline
fn f64x2_hi_hi(a : V128, b : V128) -> V128 {
  @simd.f64x2_replace_lane(b, @simd.f64x2_extract_lane(a, 1), 0)
}

///|
/// Return `(a[0], b[1])`.
#cfg(not(target="native"))
#inline
fn f64x2_lo_hi(a : V128, b : V128) -> V128 {
  @simd.i8x16_shuffle(
    a, b, 0, 1, 2, 3, 4, 5, 6, 7, 24, 25, 26, 27, 28, 29, 30, 31,
  )
}

///|
/// Return `(a[0], b[1])`.
#cfg(target="native")
#inline
fn f64x2_lo_hi(a : V128, b : V128) -> V128 {
  @simd.f64x2_replace_lane(a, @simd.f64x2_extract_lane(b, 1), 1)
}

///|
/// Return `(a[1], b[0])`.
#cfg(not(target="native"))
#inline
fn f64x2_hi_lo(a : V128, b : V128) -> V128 {
  @simd.i8x16_shuffle(
    a, b, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23,
  )
}

///|
/// Return `(a[1], b[0])`.
#cfg(target="native")
#inline
fn f64x2_hi_lo(a : V128, b : V128) -> V128 {
  @simd.f64x2_replace_lane(
    @simd.f64x2_splat(@simd.f64x2_extract_lane(a, 1)),
    @simd.f64x2_extract_lane(b, 0),
    1,
  )
}
