// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

// Praat `To Intensity...`: frame-wise sound pressure level in dB SPL.
// Ported from fon/Sound_to_Intensity.cpp.

///|
/// A contiguous part of a recording's symmetric analysis grid. Keep the
/// original time expression for indexing samples. Rounding a slice-local
/// timestamp instead can move windows by one sample at half-sample ties.
priv struct FrameGrid {
  count : Int32
  t1 : Double
  dt : Double
  origin : Double
  first : Int32
  offset : Double
}

///|
/// Praat's Sampled_shortTermAnalysis: fit as many windows of
/// `window_dur` seconds symmetrically in a sound of `dur` seconds with
/// spacing `dt`. When given a slice, return the part of that grid it covers.
fn short_term_analysis(
  dur : Double,
  window_dur : Double,
  dt : Double,
  span? : @types.AnalysisSpan,
) -> FrameGrid? {
  let full = match span {
    Some(s) => s.duration
    None => dur
  }
  if dt <= 0.0 || window_dur > full {
    return None
  }
  let nf = @math.floor_int((full - window_dur) / dt) + 1
  if nf < 1 {
    return None
  }
  let mid = 0.5 * full
  let t1 = mid - 0.5 * nf.to_double() * dt + 0.5 * dt
  slice_frame_grid(nf, t1, dt, dur, window_dur, span)
}

///|
/// Intersect the recording grid with the windows available in a slice.
/// Include padding for tracking. The SDK retains only centres in the core.
fn slice_frame_grid(
  nf : Int32,
  t1 : Double,
  dt : Double,
  dur : Double,
  window_dur : Double,
  span : @types.AnalysisSpan?,
  edge_shift~ : Double = 0.0,
) -> FrameGrid? {
  guard span is Some(s) else {
    return Some({ count: nf, t1, dt, origin: t1, first: 0, offset: 0.0, })
  }
  let half = 0.5 * window_dur
  let edge = s.offset + edge_shift
  let first = @math.ceil_int((edge + half - t1 - 1.0e-9) / dt).max(0)
  let last = @math.floor_int((edge + dur - half - t1 + 1.0e-9) / dt).min(nf - 1)
  if last < first {
    None
  } else {
    Some({
      count: last - first + 1,
      t1: t1 + first.to_double() * dt - s.offset,
      dt,
      origin: t1,
      first,
      offset: s.offset,
    })
  }
}

///|
// Sampled_indexToX in the Praat 7 reference binary uses a fused
// multiply-add. Recover the discarded product and sum bits with Dekker's
// split so half-sample ties round the same way on standard WebAssembly.
fn FrameGrid::centre(self : FrameGrid, i : Int32) -> Double {
  let k = (self.first + i).to_double()
  let p = k * self.dt
  let split = 134217729.0 * self.dt
  let hi = split - (split - self.dt)
  let low = self.dt - hi
  let ks = 134217729.0 * k
  let kh = ks - (ks - k)
  let kl = k - kh
  let ep = kh * hi - p + kh * low + kl * hi + kl * low
  let s = self.origin + p
  let d = s - p
  let es = p - (s - d) + (self.origin - d)
  s + (ep + es)
}

///|
fn FrameGrid::window_start(
  self : FrameGrid,
  i : Int32,
  width : Double,
  fs : Double,
  x1? : Double,
) -> Int32 {
  let start = self.centre(i) - 0.5 * width
  let dx = 1.0 / fs
  @math.round_int((start - x1.unwrap_or(0.5 * dx)) / dx + 1.0) -
  1 -
  @math.round_int(self.offset * fs)
}

///|
fn FrameGrid::sample_position(
  self : FrameGrid,
  i : Int32,
  fs : Double,
) -> Double {
  let t = self.origin + (self.first + i).to_double() * self.dt
  t * fs - @math.floor(self.offset * fs + 0.5)
}

///|
/// Praat's Sampled_xToLowIndex for a sound starting at t = 0.5 / fs
/// (0-based index of the sample just below or at `t`).
fn FrameGrid::low_index(self : FrameGrid, i : Int32, fs : Double) -> Int32 {
  @math.floor_int(self.sample_position(i, fs) - 0.5)
}

///|
/// Intensity analysis with the parameters of Praat's `To Intensity...`.
///
/// The physical window spans `6.4 / min_pitch` seconds (the effective
/// window length is `3.2 / min_pitch`) and is weighted with Praat's
/// Kaiser-20 window (beta = 2 pi^2 + 0.5). Optionally the unweighted
/// mean of the (clipped) window is subtracted first, and the reported
/// level is `10 log10(sum w (x - mean)^2 / sum w / (2e-5)^2)` dB SPL,
/// floored at -300 dB. The default frame spacing is `0.8 / min_pitch`
/// seconds (Praat's 4x oversampling).
///
/// Frames are fitted symmetrically (Praat's shortTermAnalysis): the
/// first frame is at `t1 = mid - 0.5 * n * dt + 0.5 * dt`; windows at
/// the edges may read fewer samples (clipped to the sound, like Praat).
pub fn intensity(
  samples : FixedArray[Double],
  sample_rate~ : Double,
  min_pitch~ : Double = 100.0,
  time_step~ : Double = 0.0,
  subtract_mean~ : Bool = true,
  span? : @types.AnalysisSpan,
) -> @types.IntensityTier {
  intensity_core(
    samples,
    sample_rate~,
    min_pitch~,
    time_step~,
    subtract_mean~,
    span?,
  )
}

///|
fn intensity_core(
  samples : FixedArray[Double],
  sample_rate~ : Double,
  min_pitch~ : Double,
  time_step~ : Double,
  subtract_mean~ : Bool,
  span? : @types.AnalysisSpan,
  buffers? : FrameBuffers,
) -> @types.IntensityTier {
  let nx = samples.length()
  if nx == 0 || sample_rate <= 0.0 || min_pitch <= 0.0 {
    return { t1: 0.0, dt: 0.0, values: FixedArray::make(0, 0.0), }
  }
  let logical_window = 3.2 / min_pitch
  let dt = if time_step > 0.0 { time_step } else { logical_window / 4.0 }
  let physical_window = 2.0 * logical_window
  let half = @math.floor_int(0.5 * physical_window * sample_rate)
  let nwin = 2 * half + 1
  if half < 1 {
    return { t1: 0.0, dt: 0.0, values: FixedArray::make(0, 0.0), }
  }
  let window = if buffers is Some(b) &&
    b.intensity_window is Some(w) &&
    w.length() == nwin {
    w
  } else {
    let w = @dsp.kaiser_window(nwin, beta=2.0 * @math.PI * @math.PI + 0.5)
    if buffers is Some(b) {
      b.intensity_window = Some(w)
    }
    w
  }
  // Interior frames share exactly the same denominator. Keep its
  // summation order identical to the clipped-edge loop.
  let mut full_weight = 0.0
  for w in window {
    full_weight += w
  }
  let centre = half // window centre index
  let dur = nx.to_double() / sample_rate
  guard short_term_analysis(dur, physical_window, dt, span?) is Some(sa) else {
    return { t1: 0.0, dt: 0.0, values: FixedArray::make(0, 0.0), }
  }
  let { count: nframes, t1, .. } = sa
  let values : FixedArray[Double] = FixedArray::make(nframes, 0.0)
  for i in 0..<nframes {
    let sound_centre = @math.round_int(sa.sample_position(i, sample_rate))
    let mut left = sound_centre - half
    let mut right = sound_centre + half
    if left < 0 {
      left = 0
    }
    if right > nx - 1 {
      right = nx - 1
    }
    if right < left {
      values[i] = -300.0
      continue
    }
    // Window samples aligned to the window centre (Praat keeps the window
    // centred and clips both sound and window to the overlap).
    let w_from = centre - sound_centre + left
    let mut mean = 0.0
    if subtract_mean {
      let span = (right - left + 1).to_double()
      for j in left..<=right {
        mean += samples[j]
      }
      mean /= span
    }
    let mut sumxw = 0.0
    let mut sumw = 0.0
    if right - left + 1 == nwin {
      sumw = full_weight
      for j in 0..<nwin {
        let v = samples[left + j] - mean
        sumxw += v * v * window[j]
      }
    } else {
      for j in left..<=right {
        let v = samples[j] - mean
        let w = window[w_from + j - left]
        sumxw += v * v * w
        sumw += w
      }
    }
    let rel = if sumw > 0.0 {
      sumxw / sumw / 4.0e-10 // E / P0^2 with P0 = 2e-5 Pa
    } else {
      0.0
    }
    values[i] = if rel < 1.0e-30 { -300.0 } else { 10.0 * @math.log10(rel) }
  }
  { t1, dt, values, }
}
