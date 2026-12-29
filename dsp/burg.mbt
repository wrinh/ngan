// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

// Burg linear-prediction front end for formant analysis.

///|
/// Burg linear-prediction coefficients of `x`, minimizing the summed
/// forward and backward squared prediction error.
///
/// Returns `a[0..=order]` with `a[0] = 1` for the error filter
/// `A(z) = 1 + a[1] z^-1 + ... + a[order] z^-order` whose poles are the
/// vocal-tract resonances. The reflection coefficient of stage m is
/// `k_m = 2 * sum f[n] b[n-1] / sum (f[n]^2 + b[n-1]^2)`; the
/// Levinson-style update keeps all poles inside the unit circle
/// (|k_m| <= 1).
pub fn burg_lpc(x : FixedArray[Double], order~ : Int32) -> FixedArray[Double] {
  let a : FixedArray[Double] = FixedArray::make(order + 1, 0.0)
  BurgPlan::new(x.length(), order~).solve(x, a)
  a
}

///|
/// Scratch for repeated Burg solves at one frame size and order.
/// The mutable prediction buffers must be used by only one caller at a time.
struct BurgPlan {
  n : Int32
  order : Int32
  forward : FixedArray[V128]
  backward : FixedArray[V128]
  prev : FixedArray[Double]
}

///|
pub fn BurgPlan::new(n : Int32, order~ : Int32) -> BurgPlan {
  let pairs = (n - 1).max(0) / 2
  let zero = @simd.f64x2_splat(0.0)
  {
    n,
    order,
    forward: FixedArray::make(pairs, zero),
    backward: FixedArray::make(pairs, zero),
    prev: FixedArray::make(order + 1, 0.0),
  }
}

///|
/// Write all order + 1 error-filter coefficients into caller-owned storage.
pub fn BurgPlan::solve(
  self : BurgPlan,
  x : FixedArray[Double],
  a : FixedArray[Double],
) -> Unit {
  ignore(self.solve_with_gain(x, a, 1.0))
}

///|
/// Solve the same lattice and propagate the windowed signal energy through
/// each reflection stage, as in Praat's soundFrameIntoLPCFrame_burg.
pub fn BurgPlan::solve_with_gain(
  self : BurgPlan,
  x : FixedArray[Double],
  a : FixedArray[Double],
  energy : Double,
) -> Double {
  let mut gain = energy
  let { n, order, forward: f_v, backward: b_v, prev, } = self
  guard x.length() == n && a.length() == order + 1 else {
    abort("BurgPlan: mismatched input or coefficient buffer length")
  }
  a[0] = 1.0
  if order < 1 || n < order + 1 {
    a.fill(0.0, start=1)
    return 0.0
  }
  // Aligned V128 forward/backward prediction error buffers:
  // at stage m, f_v[j] = [f_{m-1}[m + 2j], f_{m-1}[m + 2j + 1]],
  //             b_v[j] = [b_{m-1}[m - 1 + 2j], b_{m-1}[m + 2j]].
  let mut len = n - 1
  let mut pairs = len / 2
  let zero_v = @simd.f64x2_splat(0.0)
  for j in 0..<pairs {
    let i0 = 2 * j
    f_v[j] = @simd.f64x2_replace_lane(
      @simd.f64x2_splat(x[i0 + 1]),
      x[i0 + 2],
      1,
    )
    b_v[j] = @simd.f64x2_replace_lane(@simd.f64x2_splat(x[i0]), x[i0 + 1], 1)
  }
  let mut f_tail = if (len & 1) == 1 { x[n - 1] } else { 0.0 }
  let mut b_tail = if (len & 1) == 1 { x[n - 2] } else { 0.0 }
  for m in 1..<=order {
    let mut num0 = zero_v
    let mut num1 = zero_v
    let mut den0 = zero_v
    let mut den1 = zero_v
    let mut j = 0
    while j + 1 < pairs {
      let f0 = f_v[j]
      let b0 = b_v[j]
      let f1 = f_v[j + 1]
      let b1 = b_v[j + 1]
      num0 = @simd.f64x2_add(num0, @simd.f64x2_mul(f0, b0))
      den0 = @simd.f64x2_add(
        den0,
        @simd.f64x2_add(@simd.f64x2_mul(f0, f0), @simd.f64x2_mul(b0, b0)),
      )
      num1 = @simd.f64x2_add(num1, @simd.f64x2_mul(f1, b1))
      den1 = @simd.f64x2_add(
        den1,
        @simd.f64x2_add(@simd.f64x2_mul(f1, f1), @simd.f64x2_mul(b1, b1)),
      )
      j += 2
    }
    if j < pairs {
      let f0 = f_v[j]
      let b0 = b_v[j]
      num0 = @simd.f64x2_add(num0, @simd.f64x2_mul(f0, b0))
      den0 = @simd.f64x2_add(
        den0,
        @simd.f64x2_add(@simd.f64x2_mul(f0, f0), @simd.f64x2_mul(b0, b0)),
      )
    }
    let num_v = @simd.f64x2_add(num0, num1)
    let den_v = @simd.f64x2_add(den0, den1)
    let mut num = @simd.f64x2_extract_lane(num_v, 0) +
      @simd.f64x2_extract_lane(num_v, 1)
    let mut den = @simd.f64x2_extract_lane(den_v, 0) +
      @simd.f64x2_extract_lane(den_v, 1)
    if (len & 1) == 1 {
      num += f_tail * b_tail
      den += f_tail * f_tail + b_tail * b_tail
    }
    let mut k = 0.0
    if den > 1.0e-300 {
      k = 2.0 * num / den
    }
    if k > 1.0 {
      k = 1.0
    }
    if k < -1.0 {
      k = -1.0
    }
    for i in 1..<m {
      prev[i] = a[i]
    }
    gain *= 1.0 - k * k
    // a_m[i] = a_{m-1}[i] - k * a_{m-1}[m-i] for i = 1..m-1; a_m[m] = -k.
    for i in 1..<m {
      a[i] = prev[i] - k * prev[m - i]
    }
    a[m] = -k
    // Skip final-stage f/b update when m == order.
    if m < order {
      let kv = @simd.f64x2_splat(k)
      let f0 = f_v[0]
      let b0 = b_v[0]
      let mut prev_fn = @simd.f64x2_sub(f0, @simd.f64x2_mul(kv, b0))
      b_v[0] = @simd.f64x2_sub(b0, @simd.f64x2_mul(kv, f0))
      for idx in 1..<pairs {
        let fj = f_v[idx]
        let bj = b_v[idx]
        let cur_fn = @simd.f64x2_sub(fj, @simd.f64x2_mul(kv, bj))
        b_v[idx] = @simd.f64x2_sub(bj, @simd.f64x2_mul(kv, fj))
        f_v[idx - 1] = @simd.i8x16_shuffle(
          prev_fn, cur_fn, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21,
          22, 23,
        )
        prev_fn = cur_fn
      }
      if (len & 1) == 1 {
        let fn_tail = f_tail - k * b_tail
        f_v[pairs - 1] = @simd.f64x2_replace_lane(
          @simd.f64x2_splat(@simd.f64x2_extract_lane(prev_fn, 1)),
          fn_tail,
          1,
        )
        len -= 1
      } else {
        f_tail = @simd.f64x2_extract_lane(prev_fn, 1)
        b_tail = @simd.f64x2_extract_lane(b_v[pairs - 1], 0)
        len -= 1
        pairs -= 1
      }
    }
  }
  gain
}
