// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

// Praat `To PowerCepstrogram...` and `PowerCepstrogram: Get CPPS...`
// (Smoothed Cepstral Peak Prominence), ported from LPC/PowerCepstrogram.cpp
// and LPC/Sound_to_PowerCepstrogram.cpp.

///|
fn empty_power_cepstrogram() -> @types.PowerCepstrogram {
  {
    t1: 0.0,
    dt: 0.0,
    number_of_time_frames: 0,
    q1: 0.0,
    dq: 0.0,
    number_of_quefrency_bins: 0,
    power: FixedArray::make(0, 0.0),
  }
}

///|
/// Compute a Praat-compatible `PowerCepstrogram` directly from an already
/// resampled and pre-emphasized signal `data` at sampling rate `fs`.
///
/// Enables sharing the resampling + pre-emphasis front end with `formants`
/// (or across multiple cepstrogram passes) without duplicating DSP work.
pub fn power_cepstrogram_from_preprocessed(
  data : FixedArray[Double],
  fs~ : Double,
  pitch_floor~ : Double = 60.0,
  time_step~ : Double = 0.002,
  span? : @types.AnalysisSpan,
  input_duration? : Double,
) -> @types.PowerCepstrogram {
  let n = data.length()
  if n < 4 || fs <= 0.0 || pitch_floor <= 0.0 || time_step <= 0.0 {
    return empty_power_cepstrogram()
  }
  let w_phys = 6.0 / pitch_floor
  let nwin = @math.round_int(w_phys * fs)
  if nwin < 4 {
    return empty_power_cepstrogram()
  }
  guard resampled_grid(
      n,
      fs,
      w_phys,
      time_step,
      span,
      input_duration,
      burg=false,
    )
    is Some((sa, x1)) else {
    return empty_power_cepstrogram()
  }
  let { count: nframes, t1, .. } = sa
  let win = sound_gaussian(nwin)
  let nfft = @dsp.next_pow2(nwin)
  let half_nfft = nfft / 2
  let nq = half_nfft + 1
  let dq = 1.0 / fs
  let rplan = @dsp.RealFftPlan::new(nfft)
  let frame_buf : FixedArray[Double] = FixedArray::make(nwin, 0.0)
  let log_spec : FixedArray[Double] = FixedArray::make(nq, 0.0)
  let cep_out : FixedArray[Double] = FixedArray::make(nq, 0.0)
  let power : FixedArray[Double] = FixedArray::make(nq * nframes, 0.0)
  let psd_scale = 2.0 * dq * dq
  for iframe in 0..<nframes {
    let start = sa.window_start(iframe, w_phys, fs, x1~)
    let mut mean = 0.0
    if start >= 0 && start + nwin <= n {
      for k in 0..<nwin {
        mean += data[start + k]
      }
      mean /= nwin.to_double()
      for k in 0..<nwin {
        frame_buf[k] = (data[start + k] - mean) * win[k]
      }
    } else {
      for k in 0..<nwin {
        let idx = start + k
        if idx >= 0 && idx < n {
          mean += data[idx]
        }
      }
      mean /= nwin.to_double()
      for k in 0..<nwin {
        let idx = start + k
        let v = if idx >= 0 && idx < n { data[idx] - mean } else { 0.0 }
        frame_buf[k] = v * win[k]
      }
    }
    rplan.forward_power(frame_buf, nwin, log_spec)
    for k in 0..<=half_nfft {
      let p = log_spec[k] * psd_scale
      log_spec[k] = @math.ln(p + 1.0e-300)
    }
    rplan.inverse_real_even(log_spec, cep_out, nq)
    for q in 0..<nq {
      let c = cep_out[q] * fs
      power[q * nframes + iframe] = c * c
    }
  }
  {
    t1,
    dt: time_step,
    number_of_time_frames: nframes,
    q1: 0.0,
    dq,
    number_of_quefrency_bins: nq,
    power,
  }
}

///|
/// Compute a Praat-compatible `PowerCepstrogram` from `samples`.
///
/// Resamples to `2 * maximum_frequency`, applies optional
/// first-order pre-emphasis (`pre_emphasis_from`), windows each frame
/// with a Gaussian window spanning `6 / pitch_floor` s (effective length
/// `3 / pitch_floor`), and computes the squared real cepstrum of the log
/// power spectrum via forward + inverse FFT.
pub fn power_cepstrogram(
  samples : FixedArray[Double],
  sample_rate~ : Double,
  pitch_floor~ : Double = 60.0,
  time_step~ : Double = 0.002,
  maximum_frequency~ : Double = 5000.0,
  pre_emphasis_from~ : Double = 50.0,
) -> @types.PowerCepstrogram {
  let nx = samples.length()
  if nx == 0 ||
    sample_rate <= 0.0 ||
    pitch_floor <= 0.0 ||
    time_step <= 0.0 ||
    maximum_frequency <= 0.0 {
    return empty_power_cepstrogram()
  }
  let target_fs = 2.0 * maximum_frequency
  let same_rate = @math.abs(sample_rate - target_fs) < 1.0e-9 * sample_rate
  let data : FixedArray[Double] = if same_rate {
    let copy = FixedArray::make(nx, 0.0)
    for i in 0..<nx {
      copy[i] = samples[i]
    }
    copy
  } else {
    @dsp.praat_resample(samples, fs_in=sample_rate, fs_out=target_fs)
  }
  let fs = if same_rate { sample_rate } else { target_fs }
  let n = data.length()
  if n < 4 {
    return empty_power_cepstrogram()
  }
  if pre_emphasis_from > 0.0 {
    let alpha = @math.exp(-2.0 * @math.PI * pre_emphasis_from / fs)
    let mut i = n - 1
    while i >= 1 {
      data[i] -= alpha * data[i - 1]
      i -= 1
    }
  }
  power_cepstrogram_from_preprocessed(
    data,
    fs~,
    pitch_floor~,
    time_step~,
    input_duration?=if same_rate {
      None
    } else {
      Some(nx.to_double() / sample_rate)
    },
  )
}

///|
/// In-place Hoare quickselect: places the `k`-th smallest element of
/// `a[0..<n]` at `a[k]`, with all `a[0..<k] <= a[k]`.
fn quickselect(a : FixedArray[Double], n : Int32, k : Int32) -> Double {
  let mut lo = 0
  let mut hi = n - 1
  while lo < hi {
    let mid = (lo + hi) / 2
    // Median-of-three pivot selection for O(N) performance on sorted/noisy inputs.
    if a[mid] < a[lo] {
      let t = a[lo]
      a[lo] = a[mid]
      a[mid] = t
    }
    if a[hi] < a[lo] {
      let t = a[lo]
      a[lo] = a[hi]
      a[hi] = t
    }
    if a[mid] < a[hi] {
      let t = a[mid]
      a[mid] = a[hi]
      a[hi] = t
    }
    let pivot = a[hi]
    let mut i = lo
    let mut j = hi - 1
    while true {
      while i <= j && a[i] < pivot {
        i += 1
      }
      while j >= i && a[j] > pivot {
        j -= 1
      }
      if i >= j {
        break
      }
      let t = a[i]
      a[i] = a[j]
      a[j] = t
      i += 1
      j -= 1
    }
    let t = a[i]
    a[i] = a[hi]
    a[hi] = t
    if k == i {
      return a[k]
    } else if k < i {
      hi = i - 1
    } else {
      lo = i + 1
    }
  }
  a[k]
}

///|
fn median_in_place(scratch : FixedArray[Double], n : Int32) -> Double {
  let mid = n / 2
  let hi_val = quickselect(scratch, n, mid)
  if n % 2 == 1 {
    hi_val
  } else {
    let mut lo_val = scratch[0]
    for i in 1..<mid {
      if scratch[i] > lo_val {
        lo_val = scratch[i]
      }
    }
    0.5 * (lo_val + hi_val)
  }
}

///|
// Integrate the piecewise-linear interpolant over a symmetric window,
// as in Sampled_getMean(interpolate=true). The time axis includes half
// a sample of constant extrapolation. The quefrency domain ends exactly
// at its first and last centres. All weights are nonnegative.
fn smooth_line(
  line : FixedArray[Double],
  n : Int32,
  width : Double,
  time_axis : Bool,
  pref : FixedArray[Double],
  suff : FixedArray[Double],
  dst : FixedArray[Double],
) -> Unit {
  if n < 2 || width < 2.0 {
    for i in 0..<n {
      dst[i] = line[i]
    }
    return
  }
  let h = @math.dmin(width * 0.5, n.to_double())
  let r = @math.floor_int(h)
  let frac = h - r.to_double()
  let outer = 0.5 * frac * frac
  let inner = 0.5 + frac - outer
  let extra = if time_axis { 0.5 } else { 0.0 }
  let end_weight = 0.5 + @math.dmin(extra, frac)
  let w = 2 * r - 1
  // van Herk/Gil-Werman prefix and suffix blocks for long interiors.
  if r > 16 {
    for i in 0..<n {
      let value = if !time_axis && (i == 0 || i == n - 1) {
        0.5 * line[i]
      } else {
        line[i]
      }
      pref[i] = if i % w == 0 { value } else { pref[i - 1] + value }
    }
    for j in 0..<n {
      let i = n - 1 - j
      let value = if !time_axis && (i == 0 || i == n - 1) {
        0.5 * line[i]
      } else {
        line[i]
      }
      suff[i] = if j == 0 || (i + 1) % w == 0 {
        value
      } else {
        suff[i + 1] + value
      }
    }
  }
  for i in 0..<n {
    let left = i - r
    let right = i + r
    // The default 10- and 5-sample smoothers spend almost all their
    // time in the interior. No per-tap bounds or endpoint weights here.
    if r <= 16 && left > 0 && right < n - 1 {
      let mut sum = 0.0
      for k in (left + 1)..<right {
        sum += line[k]
      }
      sum += inner * line[left] + outer * line[left - 1]
      sum += inner * line[right] + outer * line[right + 1]
      dst[i] = sum / width
      continue
    }
    let lo = (left + 1).max(0)
    let hi = (right - 1).min(n - 1)
    let mut sum = 0.0
    if r <= 16 {
      for k in lo..<=hi {
        let edge = !time_axis && (k == 0 || k == n - 1)
        sum += if edge { 0.5 * line[k] } else { line[k] }
      }
    } else {
      sum = if lo / w == hi / w {
        if lo % w == 0 {
          pref[hi]
        } else {
          suff[lo]
        }
      } else {
        suff[lo] + pref[hi]
      }
    }
    if left > 0 {
      sum += inner * line[left] + outer * line[left - 1]
    } else if left == 0 {
      sum += end_weight * line[0]
    }
    if right < n - 1 {
      sum += inner * line[right] + outer * line[right + 1]
    } else if right == n - 1 {
      sum += end_weight * line[n - 1]
    }
    let span = @math.dmin(h, i.to_double() + extra) +
      @math.dmin(h, (n - 1 - i).to_double() + extra)
    dst[i] = sum / span
  }
}

///|
// Operate a row/column at a time. The caller owns this work grid, so
// smoothing needs O(max(nt,nq)) scratch instead of two more full grids.
fn smooth_cepstral_grid(
  work : FixedArray[Double],
  nq : Int32,
  nt : Int32,
  time_width : Double,
  q_width : Double,
) -> Unit {
  let size = nt.max(nq)
  let line = FixedArray::make(size, 0.0)
  let pref = FixedArray::make(size, 0.0)
  let suff = FixedArray::make(size, 0.0)
  let dst = FixedArray::make(size, 0.0)
  if time_width >= 2.0 {
    for q in 0..<nq {
      for t in 0..<nt {
        line[t] = work[q * nt + t]
      }
      smooth_line(line, nt, time_width, true, pref, suff, dst)
      for t in 0..<nt {
        work[q * nt + t] = dst[t]
      }
    }
  }
  if q_width >= 2.0 {
    for t in 0..<nt {
      for q in 0..<nq {
        line[q] = work[q * nt + t]
      }
      smooth_line(line, nq, q_width, false, pref, suff, dst)
      for q in 0..<nq {
        work[q * nt + t] = dst[q]
      }
    }
  }
}

///|
/// Compute Smoothed Cepstral Peak Prominence (`CPPS`, in dB) from a
/// `PowerCepstrogram`, matching Praat's `PowerCepstrogram: Get CPPS...`.
pub fn cpps(
  cepstrogram : @types.PowerCepstrogram,
  subtract_tilt_before_smoothing~ : Bool = true,
  time_averaging_window~ : Double = 0.02,
  quefrency_averaging_window~ : Double = 0.0005,
  peak_search_pitch_floor~ : Double = 60.0,
  peak_search_pitch_ceiling~ : Double = 330.0,
  tolerance~ : Double = 0.05,
  interpolation~ : String = "parabolic",
  tilt_line_quefrency_min~ : Double = 0.001,
  tilt_line_quefrency_max~ : Double = 0.05,
  line_type~ : String = "exponential_decay",
  fit_method~ : String = "robust_slow",
  frame_range? : (Double, Double),
) -> Double? {
  ignore(tolerance)
  let nt = cepstrogram.number_of_time_frames
  let nq = cepstrogram.number_of_quefrency_bins
  if nt < 1 ||
    nq < 3 ||
    cepstrogram.dt <= 0.0 ||
    cepstrogram.dq <= 0.0 ||
    peak_search_pitch_floor <= 0.0 ||
    peak_search_pitch_ceiling <= peak_search_pitch_floor {
    return None
  }
  let q_end = cepstrogram.q1 + (nq - 1).to_double() * cepstrogram.dq
  let fit_q_min = @math.dmax(tilt_line_quefrency_min, cepstrogram.dq)
  let fit_q_max = if tilt_line_quefrency_max > fit_q_min {
    @math.dmin(tilt_line_quefrency_max, q_end)
  } else {
    q_end
  }
  let exp_decay = line_type == "exponential_decay"
  // Precompute per-quefrency x values and fit indices once for all frames.
  let q_x_all : FixedArray[Double] = FixedArray::make(nq, 0.0)
  let fit_idx_arr : Array[Int32] = []
  for q in 0..<nq {
    let qv = cepstrogram.q1 + q.to_double() * cepstrogram.dq
    q_x_all[q] = if exp_decay {
      @math.ln(if qv > 0.0 { qv } else { 0.5 * cepstrogram.dq })
    } else {
      qv
    }
    if qv >= fit_q_min && qv <= fit_q_max && (!exp_decay || qv > 0.0) {
      fit_idx_arr.push(q)
    }
  }
  let n_fit = fit_idx_arr.length()
  if n_fit < 3 {
    return None
  }
  let fit_indices : FixedArray[Int32] = FixedArray::make(n_fit, 0)
  let fit_xs : FixedArray[Double] = FixedArray::make(n_fit, 0.0)
  let mut fit_sx = 0.0
  let mut fit_sxx = 0.0
  for i in 0..<n_fit {
    let q = fit_idx_arr[i]
    fit_indices[i] = q
    let xv = q_x_all[q]
    fit_xs[i] = xv
    fit_sx += xv
    fit_sxx += xv * xv
  }
  let ols_denom = n_fit.to_double() * fit_sxx - fit_sx * fit_sx
  let fit_ys : FixedArray[Double] = FixedArray::make(n_fit, 0.0)
  let plan = TrendPlan::new(fit_xs, fit_sx, ols_denom, fit_method)
  let work = FixedArray::make(nq * nt, 0.0)
  let col_db = FixedArray::make(nq, 0.0)
  let db_scale = 10.0 / @math.LN10
  let inv_db_scale = @math.LN10 / 10.0
  if subtract_tilt_before_smoothing {
    for t in 0..<nt {
      // The caller may supply a long overlap for other analyzers. Only
      // fit columns that can contribute to a retained smoothing window.
      if frame_range is Some((start, end)) {
        let time = cepstrogram.t1 + t.to_double() * cepstrogram.dt
        let margin = 0.5 * @math.dmax(0.0, time_averaging_window) +
          cepstrogram.dt
        if time < start - margin - 1.0e-9 || time > end + margin {
          continue
        }
      }
      for q in 0..<nq {
        col_db[q] = db_scale * @math.ln(cepstrogram.power[q * nt + t] + 1.0e-30)
      }
      for i in 0..<n_fit {
        fit_ys[i] = col_db[fit_indices[i]]
      }
      let (a, b) = plan.fit(fit_ys)
      for q in 0..<nq {
        let diff = col_db[q] - (a + b * q_x_all[q])
        work[q * nt + t] = if diff <= 0.0 {
          1.0
        } else {
          @math.exp(diff * inv_db_scale)
        }
      }
    }
  } else {
    for i in 0..<(nq * nt) {
      work[i] = cepstrogram.power[i]
    }
  }
  smooth_cepstral_grid(
    work,
    nq,
    nt,
    time_averaging_window / cepstrogram.dt,
    quefrency_averaging_window / cepstrogram.dq,
  )
  let q_search_min = 1.0 / peak_search_pitch_ceiling
  let q_search_max = 1.0 / peak_search_pitch_floor
  let mut i_lo = @math.ceil_int(
    (q_search_min - cepstrogram.q1) / cepstrogram.dq,
  )
  let mut i_hi = @math.floor_int(
    (q_search_max - cepstrogram.q1) / cepstrogram.dq,
  )
  if i_lo < 1 {
    i_lo = 1
  }
  if i_hi > nq - 2 {
    i_hi = nq - 2
  }
  if i_hi < i_lo {
    return None
  }
  let use_parabolic = interpolation != "none"
  let mut cpp_sum = 0.0
  let mut cpp_count = 0
  for t in 0..<nt {
    if frame_range is Some((start, end)) {
      let time = cepstrogram.t1 + t.to_double() * cepstrogram.dt
      if time < start - 1.0e-9 || time >= end - 1.0e-9 {
        continue
      }
    }
    for q in 0..<nq {
      col_db[q] = db_scale * @math.ln(work[q * nt + t] + 1.0e-30)
    }
    for i in 0..<n_fit {
      fit_ys[i] = col_db[fit_indices[i]]
    }
    let (a, b) = plan.fit(fit_ys)
    // Compare interpolated heights, including peaks at either search edge.
    let mut q_peak = cepstrogram.q1 + i_lo.to_double() * cepstrogram.dq
    let mut db_peak = col_db[i_lo]
    for i in i_lo..<=i_hi {
      let mut y = col_db[i]
      let mut delta = 0.0
      if use_parabolic && y > col_db[i - 1] && y >= col_db[i + 1] {
        let dr = 0.5 * (col_db[i + 1] - col_db[i - 1])
        let d2 = y - col_db[i - 1] + (y - col_db[i + 1])
        delta = dr / d2
        y += 0.5 * dr * delta
      }
      if y > db_peak {
        q_peak = @math.dmin(
          q_search_max,
          @math.dmax(
            q_search_min,
            cepstrogram.q1 + (i.to_double() + delta) * cepstrogram.dq,
          ),
        )
        db_peak = y
      }
    }
    let x_peak = if exp_decay && q_peak > 0.0 {
      @math.ln(q_peak)
    } else {
      q_peak
    }
    cpp_sum += db_peak - (a + b * x_peak)
    cpp_count += 1
  }
  if cpp_count > 0 {
    Some(cpp_sum / cpp_count.to_double())
  } else {
    None
  }
}
