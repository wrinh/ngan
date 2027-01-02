// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

///|
fn time_analysis(name : String, run : () -> Unit, rounds~ : Int32 = 7) -> Unit {
  run()
  let start = @bench.monotonic_clock_start()
  for _ in 0..<rounds {
    run()
  }
  let ms = @bench.monotonic_clock_end(start) / rounds.to_double() / 1000.0
  println("\{name}  \{ms} ms")
}

///|
// Opt-in to keep ordinary unit tests independent of timing and external files.
async test "native analysis" {
  guard @env.get_env_var("NGAN_BENCH_WAV") is Some(path) else { return }
  let { samples: s, sample_rate, .. } = decode_wav(@fs.read_binary(path))
  println("\{s.length()} samples @ \{sample_rate} Hz")
  if @env.get_env_var("NGAN_BENCH_PITCH_ONLY") == Some("1") {
    time_analysis(
      "Pitch AC",
      () => ignore(@lib.pitch_ac(s, sample_rate~)),
      rounds=21,
    )
    time_analysis(
      "Pitch CC",
      () => ignore(@lib.pitch_cc(s, sample_rate~)),
      rounds=21,
    )
    time_analysis(
      "Harmonicity AC",
      () => ignore(@lib.harmonicity_ac(s, sample_rate~)),
      rounds=21,
    )
    return
  }
  time_analysis("Intensity", () => ignore(@lib.intensity(s, sample_rate~)))
  time_analysis("Pitch AC", () => ignore(@lib.pitch_ac(s, sample_rate~)))
  time_analysis("Pitch CC", () => ignore(@lib.pitch_cc(s, sample_rate~)))
  time_analysis("Pitch filtered AC", () => {
    ignore(@lib.pitch_filtered_ac(s, sample_rate~))
  })
  time_analysis("Formant", () => ignore(@lib.formants(s, sample_rate~)))
  time_analysis("Spectrogram", () => ignore(@lib.spectrogram(s, sample_rate~)))
  time_analysis("Harmonicity AC", () => {
    ignore(@lib.harmonicity_ac(s, sample_rate~))
  })
  time_analysis("Harmonicity CC", () => {
    ignore(@lib.harmonicity_cc(s, sample_rate~))
  })
  time_analysis(
    "Voice report",
    () => ignore(@lib.voice_report(s, sample_rate~)),
    rounds=5,
  )
  time_analysis("PowerCepstrogram", () => {
    ignore(@lib.power_cepstrogram(s, sample_rate~))
  })
  time_analysis(
    "CPPS",
    () => ignore(@lib.analyze_cpps(s, sample_rate)),
    rounds=3,
  )
  time_analysis("Mel", () => ignore(@lib.mel_spectrogram(s, sample_rate~)))
  time_analysis(
    "Bark",
    () => ignore(@lib.bark_spectrogram(s, sample_rate~)),
    rounds=5,
  )
  time_analysis("MFCC", () => ignore(@lib.mfcc(s, sample_rate~)))
  time_analysis("PSOLA", () => {
    ignore(@lib.resynthesize_psola(s, sample_rate~, pitch_shift_semitones=3.0))
  })
}
