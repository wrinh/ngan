// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

///|
/// Praat Sound: To Spectrum (fast). Zero-pad to a power of two and
/// multiply the DFT by the sample period. Bin k has frequency k * df.
pub fn spectrum(
  samples : FixedArray[Double],
  sample_rate~ : Double,
) -> @types.Spectrum {
  if samples.length() == 0 || sample_rate <= 0.0 {
    return { df: 0.0, real: [], imaginary: [], }
  }
  let n = @dsp.next_pow2(samples.length()).max(2)
  let re = FixedArray::make(n, 0.0)
  let im = FixedArray::make(n, 0.0)
  for i, x in samples {
    re[i] = x
  }
  @dsp.FftPlan::new(n).transform(re, im, inverse=false)
  let bins = n / 2 + 1
  {
    df: sample_rate / n.to_double(),
    real: FixedArray::makei(bins, i => re[i] / sample_rate),
    imaginary: FixedArray::makei(bins, i => im[i] / sample_rate),
  }
}

///|
/// Praat Spectrum: To Cepstrum. Return the nonnegative quefrencies of
/// the inverse transform of ln(|X|² + 1e-300), retaining the sign.
pub fn spectrum_to_cepstrum(s : @types.Spectrum) -> @types.Cepstrum {
  let bins = s.real.length()
  let n = (bins - 1) * 2
  if n < 2 || (n & (n - 1)) != 0 || bins != s.imaginary.length() || s.df <= 0.0 {
    return { dq: 0.0, values: [], }
  }
  let fs = s.df * n.to_double()
  let logp = FixedArray::makei(bins, i => {
    @math.ln(s.real[i] * s.real[i] + s.imaginary[i] * s.imaginary[i] + 1.0e-300)
  })
  let values = FixedArray::make(bins, 0.0)
  if n == 2 {
    values[0] = 0.5 * (logp[0] + logp[1])
    values[1] = 0.5 * (logp[0] - logp[1])
  } else {
    @dsp.RealFftPlan::new(n).inverse_real_even(logp, values, bins)
  }
  for i in 0..<bins {
    values[i] *= fs
  }
  { dq: 1.0 / fs, values, }
}
