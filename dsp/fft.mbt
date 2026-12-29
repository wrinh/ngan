// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

// Iterative radix-4 / radix-2 FFT with stage-contiguous SoA V128 SIMD
// twiddles, in-place V128 bit-reversal, zero-padding pruning, and
// half-length real FFTs.

///|
fn f64x2_pair(a : Double, b : Double) -> V128 {
  @simd.f64x2_replace_lane(@simd.f64x2_splat(a), b, 1)
}

///|
/// Precomputed plan for in-place radix-4 / radix-2 FFT and IFFT of one
/// power-of-two size.
pub struct FftPlan {
  n : Int32
  bits : Int32
  swap_a : FixedArray[Int32]
  swap_b : FixedArray[Int32]
  tw_r4 : FixedArray[Double]
  v_self : FixedArray[Int32]
  v_swap_a : FixedArray[Int32]
  v_swap_b : FixedArray[Int32]
  tw_r4_v : FixedArray[V128]
  half_plan : FftPlan?
  cos_u : FixedArray[Double]
  sin_u : FixedArray[Double]
}

///|
/// Smallest power of two >= `n` (clamped to >= 1).
/// Aborts if `n > 2^30` (`1073741824`) because the next power of two overflows `Int32`.
pub fn next_pow2(n : Int32) -> Int32 {
  if n > 1073741824 {
    abort("next_pow2: n exceeds max Int32 power of two (2^30), got \{n}")
  }
  if n <= 1 {
    return 1
  }
  let mut m = 1
  while m < n {
    m *= 2
  }
  m
}

///|
fn log2_int(n : Int32) -> Int32 {
  let mut k = 0
  let mut m = n
  while m > 1 {
    m /= 2
    k += 1
  }
  k
}

///|
/// Exact twiddle factor `(cos(-2*pi*k/len), sin(-2*pi*k/len))` with exact
/// cardinal axis values to avoid floating-point leakage on real/even signals.
fn exact_twiddle(k : Int32, len : Int32) -> (Double, Double) {
  let mut m = k % len
  if m < 0 {
    m += len
  }
  if m == 0 {
    return (1.0, 0.0)
  }
  if 2 * m == len {
    return (-1.0, 0.0)
  }
  if len % 4 == 0 {
    let q = len / 4
    if m == q {
      return (0.0, -1.0)
    }
    if m == 3 * q {
      return (0.0, 1.0)
    }
  }
  let a = -2.0 * @math.PI * m.to_double() / len.to_double()
  (@math.cos(a), @math.sin(a))
}

///|
fn build_swap_pairs(
  n : Int32,
  bits : Int32,
) -> (FixedArray[Int32], FixedArray[Int32]) {
  let rev : FixedArray[Int32] = FixedArray::make(n, 0)
  let shift = bits - 1
  for i in 1..<n {
    rev[i] = (rev[i >> 1] >> 1) | ((i & 1) << shift)
  }
  let mut count = 0
  for i in 0..<n {
    if rev[i] > i {
      count += 1
    }
  }
  let swap_a : FixedArray[Int32] = FixedArray::make(count, 0)
  let swap_b : FixedArray[Int32] = FixedArray::make(count, 0)
  let mut idx = 0
  for i in 0..<n {
    let j = rev[i]
    if j > i {
      swap_a[idx] = i
      swap_b[idx] = j
      idx += 1
    }
  }
  (swap_a, swap_b)
}

///|
/// Precompute in-place 2-wide V128 bit-reversal indices for `n >= 4`:
/// `v_self` holds `k in 0..<n/4` where `rev_q[k] == k` (2x2 self-transpose),
/// and `(v_swap_a, v_swap_b)` holds `k < rev_q[k]` (4-vector swap+transpose).
fn build_v128_bitrev(
  n : Int32,
  bits : Int32,
) -> (FixedArray[Int32], FixedArray[Int32], FixedArray[Int32]) {
  if n < 4 {
    return ([], [], [])
  }
  let nq = n / 4
  let q_bits = bits - 2
  let rev_q : FixedArray[Int32] = FixedArray::make(nq, 0)
  if q_bits > 0 {
    let shift = q_bits - 1
    for i in 1..<nq {
      rev_q[i] = (rev_q[i >> 1] >> 1) | ((i & 1) << shift)
    }
  }
  let mut n_self = 0
  let mut n_swap = 0
  for k in 0..<nq {
    let r = rev_q[k]
    if r == k {
      n_self += 1
    } else if r > k {
      n_swap += 1
    }
  }
  let v_self : FixedArray[Int32] = FixedArray::make(n_self, 0)
  let v_swap_a : FixedArray[Int32] = FixedArray::make(n_swap, 0)
  let v_swap_b : FixedArray[Int32] = FixedArray::make(n_swap, 0)
  let mut si = 0
  let mut pi = 0
  for k in 0..<nq {
    let r = rev_q[k]
    if r == k {
      v_self[si] = k
      si += 1
    } else if r > k {
      v_swap_a[pi] = k
      v_swap_b[pi] = r
      pi += 1
    }
  }
  (v_self, v_swap_a, v_swap_b)
}

///|
/// Stage-contiguous radix-4 twiddle table `[w1r, w1i, w2r, w2i, w3r, w3i, ...]`
/// covering `k in 1..<q` for each radix-4 stage starting after `len = 4` (even
/// `bits`) or `len = 8` (odd `bits`).
fn build_tw_r4(
  n : Int32,
  bits : Int32,
  unpack : (FixedArray[Double], FixedArray[Double])?,
) -> FixedArray[Double] {
  let quarter_n = n / 4
  let start_q = if (bits & 1) == 1 { 8 } else { 4 }
  let mut total_k = 0
  let mut q = start_q
  while q <= quarter_n {
    total_k += q - 1
    q *= 4
  }
  let tw_r4 : FixedArray[Double] = FixedArray::make(6 * total_k, 0.0)
  let mut off = 0
  q = start_q
  while q <= quarter_n {
    let step4 = 4 * q
    // A real transform already has every first-quadrant twiddle for its
    // half-size FFT. Reuse them at power-of-two strides, retaining direct
    // evaluation for other quadrants so the rounding is unchanged.
    if unpack is Some((c, s)) {
      let stride = (c.length() - 1) / q
      for k in 1..<q {
        let p = k * stride
        tw_r4[off] = c[p]
        tw_r4[off + 1] = s[p]
        for branch in 2..<=3 {
          let (re, im) = if branch * k <= q {
            (c[branch * p], s[branch * p])
          } else {
            exact_twiddle(branch * k, step4)
          }
          tw_r4[off + 2 * branch - 2] = re
          tw_r4[off + 2 * branch - 1] = im
        }
        off += 6
      }
      q *= 4
      continue
    }
    for k in 1..<q {
      let (w1r, w1i) = exact_twiddle(k, step4)
      let (w2r, w2i) = exact_twiddle(2 * k, step4)
      let (w3r, w3i) = exact_twiddle(3 * k, step4)
      tw_r4[off] = w1r
      tw_r4[off + 1] = w1i
      tw_r4[off + 2] = w2r
      tw_r4[off + 3] = w2i
      tw_r4[off + 4] = w3r
      tw_r4[off + 5] = w3i
      off += 6
    }
    q *= 4
  }
  tw_r4
}

///|
/// Stage-contiguous SoA 2-wide V128 radix-4 twiddle table covering `k = 2j, 2j+1`
/// for `j in 0..<q/2` (including `k = 0` with `W = (1, 0)` to avoid branch/peeling).
fn build_tw_r4_v128(
  n : Int32,
  bits : Int32,
  scalar : FixedArray[Double],
) -> FixedArray[V128] {
  let quarter_n = n / 4
  let start_q = if (bits & 1) == 1 { 8 } else { 4 }
  let mut total_pairs = 0
  let mut q = start_q
  while q <= quarter_n {
    total_pairs += q / 2
    q *= 4
  }
  let zero = @simd.f64x2_splat(0.0)
  let tw_v : FixedArray[V128] = FixedArray::make(6 * total_pairs, zero)
  // Repack the scalar table. Only k = 0 is missing from each stage.
  // This preserves the exact twiddle bits and halves plan setup trig calls.
  let mut off = 0
  let mut src = 0
  q = start_q
  while q <= quarter_n {
    for lane in 0..<6 {
      tw_v[off + lane] = f64x2_pair(
        if lane % 2 == 0 {
          1.0
        } else {
          0.0
        },
        scalar[src + lane],
      )
    }
    src += 6
    off += 6
    for _ in 1..<(q / 2) {
      for lane in 0..<6 {
        tw_v[off + lane] = f64x2_pair(
          scalar[src + lane],
          scalar[src + lane + 6],
        )
      }
      src += 12
      off += 6
    }
    q *= 4
  }
  tw_v
}

///|
fn build_unpack_twiddles(n : Int32) -> (FixedArray[Double], FixedArray[Double]) {
  let quarter = n / 4
  let cos_u : FixedArray[Double] = FixedArray::make(quarter + 1, 0.0)
  let sin_u : FixedArray[Double] = FixedArray::make(quarter + 1, 0.0)
  for k in 0..<=quarter {
    let (c, s) = exact_twiddle(k, n)
    cos_u[k] = c
    sin_u[k] = s
  }
  (cos_u, sin_u)
}

///|
fn build_unpack_twiddles_v128(
  cos_u : FixedArray[Double],
  sin_u : FixedArray[Double],
  n : Int32,
) -> (FixedArray[V128], FixedArray[V128]) {
  let quarter = n / 4
  let qh = quarter / 2
  if qh <= 0 {
    return ([], [])
  }
  let zero = @simd.f64x2_splat(0.0)
  let cos_v : FixedArray[V128] = FixedArray::make(qh, zero)
  let sin_v : FixedArray[V128] = FixedArray::make(qh, zero)
  for j in 0..<qh {
    let k = 2 * j
    cos_v[j] = f64x2_pair(cos_u[k], cos_u[k + 1])
    sin_v[j] = f64x2_pair(sin_u[k], sin_u[k + 1])
  }
  (cos_v, sin_v)
}

///|
fn FftPlan::new_internal(
  n : Int32,
  with_half : Bool,
  unpack? : (FixedArray[Double], FixedArray[Double]),
) -> FftPlan {
  if n < 2 || n > 1073741824 || (n & (n - 1)) != 0 {
    abort("FftPlan::new: size must be a power of two in [2, 2^30], got \{n}")
  }
  let bits = log2_int(n)
  let (swap_a, swap_b) = build_swap_pairs(n, bits)
  let tw_r4 = build_tw_r4(n, bits, unpack)
  let (v_self, v_swap_a, v_swap_b) = build_v128_bitrev(n, bits)
  let tw_r4_v = build_tw_r4_v128(n, bits, tw_r4)
  let half_plan : FftPlan? = if with_half && n >= 4 {
    Some(FftPlan::new_internal(n / 2, false))
  } else {
    None
  }
  let (cos_u, sin_u) = if with_half && n >= 4 {
    build_unpack_twiddles(n)
  } else {
    ([], [])
  }
  {
    n,
    bits,
    swap_a,
    swap_b,
    tw_r4,
    v_self,
    v_swap_a,
    v_swap_b,
    tw_r4_v,
    half_plan,
    cos_u,
    sin_u,
  }
}

///|
/// Create a plan for size `n`, which must be a power of two in `[2, 2^30]`.
pub fn FftPlan::new(n : Int32) -> FftPlan {
  FftPlan::new_internal(n, true)
}

///|
/// In-place SoA 2-wide V128 forward DFT for `n >= 4`.
/// `re_v[j] = [re[2j], re[2j+1]]`, `im_v[j] = [im[2j], im[2j+1]]` for `j in 0..<n/2`.
fn FftPlan::transform_forward_v128(
  self : FftPlan,
  re_v : FixedArray[V128],
  im_v : FixedArray[V128],
  pruned~ : Bool,
) -> Unit {
  let n = self.n
  let nh = n / 2
  let nq = n / 4
  // In-place V128 bit-reversal.
  let v_self = self.v_self
  let n_self = v_self.length()
  for s in 0..<n_self {
    let k = v_self[s]
    let kq = k + nq
    let r0 = re_v[k]
    let r1 = re_v[kq]
    re_v[k] = @simd.i8x16_shuffle(
      r0, r1, 0, 1, 2, 3, 4, 5, 6, 7, 16, 17, 18, 19, 20, 21, 22, 23,
    )
    re_v[kq] = @simd.i8x16_shuffle(
      r0, r1, 8, 9, 10, 11, 12, 13, 14, 15, 24, 25, 26, 27, 28, 29, 30, 31,
    )
    let i0 = im_v[k]
    let i1 = im_v[kq]
    im_v[k] = @simd.i8x16_shuffle(
      i0, i1, 0, 1, 2, 3, 4, 5, 6, 7, 16, 17, 18, 19, 20, 21, 22, 23,
    )
    im_v[kq] = @simd.i8x16_shuffle(
      i0, i1, 8, 9, 10, 11, 12, 13, 14, 15, 24, 25, 26, 27, 28, 29, 30, 31,
    )
  }
  let v_swap_a = self.v_swap_a
  let v_swap_b = self.v_swap_b
  let n_swaps = v_swap_a.length()
  for s in 0..<n_swaps {
    let k = v_swap_a[s]
    let r = v_swap_b[s]
    let kq = k + nq
    let rq = r + nq
    let ra0 = re_v[k]
    let ra1 = re_v[kq]
    let rb0 = re_v[r]
    let rb1 = re_v[rq]
    re_v[k] = @simd.i8x16_shuffle(
      rb0, rb1, 0, 1, 2, 3, 4, 5, 6, 7, 16, 17, 18, 19, 20, 21, 22, 23,
    )
    re_v[kq] = @simd.i8x16_shuffle(
      rb0, rb1, 8, 9, 10, 11, 12, 13, 14, 15, 24, 25, 26, 27, 28, 29, 30, 31,
    )
    re_v[r] = @simd.i8x16_shuffle(
      ra0, ra1, 0, 1, 2, 3, 4, 5, 6, 7, 16, 17, 18, 19, 20, 21, 22, 23,
    )
    re_v[rq] = @simd.i8x16_shuffle(
      ra0, ra1, 8, 9, 10, 11, 12, 13, 14, 15, 24, 25, 26, 27, 28, 29, 30, 31,
    )
    let ia0 = im_v[k]
    let ia1 = im_v[kq]
    let ib0 = im_v[r]
    let ib1 = im_v[rq]
    im_v[k] = @simd.i8x16_shuffle(
      ib0, ib1, 0, 1, 2, 3, 4, 5, 6, 7, 16, 17, 18, 19, 20, 21, 22, 23,
    )
    im_v[kq] = @simd.i8x16_shuffle(
      ib0, ib1, 8, 9, 10, 11, 12, 13, 14, 15, 24, 25, 26, 27, 28, 29, 30, 31,
    )
    im_v[r] = @simd.i8x16_shuffle(
      ia0, ia1, 0, 1, 2, 3, 4, 5, 6, 7, 16, 17, 18, 19, 20, 21, 22, 23,
    )
    im_v[rq] = @simd.i8x16_shuffle(
      ia0, ia1, 8, 9, 10, 11, 12, 13, 14, 15, 24, 25, 26, 27, 28, 29, 30, 31,
    )
  }
  // Merged radix-4 first stage combining len = 2 and len = 4 (0 multiplications).
  if pruned {
    let mut g = 0
    while g < nh {
      let v0 = re_v[g]
      let v1 = re_v[g + 1]
      let u0 = im_v[g]
      let u1 = im_v[g + 1]
      let r0 = @simd.i8x16_shuffle(
        v0, v0, 0, 1, 2, 3, 4, 5, 6, 7, 16, 17, 18, 19, 20, 21, 22, 23,
      )
      let i0 = @simd.i8x16_shuffle(
        u0, u0, 0, 1, 2, 3, 4, 5, 6, 7, 16, 17, 18, 19, 20, 21, 22, 23,
      )
      let r2_i2 = @simd.i8x16_shuffle(
        v1, u1, 0, 1, 2, 3, 4, 5, 6, 7, 16, 17, 18, 19, 20, 21, 22, 23,
      )
      let i2_nr2 = @simd.i8x16_shuffle(
        u1,
        @simd.f64x2_neg(v1),
        0,
        1,
        2,
        3,
        4,
        5,
        6,
        7,
        16,
        17,
        18,
        19,
        20,
        21,
        22,
        23,
      )
      re_v[g] = @simd.f64x2_add(r0, r2_i2)
      re_v[g + 1] = @simd.f64x2_sub(r0, r2_i2)
      im_v[g] = @simd.f64x2_add(i0, i2_nr2)
      im_v[g + 1] = @simd.f64x2_sub(i0, i2_nr2)
      g += 2
    }
  } else {
    let mut g = 0
    while g < nh {
      let v0 = re_v[g]
      let v1 = re_v[g + 1]
      let u0 = im_v[g]
      let u1 = im_v[g + 1]
      let r_ev = @simd.i8x16_shuffle(
        v0, v1, 0, 1, 2, 3, 4, 5, 6, 7, 16, 17, 18, 19, 20, 21, 22, 23,
      )
      let r_od = @simd.i8x16_shuffle(
        v0, v1, 8, 9, 10, 11, 12, 13, 14, 15, 24, 25, 26, 27, 28, 29, 30, 31,
      )
      let i_ev = @simd.i8x16_shuffle(
        u0, u1, 0, 1, 2, 3, 4, 5, 6, 7, 16, 17, 18, 19, 20, 21, 22, 23,
      )
      let i_od = @simd.i8x16_shuffle(
        u0, u1, 8, 9, 10, 11, 12, 13, 14, 15, 24, 25, 26, 27, 28, 29, 30, 31,
      )
      let tr_s = @simd.f64x2_add(r_ev, r_od)
      let tr_d = @simd.f64x2_sub(r_ev, r_od)
      let ti_s = @simd.f64x2_add(i_ev, i_od)
      let ti_d = @simd.f64x2_sub(i_ev, i_od)
      let pr = @simd.i8x16_shuffle(
        tr_s, tr_d, 0, 1, 2, 3, 4, 5, 6, 7, 16, 17, 18, 19, 20, 21, 22, 23,
      )
      let qr = @simd.i8x16_shuffle(
        tr_s, ti_d, 8, 9, 10, 11, 12, 13, 14, 15, 24, 25, 26, 27, 28, 29, 30, 31,
      )
      let pi = @simd.i8x16_shuffle(
        ti_s, ti_d, 0, 1, 2, 3, 4, 5, 6, 7, 16, 17, 18, 19, 20, 21, 22, 23,
      )
      let qi = @simd.i8x16_shuffle(
        ti_s,
        @simd.f64x2_neg(tr_d),
        8,
        9,
        10,
        11,
        12,
        13,
        14,
        15,
        24,
        25,
        26,
        27,
        28,
        29,
        30,
        31,
      )
      re_v[g] = @simd.f64x2_add(pr, qr)
      re_v[g + 1] = @simd.f64x2_sub(pr, qr)
      im_v[g] = @simd.f64x2_add(pi, qi)
      im_v[g + 1] = @simd.f64x2_sub(pi, qi)
      g += 2
    }
  }
  // If log2(n) is odd and n >= 8, run one hardcoded len = 8 radix-2 stage (0 shuffles).
  if (self.bits & 1) == 1 && n >= 8 {
    let s = 0.7071067811865475244
    let w01_r = @simd.f64x2_const(1.0, s)
    let w01_i = @simd.f64x2_const(0.0, -s)
    let w23_r = @simd.f64x2_const(0.0, -s)
    let w23_i = @simd.f64x2_const(-1.0, -s)
    let mut g = 0
    while g < nh {
      let r01 = re_v[g]
      let i01 = im_v[g]
      let r23 = re_v[g + 1]
      let i23 = im_v[g + 1]
      let r45 = re_v[g + 2]
      let i45 = im_v[g + 2]
      let r67 = re_v[g + 3]
      let i67 = im_v[g + 3]
      let x45_r = @simd.f64x2_sub(
        @simd.f64x2_mul(r45, w01_r),
        @simd.f64x2_mul(i45, w01_i),
      )
      let x45_i = @simd.f64x2_add(
        @simd.f64x2_mul(r45, w01_i),
        @simd.f64x2_mul(i45, w01_r),
      )
      let x67_r = @simd.f64x2_sub(
        @simd.f64x2_mul(r67, w23_r),
        @simd.f64x2_mul(i67, w23_i),
      )
      let x67_i = @simd.f64x2_add(
        @simd.f64x2_mul(r67, w23_i),
        @simd.f64x2_mul(i67, w23_r),
      )
      re_v[g] = @simd.f64x2_add(r01, x45_r)
      im_v[g] = @simd.f64x2_add(i01, x45_i)
      re_v[g + 2] = @simd.f64x2_sub(r01, x45_r)
      im_v[g + 2] = @simd.f64x2_sub(i01, x45_i)
      re_v[g + 1] = @simd.f64x2_add(r23, x67_r)
      im_v[g + 1] = @simd.f64x2_add(i23, x67_i)
      re_v[g + 3] = @simd.f64x2_sub(r23, x67_r)
      im_v[g + 3] = @simd.f64x2_sub(i23, x67_i)
      g += 4
    }
  }
  // Remaining stages: SoA 2-wide radix-4 butterflies with 0 shuffles.
  let tw_v = self.tw_r4_v
  let quarter_nh = nh / 4
  let mut qh = if (self.bits & 1) == 1 { 4 } else { 2 }
  let mut tw_off = 0
  while qh <= quarter_nh {
    let step4 = 4 * qh
    let q2 = 2 * qh
    let q3 = 3 * qh
    let mut base = 0
    while base < nh {
      let mut tw = tw_off
      for k in 0..<qh {
        let i0 = base + k
        let i1 = i0 + qh
        let i2 = i0 + q2
        let i3 = i0 + q3
        let w1r = tw_v[tw]
        let w1i = tw_v[tw + 1]
        let w2r = tw_v[tw + 2]
        let w2i = tw_v[tw + 3]
        let w3r = tw_v[tw + 4]
        let w3i = tw_v[tw + 5]
        tw += 6
        let a0r = re_v[i0]
        let a0i = im_v[i0]
        let r1 = re_v[i1]
        let b1 = im_v[i1]
        let r2 = re_v[i2]
        let b2 = im_v[i2]
        let r3 = re_v[i3]
        let b3 = im_v[i3]
        // In bit-reversed DIT order, branch +qh gets W2 and branch +2qh gets W1.
        let t2r = @simd.f64x2_sub(
          @simd.f64x2_mul(r1, w2r),
          @simd.f64x2_mul(b1, w2i),
        )
        let t2i = @simd.f64x2_add(
          @simd.f64x2_mul(r1, w2i),
          @simd.f64x2_mul(b1, w2r),
        )
        let t1r = @simd.f64x2_sub(
          @simd.f64x2_mul(r2, w1r),
          @simd.f64x2_mul(b2, w1i),
        )
        let t1i = @simd.f64x2_add(
          @simd.f64x2_mul(r2, w1i),
          @simd.f64x2_mul(b2, w1r),
        )
        let t3r = @simd.f64x2_sub(
          @simd.f64x2_mul(r3, w3r),
          @simd.f64x2_mul(b3, w3i),
        )
        let t3i = @simd.f64x2_add(
          @simd.f64x2_mul(r3, w3i),
          @simd.f64x2_mul(b3, w3r),
        )
        let e0r = @simd.f64x2_add(a0r, t2r)
        let e0i = @simd.f64x2_add(a0i, t2i)
        let e1r = @simd.f64x2_sub(a0r, t2r)
        let e1i = @simd.f64x2_sub(a0i, t2i)
        let o0r = @simd.f64x2_add(t1r, t3r)
        let o0i = @simd.f64x2_add(t1i, t3i)
        let o1r = @simd.f64x2_sub(t1r, t3r)
        let o1i = @simd.f64x2_sub(t1i, t3i)
        re_v[i0] = @simd.f64x2_add(e0r, o0r)
        im_v[i0] = @simd.f64x2_add(e0i, o0i)
        re_v[i2] = @simd.f64x2_sub(e0r, o0r)
        im_v[i2] = @simd.f64x2_sub(e0i, o0i)
        re_v[i1] = @simd.f64x2_add(e1r, o1i)
        im_v[i1] = @simd.f64x2_sub(e1i, o1r)
        re_v[i3] = @simd.f64x2_sub(e1r, o1i)
        im_v[i3] = @simd.f64x2_add(e1i, o1r)
      }
      base += step4
    }
    tw_off += 6 * qh
    qh *= 4
  }
}

///|
fn FftPlan::transform_inverse_v128(
  self : FftPlan,
  re_v : FixedArray[V128],
  im_v : FixedArray[V128],
) -> Unit {
  self.transform_forward_v128(im_v, re_v, pruned=false)
  let nh = self.n / 2
  let inv_n = @simd.f64x2_splat(1.0 / self.n.to_double())
  for k in 0..<nh {
    re_v[k] = @simd.f64x2_mul(re_v[k], inv_n)
    im_v[k] = @simd.f64x2_mul(im_v[k], inv_n)
  }
}

///|
/// In-place forward DFT (scalar path for `FftPlan::transform` and small sizes).
fn FftPlan::transform_forward(
  self : FftPlan,
  re : FixedArray[Double],
  im : FixedArray[Double],
  pruned~ : Bool,
) -> Unit {
  let n = self.n
  let swap_a = self.swap_a
  let swap_b = self.swap_b
  let n_swaps = swap_a.length()
  for s in 0..<n_swaps {
    let a = swap_a[s]
    let b = swap_b[s]
    let tr = re[a]
    re[a] = re[b]
    re[b] = tr
    let ti = im[a]
    im[a] = im[b]
    im[b] = ti
  }
  if n == 2 {
    if pruned {
      let r0 = re[0]
      let i0 = im[0]
      re[1] = r0
      im[1] = i0
    } else {
      let r0 = re[0]
      let r1 = re[1]
      let i0 = im[0]
      let i1 = im[1]
      re[0] = r0 + r1
      re[1] = r0 - r1
      im[0] = i0 + i1
      im[1] = i0 - i1
    }
    return
  }
  // Merged radix-4 first stage combining len = 2 and len = 4 (0 multiplications).
  if pruned {
    let mut base = 0
    while base < n {
      let r0 = re[base]
      let i0 = im[base]
      let r2 = re[base + 2]
      let i2 = im[base + 2]
      re[base] = r0 + r2
      im[base] = i0 + i2
      re[base + 2] = r0 - r2
      im[base + 2] = i0 - i2
      re[base + 1] = r0 + i2
      im[base + 1] = i0 - r2
      re[base + 3] = r0 - i2
      im[base + 3] = i0 + r2
      base += 4
    }
  } else {
    let mut base = 0
    while base < n {
      let a0r = re[base]
      let a0i = im[base]
      let a1r = re[base + 1]
      let a1i = im[base + 1]
      let a2r = re[base + 2]
      let a2i = im[base + 2]
      let a3r = re[base + 3]
      let a3i = im[base + 3]
      let t0r = a0r + a1r
      let t0i = a0i + a1i
      let t1r = a0r - a1r
      let t1i = a0i - a1i
      let t2r = a2r + a3r
      let t2i = a2i + a3i
      let t3r = a2r - a3r
      let t3i = a2i - a3i
      re[base] = t0r + t2r
      im[base] = t0i + t2i
      re[base + 2] = t0r - t2r
      im[base + 2] = t0i - t2i
      re[base + 1] = t1r + t3i
      im[base + 1] = t1i - t3r
      re[base + 3] = t1r - t3i
      im[base + 3] = t1i + t3r
      base += 4
    }
  }
  // If log2(n) is odd and n >= 8, run one hardcoded len = 8 radix-2 stage.
  if (self.bits & 1) == 1 && n >= 8 {
    let s = 0.7071067811865475244
    let mut base = 0
    while base < n {
      let r0 = re[base]
      let i0 = im[base]
      let r4 = re[base + 4]
      let i4 = im[base + 4]
      re[base] = r0 + r4
      im[base] = i0 + i4
      re[base + 4] = r0 - r4
      im[base + 4] = i0 - i4
      let r1 = re[base + 1]
      let i1 = im[base + 1]
      let r5 = re[base + 5]
      let i5 = im[base + 5]
      let x5r = (r5 + i5) * s
      let x5i = (i5 - r5) * s
      re[base + 1] = r1 + x5r
      im[base + 1] = i1 + x5i
      re[base + 5] = r1 - x5r
      im[base + 5] = i1 - x5i
      let r2 = re[base + 2]
      let i2 = im[base + 2]
      let r6 = re[base + 6]
      let i6 = im[base + 6]
      re[base + 2] = r2 + i6
      im[base + 2] = i2 - r6
      re[base + 6] = r2 - i6
      im[base + 6] = i2 + r6
      let r3 = re[base + 3]
      let i3 = im[base + 3]
      let r7 = re[base + 7]
      let i7 = im[base + 7]
      let x7r = (i7 - r7) * s
      let x7i = -(r7 + i7) * s
      re[base + 3] = r3 + x7r
      im[base + 3] = i3 + x7i
      re[base + 7] = r3 - x7r
      im[base + 7] = i3 - x7i
      base += 8
    }
  }
  // Remaining stages are radix-4 with stage-contiguous twiddles.
  let tw_r4 = self.tw_r4
  let quarter_n = n / 4
  let mut q = if (self.bits & 1) == 1 { 8 } else { 4 }
  let mut tw_off = 0
  while q <= quarter_n {
    let step4 = 4 * q
    let q2 = 2 * q
    let q3 = 3 * q
    let mut base = 0
    while base < n {
      let x0r = re[base]
      let x0i = im[base]
      let x1r = re[base + q]
      let x1i = im[base + q]
      let x2r = re[base + q2]
      let x2i = im[base + q2]
      let x3r = re[base + q3]
      let x3i = im[base + q3]
      let p0r = x0r + x1r
      let p0i = x0i + x1i
      let p1r = x0r - x1r
      let p1i = x0i - x1i
      let q0r = x2r + x3r
      let q0i = x2i + x3i
      let q1r = x2r - x3r
      let q1i = x2i - x3i
      re[base] = p0r + q0r
      im[base] = p0i + q0i
      re[base + q2] = p0r - q0r
      im[base + q2] = p0i - q0i
      re[base + q] = p1r + q1i
      im[base + q] = p1i - q1r
      re[base + q3] = p1r - q1i
      im[base + q3] = p1i + q1r
      let mut tw = tw_off
      for k in 1..<q {
        let i0 = base + k
        let i1 = i0 + q
        let i2 = i0 + q2
        let i3 = i0 + q3
        let w1r = tw_r4[tw]
        let w1i = tw_r4[tw + 1]
        let w2r = tw_r4[tw + 2]
        let w2i = tw_r4[tw + 3]
        let w3r = tw_r4[tw + 4]
        let w3i = tw_r4[tw + 5]
        tw += 6
        let a0r = re[i0]
        let a0i = im[i0]
        let r1 = re[i1]
        let b1 = im[i1]
        let r2 = re[i2]
        let b2 = im[i2]
        let r3 = re[i3]
        let b3 = im[i3]
        let t2r = r1 * w2r - b1 * w2i
        let t2i = r1 * w2i + b1 * w2r
        let t1r = r2 * w1r - b2 * w1i
        let t1i = r2 * w1i + b2 * w1r
        let t3r = r3 * w3r - b3 * w3i
        let t3i = r3 * w3i + b3 * w3r
        let e0r = a0r + t2r
        let e0i = a0i + t2i
        let e1r = a0r - t2r
        let e1i = a0i - t2i
        let o0r = t1r + t3r
        let o0i = t1i + t3i
        let o1r = t1r - t3r
        let o1i = t1i - t3i
        re[i0] = e0r + o0r
        im[i0] = e0i + o0i
        re[i2] = e0r - o0r
        im[i2] = e0i - o0i
        re[i1] = e1r + o1i
        im[i1] = e1i - o1r
        re[i3] = e1r - o1i
        im[i3] = e1i + o1r
      }
      base += step4
    }
    tw_off += 6 * (q - 1)
    q *= 4
  }
}

///|
/// In-place transform of the complex sequence in `re`/`im` (both of
/// length >= `plan.n`). With `inverse = false` computes the DFT with
/// exponent -2*pi*i/N; with `inverse = true` the conjugate transform
/// divided by N via `IFFT(a + i*b) = (1/N) * swap(FFT(b + i*a))`.
pub fn FftPlan::transform(
  self : FftPlan,
  re : FixedArray[Double],
  im : FixedArray[Double],
  inverse~ : Bool,
) -> Unit {
  let n = self.n
  if re.length() < n || im.length() < n {
    abort(
      "FftPlan::transform: buffer length smaller than plan size \{n} (got re=\{re.length()}, im=\{im.length()})",
    )
  }
  if inverse {
    self.transform_forward(im, re, pruned=false)
    let inv_n = 1.0 / n.to_double()
    for k in 0..<n {
      re[k] *= inv_n
      im[k] *= inv_n
    }
  } else {
    self.transform_forward(re, im, pruned=false)
  }
}

///|
/// Precomputed plan for N-point real-valued FFT / IFFT / autocorrelation
/// via an (N/2)-point complex SoA V128 FFT with reusable scratch buffers.
///
/// NOTE: `RealFftPlan` holds mutable scratch arrays, so a single instance is
/// NOT reentrant or thread-safe across concurrent calls. Create separate plans
/// per thread/worker if parallelized.
pub struct RealFftPlan {
  n : Int32
  half : Int32
  half_plan : FftPlan
  cos_u : FixedArray[Double]
  sin_u : FixedArray[Double]
  cos_u_v : FixedArray[V128]
  sin_u_v : FixedArray[V128]
  buf_re_v : FixedArray[V128]
  buf_im_v : FixedArray[V128]
  buf_re : FixedArray[Double]
  buf_im : FixedArray[Double]
}

///|
/// Create a real-FFT plan for size `n`, which must be a power of two in `[4, 2^30]`.
pub fn RealFftPlan::new(n : Int32) -> RealFftPlan {
  if n < 4 || n > 1073741824 || (n & (n - 1)) != 0 {
    abort(
      "RealFftPlan::new: size must be a power of two in [4, 2^30], got \{n}",
    )
  }
  let half = n / 2
  let (cos_u, sin_u) = build_unpack_twiddles(n)
  let half_plan = FftPlan::new_internal(half, false, unpack=(cos_u, sin_u))
  let (cos_u_v, sin_u_v) = build_unpack_twiddles_v128(cos_u, sin_u, n)
  let zero = @simd.f64x2_splat(0.0)
  let v_len = if half >= 4 { half / 2 } else { 0 }
  let buf_re_v : FixedArray[V128] = FixedArray::make(v_len, zero)
  let buf_im_v : FixedArray[V128] = FixedArray::make(v_len, zero)
  let s_len = if half < 4 { half } else { 0 }
  let buf_re : FixedArray[Double] = FixedArray::make(s_len, 0.0)
  let buf_im : FixedArray[Double] = FixedArray::make(s_len, 0.0)
  {
    n,
    half,
    half_plan,
    cos_u,
    sin_u,
    cos_u_v,
    sin_u_v,
    buf_re_v,
    buf_im_v,
    buf_re,
    buf_im,
  }
}

///|
fn pack_real_pairs(
  x : FixedArray[Double],
  nx : Int32,
  n : Int32,
  half : Int32,
  re : FixedArray[Double],
  im : FixedArray[Double],
) -> Int32 {
  let mut lim = if nx < 0 { 0 } else if nx < n { nx } else { n }
  if lim > x.length() {
    lim = x.length()
  }
  let pairs = lim / 2
  for j in 0..<pairs {
    re[j] = x[2 * j]
    im[j] = x[2 * j + 1]
  }
  let mut next_j = pairs
  if lim % 2 == 1 {
    re[pairs] = x[lim - 1]
    im[pairs] = 0.0
    next_j = pairs + 1
  }
  for j in next_j..<half {
    re[j] = 0.0
    im[j] = 0.0
  }
  lim
}

///|
fn pack_real_pairs_v128(
  x : FixedArray[Double],
  nx : Int32,
  n : Int32,
  quarter : Int32,
  re_v : FixedArray[V128],
  im_v : FixedArray[V128],
) -> Int32 {
  let mut lim = if nx < 0 { 0 } else if nx < n { nx } else { n }
  if lim > x.length() {
    lim = x.length()
  }
  let quads = lim / 4
  for j in 0..<quads {
    let base = 4 * j
    re_v[j] = @simd.f64x2_replace_lane(
      @simd.f64x2_splat(x[base]),
      x[base + 2],
      1,
    )
    im_v[j] = @simd.f64x2_replace_lane(
      @simd.f64x2_splat(x[base + 1]),
      x[base + 3],
      1,
    )
  }
  let rem = lim - 4 * quads
  let mut next_j = quads
  if rem > 0 {
    let base = 4 * quads
    let r0 = x[base]
    let i0 = if rem > 1 { x[base + 1] } else { 0.0 }
    let r1 = if rem > 2 { x[base + 2] } else { 0.0 }
    re_v[quads] = f64x2_pair(r0, r1)
    im_v[quads] = f64x2_pair(i0, 0.0)
    next_j = quads + 1
  }
  let zero = @simd.f64x2_splat(0.0)
  for j in next_j..<quarter {
    re_v[j] = zero
    im_v[j] = zero
  }
  lim
}

///|
fn unpack_real_pairs(
  re : FixedArray[Double],
  im : FixedArray[Double],
  count : Int32,
  out : FixedArray[Double],
) -> Unit {
  let lim = if count < out.length() { count } else { out.length() }
  if lim <= 0 {
    return
  }
  let pairs = lim / 2
  for j in 0..<pairs {
    out[2 * j] = re[j]
    out[2 * j + 1] = im[j]
  }
  if lim % 2 == 1 {
    out[lim - 1] = re[pairs]
  }
}

///|
fn unpack_real_pairs_v128(
  re_v : FixedArray[V128],
  im_v : FixedArray[V128],
  count : Int32,
  out : FixedArray[Double],
) -> Unit {
  let lim = if count < out.length() { count } else { out.length() }
  if lim <= 0 {
    return
  }
  let quads = lim / 4
  for j in 0..<quads {
    let rv = re_v[j]
    let iv = im_v[j]
    let base = 4 * j
    out[base] = @simd.f64x2_extract_lane(rv, 0)
    out[base + 1] = @simd.f64x2_extract_lane(iv, 0)
    out[base + 2] = @simd.f64x2_extract_lane(rv, 1)
    out[base + 3] = @simd.f64x2_extract_lane(iv, 1)
  }
  let rem = lim - 4 * quads
  if rem > 0 {
    let rv = re_v[quads]
    let iv = im_v[quads]
    let base = 4 * quads
    out[base] = @simd.f64x2_extract_lane(rv, 0)
    if rem > 1 {
      out[base + 1] = @simd.f64x2_extract_lane(iv, 0)
    }
    if rem > 2 {
      out[base + 2] = @simd.f64x2_extract_lane(rv, 1)
    }
  }
}

///|
/// Forward real-to-complex power spectrum `|X[k]|^2` for `k = 0..=n/2`
/// of zero-padded real input `x[0..nx)`. Writes `n/2 + 1` values into
/// `power` without heap allocations.
pub fn RealFftPlan::forward_power(
  self : RealFftPlan,
  x : FixedArray[Double],
  nx : Int32,
  power : FixedArray[Double],
) -> Unit {
  let half = self.half
  if power.length() <= half {
    abort(
      "RealFftPlan::forward_power: power length must be >= \{half + 1}, got \{power.length()}",
    )
  }
  if half < 4 {
    let re = self.buf_re
    let im = self.buf_im
    let lim = pack_real_pairs(x, nx, self.n, half, re, im)
    self.half_plan.transform_forward(re, im, pruned=lim <= half)
    let r0 = re[0]
    let i0 = im[0]
    let x0 = r0 + i0
    let xm = r0 - i0
    power[0] = x0 * x0
    power[half] = xm * xm
    let rq = re[1]
    let iq = im[1]
    power[1] = rq * rq + iq * iq
    return
  }
  let quarter = half / 2
  let re_v = self.buf_re_v
  let im_v = self.buf_im_v
  let lim = pack_real_pairs_v128(x, nx, self.n, quarter, re_v, im_v)
  self.half_plan.transform_forward_v128(re_v, im_v, pruned=lim <= half)
  let r0 = @simd.f64x2_extract_lane(re_v[0], 0)
  let i0 = @simd.f64x2_extract_lane(im_v[0], 0)
  let x0 = r0 + i0
  let xm = r0 - i0
  power[0] = x0 * x0
  power[half] = xm * xm
  // k = 1, m = half - 1
  let r1 = @simd.f64x2_extract_lane(re_v[0], 1)
  let i1 = @simd.f64x2_extract_lane(im_v[0], 1)
  let rm1 = @simd.f64x2_extract_lane(re_v[quarter - 1], 1)
  let im1 = @simd.f64x2_extract_lane(im_v[quarter - 1], 1)
  // Reconstruct the real and imaginary parts before squaring. Computing
  // a small power as the difference of two large powers loses quiet
  // bins (or makes them negative) before the log in a cepstrogram.
  let er1 = r1 + rm1
  let ei1 = i1 - im1
  let or1 = i1 + im1
  let oi1 = rm1 - r1
  let tr1 = or1 * self.cos_u[1] - oi1 * self.sin_u[1]
  let ti1 = or1 * self.sin_u[1] + oi1 * self.cos_u[1]
  let ar = er1 + tr1
  let ai = ei1 + ti1
  let br = er1 - tr1
  let bi = ei1 - ti1
  power[1] = 0.25 * (ar * ar + ai * ai)
  power[half - 1] = 0.25 * (br * br + bi * bi)
  // k = 2j, 2j+1 for j in 1..<quarter/2
  let qh = quarter / 2
  let quarter_v = @simd.f64x2_splat(0.25)
  let cos_v = self.cos_u_v
  let sin_v = self.sin_u_v
  for j in 1..<qh {
    let rk = re_v[j]
    let ik = im_v[j]
    let hi_idx = quarter - j
    let lo_idx = hi_idx - 1
    let rm = @simd.i8x16_shuffle(
      re_v[hi_idx],
      re_v[lo_idx],
      0,
      1,
      2,
      3,
      4,
      5,
      6,
      7,
      24,
      25,
      26,
      27,
      28,
      29,
      30,
      31,
    )
    let im_m = @simd.i8x16_shuffle(
      im_v[hi_idx],
      im_v[lo_idx],
      0,
      1,
      2,
      3,
      4,
      5,
      6,
      7,
      24,
      25,
      26,
      27,
      28,
      29,
      30,
      31,
    )
    let er = @simd.f64x2_add(rk, rm)
    let ei = @simd.f64x2_sub(ik, im_m)
    let or_ = @simd.f64x2_add(ik, im_m)
    let oi = @simd.f64x2_sub(rm, rk)
    let tr = @simd.f64x2_sub(
      @simd.f64x2_mul(or_, cos_v[j]),
      @simd.f64x2_mul(oi, sin_v[j]),
    )
    let ti = @simd.f64x2_add(
      @simd.f64x2_mul(or_, sin_v[j]),
      @simd.f64x2_mul(oi, cos_v[j]),
    )
    let xr = @simd.f64x2_add(er, tr)
    let xi = @simd.f64x2_add(ei, ti)
    let yr = @simd.f64x2_sub(er, tr)
    let yi = @simd.f64x2_sub(ei, ti)
    let p_k = @simd.f64x2_mul(
      quarter_v,
      @simd.f64x2_add(@simd.f64x2_mul(xr, xr), @simd.f64x2_mul(xi, xi)),
    )
    let p_m = @simd.f64x2_mul(
      quarter_v,
      @simd.f64x2_add(@simd.f64x2_mul(yr, yr), @simd.f64x2_mul(yi, yi)),
    )
    let k = 2 * j
    let m = half - k
    power[k] = @simd.f64x2_extract_lane(p_k, 0)
    power[k + 1] = @simd.f64x2_extract_lane(p_k, 1)
    power[m] = @simd.f64x2_extract_lane(p_m, 0)
    power[m - 1] = @simd.f64x2_extract_lane(p_m, 1)
  }
  let rq = @simd.f64x2_extract_lane(re_v[qh], 0)
  let iq = @simd.f64x2_extract_lane(im_v[qh], 0)
  power[quarter] = rq * rq + iq * iq
}

///|
/// Inverse real FFT of a purely real even spectrum `spec[0..=n/2]` (zero
/// imaginary parts), writing the first `out_len` real samples into `out`.
pub fn RealFftPlan::inverse_real_even(
  self : RealFftPlan,
  spec : FixedArray[Double],
  out : FixedArray[Double],
  out_len : Int32,
) -> Unit {
  let half = self.half
  if spec.length() <= half {
    abort(
      "RealFftPlan::inverse_real_even: spec length must be >= \{half + 1}, got \{spec.length()}",
    )
  }
  if out_len <= 0 || out.length() == 0 {
    return
  }
  let top = if out_len < self.n { out_len } else { self.n }
  if half < 4 {
    let re = self.buf_re
    let im = self.buf_im
    let s0 = spec[0]
    let sm = spec[half]
    re[0] = 0.5 * (s0 + sm)
    im[0] = 0.5 * (s0 - sm)
    re[1] = spec[1]
    im[1] = 0.0
    self.half_plan.transform(re, im, inverse=true)
    unpack_real_pairs(re, im, top, out)
    return
  }
  let quarter = half / 2
  let qh = quarter / 2
  let re_v = self.buf_re_v
  let im_v = self.buf_im_v
  let s0 = spec[0]
  let sm = spec[half]
  let re0 = 0.5 * (s0 + sm)
  let im0 = 0.5 * (s0 - sm)
  // k = 1, m = half - 1
  let s1 = spec[1]
  let sm1 = spec[half - 1]
  let er1 = 0.5 * (s1 + sm1)
  let dr1 = 0.5 * (s1 - sm1)
  let or1 = dr1 * self.cos_u[1]
  let oi1 = -dr1 * self.sin_u[1]
  re_v[0] = f64x2_pair(re0, er1 - oi1)
  im_v[0] = f64x2_pair(im0, or1)
  let mut re_m_prev = @simd.f64x2_splat(er1 + oi1)
  let mut im_m_prev = @simd.f64x2_splat(or1)
  let half_v = @simd.f64x2_splat(0.5)
  let cos_v = self.cos_u_v
  let sin_v = self.sin_u_v
  for j in 1..<qh {
    let k = 2 * j
    let m = half - k
    let sk = @simd.f64x2_replace_lane(
      @simd.f64x2_splat(spec[k]),
      spec[k + 1],
      1,
    )
    let sm_k = @simd.f64x2_replace_lane(
      @simd.f64x2_splat(spec[m]),
      spec[m - 1],
      1,
    )
    let er = @simd.f64x2_mul(half_v, @simd.f64x2_add(sk, sm_k))
    let dr = @simd.f64x2_mul(half_v, @simd.f64x2_sub(sk, sm_k))
    let or_ = @simd.f64x2_mul(dr, cos_v[j])
    let oi = @simd.f64x2_neg(@simd.f64x2_mul(dr, sin_v[j]))
    re_v[j] = @simd.f64x2_sub(er, oi)
    im_v[j] = or_
    let out_re_m = @simd.f64x2_add(er, oi)
    let hi_idx = quarter - j
    re_v[hi_idx] = @simd.i8x16_shuffle(
      out_re_m, re_m_prev, 0, 1, 2, 3, 4, 5, 6, 7, 24, 25, 26, 27, 28, 29, 30, 31,
    )
    im_v[hi_idx] = @simd.i8x16_shuffle(
      or_, im_m_prev, 0, 1, 2, 3, 4, 5, 6, 7, 24, 25, 26, 27, 28, 29, 30, 31,
    )
    re_m_prev = out_re_m
    im_m_prev = or_
  }
  re_v[qh] = @simd.i8x16_shuffle(
    @simd.f64x2_splat(spec[quarter]),
    re_m_prev,
    0,
    1,
    2,
    3,
    4,
    5,
    6,
    7,
    24,
    25,
    26,
    27,
    28,
    29,
    30,
    31,
  )
  im_v[qh] = @simd.i8x16_shuffle(
    @simd.f64x2_splat(0.0),
    im_m_prev,
    0,
    1,
    2,
    3,
    4,
    5,
    6,
    7,
    24,
    25,
    26,
    27,
    28,
    29,
    30,
    31,
  )
  self.half_plan.transform_inverse_v128(re_v, im_v)
  unpack_real_pairs_v128(re_v, im_v, top, out)
}

///|
/// Zero-allocation in-place linear autocorrelation via `RealFftPlan`.
/// Fuses power-spectrum computation and inverse real-even repacking directly
/// in `buf_re_v`/`buf_im_v` using the parallelogram identity (no `scratch_power`).
pub fn RealFftPlan::autocorrelation(
  self : RealFftPlan,
  x : FixedArray[Double],
  nx : Int32,
  ac : FixedArray[Double],
  max_lag~ : Int32,
) -> Unit {
  if max_lag < 0 || ac.length() == 0 {
    return
  }
  let half = self.half
  let top = if max_lag < self.n - 1 { max_lag } else { self.n - 1 }
  if half < 4 {
    let re = self.buf_re
    let im = self.buf_im
    let lim = pack_real_pairs(x, nx, self.n, half, re, im)
    self.half_plan.transform_forward(re, im, pruned=lim <= half)
    let r0 = re[0]
    let i0 = im[0]
    re[0] = r0 * r0 + i0 * i0
    im[0] = 2.0 * r0 * i0
    let rq = re[1]
    let iq = im[1]
    re[1] = rq * rq + iq * iq
    im[1] = 0.0
    self.half_plan.transform(re, im, inverse=true)
    unpack_real_pairs(re, im, top + 1, ac)
    return
  }
  let quarter = half / 2
  let qh = quarter / 2
  let re_v = self.buf_re_v
  let im_v = self.buf_im_v
  let lim = pack_real_pairs_v128(x, nx, self.n, quarter, re_v, im_v)
  self.half_plan.transform_forward_v128(re_v, im_v, pruned=lim <= half)
  // Fused power-spectrum + inverse real-even repack in-place.
  let r0 = @simd.f64x2_extract_lane(re_v[0], 0)
  let i0 = @simd.f64x2_extract_lane(im_v[0], 0)
  let out_re0 = r0 * r0 + i0 * i0
  let out_im0 = 2.0 * r0 * i0
  // k = 1, m = half - 1
  let r1 = @simd.f64x2_extract_lane(re_v[0], 1)
  let i1 = @simd.f64x2_extract_lane(im_v[0], 1)
  let rm1 = @simd.f64x2_extract_lane(re_v[quarter - 1], 1)
  let im1 = @simd.f64x2_extract_lane(im_v[quarter - 1], 1)
  let pk1 = r1 * r1 + i1 * i1
  let pm1 = rm1 * rm1 + im1 * im1
  let er1 = 0.5 * (pk1 + pm1)
  let cu1 = self.cos_u[1]
  let su1 = self.sin_u[1]
  let dr1 = (r1 * im1 + rm1 * i1) * cu1 + 0.5 * (pk1 - pm1) * su1
  let or1 = dr1 * cu1
  let oi1 = -dr1 * su1
  re_v[0] = f64x2_pair(out_re0, er1 - oi1)
  im_v[0] = f64x2_pair(out_im0, or1)
  let mut re_m_prev = @simd.f64x2_splat(er1 + oi1)
  let mut im_m_prev = @simd.f64x2_splat(or1)
  let half_v = @simd.f64x2_splat(0.5)
  let cos_v = self.cos_u_v
  let sin_v = self.sin_u_v
  for j in 1..<qh {
    let rk = re_v[j]
    let ik = im_v[j]
    let hi_idx = quarter - j
    let lo_idx = hi_idx - 1
    let rm = @simd.i8x16_shuffle(
      re_v[hi_idx],
      re_v[lo_idx],
      0,
      1,
      2,
      3,
      4,
      5,
      6,
      7,
      24,
      25,
      26,
      27,
      28,
      29,
      30,
      31,
    )
    let im_m = @simd.i8x16_shuffle(
      im_v[hi_idx],
      im_v[lo_idx],
      0,
      1,
      2,
      3,
      4,
      5,
      6,
      7,
      24,
      25,
      26,
      27,
      28,
      29,
      30,
      31,
    )
    let pk = @simd.f64x2_add(@simd.f64x2_mul(rk, rk), @simd.f64x2_mul(ik, ik))
    let pm = @simd.f64x2_add(
      @simd.f64x2_mul(rm, rm),
      @simd.f64x2_mul(im_m, im_m),
    )
    let er = @simd.f64x2_mul(half_v, @simd.f64x2_add(pk, pm))
    let cu = cos_v[j]
    let su = sin_v[j]
    let cross = @simd.f64x2_add(
      @simd.f64x2_mul(rk, im_m),
      @simd.f64x2_mul(rm, ik),
    )
    let diff = @simd.f64x2_mul(half_v, @simd.f64x2_sub(pk, pm))
    let dr = @simd.f64x2_add(
      @simd.f64x2_mul(cross, cu),
      @simd.f64x2_mul(diff, su),
    )
    let or_ = @simd.f64x2_mul(dr, cu)
    let oi = @simd.f64x2_neg(@simd.f64x2_mul(dr, su))
    re_v[j] = @simd.f64x2_sub(er, oi)
    im_v[j] = or_
    let out_re_m = @simd.f64x2_add(er, oi)
    re_v[hi_idx] = @simd.i8x16_shuffle(
      out_re_m, re_m_prev, 0, 1, 2, 3, 4, 5, 6, 7, 24, 25, 26, 27, 28, 29, 30, 31,
    )
    im_v[hi_idx] = @simd.i8x16_shuffle(
      or_, im_m_prev, 0, 1, 2, 3, 4, 5, 6, 7, 24, 25, 26, 27, 28, 29, 30, 31,
    )
    re_m_prev = out_re_m
    im_m_prev = or_
  }
  let rq = @simd.f64x2_extract_lane(re_v[qh], 0)
  let iq = @simd.f64x2_extract_lane(im_v[qh], 0)
  re_v[qh] = @simd.i8x16_shuffle(
    @simd.f64x2_splat(rq * rq + iq * iq),
    re_m_prev,
    0,
    1,
    2,
    3,
    4,
    5,
    6,
    7,
    24,
    25,
    26,
    27,
    28,
    29,
    30,
    31,
  )
  im_v[qh] = @simd.i8x16_shuffle(
    @simd.f64x2_splat(0.0),
    im_m_prev,
    0,
    1,
    2,
    3,
    4,
    5,
    6,
    7,
    24,
    25,
    26,
    27,
    28,
    29,
    30,
    31,
  )
  self.half_plan.transform_inverse_v128(re_v, im_v)
  unpack_real_pairs_v128(re_v, im_v, top + 1, ac)
}

///|
/// Apply a real, zero-phase frequency-domain gain `gains[0..=n/2]` to
/// real input `x[0..nx)` via real forward + inverse FFT, writing `nx`
/// filtered samples into `out`.
pub fn RealFftPlan::filter_real(
  self : RealFftPlan,
  x : FixedArray[Double],
  nx : Int32,
  gains : FixedArray[Double],
  out : FixedArray[Double],
) -> Unit {
  let half = self.half
  if gains.length() <= half {
    abort(
      "RealFftPlan::filter_real: gains length must be >= \{half + 1}, got \{gains.length()}",
    )
  }
  if half < 4 {
    let re = self.buf_re
    let im = self.buf_im
    let lim = pack_real_pairs(x, nx, self.n, half, re, im)
    if lim <= 0 || out.length() == 0 {
      return
    }
    self.half_plan.transform_forward(re, im, pruned=lim <= half)
    let r0 = re[0]
    let i0 = im[0]
    let x0 = (r0 + i0) * gains[0]
    let xm = (r0 - i0) * gains[half]
    re[0] = 0.5 * (x0 + xm)
    im[0] = 0.5 * (x0 - xm)
    let gq = gains[1]
    re[1] *= gq
    im[1] *= gq
    self.half_plan.transform(re, im, inverse=true)
    unpack_real_pairs(re, im, lim, out)
    return
  }
  let quarter = half / 2
  let qh = quarter / 2
  let re_v = self.buf_re_v
  let im_v = self.buf_im_v
  let lim = pack_real_pairs_v128(x, nx, self.n, quarter, re_v, im_v)
  if lim <= 0 || out.length() == 0 {
    return
  }
  self.half_plan.transform_forward_v128(re_v, im_v, pruned=lim <= half)
  // Unpack, multiply by real gain[k], and repack in-place for inverse half-FFT.
  let r0 = @simd.f64x2_extract_lane(re_v[0], 0)
  let i0 = @simd.f64x2_extract_lane(im_v[0], 0)
  let x0 = (r0 + i0) * gains[0]
  let xm = (r0 - i0) * gains[half]
  let out_re0 = 0.5 * (x0 + xm)
  let out_im0 = 0.5 * (x0 - xm)
  // k = 1, m = half - 1
  let r1 = @simd.f64x2_extract_lane(re_v[0], 1)
  let i1 = @simd.f64x2_extract_lane(im_v[0], 1)
  let rm1 = @simd.f64x2_extract_lane(re_v[quarter - 1], 1)
  let im1 = @simd.f64x2_extract_lane(im_v[quarter - 1], 1)
  let er1 = r1 + rm1
  let ei1 = i1 - im1
  let or1 = i1 + im1
  let oi1 = rm1 - r1
  let cu1 = self.cos_u[1]
  let su1 = self.sin_u[1]
  let tr1 = or1 * cu1 - oi1 * su1
  let ti1 = or1 * su1 + oi1 * cu1
  let gk1 = 0.25 * gains[1]
  let gm1 = 0.25 * gains[half - 1]
  let xkr1 = (er1 + tr1) * gk1
  let xki1 = (ei1 + ti1) * gk1
  let xmr1 = (er1 - tr1) * gm1
  let xmi1 = (ti1 - ei1) * gm1
  let e2r1 = xkr1 + xmr1
  let e2i1 = xki1 - xmi1
  let d2r1 = xkr1 - xmr1
  let d2i1 = xki1 + xmi1
  let o2r1 = d2r1 * cu1 + d2i1 * su1
  let o2i1 = d2i1 * cu1 - d2r1 * su1
  re_v[0] = f64x2_pair(out_re0, e2r1 - o2i1)
  im_v[0] = f64x2_pair(out_im0, e2i1 + o2r1)
  let mut re_m_prev = @simd.f64x2_splat(e2r1 + o2i1)
  let mut im_m_prev = @simd.f64x2_splat(o2r1 - e2i1)
  let qtr_v = @simd.f64x2_splat(0.25)
  let cos_v = self.cos_u_v
  let sin_v = self.sin_u_v
  for j in 1..<qh {
    let rk = re_v[j]
    let ik = im_v[j]
    let hi_idx = quarter - j
    let lo_idx = hi_idx - 1
    let rm = @simd.i8x16_shuffle(
      re_v[hi_idx],
      re_v[lo_idx],
      0,
      1,
      2,
      3,
      4,
      5,
      6,
      7,
      24,
      25,
      26,
      27,
      28,
      29,
      30,
      31,
    )
    let im_m = @simd.i8x16_shuffle(
      im_v[hi_idx],
      im_v[lo_idx],
      0,
      1,
      2,
      3,
      4,
      5,
      6,
      7,
      24,
      25,
      26,
      27,
      28,
      29,
      30,
      31,
    )
    let er = @simd.f64x2_add(rk, rm)
    let ei = @simd.f64x2_sub(ik, im_m)
    let or_ = @simd.f64x2_add(ik, im_m)
    let oi = @simd.f64x2_sub(rm, rk)
    let cu = cos_v[j]
    let su = sin_v[j]
    let tr = @simd.f64x2_sub(@simd.f64x2_mul(or_, cu), @simd.f64x2_mul(oi, su))
    let ti = @simd.f64x2_add(@simd.f64x2_mul(or_, su), @simd.f64x2_mul(oi, cu))
    let k = 2 * j
    let m = half - k
    let gk = @simd.f64x2_mul(
      qtr_v,
      @simd.f64x2_replace_lane(@simd.f64x2_splat(gains[k]), gains[k + 1], 1),
    )
    let gm = @simd.f64x2_mul(
      qtr_v,
      @simd.f64x2_replace_lane(@simd.f64x2_splat(gains[m]), gains[m - 1], 1),
    )
    let xkr = @simd.f64x2_mul(@simd.f64x2_add(er, tr), gk)
    let xki = @simd.f64x2_mul(@simd.f64x2_add(ei, ti), gk)
    let xmr = @simd.f64x2_mul(@simd.f64x2_sub(er, tr), gm)
    let xmi = @simd.f64x2_mul(@simd.f64x2_sub(ti, ei), gm)
    let e2r = @simd.f64x2_add(xkr, xmr)
    let e2i = @simd.f64x2_sub(xki, xmi)
    let d2r = @simd.f64x2_sub(xkr, xmr)
    let d2i = @simd.f64x2_add(xki, xmi)
    let o2r = @simd.f64x2_add(
      @simd.f64x2_mul(d2r, cu),
      @simd.f64x2_mul(d2i, su),
    )
    let o2i = @simd.f64x2_sub(
      @simd.f64x2_mul(d2i, cu),
      @simd.f64x2_mul(d2r, su),
    )
    re_v[j] = @simd.f64x2_sub(e2r, o2i)
    im_v[j] = @simd.f64x2_add(e2i, o2r)
    let out_re_m = @simd.f64x2_add(e2r, o2i)
    let out_im_m = @simd.f64x2_sub(o2r, e2i)
    re_v[hi_idx] = @simd.i8x16_shuffle(
      out_re_m, re_m_prev, 0, 1, 2, 3, 4, 5, 6, 7, 24, 25, 26, 27, 28, 29, 30, 31,
    )
    im_v[hi_idx] = @simd.i8x16_shuffle(
      out_im_m, im_m_prev, 0, 1, 2, 3, 4, 5, 6, 7, 24, 25, 26, 27, 28, 29, 30, 31,
    )
    re_m_prev = out_re_m
    im_m_prev = out_im_m
  }
  let gq = gains[quarter]
  let rq = @simd.f64x2_extract_lane(re_v[qh], 0) * gq
  let iq = @simd.f64x2_extract_lane(im_v[qh], 0) * gq
  re_v[qh] = @simd.i8x16_shuffle(
    @simd.f64x2_splat(rq),
    re_m_prev,
    0,
    1,
    2,
    3,
    4,
    5,
    6,
    7,
    24,
    25,
    26,
    27,
    28,
    29,
    30,
    31,
  )
  im_v[qh] = @simd.i8x16_shuffle(
    @simd.f64x2_splat(iq),
    im_m_prev,
    0,
    1,
    2,
    3,
    4,
    5,
    6,
    7,
    24,
    25,
    26,
    27,
    28,
    29,
    30,
    31,
  )
  self.half_plan.transform_inverse_v128(re_v, im_v)
  unpack_real_pairs_v128(re_v, im_v, lim, out)
}

///|
/// Zero-allocation reusable SoA V128 plan for linear cross-correlation
/// `cc[tau] = sum u[j] * v[j + tau]` via an N-point complex forward FFT and
/// an (N/2)-point real inverse FFT.
///
/// NOTE: Holds mutable scratch arrays; not reentrant or thread-safe.
pub struct CrossCorrPlan {
  n : Int32
  plan : FftPlan
  half_plan : FftPlan?
  cos_u : FixedArray[Double]
  sin_u : FixedArray[Double]
  cos_u_v : FixedArray[V128]
  sin_u_v : FixedArray[V128]
  re_v : FixedArray[V128]
  im_v : FixedArray[V128]
  re_s : FixedArray[Double]
  im_s : FixedArray[Double]
}

///|
/// Create a reusable cross-correlation plan for FFT size `n` (power of two in `[2, 2^30]`).
pub fn CrossCorrPlan::new(n : Int32) -> CrossCorrPlan {
  let plan = FftPlan::new(n)
  let (cos_u_v, sin_u_v) = if n >= 8 {
    build_unpack_twiddles_v128(plan.cos_u, plan.sin_u, n)
  } else {
    ([], [])
  }
  let zero = @simd.f64x2_splat(0.0)
  let v_len = if n >= 8 { n / 2 } else { 0 }
  let s_len = if n < 8 { n } else { 0 }
  {
    n,
    plan,
    half_plan: plan.half_plan,
    cos_u: plan.cos_u,
    sin_u: plan.sin_u,
    cos_u_v,
    sin_u_v,
    re_v: FixedArray::make(v_len, zero),
    im_v: FixedArray::make(v_len, zero),
    re_s: FixedArray::make(s_len, 0.0),
    im_s: FixedArray::make(s_len, 0.0),
  }
}

///|
fn pack_single_v128(
  src : FixedArray[Double],
  count : Int32,
  nh : Int32,
  dst : FixedArray[V128],
) -> Unit {
  let pairs = count / 2
  for j in 0..<pairs {
    let base = 2 * j
    dst[j] = @simd.f64x2_replace_lane(
      @simd.f64x2_splat(src[base]),
      src[base + 1],
      1,
    )
  }
  let mut next_j = pairs
  if (count & 1) == 1 {
    dst[pairs] = f64x2_pair(src[count - 1], 0.0)
    next_j = pairs + 1
  }
  let zero = @simd.f64x2_splat(0.0)
  for j in next_j..<nh {
    dst[j] = zero
  }
}

///|
/// Compute linear cross-correlation `cc[tau] = sum u[j] * v[j + tau]` for
/// `0 <= tau <= max_lag` using SoA V128 FFTs with zero allocations.
pub fn CrossCorrPlan::cross_correlation(
  self : CrossCorrPlan,
  u : FixedArray[Double],
  nu : Int32,
  v : FixedArray[Double],
  nv : Int32,
  cc : FixedArray[Double],
  max_lag~ : Int32,
) -> Unit {
  if max_lag < 0 || cc.length() == 0 {
    return
  }
  let n = self.n
  if n < 8 {
    cross_correlation_fft_buf(
      self.plan,
      u,
      nu,
      v,
      nv,
      cc,
      max_lag~,
      self.re_s,
      self.im_s,
    )
    return
  }
  let u_pos = if nu < 0 { 0 } else { nu }
  let v_pos = if nv < 0 { 0 } else { nv }
  let u_len = if u_pos < u.length() { u_pos } else { u.length() }
  let v_len = if v_pos < v.length() { v_pos } else { v.length() }
  let nu_clamped = if u_len < n { u_len } else { n }
  let nv_clamped = if v_len < n { v_len } else { n }
  let mut top = if max_lag < n - 1 { max_lag } else { n - 1 }
  if top > cc.length() - 1 {
    top = cc.length() - 1
  }
  if nu_clamped == 0 || nv_clamped == 0 {
    for tau in 0..<=top {
      cc[tau] = 0.0
    }
    return
  }
  let nh = n / 2
  let re_v = self.re_v
  let im_v = self.im_v
  pack_single_v128(u, nu_clamped, nh, re_v)
  pack_single_v128(v, nv_clamped, nh, im_v)
  self.plan.transform_forward_v128(re_v, im_v, pruned=false)
  let half = n / 2
  let quarter = half / 2
  let qh = quarter / 2
  // k = 0 and k = N/2 packed into Z_half[0].
  let x0 = @simd.f64x2_extract_lane(re_v[0], 0) *
    @simd.f64x2_extract_lane(im_v[0], 0)
  let xh = @simd.f64x2_extract_lane(re_v[quarter], 0) *
    @simd.f64x2_extract_lane(im_v[quarter], 0)
  let out_re0 = 0.5 * (x0 + xh)
  let out_im0 = 0.5 * (x0 - xh)
  // k = 1, m = half - 1, nk = n - 1, nm = half + 1
  let ak1 = @simd.f64x2_extract_lane(re_v[0], 1)
  let bk1 = @simd.f64x2_extract_lane(im_v[0], 1)
  let ck1 = @simd.f64x2_extract_lane(re_v[nh - 1], 1)
  let dk1 = @simd.f64x2_extract_lane(im_v[nh - 1], 1)
  let am1 = @simd.f64x2_extract_lane(re_v[quarter - 1], 1)
  let bm1 = @simd.f64x2_extract_lane(im_v[quarter - 1], 1)
  let cm1 = @simd.f64x2_extract_lane(re_v[quarter], 1)
  let dm1 = @simd.f64x2_extract_lane(im_v[quarter], 1)
  let xkr1 = 0.5 * (ak1 * dk1 + bk1 * ck1)
  let xki1 = 0.25 * (ck1 * ck1 + dk1 * dk1 - ak1 * ak1 - bk1 * bk1)
  let xmr1 = 0.5 * (am1 * dm1 + bm1 * cm1)
  let xmi1 = 0.25 * (cm1 * cm1 + dm1 * dm1 - am1 * am1 - bm1 * bm1)
  let cu1 = self.cos_u[1]
  let su1 = self.sin_u[1]
  let e2r1 = 0.5 * (xkr1 + xmr1)
  let e2i1 = 0.5 * (xki1 - xmi1)
  let d2r1 = 0.5 * (xkr1 - xmr1)
  let d2i1 = 0.5 * (xki1 + xmi1)
  let o2r1 = d2r1 * cu1 + d2i1 * su1
  let o2i1 = d2i1 * cu1 - d2r1 * su1
  re_v[0] = f64x2_pair(out_re0, e2r1 - o2i1)
  im_v[0] = f64x2_pair(out_im0, e2i1 + o2r1)
  let mut re_m_prev = @simd.f64x2_splat(e2r1 + o2i1)
  let mut im_m_prev = @simd.f64x2_splat(o2r1 - e2i1)
  let half_v = @simd.f64x2_splat(0.5)
  let qtr_v = @simd.f64x2_splat(0.25)
  let cos_v = self.cos_u_v
  let sin_v = self.sin_u_v
  for j in 1..<qh {
    let ak = re_v[j]
    let bk = im_v[j]
    let nk_hi = nh - j
    let nk_lo = nk_hi - 1
    let ck = @simd.i8x16_shuffle(
      re_v[nk_hi],
      re_v[nk_lo],
      0,
      1,
      2,
      3,
      4,
      5,
      6,
      7,
      24,
      25,
      26,
      27,
      28,
      29,
      30,
      31,
    )
    let dk = @simd.i8x16_shuffle(
      im_v[nk_hi],
      im_v[nk_lo],
      0,
      1,
      2,
      3,
      4,
      5,
      6,
      7,
      24,
      25,
      26,
      27,
      28,
      29,
      30,
      31,
    )
    let m_hi = quarter - j
    let m_lo = m_hi - 1
    let am = @simd.i8x16_shuffle(
      re_v[m_hi],
      re_v[m_lo],
      0,
      1,
      2,
      3,
      4,
      5,
      6,
      7,
      24,
      25,
      26,
      27,
      28,
      29,
      30,
      31,
    )
    let bm = @simd.i8x16_shuffle(
      im_v[m_hi],
      im_v[m_lo],
      0,
      1,
      2,
      3,
      4,
      5,
      6,
      7,
      24,
      25,
      26,
      27,
      28,
      29,
      30,
      31,
    )
    // nm = half + k -> aligned at quarter + j!
    let cm = re_v[quarter + j]
    let dm = im_v[quarter + j]
    let xkr = @simd.f64x2_mul(
      half_v,
      @simd.f64x2_add(@simd.f64x2_mul(ak, dk), @simd.f64x2_mul(bk, ck)),
    )
    let xki = @simd.f64x2_mul(
      qtr_v,
      @simd.f64x2_sub(
        @simd.f64x2_add(@simd.f64x2_mul(ck, ck), @simd.f64x2_mul(dk, dk)),
        @simd.f64x2_add(@simd.f64x2_mul(ak, ak), @simd.f64x2_mul(bk, bk)),
      ),
    )
    let xmr = @simd.f64x2_mul(
      half_v,
      @simd.f64x2_add(@simd.f64x2_mul(am, dm), @simd.f64x2_mul(bm, cm)),
    )
    let xmi = @simd.f64x2_mul(
      qtr_v,
      @simd.f64x2_sub(
        @simd.f64x2_add(@simd.f64x2_mul(cm, cm), @simd.f64x2_mul(dm, dm)),
        @simd.f64x2_add(@simd.f64x2_mul(am, am), @simd.f64x2_mul(bm, bm)),
      ),
    )
    let cu = cos_v[j]
    let su = sin_v[j]
    let e2r = @simd.f64x2_mul(half_v, @simd.f64x2_add(xkr, xmr))
    let e2i = @simd.f64x2_mul(half_v, @simd.f64x2_sub(xki, xmi))
    let d2r = @simd.f64x2_mul(half_v, @simd.f64x2_sub(xkr, xmr))
    let d2i = @simd.f64x2_mul(half_v, @simd.f64x2_add(xki, xmi))
    let o2r = @simd.f64x2_add(
      @simd.f64x2_mul(d2r, cu),
      @simd.f64x2_mul(d2i, su),
    )
    let o2i = @simd.f64x2_sub(
      @simd.f64x2_mul(d2i, cu),
      @simd.f64x2_mul(d2r, su),
    )
    re_v[j] = @simd.f64x2_sub(e2r, o2i)
    im_v[j] = @simd.f64x2_add(e2i, o2r)
    let out_re_m = @simd.f64x2_add(e2r, o2i)
    let out_im_m = @simd.f64x2_sub(o2r, e2i)
    re_v[m_hi] = @simd.i8x16_shuffle(
      out_re_m, re_m_prev, 0, 1, 2, 3, 4, 5, 6, 7, 24, 25, 26, 27, 28, 29, 30, 31,
    )
    im_v[m_hi] = @simd.i8x16_shuffle(
      out_im_m, im_m_prev, 0, 1, 2, 3, 4, 5, 6, 7, 24, 25, 26, 27, 28, 29, 30, 31,
    )
    re_m_prev = out_re_m
    im_m_prev = out_im_m
  }
  // k = quarter, q3 = n - quarter = 3 * quarter -> aligned at quarter + qh!
  let aq = @simd.f64x2_extract_lane(re_v[qh], 0)
  let bq = @simd.f64x2_extract_lane(im_v[qh], 0)
  let cq = @simd.f64x2_extract_lane(re_v[quarter + qh], 0)
  let dq = @simd.f64x2_extract_lane(im_v[quarter + qh], 0)
  let pr = 0.5 * (aq * dq + bq * cq)
  let pi = 0.25 * (cq * cq + dq * dq - aq * aq - bq * bq)
  re_v[qh] = @simd.i8x16_shuffle(
    @simd.f64x2_splat(pr),
    re_m_prev,
    0,
    1,
    2,
    3,
    4,
    5,
    6,
    7,
    24,
    25,
    26,
    27,
    28,
    29,
    30,
    31,
  )
  im_v[qh] = @simd.i8x16_shuffle(
    @simd.f64x2_splat(-pi),
    im_m_prev,
    0,
    1,
    2,
    3,
    4,
    5,
    6,
    7,
    24,
    25,
    26,
    27,
    28,
    29,
    30,
    31,
  )
  match self.half_plan {
    Some(hp) => hp.transform_inverse_v128(re_v, im_v)
    None => ()
  }
  unpack_real_pairs_v128(re_v, im_v, top + 1, cc)
}

///|
/// Linear autocorrelation convenience wrapper around `RealFftPlan`.
/// Allocates scratch buffers per call; prefer `RealFftPlan::autocorrelation`
/// directly in hot loops to avoid repeated heap allocations.
pub fn autocorrelation_fft(
  plan : FftPlan,
  x : FixedArray[Double],
  nx : Int32,
  ac : FixedArray[Double],
  max_lag~ : Int32,
) -> Unit {
  if max_lag < 0 || ac.length() == 0 {
    return
  }
  let n = plan.n
  if n == 2 {
    let mut lim = if nx < 0 { 0 } else if nx < 2 { nx } else { 2 }
    if lim > x.length() {
      lim = x.length()
    }
    let x0 = if lim > 0 { x[0] } else { 0.0 }
    let x1 = if lim > 1 { x[1] } else { 0.0 }
    ac[0] = x0 * x0 + x1 * x1
    if max_lag >= 1 && ac.length() > 1 {
      ac[1] = 2.0 * x0 * x1
    }
    return
  }
  let half = n / 2
  let (cos_u_v, sin_u_v) = build_unpack_twiddles_v128(plan.cos_u, plan.sin_u, n)
  let zero = @simd.f64x2_splat(0.0)
  let v_len = if half >= 4 { half / 2 } else { 0 }
  let s_len = if half < 4 { half } else { 0 }
  let rplan : RealFftPlan = {
    n,
    half,
    half_plan: match plan.half_plan {
      Some(hp) => hp
      None => FftPlan::new_internal(half, false)
    },
    cos_u: plan.cos_u,
    sin_u: plan.sin_u,
    cos_u_v,
    sin_u_v,
    buf_re_v: FixedArray::make(v_len, zero),
    buf_im_v: FixedArray::make(v_len, zero),
    buf_re: FixedArray::make(s_len, 0.0),
    buf_im: FixedArray::make(s_len, 0.0),
  }
  rplan.autocorrelation(x, nx, ac, max_lag~)
}

///|
/// Zero-allocation linear cross-correlation `cc[tau] = sum u[j] * v[j + tau]`
/// using caller-provided `re`/`im` scratch arrays of length >= `plan.n`:
/// real-pair forward packing (`N`-point complex FFT) plus a half-length
/// (`N/2`-point) real inverse FFT (3 half-length FFT equivalents total).
pub fn cross_correlation_fft_buf(
  plan : FftPlan,
  u : FixedArray[Double],
  nu : Int32,
  v : FixedArray[Double],
  nv : Int32,
  cc : FixedArray[Double],
  max_lag~ : Int32,
  re : FixedArray[Double],
  im : FixedArray[Double],
) -> Unit {
  if max_lag < 0 || cc.length() == 0 {
    return
  }
  let n = plan.n
  if re.length() < n || im.length() < n {
    abort(
      "cross_correlation_fft_buf: scratch buffer length smaller than plan size \{n}",
    )
  }
  let u_pos = if nu < 0 { 0 } else { nu }
  let v_pos = if nv < 0 { 0 } else { nv }
  let u_len = if u_pos < u.length() { u_pos } else { u.length() }
  let v_len = if v_pos < v.length() { v_pos } else { v.length() }
  let nu_clamped = if u_len < n { u_len } else { n }
  let nv_clamped = if v_len < n { v_len } else { n }
  let mut top = if max_lag < n - 1 { max_lag } else { n - 1 }
  if top > cc.length() - 1 {
    top = cc.length() - 1
  }
  if nu_clamped == 0 || nv_clamped == 0 {
    for tau in 0..<=top {
      cc[tau] = 0.0
    }
    return
  }
  for i in 0..<nu_clamped {
    re[i] = u[i]
  }
  for i in nu_clamped..<n {
    re[i] = 0.0
  }
  for i in 0..<nv_clamped {
    im[i] = v[i]
  }
  for i in nv_clamped..<n {
    im[i] = 0.0
  }
  // Single forward FFT of z = u + i*v.
  plan.transform_forward(re, im, pruned=false)
  if n == 2 {
    let x0 = re[0] * im[0]
    let x1 = re[1] * im[1]
    cc[0] = 0.5 * (x0 + x1)
    if top >= 1 {
      cc[1] = 0.5 * (x0 - x1)
    }
    return
  }
  let half = n / 2
  let quarter = half / 2
  let cos_u = plan.cos_u
  let sin_u = plan.sin_u
  // k = 0 and k = N/2: purely real product packed into Z_half[0].
  let x0 = re[0] * im[0]
  let xh = re[half] * im[half]
  re[0] = 0.5 * (x0 + xh)
  im[0] = 0.5 * (x0 - xh)
  // 1 <= k < N/4: unpack X[k] and X[half - k] from Z_full, then repack into
  // Z_half[0..<half] for a half-length real inverse FFT.
  for k in 1..<quarter {
    let m = half - k
    let nk = n - k
    let nm = n - m
    let ak = re[k]
    let bk = im[k]
    let ck = re[nk]
    let dk = im[nk]
    let am = re[m]
    let bm = im[m]
    let cm = re[nm]
    let dm = im[nm]
    let xkr = 0.5 * (ak * dk + bk * ck)
    let xki = 0.25 * (ck * ck + dk * dk - ak * ak - bk * bk)
    let xmr = 0.5 * (am * dm + bm * cm)
    let xmi = 0.25 * (cm * cm + dm * dm - am * am - bm * bm)
    let cu = cos_u[k]
    let su = sin_u[k]
    let e2r = 0.5 * (xkr + xmr)
    let e2i = 0.5 * (xki - xmi)
    let d2r = 0.5 * (xkr - xmr)
    let d2i = 0.5 * (xki + xmi)
    let o2r = d2r * cu + d2i * su
    let o2i = d2i * cu - d2r * su
    re[k] = e2r - o2i
    im[k] = e2i + o2r
    re[m] = e2r + o2i
    im[m] = o2r - e2i
  }
  if quarter > 0 {
    let q3 = n - quarter
    let aq = re[quarter]
    let bq = im[quarter]
    let cq = re[q3]
    let dq = im[q3]
    let pr = 0.5 * (aq * dq + bq * cq)
    let pi = 0.25 * (cq * cq + dq * dq - aq * aq - bq * bq)
    // Z_half[quarter] = conj(X[quarter])
    re[quarter] = pr
    im[quarter] = -pi
  }
  match plan.half_plan {
    Some(hp) => hp.transform(re, im, inverse=true)
    None => ()
  }
  unpack_real_pairs(re, im, top + 1, cc)
}

///|
/// Linear cross-correlation `cc[tau] = sum_{j=0}^{nu-1} u[j] * v[j + tau]`
/// for `0 <= tau <= max_lag`, computed via `IFFT(conj(FFT(u)) * FFT(v))`.
/// `plan.n` must be at least `next_pow2(max(nv, nu + max_lag))` to avoid
/// circular wrap-around.
pub fn cross_correlation_fft(
  plan : FftPlan,
  u : FixedArray[Double],
  nu : Int32,
  v : FixedArray[Double],
  nv : Int32,
  cc : FixedArray[Double],
  max_lag~ : Int32,
) -> Unit {
  if max_lag < 0 || cc.length() == 0 {
    return
  }
  let n = plan.n
  let re : FixedArray[Double] = FixedArray::make(n, 0.0)
  let im : FixedArray[Double] = FixedArray::make(n, 0.0)
  cross_correlation_fft_buf(plan, u, nu, v, nv, cc, max_lag~, re, im)
}
