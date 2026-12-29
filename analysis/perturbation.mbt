// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

// Praat `PointProcess: Get jitter (...)` and
// `PointProcess & Sound: Get shimmer (...)`, ported from
// fon/PointProcess.cpp and fon/PointProcess_and_Sound.cpp.

///|
fn period_ratio_ok(p1 : Double, p2 : Double, max_factor : Double) -> Bool {
  p1 > 0.0 && p2 > 0.0 && p1 <= p2 * max_factor && p2 <= p1 * max_factor
}

///|
fn core_contains(totals : @types.VoiceTotals?, time : Double) -> Bool {
  match totals {
    None => true
    Some(s) => time >= s.start - 1.0e-9 && time < s.end - 1.0e-9
  }
}

///|
fn stat_mean(stat : (Double, Int32)) -> Double? {
  if stat.1 > 0 {
    Some(stat.0 / stat.1.to_double())
  } else {
    None
  }
}

///|
/// Compute all five standard Praat jitter measures (`local`, `local,
/// absolute`, `rap`, `ppq5`, `ddp`) from a `PointProcess` within
/// `[tmin, tmax]` (or over the whole domain when `tmax <= tmin`).
pub fn jitter(
  pp : @types.PointProcess,
  totals? : @types.VoiceTotals,
  tmin~ : Double = 0.0,
  tmax~ : Double = 0.0,
  shortest_period~ : Double = 0.0001,
  longest_period~ : Double = 0.02,
  max_period_factor~ : Double = 1.3,
) -> @types.JitterMetrics {
  let empty : @types.JitterMetrics = {
    local_rel: None,
    local_abs: None,
    rap: None,
    ppq5: None,
    ddp: None,
  }
  let use_all = tmax <= tmin
  let sel : Array[Double] = []
  for i in 0..<pp.points.length() {
    let t = pp.points[i]
    if use_all || (t >= tmin && t <= tmax) {
      sel.push(t)
    }
  }
  if sel.length() < 3 {
    return empty
  }
  let m = sel.length() - 1
  let periods : FixedArray[Double] = FixedArray::make(m, 0.0)
  let p_valid : FixedArray[Bool] = FixedArray::make(m, false)
  for i in 0..<m {
    let p = sel[i + 1] - sel[i]
    periods[i] = p
    p_valid[i] = p >= shortest_period && p <= longest_period
  }
  let pair_ok : FixedArray[Bool] = FixedArray::make(m - 1, false)
  for k in 0..<(m - 1) {
    pair_ok[k] = p_valid[k] &&
      p_valid[k + 1] &&
      period_ratio_ok(periods[k], periods[k + 1], max_period_factor)
  }
  let mut sum_p = 0.0
  let mut count_p = 0
  for k in 0..<m {
    if ((k > 0 && pair_ok[k - 1]) || (k + 1 < m && pair_ok[k])) &&
      core_contains(totals, sel[k]) {
      sum_p += periods[k]
      count_p += 1
    }
  }
  if totals is Some(s) {
    s.period = (sum_p, count_p)
  }
  let mean_p = if count_p > 0 { sum_p / count_p.to_double() } else { 0.0 }
  // Local jitter (2-point).
  let mut sum_local = 0.0
  let mut cnt_local = 0
  for k in 0..<(m - 1) {
    if pair_ok[k] && core_contains(totals, sel[k + 1]) {
      sum_local += @math.abs(periods[k + 1] - periods[k])
      cnt_local += 1
    }
  }
  let local_abs = if cnt_local > 0 {
    Some(sum_local / cnt_local.to_double())
  } else {
    None
  }
  let local_rel = if mean_p > 0.0 {
    local_abs.map(v => v / mean_p)
  } else {
    None
  }
  // RAP (3-point) and DDP (= 3 * RAP).
  let mut sum_rap = 0.0
  let mut cnt_rap = 0
  if m >= 3 {
    for k in 0..<(m - 2) {
      if pair_ok[k] && pair_ok[k + 1] && core_contains(totals, sel[k + 1]) {
        let avg3 = (periods[k] + periods[k + 1] + periods[k + 2]) / 3.0
        sum_rap += @math.abs(periods[k + 1] - avg3)
        cnt_rap += 1
      }
    }
  }
  let rap = if cnt_rap > 0 && mean_p > 0.0 {
    Some(sum_rap / (cnt_rap.to_double() * mean_p))
  } else {
    None
  }
  let ddp = match rap {
    Some(r) => Some(3.0 * r)
    None => None
  }
  // PPQ5 (5-point).
  let mut sum_ppq5 = 0.0
  let mut cnt_ppq5 = 0
  if m >= 5 {
    for k in 0..<(m - 4) {
      if pair_ok[k] &&
        pair_ok[k + 1] &&
        pair_ok[k + 2] &&
        pair_ok[k + 3] &&
        core_contains(totals, sel[k + 2]) {
        let avg5 = (
            periods[k] +
            periods[k + 1] +
            periods[k + 2] +
            periods[k + 3] +
            periods[k + 4]
          ) /
          5.0
        sum_ppq5 += @math.abs(periods[k + 2] - avg5)
        cnt_ppq5 += 1
      }
    }
  }
  if totals is Some(s) {
    s.jitter = (sum_local, cnt_local)
    s.rap = (sum_rap, cnt_rap)
    s.ppq5 = (sum_ppq5, cnt_ppq5)
  }
  let ppq5 = if cnt_ppq5 > 0 && mean_p > 0.0 {
    Some(sum_ppq5 / (cnt_ppq5.to_double() * mean_p))
  } else {
    None
  }
  { local_rel, local_abs, rap, ppq5, ddp, }
}

///|
// Praat PointProcess_Sound_to_AmplitudeTier_period. Weight both the
// waveform and its normalization by the squared, asymmetric Hann window.
fn pulse_rms(
  samples : FixedArray[Double],
  fs : Double,
  t : Double,
  left : Double,
  right : Double,
) -> Double {
  let lo = @math.ceil_int((t - left) * fs - 0.5).max(0)
  let hi = @math.floor_int((t + right) * fs - 0.5).min(samples.length() - 1)
  if hi - lo < 2 {
    return 0.0
  }
  let mut power = 0.0
  let mut weight = 0.0
  for i in lo..<=hi {
    let delta = (i.to_double() + 0.5) / fs - t
    let scale = if delta < 0.0 { left } else { right }
    let w = 0.5 + 0.5 * @math.cos(@math.PI * delta / scale)
    let v = samples[i] * w
    power += v * v
    weight += w * w
  }
  if weight > 0.0 {
    (power / weight).sqrt()
  } else {
    0.0
  }
}

///|
/// Praat shimmer measures from valid, pulse-centred Hann RMS amplitudes.
pub fn shimmer(
  samples : FixedArray[Double],
  sample_rate~ : Double,
  pp~ : @types.PointProcess,
  tmin~ : Double = 0.0,
  tmax~ : Double = 0.0,
  shortest_period~ : Double = 0.0001,
  longest_period~ : Double = 0.02,
  max_period_factor~ : Double = 1.3,
  max_amplitude_factor~ : Double = 1.6,
  totals? : @types.VoiceTotals,
) -> @types.ShimmerMetrics {
  let pts = pp.points
  let times = FixedArray::make(pts.length(), 0.0)
  let amps = FixedArray::make(pts.length(), 0.0)
  let mut n = 0
  let unlimited = shortest_period == longest_period
  if sample_rate > 0.0 && samples.length() > 0 {
    for i in 1..<(pts.length() - 1) {
      if tmax > tmin && (pts[i - 1] < tmin || pts[i + 1] > tmax) {
        continue
      }
      let l = pts[i] - pts[i - 1]
      let r = pts[i + 1] - pts[i]
      if l <= 0.0 ||
        r <= 0.0 ||
        (
          !unlimited &&
          (
            l < shortest_period ||
            l > longest_period ||
            r < shortest_period ||
            r > longest_period ||
            !period_ratio_ok(l, r, max_period_factor)
          )
        ) {
        continue
      }
      let amp = pulse_rms(samples, sample_rate, pts[i], 0.2 * l, 0.2 * r)
      if amp > 0.0 {
        times[n] = pts[i]
        amps[n] = amp
        n += 1
      }
    }
  }
  // Every quotient uses the mean of all but the last tier point. Only
  // its numerator filters by the ratios in each contiguous neighbourhood.
  let mut sum = 0.0
  let mut count = 0
  let mut diff = 0.0
  let mut db = 0.0
  let mut pairs = 0
  let mut run = 1
  let sums = FixedArray::make(3, 0.0)
  let counts = FixedArray::make(3, 0)
  let widths : FixedArray[Int32] = [3, 5, 11]
  for i in 1..<n {
    let gap = times[i] - times[i - 1]
    let a = amps[i - 1]
    let b = amps[i]
    let core = core_contains(totals, times[i - 1])
    if core {
      sum += a
      count += 1
    }
    if (!unlimited && (gap < shortest_period || gap > longest_period)) ||
      !period_ratio_ok(a, b, max_amplitude_factor) {
      run = 1
      continue
    }
    run += 1
    if core {
      diff += @math.abs(b - a)
      db += @math.abs(20.0 * @math.log10(a / b))
      pairs += 1
    }
    for k in 0..<3 {
      let w = widths[k]
      if run < w {
        break
      }
      let center = i - w / 2
      if !core_contains(totals, times[center]) {
        continue
      }
      let mut total = 0.0
      for j in (i + 1 - w)..<=i {
        total += amps[j]
      }
      sums[k] += @math.abs(amps[center] - total / w.to_double())
      counts[k] += 1
    }
  }
  if totals is Some(s) {
    s.amplitude = (sum, count)
    // A long pause may hide the next amplitude from this slice. The
    // merger can restore this point when a later tier is nonempty.
    s.trailing = if n > 0 && core_contains(totals, times[n - 1]) {
      amps[n - 1]
    } else {
      0.0
    }
    s.shimmer = (diff, pairs)
    s.db = (db, pairs)
    s.apq3 = (sums[0], counts[0])
    s.apq5 = (sums[1], counts[1])
    s.apq11 = (sums[2], counts[2])
  }
  fn relative(v : Double, c : Int32) -> Double? {
    if c > 0 && sum > 0.0 {
      Some(v / c.to_double() / (sum / count.to_double()))
    } else {
      None
    }
  }
  let apq3 = relative(sums[0], counts[0])
  {
    local_rel: relative(diff, pairs),
    local_db: stat_mean((db, pairs)),
    apq3,
    apq5: relative(sums[1], counts[1]),
    apq11: relative(sums[2], counts[2]),
    dda: apq3.map(a => 3.0 * a),
  }
}

///|
/// Voice breaks and unvoiced frames.
/// - `fraction_locally_unvoiced`: proportion of pitch frames that are unvoiced
/// - `number_of_voice_breaks`: count of inter-pulse gaps exceeding `max_period_factor / pitch_floor`
/// - `degree_of_voice_breaks`: fraction of `[tmin, tmax]` outside contiguous voiced pulse runs.
pub fn voice_breaks(
  pitch : @types.PitchTier,
  pp : @types.PointProcess,
  tmin~ : Double = 0.0,
  tmax~ : Double = 0.0,
  pitch_floor~ : Double = 75.0,
  max_period_factor~ : Double = 1.25,
) -> @types.VoiceBreaks {
  let use_all = tmax <= tmin
  let (t_lo, t_hi) = if !use_all {
    (tmin, tmax)
  } else if pp.tmax > pp.tmin {
    (pp.tmin, pp.tmax)
  } else if pitch.frames.length() > 0 && pitch.dt > 0.0 {
    (
      pitch.t1 - 0.5 * pitch.dt,
      pitch.t1 + (pitch.frames.length().to_double() - 0.5) * pitch.dt,
    )
  } else {
    (0.0, 0.0)
  }
  let mut total_frames = 0
  let mut unvoiced_frames = 0
  for fr in pitch.frames {
    if use_all || (fr.time >= t_lo && fr.time <= t_hi) {
      total_frames += 1
      if fr.frequency is None {
        unvoiced_frames += 1
      }
    }
  }
  let fraction_locally_unvoiced = if total_frames > 0 {
    unvoiced_frames.to_double() / total_frames.to_double()
  } else {
    1.0
  }
  let dur = t_hi - t_lo
  if dur <= 0.0 {
    return {
      number_of_voice_breaks: 0,
      degree_of_voice_breaks: 0.0,
      fraction_locally_unvoiced,
    }
  }
  let max_period = if pitch_floor > 0.0 {
    max_period_factor / pitch_floor
  } else {
    0.016666666666666666
  }
  let sel : Array[Double] = []
  for i in 0..<pp.points.length() {
    let p = pp.points[i]
    if p >= t_lo && p <= t_hi {
      sel.push(p)
    }
  }
  if sel.length() < 2 {
    return {
      number_of_voice_breaks: 0,
      degree_of_voice_breaks: 1.0,
      fraction_locally_unvoiced,
    }
  }
  let mut num_breaks = 0
  let mut break_dur = 0.0
  for i in 0..<(sel.length() - 1) {
    let gap = sel[i + 1] - sel[i]
    if gap > max_period {
      num_breaks += 1
      break_dur += gap
    }
  }
  let leading = sel[0] - t_lo
  if leading > max_period {
    break_dur += leading
  }
  let trailing = t_hi - sel[sel.length() - 1]
  if trailing > max_period {
    break_dur += trailing
  }
  {
    number_of_voice_breaks: num_breaks,
    degree_of_voice_breaks: @math.clamp01(break_dur / dur),
    fraction_locally_unvoiced,
  }
}

///|
/// Compute the full Praat-style Voice Report combining pitch, pulses, HNR,
/// fraction of locally unvoiced frames, voice breaks, jitter, and shimmer.
///
/// Optional precomputed `pitch`, `harmonicity`, and `pulses` are reused
/// directly when supplied (e.g. when running pitch, harmonicity, and voice
/// report together), avoiding redundant pitch/HNR/pulse computations.
pub fn voice_report(
  samples : FixedArray[Double],
  sample_rate~ : Double,
  tmin~ : Double = 0.0,
  tmax~ : Double = 0.0,
  pitch_floor~ : Double = 75.0,
  pitch_ceiling~ : Double = 600.0,
  max_period_factor~ : Double = 1.3,
  max_amplitude_factor~ : Double = 1.6,
  use_filtered_ac~ : Bool = false,
  pitch? : @types.PitchTier,
  harmonicity? : @types.HarmonicityTier,
  pulses? : @types.PointProcess,
  totals? : @types.VoiceTotals,
) -> @types.VoiceReport {
  let pt = match pitch {
    Some(p) => p
    None =>
      if use_filtered_ac {
        pitch_filtered_ac(samples, sample_rate~, pitch_floor~, pitch_ceiling~)
      } else {
        pitch_ac(samples, sample_rate~, pitch_floor~, pitch_ceiling~)
      }
  }
  let pp = match pulses {
    Some(p) => p
    None => sound_and_pitch_to_point_process_cc(samples, sample_rate~, pitch=pt)
  }
  let hnr = match harmonicity {
    Some(h) => h
    None => harmonicity_ac(samples, sample_rate~, min_pitch=pitch_floor)
  }
  if totals is Some(s) {
    let mut fsum = 0.0
    let mut voiced = 0
    let mut hsum = 0.0
    let mut valid = 0
    for fr in pt.frames {
      if core_contains(totals, fr.time) {
        s.frames += 1
        if fr.frequency is Some(f) {
          fsum += f
          voiced += 1
        }
      }
    }
    for i, v in hnr.values {
      if core_contains(totals, hnr.t1 + i.to_double() * hnr.dt) && v is Some(h) {
        hsum += h
        valid += 1
      }
    }
    s.pitch = (fsum, voiced)
    s.hnr = (hsum, valid)
  }
  let vb = voice_breaks(
    pt,
    pp,
    tmin~,
    tmax~,
    pitch_floor~,
    max_period_factor=1.25,
  )
  let shortest_period = if pitch_ceiling > 0.0 {
    0.8 / pitch_ceiling
  } else {
    0.0001
  }
  let longest_period = if pitch_floor > 0.0 { 1.25 / pitch_floor } else { 0.02 }
  let jit = jitter(
    pp,
    totals?,
    tmin~,
    tmax~,
    shortest_period~,
    longest_period~,
    max_period_factor~,
  )
  let shim = shimmer(
    samples,
    totals?,
    sample_rate~,
    pp~,
    tmin~,
    tmax~,
    shortest_period~,
    longest_period~,
    max_period_factor~,
    max_amplitude_factor~,
  )
  {
    pulses: pp.points,
    mean_pitch_hz: pt.mean(),
    mean_hnr_db: hnr.mean(),
    fraction_locally_unvoiced: vb.fraction_locally_unvoiced,
    number_of_voice_breaks: vb.number_of_voice_breaks,
    degree_of_voice_breaks: vb.degree_of_voice_breaks,
    jitter: jit,
    shimmer: shim,
  }
}
