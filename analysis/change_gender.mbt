// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

///|
/// Sound: Change gender. Shift formants by reinterpreting the sampling
/// rate, then correct pitch and duration on that clock before resampling.
/// A zero target median preserves the input median. Unvoiced spans use
/// Praat's MT19937-64 random 8–12 ms hops initialized with `seed` (default
/// 5489). Invalid pitch edits (including a non-positive target on a voiced
/// frame) return None.
pub fn change_gender(
  samples : FixedArray[Double],
  sample_rate~ : Double,
  pitch_floor~ : Double = 75.0,
  pitch_ceiling~ : Double = 600.0,
  formant_shift_ratio~ : Double = 1.2,
  pitch_median~ : Double = 0.0,
  pitch_range_factor~ : Double = 1.0,
  duration_factor~ : Double = 1.0,
  seed~ : UInt64 = 5489UL,
) -> FixedArray[Double]? {
  let ratio = formant_shift_ratio
  guard sample_rate > 0.0 &&
    pitch_floor > 0.0 &&
    pitch_ceiling > pitch_floor &&
    ratio > 0.0 &&
    ratio * duration_factor >= 0.1 &&
    ratio * duration_factor <= 10.0 &&
    pitch_range_factor >= 0.0 &&
    pitch_median >= 0.0 else {
    return None
  }
  let n = samples.length()
  if n == 0 {
    return Some([])
  }
  let pitch = pitch_ac(
    samples,
    sample_rate~,
    pitch_floor~,
    pitch_ceiling~,
    time_step=0.8 / pitch_floor,
  )
  let fs = sample_rate * ratio
  let mut sum = 0.0
  for x in samples {
    sum += x
  }
  let mean = sum / n.to_double()
  let sound = FixedArray::makei(n, i => samples[i] - mean)
  let dt = pitch.dt / ratio
  let t1 = if ratio == 1.0 { pitch.t1 } else { 0.5 * dt }
  let voiced = FixedArray::make(pitch.frames.length(), 0.0)
  let mut count = 0
  let mut minimum = pitch_ceiling
  let frames : Array[@types.PitchFrame] = []
  for i, fr in pitch.frames {
    let frequency = if fr.frequency is Some(f) && f * ratio < pitch_ceiling {
      voiced[count] = f * ratio
      minimum = @math.dmin(minimum, voiced[count])
      count += 1
      Some(f * ratio)
    } else {
      None
    }
    frames.push({ ..fr, time: t1 + i.to_double() * dt, frequency, })
  }
  let scaled : @types.PitchTier = { t1, dt, frames, }
  let pulses = sound_and_pitch_to_point_process_cc(
    sound,
    sample_rate=fs,
    pitch=scaled,
  )
  let points : Array[@types.PitchPoint] = []
  if count > 0 {
    let median = median_in_place(voiced, count)
    let target = if pitch_median == 0.0 { median / ratio } else { pitch_median }
    for fr in frames {
      if fr.frequency is Some(f) {
        let frequency = target +
          (f * target / median - target) * pitch_range_factor
        if !(frequency > 0.0 && frequency < 0.5 * @math.dmin(sample_rate, fs)) {
          return None
        }
        points.push({ time: fr.time, frequency, })
      }
    }
  }
  let stretch = ratio * duration_factor
  // The legacy pitch clock starts at dt/2 after a rate override, so
  // even a fully voiced recording can lose its final analysis margin.
  let voiced_tail = ratio != 1.0 &&
    frames.length() > 0 &&
    frames[frames.length() - 1].frequency is Some(_)
  let out = synthesize_gender(
    sound,
    fs,
    pulses.points,
    points,
    stretch,
    1.25 / minimum,
    if voiced_tail {
      3.0 / (pitch_floor * ratio) + dt
    } else {
      0.0
    },
    seed,
  )
  if ratio == 1.0 {
    Some(out)
  } else {
    Some(
      @dsp.praat_resample(
        out,
        fs_in=fs,
        fs_out=sample_rate,
        precision=10,
        duration=n.to_double() * duration_factor / sample_rate,
        output_length=@math.round_int(n.to_double() * duration_factor).max(1),
      ),
    )
  }
}
