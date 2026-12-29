// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

///|
/// Praat uses LPC gain for frame intensity and the middle candidate
/// for the recording-wide dynamic range. Avoid log(0) in silent frames.
fn modulate_intensities(
  gains : Array[FixedArray[Double]],
  step : Double,
) -> Unit {
  let mid = gains[gains.length() / 2]
  let mut lo = 1.0 / 0.0
  let mut hi = 0.0
  for x in mid {
    lo = @math.dmin(lo, x)
    hi = @math.dmax(hi, x)
  }
  let db_mid = if lo > 0.0 && hi > lo {
    5.0 * (@math.log10(hi) + @math.log10(lo))
  } else {
    0.0
  }
  for row in gains {
    if step <= 0.0 || hi <= lo {
      row.fill(1.0)
      continue
    }
    for i, x in row {
      row[i] = if x <= 0.0 {
        0.0
      } else if lo <= 0.0 {
        1.0
      } else {
        let db = 10.0 * @math.log10(x / 2.0e-5)
        1.0 / (1.0 + @math.exp((db_mid - db) / step))
      }
    }
  }
}

///|
fn choose_ceilings(
  tiers : Array[@types.FormantTier],
  ceilings : FixedArray[Double],
  tracks : Int32,
  q_weight : Double,
  frequency_weight : Double,
  ceiling_weight : Double,
  stress : Array[FixedArray[Double?]],
  intensity : Array[FixedArray[Double]],
  stress_weight : Double,
  praat : Bool,
) -> FixedArray[Int32] {
  let k = tiers.length()
  let n = tiers[0].frames.length()
  let path = FixedArray::make(n, k / 2)
  if k == 1 || n == 0 {
    return path
  }
  let span = ceilings[k - 1] - ceilings[0]
  let back = FixedArray::make(n * k, 0)
  let mut prev = FixedArray::make(k, 0.0)
  let mut cur = FixedArray::make(k, 0.0)
  for t in 0..<n {
    for s in 0..<k {
      let peaks = tiers[s].frames[t].formants
      let count = tracks.min(peaks.length())
      let mut q = 0.0
      for r in 0..<count {
        q += peaks[r].frequency / @math.dmax(peaks[r].bandwidth, 1.0e-12)
      }
      let mut best = 0.0
      if t > 0 {
        best = 1.0e100
        for p in 0..<k {
          let prior = tiers[p].frames[t - 1].formants
          let common = count.min(prior.length())
          let mut jump = 0.0
          for r in 0..<common {
            let a = peaks[r]
            let b = prior[r]
            jump += (a.bandwidth * b.bandwidth).sqrt() *
              @math.abs(a.frequency - b.frequency) /
              (a.frequency + b.frequency)
          }
          let cost = prev[p] +
            frequency_weight *
            @math.clamp01(jump / (100.0 * common.max(1).to_double())) +
            ceiling_weight * @math.abs(ceilings[p] - ceilings[s]) / span
          if cost < best || (!praat && cost == best && p == s) {
            best = cost
            back[t * k + s] = p
          }
        }
      }
      let frame_cost = stress_weight *
        @math.clamp01(stress[s][t].unwrap_or(0.0) / 100.0) -
        q_weight * @math.clamp01(q / (20.0 * count.max(1).to_double()))
      // Praat 7.0 adds the unmodulated frame cost again after frame 1
      // and starts backtracking at NUMmaxPos of the final column.
      let extra = if praat && t > 0 { frame_cost } else { 0.0 }
      cur[s] = intensity[s][t] * frame_cost + (best + extra)
    }
    let tmp = prev
    prev = cur
    cur = tmp
  }
  let mut s = if praat { 0 } else { k / 2 }
  for p in 0..<k {
    if (praat && prev[p] > prev[s]) || (!praat && prev[p] < prev[s]) {
      s = p
    }
  }
  for t = n - 1; t >= 0; t = t - 1 {
    path[t] = s
    s = back[t * k + s]
  }
  path
}

///|
/// Praat FormantPath (burg) candidate grid. Set find_path=false to keep
/// the initial middle path. Returns None for invalid grids or ceilings
/// above Nyquist. Candidate and path indices start at zero.
pub fn formant_path(
  samples : FixedArray[Double],
  sample_rate~ : Double,
  middle_ceiling~ : Double = 5500.0,
  steps~ : Int32 = 4,
  step_size~ : Double = 0.05,
  time_step~ : Double = 0.005,
  window_length~ : Double = 0.025,
  max_num_formants~ : Int32 = 5,
  pre_emphasis_from~ : Double = 50.0,
  find_path~ : Bool = true,
  tracks~ : Int32 = 4,
  q_weight~ : Double = 1.0,
  frequency_weight~ : Double = 1.0,
  ceiling_weight~ : Double = 1.0,
  stress_weight~ : Double = 1.0,
  stress_window~ : Double = 0.035,
  coefficients? : FixedArray[Int32],
  stress_power~ : Double = 1.25,
  intensity_step_db~ : Double = 5.0,
  praat_path~ : Bool = true,
) -> @types.FormantPath? {
  guard sample_rate > 0.0 &&
    steps >= 0 &&
    steps <= 64 &&
    step_size > 0.0 &&
    middle_ceiling > 0.0 &&
    max_num_formants >= 1 &&
    max_num_formants <= 64 &&
    tracks > 0 &&
    time_step > 0.0 &&
    window_length > 0.0 else {
    return None
  }
  let terms = coefficients.unwrap_or(
    FixedArray::make(tracks.min(max_num_formants), 3),
  )
  if terms.length() < 1 ||
    terms.length() > max_num_formants ||
    stress_window <= 0.0 ||
    stress_power <= 0.0 ||
    intensity_step_db < 0.0 {
    return None
  }
  for w in [stress_weight, frequency_weight, q_weight, ceiling_weight] {
    if w < 0.0 || w > 1.0 {
      return None
    }
  }
  let mut max_terms = 1
  for p in terms {
    if p < 1 || p > 64 {
      return None
    }
    max_terms = max_terms.max(p)
  }
  let fit_stress = stress_weight > 0.0
  if fit_stress &&
    (stress_window + 0.5 * time_step) / time_step < max_terms.to_double() {
    return None
  }
  let ceilings = FixedArray::makei(steps * 2 + 1, i => {
    middle_ceiling * @math.exp((i - steps).to_double() * step_size)
  })
  if steps > 0 && ceilings[0] >= ceilings[2 * steps] {
    return None
  }
  let order = max_num_formants * 2
  let duration = samples.length().to_double() / sample_rate
  let width = @math.dmin(2.0 * window_length, duration)
  if ceilings[2 * steps] * 2.0 > sample_rate ||
    @math.round_int(width * 2.0 * ceilings[0]) <= order {
    return None
  }
  let mid_fs = 2.0 * middle_ceiling
  guard resampled_grid(
      @math.round_int(duration * mid_fs),
      mid_fs,
      width,
      time_step,
      None,
      Some(duration),
      burg=false,
    )
    is Some((grid, _)) else {
    return None
  }
  let stress : Array[FixedArray[Double?]] = []
  let intensity_weights : Array[FixedArray[Double]] = []
  let fit = StressFit::new(time_step, stress_window, grid.count, max_terms)
  let candidates : Array[@types.FormantTier] = []
  let poly = FixedArray::make(order + 1, 0.0)
  for ceiling in ceilings {
    let fs = 2.0 * ceiling
    let data = @dsp.praat_resample(samples, fs_in=sample_rate, fs_out=fs)
    let x1 = 0.5 * (duration - (data.length() - 1).to_double() / fs)
    let gains = FixedArray::make(grid.count, 0.0)
    let frames : Array[@types.FormantFrame] = []
    burg_frames(data, fs, x1, grid, width, order, pre_emphasis_from, fn(
      time,
      a,
      gain,
    ) {
      gains[frames.length()] = gain
      let formants : Array[@types.FormantValue] = []
      if gain > 0.0 {
        for i in 0..<=order {
          poly[i] = a[order - i]
        }
        collect_formants(poly, ceiling, formants)
      }
      frames.push({ time, formants, })
    })
    let tier : @types.FormantTier = { t1: grid.t1, dt: time_step, frames, }
    candidates.push(tier)
    intensity_weights.push(gains)
    stress.push(
      FixedArray::makei(grid.count, t => {
        if fit_stress {
          fit.at(tier, t, terms, stress_power)
        } else {
          None
        }
      }),
    )
  }
  modulate_intensities(intensity_weights, intensity_step_db)
  let path = if find_path {
    choose_ceilings(
      candidates,
      ceilings,
      terms.length(),
      q_weight,
      frequency_weight,
      ceiling_weight,
      stress,
      intensity_weights,
      stress_weight,
      praat_path,
    )
  } else {
    FixedArray::make(grid.count, steps)
  }
  let frames = Array::makei(grid.count, i => candidates[path[i]].frames[i])
  Some({
    ceilings,
    candidates,
    path,
    stress,
    intensity_weights,
    selected: { t1: grid.t1, dt: time_step, frames, },
  })
}
