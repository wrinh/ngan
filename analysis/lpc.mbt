// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

///|
/// Praat LPC and FormantPath use SoundFrames (mean subtraction and a
/// Gaussian-2 window), distinct from the classic Sound_to_Formant front end.
/// The callback borrows the prediction vector only until the next frame.
fn burg_frames(
  data : FixedArray[Double],
  fs : Double,
  x1 : Double,
  grid : FrameGrid,
  width : Double,
  order : Int32,
  pre : Double,
  emit : (Double, FixedArray[Double], Double) -> Unit,
) -> Unit {
  let n = @math.round_int(width * fs)
  let window = sound_gaussian(n)
  let buf = FixedArray::make(n, 0.0)
  let a = FixedArray::make(order + 1, 0.0)
  let plan = @dsp.BurgPlan::new(n, order~)
  let alpha = if pre > 0.0 {
    @math.exp(-2.0 * @math.PI * pre / fs)
  } else {
    0.0
  }
  for i in 0..<grid.count {
    let start = grid.window_start(i, width, fs, x1~)
    let lo = (-start).max(0)
    let hi = (data.length() - start).min(n)
    let mut sum = 0.0
    for j in lo..<hi {
      let k = start + j
      let y = if k == 0 { data[0] } else { data[k] - alpha * data[k - 1] }
      buf[j] = y
      sum += y
    }
    let mean = sum / n.to_double()
    let mut energy = 0.0
    for j in 0..<n {
      let y = if j < lo || j >= hi { 0.0 } else { (buf[j] - mean) * window[j] }
      buf[j] = y
      energy += y * y
    }
    let gain = plan.solve_with_gain(buf, a, energy)
    emit(grid.centre(i), a, gain)
  }
}

///|
/// Praat To LPC (burg). Coefficients omit the leading 1. Silent frames
/// have zero gain and no coefficients. The samples are never modified.
pub fn lpc_burg(
  samples : FixedArray[Double],
  sample_rate~ : Double,
  order~ : Int32 = 16,
  window_length~ : Double = 0.025,
  time_step~ : Double = 0.005,
  pre_emphasis_from~ : Double = 50.0,
) -> @types.Lpc {
  let frames : Array[@types.LpcFrame] = []
  let width = window_length * 2.0
  let empty : @types.Lpc = { t1: 0.0, dt: time_step, sample_rate, frames, }
  guard sample_rate > 0.0 &&
    order >= 1 &&
    @math.round_int(width * sample_rate) > order else {
    return empty
  }
  guard resampled_grid(
      samples.length(),
      sample_rate,
      width,
      time_step,
      None,
      None,
      burg=false,
    )
    is Some((grid, x1)) else {
    return empty
  }
  burg_frames(samples, sample_rate, x1, grid, width, order, pre_emphasis_from, fn(
    time,
    a,
    gain,
  ) {
    let coefficients = FixedArray::makei(if gain == 0.0 { 0 } else { order }, i => {
      a[i + 1]
    })
    frames.push({ time, coefficients, gain, })
  })
  { ..empty, t1: grid.t1, }
}
