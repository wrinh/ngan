// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

///|
/// Replace short runs and coalesce their neighbours in a single pass.
fn merge_short(
  runs : Array[@types.TextInterval],
  label : String,
  other : String,
  minimum : Double,
) -> Array[@types.TextInterval] {
  if minimum <= 0.0 || runs.length() < 2 {
    return runs
  }
  let out : Array[@types.TextInterval] = []
  for run in runs {
    let text = if run.text == label && run.duration() < minimum {
      other
    } else {
      run.text
    }
    let j = out.length() - 1
    if j >= 0 && out[j].text == text {
      out[j] = { ..out[j], xmax: run.xmax, }
    } else {
      out.push({ ..run, text, })
    }
  }
  out
}

///|
/// Reusable FFT and window scratch for repeated silence detection.
/// Use one cache per non-concurrent caller. No decisions or audio are cached.
struct SilenceCache {
  mut filter : (Double, @dsp.RealFftPlan, FixedArray[Double])?
  buffers : FrameBuffers
}

///|
pub fn SilenceCache::new() -> SilenceCache {
  {
    filter: None,
    buffers: { intensity_window: None, pitch: None, formants: None, },
  }
}

///|
fn silence_filter(
  size : Int32,
  sample_rate : Double,
  cache : SilenceCache?,
) -> (@dsp.RealFftPlan, FixedArray[Double]) {
  if cache is Some(c) &&
    c.filter is Some((fs, plan, gains)) &&
    sample_rate == fs &&
    plan.n == size {
    return (plan, gains)
  }
  let plan = @dsp.RealFftPlan::new(size)
  let gains = FixedArray::makei(size / 2 + 1, fn(k) {
    let f = k.to_double() * sample_rate / size.to_double()
    if f < 160.0 {
      0.5 - 0.5 * @math.cos(@math.PI * f / 160.0)
    } else if f >= 8080.0 {
      0.0
    } else if f > 7920.0 && sample_rate > 16000.0 {
      0.5 + 0.5 * @math.cos(@math.PI * (f - 7920.0) / 160.0)
    } else {
      1.0
    }
  })
  // Retain at most one modest plan. Long recordings use temporary scratch.
  if cache is Some(c) && size <= 65536 {
    c.filter = Some((sample_rate, plan, gains))
  }
  (plan, gains)
}

///|
/// Intensity-relative VAD. As in Praat, transitions occur at the first
/// frame on the new side of the threshold. Remove short sounds first.
/// An exactly silent or unmeasurably short recording is marked silent.
pub fn detect_silences(
  samples : FixedArray[Double],
  sample_rate~ : Double,
  pitch_floor~ : Double = 100.0,
  time_step~ : Double = 0.0,
  threshold_db~ : Double = -25.0,
  min_silence~ : Double = 0.1,
  min_sounding~ : Double = 0.1,
  cache? : SilenceCache,
  silent_label~ : String = "silent",
  sounding_label~ : String = "sounding",
) -> @types.TextGrid {
  let n = samples.length()
  let xmax = if sample_rate > 0.0 { n.to_double() / sample_rate } else { 0.0 }
  let tier = if pitch_floor > 0.0 &&
    xmax >= 6.4 / pitch_floor &&
    samples.iter().any(x => x != 0.0) {
    // Sound_filter_passHannBand (80, 8000, 80)
    let size = @dsp.next_pow2(n).max(4)
    let (plan, gains) = silence_filter(size, sample_rate, cache)
    let band = FixedArray::make(n, 0.0)
    plan.filter_real(samples, n, gains, band)
    intensity_core(
      band,
      sample_rate~,
      min_pitch=pitch_floor,
      time_step~,
      subtract_mean=true,
      buffers?=if n <= 65536 { cache.map(c => c.buffers) } else { None },
    )
  } else {
    @types.IntensityTier::{ t1: 0.0, dt: 0.0, values: [], }
  }
  let layer = intensity_intervals(
    tier, xmax, threshold_db, min_silence, min_sounding, silent_label, sounding_label,
  )
  { xmin: 0.0, xmax, tiers: [Intervals(layer)], }
}

///|
fn intensity_intervals(
  tier : @types.IntensityTier,
  xmax : Double,
  threshold_db : Double,
  min_silence : Double,
  min_sounding : Double,
  silent_label : String,
  sounding_label : String,
) -> @types.IntervalTier {
  let v = tier.values
  let mut peak = -300.0
  for i, y in v {
    peak = @math.dmax(peak, y)
    if i > 0 && i + 1 < v.length() && y > v[i - 1] && y >= v[i + 1] {
      let d = 0.5 * (v[i + 1] - v[i - 1])
      let curvature = y - v[i - 1] + (y - v[i + 1])
      peak = @math.dmax(peak, y + 0.5 * d * d / curvature)
    }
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
fn label_activity(
  name : String,
  xmax : Double,
  t1 : Double,
  dt : Double,
  n : Int32,
  min_silence : Double,
  min_sounding : Double,
  silent_label : String,
  sounding_label : String,
  active : (Int32) -> Bool,
) -> @types.IntervalTier {
  let runs : Array[@types.TextInterval] = []
  if xmax > 0.0 {
    let mut xmin = 0.0
    let mut text = silent_label
    for i in 0..<n {
      let next = if active(i) { sounding_label } else { silent_label }
      if i > 0 && next != text {
        let time = t1 + i.to_double() * dt
        runs.push({ xmin, xmax: time, text, })
        xmin = time
      }
      text = next
    }
    runs.push({ xmin, xmax, text, })
  }
  let kept = merge_short(runs, sounding_label, silent_label, min_sounding)
  let intervals = merge_short(kept, silent_label, sounding_label, min_silence)
  { name, xmin: 0.0, xmax, intervals, }
}
