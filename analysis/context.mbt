// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

// Session-scoped acoustic analysis context that caches and reuses expensive
// intermediate results when multiple analyses run on the same audio buffer:
// - `pitch` + `harmonicity` + `voice_report` share `PitchTier`, `HarmonicityTier`,
//   `PointProcess`, and global signal statistics (`gmean`, `global_peak`)
// - `formants` + `power_cepstrogram`/`cpps` share the Praat-compatible resampler
//   and first-order pre-emphasis buffers
// - `mel_spectrogram` + `bark_spectrogram` + `mfcc` share STFT frame power
//   spectra and `FilterBankMatrix`
// - `ltas` + `center_of_gravity` share the full-signal real FFT power spectrum
// - `formants` raw + tracked share raw `FormantTier`
// - `analyze_segments` (TextGrid) and `resynthesize_psola` share `IntensityTier`,
//   `PitchTier`, `FormantTier`, and `PointProcess`.

///|
#derive(Eq)
priv struct IntensityKey {
  min_pitch : Double
  eff_dt : Double
  subtract_mean : Bool
}

///|
#derive(Eq)
priv struct PitchKey {
  kind : Int32 // 0 = ac, 1 = cc, 2 = filtered_ac
  eff_dt : Double
  pitch_floor : Double
  pitch_ceiling : Double
  max_candidates : Int32
  very_accurate : Bool
  attenuation_at_top : Double
  voicing_threshold : Double
  silence_threshold : Double
  octave_cost : Double
  octave_jump_cost : Double
  voiced_unvoiced_cost : Double
}

///|
#derive(Eq)
priv struct HarmonicityKey {
  kind : Int32 // 0 = ac, 1 = cc
  eff_dt : Double
  min_pitch : Double
  silence_threshold : Double
  periods_per_window : Double
}

///|
#derive(Eq)
priv struct FormantKey {
  eff_dt : Double
  max_num_formants : Int32
  max_formant_freq : Double
  window_length : Double
  pre_emphasis_from : Double
}

///|
#derive(Eq)
priv struct CepstrogramKey {
  pitch_floor : Double
  time_step : Double
  maximum_frequency : Double
  pre_emphasis_from : Double
}

///|
#derive(Eq)
priv struct FilterBankKey {
  window_length : Double
  time_step : Double
  position_of_first_filter : Double
  distance_between_filters : Double
  maximum_frequency : Double
}

///|
#derive(Eq)
priv struct SpectrogramKey {
  window_length : Double
  maximum_frequency : Double
  time_step : Double
  frequency_step : Double
}

///|
fn approx_eq(a : Double, b : Double) -> Bool {
  let scale = @math.dmax(1.0, @math.dmax(@math.abs(a), @math.abs(b)))
  @math.abs(a - b) <= 1.0e-9 * scale
}

///|
fn pitch_ac_key(
  time_step : Double,
  pitch_floor : Double,
  pitch_ceiling : Double,
  max_candidates : Int32,
  voicing_threshold : Double,
  silence_threshold : Double,
  octave_cost : Double,
  octave_jump_cost : Double,
  voiced_unvoiced_cost : Double,
) -> PitchKey {
  let eff_dt = if time_step > 0.0 {
    time_step
  } else if pitch_floor > 0.0 {
    3.0 / pitch_floor / 4.0
  } else {
    0.0
  }
  {
    kind: 0,
    eff_dt,
    pitch_floor,
    pitch_ceiling,
    max_candidates,
    very_accurate: false,
    attenuation_at_top: 0.0,
    voicing_threshold,
    silence_threshold,
    octave_cost,
    octave_jump_cost,
    voiced_unvoiced_cost,
  }
}

///|
fn pitch_cc_key(
  time_step : Double,
  pitch_floor : Double,
  pitch_ceiling : Double,
  max_candidates : Int32,
  voicing_threshold : Double,
  silence_threshold : Double,
  octave_cost : Double,
  octave_jump_cost : Double,
  voiced_unvoiced_cost : Double,
) -> PitchKey {
  let eff_dt = if time_step > 0.0 {
    time_step
  } else if pitch_floor > 0.0 {
    1.0 / pitch_floor / 4.0
  } else {
    0.0
  }
  {
    kind: 1,
    eff_dt,
    pitch_floor,
    pitch_ceiling,
    max_candidates,
    very_accurate: false,
    attenuation_at_top: 0.0,
    voicing_threshold,
    silence_threshold,
    octave_cost,
    octave_jump_cost,
    voiced_unvoiced_cost,
  }
}

///|
fn pitch_filtered_ac_key(
  time_step : Double,
  pitch_floor : Double,
  pitch_ceiling : Double,
  max_candidates : Int32,
  very_accurate : Bool,
  attenuation_at_top : Double,
  voicing_threshold : Double,
  silence_threshold : Double,
  octave_cost : Double,
  octave_jump_cost : Double,
  voiced_unvoiced_cost : Double,
) -> PitchKey {
  let eff_dt = if time_step > 0.0 {
    time_step
  } else if pitch_floor > 0.0 {
    3.0 / pitch_floor / 4.0
  } else {
    0.0
  }
  {
    kind: 2,
    eff_dt,
    pitch_floor,
    pitch_ceiling,
    max_candidates,
    very_accurate,
    attenuation_at_top,
    voicing_threshold,
    silence_threshold,
    octave_cost,
    octave_jump_cost,
    voiced_unvoiced_cost,
  }
}

///|
/// A bounded, per-session workspace. Only input-independent data and scratch
/// live here. No returned tier may alias these mutable arrays.
priv struct FrameBuffers {
  mut intensity_window : FixedArray[Double]?
  mut pitch : PitchBuffers?
  mut formants : FormantBuffers?
}

///|
/// Reusable acoustic analysis context bound to a fixed sample buffer and
/// sampling rate. Automatically caches and reuses intermediate signals and
/// tiers across multiple analyses.
struct AnalysisContext {
  buffers : FrameBuffers?
  span : @types.AnalysisSpan?
  already_resampled : Bool
  samples : FixedArray[Double]
  sample_rate : Double
  mut hits : Int32
  mut misses : Int32
  mut global_stats : (Double, Double)?
  mut full_power_spec : (Int32, FixedArray[Double])?
  resampled : Array[(Double, Double, FixedArray[Double])]
  preemphasized : Array[(Double, Double, Bool, Double, FixedArray[Double])]
  intensities : Array[(IntensityKey, @types.IntensityTier)]
  pitches : Array[(PitchKey, @types.PitchTier)]
  harmonicities : Array[(HarmonicityKey, @types.HarmonicityTier)]
  point_processes : Array[(PitchKey, @types.PointProcess)]
  raw_formants : Array[(FormantKey, @types.FormantTier)]
  cepstrograms : Array[(CepstrogramKey, @types.PowerCepstrogram)]
  mel_spectrograms : Array[(FilterBankKey, @types.FilterBankMatrix)]
  bark_spectrograms : Array[(FilterBankKey, @types.FilterBankMatrix)]
  spectrograms : Array[(SpectrogramKey, @types.Spectrogram)]
}

///|
/// Return the sampling rate (Hz) bound to this analysis context.
pub fn AnalysisContext::sample_rate(self : AnalysisContext) -> Double {
  self.sample_rate
}

///|
/// Create a new `AnalysisContext` bound to `samples` at `sample_rate` Hz.
/// For repeated sliding windows, `reuse_buffers` keeps plans and scratch
/// across `clear_cache()`. Clear the cache after each change to the samples.
/// Access one context sequentially, including its mutable FFT plan.
/// Set `already_resampled` for slices of a precomputed Praat sampling grid.
pub fn AnalysisContext::new(
  samples : FixedArray[Double],
  sample_rate~ : Double,
  span? : @types.AnalysisSpan,
  already_resampled~ : Bool = false,
  reuse_buffers~ : Bool = false,
) -> AnalysisContext {
  let buffers = if reuse_buffers {
    Some(FrameBuffers::{ intensity_window: None, pitch: None, formants: None, })
  } else {
    None
  }
  {
    buffers,
    samples,
    sample_rate,
    span,
    already_resampled,
    hits: 0,
    misses: 0,
    global_stats: None,
    full_power_spec: None,
    resampled: [],
    preemphasized: [],
    intensities: [],
    pitches: [],
    harmonicities: [],
    point_processes: [],
    raw_formants: [],
    cepstrograms: [],
    mel_spectrograms: [],
    bark_spectrograms: [],
    spectrograms: [],
  }
}

///|
/// Clear all cached intermediate results and reset hit/miss counters.
pub fn AnalysisContext::clear_cache(self : AnalysisContext) -> Unit {
  self.hits = 0
  self.misses = 0
  self.global_stats = None
  self.full_power_spec = None
  self.resampled.clear()
  self.preemphasized.clear()
  self.intensities.clear()
  self.pitches.clear()
  self.harmonicities.clear()
  self.point_processes.clear()
  self.raw_formants.clear()
  self.cepstrograms.clear()
  self.mel_spectrograms.clear()
  self.bark_spectrograms.clear()
  self.spectrograms.clear()
}

///|
/// Number of cached intermediate lookups served without recomputation.
pub fn AnalysisContext::cache_hits(self : AnalysisContext) -> Int32 {
  self.hits
}

///|
/// Number of cache misses (intermediates computed and stored).
pub fn AnalysisContext::cache_misses(self : AnalysisContext) -> Int32 {
  self.misses
}

///|
fn AnalysisContext::get_global_stats(
  self : AnalysisContext,
) -> (Double, Double) {
  match self.global_stats {
    Some(gs) => {
      self.hits += 1
      gs
    }
    None => {
      self.misses += 1
      let gs = compute_global_stats(self.samples)
      self.global_stats = Some(gs)
      gs
    }
  }
}

///|
fn AnalysisContext::get_full_power_spectrum(
  self : AnalysisContext,
) -> (Int32, FixedArray[Double]) {
  match self.full_power_spec {
    Some(ps) => {
      self.hits += 1
      ps
    }
    None => {
      self.misses += 1
      let ps = compute_full_power_spectrum(self.samples)
      self.full_power_spec = Some(ps)
      ps
    }
  }
}

///|
fn AnalysisContext::resampled_span(
  self : AnalysisContext,
  fs : Double,
) -> @types.AnalysisSpan? {
  guard self.span is Some(s) else { return None }
  let duration = @math.floor(s.duration * fs + 0.5) / fs
  Some({ ..s, duration, })
}

///|
// Resampling rounds the number of samples but preserves the original
// recording midpoint. Praat uses the rounded duration for frame counts
// and x1 for positioning. These differ by up to half a sample.
fn resampled_grid(
  n : Int32,
  fs : Double,
  width : Double,
  dt : Double,
  span : @types.AnalysisSpan?,
  input_duration : Double?,
  burg~ : Bool,
) -> (FrameGrid, Double)? {
  let dur = resampled_slice_duration(n, fs, span)
  let full = match span {
    Some(s) => s.duration
    None => dur
  }
  let dx = 1.0 / fs
  let nx = @math.round_int(full * fs)
  let physical = nx.to_double() * dx
  if width > physical || dt <= 0.0 {
    return None
  }
  let count = @math.floor_int((physical - width) / dt) + 1
  let x1 = match input_duration {
    Some(t) => 0.5 * (t - (nx - 1).to_double() / fs)
    None => 0.5 * dx
  }
  let t1 = if burg {
    x1 + 0.5 * (physical - dx - (count - 1).to_double() * dt)
  } else {
    let mid = x1 - 0.5 * dx + 0.5 * physical
    mid - 0.5 * count.to_double() * dt + 0.5 * dt
  }
  // The physical edges move with the first sample. Otherwise a frame
  // exactly touching either edge can disappear from the sliced result.
  guard slice_frame_grid(
      count,
      t1,
      dt,
      dur,
      width,
      span,
      edge_shift=x1 - 0.5 * dx,
    )
    is Some(grid) else {
    return None
  }
  Some((grid, x1))
}

///|
fn AnalysisContext::input_duration(
  self : AnalysisContext,
  fs : Double,
) -> Double? {
  if fs == self.sample_rate && !self.already_resampled {
    return None
  }
  match self.span {
    Some(s) => Some(s.duration)
    None => Some(self.samples.length().to_double() / self.sample_rate)
  }
}

///|
/// Measure the right edge relative to the original slice offset. The first
/// resampled sample can be up to half a sample away from that offset.
fn resampled_slice_duration(
  n : Int32,
  fs : Double,
  span : @types.AnalysisSpan?,
) -> Double {
  guard span is Some(s) else { return n.to_double() / fs }
  let first = @math.floor(s.offset * fs + 0.5)
  (first + n.to_double()) / fs - s.offset
}

///|
fn AnalysisContext::get_resampled(
  self : AnalysisContext,
  target_fs : Double,
) -> (FixedArray[Double], Double) {
  for entry in self.resampled {
    if approx_eq(entry.0, target_fs) {
      self.hits += 1
      return (entry.2, entry.1)
    }
  }
  self.misses += 1
  let same_rate = @math.abs(self.sample_rate - target_fs) <
    1.0e-9 * self.sample_rate
  let (data, fs) = if same_rate {
    (self.samples, self.sample_rate)
  } else if self.span is Some(s) {
    (
      @dsp.praat_resample(
        self.samples,
        fs_in=self.sample_rate,
        fs_out=target_fs,
        offset=s.offset,
        duration=s.duration,
      ),
      target_fs,
    )
  } else {
    (
      @dsp.praat_resample(
        self.samples,
        fs_in=self.sample_rate,
        fs_out=target_fs,
      ),
      target_fs,
    )
  }
  self.resampled.push((target_fs, fs, data))
  (data, fs)
}

///|
/// Return a (cached, read-only) resampled and optionally pre-emphasized signal
/// at `target_fs` Hz. Shared across `formants` and `power_cepstrogram`/`cpps`.
pub fn AnalysisContext::preprocessed(
  self : AnalysisContext,
  target_fs~ : Double,
  pre_emphasis_from~ : Double = 50.0,
  apply_pre_emphasis~ : Bool = true,
) -> (FixedArray[Double], Double) {
  for entry in self.preemphasized {
    if approx_eq(entry.0, target_fs) &&
      entry.2 == apply_pre_emphasis &&
      (!apply_pre_emphasis || approx_eq(entry.1, pre_emphasis_from)) {
      self.hits += 1
      return (entry.4, entry.3)
    }
  }
  let (base, fs) = self.get_resampled(target_fs)
  if !apply_pre_emphasis {
    self.preemphasized.push((target_fs, pre_emphasis_from, false, fs, base))
    return (base, fs)
  }
  self.misses += 1
  let n = base.length()
  let out : FixedArray[Double] = FixedArray::make(n, 0.0)
  if n > 0 {
    out[0] = base[0]
    let alpha = @math.exp(-2.0 * @math.PI * pre_emphasis_from / fs)
    for i in 1..<n {
      out[i] = base[i] - alpha * base[i - 1]
    }
  }
  self.preemphasized.push((target_fs, pre_emphasis_from, true, fs, out))
  (out, fs)
}

///|
/// Cached `To Intensity...`.
pub fn AnalysisContext::intensity(
  self : AnalysisContext,
  min_pitch~ : Double = 100.0,
  time_step~ : Double = 0.0,
  subtract_mean~ : Bool = true,
) -> @types.IntensityTier {
  let eff_dt = if time_step > 0.0 {
    time_step
  } else if min_pitch > 0.0 {
    0.8 / min_pitch
  } else {
    0.0
  }
  let key : IntensityKey = { min_pitch, eff_dt, subtract_mean, }
  for entry in self.intensities {
    if entry.0 == key {
      self.hits += 1
      return entry.1
    }
  }
  self.misses += 1
  let res = intensity_core(
    self.samples,
    buffers?=self.buffers,
    span?=self.span,
    sample_rate=self.sample_rate,
    min_pitch~,
    time_step~,
    subtract_mean~,
  )
  self.intensities.push((key, res))
  res
}

///|
/// Cached `To Pitch (ac)...`.
pub fn AnalysisContext::pitch_ac(
  self : AnalysisContext,
  time_step~ : Double = 0.0,
  pitch_floor~ : Double = 75.0,
  pitch_ceiling~ : Double = 600.0,
  max_candidates~ : Int32 = 15,
  voicing_threshold~ : Double = 0.45,
  silence_threshold~ : Double = 0.03,
  octave_cost~ : Double = 0.01,
  octave_jump_cost~ : Double = 0.35,
  voiced_unvoiced_cost~ : Double = 0.14,
) -> @types.PitchTier {
  let key = pitch_ac_key(
    time_step, pitch_floor, pitch_ceiling, max_candidates, voicing_threshold, silence_threshold,
    octave_cost, octave_jump_cost, voiced_unvoiced_cost,
  )
  for entry in self.pitches {
    if entry.0 == key {
      self.hits += 1
      return entry.1
    }
  }
  self.misses += 1
  let gs = self.get_global_stats()
  let res = pitch_ac_core(
    self.samples,
    buffers?=self.buffers,
    span?=self.span,
    sample_rate=self.sample_rate,
    time_step~,
    pitch_floor~,
    pitch_ceiling~,
    max_candidates~,
    voicing_threshold~,
    silence_threshold~,
    octave_cost~,
    octave_jump_cost~,
    voiced_unvoiced_cost~,
    periods_per_window=3.0,
    use_gaussian=false,
    auto_raise_candidates=true,
    global_stats=gs,
  )
  self.pitches.push((key, res))
  res
}

///|
/// Cached `To Pitch (cc)...`.
pub fn AnalysisContext::pitch_cc(
  self : AnalysisContext,
  time_step~ : Double = 0.0,
  pitch_floor~ : Double = 75.0,
  pitch_ceiling~ : Double = 600.0,
  max_candidates~ : Int32 = 15,
  voicing_threshold~ : Double = 0.45,
  silence_threshold~ : Double = 0.03,
  octave_cost~ : Double = 0.01,
  octave_jump_cost~ : Double = 0.35,
  voiced_unvoiced_cost~ : Double = 0.14,
) -> @types.PitchTier {
  let key = pitch_cc_key(
    time_step, pitch_floor, pitch_ceiling, max_candidates, voicing_threshold, silence_threshold,
    octave_cost, octave_jump_cost, voiced_unvoiced_cost,
  )
  for entry in self.pitches {
    if entry.0 == key {
      self.hits += 1
      return entry.1
    }
  }
  self.misses += 1
  let gs = self.get_global_stats()
  let res = pitch_cc_core(
    self.samples,
    span?=self.span,
    sample_rate=self.sample_rate,
    time_step~,
    pitch_floor~,
    pitch_ceiling~,
    max_candidates~,
    voicing_threshold~,
    silence_threshold~,
    octave_cost~,
    octave_jump_cost~,
    voiced_unvoiced_cost~,
    periods_per_window=1.0,
    auto_raise_candidates=true,
    global_stats=gs,
  )
  self.pitches.push((key, res))
  res
}

///|
/// Cached `To Pitch (filtered ac)...`.
pub fn AnalysisContext::pitch_filtered_ac(
  self : AnalysisContext,
  time_step~ : Double = 0.0,
  pitch_floor~ : Double = 50.0,
  pitch_ceiling~ : Double = 800.0,
  max_candidates~ : Int32 = 15,
  very_accurate~ : Bool = false,
  attenuation_at_top~ : Double = 0.03,
  voicing_threshold~ : Double = 0.50,
  silence_threshold~ : Double = 0.09,
  octave_cost~ : Double = 0.055,
  octave_jump_cost~ : Double = 0.35,
  voiced_unvoiced_cost~ : Double = 0.14,
) -> @types.PitchTier {
  let key = pitch_filtered_ac_key(
    time_step, pitch_floor, pitch_ceiling, max_candidates, very_accurate, attenuation_at_top,
    voicing_threshold, silence_threshold, octave_cost, octave_jump_cost, voiced_unvoiced_cost,
  )
  for entry in self.pitches {
    if entry.0 == key {
      self.hits += 1
      return entry.1
    }
  }
  self.misses += 1
  let res = pitch_filtered_ac(
    self.samples,
    span?=self.span,
    sample_rate=self.sample_rate,
    time_step~,
    pitch_floor~,
    pitch_ceiling~,
    max_candidates~,
    very_accurate~,
    attenuation_at_top~,
    voicing_threshold~,
    silence_threshold~,
    octave_cost~,
    octave_jump_cost~,
    voiced_unvoiced_cost~,
  )
  self.pitches.push((key, res))
  res
}

///|
/// Cached `To Harmonicity (ac)...`.
pub fn AnalysisContext::harmonicity_ac(
  self : AnalysisContext,
  time_step~ : Double = 0.01,
  min_pitch~ : Double = 75.0,
  silence_threshold~ : Double = 0.1,
  periods_per_window~ : Double = 4.5,
) -> @types.HarmonicityTier {
  let empty : Array[Double?] = []
  if self.samples.length() == 0 ||
    self.sample_rate <= 0.0 ||
    min_pitch <= 0.0 ||
    periods_per_window < 2.0 ||
    min_pitch >= 0.5 * self.sample_rate {
    return { t1: 0.0, dt: 0.0, values: empty, }
  }
  let eff_dt = if time_step > 0.0 {
    time_step
  } else {
    periods_per_window / min_pitch / 4.0
  }
  let key : HarmonicityKey = {
    kind: 0,
    eff_dt,
    min_pitch,
    silence_threshold,
    periods_per_window,
  }
  for entry in self.harmonicities {
    if entry.0 == key {
      self.hits += 1
      return entry.1
    }
  }
  self.misses += 1
  let gs = self.get_global_stats()
  let pt = pitch_ac_core(
    self.samples,
    span?=self.span,
    sample_rate=self.sample_rate,
    time_step~,
    pitch_floor=min_pitch,
    pitch_ceiling=0.5 * self.sample_rate,
    max_candidates=15,
    voicing_threshold=0.0,
    silence_threshold~,
    octave_cost=0.0,
    octave_jump_cost=0.0,
    voiced_unvoiced_cost=0.0,
    periods_per_window~,
    use_gaussian=true,
    auto_raise_candidates=false,
    global_stats=gs,
  )
  let res = pitch_to_harmonicity(pt)
  self.harmonicities.push((key, res))
  res
}

///|
/// Cached `To Harmonicity (cc)...`.
pub fn AnalysisContext::harmonicity_cc(
  self : AnalysisContext,
  time_step~ : Double = 0.01,
  min_pitch~ : Double = 75.0,
  silence_threshold~ : Double = 0.1,
  periods_per_window~ : Double = 1.0,
) -> @types.HarmonicityTier {
  let empty : Array[Double?] = []
  if self.samples.length() == 0 ||
    self.sample_rate <= 0.0 ||
    min_pitch <= 0.0 ||
    periods_per_window <= 0.0 ||
    min_pitch >= 0.5 * self.sample_rate {
    return { t1: 0.0, dt: 0.0, values: empty, }
  }
  let eff_dt = if time_step > 0.0 {
    time_step
  } else {
    periods_per_window / min_pitch / 4.0
  }
  let key : HarmonicityKey = {
    kind: 1,
    eff_dt,
    min_pitch,
    silence_threshold,
    periods_per_window,
  }
  for entry in self.harmonicities {
    if entry.0 == key {
      self.hits += 1
      return entry.1
    }
  }
  self.misses += 1
  let gs = self.get_global_stats()
  let pt = pitch_cc_core(
    self.samples,
    very_accurate=true,
    span?=self.span,
    sample_rate=self.sample_rate,
    time_step~,
    pitch_floor=min_pitch,
    pitch_ceiling=0.5 * self.sample_rate,
    max_candidates=15,
    voicing_threshold=0.0,
    silence_threshold~,
    octave_cost=0.0,
    octave_jump_cost=0.0,
    voiced_unvoiced_cost=0.0,
    periods_per_window~,
    auto_raise_candidates=false,
    global_stats=gs,
  )
  let res = pitch_to_harmonicity(pt)
  self.harmonicities.push((key, res))
  res
}

///|
fn AnalysisContext::get_point_process(
  self : AnalysisContext,
  key : PitchKey,
  pt : @types.PitchTier,
) -> @types.PointProcess {
  for entry in self.point_processes {
    if entry.0 == key {
      self.hits += 1
      return entry.1
    }
  }
  self.misses += 1
  let pp = sound_and_pitch_to_point_process_cc(
    self.samples,
    sample_rate=self.sample_rate,
    pitch=pt,
  )
  self.point_processes.push((key, pp))
  pp
}

///|
/// Cached Praat-style Voice Report. Automatically reuses cached `PitchTier`,
/// `HarmonicityTier`, and `PointProcess` — and populates those caches so
/// subsequent `pitch_ac`/`pitch_filtered_ac`/`harmonicity_ac`/`resynthesize_psola`
/// calls also hit the cache.
pub fn AnalysisContext::voice_report(
  self : AnalysisContext,
  totals? : @types.VoiceTotals,
  tmin~ : Double = 0.0,
  tmax~ : Double = 0.0,
  pitch_floor~ : Double = 75.0,
  pitch_ceiling~ : Double = 600.0,
  max_period_factor~ : Double = 1.3,
  max_amplitude_factor~ : Double = 1.6,
  use_filtered_ac~ : Bool = false,
) -> @types.VoiceReport {
  let (pt_key, pt) = if use_filtered_ac {
    let k = pitch_filtered_ac_key(
      0.0, pitch_floor, pitch_ceiling, 15, false, 0.03, 0.50, 0.09, 0.055, 0.35,
      0.14,
    )
    let p = self.pitch_filtered_ac(pitch_floor~, pitch_ceiling~)
    (k, p)
  } else {
    let k = pitch_ac_key(
      0.0, pitch_floor, pitch_ceiling, 15, 0.45, 0.03, 0.01, 0.35, 0.14,
    )
    let p = self.pitch_ac(pitch_floor~, pitch_ceiling~)
    (k, p)
  }
  let pp = self.get_point_process(pt_key, pt)
  let hnr = self.harmonicity_ac(min_pitch=pitch_floor)
  voice_report(
    self.samples,
    sample_rate=self.sample_rate,
    tmin~,
    tmax~,
    pitch_floor~,
    pitch_ceiling~,
    max_period_factor~,
    max_amplitude_factor~,
    use_filtered_ac~,
    pitch=pt,
    harmonicity=hnr,
    totals?,
    pulses=pp,
  )
}

///|
/// Cached `To Formant (burg)...`. Shares the resampled + pre-emphasized signal
/// with `power_cepstrogram`/`cpps` and caches the raw `FormantTier` for
/// subsequent `track_formants` or `analyze_segments` calls.
pub fn AnalysisContext::formants(
  self : AnalysisContext,
  time_step~ : Double = 0.0,
  max_num_formants~ : Int32 = 5,
  max_formant_freq~ : Double = 5500.0,
  window_length~ : Double = 0.025,
  pre_emphasis_from~ : Double = 50.0,
) -> @types.FormantTier {
  if self.samples.length() == 0 ||
    self.sample_rate <= 0.0 ||
    max_num_formants < 1 ||
    max_formant_freq <= 0.0 ||
    window_length <= 0.0 {
    return { t1: 0.0, dt: 0.0, frames: [], }
  }
  let eff_dt = if time_step > 0.0 { time_step } else { 0.25 * window_length }
  let key : FormantKey = {
    eff_dt,
    max_num_formants,
    max_formant_freq,
    window_length,
    pre_emphasis_from,
  }
  for entry in self.raw_formants {
    if entry.0 == key {
      self.hits += 1
      return entry.1
    }
  }
  self.misses += 1
  let target_fs = 2.0 * max_formant_freq
  let (data, fs) = self.preprocessed(
    target_fs~,
    pre_emphasis_from~,
    apply_pre_emphasis=true,
  )
  let res = formants_core(
    data,
    buffers?=self.buffers,
    input_duration?=self.input_duration(fs),
    span?=self.resampled_span(fs),
    fs~,
    time_step~,
    max_num_formants~,
    window_length~,
  )
  self.raw_formants.push((key, res))
  res
}

///|
/// Cached `To PowerCepstrogram...`. Shares the resampled + pre-emphasized
/// signal with `formants` when both target the same sampling rate and
/// pre-emphasis frequency.
pub fn AnalysisContext::power_cepstrogram(
  self : AnalysisContext,
  pitch_floor~ : Double = 60.0,
  time_step~ : Double = 0.002,
  maximum_frequency~ : Double = 5000.0,
  pre_emphasis_from~ : Double = 50.0,
) -> @types.PowerCepstrogram {
  if self.samples.length() == 0 ||
    self.sample_rate <= 0.0 ||
    pitch_floor <= 0.0 ||
    time_step <= 0.0 ||
    maximum_frequency <= 0.0 {
    return empty_power_cepstrogram()
  }
  let key : CepstrogramKey = {
    pitch_floor,
    time_step,
    maximum_frequency,
    pre_emphasis_from,
  }
  for entry in self.cepstrograms {
    if entry.0 == key {
      self.hits += 1
      return entry.1
    }
  }
  self.misses += 1
  let target_fs = 2.0 * maximum_frequency
  let (data, fs) = self.preprocessed(
    target_fs~,
    pre_emphasis_from~,
    apply_pre_emphasis=pre_emphasis_from > 0.0,
  )
  let res = power_cepstrogram_from_preprocessed(
    data,
    input_duration?=self.input_duration(fs),
    span?=self.resampled_span(fs),
    fs~,
    pitch_floor~,
    time_step~,
  )
  self.cepstrograms.push((key, res))
  res
}

///|
/// Cached `To Spectrogram...`.
pub fn AnalysisContext::spectrogram(
  self : AnalysisContext,
  window_length~ : Double = 0.005,
  maximum_frequency~ : Double = 5000.0,
  time_step~ : Double = 0.002,
  frequency_step~ : Double = 20.0,
) -> @types.Spectrogram {
  let key : SpectrogramKey = {
    window_length,
    maximum_frequency,
    time_step,
    frequency_step,
  }
  for entry in self.spectrograms {
    if entry.0 == key {
      self.hits += 1
      return entry.1
    }
  }
  self.misses += 1
  let res = spectrogram(
    self.samples,
    span?=self.span,
    sample_rate=self.sample_rate,
    window_length~,
    maximum_frequency~,
    time_step~,
    frequency_step~,
  )
  self.spectrograms.push((key, res))
  res
}

///|
/// Cached `To MelSpectrogram...`. Automatically shared with `mfcc` and
/// `mel_and_bark_spectrogram`.
pub fn AnalysisContext::mel_spectrogram(
  self : AnalysisContext,
  window_length~ : Double = 0.015,
  time_step~ : Double = 0.005,
  position_of_first_filter~ : Double = 100.0,
  distance_between_filters~ : Double = 100.0,
  maximum_frequency~ : Double = 0.0,
) -> @types.FilterBankMatrix {
  let key : FilterBankKey = {
    window_length,
    time_step,
    position_of_first_filter,
    distance_between_filters,
    maximum_frequency,
  }
  for entry in self.mel_spectrograms {
    if entry.0 == key {
      self.hits += 1
      return entry.1
    }
  }
  self.misses += 1
  let res = mel_spectrogram(
    self.samples,
    span?=self.span,
    sample_rate=self.sample_rate,
    window_length~,
    time_step~,
    position_of_first_filter~,
    distance_between_filters~,
    maximum_frequency~,
  )
  self.mel_spectrograms.push((key, res))
  res
}

///|
/// Cached `To BarkSpectrogram...`.
pub fn AnalysisContext::bark_spectrogram(
  self : AnalysisContext,
  window_length~ : Double = 0.015,
  time_step~ : Double = 0.005,
  position_of_first_filter~ : Double = 1.0,
  distance_between_filters~ : Double = 1.0,
  maximum_frequency~ : Double = 0.0,
) -> @types.FilterBankMatrix {
  let key : FilterBankKey = {
    window_length,
    time_step,
    position_of_first_filter,
    distance_between_filters,
    maximum_frequency,
  }
  for entry in self.bark_spectrograms {
    if entry.0 == key {
      self.hits += 1
      return entry.1
    }
  }
  self.misses += 1
  let res = bark_spectrogram(
    self.samples,
    span?=self.span,
    sample_rate=self.sample_rate,
    window_length~,
    time_step~,
    position_of_first_filter~,
    distance_between_filters~,
    maximum_frequency~,
  )
  self.bark_spectrograms.push((key, res))
  res
}

///|
/// Compute and cache both `MelSpectrogram` and `BarkSpectrogram` in a single
/// STFT pass when neither is cached yet. Subsequent calls to `mel_spectrogram`,
/// `bark_spectrogram`, or `mfcc` with matching parameters hit the cache.
pub fn AnalysisContext::mel_and_bark_spectrogram(
  self : AnalysisContext,
  window_length~ : Double = 0.015,
  time_step~ : Double = 0.005,
  mel_first_filter~ : Double = 100.0,
  mel_distance~ : Double = 100.0,
  mel_max_freq~ : Double = 0.0,
  bark_first_filter~ : Double = 1.0,
  bark_distance~ : Double = 1.0,
  bark_max_freq~ : Double = 0.0,
) -> (@types.FilterBankMatrix, @types.FilterBankMatrix) {
  let mel_key : FilterBankKey = {
    window_length,
    time_step,
    position_of_first_filter: mel_first_filter,
    distance_between_filters: mel_distance,
    maximum_frequency: mel_max_freq,
  }
  let bark_key : FilterBankKey = {
    window_length,
    time_step,
    position_of_first_filter: bark_first_filter,
    distance_between_filters: bark_distance,
    maximum_frequency: bark_max_freq,
  }
  let mut mel_hit : @types.FilterBankMatrix? = None
  for entry in self.mel_spectrograms {
    if entry.0 == mel_key {
      mel_hit = Some(entry.1)
      break
    }
  }
  let mut bark_hit : @types.FilterBankMatrix? = None
  for entry in self.bark_spectrograms {
    if entry.0 == bark_key {
      bark_hit = Some(entry.1)
      break
    }
  }
  match (mel_hit, bark_hit) {
    (Some(m), Some(b)) => {
      self.hits += 2
      (m, b)
    }
    (Some(m), None) => {
      self.hits += 1
      let b = self.bark_spectrogram(
        window_length~,
        time_step~,
        position_of_first_filter=bark_first_filter,
        distance_between_filters=bark_distance,
        maximum_frequency=bark_max_freq,
      )
      (m, b)
    }
    (None, Some(b)) => {
      self.hits += 1
      let m = self.mel_spectrogram(
        window_length~,
        time_step~,
        position_of_first_filter=mel_first_filter,
        distance_between_filters=mel_distance,
        maximum_frequency=mel_max_freq,
      )
      (m, b)
    }
    (None, None) => {
      self.misses += 1
      let (m, b) = mel_and_bark_spectrogram(
        self.samples,
        span?=self.span,
        sample_rate=self.sample_rate,
        window_length~,
        time_step~,
        mel_first_filter~,
        mel_distance~,
        mel_max_freq~,
        bark_first_filter~,
        bark_distance~,
        bark_max_freq~,
      )
      self.mel_spectrograms.push((mel_key, m))
      self.bark_spectrograms.push((bark_key, b))
      (m, b)
    }
  }
}

///|
/// Cached `To MFCC...`. Reuses the cached `MelSpectrogram` directly (only
/// running the DCT-II step) and populates the `MelSpectrogram` cache if empty.
pub fn AnalysisContext::mfcc(
  self : AnalysisContext,
  number_of_coefficients~ : Int32 = 12,
  window_length~ : Double = 0.015,
  time_step~ : Double = 0.005,
  position_of_first_filter~ : Double = 100.0,
  distance_between_filters~ : Double = 100.0,
  maximum_frequency~ : Double = 0.0,
) -> @types.Mfcc {
  let mel_spec = self.mel_spectrogram(
    window_length~,
    time_step~,
    position_of_first_filter~,
    distance_between_filters~,
    maximum_frequency~,
  )
  mel_spectrogram_to_mfcc(
    mel_spec,
    number_of_coefficients~,
    maximum_mel=mel_ceiling(self.sample_rate, maximum_frequency),
  )
}

///|
/// Cached `To Ltas...` sharing the full-signal power spectrum with
/// `center_of_gravity`.
pub fn AnalysisContext::ltas(
  self : AnalysisContext,
  bandwidth~ : Double = 100.0,
) -> @types.Ltas {
  let nx = self.samples.length()
  if nx == 0 || self.sample_rate <= 0.0 || bandwidth <= 0.0 {
    return empty_ltas()
  }
  let (nfft, mag2) = self.get_full_power_spectrum()
  ltas_from_power_spectrum(
    mag2,
    nfft~,
    nx~,
    sample_rate=self.sample_rate,
    bandwidth~,
  )
}

///|
/// Cached `Spectrum: Get centre of gravity...` sharing the full-signal power
/// spectrum with `ltas`.
pub fn AnalysisContext::center_of_gravity(
  self : AnalysisContext,
  power~ : Double = 2.0,
  fmin~ : Double = 0.0,
  fmax~ : Double = 0.0,
) -> Double? {
  self.centroid_with_weight(power~, fmin~, fmax~).0
}

///|
/// Return the spectral centroid and its integrated weight for chunk merging.
pub fn AnalysisContext::centroid_with_weight(
  self : AnalysisContext,
  power~ : Double = 2.0,
  fmin~ : Double = 0.0,
  fmax~ : Double = 0.0,
) -> (Double?, Double) {
  if self.samples.length() == 0 || self.sample_rate <= 0.0 || power <= 0.0 {
    return (None, 0.0)
  }
  let (nfft, mag2) = self.get_full_power_spectrum()
  centroid_from_power_spectrum(
    mag2,
    nfft~,
    sample_rate=self.sample_rate,
    power~,
    fmin~,
    fmax~,
  )
}

///|
/// Cached TD-PSOLA resynthesis reusing cached `PitchTier` and `PointProcess`.
pub fn AnalysisContext::resynthesize_psola(
  self : AnalysisContext,
  pitch_points~ : ArrayView[@types.PitchPoint] = [],
  duration_points~ : ArrayView[@types.DurationPoint] = [],
  pitch_scale~ : Double = 1.0,
  pitch_shift_semitones~ : Double = 0.0,
  duration_factor~ : Double = 1.0,
  pitch_floor~ : Double = 75.0,
  pitch_ceiling~ : Double = 600.0,
) -> FixedArray[Double] {
  if self.samples.length() == 0 || self.sample_rate <= 0.0 {
    return FixedArray::make(0, 0.0)
  }
  let pt_key = pitch_ac_key(
    0.0, pitch_floor, pitch_ceiling, 15, 0.45, 0.03, 0.01, 0.35, 0.14,
  )
  let pt = self.pitch_ac(pitch_floor~, pitch_ceiling~)
  let pp = self.get_point_process(pt_key, pt)
  resynthesize_psola(
    self.samples,
    sample_rate=self.sample_rate,
    pitch_points~,
    duration_points~,
    pitch_scale~,
    pitch_shift_semitones~,
    duration_factor~,
    pitch_floor~,
    pitch_ceiling~,
    pitch=pt,
    pulses=pp,
  )
}

///|
/// Cached TextGrid segment summary reusing cached `IntensityTier`, `PitchTier`,
/// and `FormantTier`.
pub fn AnalysisContext::analyze_segments(
  self : AnalysisContext,
  tg : @types.TextGrid,
  tier_name? : String,
  trajectory_points~ : ArrayView[Double] = [0.2, 0.5, 0.8],
  skip_empty~ : Bool = true,
  energy_intensity~ : Bool = true,
  min_pitch~ : Double = 100.0,
  pitch_floor~ : Double = 75.0,
  pitch_ceiling~ : Double = 600.0,
  max_num_formants~ : Int32 = 5,
  max_formant_freq~ : Double = 5500.0,
  use_formant_tracking~ : Bool = false,
) -> Array[@types.SegmentSummary] {
  let it = self.intensity(min_pitch~)
  let pt = self.pitch_ac(pitch_floor~, pitch_ceiling~)
  let raw_ft = self.formants(max_num_formants~, max_formant_freq~)
  let ft = if use_formant_tracking {
    let nt = if max_num_formants < 3 { max_num_formants } else { 3 }
    track_formants(raw_ft, num_tracks=nt)
  } else {
    raw_ft
  }
  summarize_textgrid(
    tg,
    pitch=pt,
    formants=ft,
    intensity=it,
    tier_name?,
    trajectory_points~,
    skip_empty~,
    energy_intensity~,
  )
}
