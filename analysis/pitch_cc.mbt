// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

// Praat `To Pitch (cc)...`: forward cross-correlation pitch tracker
// (`FCC_NORMAL` for pitch and `FCC_ACCURATE` for harmonicity).

///|
/// Shared forward cross-correlation pitch/harmonicity core.
///
/// Each frame correlates a rectangular `periods_per_window / pitch_floor`
/// template window `u` against shifted windows `v[tau..tau+n_tpl]` via
/// `cross_correlation_fft` normalized by `sqrt(sum(u^2) * sum(v^2))`,
/// refines local maxima with Hanning-tapered sinc interpolation, and
/// tracks the optimal path via `solve_viterbi_pitch`.
fn pitch_cc_core(
  samples : FixedArray[Double],
  sample_rate~ : Double,
  time_step~ : Double,
  pitch_floor~ : Double,
  pitch_ceiling~ : Double,
  max_candidates~ : Int32,
  voicing_threshold~ : Double,
  silence_threshold~ : Double,
  octave_cost~ : Double,
  octave_jump_cost~ : Double,
  voiced_unvoiced_cost~ : Double,
  periods_per_window~ : Double,
  auto_raise_candidates~ : Bool,
  very_accurate~ : Bool = false,
  global_stats? : (Double, Double),
  span? : @types.AnalysisSpan,
  workers? : Int32,
) -> @types.PitchTier {
  let empty : Array[@types.PitchFrame] = []
  let nx = samples.length()
  if nx == 0 ||
    sample_rate <= 0.0 ||
    pitch_floor <= 0.0 ||
    pitch_ceiling <= pitch_floor ||
    periods_per_window <= 0.0 {
    return { t1: 0.0, dt: 0.0, frames: empty, }
  }
  let dt = if time_step > 0.0 {
    time_step
  } else {
    periods_per_window / pitch_floor / 4.0
  }
  // Praat converts the physical window to an even template length before
  // choosing the maximum lag (Sound_to_Pitch.cpp, FCC_NORMAL).
  let dx = 1.0 / sample_rate
  let template_dur = periods_per_window / pitch_floor
  let n_tpl = 2 * (@math.floor_int(template_dur / dx) / 2 - 1)
  if n_tpl < 4 {
    return { t1: 0.0, dt: 0.0, frames: empty, }
  }
  let mut minimum_lag = @math.floor_int(sample_rate / pitch_ceiling)
  if minimum_lag < 2 {
    minimum_lag = 2
  }
  let maximum_lag = (@math.floor_int(n_tpl.to_double() / periods_per_window) + 2).min(
    n_tpl,
  )
  if maximum_lag < minimum_lag + 2 {
    return { t1: 0.0, dt: 0.0, frames: empty, }
  }
  let dur = nx.to_double() / sample_rate
  let window_dur = 1.0 / pitch_floor + template_dur
  guard short_term_analysis(dur, window_dur, dt, span?) is Some(sa) else {
    return { t1: 0.0, dt: 0.0, frames: empty, }
  }
  let { count: nframes, t1, .. } = sa
  let mut maxn = if max_candidates > 2 { max_candidates } else { 2 }
  if auto_raise_candidates {
    let auto_raise = @math.floor_int(pitch_ceiling / pitch_floor)
    if maxn < auto_raise {
      maxn = auto_raise
    }
  }
  // Global absolute peak around the global mean (silence detection).
  let (_gmean, global_peak) = match global_stats {
    Some(gs) => gs
    None => compute_global_stats(samples)
  }
  if global_peak == 0.0 {
    let frames : Array[@types.PitchFrame] = []
    for i in 0..<nframes {
      frames.push({
        time: t1 + i.to_double() * dt,
        frequency: None,
        strength: 0.0,
      })
    }
    return { t1, dt, frames, }
  }
  let keep_limit = if octave_jump_cost == 0.0 && voiced_unvoiced_cost == 0.0 {
    1
  } else {
    maxn - 1
  }
  let block : PitchBlock = {
    samples,
    base: 0,
    grid: sa,
    sample_rate,
    pitch_floor,
    global_peak,
    minimum_lag,
    lag_limit: maximum_lag,
    max_depth: if very_accurate {
      700
    } else {
      70
    },
    keep_limit,
    silence_threshold,
    voicing_threshold,
    octave_cost,
    candidates: Array(capacity=nframes),
    unvoiced: FixedArray::make(nframes, 0.0),
  }
  PitchJob::Cc(block, n_tpl, window_dur).analyze(workers?)
  solve_viterbi_pitch(
    block.candidates,
    block.unvoiced,
    t1,
    dt,
    pitch_ceiling~,
    octave_cost~,
    octave_jump_cost~,
    voiced_unvoiced_cost~,
  )
}

///|
fn PitchBlock::run_cc(
  self : PitchBlock,
  n_tpl : Int32,
  window_dur : Double,
) -> Unit {
  let {
    samples,
    grid: sa,
    sample_rate,
    pitch_floor,
    global_peak,
    minimum_lag,
    lag_limit: maximum_lag,
    max_depth,
    keep_limit,
    silence_threshold,
    voicing_threshold,
    octave_cost,
    candidates: all_cands,
    unvoiced: all_unvoiced,
    ..
  } = self
  let nx = samples.length()
  let nsamp_period = @math.floor_int(sample_rate / pitch_floor)
  let halfnsamp_period = nsamp_period / 2 + 1
  let dx = 1.0 / sample_rate
  let dt = sa.dt
  let m_len = n_tpl + maximum_lag
  let nfft = @dsp.next_pow2(m_len)
  let cc_plan = @dsp.CrossCorrPlan::new(nfft)
  let u : FixedArray[Double] = FixedArray::make(n_tpl, 0.0)
  let v : FixedArray[Double] = FixedArray::make(m_len, 0.0)
  let sq : FixedArray[Double] = FixedArray::make(m_len + 1, 0.0)
  let cc : FixedArray[Double] = FixedArray::make(maximum_lag + 1, 0.0)
  let rx : FixedArray[Double] = FixedArray::make(n_tpl + 1, 0.0)
  for fi in 0..<sa.count {
    let lo = sa.low_index(fi, sample_rate) - self.base
    // Local mean over one longest period on both sides.
    let mut m_start = lo + 1 - nsamp_period
    let mut m_end = lo + nsamp_period
    if m_start < 0 {
      m_start = 0
    }
    if m_end >= nx {
      m_end = nx - 1
    }
    let mut mean = 0.0
    if m_end >= m_start {
      for j in m_start..<=m_end {
        mean += samples[j]
      }
      mean /= (m_end - m_start + 1).to_double()
    }
    // Local peak around the frame centre (for the silence threshold).
    let peak_half = halfnsamp_period.min(n_tpl / 2)
    let mut p_start = lo + 1 - peak_half
    if p_start < 0 {
      p_start = 0
    }
    let mut p_end = lo + peak_half
    if p_end > nx - 1 {
      p_end = nx - 1
    }
    let mut local_peak = 0.0
    for j in p_start..<=p_end {
      let val = @math.abs(samples[j] - mean)
      if val > local_peak {
        local_peak = val
      }
    }
    let frame_intensity = if local_peak > global_peak {
      1.0
    } else {
      local_peak / global_peak
    }
    let unvoiced_local = if silence_threshold > 0.0 {
      let x = 2.0 -
        frame_intensity / (silence_threshold / (1.0 + voicing_threshold))
      if x > 0.0 {
        voicing_threshold + x
      } else {
        voicing_threshold
      }
    } else {
      voicing_threshold
    }
    all_unvoiced[fi] = unvoiced_local
    // Fill signal window and prefix-sum of squares.
    // Round the physical start time once, before indexing the slice.
    let t = sa.origin + (sa.first + fi).to_double() * dt
    let start_time = t - 0.5 * window_dur
    let start = (@math.floor((start_time - 0.5 * dx) / dx) -
      @math.floor(sa.offset * sample_rate + 0.5))
      .to_int()
      .max(0) -
      self.base
    sq[0] = 0.0
    if start >= 0 && start + m_len <= nx {
      for k in 0..<m_len {
        let val = samples[start + k] - mean
        v[k] = val
        sq[k + 1] = sq[k] + val * val
      }
    } else {
      for k in 0..<m_len {
        let idx = start + k
        let val = if idx >= 0 && idx < nx { samples[idx] - mean } else { 0.0 }
        v[k] = val
        sq[k + 1] = sq[k] + val * val
      }
    }
    for k in 0..<n_tpl {
      u[k] = v[k]
    }
    cc_plan.cross_correlation(u, n_tpl, v, m_len, cc, max_lag=maximum_lag)
    rx[0] = 1.0
    let e_u = sq[n_tpl]
    if e_u > 1.0e-300 {
      let inv_sqrt_eu = 1.0 / e_u.sqrt()
      for tau in 1..<=maximum_lag {
        let e_v = sq[tau + n_tpl] - sq[tau]
        if e_v > 1.0e-300 {
          let inv_denom = inv_sqrt_eu / e_v.sqrt()
          rx[tau] = cc[tau] * inv_denom
        } else {
          rx[tau] = 0.0
        }
      }
    } else {
      for tau in 1..<=maximum_lag {
        rx[tau] = 0.0
      }
    }
    all_cands.push(
      collect_voiced_candidates(
        rx,
        minimum_lag,
        maximum_lag,
        // rx[0..=n_tpl] includes the zero lag and the rightmost sinc tap.
        halfwin=rx.length(),
        max_depth~,
        sample_rate~,
        voicing_threshold~,
        pitch_floor~,
        octave_cost~,
        keep_limit~,
      ),
    )
  }
}

///|
/// Pitch analysis with the parameters of Praat's `To Pitch (cc)...`
/// (forward cross-correlation, `FCC_NORMAL` method).
///
/// Uses a shorter `1 / pitch_floor` template window (`time_step`
/// defaults to `0.25 / pitch_floor`) than `pitch_ac` (`To Pitch (ac)...`),
/// making it better suited to voice perturbation analysis (jitter /
/// shimmer / point-process pulse extraction) and creaky or hoarse
/// phonation.
pub fn pitch_cc(
  samples : FixedArray[Double],
  sample_rate~ : Double,
  time_step~ : Double = 0.0,
  pitch_floor~ : Double = 75.0,
  pitch_ceiling~ : Double = 600.0,
  max_candidates~ : Int32 = 15,
  voicing_threshold~ : Double = 0.45,
  silence_threshold~ : Double = 0.03,
  octave_cost~ : Double = 0.01,
  octave_jump_cost~ : Double = 0.35,
  voiced_unvoiced_cost~ : Double = 0.14,
) -> @types.PitchTier {
  pitch_cc_core(
    samples,
    sample_rate~,
    time_step~,
    pitch_floor~,
    pitch_ceiling~,
    max_candidates~,
    voicing_threshold~,
    silence_threshold~,
    octave_cost~,
    octave_jump_cost~,
    voiced_unvoiced_cost~,
    periods_per_window=1.0,
    auto_raise_candidates=true,
  )
}
