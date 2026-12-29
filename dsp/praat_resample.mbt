// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

// Praat 7.0 Sound_resample (fon/Sound.cpp) and NUM_interpolate_sinc.
// The analysis front end needs the sharp Fourier cutoff and centred
// sampling grid. Keep the general-purpose polyphase resampler independent.

///|
fn praat_lowpass(x : FixedArray[Double], ratio : Double) -> FixedArray[Double] {
  let n = x.length()
  let nfft = next_pow2(n + 2000)
  let cut = @math.floor_int(ratio * nfft.to_double())
  // Packed real FFT: positions 1,2 are DC/Nyquist. Bin k starts at
  // 2*k+1 (one-based). An even cut keeps just the last bin's real part.
  let last = (cut - 2) / 2
  let gains = FixedArray::make(nfft / 2 + 1, 0.0)
  for k in 0..<=last {
    gains[k] = 1.0
  }
  let y = FixedArray::make(n, 0.0)
  RealFftPlan::new(nfft).filter_real(x, n, gains, y)
  if cut % 2 == 0 && last > 0 {
    // All complete bins are shift invariant. Project away the sine
    // component of the split bin at Praat's 1000-sample padding offset.
    let w = 2.0 * @math.PI * last.to_double() / nfft.to_double()
    let step = 2.0 * @math.cos(w)
    let s0 = @math.sin(1000.0 * w)
    let s1 = @math.sin(1001.0 * w)
    let mut a = s0
    let mut b = s1
    let mut dot = 0.0
    for i in 0..<n {
      dot += a * x[i]
      let next = step * b - a
      a = b
      b = next
    }
    let correction = 2.0 * dot / nfft.to_double()
    a = s0
    b = s1
    for i in 0..<n {
      y[i] -= correction * a
      let next = step * b - a
      a = b
      b = next
    }
  }
  y
}

///|
fn praat_taps(frac : Double, depth : Int32, taps : FixedArray[Double]) -> Unit {
  let scale = @math.PI / (depth.to_double() + 0.5)
  let mut numerator = 0.5 * @math.sin(@math.PI * frac) / @math.PI
  for j in 0..<depth {
    let l = j.to_double() + frac
    let r = j.to_double() + 1.0 - frac
    taps[depth - 1 - j] = numerator * (1.0 + @math.cos(scale * l)) / l
    taps[depth + j] = numerator * (1.0 + @math.cos(scale * r)) / r
    numerator = -numerator
  }
}

///|
/// Resample on Praat's symmetric sample grid for Burg and PowerCepstrogram.
/// For a slice, offset and duration refer to the original recording in seconds.
/// Change gender uses depth 10 and a whole-recording output length to
/// avoid rounding twice when converting back to the original rate.
pub fn praat_resample(
  x : FixedArray[Double],
  fs_in~ : Double,
  fs_out~ : Double,
  offset~ : Double = 0.0,
  duration~ : Double = 0.0,
  precision~ : Int32 = 50,
  output_length? : Int32,
) -> FixedArray[Double] {
  let n = x.length()
  if n == 0 || fs_in <= 0.0 || fs_out <= 0.0 {
    return FixedArray::make(0, 0.0)
  }
  let ratio = fs_out / fs_in
  if @math.abs(ratio - 1.0) < 1.0e-12 {
    return copy_samples(x)
  }
  let full = if duration > 0.0 { duration } else { n.to_double() / fs_in }
  let total = output_length.unwrap_or(@math.round_int(full * fs_out))
  let first = @math.round_int(offset * fs_out)
  let end = @math.round_int((offset + n.to_double() / fs_in) * fs_out).min(
    total,
  )
  let y = FixedArray::make(output_length.unwrap_or(end - first).max(0), 0.0)
  if y.length() == 0 {
    return y
  }
  let data = if ratio < 1.0 { praat_lowpass(x, ratio) } else { x }
  let origin = 0.5 * (full - (total - 1).to_double() / fs_out) * fs_in -
    0.5 -
    @math.floor(offset * fs_in + 0.5)
  let period = if fs_in == @math.floor(fs_in) && fs_out == @math.floor(fs_out) {
    fs_out.to_int() / gcd_int(fs_in.to_int(), fs_out.to_int()).max(1)
  } else {
    0
  }
  let size = if period > 0 && period <= 1024 { period } else { 1 }
  // Integer rates repeat the same fractional phase. Pack the two possible
  // input alignments once and use one contiguous vector dot per output.
  let taps = precision.max(3).min(50)
  let packed = period == size && n >= 2 * taps
  let (even, odd) = if packed { pack_even_odd_v128(data, n) } else { ([], []) }
  let table = FixedArray::make(
    if packed {
      size * taps
    } else {
      0
    },
    @simd.f64x2_splat(0.0),
  )
  // Non-integer FormantPath ceilings rarely repeat a fractional phase.
  // Factor cos(w*(j+f)) so each sample needs just one sin/cos pair
  // for the taper instead of 2*depth cosine evaluations.
  let omega = @math.PI / (taps.to_double() + 0.5)
  let cosines = FixedArray::makei(if packed { 0 } else { taps + 1 }, j => {
    @math.cos(omega * j.to_double())
  })
  let sines = FixedArray::makei(cosines.length(), j => {
    @math.sin(omega * j.to_double())
  })
  let ready = FixedArray::make(size, false)
  let edge = FixedArray::make(100, 0.0)
  for i in 0..<y.length() {
    let pos = origin + (first + i).to_double() / ratio
    let k = @math.floor_int(pos)
    let f = pos - k.to_double()
    let depth = (k + 1).min(n - k - 1).min(taps)
    if k < 0 || k >= n - 1 || f < 1.0e-10 || f > 1.0 - 1.0e-10 {
      y[i] = data[@math.round_int(pos).max(0).min(n - 1)]
    } else if depth == 1 {
      y[i] = data[k] + f * (data[k + 1] - data[k])
    } else if depth == 2 {
      let l = data[k]
      let r = data[k + 1]
      let dl = 0.5 * (r - data[k - 1])
      let dr = 0.5 * (data[k + 2] - l)
      y[i] = l * (1.0 - f) +
        r * f -
        f *
        (1.0 - f) *
        (0.5 * (dr - dl) + (f - 0.5) * (dl + dr - 2.0 * (r - l)))
    } else {
      let start = k + 1 - depth
      if packed && depth == taps {
        let ph = i % size
        let base = taps * ph
        if !ready[ph] {
          praat_taps(f, depth, edge)
          for j in 0..<taps {
            table[base + j] = f64x2_pair(edge[2 * j], edge[2 * j + 1])
          }
          ready[ph] = true
        }
        let xv = if start % 2 == 0 { even } else { odd }
        let p = start / 2
        let mut acc = @simd.f64x2_splat(0.0)
        for j in 0..<taps {
          acc = @simd.f64x2_add(
            acc,
            @simd.f64x2_mul(xv[p + j], table[base + j]),
          )
        }
        y[i] = @simd.f64x2_extract_lane(acc, 0) +
          @simd.f64x2_extract_lane(acc, 1)
      } else if depth == taps {
        let c = @math.cos(omega * f)
        let s = @math.sin(omega * f)
        let mut scale = 0.5 * @math.sin(@math.PI * f) / @math.PI
        let mut sum = 0.0
        for j in 0..<taps {
          let l = j.to_double() + f
          let r = j.to_double() + 1.0 - f
          let wl = 1.0 + (cosines[j] * c - sines[j] * s)
          let wr = 1.0 + (cosines[j + 1] * c + sines[j + 1] * s)
          sum += scale * wl / l * data[k - j] + scale * wr / r * data[k + 1 + j]
          scale = -scale
        }
        y[i] = sum
      } else {
        praat_taps(f, depth, edge)
        let mut sum = 0.0
        for j in 0..<(2 * depth) {
          sum += edge[j] * data[start + j]
        }
        y[i] = sum
      }
    }
  }
  y
}
