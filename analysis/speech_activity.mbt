// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

///|
/// Praat Spectrogram_getLongtermSpectralFlatness. Sum the per-bin
/// log10 geometric/arithmetic ratios. Block suffixes plus a running
/// prefix preserve very quiet windows after large transients.
fn spectral_flatness(
  s : @types.Spectrogram,
  low : Double,
  long : Double,
  short : Double,
) -> FixedArray[Double] {
  let n = s.number_of_time_frames
  let score = FixedArray::make(n, 0.0)
  if n == 0 {
    return score
  }
  let first = (@math.floor_int(low / s.df) - 1).max(0)
  let width = @math.round_int(long / s.dt).max(1).min(n)
  let row = FixedArray::make(n, 0.0)
  let pref = FixedArray::make(n, 0.0)
  let suff = FixedArray::make(n, 0.0)
  let avg = FixedArray::make(n, 0.0)
  let logs = FixedArray::make(n, 0.0)
  for band in first..<s.number_of_frequency_bands {
    for t in 0..<n {
      row[t] = s.power[band * n + t]
    }
    smooth_line(row, n, short / s.dt, true, pref, suff, avg)
    for j in 0..<n {
      let i = n - 1 - j
      suff[i] = if j == 0 || (i + 1) % width == 0 {
        avg[i]
      } else {
        avg[i] + suff[i + 1]
      }
    }
    let mut sum = 0.0
    let mut logsum = 0.0
    let mut count = 0
    for t in 0..<n {
      if t % width == 0 {
        sum = 0.0
      }
      sum += avg[t]
      if t >= width && avg[t - width] > 0.0 {
        logsum -= logs[t - width]
        count -= 1
      }
      if avg[t] > 0.0 {
        logs[t] = @math.log10(avg[t])
        logsum += logs[t]
        count += 1
      }
      if count > 0 {
        let start = t - width + 1
        let total = if start > 0 && start % width != 0 {
          sum + suff[start]
        } else {
          sum
        }
        score[t] += logsum / count.to_double() -
          @math.log10(total / count.to_double())
      } else {
        logsum = 0.0
      }
    }
  }
  score
}

///|
/// Compute intensity from the original spectrogram, smoothing power
/// over 64 ms before conversion to dB.
fn activity_intensity(s : @types.Spectrogram) -> @types.IntensityTier {
  let n = s.number_of_time_frames
  let power = FixedArray::make(n, 0.0)
  let values = FixedArray::make(n, 0.0)
  if n > 0 {
    let from = (@math.floor_int(80.0 / s.df) - 1).max(0)
    let to = @math.ceil_int(8000.0 / s.df).min(s.number_of_frequency_bands)
    for b in from..<to {
      for t in 0..<n {
        power[t] += s.power[b * n + t]
      }
    }
    smooth_line(
      power,
      n,
      0.064 / s.dt,
      true,
      FixedArray::make(n, 0.0),
      FixedArray::make(n, 0.0),
      values,
    )
    for t, p in values {
      values[t] = 10.0 * @math.log10(@math.dmax(p / 4.0e-10, 1.0e-30))
    }
  }
  { t1: s.t1, dt: s.dt, values, }
}

///|
/// Silence overrides the activity decision. Praat suppresses a final
/// split less than 20 ms from the end of a sounding interval.
fn combine_activity(
  energy : @types.IntervalTier,
  vad : @types.IntervalTier,
  silence : String,
) -> @types.IntervalTier {
  let intervals : Array[@types.TextInterval] = []
  let mut j = 0
  for e in energy.intervals {
    let mut xmin = e.xmin
    while xmin < e.xmax && j < vad.intervals.length() {
      if vad.intervals[j].xmax <= xmin {
        j += 1
        continue
      }
      let v = vad.intervals[j]
      let xmax = if e.text == silence || v.xmax > e.xmax - 0.02 {
        e.xmax
      } else {
        v.xmax
      }
      let text = if e.text == silence { silence } else { v.text }
      let last = intervals.length() - 1
      if last >= 0 && intervals[last].text == text {
        intervals[last] = { ..intervals[last], xmax, }
      } else {
        intervals.push({ xmin, xmax, text, })
      }
      xmin = xmax
    }
  }
  { ..energy, name: "union", intervals, }
}

///|
/// Coherent 3-frame whitened periodicity in [0, 1]. Locally whitening the
/// 40 ms power spectrum with a regularized 500 Hz envelope removes smooth
/// noise coloration and amplitude modulation while preserving harmonic combs.
fn whitened_periodicity(
  samples : FixedArray[Double],
  sample_rate : Double,
  t1 : Double,
  dt : Double,
  n : Int32,
  min_frequency : Double,
  max_frequency : Double,
) -> FixedArray[Double] {
  let out = FixedArray::make(n, 0.0)
  let nx = samples.length()
  if n == 0 || nx < 16 || sample_rate <= 0.0 {
    return out
  }
  let nwin = @math.round_int(0.04 * sample_rate).max(16).min(nx)
  let nfft = @dsp.next_pow2(2 * nwin).max(256)
  let half = nfft / 2
  let min_lag = @math.floor_int(sample_rate / 500.0).max(2)
  let max_lag = @math.ceil_int(sample_rate / 65.0).min(nwin / 2).min(half - 1)
  if max_lag <= min_lag + 2 {
    return out
  }
  let n_lags = max_lag - min_lag + 1
  let bin_hz = sample_rate / nfft.to_double()
  let f_lo = @math.dmax(min_frequency, 70.0)
  let f_hi = @math.dmin(@math.dmin(max_frequency, 3500.0), 0.5 * sample_rate)
  let k_lo = @math.floor_int(f_lo / bin_hz).max(1)
  let k_hi = @math.ceil_int(f_hi / bin_hz).min(half - 1)
  let k_len = k_hi - k_lo + 1
  if k_len <= 4 {
    return out
  }
  let env_bins = @math.dmax(5.0, 500.0 / bin_hz)
  let win = FixedArray::makei(nwin, k => {
    0.5 -
    0.5 * @math.cos(2.0 * @math.PI * (k.to_double() + 0.5) / nwin.to_double())
  })
  let rplan = @dsp.RealFftPlan::new(nfft)
  let frame_buf = FixedArray::make(nwin, 0.0)
  let pwr = FixedArray::make(half + 1, 0.0)
  let band_pwr = FixedArray::make(k_len, 0.0)
  let pref = FixedArray::make(k_len, 0.0)
  let suff = FixedArray::make(k_len, 0.0)
  let env = FixedArray::make(k_len, 0.0)
  let whitened = FixedArray::make(half + 1, 0.0)
  let ac_buf = FixedArray::make(max_lag + 2, 0.0)
  let ring = FixedArray::make(3 * n_lags, 0.0)
  let avg_lag = FixedArray::make(n_lags, 0.0)
  fn flush_frame(m : Int32) -> Unit {
    let lo = (m - 1).max(0)
    let hi = (m + 1).min(n - 1)
    let inv = 1.0 / (hi - lo + 1).to_double()
    for l in 0..<n_lags {
      let mut s = 0.0
      for t in lo..<=hi {
        s += ring[t % 3 * n_lags + l]
      }
      avg_lag[l] = s * inv
    }
    let mut best = 0.0
    for l in 1..<(n_lags - 1) {
      let v = avg_lag[l]
      if v > avg_lag[l - 1] && v >= avg_lag[l + 1] && v > best {
        best = v
      }
    }
    out[m] = best
  }
  for t in 0..<n {
    let row_off = t % 3 * n_lags
    let tc = t1 + t.to_double() * dt
    let start = @math.round_int(tc * sample_rate) - nwin / 2
    let mut mean = 0.0
    if start >= 0 && start + nwin <= nx {
      for k in 0..<nwin {
        mean += samples[start + k]
      }
      mean /= nwin.to_double()
    } else {
      for k in 0..<nwin {
        let idx = start + k
        if idx >= 0 && idx < nx {
          mean += samples[idx]
        }
      }
      mean /= nwin.to_double()
    }
    let mut energy = 0.0
    if start >= 0 && start + nwin <= nx {
      for k in 0..<nwin {
        let v = (samples[start + k] - mean) * win[k]
        frame_buf[k] = v
        energy += v * v
      }
    } else {
      for k in 0..<nwin {
        let idx = start + k
        let raw = if idx >= 0 && idx < nx { samples[idx] } else { 0.0 }
        let v = (raw - mean) * win[k]
        frame_buf[k] = v
        energy += v * v
      }
    }
    if energy <= 1.0e-30 {
      for l in 0..<n_lags {
        ring[row_off + l] = 0.0
      }
    } else {
      rplan.forward_power(frame_buf, nwin, pwr)
      for j in 0..<k_len {
        band_pwr[j] = pwr[k_lo + j]
      }
      smooth_line(band_pwr, k_len, env_bins, false, pref, suff, env)
      let mut peak_env = 0.0
      for j in 0..<k_len {
        if env[j] > peak_env {
          peak_env = env[j]
        }
      }
      let reg = 0.005 * peak_env + 1.0e-30
      for k in 0..<=half {
        whitened[k] = 0.0
      }
      let mut sum_w = 0.0
      for j in 0..<k_len {
        let denom = env[j] + reg
        sum_w += band_pwr[j] / denom
        whitened[k_lo + j] = (band_pwr[j] - env[j]) / denom
      }
      if sum_w > 0.0 {
        rplan.inverse_real_even(whitened, ac_buf, max_lag + 2)
        let scale = nfft.to_double() / (2.0 * sum_w)
        for l in 0..<n_lags {
          ring[row_off + l] = ac_buf[min_lag + l] * scale
        }
      } else {
        for l in 0..<n_lags {
          ring[row_off + l] = 0.0
        }
      }
    }
    if t >= 1 {
      flush_frame(t - 1)
    }
  }
  flush_frame(n - 1)
  out
}

///|
/// Gain-normalized temporal spectral flatness and total in-band power.
/// Dividing each short-term smoothed frame by its total in-band power makes
/// the temporal flatness invariant to broadband amplitude modulation.
fn normalized_spectral_flatness(
  s : @types.Spectrogram,
  low : Double,
  long : Double,
  short : Double,
) -> (FixedArray[Double], FixedArray[Double]) {
  let n = s.number_of_time_frames
  let score = FixedArray::make(n, 0.0)
  let energy = FixedArray::make(n, 0.0)
  if n == 0 {
    return (score, energy)
  }
  let first = (@math.floor_int(low / s.df) - 1).max(0)
  let nb = s.number_of_frequency_bands
  let k_bins = nb - first
  if k_bins <= 0 {
    return (score, energy)
  }
  let width = @math.round_int(long / s.dt).max(1).min(n)
  let row = FixedArray::make(n, 0.0)
  let pref = FixedArray::make(n, 0.0)
  let suff = FixedArray::make(n, 0.0)
  let avg = FixedArray::make(n, 0.0)
  let logs = FixedArray::make(n, 0.0)
  // Pass 1: total in-band smoothed power per frame for gain normalization.
  for band in first..<nb {
    for t in 0..<n {
      row[t] = s.power[band * n + t]
    }
    smooth_line(row, n, short / s.dt, true, pref, suff, avg)
    for t in 0..<n {
      energy[t] += avg[t]
    }
  }
  // Pass 2: trailing long-window flatness of normalized spectral shape.
  let bin_scale = 297.0 / k_bins.to_double()
  for band in first..<nb {
    for t in 0..<n {
      row[t] = s.power[band * n + t]
    }
    smooth_line(row, n, short / s.dt, true, pref, suff, avg)
    for t in 0..<n {
      avg[t] = if energy[t] > 0.0 { avg[t] / energy[t] } else { 0.0 }
    }
    for j in 0..<n {
      let i = n - 1 - j
      suff[i] = if j == 0 || (i + 1) % width == 0 {
        avg[i]
      } else {
        avg[i] + suff[i + 1]
      }
    }
    let mut sum = 0.0
    let mut logsum = 0.0
    let mut count = 0
    for t in 0..<n {
      if t % width == 0 {
        sum = 0.0
      }
      sum += avg[t]
      if t >= width && avg[t - width] > 0.0 {
        logsum -= logs[t - width]
        count -= 1
      }
      if avg[t] > 0.0 {
        logs[t] = @math.log10(avg[t])
        logsum += logs[t]
        count += 1
      }
      if count > 0 {
        let start = t - width + 1
        let total = if start > 0 && start % width != 0 {
          sum + suff[start]
        } else {
          sum
        }
        score[t] += bin_scale *
          (logsum / count.to_double() - @math.log10(total / count.to_double()))
      } else {
        logsum = 0.0
      }
    }
  }
  (score, energy)
}

///|
/// Top-k mean of a small array (size <= 16) in place via partial selection.
fn top_k_mean(vals : FixedArray[Double], m : Int32, k : Int32) -> Double {
  let take = k.min(m)
  if take <= 0 {
    return 0.0
  }
  let mut sum = 0.0
  for i in 0..<take {
    let mut best = i
    for j in (i + 1)..<m {
      if vals[j] > vals[best] {
        best = j
      }
    }
    let tmp = vals[i]
    vals[i] = vals[best]
    vals[best] = tmp
    sum += vals[i]
  }
  sum / take.to_double()
}

///|
/// Track 16-band local noise floors and an adaptive LSFM baseline using a
/// symmetric sliding window that excludes clearly voiced frames whenever
/// enough unvoiced frames exist in the neighborhood.
fn adaptive_noise_features(
  s : @types.Spectrogram,
  low : Double,
  long : Double,
  short : Double,
  voicing : FixedArray[Double],
  shape_ltsf : FixedArray[Double],
) -> (
  FixedArray[Double],
  FixedArray[Double],
  FixedArray[Double],
  FixedArray[Double],
) {
  let n = s.number_of_time_frames
  let sub_snr = FixedArray::make(n, 0.0)
  let shape_div = FixedArray::make(n, 0.0)
  let ltsf_base = FixedArray::make(n, 0.0)
  let psd_contrast = FixedArray::make(n, 0.0)
  if n == 0 {
    return (sub_snr, shape_div, ltsf_base, psd_contrast)
  }
  let first = (@math.floor_int(low / s.df) - 1).max(0)
  let nb = s.number_of_frequency_bands
  let k_bins = nb - first
  if k_bins <= 0 {
    return (sub_snr, shape_div, ltsf_base, psd_contrast)
  }
  let m_bands = k_bins.min(16)
  // Partition active bins into m_bands log-spaced subbands.
  let edges = FixedArray::make(m_bands + 1, first)
  let f0 = @math.dmax(s.f1 + first.to_double() * s.df, s.df)
  let f1 = @math.dmax(s.f1 + (nb - 1).to_double() * s.df, f0 + s.df)
  let log_r = @math.ln(f1 / f0)
  for m in 1..<m_bands {
    let f = f0 * @math.exp(log_r * m.to_double() / m_bands.to_double())
    let idx = @math.round_int((f - s.f1) / s.df)
      .max(edges[m - 1] + 1)
      .min(nb - (m_bands - m))
    edges[m] = idx
  }
  edges[m_bands] = nb
  let sub_p = FixedArray::make(m_bands * n, 0.0)
  let row = FixedArray::make(n, 0.0)
  let pref = FixedArray::make(n, 0.0)
  let suff = FixedArray::make(n, 0.0)
  let smooth_out = FixedArray::make(n, 0.0)
  let sub_w = @math.dmin(short, 0.06) / s.dt
  for m in 0..<m_bands {
    for t in 0..<n {
      row[t] = 0.0
    }
    let inv_bins = 1.0 / (edges[m + 1] - edges[m]).to_double()
    for b in edges[m]..<edges[m + 1] {
      for t in 0..<n {
        row[t] += s.power[b * n + t] * inv_bins
      }
    }
    smooth_line(row, n, sub_w, true, pref, suff, smooth_out)
    for t in 0..<n {
      sub_p[m * n + t] = smooth_out[t]
    }
  }
  // Evaluate quantile noise floor at evenly spaced knots and interpolate.
  let bg_frames = @math.round_int(@math.dmax(1.5, 4.0 * long) / s.dt)
    .max(15)
    .min(n)
  let half_bg = bg_frames / 2
  let knot_step = (bg_frames / 12).max(1).min(16)
  let n_knots = (n - 1) / knot_step + 1
  let knot_pos = FixedArray::makei(n_knots, k => (k * knot_step).min(n - 1))
  let knot_noise = FixedArray::make(n_knots * m_bands, 0.0)
  let knot_ltsf = FixedArray::make(n_knots, 0.0)
  let scratch = FixedArray::make(bg_frames + 2, 0.0)
  for k in 0..<n_knots {
    let center = knot_pos[k]
    let lo = (center - half_bg).max(0)
    let hi = (center + half_bg).min(n - 1)
    let span = hi - lo + 1
    let mut unvoiced_cnt = 0
    for i in lo..<=hi {
      if voicing[i] < 0.24 {
        unvoiced_cnt += 1
      }
    }
    let only_unvoiced = unvoiced_cnt * 5 >= span
    for m in 0..<m_bands {
      let mut cnt = 0
      for i in lo..<=hi {
        if !only_unvoiced || voicing[i] < 0.24 {
          scratch[cnt] = sub_p[m * n + i]
          cnt += 1
        }
      }
      let q_idx = (cnt / 5).min(cnt - 1)
      knot_noise[k * m_bands + m] = if cnt > 0 {
        quickselect(scratch, cnt, q_idx)
      } else {
        0.0
      }
    }
    let mut lcnt = 0
    for i in lo..<=hi {
      if !only_unvoiced || voicing[i] < 0.24 {
        scratch[lcnt] = shape_ltsf[i]
        lcnt += 1
      }
    }
    let lq = (lcnt * 3 / 4).min(lcnt - 1)
    knot_ltsf[k] = if lcnt > 0 { quickselect(scratch, lcnt, lq) } else { 0.0 }
  }
  let snr_vals = FixedArray::make(m_bands, 0.0)
  let div_vals = FixedArray::make(m_bands, 0.0)
  let db_vals = FixedArray::make(m_bands, 0.0)
  let db_copy = FixedArray::make(m_bands, 0.0)
  let cur_noise = FixedArray::make(m_bands, 0.0)
  let mut k_idx = 0
  for t in 0..<n {
    while k_idx + 1 < n_knots && knot_pos[k_idx + 1] <= t {
      k_idx += 1
    }
    let next_k = (k_idx + 1).min(n_knots - 1)
    let span = knot_pos[next_k] - knot_pos[k_idx]
    let alpha = if span > 0 {
      (t - knot_pos[k_idx]).to_double() / span.to_double()
    } else {
      0.0
    }
    ltsf_base[t] = knot_ltsf[k_idx] * (1.0 - alpha) + knot_ltsf[next_k] * alpha
    let mut tot_p = 0.0
    let mut tot_n = 0.0
    for m in 0..<m_bands {
      let nv = knot_noise[k_idx * m_bands + m] * (1.0 - alpha) +
        knot_noise[next_k * m_bands + m] * alpha
      cur_noise[m] = nv
      tot_n += nv
      tot_p += sub_p[m * n + t]
    }
    let floor_eps = @math.dmax(tot_n * 1.0e-6, 1.0e-30)
    let p_eps = @math.dmax(tot_p * 1.0e-9, 1.0e-30)
    for m in 0..<m_bands {
      let p = sub_p[m * n + t]
      let nv = cur_noise[m]
      snr_vals[m] = 10.0 * @math.log10((p + floor_eps) / (nv + floor_eps))
      let ph = if tot_p > 0.0 { p / tot_p } else { 0.0 }
      let nh = if tot_n > 0.0 { nv / tot_n } else { 1.0 / m_bands.to_double() }
      div_vals[m] = 10.0 * @math.log10((ph + 1.0e-6) / (nh + 1.0e-6))
      let db = 10.0 * @math.log10(p + p_eps)
      db_vals[m] = db
      db_copy[m] = db
    }
    sub_snr[t] = top_k_mean(snr_vals, m_bands, 4)
    shape_div[t] = top_k_mean(div_vals, m_bands, 3)
    psd_contrast[t] = if tot_p > 0.0 {
      top_k_mean(db_vals, m_bands, 3) - median_in_place(db_copy, m_bands)
    } else {
      0.0
    }
  }
  (sub_snr, shape_div, ltsf_base, psd_contrast)
}

///|
/// Non-stationary-noise-robust frame activity mask combining coherent whitened
/// periodicity anchors with hysteresis extension through high-contrast
/// unvoiced speech edges.
fn adaptive_activity_mask(
  samples : FixedArray[Double],
  sample_rate : Double,
  spec : @types.Spectrogram,
  min_frequency : Double,
  max_frequency : Double,
  long_window : Double,
  short_window : Double,
  flatness_threshold : Double,
) -> FixedArray[Bool] {
  let n = spec.number_of_time_frames
  let active = FixedArray::make(n, false)
  if n == 0 || !samples.iter().any(x => x != 0.0) {
    return active
  }
  let voicing = whitened_periodicity(
    samples,
    sample_rate,
    spec.t1,
    spec.dt,
    n,
    min_frequency,
    max_frequency,
  )
  let (shape_ltsf, frame_energy) = normalized_spectral_flatness(
    spec, min_frequency, long_window, short_window,
  )
  let (sub_snr, shape_div, ltsf_base, psd_contrast) = adaptive_noise_features(
    spec, min_frequency, long_window, short_window, voicing, shape_ltsf,
  )
  let sens = @math.dmax(0.4, @math.dmin(2.5, -flatness_threshold / 10.0))
  let v_thresh = @math.dmax(0.22, @math.dmin(0.45, 0.26 * (0.7 + 0.3 * sens)))
  let mut unvoiced_with_energy = 0
  for t in 0..<n {
    if voicing[t] < 0.22 && frame_energy[t] > 0.0 {
      unvoiced_with_energy += 1
    }
  }
  let has_bg_noise = unvoiced_with_energy * 20 >= n * 3
  let raw_voiced = FixedArray::make(n, false)
  for t in 0..<n {
    if frame_energy[t] > 0.0 && voicing[t] >= v_thresh {
      let strong = voicing[t] >= v_thresh + 0.06
      let supported = !has_bg_noise ||
        strong ||
        sub_snr[t] >= 3.0 ||
        shape_div[t] >= 2.0 ||
        shape_ltsf[t] < ltsf_base[t] + 0.6 * flatness_threshold
      raw_voiced[t] = supported
    }
  }
  // Confirm voiced anchors: require >= 3 contiguous frames (or very high voicing)
  // so single-frame noise fluctuations cannot seed false islands.
  let anchor = FixedArray::make(n, false)
  let mut t = 0
  while t < n {
    if !raw_voiced[t] {
      t += 1
      continue
    }
    let start = t
    let mut peak_v = voicing[t]
    while t < n && raw_voiced[t] {
      if voicing[t] > peak_v {
        peak_v = voicing[t]
      }
      t += 1
    }
    if t - start >= 3 || peak_v >= v_thresh + 0.14 {
      for i in start..<t {
        anchor[i] = true
        active[i] = true
      }
    }
  }
  // Candidate extension frames for adjacent unvoiced consonants (/s/, /sh/, stops)
  // and soft voicing transitions. Requiring spectral concentration (psd_contrast)
  // prevents flat white-noise switches from extending a nearby voiced anchor.
  let div_thr = 4.0 * (0.7 + 0.3 * sens)
  let snr_thr = 5.0 * (0.7 + 0.3 * sens)
  let ext = FixedArray::make(n, false)
  for i in 0..<n {
    if frame_energy[i] <= 0.0 {
      continue
    }
    ext[i] = voicing[i] >= v_thresh * 0.85 ||
      (
        psd_contrast[i] >= 5.5 &&
        (
          (shape_div[i] >= div_thr && sub_snr[i] >= snr_thr) ||
          (
            shape_ltsf[i] < ltsf_base[i] + flatness_threshold &&
            shape_div[i] >= 3.0 &&
            sub_snr[i] >= 3.0
          )
        )
      )
  }
  // Hysteresis region growing outward from confirmed anchors (capped at 300 ms).
  let max_ext = @math.round_int(0.3 / spec.dt).max(1)
  for i in 0..<n {
    if !anchor[i] {
      continue
    }
    let mut steps = 0
    let mut j = i - 1
    while j >= 0 && steps < max_ext && ext[j] && !active[j] {
      active[j] = true
      j -= 1
      steps += 1
    }
    steps = 0
    j = i + 1
    while j < n && steps < max_ext && ext[j] && !active[j] {
      active[j] = true
      j += 1
      steps += 1
    }
  }
  active
}

///|
/// Intensity gate whose reference peak is estimated from speech-active frames
/// (falling back to the 98th percentile when no speech is found) so a loud
/// non-speech impulse cannot raise the peak and mask quiet speech.
fn adaptive_intensity_intervals(
  tier : @types.IntensityTier,
  active : FixedArray[Bool],
  xmax : Double,
  threshold_db : Double,
  min_silence : Double,
  min_sounding : Double,
  silent_label : String,
  sounding_label : String,
) -> @types.IntervalTier {
  let v = tier.values
  let mut peak = -300.0
  let mut has_active = false
  for i, y in v {
    if active[i] {
      has_active = true
      peak = @math.dmax(peak, y)
      if i > 0 && i + 1 < v.length() && y > v[i - 1] && y >= v[i + 1] {
        let d = 0.5 * (v[i + 1] - v[i - 1])
        let curvature = y - v[i - 1] + (y - v[i + 1])
        peak = @math.dmax(peak, y + 0.5 * d * d / curvature)
      }
    }
  }
  if !has_active && v.length() > 0 {
    let copy = FixedArray::makei(v.length(), i => v[i])
    let q = (v.length() * 98 / 100).min(v.length() - 1)
    peak = quickselect(copy, v.length(), q)
  }
  label_activity(
    "silences",
    xmax,
    tier.t1,
    tier.dt,
    v.length(),
    min_silence,
    min_sounding,
    silent_label,
    sounding_label,
    i => peak > -300.0 && (min_silence > xmax || v[i] >= peak + threshold_db),
  )
}

///|
/// Sound: To TextGrid (speech activity, LTSF). The first tier is the
/// combined decision. A threshold <= -50 dB requests only the VAD tier.
/// Set `adaptive=true` to use gain-normalized spectral flatness, whitened
/// periodicity anchors, and local noise-floor tracking for non-stationary
/// background noise.
pub fn detect_speech_activity(
  samples : FixedArray[Double],
  sample_rate~ : Double,
  time_step~ : Double = 0.01,
  long_window~ : Double = 0.3,
  short_window~ : Double = 0.1,
  min_frequency~ : Double = 70.0,
  max_frequency~ : Double = 6000.0,
  flatness_threshold~ : Double = -10.0,
  threshold_db~ : Double = -35.0,
  min_silence~ : Double = 0.1,
  min_sounding~ : Double = 0.1,
  silent_label~ : String = "non-speech",
  sounding_label~ : String = "speech",
  adaptive~ : Bool = false,
) -> @types.TextGrid {
  let xmax = if sample_rate > 0.0 {
    samples.length().to_double() / sample_rate
  } else {
    0.0
  }
  let dt = if time_step > 0.0 { time_step } else { 0.01 }
  let spec = spectrogram(
    samples,
    sample_rate~,
    time_step=dt,
    window_length=@math.dmax(0.02, 2.0 * dt),
    maximum_frequency=max_frequency,
    hanning=true,
  )
  if adaptive {
    let active = adaptive_activity_mask(
      samples, sample_rate, spec, min_frequency, max_frequency, long_window, short_window,
      flatness_threshold,
    )
    let vad = label_activity(
      "VAD",
      xmax,
      spec.t1,
      spec.dt,
      active.length(),
      min_silence,
      min_sounding,
      silent_label,
      sounding_label,
      i => active[i],
    )
    if threshold_db <= -50.0 {
      return { xmin: 0.0, xmax, tiers: [Intervals(vad)], }
    }
    let intensity = activity_intensity(spec)
    let energy = adaptive_intensity_intervals(
      intensity, active, xmax, threshold_db, min_silence, min_sounding, silent_label,
      sounding_label,
    )
    let union = combine_activity(energy, vad, silent_label)
    return {
      xmin: 0.0,
      xmax,
      tiers: [Intervals(union), Intervals(energy), Intervals(vad)],
    }
  }
  let score = spectral_flatness(spec, min_frequency, long_window, short_window)
  let vad = label_activity(
    "VAD",
    xmax,
    spec.t1,
    spec.dt,
    score.length(),
    min_silence,
    min_sounding,
    silent_label,
    sounding_label,
    i => score[i] < flatness_threshold,
  )
  if threshold_db <= -50.0 {
    return { xmin: 0.0, xmax, tiers: [Intervals(vad)], }
  }
  let intensity = activity_intensity(spec)
  let energy = intensity_intervals(
    intensity, xmax, threshold_db, min_silence, min_sounding, silent_label, sounding_label,
  )
  let union = combine_activity(energy, vad, silent_label)
  {
    xmin: 0.0,
    xmax,
    tiers: [Intervals(union), Intervals(energy), Intervals(vad)],
  }
}
