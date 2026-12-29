// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

///|
/// One-sided complex DFT in Pa s. DC is at index zero.
pub(all) struct Spectrum {
  df : Double
  real : FixedArray[Double]
  imaginary : FixedArray[Double]
}

///|
/// Signed real cepstrum. Quefrency starts at zero seconds.
pub(all) struct Cepstrum {
  dq : Double
  values : FixedArray[Double]
}

///|
/// Error filter A(z) = 1 + a[0] z^-1 + ... . Gain is residual energy.
pub(all) struct LpcFrame {
  time : Double
  coefficients : FixedArray[Double]
  gain : Double
}

///|
pub(all) struct Lpc {
  t1 : Double
  dt : Double
  sample_rate : Double
  frames : Array[LpcFrame]
}

///|
/// All candidate tiers share the middle ceiling's grid. Path indices are zero-based.
pub(all) struct FormantPath {
  ceilings : FixedArray[Double]
  candidates : Array[FormantTier]
  path : FixedArray[Int32]
  // Candidate-major diagnostics, one entry per frame.
  stress : Array[FixedArray[Double?]]
  intensity_weights : Array[FixedArray[Double]]
  selected : FormantTier
}

///|
pub(all) struct TonePoint {
  time : Double
  frequency : Double?
  semitones : Double?
  z : Double?
  normalized : Double?
  level : Int32?
}

///|
pub(all) struct ToneContour {
  low : Double?
  high : Double?
  reference : Double?
  points : Array[TonePoint]
}

///|
/// Closed-end alignment. The path contains zero-based frame pairs.
pub(all) struct DtwResult {
  cost : Double
  distance : Double
  path : Array[(Int32, Int32)]
}
