// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

///|
#export_name("analyze_spectrum")
pub fn analyze_spectrum(fs : Double, cepstrum : Int32) -> Double {
  let s = @ngan.spectrum(state.samples, sample_rate=fs)
  if cepstrum != 0 {
    let c = @ngan.spectrum_to_cepstrum(s)
    state.out_matrix = c.values
    c.dq
  } else {
    let n = s.real.length()
    state.out_matrix = FixedArray::makei(2 * n, i => {
      if i < n {
        s.real[i]
      } else {
        s.imaginary[i - n]
      }
    })
    s.df
  }
}

///|
#export_name("analyze_lpc")
pub fn analyze_lpc(
  fs : Double,
  order : Int32,
  window : Double,
  dt : Double,
  pre : Double,
) -> Unit {
  let lpc = @ngan.lpc_burg(
    state.samples,
    sample_rate=fs,
    order~,
    window_length=window,
    time_step=dt,
    pre_emphasis_from=pre,
  )
  let stride = order + 2
  let data = FixedArray::make(lpc.frames.length() * stride, 0.0)
  for i, frame in lpc.frames {
    let offset = i * stride
    data[offset] = frame.time
    data[offset + 1] = frame.gain
    for j, a in frame.coefficients {
      data[offset + 2 + j] = a
    }
  }
  state.out_matrix = data
}

///|
#export_name("analyze_formant_path_json")
pub fn analyze_formant_path_json(
  fs : Double,
  middle : Double,
  steps : Int32,
  step : Double,
  dt : Double,
  window : Double,
  number : Int32,
  pre : Double,
  find : Int32,
  tracks : Int32,
  q : Double,
  frequency : Double,
  ceiling : Double,
  stress_weight : Double,
  stress_window : Double,
  stress_power : Double,
  intensity_step_db : Double,
  coefficients : String,
  praat_path : Int32,
) -> String {
  let terms = parse_samples(coefficients)
  guard @ngan.formant_path(
      state.samples,
      sample_rate=fs,
      middle_ceiling=middle,
      steps~,
      step_size=step,
      time_step=dt,
      window_length=window,
      max_num_formants=number,
      pre_emphasis_from=pre,
      find_path=find != 0,
      tracks~,
      q_weight=q,
      frequency_weight=frequency,
      ceiling_weight=ceiling,
      stress_weight~,
      stress_window~,
      stress_power~,
      intensity_step_db~,
      coefficients?=if terms.length() == 0 {
        None
      } else {
        Some(FixedArray::makei(terms.length(), i => terms[i].to_int()))
      },
      praat_path=praat_path != 0,
    )
    is Some(p) else {
    return "null"
  }
  // Candidate-major layout. Only indices and counts need integer storage.
  let n = p.path.length()
  let counts = FixedArray::make(n * (p.candidates.length() + 1), 0)
  for t, index in p.path {
    counts[t] = index
  }
  let mut size = n * p.candidates.length() * 2
  for i, candidate in p.candidates {
    for j, fr in candidate.frames {
      counts[n * (i + 1) + j] = fr.formants.length()
      size += 2 * fr.formants.length()
    }
  }
  let data = FixedArray::make(size, 0.0)
  let mut pos = 0
  for i, candidate in p.candidates {
    for j, fr in candidate.frames {
      data[pos] = p.stress[i][j].unwrap_or(nan_val)
      data[pos + 1] = p.intensity_weights[i][j]
      pos += 2
      for peak in fr.formants {
        data[pos] = peak.frequency
        data[pos + 1] = peak.bandwidth
        pos += 2
      }
    }
  }
  state.out_matrix = data
  state.out_i32 = counts
  ToJson::to_json((p.selected.t1, n, p.ceilings)).stringify()
}

///|
#export_name("detect_silences_json")
pub fn detect_silences_json(
  fs : Double,
  floor : Double,
  dt : Double,
  threshold : Double,
  silence : Double,
  sounding : Double,
  silent_label : String,
  sounding_label : String,
) -> String {
  let grid = @ngan.detect_silences(
    state.samples,
    cache=state.silence_cache,
    sample_rate=fs,
    pitch_floor=floor,
    time_step=dt,
    threshold_db=threshold,
    min_silence=silence,
    min_sounding=sounding,
    silent_label~,
    sounding_label~,
  )
  let intervals = grid.interval_tiers()[0].intervals.map(x => {
    (x.xmin, x.xmax, x.text)
  })
  ToJson::to_json((@ngan.to_textgrid_string(grid), intervals)).stringify()
}

///|
#export_name("detect_speech_activity_json")
pub fn detect_speech_activity_json(
  fs : Double,
  dt : Double,
  long : Double,
  short : Double,
  low : Double,
  high : Double,
  flatness : Double,
  threshold : Double,
  silence : Double,
  sounding : Double,
  silent_label : String,
  sounding_label : String,
  adaptive : Int32,
) -> String {
  let grid = @ngan.detect_speech_activity(
    state.samples,
    sample_rate=fs,
    time_step=dt,
    long_window=long,
    short_window=short,
    min_frequency=low,
    max_frequency=high,
    flatness_threshold=flatness,
    threshold_db=threshold,
    min_silence=silence,
    min_sounding=sounding,
    silent_label~,
    sounding_label~,
    adaptive=adaptive != 0,
  )
  let tiers = grid
    .interval_tiers()
    .map(t => (t.name, t.intervals.map(x => (x.xmin, x.xmax, x.text))))
  ToJson::to_json((@ngan.to_textgrid_string(grid), tiers)).stringify()
}

///|
#export_name("change_gender")
pub fn change_gender(
  fs : Double,
  floor : Double,
  ceiling : Double,
  ratio : Double,
  median : Double,
  range : Double,
  duration : Double,
  seed : Double,
) -> Int32 {
  let seed_u64 = if seed >= 0.0 {
    seed.to_int64().reinterpret_as_uint64()
  } else {
    5489UL
  }
  guard @ngan.change_gender(
      state.samples,
      sample_rate=fs,
      pitch_floor=floor,
      pitch_ceiling=ceiling,
      formant_shift_ratio=ratio,
      pitch_median=median,
      pitch_range_factor=range,
      duration_factor=duration,
      seed=seed_u64,
    )
    is Some(out) else {
    return -1
  }
  state.out_samples = out
  out.length()
}

///|
#export_name("analyze_tone_meta_json")
pub fn analyze_tone_meta_json(
  fs : Double,
  floor : Double,
  ceiling : Double,
  dt : Double,
  low : Double,
  high : Double,
  start : Double,
  end : Double,
  count : Int32,
) -> String {
  let pitch = get_context(fs).pitch_ac(
    pitch_floor=floor,
    pitch_ceiling=ceiling,
    time_step=dt,
  )
  let tone = @ngan.tone_contour(
    pitch,
    low_hz?=if low > 0.0 { Some(low) } else { None },
    high_hz?=if high > 0.0 { Some(high) } else { None },
    start?=if start >= 0.0 { Some(start) } else { None },
    end?=if end >= 0.0 { Some(end) } else { None },
    count~,
  )
  // Keep explicit missing values for unvoiced frames across the ABI.
  let data = FixedArray::make(tone.points.length() * 6, nan_val)
  for i, p in tone.points {
    data[6 * i] = p.time
    data[6 * i + 1] = p.frequency.unwrap_or(nan_val)
    data[6 * i + 2] = p.semitones.unwrap_or(nan_val)
    data[6 * i + 3] = p.z.unwrap_or(nan_val)
    data[6 * i + 4] = p.normalized.unwrap_or(nan_val)
    if p.level is Some(level) {
      data[6 * i + 5] = level.to_double()
    }
  }
  state.out_matrix = data
  "[\{fmt_opt_double(tone.low)},\{fmt_opt_double(tone.high)},\{fmt_opt_double(tone.reference)}]"
}

///|
/// Feature uploads must leave the current recording and its pitch cache intact.
let dtw_inputs : FixedArray[FixedArray[Double]] = [[], []]

///|
#export_name("alloc_dtw")
pub fn alloc_dtw(a : Int32, b : Int32) -> Unit {
  dtw_inputs[0] = FixedArray::make(a.max(0), 0.0)
  dtw_inputs[1] = FixedArray::make(b.max(0), 0.0)
}

///|
#export_name("copy_dtw_f64_from_staging")
pub fn copy_dtw_f64_from_staging(
  side : Int32,
  offset : Int32,
  count : Int32,
) -> Int32 {
  if side < 0 || side > 1 {
    return 0
  }
  read_staged_f64(dtw_inputs[side], offset, count)
}

///|
#export_name("set_dtw_value")
pub fn set_dtw_value(side : Int32, index : Int32, value : Double) -> Unit {
  if side >= 0 && side < 2 && index >= 0 && index < dtw_inputs[side].length() {
    dtw_inputs[side][index] = value
  }
}

///|
#export_name("align_dtw")
pub fn align_dtw(
  dimensions : Int32,
  radius : Int32,
  max_cells : Int32,
) -> Double {
  let a = dtw_inputs[0]
  let b = dtw_inputs[1]
  dtw_inputs[0] = []
  dtw_inputs[1] = []
  guard @ngan.dtw(
      a,
      b,
      dimensions~,
      radius?=if radius < 0 { None } else { Some(radius) },
      max_cells~,
    )
    is Some(result) else {
    return nan_val
  }
  let path = FixedArray::make(result.path.length() * 2, 0)
  for i, p in result.path {
    path[2 * i] = p.0
    path[2 * i + 1] = p.1
  }
  state.out_i32 = path
  result.cost
}
