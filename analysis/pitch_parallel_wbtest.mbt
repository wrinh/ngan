// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

///|
#cfg(target="native")
test "parallel pitch preserves every frame across uneven blocks, gaps and recording offsets" {
  for fs in [8000.0, 22050.0] {
    let n = (2.17 * fs).to_int()
    let samples = FixedArray::makei(n, i => {
      let t = i.to_double() / fs
      if t > 0.65 && t < 0.82 {
        0.0
      } else {
        let a = if t < 1.42 { 0.7 } else { 0.015 }
        a *
        (@math.sin(2.0 * @math.PI * t * (161.0 + 29.0 * t)) + 0.01 * prand(i))
      }
    })
    let span : @types.AnalysisSpan = { offset: 0.173, duration: 3.27, }
    for mode in 0..<4 {
      let hnr = mode >= 2
      fn track(workers : Int32) -> @types.PitchTier {
        if mode % 2 == 0 {
          pitch_ac_core(
            samples,
            sample_rate=fs,
            time_step=0.0073,
            pitch_floor=87.5,
            pitch_ceiling=if hnr { fs / 2.0 } else { 560.0 },
            max_candidates=15,
            voicing_threshold=if hnr { 0.0 } else { 0.45 },
            silence_threshold=0.03,
            octave_cost=if hnr { 0.0 } else { 0.01 },
            octave_jump_cost=if hnr { 0.0 } else { 0.35 },
            voiced_unvoiced_cost=if hnr { 0.0 } else { 0.14 },
            periods_per_window=if hnr { 4.5 } else { 3.0 },
            use_gaussian=hnr,
            auto_raise_candidates=!hnr,
            span~,
            workers~,
          )
        } else {
          pitch_cc_core(
            samples,
            sample_rate=fs,
            time_step=0.0073,
            pitch_floor=87.5,
            pitch_ceiling=if hnr { fs / 2.0 } else { 560.0 },
            max_candidates=15,
            voicing_threshold=if hnr { 0.0 } else { 0.45 },
            silence_threshold=0.03,
            octave_cost=if hnr { 0.0 } else { 0.01 },
            octave_jump_cost=if hnr { 0.0 } else { 0.35 },
            voiced_unvoiced_cost=if hnr { 0.0 } else { 0.14 },
            periods_per_window=if hnr { 1.75 } else { 1.0 },
            very_accurate=hnr,
            auto_raise_candidates=!hnr,
            span~,
            workers~,
          )
        }
      }
      let serial = track(1)
      assert_true(serial.frames.length() >= 192)
      for workers in [2, 3, 4] {
        let parallel = track(workers)
        assert_eq(parallel.t1, serial.t1)
        assert_eq(parallel.dt, serial.dt)
        assert_eq(parallel.frames.length(), serial.frames.length())
        for i, expected in serial.frames {
          let got = parallel.frames[i]
          assert_eq(got.time, expected.time)
          assert_eq(got.frequency, expected.frequency)
          assert_eq(got.strength, expected.strength)
        }
      }
    }
  }
}
