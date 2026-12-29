// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

// Praat `Sound & Pitch: To PointProcess (cc)` and
// `Sound: To PointProcess (periodic, cc)...`: glottal pulse extraction
// ported from fon/Pitch_to_PointProcess.cpp.

///|
/// Find the time (s) of the absolute extremum (largest |x(t)|) of
/// `samples` in `[tmin, tmax]`, refined with 3-point parabolic
/// interpolation.
fn find_abs_extremum(
  samples : FixedArray[Double],
  sample_rate : Double,
  tmin : Double,
  tmax : Double,
) -> Double {
  let nx = samples.length()
  if nx == 0 || sample_rate <= 0.0 {
    return 0.5 * (tmin + tmax)
  }
  let mut i_min = @math.floor_int(tmin * sample_rate - 0.5)
  let mut i_max = @math.ceil_int(tmax * sample_rate - 0.5)
  if i_min < 0 {
    i_min = 0
  }
  if i_min >= nx {
    i_min = nx - 1
  }
  if i_max < 0 {
    i_max = 0
  }
  if i_max >= nx {
    i_max = nx - 1
  }
  if i_max < i_min {
    let tmp = i_min
    i_min = i_max
    i_max = tmp
  }
  let mut best_hi = i_min
  let mut best_lo = i_min
  let mut max_v = samples[i_min]
  let mut min_v = samples[i_min]
  for i in (i_min + 1)..<=i_max {
    let v = samples[i]
    if v > max_v {
      max_v = v
      best_hi = i
    }
    if v < min_v {
      min_v = v
      best_lo = i
    }
  }
  let k = if @math.abs(min_v) > @math.abs(max_v) { best_lo } else { best_hi }
  if min_v == max_v {
    return 0.5 * (i_min + i_max + 1).to_double() / sample_rate
  }
  let shift = if k > i_min && k < i_max {
    let l = samples[k - 1]
    let r = samples[k + 1]
    0.5 * (r - l) / (2.0 * samples[k] - l - r)
  } else {
    0.0
  }
  (k.to_double() + 0.5 + shift) / sample_rate
}

///|
// Sound_findMaximumCorrelation uses the *raw* normalized cross product,
// integer window endpoints, and only samples shared by both windows.
// Three rolling correlation values suffice to interpolate local maxima.
fn cc_step(
  samples : FixedArray[Double],
  fs : Double,
  t : Double,
  period : Double,
  dir : Int32,
) -> (Double, Double, Double) {
  let left = if dir > 0 { t + 0.8 * period } else { t - 1.25 * period }
  let right = if dir > 0 { t + 1.25 * period } else { t - 0.8 * period }
  let half = 0.5 * period
  let begin = @math.floor_int((t - half) * fs)
  let end = @math.floor_int((t + half) * fs)
  let lo = @math.floor_int((left - half) * fs - 0.5)
  let hi = @math.ceil_int((right - half) * fs - 0.5)
  let mut prev = 0.0
  let mut cur = 0.0
  let mut best = -1.0
  let mut peak = 0.0
  let mut best_i = 0.0
  let mut dr = 0.0
  let mut d2 = 0.0
  let n = samples.length()
  // Away from the edges the template and its norm stay fixed. Keep
  // candidate norms as direct sums even in very quiet windows to avoid
  // cancellation when a strong pulse leaves the window.
  let interior = begin >= 0 && end < n && lo >= 0 && hi + (end - begin) < n
  let mut norm = 0.0
  if interior {
    for i in begin..<=end {
      norm += samples[i] * samples[i]
    }
  }
  let mut pending = 0.0
  for j in lo..<=hi {
    let shift = j - begin
    let first = begin.max(0).max(-shift)
    let last = end.min(n - 1).min(n - 1 - shift)
    let next = if interior && (j - lo) % 2 == 1 {
      pending
    } else if interior && j < hi {
      // Adjacent lags share the template. One lane per lag preserves the
      // sample order of each dot product and the scalar peak decisions.
      let mut dots = @simd.f64x2_splat(0.0)
      let mut energy = @simd.f64x2_splat(0.0)
      for i in begin..<=end {
        let x = @simd.f64x2_splat(samples[i])
        let y = @simd.f64x2_replace_lane(
          @simd.f64x2_splat(samples[i + shift]),
          samples[i + shift + 1],
          1,
        )
        dots = @simd.f64x2_add(dots, @simd.f64x2_mul(x, y))
        energy = @simd.f64x2_add(energy, @simd.f64x2_mul(y, y))
      }
      let d0 = norm * @simd.f64x2_extract_lane(energy, 0)
      let d1 = norm * @simd.f64x2_extract_lane(energy, 1)
      pending = if d1 > 0.0 {
        @simd.f64x2_extract_lane(dots, 1) / d1.sqrt()
      } else {
        0.0
      }
      if d0 > 0.0 {
        @simd.f64x2_extract_lane(dots, 0) / d0.sqrt()
      } else {
        0.0
      }
    } else {
      let mut xy = 0.0
      let mut xx = 0.0
      let mut yy = 0.0
      for i in first..<=last {
        let x = samples[i]
        let y = samples[i + shift]
        xy += x * y
        xx += x * x
        yy += y * y
      }
      if xx * yy > 0.0 {
        xy / (xx * yy).sqrt()
      } else {
        0.0
      }
    }
    if cur > best && cur >= prev && cur >= next {
      best = cur
      best_i = (shift - 1).to_double()
      dr = 0.5 * (next - prev)
      d2 = cur - prev + (cur - next)
      peak = 0.0
      for i in first..<=last {
        peak = @math.dmax(peak, @math.abs(samples[i + shift]))
      }
    }
    prev = cur
    cur = next
  }
  let fallback = t + dir.to_double() * period
  if best == -1.0 {
    return (fallback, best, peak)
  }
  let delta = if d2 > 0.0 { dr / d2 } else { 0.0 }
  let time = t + (best_i + delta) / fs
  if time >= left && time <= right {
    (time, best + 0.5 * dr * delta, peak)
  } else {
    (fallback, @math.dmax(best, cur), peak)
  }
}

///|
/// Praat `Sound & Pitch: To PointProcess (cc)`: extract glottal pulse
/// timestamps from `samples` guided by a `PitchTier`.
///
/// For each contiguous voiced interval, anchors the first pulse at the
/// absolute waveform extremum near the midpoint, then steps rightward
/// and leftward using normalized cross-correlation in `[0.8 T0, 1.25 T0]`,
/// pruning outer boundary pulses with correlation `< 0.3` and allowing
/// one boundary extension step when correlation `> 0.7`.
pub fn sound_and_pitch_to_point_process_cc(
  samples : FixedArray[Double],
  sample_rate~ : Double,
  pitch~ : @types.PitchTier,
) -> @types.PointProcess {
  let nx = samples.length()
  let dur = if sample_rate > 0.0 { nx.to_double() / sample_rate } else { 0.0 }
  if nx == 0 ||
    sample_rate <= 0.0 ||
    pitch.frames.length() == 0 ||
    pitch.dt <= 0.0 {
    return { tmin: 0.0, tmax: dur, points: FixedArray::make(0, 0.0), }
  }
  let nframes = pitch.frames.length()
  let all_points : Array[Double] = []
  let mut global_peak = 0.0
  for x in samples {
    global_peak = @math.dmax(global_peak, @math.abs(x))
  }
  let mut added_right = -1.0e30
  let mut idx = 0
  while idx < nframes {
    if pitch.frames[idx].frequency is None {
      idx += 1
      continue
    }
    let run_start = idx
    while idx + 1 < nframes && pitch.frames[idx + 1].frequency is Some(_) {
      idx += 1
    }
    let run_end = idx
    idx += 1
    let t_left = @math.dmax(0.0, pitch.frames[run_start].time - 0.5 * pitch.dt)
    let t_right = @math.dmin(dur, pitch.frames[run_end].time + 0.5 * pitch.dt)
    if t_right <= t_left {
      continue
    }
    let t_mid = 0.5 * (t_left + t_right)
    let mid_frame_f = match pitch.frames[(run_start + run_end) / 2].frequency {
      Some(f) => f
      None => continue
    }
    let f_mid = match pitch.value_at(t_mid) {
      Some(f) => if f > 0.0 { f } else { mid_frame_f }
      None => mid_frame_f
    }
    if f_mid <= 0.0 {
      continue
    }
    let t0_mid = 1.0 / f_mid
    let a_lo = @math.dmax(t_left, t_mid - 0.5 * t0_mid)
    let a_hi = @math.dmin(t_right, t_mid + 0.5 * t0_mid)
    let t1 = find_abs_extremum(samples, sample_rate, a_lo, a_hi)
    all_points.push(t1)
    for dir in [-1, 1] {
      let mut t = t1
      while t >= t_left && t <= t_right {
        guard pitch.value_at(t) is Some(f) && f > 0.0 else { break }
        let period = 1.0 / f
        let (next, corr, peak) = cc_step(samples, sample_rate, t, period, dir)
        if (next - t) * dir.to_double() <= 0.5 / sample_rate {
          break
        }
        t = next
        let outside = t < t_left || t > t_right
        let accepted = if outside {
          corr > 0.7 && peak > 0.023333 * global_peak
        } else {
          corr > 0.3 && (peak == 0.0 || peak > 0.01 * global_peak)
        }
        if accepted && (dir > 0 || t - added_right > 0.8 * period) {
          all_points.push(t)
          if dir > 0 {
            added_right = t
          }
        }
      }
    }
  }
  all_points.sort_by(fn(a, b) { if a < b { -1 } else if a > b { 1 } else { 0 } })
  // Deduplicate pulses closer than one sample.
  let min_gap = 1.0 / sample_rate
  let dedup : Array[Double] = []
  for t in all_points {
    if t >= 0.0 && t <= dur {
      if dedup.length() == 0 || t - dedup[dedup.length() - 1] > min_gap {
        dedup.push(t)
      }
    }
  }
  let pts : FixedArray[Double] = FixedArray::make(dedup.length(), 0.0)
  for i in 0..<dedup.length() {
    pts[i] = dedup[i]
  }
  { tmin: 0.0, tmax: dur, points: pts, }
}

///|
/// Praat `Sound: To PointProcess (periodic, cc)...`: runs `pitch_cc`
/// and extracts glottal pulse timestamps via cross-correlation tracking.
pub fn point_process_cc(
  samples : FixedArray[Double],
  sample_rate~ : Double,
  pitch_floor~ : Double = 75.0,
  pitch_ceiling~ : Double = 600.0,
) -> @types.PointProcess {
  let pt = pitch_cc(samples, sample_rate~, pitch_floor~, pitch_ceiling~)
  sound_and_pitch_to_point_process_cc(samples, sample_rate~, pitch=pt)
}
