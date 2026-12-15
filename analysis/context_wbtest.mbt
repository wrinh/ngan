// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

///|
fn ctx_test_vowel(fs : Double, dur : Double) -> FixedArray[Double] {
  let n = @math.floor_int(fs * dur)
  let out : FixedArray[Double] = FixedArray::make(n, 0.0)
  for i in 0..<n {
    let t = i.to_double() / fs
    let f0 = 180.0 + 40.0 * (t / dur)
    let phase = 2.0 * @math.PI * f0 * t
    out[i] = 0.5 * @math.sin(phase) +
      0.3 * @math.sin(2.0 * phase) +
      0.2 * @math.sin(3.0 * phase) +
      0.1 * @math.sin(5.0 * phase)
  }
  out
}

///|
test "AnalysisContext reuses pitch and harmonicity for voice_report with exact parity" {
  let fs = 16000.0
  let x = ctx_test_vowel(fs, 0.6)
  let ctx = AnalysisContext::new(x, sample_rate=fs)

  let pt = ctx.pitch_ac(pitch_floor=75.0, pitch_ceiling=600.0)
  let hnr = ctx.harmonicity_ac(min_pitch=75.0)
  let hits_before = ctx.cache_hits()
  let vr_ctx = ctx.voice_report(pitch_floor=75.0, pitch_ceiling=600.0)
  let hits_after = ctx.cache_hits()
  // voice_report must hit both cached pitch_ac and cached harmonicity_ac.
  assert_true(hits_after >= hits_before + 2)

  // Standalone voice_report must match bit-for-bit.
  let vr_ref = voice_report(
    x,
    sample_rate=fs,
    pitch_floor=75.0,
    pitch_ceiling=600.0,
  )
  assert_eq(vr_ctx.pulses.length(), vr_ref.pulses.length())
  assert_eq(vr_ctx.mean_pitch_hz, vr_ref.mean_pitch_hz)
  assert_eq(vr_ctx.mean_hnr_db, vr_ref.mean_hnr_db)
  assert_eq(vr_ctx.number_of_voice_breaks, vr_ref.number_of_voice_breaks)
  assert_eq(vr_ctx.jitter.local_rel, vr_ref.jitter.local_rel)
  assert_eq(vr_ctx.shimmer.local_rel, vr_ref.shimmer.local_rel)

  // Reverse order: voice_report first, then pitch + harmonicity must hit cache.
  let ctx2 = AnalysisContext::new(x, sample_rate=fs)
  let _ = ctx2.voice_report(pitch_floor=75.0, pitch_ceiling=600.0)
  let h0 = ctx2.cache_hits()
  let pt2 = ctx2.pitch_ac(pitch_floor=75.0, pitch_ceiling=600.0)
  let hnr2 = ctx2.harmonicity_ac(min_pitch=75.0)
  assert_eq(ctx2.cache_hits(), h0 + 2)
  assert_eq(pt2.frames.length(), pt.frames.length())
  assert_eq(hnr2.values.length(), hnr.values.length())
}

///|
test "AnalysisContext reuses resampled + pre-emphasized buffer across formants and cpps" {
  let fs = 16000.0
  let x = ctx_test_vowel(fs, 0.5)
  let ctx = AnalysisContext::new(x, sample_rate=fs)

  let ft_ctx = ctx.formants(max_formant_freq=5000.0, pre_emphasis_from=50.0)
  let hits_before = ctx.cache_hits()
  let pc_ctx = ctx.power_cepstrogram(
    maximum_frequency=5000.0,
    pre_emphasis_from=50.0,
  )
  // power_cepstrogram hits the cached resampled+pre-emphasized buffer from formants.
  assert_true(ctx.cache_hits() > hits_before)

  let ft_ref = formants(
    x,
    sample_rate=fs,
    max_formant_freq=5000.0,
    pre_emphasis_from=50.0,
  )
  let pc_ref = power_cepstrogram(
    x,
    sample_rate=fs,
    maximum_frequency=5000.0,
    pre_emphasis_from=50.0,
  )
  assert_eq(ft_ctx.frames.length(), ft_ref.frames.length())
  for i in 0..<ft_ctx.frames.length() {
    assert_eq(
      ft_ctx.frames[i].formants.length(),
      ft_ref.frames[i].formants.length(),
    )
  }
  assert_eq(pc_ctx.number_of_time_frames, pc_ref.number_of_time_frames)
  assert_eq(pc_ctx.number_of_quefrency_bins, pc_ref.number_of_quefrency_bins)
  let cpps_ctx = cpps(pc_ctx)
  let cpps_ref = cpps(pc_ref)
  assert_eq(cpps_ctx, cpps_ref)
}

///|
test "AnalysisContext shares mel/bark STFT pass, MelSpectrogram->MFCC, and LTAS/CoG spectrum" {
  let fs = 16000.0
  let x = ctx_test_vowel(fs, 0.5)
  let ctx = AnalysisContext::new(x, sample_rate=fs)

  let (mel_pair, bark_pair) = ctx.mel_and_bark_spectrogram()
  let hits_before_mfcc = ctx.cache_hits()
  let mfcc_ctx = ctx.mfcc(number_of_coefficients=12)
  assert_eq(ctx.cache_hits(), hits_before_mfcc + 1)

  let mel_ref = mel_spectrogram(x, sample_rate=fs)
  let bark_ref = bark_spectrogram(x, sample_rate=fs)
  let mfcc_ref = mfcc(x, sample_rate=fs, number_of_coefficients=12)

  assert_eq(mel_pair.values.length(), mel_ref.values.length())
  for i in 0..<mel_pair.values.length() {
    assert_true(@math.abs(mel_pair.values[i] - mel_ref.values[i]) < 1.0e-12)
  }
  assert_eq(bark_pair.values.length(), bark_ref.values.length())
  for i in 0..<bark_pair.values.length() {
    assert_true(@math.abs(bark_pair.values[i] - bark_ref.values[i]) < 1.0e-12)
  }
  assert_eq(mfcc_ctx.frames.length(), mfcc_ref.frames.length())
  for i in 0..<mfcc_ctx.frames.length() {
    assert_true(
      @math.abs(mfcc_ctx.frames[i].c0 - mfcc_ref.frames[i].c0) < 1.0e-12,
    )
  }

  // LTAS + Center of Gravity share the full-signal real FFT power spectrum.
  let ltas_ctx = ctx.ltas(bandwidth=100.0)
  let hits_before_cog = ctx.cache_hits()
  let cog_ctx = ctx.center_of_gravity()
  assert_eq(ctx.cache_hits(), hits_before_cog + 1)
  let ltas_ref = ltas(x, sample_rate=fs, bandwidth=100.0)
  let cog_ref = center_of_gravity(x, sample_rate=fs)
  assert_eq(ltas_ctx.values.length(), ltas_ref.values.length())
  for i in 0..<ltas_ctx.values.length() {
    assert_true(@math.abs(ltas_ctx.values[i] - ltas_ref.values[i]) < 1.0e-12)
  }
  assert_eq(cog_ctx, cog_ref)
}
