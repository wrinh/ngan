// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

///|
test "complex spectrum phase, cepstral scale and tiny FFT" {
  let s = @ngan.spectrum([0.0, 1.0, 0.0], sample_rate=8.0)
  assert_true(s.df == 2.0 && s.real.length() == 3)
  assert_true(s.imaginary[1] == -0.125 && s.real[2] == -0.125)
  let c = @ngan.spectrum_to_cepstrum(s)
  assert_true(c.dq == 0.125)
  assert_true(approx(c.values[0], -16.0 * @math.ln(8.0), 1.0e-10))
  assert_true(c.values[1] == 0.0 && c.values[2] == 0.0)
  let tiny = @ngan.spectrum([1.0], sample_rate=1.0)
  assert_true(@ngan.spectrum_to_cepstrum(tiny).values[0] == 0.0)
  assert_true(@ngan.spectrum([], sample_rate=1.0).real.length() == 0)
}

///|
test "LPC gain, coefficient layout and silence" {
  let s = sine_fa(4000, 16000.0, 170.0)
  let before = s[200]
  let lpc = @ngan.lpc_burg(s, sample_rate=16000.0, order=8)
  assert_true(lpc.frames.length() == 41 && s[200] == before)
  assert_true(lpc.frames[0].coefficients.length() == 8)
  assert_true(lpc.frames[0].gain > 0.0)
  let silent = @ngan.lpc_burg(FixedArray::make(2000, 0.0), sample_rate=16000.0)
  assert_true(
    silent.frames[0].gain == 0.0 && silent.frames[0].coefficients.length() == 0,
  )
}

///|
test "FormantPath aligned candidate frames and centre selection" {
  let x = sine_fa(8001, 16000.0, 180.0)
  let result = @ngan.formant_path(
    x,
    sample_rate=16000.0,
    steps=1,
    find_path=false,
  ).unwrap()
  assert_true(result.candidates.length() == 3 && result.ceilings[1] == 5500.0)
  for i, k in result.path {
    assert_true(k == 1)
    for tier in result.candidates {
      assert_true(tier.frames.length() == result.path.length())
      assert_true(tier.frames[i].time == result.selected.frames[i].time)
    }
  }
  assert_true(@ngan.formant_path(x, sample_rate=8000.0) is None)
}

///|
test "VAD silence, short burst removal and batch parsing" {
  let x = FixedArray::make(16000, 0.0)
  let tg = @ngan.detect_silences(x, sample_rate=16000.0)
  let tier = tg.interval_tier("silences").unwrap()
  assert_true(
    tier.intervals.length() == 1 && tier.intervals[0].text == "silent",
  )
  let tone = sine_fa(7000, 16000.0, 220.0)
  for i, v in tone {
    x[i + 7000] = v
  }
  for i in 0..<400 {
    x[2000 + i] = tone[i]
  }
  let labels = @ngan.detect_silences(
    x,
    sample_rate=16000.0,
    silent_label="",
    sounding_label="vowel",
  )
  let intervals = labels.interval_tiers()[0].intervals
  assert_true(intervals.length() == 3 && intervals[1].text == "vowel")
  assert_true(
    intervals[0].xmax > 0.35 && intervals[0].xmax == intervals[1].xmin,
  )
  let batch = @ngan.analyze_textgrid_batch(
    [
      ("bad", x, 16000.0, "bad"),
      ("ok", x, 16000.0, @ngan.to_textgrid_string(labels)),
    ],
    trajectory_points=[0.1, 0.9],
  )
  assert_true(batch[0].1 is Err(_))
  assert_true(
    batch[1].1 is Ok([row]) &&
    row.label == "vowel" &&
    row.trajectory.length() == 2,
  )
}

///|
test "Change gender length and invalid edits" {
  let x = sine_fa(8000, 16000.0, 180.0)
  let y = @ngan.change_gender(
    x,
    sample_rate=16000.0,
    duration_factor=1.25,
    pitch_median=230.0,
    pitch_range_factor=0.0,
  ).unwrap()
  assert_true(y.length() == 10000)
  let measured = @ngan.analyze_pitch(y, 16000.0, 75.0, 600.0)
  assert_true(approx(measured.mean().unwrap(), 230.0, 3.0))
  assert_true(
    @ngan.change_gender(x, sample_rate=16000.0, formant_shift_ratio=0.0) is None,
  )
}

///|
test "tone log scale, fixed speaker range, gap and constant level" {
  let tier : @ngan.PitchTier = {
    t1: 0.0,
    dt: 0.01,
    frames: [
      { time: 0.0, frequency: Some(100.0), strength: 1.0, },
      { time: 0.01, frequency: None, strength: 0.0, },
      { time: 0.02, frequency: Some(400.0), strength: 1.0, },
    ],
  }
  let tone = @ngan.tone_contour(tier, count=3)
  assert_true(approx(tone.reference.unwrap(), 200.0, 1.0e-9))
  assert_true(tone.points[1].frequency is None && tone.points[1].level is None)
  assert_true(
    tone.points[0].level == Some(1) && tone.points[2].level == Some(5),
  )
  assert_true(approx(tone.points[0].z.unwrap(), -1.0, 1.0e-10))
  assert_true(@ngan.five_level(150.0, 150.0, 150.0) == Some(3))
  assert_true(@ngan.normalize_f0(0.0, 100.0, 200.0) is None)
  let sub = @ngan.tone_contour(
    tier,
    low_hz=50.0,
    high_hz=200.0,
    start=0.0,
    end=0.0,
    count=1,
  )
  assert_true(sub.points[0].normalized == Some(0.5))
}

///|
test "DTW constraints, tie breaking and multivariate path" {
  let result = @ngan.dtw(
    [0.0, 0.0, 3.0, 4.0],
    [0.0, 0.0, 0.0, 0.0, 3.0, 4.0],
    dimensions=2,
    radius=1,
  ).unwrap()
  assert_true(result.cost == 0.0 && result.path == [(0, 0), (0, 1), (1, 2)])
  let straight = @ngan.dtw([0.0, 0.0], [3.0, 4.0], dimensions=2).unwrap()
  assert_true(straight.distance == 5.0)
  assert_true(@ngan.dtw([1.0], [1.0, 2.0], radius=0) is None)
  assert_true(@ngan.dtw([1.0, 2.0], [1.0, 2.0], max_cells=3) is None)
  let tied = @ngan.dtw([1.0, 1.0], [1.0, 1.0], radius=0, max_cells=2).unwrap()
  assert_true(tied.path == [(0, 0), (1, 1)])
}

///|
test "FormantPath stress rank and silence diagnostics" {
  let voice = sine_fa(4000, 16000.0, 170.0)
  let p = @ngan.formant_path(
    voice,
    sample_rate=16000.0,
    steps=1,
    coefficients=[2],
    stress_window=0.045,
  ).unwrap()
  assert_true(p.stress.length() == 3)
  assert_true(p.stress[0].length() == p.selected.frames.length())
  assert_true(p.stress[1][8] is Some(v) && v >= 0.0)
  for row in p.intensity_weights {
    for w in row {
      assert_true(w >= 0.0 && w <= 1.0)
    }
  }
  assert_true(
    @ngan.formant_path(voice, sample_rate=16000.0, coefficients=[8]) is None,
  )
  let empty = @ngan.formant_path(
    FixedArray::make(4000, 0.0),
    sample_rate=16000.0,
    steps=0,
  ).unwrap()
  assert_true(empty.stress[0][0] is None)
}

///|
test "silence plan reuse across lengths, sample rates and intensity windows" {
  let cache = @ngan.SilenceCache::new()
  for fs in [16000.0, 22050.0, 12000.0, 16000.0] {
    for n in [8000, 8100, 16384] {
      let x = FixedArray::make(n, 0.0)
      let burst = sine_fa(n / 2, fs, 215.0)
      for j, v in burst {
        x[n / 4 + j] = v
      }
      for floor in [100.0, 75.0] {
        let a = @ngan.detect_silences(
          x,
          sample_rate=fs,
          pitch_floor=floor,
          cache~,
        )
        let b = @ngan.detect_silences(x, sample_rate=fs, pitch_floor=floor)
        assert_true(a == b)
      }
    }
  }
}

///|
test "LTSF tier coverage and intensity gate" {
  let x = FixedArray::make(16000, 0.0)
  let burst = sine_fa(6000, 16000.0, 210.0)
  for j, v in burst {
    x[4800 + j] = v
  }
  let grid = @ngan.detect_speech_activity(x, sample_rate=16000.0)
  assert_true(grid.tiers.length() == 3)
  let union = grid.interval_tier("union").unwrap()
  assert_true(union.intervals[0].text == "non-speech")
  assert_true(
    union.interval_at(0.4) is Some(interval) && interval.text == "speech",
  )
  for layer in grid.interval_tiers() {
    let mut t = 0.0
    for interval in layer.intervals {
      assert_true(interval.xmin == t && interval.xmax > t)
      t = interval.xmax
    }
    assert_true(t == 1.0)
  }
  let raw = @ngan.detect_speech_activity(
    x,
    sample_rate=16000.0,
    threshold_db=-50.0,
  )
  assert_true(raw.tiers.length() == 1 && raw.tiers[0] == grid.tiers[2])
}

///|
test "Change gender digital silence and a sub-hop recording" {
  let y = @ngan.change_gender(
    FixedArray::make(4999, 0.0),
    sample_rate=16000.0,
    formant_shift_ratio=0.85,
  ).unwrap()
  assert_true(y.length() == 4999)
  for v in y {
    assert_true(v == 0.0)
  }
  let tiny = @ngan.change_gender(
    [1.0, -1.0, 0.0],
    sample_rate=16000.0,
    formant_shift_ratio=1.0,
  ).unwrap()
  assert_true(tiny[0] == 1.0 && tiny[1] == -1.0)
}

///|
test "Change gender uses seeded random unvoiced hops without 100 Hz buzz" {
  let fs = 16000.0
  let n = 16000
  let mut state = 777U
  let noise = FixedArray::makei(n, _ => {
    state = state * 1664525U + 1013904223U
    (state.to_double() / 2147483648.0 - 1.0) * 0.2
  })
  let a = @ngan.change_gender(
    noise,
    sample_rate=fs,
    formant_shift_ratio=1.0,
    duration_factor=1.5,
  ).unwrap()
  let a_same = @ngan.change_gender(
    noise,
    sample_rate=fs,
    formant_shift_ratio=1.0,
    duration_factor=1.5,
    seed=5489UL,
  ).unwrap()
  let b = @ngan.change_gender(
    noise,
    sample_rate=fs,
    formant_shift_ratio=1.0,
    duration_factor=1.5,
    seed=42UL,
  ).unwrap()
  assert_true(a.length() == 24000 && a == a_same)
  let mut max_diff = 0.0
  for i in 0..<a.length() {
    let d = (a[i] - b[i]).abs()
    if d > max_diff {
      max_diff = d
    }
  }
  assert_true(max_diff > 0.01)
  // Fixed 10 ms hops imprint strong 100 Hz periodic envelope modulation;
  // randomized 8–12 ms hops suppress it.
  let mut c100 = 0.0
  let mut s100 = 0.0
  let mut dc = 0.0
  for i in 1600..<(a.length() - 1600) {
    let p = a[i] * a[i]
    let ang = 2.0 * @math.PI * 100.0 * i.to_double() / fs
    c100 += p * @math.cos(ang)
    s100 += p * @math.sin(ang)
    dc += p
  }
  assert_true(2.0 * (c100 * c100 + s100 * s100).sqrt() / dc < 0.1)
}

///|
test "Adaptive speech activity rejects varying noise and tracks speech" {
  let fs = 16000.0
  let n = 32000
  let mut state = 12345U
  fn next_rand() -> Double {
    state = state * 1664525U + 1013904223U
    state.to_double() / 2147483648.0 - 1.0
  }
  // 20 dB amplitude-modulated white noise (2 Hz): pure non-speech.
  let mod_noise = FixedArray::makei(n, i => {
    let env = 0.1 +
      0.9 * (0.5 + 0.5 * @math.sin(2.0 * @math.PI * 2.0 * i.to_double() / fs))
    0.05 * env * next_rand()
  })
  let mod_res = @ngan.detect_speech_activity(
    mod_noise,
    sample_rate=fs,
    adaptive=true,
  )
  let mod_union = mod_res.interval_tier("union").unwrap()
  assert_true(
    mod_union.intervals.length() == 1 &&
    mod_union.intervals[0].text == "non-speech",
  )
  // Switching colored noise (brown <-> white every 0.35 s): pure non-speech.
  let mut prev = 0.0
  let switch_noise = FixedArray::makei(n, i => {
    let w = next_rand()
    prev = 0.96 * prev + 0.25 * w
    if i / 5600 % 2 == 0 {
      0.05 * prev
    } else {
      0.05 * w
    }
  })
  let sw_res = @ngan.detect_speech_activity(
    switch_noise,
    sample_rate=fs,
    adaptive=true,
  )
  let sw_union = sw_res.interval_tier("union").unwrap()
  assert_true(
    sw_union.intervals.length() == 1 &&
    sw_union.intervals[0].text == "non-speech",
  )
  // Voiced tone embedded inside the modulated noise at [0.5, 1.3] s.
  let mixed = FixedArray::makei(n, i => mod_noise[i])
  for i in 8000..<20800 {
    let t = i.to_double() / fs
    mixed[i] += 0.16 * @math.sin(2.0 * @math.PI * 180.0 * t) +
      0.08 * @math.sin(2.0 * @math.PI * 360.0 * t)
  }
  let mix_res = @ngan.detect_speech_activity(
    mixed,
    sample_rate=fs,
    adaptive=true,
  )
  let mix_union = mix_res.interval_tier("union").unwrap()
  assert_true(
    mix_union.intervals.length() == 3 &&
    mix_union.intervals[1].text == "speech" &&
    approx(mix_union.intervals[1].xmin, 0.5, 0.06) &&
    approx(mix_union.intervals[1].xmax, 1.3, 0.06),
  )
  let raw_only = @ngan.detect_speech_activity(
    mixed,
    sample_rate=fs,
    threshold_db=-50.0,
    adaptive=true,
  )
  assert_true(
    raw_only.tiers.length() == 1 && raw_only.tiers[0] == mix_res.tiers[2],
  )
}
