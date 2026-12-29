// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

// Praat `To MelSpectrogram...`, `To BarkSpectrogram...`, and `To MFCC...`,
// ported from dwtools/Sound_and_Spectrogram_extensions.cpp and dwtools/MFCC.cpp.

///|
fn empty_filterbank_matrix() -> @types.FilterBankMatrix {
  {
    t1: 0.0,
    dt: 0.0,
    number_of_time_frames: 0,
    f1: 0.0,
    df: 0.0,
    number_of_filters: 0,
    values: FixedArray::make(0, 0.0),
  }
}

///|
/// Sekey & Hanson (1984) auditory filter power response in Bark space
/// (`dz = bark - fc_bark`), matching Praat's `BarkFilter`.
fn bark_filter_weight(dz : Double) -> Double {
  if @math.abs(dz) > 2.5 {
    return 0.0
  }
  let x = dz + 0.474
  let db = 15.81 + 7.5 * x - 17.5 * (1.0 + x * x).sqrt()
  @math.pow(10.0, db / 10.0)
}

///|
// Praat uses NUMhertzToMel2 for its filter bank. Its general-purpose
// hertzToMel conversion (types/scales.mbt) is a different scale.
fn filter_mel(hz : Double) -> Double {
  2595.0 * @math.log10(1.0 + hz / 700.0)
}

///|
fn filter_hz(mel : Double) -> Double {
  700.0 * (@math.pow(10.0, mel / 2595.0) - 1.0)
}

///|
// Gaussian used by SoundFrames and Sound_createGaussian since 6.4.24.
// Burg and the ordinary spectrogram retain their own window conventions.
fn sound_gaussian(n : Int32) -> FixedArray[Double] {
  let win = FixedArray::make(n, 0.0)
  let edge = @math.exp(-12.0)
  let scale = 1.0 / (1.0 - edge)
  for i in 0..<n {
    let phase = (i.to_double() - 0.5 * (n - 1).to_double()) / n.to_double()
    win[i] = (@math.exp(-48.0 * phase * phase) - edge) * scale
  }
  win
}

///|
priv struct FilterBankPlan {
  num_filters : Int32
  k0 : FixedArray[Int32]
  k1 : FixedArray[Int32]
  weights : Array[FixedArray[Double]]
}

///|
fn build_filterbank_plan(
  sample_rate : Double,
  nfft : Int32,
  position_of_first_filter : Double,
  distance_between_filters : Double,
  maximum_frequency : Double,
  use_bark : Bool,
) -> FilterBankPlan? {
  if distance_between_filters <= 0.0 {
    return None
  }
  let half_nfft = nfft / 2
  let nyquist_hz = 0.5 * sample_rate
  let nyquist_scale = if use_bark {
    @types.hz_to_bark(nyquist_hz)
  } else {
    filter_mel(nyquist_hz)
  }
  let fmax_scale = if maximum_frequency > 0.0 &&
    maximum_frequency < nyquist_scale {
    maximum_frequency
  } else {
    nyquist_scale
  }
  if fmax_scale <= position_of_first_filter {
    return None
  }
  let span = (fmax_scale - position_of_first_filter) / distance_between_filters
  let num_filters = if use_bark {
    @math.floor_int(span) + 1
  } else {
    @math.round_int(span)
  }
  if num_filters < 1 {
    return None
  }
  let df_fft = sample_rate / nfft.to_double()
  let bin_scales : FixedArray[Double] = FixedArray::make(half_nfft + 1, 0.0)
  for k in 0..<=half_nfft {
    let f = k.to_double() * df_fft
    bin_scales[k] = if use_bark { @types.hz_to_bark(f) } else { f }
  }
  let filter_k0 : FixedArray[Int32] = FixedArray::make(num_filters, 0)
  let filter_k1 : FixedArray[Int32] = FixedArray::make(num_filters, -1)
  let filter_weights : Array[FixedArray[Double]] = []
  for m in 0..<num_filters {
    let fc = position_of_first_filter + m.to_double() * distance_between_filters
    let low = if use_bark {
      0.0
    } else {
      filter_hz(@math.dmax(0.0, fc - distance_between_filters))
    }
    let mid = if use_bark { 0.0 } else { filter_hz(fc) }
    let high = if use_bark {
      0.0
    } else {
      filter_hz(fc + distance_between_filters)
    }
    let mut k_lo = if use_bark { 0 } else { @math.ceil_int(low / df_fft) }
    let mut k_hi = if use_bark {
      half_nfft
    } else {
      @math.floor_int(high / df_fft).min(half_nfft)
    }
    if use_bark {
      // The Bark response is zero outside the 5 Bark support.
      while k_lo <= k_hi && bin_scales[k_lo] < fc - 2.5 {
        k_lo += 1
      }
      while k_hi >= k_lo && bin_scales[k_hi] > fc + 2.5 {
        k_hi -= 1
      }
    }
    let arr = FixedArray::make((k_hi - k_lo + 1).max(0), 0.0)
    for k in k_lo..<=k_hi {
      let s = bin_scales[k]
      arr[k - k_lo] = if use_bark {
        bark_filter_weight(s - fc)
      } else if s < mid {
        (s - low) / (mid - low)
      } else {
        (high - s) / (high - mid)
      }
    }
    filter_k0[m] = k_lo
    filter_k1[m] = k_hi
    filter_weights.push(arr)
  }
  Some({ num_filters, k0: filter_k0, k1: filter_k1, weights: filter_weights, })
}

///|
fn apply_filterbank_frame(
  plan : FilterBankPlan,
  bin_power : FixedArray[Double],
  values : FixedArray[Double],
  nframes : Int32,
  iframe : Int32,
  db_scale : Double,
) -> Unit {
  for m in 0..<plan.num_filters {
    let k0 = plan.k0[m]
    let k1 = plan.k1[m]
    let mut sum_p = 0.0
    if k1 >= k0 {
      let ws = plan.weights[m]
      for j in 0..<(k1 - k0 + 1) {
        sum_p += ws[j] * bin_power[k0 + j]
      }
    }
    let rel = sum_p / 4.0e-10
    values[m * nframes + iframe] = if rel <= 0.0 {
      -300.0
    } else {
      db_scale * @math.ln(rel)
    }
  }
}

///|
fn filterbank_spectrogram(
  samples : FixedArray[Double],
  sample_rate~ : Double,
  window_length~ : Double,
  time_step~ : Double,
  position_of_first_filter~ : Double,
  distance_between_filters~ : Double,
  maximum_frequency~ : Double,
  use_bark~ : Bool,
  span? : @types.AnalysisSpan,
) -> @types.FilterBankMatrix {
  let nx = samples.length()
  if nx == 0 ||
    sample_rate <= 0.0 ||
    window_length <= 0.0 ||
    time_step <= 0.0 ||
    distance_between_filters <= 0.0 {
    return empty_filterbank_matrix()
  }
  let dx = 1.0 / sample_rate
  let dur = nx.to_double() * dx
  let span = span.map(s => {
    ..s,
    duration: @math.floor(s.duration * sample_rate + 0.5) * dx,
  })
  let physical_width = 2.0 * window_length
  let nwin = @math.round_int(physical_width * sample_rate)
  if nwin < 4 {
    return empty_filterbank_matrix()
  }
  guard short_term_analysis(dur, physical_width, time_step, span?) is Some(sa) else {
    return empty_filterbank_matrix()
  }
  let { count: nframes, t1, .. } = sa
  let nfft = @dsp.next_pow2(nwin)
  let half_nfft = nfft / 2
  guard build_filterbank_plan(
      sample_rate, nfft, position_of_first_filter, distance_between_filters, maximum_frequency,
      use_bark,
    )
    is Some(fb_plan) else {
    return empty_filterbank_matrix()
  }
  let win = sound_gaussian(nwin)
  let mut windowssq = 0.0
  for i in 0..<nwin {
    windowssq += win[i] * win[i]
  }
  if windowssq <= 0.0 {
    return empty_filterbank_matrix()
  }
  let rplan = @dsp.RealFftPlan::new(nfft)
  let frame_buf : FixedArray[Double] = FixedArray::make(nwin, 0.0)
  let bin_power : FixedArray[Double] = FixedArray::make(half_nfft + 1, 0.0)
  let values : FixedArray[Double] = FixedArray::make(
    fb_plan.num_filters * nframes,
    -300.0,
  )
  // _Spectrogram_windowCorrection integrates the N+1 Gaussian on
  // [1,N]. The two tails omitted here have power below 1e-10.
  let width = nwin.to_double()
  let correction = (width - 1.0) / (width + 1.0)
  let energy_scale = correction / (windowssq * nfft.to_double())
  let db_scale = 10.0 / @math.LN10
  for iframe in 0..<nframes {
    let start = sa.window_start(iframe, physical_width, sample_rate)
    if start >= 0 && start + nwin <= nx {
      for k in 0..<nwin {
        frame_buf[k] = samples[start + k] * win[k]
      }
    } else {
      for k in 0..<nwin {
        let j = start + k
        frame_buf[k] = if j >= 0 && j < nx { samples[j] * win[k] } else { 0.0 }
      }
    }
    rplan.forward_power(frame_buf, nwin, bin_power)
    bin_power[0] *= energy_scale
    bin_power[half_nfft] *= energy_scale
    let two_scale = 2.0 * energy_scale
    for k in 1..<half_nfft {
      bin_power[k] *= two_scale
    }
    apply_filterbank_frame(
      fb_plan, bin_power, values, nframes, iframe, db_scale,
    )
  }
  {
    t1,
    dt: time_step,
    number_of_time_frames: nframes,
    f1: position_of_first_filter,
    df: distance_between_filters,
    number_of_filters: fb_plan.num_filters,
    values,
  }
}

///|
/// Compute both Praat `MelSpectrogram` and `BarkSpectrogram` in a single
/// STFT pass when both share the same `window_length` and `time_step`.
pub fn mel_and_bark_spectrogram(
  samples : FixedArray[Double],
  sample_rate~ : Double,
  window_length~ : Double = 0.015,
  time_step~ : Double = 0.005,
  mel_first_filter~ : Double = 100.0,
  mel_distance~ : Double = 100.0,
  mel_max_freq~ : Double = 0.0,
  bark_first_filter~ : Double = 1.0,
  bark_distance~ : Double = 1.0,
  bark_max_freq~ : Double = 0.0,
  span? : @types.AnalysisSpan,
) -> (@types.FilterBankMatrix, @types.FilterBankMatrix) {
  let nx = samples.length()
  if nx == 0 || sample_rate <= 0.0 || window_length <= 0.0 || time_step <= 0.0 {
    return (empty_filterbank_matrix(), empty_filterbank_matrix())
  }
  let dx = 1.0 / sample_rate
  let dur = nx.to_double() * dx
  let span = span.map(s => {
    ..s,
    duration: @math.floor(s.duration * sample_rate + 0.5) * dx,
  })
  let physical_width = 2.0 * window_length
  let nwin = @math.round_int(physical_width * sample_rate)
  if nwin < 4 {
    return (empty_filterbank_matrix(), empty_filterbank_matrix())
  }
  guard short_term_analysis(dur, physical_width, time_step, span?) is Some(sa) else {
    return (empty_filterbank_matrix(), empty_filterbank_matrix())
  }
  let { count: nframes, t1, .. } = sa
  let nfft = @dsp.next_pow2(nwin)
  let half_nfft = nfft / 2
  let mel_plan_opt = build_filterbank_plan(
    sample_rate, nfft, mel_first_filter, mel_distance, mel_max_freq, false,
  )
  let bark_plan_opt = build_filterbank_plan(
    sample_rate, nfft, bark_first_filter, bark_distance, bark_max_freq, true,
  )
  if mel_plan_opt is None && bark_plan_opt is None {
    return (empty_filterbank_matrix(), empty_filterbank_matrix())
  }
  let win = sound_gaussian(nwin)
  let mut windowssq = 0.0
  for i in 0..<nwin {
    windowssq += win[i] * win[i]
  }
  if windowssq <= 0.0 {
    return (empty_filterbank_matrix(), empty_filterbank_matrix())
  }
  let rplan = @dsp.RealFftPlan::new(nfft)
  let frame_buf : FixedArray[Double] = FixedArray::make(nwin, 0.0)
  let bin_power : FixedArray[Double] = FixedArray::make(half_nfft + 1, 0.0)
  let mel_values : FixedArray[Double] = match mel_plan_opt {
    Some(p) => FixedArray::make(p.num_filters * nframes, -300.0)
    None => FixedArray::make(0, 0.0)
  }
  let bark_values : FixedArray[Double] = match bark_plan_opt {
    Some(p) => FixedArray::make(p.num_filters * nframes, -300.0)
    None => FixedArray::make(0, 0.0)
  }
  // _Spectrogram_windowCorrection integrates the N+1 Gaussian on
  // [1,N]. The two tails omitted here have power below 1e-10.
  let width = nwin.to_double()
  let correction = (width - 1.0) / (width + 1.0)
  let energy_scale = correction / (windowssq * nfft.to_double())
  let db_scale = 10.0 / @math.LN10
  for iframe in 0..<nframes {
    let start = sa.window_start(iframe, physical_width, sample_rate)
    if start >= 0 && start + nwin <= nx {
      for k in 0..<nwin {
        frame_buf[k] = samples[start + k] * win[k]
      }
    } else {
      for k in 0..<nwin {
        let j = start + k
        frame_buf[k] = if j >= 0 && j < nx { samples[j] * win[k] } else { 0.0 }
      }
    }
    rplan.forward_power(frame_buf, nwin, bin_power)
    bin_power[0] *= energy_scale
    bin_power[half_nfft] *= energy_scale
    let two_scale = 2.0 * energy_scale
    for k in 1..<half_nfft {
      bin_power[k] *= two_scale
    }
    if mel_plan_opt is Some(p) {
      apply_filterbank_frame(
        p, bin_power, mel_values, nframes, iframe, db_scale,
      )
    }
    if bark_plan_opt is Some(p) {
      apply_filterbank_frame(
        p, bin_power, bark_values, nframes, iframe, db_scale,
      )
    }
  }
  let mel_mat : @types.FilterBankMatrix = match mel_plan_opt {
    Some(p) =>
      {
        t1,
        dt: time_step,
        number_of_time_frames: nframes,
        f1: mel_first_filter,
        df: mel_distance,
        number_of_filters: p.num_filters,
        values: mel_values,
      }
    None => empty_filterbank_matrix()
  }
  let bark_mat : @types.FilterBankMatrix = match bark_plan_opt {
    Some(p) =>
      {
        t1,
        dt: time_step,
        number_of_time_frames: nframes,
        f1: bark_first_filter,
        df: bark_distance,
        number_of_filters: p.num_filters,
        values: bark_values,
      }
    None => empty_filterbank_matrix()
  }
  (mel_mat, bark_mat)
}

///|
/// Praat `To MelSpectrogram...`: Gaussian-windowed filterbank spectrogram
/// spaced uniformly on Praat's Mel scale (`2595 * log10(1 + f / 700)`).
pub fn mel_spectrogram(
  samples : FixedArray[Double],
  sample_rate~ : Double,
  window_length~ : Double = 0.015,
  time_step~ : Double = 0.005,
  position_of_first_filter~ : Double = 100.0,
  distance_between_filters~ : Double = 100.0,
  maximum_frequency~ : Double = 0.0,
  span? : @types.AnalysisSpan,
) -> @types.FilterBankMatrix {
  filterbank_spectrogram(
    samples,
    span?,
    sample_rate~,
    window_length~,
    time_step~,
    position_of_first_filter~,
    distance_between_filters~,
    maximum_frequency~,
    use_bark=false,
  )
}

///|
/// Praat `To BarkSpectrogram...`: Gaussian-windowed auditory filterbank
/// spectrogram spaced uniformly on Praat's Bark scale using Sekey & Hanson
/// (1984) filter shapes.
pub fn bark_spectrogram(
  samples : FixedArray[Double],
  sample_rate~ : Double,
  window_length~ : Double = 0.015,
  time_step~ : Double = 0.005,
  position_of_first_filter~ : Double = 1.0,
  distance_between_filters~ : Double = 1.0,
  maximum_frequency~ : Double = 0.0,
  span? : @types.AnalysisSpan,
) -> @types.FilterBankMatrix {
  filterbank_spectrogram(
    samples,
    span?,
    sample_rate~,
    window_length~,
    time_step~,
    position_of_first_filter~,
    distance_between_filters~,
    maximum_frequency~,
    use_bark=true,
  )
}

///|
/// Praat `MelSpectrogram: To MFCC...`: compute unnormalized DCT-II
/// cepstral coefficients `c0` and `c1..c_{number_of_coefficients}` from a
/// `FilterBankMatrix`.
pub fn mel_spectrogram_to_mfcc(
  mel_spec : @types.FilterBankMatrix,
  number_of_coefficients~ : Int32 = 12,
  maximum_mel? : Double,
) -> @types.Mfcc {
  let nt = mel_spec.number_of_time_frames
  let nf = mel_spec.number_of_filters
  if nt < 1 || nf < 1 || number_of_coefficients < 1 {
    return { t1: 0.0, dt: 0.0, fmin_mel: 0.0, fmax_mel: 0.0, frames: [], }
  }
  let nc = if number_of_coefficients < nf {
    number_of_coefficients
  } else {
    nf - 1
  }
  let m_d = nf.to_double()
  // Mirror pairs have equal weights on even DCT rows and opposite weights
  // on odd rows. Materialize one half-basis and reuse each row across time.
  let half = nf / 2
  let dct = FixedArray::make(nc * half, 0.0)
  for k in 1..<=nc {
    let row = (k - 1) * half
    for j in 0..<half {
      dct[row + j] = @math.cos(
        @math.PI * k.to_double() * (j.to_double() + 0.5) / m_d,
      )
    }
  }
  let pair_sum = FixedArray::make(half, 0.0)
  let pair_diff = FixedArray::make(half, 0.0)
  let frames : Array[@types.MfccFrame] = []
  for t in 0..<nt {
    let center = if nf % 2 == 1 { mel_spec.values[half * nt + t] } else { 0.0 }
    let mut c0 = center
    for j in 0..<half {
      let a = mel_spec.values[j * nt + t]
      let b = mel_spec.values[(nf - 1 - j) * nt + t]
      pair_sum[j] = a + b
      pair_diff[j] = a - b
      c0 += pair_sum[j]
    }
    let coeffs = FixedArray::make(nc, 0.0)
    for k in 1..<=nc {
      let row = (k - 1) * half
      let odd = k % 2 == 1
      let values = if odd { pair_diff } else { pair_sum }
      // For an odd number of channels the unpaired weight is cos(k*pi/2).
      let mut acc = if odd {
        0.0
      } else if k % 4 == 0 {
        center
      } else {
        -center
      }
      for j in 0..<half {
        acc += values[j] * dct[row + j]
      }
      coeffs[k - 1] = acc
    }
    frames.push({ time: mel_spec.t1 + t.to_double() * mel_spec.dt, c0, coeffs, })
  }
  let fmax_mel = maximum_mel.unwrap_or(
    mel_spec.f1 + nf.to_double() * mel_spec.df,
  )
  { t1: mel_spec.t1, dt: mel_spec.dt, fmin_mel: 0.0, fmax_mel, frames, }
}

///|
/// Praat `Sound: To MFCC...`: compute Mel-Frequency Cepstral Coefficients
/// directly from `samples`.
pub fn mfcc(
  samples : FixedArray[Double],
  sample_rate~ : Double,
  number_of_coefficients~ : Int32 = 12,
  window_length~ : Double = 0.015,
  time_step~ : Double = 0.005,
  position_of_first_filter~ : Double = 100.0,
  distance_between_filters~ : Double = 100.0,
  maximum_frequency~ : Double = 0.0,
) -> @types.Mfcc {
  let mel_spec = mel_spectrogram(
    samples,
    sample_rate~,
    window_length~,
    time_step~,
    position_of_first_filter~,
    distance_between_filters~,
    maximum_frequency~,
  )
  mel_spectrogram_to_mfcc(
    mel_spec,
    number_of_coefficients~,
    maximum_mel=mel_ceiling(sample_rate, maximum_frequency),
  )
}

///|
fn mel_ceiling(fs : Double, requested : Double) -> Double {
  let top = filter_mel(0.5 * fs)
  if requested > 0.0 && requested < top {
    requested
  } else {
    top
  }
}
