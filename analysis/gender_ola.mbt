// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

///|
/// Praat Manipulation.cpp copyRise/copyFall use half-sample Hann ramps
/// on the source grid. Clipping the target must not restart the phase.
fn copy_ramp(
  x : FixedArray[Double],
  out : FixedArray[Double],
  start : Int32,
  end : Int32,
  shift : Int32,
  rise : Bool,
) -> Unit {
  let lo = start.max(-shift)
  let hi = end.min(out.length() - shift)
  if lo >= hi {
    return
  }
  let angle = @math.PI / (end - start).to_double()
  let step = 2.0 * @math.cos(angle)
  let phase = ((lo - start).to_double() + 0.5) * angle
  let sign = if rise { -0.5 } else { 0.5 }
  let mut c = sign * @math.cos(phase)
  let mut next = sign * @math.cos(phase + angle)
  for i in lo..<hi {
    out[i + shift] += (0.5 + c) * x[i]
    let after = step * next - c
    c = next
    next = after
  }
}

///|
fn copy_bell(
  x : FixedArray[Double],
  out : FixedArray[Double],
  fs : Double,
  source : Double,
  target : Double,
  left : Double,
  right : Double,
) -> Unit {
  let mid = @math.ceil_int(source * fs - 0.5)
  let dest = @math.ceil_int(target * fs - 0.5)
  let lo = @math.ceil_int((source - left) * fs - 0.5).max(0)
  let hi = @math.ceil_int((source + right) * fs - 0.5).min(x.length())
  copy_ramp(x, out, lo, mid.min(x.length()), dest - mid.min(x.length()), true)
  copy_ramp(x, out, mid.max(0), hi, dest - mid.max(0), false)
}

///|
/// For a constant DurationTier the 15 bisections in Praat give the
/// midpoint of one of 32768 equal cells. Compute it in constant time.
fn source_time(
  start : Double,
  end : Double,
  target : Double,
  stretch : Double,
) -> Double {
  let u = (target / stretch - start) / (end - start)
  let cell = @math.ceil(u * 32768.0) - 1.0
  start + (@math.dmax(cell, 0.0) + 0.5) * (end - start) / 32768.0
}

///|
/// Praat NUMrandom.cpp MT19937-64 generator (channel 0).
priv struct PraatRng {
  state : FixedArray[UInt64]
  mut index : Int32
}

///|
fn PraatRng::new(seed : UInt64) -> PraatRng {
  let state = FixedArray::make(312, 0UL)
  state[0] = seed
  for i in 1..<312 {
    let prev = state[i - 1]
    state[i] = 6364136223846793005UL * (prev ^ (prev >> 62)) + i.to_uint64()
  }
  { state, index: 312, }
}

///|
fn PraatRng::next_u64(self : PraatRng) -> UInt64 {
  let nn = 312
  let mm = 156
  let matrix_a = 0xB5026F5AA96619E9UL
  let um = 0xFFFFFFFF80000000UL
  let lm = 0x7FFFFFFFUL
  if self.index >= nn {
    for i in 0..<(nn - mm) {
      let x = (self.state[i] & um) | (self.state[i + 1] & lm)
      let mag = if (x & 1UL) != 0UL { matrix_a } else { 0UL }
      self.state[i] = self.state[i + mm] ^ (x >> 1) ^ mag
    }
    for i in (nn - mm)..<(nn - 1) {
      let x = (self.state[i] & um) | (self.state[i + 1] & lm)
      let mag = if (x & 1UL) != 0UL { matrix_a } else { 0UL }
      self.state[i] = self.state[i + (mm - nn)] ^ (x >> 1) ^ mag
    }
    let x = (self.state[nn - 1] & um) | (self.state[0] & lm)
    let mag = if (x & 1UL) != 0UL { matrix_a } else { 0UL }
    self.state[nn - 1] = self.state[mm - 1] ^ (x >> 1) ^ mag
    self.index = 0
  }
  let mut x = self.state[self.index]
  self.index += 1
  x = x ^ ((x >> 29) & 0x5555555555555555UL)
  x = x ^ ((x << 17) & 0x71D67FFFEDA60000UL)
  x = x ^ ((x << 37) & 0xFFF7EEE000000000UL)
  x = x ^ (x >> 43)
  x
}

///|
fn PraatRng::uniform(self : PraatRng, low : Double, high : Double) -> Double {
  let frac = (self.next_u64() >> 11).to_double() * (1.0 / 9007199254740992.0)
  low + (high - low) * frac
}

///|
/// Specialized constant-duration overlap-add. Preserve Praat's asymmetric
/// source pulse widths, target periods, additive overlap, and MT19937-64
/// random 8–12 ms unvoiced hops.
fn synthesize_gender(
  x : FixedArray[Double],
  fs : Double,
  pulses : FixedArray[Double],
  pitch : Array[@types.PitchPoint],
  stretch : Double,
  max_period : Double,
  tail_margin : Double,
  seed : UInt64,
) -> FixedArray[Double] {
  let out = FixedArray::make(
    @math.round_int(x.length().to_double() * stretch).max(1),
    0.0,
  )
  let duration = x.length().to_double() / fs
  let rng = PraatRng::new(seed)
  fn noise(start : Double, end : Double) -> Unit {
    let mut h = rng.uniform(0.008, 0.012)
    let mut t = start * stretch + 0.5 * h
    if end <= start {
      return
    }
    if t >= end * stretch && start == 0.0 && end == duration {
      // One short unvoiced fragment cannot accommodate even one hop.
      for i in 0..<out.length() {
        out[i] = sample_linear(
          x,
          x.length(),
          fs,
          (i.to_double() + 0.5) / (fs * stretch),
        )
      }
      return
    }
    while t < end * stretch {
      copy_bell(x, out, fs, source_time(start, end, t, stretch), t, h, h)
      h = rng.uniform(0.008, 0.012)
      t += h
    }
  }
  let mut handled = 0.0
  let mut first = 0
  while first < pulses.length() && pitch.length() > 0 {
    let mut last = first
    while last + 1 < pulses.length() &&
          pulses[last + 1] - pulses[last] <= max_period {
      last += 1
    }
    let period = 1.0 / interp_pitch_points(pitch, pulses[first]).unwrap()
    let start = pulses[first] - 0.5 * period
    let end = pulses[last] +
      0.5 / interp_pitch_points(pitch, pulses[last]).unwrap()
    let cover_tail = last + 1 == pulses.length() &&
      end < duration &&
      duration - end <= tail_margin
    let stop = if cover_tail { duration } else { end }
    noise(handled, start)
    let mut t = start * stretch + 0.5 * period
    let mut i = first
    while t < stop * stretch {
      let source = @math.dmin(end, source_time(start, stop, t, stretch))
      while i < last && source - pulses[i] > pulses[i + 1] - source {
        i += 1
      }
      let p = 1.0 / interp_pitch_points(pitch, source).unwrap()
      let left = if i > first {
        @math.dmin(p, pulses[i] - pulses[i - 1])
      } else {
        p
      }
      let right = if i < last {
        @math.dmin(p, pulses[i + 1] - pulses[i])
      } else {
        p
      }
      copy_bell(x, out, fs, pulses[i], t, left, right)
      t += p
    }
    handled = stop
    first = last + 1
  }
  noise(handled, x.length().to_double() / fs)
  out
}
