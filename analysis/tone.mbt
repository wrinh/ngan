// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

///|
/// Log-frequency position in the speaker's range. A constant range maps
/// to the midpoint. Missing F0 and invalid ranges have no level.
pub fn normalize_f0(hz : Double, low : Double, high : Double) -> Double? {
  if hz <= 0.0 || low <= 0.0 || high < low {
    return None
  }
  if low == high {
    return Some(0.5)
  }
  Some(@math.clamp01(@math.log2(hz / low) / @math.log2(high / low)))
}

///|
/// Chao 1..5, assigning T = 5 * normalized F0 to five equal bands.
/// The endpoints of each band are inclusive on the right.
pub fn five_level(hz : Double, low : Double, high : Double) -> Int32? {
  normalize_f0(hz, low, high).map(v => @math.ceil_int(v * 5.0).max(1).min(5))
}

///|
/// Use all voiced frames for the reference (geometric mean, population
/// log-F0 SD and optional automatic range), even for a sub-interval.
/// A positive count requests evenly spaced points including the endpoints.
/// With count=0 keep the original frame centres. Never fill voiceless gaps.
pub fn tone_contour(
  tier : @types.PitchTier,
  low_hz? : Double,
  high_hz? : Double,
  start? : Double,
  end? : Double,
  count~ : Int32 = 0,
) -> @types.ToneContour {
  let points : Array[@types.TonePoint] = []
  let mut lo = 1.0e100
  let mut hi = 0.0
  let mut mean = 0.0
  let mut m2 = 0.0
  let mut voiced = 0
  for frame in tier.frames {
    if frame.frequency is Some(f) && f > 0.0 {
      lo = @math.dmin(lo, f)
      hi = @math.dmax(hi, f)
      voiced += 1
      let x = @math.log2(f)
      let d = x - mean
      mean += d / voiced.to_double()
      m2 += d * (x - mean)
    }
  }
  let low = if voiced > 0 { Some(low_hz.unwrap_or(lo)) } else { low_hz }
  let high = if voiced > 0 { Some(high_hz.unwrap_or(hi)) } else { high_hz }
  let sd = (@math.dmax(0.0, m2) / voiced.max(1).to_double()).sqrt()
  let reference = if voiced > 0 { Some(@math.pow(2.0, mean)) } else { None }
  fn add(time : Double, hz : Double?) -> Unit {
    if hz is Some(f) && f > 0.0 && voiced > 0 {
      let delta = @math.log2(f) - mean
      let l = low.unwrap_or(lo)
      let h = high.unwrap_or(hi)
      points.push({
        time,
        frequency: Some(f),
        semitones: Some(12.0 * delta),
        z: Some(if sd > 0.0 { delta / sd } else { 0.0 }),
        normalized: normalize_f0(f, l, h),
        level: five_level(f, l, h),
      })
    } else {
      points.push({
        time,
        frequency: None,
        semitones: None,
        z: None,
        normalized: None,
        level: None,
      })
    }
  }
  if tier.frames.length() > 0 {
    let a = start.unwrap_or(tier.t1)
    let b = end.unwrap_or(tier.frames[tier.frames.length() - 1].time)
    if count > 0 && b >= a {
      for i in 0..<count {
        let p = if count == 1 {
          0.5
        } else {
          i.to_double() / (count - 1).to_double()
        }
        let t = a + p * (b - a)
        add(t, tier.value_at(t))
      }
    } else {
      for fr in tier.frames {
        if fr.time >= a && fr.time <= b {
          add(fr.time, fr.frequency)
        }
      }
    }
  }
  { low, high, reference, points, }
}
