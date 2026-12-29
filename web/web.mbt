// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

// WebAssembly GC boundary for both the legacy CSV browser demo and the
// TypeScript SDK / AudioWorklet real-time streaming ring buffer.

///|
priv struct WasmState {
  mut samples : FixedArray[Double]
  mut cache : @ngan.AnalysisContext?
  mut silence_cache : @ngan.SilenceCache
  mut out_samples : FixedArray[Double]
  mut out_matrix : FixedArray[Double]
  mut out_i32 : FixedArray[Int32]
  mut staging_ptr : Int32
  mut staging_bytes : Int32
  mut ring : FixedArray[Double]
  mut frame : (FixedArray[Double], @ngan.AnalysisContext)?
  mut ring_head : Int32
  mut ring_count : Int32
  mut ring_total : Int32
}

///|
let state : WasmState = {
  samples: FixedArray::make(0, 0.0),
  cache: None,
  silence_cache: @ngan.SilenceCache::new(),
  out_samples: FixedArray::make(0, 0.0),
  out_matrix: FixedArray::make(0, 0.0),
  out_i32: FixedArray::make(0, 0),
  staging_ptr: -1,
  staging_bytes: 0,
  ring: FixedArray::make(0, 0.0),
  frame: None,
  ring_head: 0,
  ring_count: 0,
  ring_total: 0,
}

///|
let nan_val : Double = 0.0 / 0.0

///|
fn get_context(fs : Double) -> @ngan.AnalysisContext {
  match state.cache {
    Some(ctx) => if ctx.sample_rate() == fs { return ctx }
    None => ()
  }
  let ctx = @ngan.AnalysisContext::new(state.samples, sample_rate=fs)
  state.cache = Some(ctx)
  ctx
}

///|
/// Clear any cached intermediate results held for the active sample buffer.
#export_name("clear_analysis_cache")
pub fn clear_analysis_cache() -> Unit {
  state.silence_cache = @ngan.SilenceCache::new()
  state.cache = None
}

///|
/// Prepare a recording-wide FFT cutoff once before the SDK splits the samples.
#export_name("resample_for_chunks")
pub fn resample_for_chunks(fs : Double, target_fs : Double) -> Unit {
  let (data, _) = get_context(fs).preprocessed(
    target_fs~,
    apply_pre_emphasis=false,
  )
  state.out_matrix = data
}

///|
/// Bind the active samples to the full recording grid for overlap-save analysis.
/// The next sample upload invalidates this context as usual.
#export_name("begin_chunk")
pub fn begin_chunk(fs : Double, offset : Double, duration : Double) -> Unit {
  state.cache = Some(
    @ngan.AnalysisContext::new(state.samples, sample_rate=fs, span={
      offset,
      duration,
    }),
  )
}

///|
/// Bind a slice of a globally resampled recording, retaining its original
/// duration for the centred first sample even at exact rate ratios.
#export_name("begin_resampled_chunk")
pub fn begin_resampled_chunk(
  fs : Double,
  offset : Double,
  duration : Double,
) -> Unit {
  state.cache = Some(
    @ngan.AnalysisContext::new(
      state.samples,
      sample_rate=fs,
      span={ offset, duration, },
      already_resampled=true,
    ),
  )
}

///|
/// Return the number of cached intermediate hits on the active sample buffer.
#export_name("analysis_cache_hits")
pub fn analysis_cache_hits() -> Int32 {
  match state.cache {
    Some(ctx) => ctx.cache_hits()
    None => 0
  }
}

///|
/// Return the number of cached intermediate misses on the active sample buffer.
#export_name("analysis_cache_misses")
pub fn analysis_cache_misses() -> Int32 {
  match state.cache {
    Some(ctx) => ctx.cache_misses()
    None => 0
  }
}

///|
fn fmt_num(x : Double) -> String {
  if x.is_nan() || x.is_inf() {
    "null"
  } else {
    "\{x}"
  }
}

///|
fn fmt_opt_double(v : Double?) -> String {
  match v {
    Some(x) => fmt_num(x)
    None => "null"
  }
}

///|
fn push_json_string(sb : StringBuilder, s : String) -> Unit {
  sb.write_char('"')
  for c in s {
    match c {
      '"' => sb.write_string("\\\"")
      '\\' => sb.write_string("\\\\")
      '\n' => sb.write_string("\\n")
      '\r' => sb.write_string("\\r")
      '\t' => sb.write_string("\\t")
      _ => {
        let code = c.to_int()
        if code < 0x20 {
          sb.write_string("\\u00")
          let hi = (code >> 4) & 0xF
          let lo = code & 0xF
          let hex = "0123456789abcdef"
          sb.write_char(hex[hi].to_int().unsafe_to_char())
          sb.write_char(hex[lo].to_int().unsafe_to_char())
        } else {
          sb.write_char(c)
        }
      }
    }
  }
  sb.write_char('"')
}

///|
fn write_formant_frames_json(
  sb : StringBuilder,
  frames : Array[@ngan.FormantFrame],
) -> Unit {
  sb <+ "["
  for i, frame in frames {
    if i > 0 {
      sb <+ ", "
    }
    sb <+ "{\"time\": \{fmt_num(frame.time)}, \"formants\": ["
    for j, v in frame.formants {
      if j > 0 {
        sb <+ ", "
      }
      sb <+
        "{\"frequency\": \{fmt_num(v.frequency)}, \"bandwidth\": \{fmt_num(v.bandwidth)}}"
    }
    sb <+ "]}"
  }
  sb <+ "]"
}

///|
/// Allocate the active WASM sample buffer to `len` samples (initialized to
/// 0.0) and return the allocated length.
#export_name("alloc_samples")
pub fn alloc_samples(len : Int32) -> Int32 {
  let n = if len > 0 { len } else { 0 }
  state.samples = FixedArray::make(n, 0.0)
  state.cache = None
  state.samples.length()
}

///|
/// Write a single PCM sample into the active sample buffer at `index`.
#export_name("set_sample")
pub fn set_sample(index : Int32, value : Double) -> Unit {
  if index >= 0 && index < state.samples.length() {
    state.samples[index] = value
    if state.cache is Some(_) {
      state.cache = None
    }
  }
}

///|
/// Read a single PCM sample from the active sample buffer at `index`.
#export_name("get_sample")
pub fn get_sample(index : Int32) -> Double {
  if index >= 0 && index < state.samples.length() {
    state.samples[index]
  } else {
    0.0
  }
}

///|
/// Return the length of the active sample buffer.
#export_name("samples_len")
pub fn samples_len() -> Int32 {
  state.samples.length()
}

///|
/// Return the length of the synthesized output sample buffer (`out_samples`).
#export_name("out_samples_len")
pub fn out_samples_len() -> Int32 {
  state.out_samples.length()
}

///|
/// Read a single synthesized PCM sample from `state.out_samples` at `index`.
#export_name("get_out_sample")
pub fn get_out_sample(index : Int32) -> Double {
  if index >= 0 && index < state.out_samples.length() {
    state.out_samples[index]
  } else {
    0.0
  }
}

///|
/// Return the length of the active matrix readout buffer (`state.out_matrix`).
#export_name("out_matrix_len")
pub fn out_matrix_len() -> Int32 {
  state.out_matrix.length()
}

///|
/// Read a single value from `state.out_matrix` at `index`.
#export_name("get_out_matrix")
pub fn get_out_matrix(index : Int32) -> Double {
  if index >= 0 && index < state.out_matrix.length() {
    state.out_matrix[index]
  } else {
    0.0
  }
}

///|
/// Return the length of the active integer readout buffer (`state.out_i32`).
#export_name("out_i32_len")
pub fn out_i32_len() -> Int32 {
  state.out_i32.length()
}

///|
/// Read a single integer value from `state.out_i32` at `index`.
#export_name("get_out_i32")
pub fn get_out_i32(index : Int32) -> Int32 {
  if index >= 0 && index < state.out_i32.length() {
    state.out_i32[index]
  } else {
    0
  }
}

///|
/// Lazily allocate a dedicated 256 KB linear-memory staging buffer above
/// page 0 via `memory.grow(4)` and return its byte offset (or `-1` if linear
/// memory is unavailable).
#export_name("staging_init")
pub fn staging_init() -> Int32 {
  if state.staging_ptr >= 0 {
    return state.staging_ptr
  }
  let pages = 4
  let prev = mem_grow_pages(pages)
  if prev < 0 {
    return -1
  }
  state.staging_ptr = prev * 65536
  state.staging_bytes = pages * 65536
  state.staging_ptr
}

///|
/// Return the capacity (in bytes) of the allocated linear-memory staging buffer.
#export_name("staging_byte_len")
pub fn staging_byte_len() -> Int32 {
  state.staging_bytes
}

///|
/// Copy `count` little-endian `f64` samples from the linear-memory staging
/// buffer into `state.samples[dst_offset..]` in a single WASM loop.
#export_name("copy_samples_f64_from_staging")
pub fn copy_samples_f64_from_staging(
  dst_offset : Int32,
  count : Int32,
) -> Int32 {
  let n = read_staged_f64(state.samples, dst_offset, count)
  if n > 0 {
    state.cache = None
  }
  n
}

///|
fn read_staged_f64(
  dest : FixedArray[Double],
  dst_offset : Int32,
  count : Int32,
) -> Int32 {
  if state.staging_ptr < 0 || count <= 0 || dst_offset < 0 {
    return 0
  }
  let max_stage = state.staging_bytes / 8
  let avail = dest.length() - dst_offset
  if avail <= 0 {
    return 0
  }
  let mut n = count
  if n > max_stage {
    n = max_stage
  }
  if n > avail {
    n = avail
  }
  let base = state.staging_ptr
  for i in 0..<n {
    dest[dst_offset + i] = mem_load_f64(base + i * 8)
  }
  n
}

///|
/// Copy and promote `count` little-endian `f32` samples from the linear-memory
/// staging buffer into `state.samples[dst_offset..]` in a single WASM loop.
#export_name("copy_samples_f32_from_staging")
pub fn copy_samples_f32_from_staging(
  dst_offset : Int32,
  count : Int32,
) -> Int32 {
  if state.staging_ptr < 0 || count <= 0 || dst_offset < 0 {
    return 0
  }
  let max_stage = state.staging_bytes / 4
  let avail = state.samples.length() - dst_offset
  if avail <= 0 {
    return 0
  }
  let mut n = count
  if n > max_stage {
    n = max_stage
  }
  if n > avail {
    n = avail
  }
  let base = state.staging_ptr
  for i in 0..<n {
    state.samples[dst_offset + i] = mem_load_f32(base + i * 4)
  }
  state.cache = None
  n
}

///|
/// Push `count` `f64` samples from the linear-memory staging buffer into the
/// streaming ring buffer in a single WASM call.
#export_name("ring_push_f64_from_staging")
pub fn ring_push_f64_from_staging(count : Int32) -> Int32 {
  let cap = state.ring.length()
  if state.staging_ptr < 0 || cap <= 0 || count <= 0 {
    return 0
  }
  let max_stage = state.staging_bytes / 8
  let n = if count < max_stage { count } else { max_stage }
  let base = state.staging_ptr
  let mut head = state.ring_head
  for i in 0..<n {
    state.ring[head] = mem_load_f64(base + i * 8)
    head += 1
    if head == cap {
      head = 0
    }
  }
  state.ring_head = head
  let next_count = state.ring_count + n
  state.ring_count = if next_count < cap { next_count } else { cap }
  state.ring_total += n
  n
}

///|
/// Push `count` `f32` samples from the linear-memory staging buffer into the
/// streaming ring buffer in a single WASM call.
#export_name("ring_push_f32_from_staging")
pub fn ring_push_f32_from_staging(count : Int32) -> Int32 {
  let cap = state.ring.length()
  if state.staging_ptr < 0 || cap <= 0 || count <= 0 {
    return 0
  }
  let max_stage = state.staging_bytes / 4
  let n = if count < max_stage { count } else { max_stage }
  let base = state.staging_ptr
  let mut head = state.ring_head
  for i in 0..<n {
    state.ring[head] = mem_load_f32(base + i * 4)
    head += 1
    if head == cap {
      head = 0
    }
  }
  state.ring_head = head
  let next_count = state.ring_count + n
  state.ring_count = if next_count < cap { next_count } else { cap }
  state.ring_total += n
  n
}

///|
/// Copy `count` doubles from `state.out_matrix[src_offset..]` into the
/// linear-memory staging buffer in a single WASM call.
#export_name("copy_out_matrix_f64_to_staging")
pub fn copy_out_matrix_f64_to_staging(
  src_offset : Int32,
  count : Int32,
) -> Int32 {
  if state.staging_ptr < 0 || count <= 0 || src_offset < 0 {
    return 0
  }
  let max_stage = state.staging_bytes / 8
  let avail = state.out_matrix.length() - src_offset
  if avail <= 0 {
    return 0
  }
  let mut n = count
  if n > max_stage {
    n = max_stage
  }
  if n > avail {
    n = avail
  }
  let base = state.staging_ptr
  for i in 0..<n {
    mem_store_f64(base + i * 8, state.out_matrix[src_offset + i])
  }
  n
}

///|
/// Copy `count` doubles from `state.out_samples[src_offset..]` into the
/// linear-memory staging buffer in a single WASM call.
#export_name("copy_out_samples_f64_to_staging")
pub fn copy_out_samples_f64_to_staging(
  src_offset : Int32,
  count : Int32,
) -> Int32 {
  if state.staging_ptr < 0 || count <= 0 || src_offset < 0 {
    return 0
  }
  let max_stage = state.staging_bytes / 8
  let avail = state.out_samples.length() - src_offset
  if avail <= 0 {
    return 0
  }
  let mut n = count
  if n > max_stage {
    n = max_stage
  }
  if n > avail {
    n = avail
  }
  let base = state.staging_ptr
  for i in 0..<n {
    mem_store_f64(base + i * 8, state.out_samples[src_offset + i])
  }
  n
}

///|
/// Copy `count` `Int32` values from `state.out_i32[src_offset..]` into the
/// linear-memory staging buffer in a single WASM call.
#export_name("copy_out_i32_to_staging")
pub fn copy_out_i32_to_staging(src_offset : Int32, count : Int32) -> Int32 {
  if state.staging_ptr < 0 || count <= 0 || src_offset < 0 {
    return 0
  }
  let max_stage = state.staging_bytes / 4
  let avail = state.out_i32.length() - src_offset
  if avail <= 0 {
    return 0
  }
  let mut n = count
  if n > max_stage {
    n = max_stage
  }
  if n > avail {
    n = avail
  }
  let base = state.staging_ptr
  for i in 0..<n {
    mem_store_i32(base + i * 4, state.out_i32[src_offset + i])
  }
  n
}

///|
/// Reset and allocate the streaming ring buffer with `capacity` samples.
#export_name("ring_reset")
pub fn ring_reset(capacity : Int32) -> Int32 {
  let cap = if capacity > 0 { capacity } else { 0 }
  state.ring = FixedArray::make(cap, 0.0)
  state.frame = None
  state.ring_head = 0
  state.ring_count = 0
  state.ring_total = 0
  state.ring.length()
}

///|
/// Push one sample into the O(1) streaming ring buffer.
#export_name("ring_push")
pub fn ring_push(sample : Double) -> Unit {
  let cap = state.ring.length()
  if cap <= 0 {
    return
  }
  state.ring[state.ring_head] = sample
  state.ring_head = (state.ring_head + 1) % cap
  if state.ring_count < cap {
    state.ring_count += 1
  }
  state.ring_total += 1
}

///|
/// Current number of valid samples in the streaming ring buffer.
#export_name("ring_len")
pub fn ring_len() -> Int32 {
  state.ring_count
}

///|
/// Maximum capacity of the streaming ring buffer.
#export_name("ring_capacity")
pub fn ring_capacity() -> Int32 {
  state.ring.length()
}

///|
/// Total number of samples pushed since the last `ring_reset`.
#export_name("ring_total_samples")
pub fn ring_total_samples() -> Int32 {
  state.ring_total
}

///|
/// Copy the most recent `window_samples` (clamped to `ring_len()`) in
/// chronological order from the ring buffer into the active sample buffer.
#export_name("ring_copy_recent")
pub fn ring_copy_recent(window_samples : Int32) -> Int32 {
  let n = window_samples.max(0).min(state.ring_count)
  state.samples = FixedArray::make(n, 0.0)
  copy_ring_into(state.samples)
  state.cache = None
  n
}

///|
/// At most two contiguous copies, even when the sliding window wraps.
fn copy_ring_into(out : FixedArray[Double]) -> Unit {
  let n = out.length()
  if n == 0 {
    return
  }
  let cap = state.ring.length()
  let start = (state.ring_head - n + cap) % cap
  let first = (cap - start).min(n)
  state.ring.blit_to(out, src_offset=start, len=first)
  if first < n {
    state.ring.blit_to(out, dst_offset=first, len=n - first)
  }
}

///|
/// Keep one frame buffer and analysis workspace per WASM instance. A history
/// read can replace the active samples without evicting the sliding window.
fn prepare_ring_frame(n : Int32, fs : Double) -> @ngan.AnalysisContext {
  let (samples, ctx) = if state.frame is Some((buf, prev)) &&
    buf.length() == n &&
    prev.sample_rate() == fs {
    prev.clear_cache()
    (buf, prev)
  } else {
    let buf = FixedArray::make(n, 0.0)
    let next = @ngan.AnalysisContext::new(
      buf,
      sample_rate=fs,
      reuse_buffers=true,
    )
    state.frame = Some((buf, next))
    (buf, next)
  }
  copy_ring_into(samples)
  state.samples = samples
  state.cache = Some(ctx)
  ctx
}

///|
/// Run Praat `To Intensity...` on the active sample buffer and return JSON.
#export_name("analyze_intensity_json")
pub fn analyze_intensity_json(
  fs : Double,
  min_pitch : Double,
  time_step : Double,
  subtract_mean : Int32,
) -> String {
  let it = get_context(fs).intensity(
    min_pitch~,
    time_step~,
    subtract_mean=subtract_mean != 0,
  )
  let sb = StringBuilder()
  sb <+ "{\"t1\": \{fmt_num(it.t1)}, \"dt\": \{fmt_num(it.dt)}, \"values\": ["
  for i in 0..<it.values.length() {
    if i > 0 {
      sb <+ ", "
    }
    sb.write_string(fmt_num(it.values[i]))
  }
  sb <+ "]}"
  sb.to_string()
}

///|
fn format_pitch_tier_json(pt : @ngan.PitchTier) -> String {
  let sb = StringBuilder()
  sb <+ "{\"t1\": \{fmt_num(pt.t1)}, \"dt\": \{fmt_num(pt.dt)}, \"frames\": ["
  for i, fr in pt.frames {
    if i > 0 {
      sb <+ ", "
    }
    sb <+
      "{\"time\": \{fmt_num(fr.time)}, \"frequency\": \{fmt_opt_double(fr.frequency)}, \"strength\": \{fmt_num(fr.strength)}}"
  }
  sb <+ "]}"
  sb.to_string()
}

///|
/// Run Praat `To Pitch (ac/cc/filtered_ac)...` on the active sample buffer
/// (`use_cc`: 0 = AC, 1 = CC, 2 = Filtered AC) and return JSON.
#export_name("analyze_pitch_json")
pub fn analyze_pitch_json(
  fs : Double,
  time_step : Double,
  pitch_floor : Double,
  pitch_ceiling : Double,
  max_candidates : Int32,
  voicing_threshold : Double,
  silence_threshold : Double,
  octave_cost : Double,
  octave_jump_cost : Double,
  voiced_unvoiced_cost : Double,
  use_cc : Int32,
) -> String {
  let ctx = get_context(fs)
  let pt = if use_cc == 1 {
    ctx.pitch_cc(
      time_step~,
      pitch_floor~,
      pitch_ceiling~,
      max_candidates~,
      voicing_threshold~,
      silence_threshold~,
      octave_cost~,
      octave_jump_cost~,
      voiced_unvoiced_cost~,
    )
  } else if use_cc == 2 {
    ctx.pitch_filtered_ac(
      time_step~,
      pitch_floor~,
      pitch_ceiling~,
      max_candidates~,
      voicing_threshold~,
      silence_threshold~,
      octave_cost~,
      octave_jump_cost~,
      voiced_unvoiced_cost~,
    )
  } else {
    ctx.pitch_ac(
      time_step~,
      pitch_floor~,
      pitch_ceiling~,
      max_candidates~,
      voicing_threshold~,
      silence_threshold~,
      octave_cost~,
      octave_jump_cost~,
      voiced_unvoiced_cost~,
    )
  }
  format_pitch_tier_json(pt)
}

///|
/// Run Praat 6.4+ `To Pitch (filtered ac)...` on the active sample buffer
/// with full parameter control and return JSON.
#export_name("analyze_pitch_filtered_ac_json")
pub fn analyze_pitch_filtered_ac_json(
  fs : Double,
  time_step : Double,
  pitch_floor : Double,
  pitch_ceiling : Double,
  max_candidates : Int32,
  very_accurate : Int32,
  attenuation_at_top : Double,
  voicing_threshold : Double,
  silence_threshold : Double,
  octave_cost : Double,
  octave_jump_cost : Double,
  voiced_unvoiced_cost : Double,
) -> String {
  let pt = get_context(fs).pitch_filtered_ac(
    time_step~,
    pitch_floor~,
    pitch_ceiling~,
    max_candidates~,
    very_accurate=very_accurate != 0,
    attenuation_at_top~,
    voicing_threshold~,
    silence_threshold~,
    octave_cost~,
    octave_jump_cost~,
    voiced_unvoiced_cost~,
  )
  format_pitch_tier_json(pt)
}

///|
/// Run Praat `To Formant (burg)...` (and optional `Formant: Track...`) on the
/// active sample buffer and return JSON.
#export_name("analyze_formants_json")
pub fn analyze_formants_json(
  fs : Double,
  time_step : Double,
  max_num_formants : Int32,
  max_formant_freq : Double,
  window_length : Double,
  pre_emphasis_from : Double,
  track : Int32,
  num_tracks : Int32,
  ref_f1 : Double,
  ref_f2 : Double,
  ref_f3 : Double,
  ref_f4 : Double,
  ref_f5 : Double,
) -> String {
  let raw = get_context(fs).formants(
    time_step~,
    max_num_formants~,
    max_formant_freq~,
    window_length~,
    pre_emphasis_from~,
  )
  let ft = if track != 0 {
    @ngan.track_formants(
      raw,
      num_tracks~,
      ref_f1~,
      ref_f2~,
      ref_f3~,
      ref_f4~,
      ref_f5~,
    )
  } else {
    raw
  }
  let sb = StringBuilder()
  sb <+ "{\"t1\": \{fmt_num(ft.t1)}, \"dt\": \{fmt_num(ft.dt)}, \"frames\": "
  write_formant_frames_json(sb, ft.frames)
  sb <+ "}"
  sb.to_string()
}

///|
/// Run Praat `To Harmonicity (ac/cc)...` on the active sample buffer and return JSON.
#export_name("analyze_harmonicity_json")
pub fn analyze_harmonicity_json(
  fs : Double,
  time_step : Double,
  min_pitch : Double,
  silence_threshold : Double,
  periods_per_window : Double,
  use_cc : Int32,
) -> String {
  let ctx = get_context(fs)
  let ht = if use_cc != 0 {
    ctx.harmonicity_cc(
      time_step~,
      min_pitch~,
      silence_threshold~,
      periods_per_window~,
    )
  } else {
    ctx.harmonicity_ac(
      time_step~,
      min_pitch~,
      silence_threshold~,
      periods_per_window~,
    )
  }
  let sb = StringBuilder()
  sb <+ "{\"t1\": \{fmt_num(ht.t1)}, \"dt\": \{fmt_num(ht.dt)}, \"values\": ["
  for i, v in ht.values {
    if i > 0 {
      sb <+ ", "
    }
    match v {
      Some(x) =>
        if x <= -200.0 || x.is_nan() || x.is_inf() {
          sb <+ "null"
        } else {
          sb <+ "\{x}"
        }
      None => sb <+ "null"
    }
  }
  sb <+ "]}"
  sb.to_string()
}

///|
fn compute_spectrogram_output(
  fs : Double,
  window_length : Double,
  maximum_frequency : Double,
  time_step : Double,
  frequency_step : Double,
  max_time_columns : Int32,
) -> (Double, Double, Int32, Double, Double, Int32, Double, FixedArray[Double]) {
  let sg = get_context(fs).spectrogram(
    window_length~,
    maximum_frequency~,
    time_step~,
    frequency_step~,
  )
  let nt = sg.number_of_time_frames
  let nf = sg.number_of_frequency_bands
  let mut stride = 1
  if max_time_columns > 0 {
    while nt > max_time_columns * stride {
      stride *= 2
    }
  }
  let nt_out = if nt > 0 { (nt - 1) / stride + 1 } else { 0 }
  let total_out = nf * nt_out
  let mut max_p = 0.0
  let out_power : FixedArray[Double] = if stride == 1 {
    for i in 0..<total_out {
      let p = sg.power[i]
      if p > max_p {
        max_p = p
      }
    }
    sg.power
  } else {
    let buf = FixedArray::make(total_out, 0.0)
    for band in 0..<nf {
      let src_row = band * nt
      let dst_row = band * nt_out
      for col in 0..<nt_out {
        let f_start = col * stride
        let f_end = if f_start + stride < nt { f_start + stride } else { nt }
        let span = (f_end - f_start).to_double()
        let mut sum = 0.0
        for fr in f_start..<f_end {
          sum += sg.power[src_row + fr]
        }
        let p = if span > 0.0 { sum / span } else { 0.0 }
        buf[dst_row + col] = p
        if p > max_p {
          max_p = p
        }
      }
    }
    buf
  }
  (
    sg.t1,
    sg.dt * stride.to_double(),
    nt_out,
    sg.f1,
    sg.df,
    nf,
    max_p,
    out_power,
  )
}

///|
/// Run Praat `To Spectrogram...` on the active sample buffer, storing the
/// band-major power values in `state.out_matrix` (avoiding JSON serialization
/// of hundreds of thousands of floats) and returning only the metadata JSON.
#export_name("analyze_spectrogram_meta_json")
pub fn analyze_spectrogram_meta_json(
  fs : Double,
  window_length : Double,
  maximum_frequency : Double,
  time_step : Double,
  frequency_step : Double,
  max_time_columns : Int32,
) -> String {
  let (t1, dt, nt_out, f1, df, nf, max_p, out_power) = compute_spectrogram_output(
    fs, window_length, maximum_frequency, time_step, frequency_step, max_time_columns,
  )
  state.out_matrix = out_power
  let sb = StringBuilder()
  sb <+
    "{\"t1\": \{fmt_num(t1)}, \"dt\": \{fmt_num(dt)}, \"numberOfTimeFrames\": \{nt_out}"
  sb <+
    ", \"f1\": \{fmt_num(f1)}, \"df\": \{fmt_num(df)}, \"numberOfFrequencyBands\": \{nf}"
  sb <+ ", \"maxPower\": \{fmt_num(max_p)}}"
  sb.to_string()
}

///|
/// Run Praat `To Spectrogram...` on the active sample buffer, optionally
/// stride-averaging linear power along the time axis when `max_time_columns > 0`,
/// and return band-major JSON.
#export_name("analyze_spectrogram_json")
pub fn analyze_spectrogram_json(
  fs : Double,
  window_length : Double,
  maximum_frequency : Double,
  time_step : Double,
  frequency_step : Double,
  max_time_columns : Int32,
) -> String {
  let (t1, dt, nt_out, f1, df, nf, max_p, out_power) = compute_spectrogram_output(
    fs, window_length, maximum_frequency, time_step, frequency_step, max_time_columns,
  )
  let total_out = nf * nt_out
  let sb = StringBuilder()
  sb <+
    "{\"t1\": \{fmt_num(t1)}, \"dt\": \{fmt_num(dt)}, \"numberOfTimeFrames\": \{nt_out}"
  sb <+
    ", \"f1\": \{fmt_num(f1)}, \"df\": \{fmt_num(df)}, \"numberOfFrequencyBands\": \{nf}"
  sb <+ ", \"maxPower\": \{fmt_num(max_p)}, \"power\": ["
  for i in 0..<total_out {
    if i > 0 {
      sb <+ ", "
    }
    sb.write_string(fmt_num(out_power[i]))
  }
  sb <+ "]}"
  sb.to_string()
}

///|
/// Run Praat voice quality perturbation analysis with optional filtered-AC
/// pitch tracking, reusing cached pitch/HNR/pulse tiers when available.
#export_name("analyze_voice_report_v2_json")
pub fn analyze_voice_report_v2_json(
  fs : Double,
  pitch_floor : Double,
  pitch_ceiling : Double,
  max_period_factor : Double,
  max_amplitude_factor : Double,
  use_filtered_ac : Int32,
) -> String {
  let vr = get_context(fs).voice_report(
    pitch_floor~,
    pitch_ceiling~,
    max_period_factor~,
    max_amplitude_factor~,
    use_filtered_ac=use_filtered_ac != 0,
  )
  let sb = StringBuilder()
  sb <+ "{\"pulses\": ["
  for i in 0..<vr.pulses.length() {
    if i > 0 {
      sb <+ ", "
    }
    sb.write_string(fmt_num(vr.pulses[i]))
  }
  sb <+ "], \"meanPitchHz\": \{fmt_opt_double(vr.mean_pitch_hz)}"
  sb <+ ", \"meanHnrDb\": \{fmt_opt_double(vr.mean_hnr_db)}"
  sb <+
    ", \"fractionLocallyUnvoiced\": \{fmt_num(vr.fraction_locally_unvoiced)}"
  sb <+ ", \"numberOfVoiceBreaks\": \{vr.number_of_voice_breaks}"
  sb <+ ", \"degreeOfVoiceBreaks\": \{fmt_num(vr.degree_of_voice_breaks)}"
  sb <+
    ", \"jitter\": {\"localRel\": \{fmt_opt_double(vr.jitter.local_rel)}, \"localAbs\": \{fmt_opt_double(vr.jitter.local_abs)}, \"rap\": \{fmt_opt_double(vr.jitter.rap)}, \"ppq5\": \{fmt_opt_double(vr.jitter.ppq5)}, \"ddp\": \{fmt_opt_double(vr.jitter.ddp)}}"
  sb <+
    ", \"shimmer\": {\"localRel\": \{fmt_opt_double(vr.shimmer.local_rel)}, \"localDb\": \{fmt_opt_double(vr.shimmer.local_db)}, \"apq3\": \{fmt_opt_double(vr.shimmer.apq3)}, \"apq5\": \{fmt_opt_double(vr.shimmer.apq5)}, \"apq11\": \{fmt_opt_double(vr.shimmer.apq11)}, \"dda\": \{fmt_opt_double(vr.shimmer.dda)}}"
  sb <+ "}"
  sb.to_string()
}

///|
/// Run Praat voice quality perturbation analysis (pulses, HNR, unvoiced
/// fraction, voice breaks, jitter, shimmer) on the active sample buffer and
/// return JSON.
#export_name("analyze_voice_report_json")
pub fn analyze_voice_report_json(
  fs : Double,
  pitch_floor : Double,
  pitch_ceiling : Double,
  max_period_factor : Double,
  max_amplitude_factor : Double,
) -> String {
  analyze_voice_report_v2_json(
    fs, pitch_floor, pitch_ceiling, max_period_factor, max_amplitude_factor, 0,
  )
}

///|
/// Run Praat `To PowerCepstrogram...` and `Get CPPS...` on the active sample
/// buffer, storing the optional cepstrogram power matrix in `state.out_matrix`
/// and returning metadata JSON without serializing the float grid to JSON.
#export_name("analyze_cepstrogram_cpps_meta_json")
pub fn analyze_cepstrogram_cpps_meta_json(
  fs : Double,
  pitch_floor : Double,
  time_step : Double,
  maximum_frequency : Double,
  pre_emphasis_from : Double,
  subtract_tilt_before_smoothing : Int32,
  time_averaging_window : Double,
  quefrency_averaging_window : Double,
  peak_search_pitch_floor : Double,
  peak_search_pitch_ceiling : Double,
  include_cepstrogram : Int32,
  max_time_columns : Int32,
) -> String {
  analyze_cepstrogram_cpps_v2_meta_json(
    fs, pitch_floor, time_step, maximum_frequency, pre_emphasis_from, subtract_tilt_before_smoothing,
    time_averaging_window, quefrency_averaging_window, peak_search_pitch_floor, peak_search_pitch_ceiling,
    include_cepstrogram, max_time_columns, 0.001, 0.05, 1, 0, 0, 0.0, 0.0,
  )
}

///|
/// Praat 7 trend and peak controls, with an optional half-open chunk core.
#export_name("analyze_cepstrogram_cpps_v2_meta_json")
pub fn analyze_cepstrogram_cpps_v2_meta_json(
  fs : Double,
  pitch_floor : Double,
  time_step : Double,
  maximum_frequency : Double,
  pre_emphasis_from : Double,
  subtract_tilt_before_smoothing : Int32,
  time_averaging_window : Double,
  quefrency_averaging_window : Double,
  peak_search_pitch_floor : Double,
  peak_search_pitch_ceiling : Double,
  include_cepstrogram : Int32,
  max_time_columns : Int32,
  qmin : Double,
  qmax : Double,
  exponential : Int32,
  fit : Int32,
  no_interpolation : Int32,
  start : Double,
  end : Double,
) -> String {
  let pc = get_context(fs).power_cepstrogram(
    pitch_floor~,
    time_step~,
    maximum_frequency~,
    pre_emphasis_from~,
  )
  let range = if end > start { Some((start, end)) } else { None }
  let cpps_val = @ngan.cpps(
    pc,
    frame_range?=range,
    tilt_line_quefrency_min=qmin,
    tilt_line_quefrency_max=qmax,
    line_type=if exponential != 0 { "exponential_decay" } else { "straight" },
    interpolation=if no_interpolation != 0 { "none" } else { "parabolic" },
    fit_method=if fit == 1 {
      "least_squares"
    } else if fit == 2 {
      "robust"
    } else {
      "robust_slow"
    },
    subtract_tilt_before_smoothing=subtract_tilt_before_smoothing != 0,
    time_averaging_window~,
    quefrency_averaging_window~,
    peak_search_pitch_floor~,
    peak_search_pitch_ceiling~,
  )
  let sb = StringBuilder()
  let mut count = 0
  if cpps_val is Some(_) {
    for i in 0..<pc.number_of_time_frames {
      let t = pc.t1 + i.to_double() * pc.dt
      if end <= start || (t >= start - 1.0e-9 && t < end - 1.0e-9) {
        count += 1
      }
    }
  }
  sb <+
    "{\"cppCount\": \{count}, \"cppsDb\": \{fmt_opt_double(cpps_val)}, \"cepstrogram\": "
  if include_cepstrogram != 0 {
    let nt = pc.number_of_time_frames
    let nq = pc.number_of_quefrency_bins
    let mut stride = 1
    if max_time_columns > 0 {
      while nt > max_time_columns * stride {
        stride *= 2
      }
    }
    let nt_out = if nt > 0 { (nt - 1) / stride + 1 } else { 0 }
    let total_out = nq * nt_out
    let mut max_p = 0.0
    let out_power : FixedArray[Double] = if stride == 1 {
      for i in 0..<total_out {
        let p = pc.power[i]
        if p > max_p {
          max_p = p
        }
      }
      pc.power
    } else {
      let buf = FixedArray::make(total_out, 0.0)
      for q in 0..<nq {
        let src_row = q * nt
        let dst_row = q * nt_out
        for col in 0..<nt_out {
          let f_start = col * stride
          let f_end = if f_start + stride < nt { f_start + stride } else { nt }
          let span = (f_end - f_start).to_double()
          let mut sum = 0.0
          for fr in f_start..<f_end {
            sum += pc.power[src_row + fr]
          }
          let p = if span > 0.0 { sum / span } else { 0.0 }
          buf[dst_row + col] = p
          if p > max_p {
            max_p = p
          }
        }
      }
      buf
    }
    state.out_matrix = out_power
    sb <+
      "{\"t1\": \{fmt_num(pc.t1)}, \"dt\": \{fmt_num(pc.dt * stride.to_double())}, \"numberOfTimeFrames\": \{nt_out}"
    sb <+
      ", \"q1\": \{fmt_num(pc.q1)}, \"dq\": \{fmt_num(pc.dq)}, \"numberOfQuefrencyBins\": \{nq}"
    sb <+ ", \"maxPower\": \{fmt_num(max_p)}}"
  } else {
    state.out_matrix = FixedArray::make(0, 0.0)
    sb <+ "null"
  }
  sb <+ "}"
  sb.to_string()
}

///|
/// Run Praat `To PowerCepstrogram...` and `Get CPPS...` on the active
/// sample buffer and return JSON.
#export_name("analyze_cepstrogram_cpps_json")
pub fn analyze_cepstrogram_cpps_json(
  fs : Double,
  pitch_floor : Double,
  time_step : Double,
  maximum_frequency : Double,
  pre_emphasis_from : Double,
  subtract_tilt_before_smoothing : Int32,
  time_averaging_window : Double,
  quefrency_averaging_window : Double,
  peak_search_pitch_floor : Double,
  peak_search_pitch_ceiling : Double,
  include_cepstrogram : Int32,
  max_time_columns : Int32,
) -> String {
  let pc = get_context(fs).power_cepstrogram(
    pitch_floor~,
    time_step~,
    maximum_frequency~,
    pre_emphasis_from~,
  )
  let cpps_val = @ngan.cpps(
    pc,
    subtract_tilt_before_smoothing=subtract_tilt_before_smoothing != 0,
    time_averaging_window~,
    quefrency_averaging_window~,
    peak_search_pitch_floor~,
    peak_search_pitch_ceiling~,
  )
  let sb = StringBuilder()
  sb <+ "{\"cppsDb\": \{fmt_opt_double(cpps_val)}, \"cepstrogram\": "
  if include_cepstrogram != 0 {
    let nt = pc.number_of_time_frames
    let nq = pc.number_of_quefrency_bins
    let mut stride = 1
    if max_time_columns > 0 {
      while nt > max_time_columns * stride {
        stride *= 2
      }
    }
    let nt_out = if nt > 0 { (nt - 1) / stride + 1 } else { 0 }
    let total_out = nq * nt_out
    let out_power = FixedArray::make(total_out, 0.0)
    let mut max_p = 0.0
    for q in 0..<nq {
      for col in 0..<nt_out {
        let f_start = col * stride
        let f_end = if f_start + stride < nt { f_start + stride } else { nt }
        let span = (f_end - f_start).to_double()
        let mut sum = 0.0
        for fr in f_start..<f_end {
          sum += pc.power[q * nt + fr]
        }
        let p = if span > 0.0 { sum / span } else { 0.0 }
        out_power[q * nt_out + col] = p
        if p > max_p {
          max_p = p
        }
      }
    }
    sb <+
      "{\"t1\": \{fmt_num(pc.t1)}, \"dt\": \{fmt_num(pc.dt * stride.to_double())}, \"numberOfTimeFrames\": \{nt_out}"
    sb <+
      ", \"q1\": \{fmt_num(pc.q1)}, \"dq\": \{fmt_num(pc.dq)}, \"numberOfQuefrencyBins\": \{nq}"
    sb <+ ", \"maxPower\": \{fmt_num(max_p)}, \"power\": ["
    for i in 0..<total_out {
      if i > 0 {
        sb <+ ", "
      }
      sb.write_string(fmt_num(out_power[i]))
    }
    sb <+ "]}"
  } else {
    sb <+ "null"
  }
  sb <+ "}"
  sb.to_string()
}

///|
/// Run Praat `To MFCC...` on the active sample buffer and return JSON.
#export_name("analyze_mfcc_json")
pub fn analyze_mfcc_json(
  fs : Double,
  number_of_coefficients : Int32,
  window_length : Double,
  time_step : Double,
  position_of_first_filter : Double,
  distance_between_filters : Double,
  maximum_frequency : Double,
) -> String {
  let m = get_context(fs).mfcc(
    number_of_coefficients~,
    window_length~,
    time_step~,
    position_of_first_filter~,
    distance_between_filters~,
    maximum_frequency~,
  )
  let sb = StringBuilder()
  sb <+
    "{\"t1\": \{fmt_num(m.t1)}, \"dt\": \{fmt_num(m.dt)}, \"fminMel\": \{fmt_num(m.fmin_mel)}, \"fmaxMel\": \{fmt_num(m.fmax_mel)}, \"frames\": ["
  for i, fr in m.frames {
    if i > 0 {
      sb <+ ", "
    }
    sb <+
      "{\"time\": \{fmt_num(fr.time)}, \"c0\": \{fmt_num(fr.c0)}, \"coeffs\": ["
    for j in 0..<fr.coeffs.length() {
      if j > 0 {
        sb <+ ", "
      }
      sb.write_string(fmt_num(fr.coeffs[j]))
    }
    sb <+ "]}"
  }
  sb <+ "]}"
  sb.to_string()
}

///|
/// Precompute and cache both Mel and Bark filterbank spectrograms in a single
/// STFT pass when both are requested with matching `window_length` and
/// `time_step`.
#export_name("prepare_mel_and_bark")
pub fn prepare_mel_and_bark(
  fs : Double,
  window_length : Double,
  time_step : Double,
  mel_first_filter : Double,
  mel_distance : Double,
  mel_max_freq : Double,
  bark_first_filter : Double,
  bark_distance : Double,
  bark_max_freq : Double,
) -> Unit {
  ignore(
    get_context(fs).mel_and_bark_spectrogram(
      window_length~,
      time_step~,
      mel_first_filter~,
      mel_distance~,
      mel_max_freq~,
      bark_first_filter~,
      bark_distance~,
      bark_max_freq~,
    ),
  )
}

///|
/// Run Praat `To MelSpectrogram...` (`use_bark == 0`) or
/// `To BarkSpectrogram...` (`use_bark != 0`) on the active sample buffer,
/// storing the matrix values in `state.out_matrix` and returning metadata JSON.
#export_name("analyze_filterbank_spectrogram_meta_json")
pub fn analyze_filterbank_spectrogram_meta_json(
  fs : Double,
  use_bark : Int32,
  window_length : Double,
  time_step : Double,
  position_of_first_filter : Double,
  distance_between_filters : Double,
  maximum_frequency : Double,
  max_time_columns : Int32,
) -> String {
  let ctx = get_context(fs)
  let fb = if use_bark != 0 {
    ctx.bark_spectrogram(
      window_length~,
      time_step~,
      position_of_first_filter~,
      distance_between_filters~,
      maximum_frequency~,
    )
  } else {
    ctx.mel_spectrogram(
      window_length~,
      time_step~,
      position_of_first_filter~,
      distance_between_filters~,
      maximum_frequency~,
    )
  }
  let nt = fb.number_of_time_frames
  let nf = fb.number_of_filters
  let mut stride = 1
  if max_time_columns > 0 {
    while nt > max_time_columns * stride {
      stride *= 2
    }
  }
  let nt_out = if nt > 0 { (nt - 1) / stride + 1 } else { 0 }
  let total_out = nf * nt_out
  let out_vals : FixedArray[Double] = if stride == 1 {
    fb.values
  } else {
    let buf = FixedArray::make(total_out, -300.0)
    let inv_db = @math.LN10 / 10.0
    let db_scale = 10.0 / @math.LN10
    for b in 0..<nf {
      let src_row = b * nt
      let dst_row = b * nt_out
      for col in 0..<nt_out {
        let f_start = col * stride
        let f_end = if f_start + stride < nt { f_start + stride } else { nt }
        let span = (f_end - f_start).to_double()
        let mut sum_e = 0.0
        for fr in f_start..<f_end {
          sum_e += @math.exp(fb.values[src_row + fr] * inv_db)
        }
        let mean_e = if span > 0.0 { sum_e / span } else { 0.0 }
        buf[dst_row + col] = if mean_e <= 1.0e-30 {
          -300.0
        } else {
          db_scale * @math.ln(mean_e)
        }
      }
    }
    buf
  }
  state.out_matrix = out_vals
  let scale_name = if use_bark != 0 { "bark" } else { "mel" }
  let sb = StringBuilder()
  sb <+
    "{\"scale\": \"\{scale_name}\", \"t1\": \{fmt_num(fb.t1)}, \"dt\": \{fmt_num(fb.dt * stride.to_double())}, \"numberOfTimeFrames\": \{nt_out}"
  sb <+
    ", \"f1\": \{fmt_num(fb.f1)}, \"df\": \{fmt_num(fb.df)}, \"numberOfFilters\": \{nf}}"
  sb.to_string()
}

///|
/// Run Praat `To MelSpectrogram...` (`use_bark == 0`) or
/// `To BarkSpectrogram...` (`use_bark != 0`) on the active sample buffer,
/// optionally stride-averaging linear power along time when
/// `max_time_columns > 0`, and return JSON.
#export_name("analyze_filterbank_spectrogram_json")
pub fn analyze_filterbank_spectrogram_json(
  fs : Double,
  use_bark : Int32,
  window_length : Double,
  time_step : Double,
  position_of_first_filter : Double,
  distance_between_filters : Double,
  maximum_frequency : Double,
  max_time_columns : Int32,
) -> String {
  let ctx = get_context(fs)
  let fb = if use_bark != 0 {
    ctx.bark_spectrogram(
      window_length~,
      time_step~,
      position_of_first_filter~,
      distance_between_filters~,
      maximum_frequency~,
    )
  } else {
    ctx.mel_spectrogram(
      window_length~,
      time_step~,
      position_of_first_filter~,
      distance_between_filters~,
      maximum_frequency~,
    )
  }
  let nt = fb.number_of_time_frames
  let nf = fb.number_of_filters
  let mut stride = 1
  if max_time_columns > 0 {
    while nt > max_time_columns * stride {
      stride *= 2
    }
  }
  let nt_out = if nt > 0 { (nt - 1) / stride + 1 } else { 0 }
  let total_out = nf * nt_out
  let out_vals = FixedArray::make(total_out, -300.0)
  for b in 0..<nf {
    for col in 0..<nt_out {
      let f_start = col * stride
      let f_end = if f_start + stride < nt { f_start + stride } else { nt }
      let span = (f_end - f_start).to_double()
      if stride == 1 {
        out_vals[b * nt_out + col] = fb.values[b * nt + f_start]
      } else {
        let mut sum_e = 0.0
        for fr in f_start..<f_end {
          sum_e += @math.pow(10.0, fb.values[b * nt + fr] / 10.0)
        }
        let mean_e = if span > 0.0 { sum_e / span } else { 0.0 }
        out_vals[b * nt_out + col] = if mean_e <= 1.0e-30 {
          -300.0
        } else {
          10.0 * @math.log10(mean_e)
        }
      }
    }
  }
  let scale_name = if use_bark != 0 { "bark" } else { "mel" }
  let sb = StringBuilder()
  sb <+
    "{\"scale\": \"\{scale_name}\", \"t1\": \{fmt_num(fb.t1)}, \"dt\": \{fmt_num(fb.dt * stride.to_double())}, \"numberOfTimeFrames\": \{nt_out}"
  sb <+
    ", \"f1\": \{fmt_num(fb.f1)}, \"df\": \{fmt_num(fb.df)}, \"numberOfFilters\": \{nf}, \"values\": ["
  for i in 0..<total_out {
    if i > 0 {
      sb <+ ", "
    }
    sb.write_string(fmt_num(out_vals[i]))
  }
  sb <+ "]}"
  sb.to_string()
}

///|
fn parse_time_value_pairs(csv : String) -> Array[(Double, Double)] {
  let out : Array[(Double, Double)] = []
  for tok in csv.split(" ") {
    if tok.length() == 0 {
      continue
    }
    let mut sep = -1
    for i, ch in tok {
      if ch == ':' {
        sep = i
        break
      }
    }
    if sep > 0 && sep + 1 < tok.length() {
      let left = tok[:sep]
      let right = tok[sep + 1:]
      let t = @string.parse_double(left) catch { _ => continue }
      let v = @string.parse_double(right) catch { _ => continue }
      out.push((t, v))
    }
  }
  out
}

///|
/// Run TD-PSOLA pitch/duration manipulation on `state.samples`, store the
/// resynthesized audio in `state.out_samples`, and return its sample count.
/// `pitch_points_csv` and `duration_points_csv` are space-separated
/// `"time:value"` pairs (e.g. `"0.0:200 0.5:260"`).
#export_name("manipulate_psola")
pub fn manipulate_psola(
  fs : Double,
  pitch_points_csv : String,
  duration_points_csv : String,
  pitch_scale : Double,
  pitch_shift_semitones : Double,
  duration_factor : Double,
  pitch_floor : Double,
  pitch_ceiling : Double,
) -> Int32 {
  let p_pairs = parse_time_value_pairs(pitch_points_csv)
  let pitch_points : Array[@ngan.PitchPoint] = []
  for pair in p_pairs {
    pitch_points.push({ time: pair.0, frequency: pair.1, })
  }
  let d_pairs = parse_time_value_pairs(duration_points_csv)
  let duration_points : Array[@ngan.DurationPoint] = []
  for pair in d_pairs {
    duration_points.push({ time: pair.0, relative_duration: pair.1, })
  }
  state.out_samples = get_context(fs).resynthesize_psola(
    pitch_points=pitch_points[:],
    duration_points=duration_points[:],
    pitch_scale~,
    pitch_shift_semitones~,
    duration_factor~,
    pitch_floor~,
    pitch_ceiling~,
  )
  state.out_samples.length()
}

///|
/// Run Praat `To Ltas...` and `Get centre of gravity...` on the active
/// sample buffer and return JSON.
#export_name("analyze_spectral_json")
pub fn analyze_spectral_json(
  fs : Double,
  bandwidth : Double,
  power : Double,
  fmin : Double,
  fmax : Double,
) -> String {
  let ctx = get_context(fs)
  let ltas_res = ctx.ltas(bandwidth~)
  let (cog, weight) = ctx.centroid_with_weight(power~, fmin~, fmax~)
  let sb = StringBuilder()
  sb <+
    "{\"ltas\": {\"f1\": \{fmt_num(ltas_res.f1)}, \"df\": \{fmt_num(ltas_res.df)}, \"values\": ["
  for i in 0..<ltas_res.values.length() {
    if i > 0 {
      sb <+ ", "
    }
    sb.write_string(fmt_num(ltas_res.values[i]))
  }
  sb <+
    "]}, \"centerOfGravityHz\": \{fmt_opt_double(cog)}, \"centerOfGravityWeight\": \{fmt_num(weight)}}"
  sb.to_string()
}

///|
/// Parse a Praat `.TextGrid` string and summarize acoustic segments on the
/// active sample buffer, returning JSON (`{"segments": [...]}` or `{"error": "..."}`).
#export_name("analyze_textgrid_json")
pub fn analyze_textgrid_json(
  fs : Double,
  textgrid_src : String,
  tier_name : String,
  min_pitch : Double,
  pitch_floor : Double,
  pitch_ceiling : Double,
  max_num_formants : Int32,
  max_formant_freq : Double,
  use_formant_tracking : Int32,
) -> String {
  analyze_textgrid_v2_json(
    fs, textgrid_src, tier_name, min_pitch, pitch_floor, pitch_ceiling, max_num_formants,
    max_formant_freq, use_formant_tracking, "0.2 0.5 0.8", 1, 1,
  )
}

///|
#export_name("analyze_textgrid_v2_json")
pub fn analyze_textgrid_v2_json(
  fs : Double,
  textgrid_src : String,
  tier_name : String,
  min_pitch : Double,
  pitch_floor : Double,
  pitch_ceiling : Double,
  max_num_formants : Int32,
  max_formant_freq : Double,
  use_formant_tracking : Int32,
  trajectory : String,
  skip_empty : Int32,
  energy : Int32,
) -> String {
  let tier_opt : String? = if tier_name.length() > 0 {
    Some(tier_name)
  } else {
    None
  }
  try {
    let tg = @ngan.parse_textgrid(textgrid_src)
    let positions : Array[Double] = []
    for p in parse_samples(trajectory) {
      positions.push(p)
    }
    let segs = get_context(fs).analyze_segments(
      tg,
      trajectory_points=positions[:],
      skip_empty=skip_empty != 0,
      energy_intensity=energy != 0,
      tier_name?=tier_opt,
      min_pitch~,
      pitch_floor~,
      pitch_ceiling~,
      max_num_formants~,
      max_formant_freq~,
      use_formant_tracking=use_formant_tracking != 0,
    )
    let sb = StringBuilder()
    sb <+ "{\"segments\": ["
    for i, seg in segs {
      if i > 0 {
        sb <+ ", "
      }
      sb <+ "{\"tierName\": "
      push_json_string(sb, seg.tier_name)
      sb <+ ", \"index\": \{seg.index}, \"label\": "
      push_json_string(sb, seg.label)
      sb <+
        ", \"xmin\": \{fmt_num(seg.xmin)}, \"xmax\": \{fmt_num(seg.xmax)}, \"duration\": \{fmt_num(seg.duration)}"
      sb <+
        ", \"f0Mean\": \{fmt_opt_double(seg.f0_mean)}, \"f0Min\": \{fmt_opt_double(seg.f0_min)}, \"f0Max\": \{fmt_opt_double(seg.f0_max)}, \"f0Sd\": \{fmt_opt_double(seg.f0_sd)}"
      sb <+ ", \"voicedFraction\": \{fmt_num(seg.voiced_fraction)}"
      sb <+
        ", \"f1Mean\": \{fmt_opt_double(seg.f1_mean)}, \"f2Mean\": \{fmt_opt_double(seg.f2_mean)}, \"f3Mean\": \{fmt_opt_double(seg.f3_mean)}"
      sb <+
        ", \"intensityMean\": \{fmt_opt_double(seg.intensity_mean)}, \"intensityMax\": \{fmt_opt_double(seg.intensity_max)}"
      sb <+ ", \"trajectory\": ["
      for j, pt in seg.trajectory {
        if j > 0 {
          sb <+ ", "
        }
        sb <+
          "{\"proportion\": \{fmt_num(pt.proportion)}, \"time\": \{fmt_num(pt.time)}, \"f0\": \{fmt_opt_double(pt.f0)}, \"f1\": \{fmt_opt_double(pt.f1)}, \"f2\": \{fmt_opt_double(pt.f2)}, \"f3\": \{fmt_opt_double(pt.f3)}, \"intensity\": \{fmt_opt_double(pt.intensity)}}"
      }
      sb <+ "]}"
    }
    sb <+ "]}"
    sb.to_string()
  } catch {
    @ngan.TextGridError::InvalidFormat(line~, message~) => {
      let sb = StringBuilder()
      sb <+ "{\"error\": "
      push_json_string(sb, "TextGrid line \{line}: \{message}")
      sb <+ "}"
      sb.to_string()
    }
  }
}

///|
/// Copy the latest `window_samples` from the ring buffer into the active
/// sample buffer and return a low-latency single-frame acoustic estimate
/// centered on the sliding window.
#export_name("ring_analyze_frame_json")
pub fn ring_analyze_frame_json(
  fs : Double,
  window_samples : Int32,
  min_pitch : Double,
  pitch_floor : Double,
  pitch_ceiling : Double,
  max_num_formants : Int32,
  max_formant_freq : Double,
) -> String {
  let n = window_samples.max(0).min(state.ring_count)
  if n <= 0 || fs <= 0.0 {
    let _ = ring_copy_recent(window_samples)
    return "{\"time\": 0.0, \"totalSamples\": \{state.ring_total}, \"windowSamples\": 0, \"windowDuration\": 0.0, \"rms\": 0.0, \"intensityDb\": null, \"pitch\": {\"frequency\": null, \"strength\": 0.0}, \"formants\": []}"
  }
  let ctx = prepare_ring_frame(n, fs)
  let mut sum_sq = 0.0
  for i in 0..<n {
    let x = state.samples[i]
    sum_sq += x * x
  }
  let rms = (sum_sq / n.to_double()).sqrt()
  let it = ctx.intensity(min_pitch~)
  let pt = ctx.pitch_ac(pitch_floor~, pitch_ceiling~)
  let ft = ctx.formants(max_num_formants~, max_formant_freq~)
  let center_time = ((state.ring_total - n).to_double() + 0.5 * n.to_double()) /
    fs
  let window_duration = n.to_double() / fs
  let sb = StringBuilder()
  sb <+
    "{\"time\": \{fmt_num(center_time)}, \"totalSamples\": \{state.ring_total}, \"windowSamples\": \{n}, \"windowDuration\": \{fmt_num(window_duration)}, \"rms\": \{fmt_num(rms)}, \"intensityDb\": "
  if it.values.length() > 0 {
    sb.write_string(fmt_num(it.values[it.values.length() / 2]))
  } else {
    sb <+ "null"
  }
  sb <+ ", \"pitch\": "
  if pt.frames.length() > 0 {
    let fr = pt.frames[pt.frames.length() / 2]
    sb <+
      "{\"frequency\": \{fmt_opt_double(fr.frequency)}, \"strength\": \{fmt_num(fr.strength)}}"
  } else {
    sb <+ "{\"frequency\": null, \"strength\": 0.0}"
  }
  sb <+ ", \"formants\": ["
  if ft.frames.length() > 0 {
    let frame = ft.frames[ft.frames.length() / 2]
    for j, v in frame.formants {
      if j > 0 {
        sb <+ ", "
      }
      sb <+
        "{\"frequency\": \{fmt_num(v.frequency)}, \"bandwidth\": \{fmt_num(v.bandwidth)}}"
    }
  }
  sb <+ "]}"
  sb.to_string()
}

///|
/// Parse "v0 v1 v2 ..." into a sample array; unparsable fields read 0.
fn parse_samples(csv : String) -> FixedArray[Double] {
  let parts : Array[Double] = []
  for part in csv.split(" ") {
    if part.length() > 0 {
      parts.push(@string.parse_double(part) catch { _ => 0.0 })
    }
  }
  let out = FixedArray::make(parts.length(), 0.0)
  for i in 0..<parts.length() {
    out[i] = parts[i]
  }
  out
}

///|
/// Analyze a CSV of PCM samples ("v0 v1 v2 ..." recorded at `fs` Hz)
/// with ngan's Praat defaults and return a JSON object with an
/// `intensity` tier, a `pitch` track (`f` is null for unvoiced frames),
/// a `formants` list, and a `spectrogram` in dB relative to the maximum
/// (time axis downsampled to at most 400 columns, values quantized to
/// 0.1 dB).
#export_name("analyze_csv")
pub fn analyze_csv(samples_csv : String, fs : Double) -> String {
  let samples = parse_samples(samples_csv)
  let it = @ngan.intensity(samples, sample_rate=fs)
  let pt = @ngan.pitch_ac(samples, sample_rate=fs)
  let ft = @ngan.formants(samples, sample_rate=fs)
  let sg = @ngan.spectrogram(samples, sample_rate=fs)
  let sb = StringBuilder()
  sb <+ "{\n\"intensity\": {\"t1\": \{it.t1}, \"dt\": \{it.dt}, \"values\": ["
  for i in 0..<it.values.length() {
    if i > 0 {
      sb <+ ", "
    }
    sb <+ "\{it.values[i]}"
  }
  sb <+ "]},\n\"pitch\": ["
  for i, fr in pt.frames {
    if i > 0 {
      sb <+ ", "
    }
    if fr.frequency is Some(f) {
      sb <+ "[\{fr.time}, \{f}, \{fr.strength}]"
    } else {
      sb <+ "[\{fr.time}, null, \{fr.strength}]"
    }
  }
  sb <+ "],\n\"formants\": ["
  for i, frame in ft.frames {
    if i > 0 {
      sb <+ ", "
    }
    sb <+ "[\{frame.time}, ["
    for j, v in frame.formants {
      if j > 0 {
        sb <+ ", "
      }
      sb <+ "[\{v.frequency}, \{v.bandwidth}]"
    }
    sb <+ "]]"
  }
  sb <+ "],\n\"spectrogram\": {"
  let nt = sg.number_of_time_frames
  let nf = sg.number_of_frequency_bands
  let mut stride = 1
  while nt > 400 * stride {
    stride *= 2
  }
  let nt_out = if nt > 0 { (nt - 1) / stride + 1 } else { 0 }
  sb <+
    "\"t1\": \{sg.t1}, \"dt\": \{sg.dt * stride.to_double()}, \"nt\": \{nt_out}"
  sb <+ ", \"f1\": \{sg.f1}, \"df\": \{sg.df}, \"nf\": \{nf}"
  let max_p = sg.max_power()
  sb <+ ", \"db\": ["
  for col in 0..<nt_out {
    if col > 0 {
      sb <+ ", "
    }
    sb <+ "["
    // Average the linear power over the stride frames before converting
    // to dB: plain subsampling aliases the glottal-pulse striations.
    let f_start = col * stride
    let f_end = if f_start + stride < nt { f_start + stride } else { nt }
    let span = (f_end - f_start).to_double()
    for band in 0..<nf {
      if band > 0 {
        sb <+ ", "
      }
      let mut sum = 0.0
      for fr in f_start..<f_end {
        sum += sg.power[band * nt + fr]
      }
      let p = sum / span
      let db = if max_p > 0.0 && p > 0.0 {
        10.0 * @math.log10(p / max_p)
      } else {
        -300.0
      }
      sb <+ "\{(db * 10.0).floor() / 10.0}"
    }
    sb <+ "]"
  }
  sb <+ "]}}\n"
  sb.to_string()
}

///|
/// Zero-JSON flat readout for `To Intensity...`: stores `it.values` directly in
/// `state.out_matrix` and returns compact metadata JSON.
#export_name("analyze_intensity_flat_json")
pub fn analyze_intensity_flat_json(
  fs : Double,
  min_pitch : Double,
  time_step : Double,
  subtract_mean : Int32,
) -> String {
  let it = get_context(fs).intensity(
    min_pitch~,
    time_step~,
    subtract_mean=subtract_mean != 0,
  )
  state.out_matrix = it.values
  "{\"t1\": \{fmt_num(it.t1)}, \"dt\": \{fmt_num(it.dt)}, \"len\": \{it.values.length()}}"
}

///|
fn pack_pitch_tier_flat(pt : @ngan.PitchTier) -> String {
  let n = pt.frames.length()
  let buf = FixedArray::make(n * 2, nan_val)
  for i, fr in pt.frames {
    let base = i * 2
    buf[base] = match fr.frequency {
      Some(f) => f
      None => nan_val
    }
    buf[base + 1] = fr.strength
  }
  state.out_matrix = buf
  "{\"t1\": \{fmt_num(pt.t1)}, \"dt\": \{fmt_num(pt.dt)}, \"n\": \{n}}"
}

///|
/// Zero-JSON flat readout for `To Pitch (ac/cc/filtered_ac)...`: stores
/// interleaved `[freq_or_NaN, strength]` pairs in `state.out_matrix`.
#export_name("analyze_pitch_flat_json")
pub fn analyze_pitch_flat_json(
  fs : Double,
  time_step : Double,
  pitch_floor : Double,
  pitch_ceiling : Double,
  max_candidates : Int32,
  voicing_threshold : Double,
  silence_threshold : Double,
  octave_cost : Double,
  octave_jump_cost : Double,
  voiced_unvoiced_cost : Double,
  use_cc : Int32,
) -> String {
  let ctx = get_context(fs)
  let pt = if use_cc == 1 {
    ctx.pitch_cc(
      time_step~,
      pitch_floor~,
      pitch_ceiling~,
      max_candidates~,
      voicing_threshold~,
      silence_threshold~,
      octave_cost~,
      octave_jump_cost~,
      voiced_unvoiced_cost~,
    )
  } else if use_cc == 2 {
    ctx.pitch_filtered_ac(
      time_step~,
      pitch_floor~,
      pitch_ceiling~,
      max_candidates~,
      voicing_threshold~,
      silence_threshold~,
      octave_cost~,
      octave_jump_cost~,
      voiced_unvoiced_cost~,
    )
  } else {
    ctx.pitch_ac(
      time_step~,
      pitch_floor~,
      pitch_ceiling~,
      max_candidates~,
      voicing_threshold~,
      silence_threshold~,
      octave_cost~,
      octave_jump_cost~,
      voiced_unvoiced_cost~,
    )
  }
  pack_pitch_tier_flat(pt)
}

///|
/// Zero-JSON flat readout for Praat 6.4+ `To Pitch (filtered ac)...`.
#export_name("analyze_pitch_filtered_ac_flat_json")
pub fn analyze_pitch_filtered_ac_flat_json(
  fs : Double,
  time_step : Double,
  pitch_floor : Double,
  pitch_ceiling : Double,
  max_candidates : Int32,
  very_accurate : Int32,
  attenuation_at_top : Double,
  voicing_threshold : Double,
  silence_threshold : Double,
  octave_cost : Double,
  octave_jump_cost : Double,
  voiced_unvoiced_cost : Double,
) -> String {
  let pt = get_context(fs).pitch_filtered_ac(
    time_step~,
    pitch_floor~,
    pitch_ceiling~,
    max_candidates~,
    very_accurate=very_accurate != 0,
    attenuation_at_top~,
    voicing_threshold~,
    silence_threshold~,
    octave_cost~,
    octave_jump_cost~,
    voiced_unvoiced_cost~,
  )
  pack_pitch_tier_flat(pt)
}

///|
/// Zero-JSON flat readout for `To Formant (burg)...` (+ optional tracking):
/// stores per-frame formant counts in `state.out_i32` and flattened
/// `[frequency, bandwidth]` pairs in `state.out_matrix`.
#export_name("analyze_formants_flat_json")
pub fn analyze_formants_flat_json(
  fs : Double,
  time_step : Double,
  max_num_formants : Int32,
  max_formant_freq : Double,
  window_length : Double,
  pre_emphasis_from : Double,
  track : Int32,
  num_tracks : Int32,
  ref_f1 : Double,
  ref_f2 : Double,
  ref_f3 : Double,
  ref_f4 : Double,
  ref_f5 : Double,
) -> String {
  let raw = get_context(fs).formants(
    time_step~,
    max_num_formants~,
    max_formant_freq~,
    window_length~,
    pre_emphasis_from~,
  )
  let ft = if track != 0 {
    @ngan.track_formants(
      raw,
      num_tracks~,
      ref_f1~,
      ref_f2~,
      ref_f3~,
      ref_f4~,
      ref_f5~,
    )
  } else {
    raw
  }
  let n = ft.frames.length()
  let counts = FixedArray::make(n, 0)
  let mut total_peaks = 0
  for i, frame in ft.frames {
    let k = frame.formants.length()
    counts[i] = k
    total_peaks += k
  }
  let buf = FixedArray::make(total_peaks * 2, 0.0)
  let mut off = 0
  for frame in ft.frames {
    for v in frame.formants {
      buf[off] = v.frequency
      buf[off + 1] = v.bandwidth
      off += 2
    }
  }
  state.out_i32 = counts
  state.out_matrix = buf
  "{\"t1\": \{fmt_num(ft.t1)}, \"dt\": \{fmt_num(ft.dt)}, \"n\": \{n}, \"totalPeaks\": \{total_peaks}}"
}

///|
/// Zero-JSON flat readout for `To Harmonicity (ac/cc)...`: stores dB values
/// (`NaN` for unvoiced/undefined) in `state.out_matrix`.
#export_name("analyze_harmonicity_flat_json")
pub fn analyze_harmonicity_flat_json(
  fs : Double,
  time_step : Double,
  min_pitch : Double,
  silence_threshold : Double,
  periods_per_window : Double,
  use_cc : Int32,
) -> String {
  let ctx = get_context(fs)
  let ht = if use_cc != 0 {
    ctx.harmonicity_cc(
      time_step~,
      min_pitch~,
      silence_threshold~,
      periods_per_window~,
    )
  } else {
    ctx.harmonicity_ac(
      time_step~,
      min_pitch~,
      silence_threshold~,
      periods_per_window~,
    )
  }
  let n = ht.values.length()
  let buf = FixedArray::make(n, nan_val)
  for i, v in ht.values {
    match v {
      Some(x) => if x > -200.0 && !x.is_nan() && !x.is_inf() { buf[i] = x }
      None => ()
    }
  }
  state.out_matrix = buf
  "{\"t1\": \{fmt_num(ht.t1)}, \"dt\": \{fmt_num(ht.dt)}, \"len\": \{n}}"
}

///|
/// Zero-JSON flat readout for `To MFCC...`: stores `[c0, c1, ..., c_nc]` per
/// frame in `state.out_matrix` (total length `n * (1 + nc)`).
#export_name("analyze_mfcc_flat_json")
pub fn analyze_mfcc_flat_json(
  fs : Double,
  number_of_coefficients : Int32,
  window_length : Double,
  time_step : Double,
  position_of_first_filter : Double,
  distance_between_filters : Double,
  maximum_frequency : Double,
) -> String {
  let m = get_context(fs).mfcc(
    number_of_coefficients~,
    window_length~,
    time_step~,
    position_of_first_filter~,
    distance_between_filters~,
    maximum_frequency~,
  )
  let n = m.frames.length()
  let nc = if n > 0 { m.frames[0].coeffs.length() } else { 0 }
  let stride = 1 + nc
  let buf = FixedArray::make(n * stride, 0.0)
  for i, fr in m.frames {
    let base = i * stride
    buf[base] = fr.c0
    for j in 0..<nc {
      buf[base + 1 + j] = fr.coeffs[j]
    }
  }
  state.out_matrix = buf
  "{\"t1\": \{fmt_num(m.t1)}, \"dt\": \{fmt_num(m.dt)}, \"fminMel\": \{fmt_num(m.fmin_mel)}, \"fmaxMel\": \{fmt_num(m.fmax_mel)}, \"n\": \{n}, \"nc\": \{nc}}"
}

///|
/// Zero-JSON flat readout for Voice Report: stores `vr.pulses` directly in
/// `state.out_matrix` and returns only scalar metrics as compact JSON.
#export_name("analyze_voice_chunk_json")
pub fn analyze_voice_chunk_json(
  fs : Double,
  pitch_floor : Double,
  pitch_ceiling : Double,
  max_period_factor : Double,
  max_amplitude_factor : Double,
  use_filtered_ac : Int32,
  start : Double,
  end : Double,
) -> String {
  let totals = @ngan.VoiceTotals::new(start, end)
  let report = get_context(fs).voice_report(
    pitch_floor~,
    pitch_ceiling~,
    max_period_factor~,
    max_amplitude_factor~,
    use_filtered_ac=use_filtered_ac != 0,
    totals~,
  )
  state.out_matrix = report.pulses
  ToJson::to_json(totals).stringify()
}

///|
#export_name("analyze_voice_report_flat_json")
pub fn analyze_voice_report_flat_json(
  fs : Double,
  pitch_floor : Double,
  pitch_ceiling : Double,
  max_period_factor : Double,
  max_amplitude_factor : Double,
  use_filtered_ac : Int32,
) -> String {
  let vr = get_context(fs).voice_report(
    pitch_floor~,
    pitch_ceiling~,
    max_period_factor~,
    max_amplitude_factor~,
    use_filtered_ac=use_filtered_ac != 0,
  )
  state.out_matrix = vr.pulses
  let sb = StringBuilder()
  sb <+ "{\"numPulses\": \{vr.pulses.length()}"
  sb <+ ", \"meanPitchHz\": \{fmt_opt_double(vr.mean_pitch_hz)}"
  sb <+ ", \"meanHnrDb\": \{fmt_opt_double(vr.mean_hnr_db)}"
  sb <+
    ", \"fractionLocallyUnvoiced\": \{fmt_num(vr.fraction_locally_unvoiced)}"
  sb <+ ", \"numberOfVoiceBreaks\": \{vr.number_of_voice_breaks}"
  sb <+ ", \"degreeOfVoiceBreaks\": \{fmt_num(vr.degree_of_voice_breaks)}"
  sb <+
    ", \"jitter\": {\"localRel\": \{fmt_opt_double(vr.jitter.local_rel)}, \"localAbs\": \{fmt_opt_double(vr.jitter.local_abs)}, \"rap\": \{fmt_opt_double(vr.jitter.rap)}, \"ppq5\": \{fmt_opt_double(vr.jitter.ppq5)}, \"ddp\": \{fmt_opt_double(vr.jitter.ddp)}}"
  sb <+
    ", \"shimmer\": {\"localRel\": \{fmt_opt_double(vr.shimmer.local_rel)}, \"localDb\": \{fmt_opt_double(vr.shimmer.local_db)}, \"apq3\": \{fmt_opt_double(vr.shimmer.apq3)}, \"apq5\": \{fmt_opt_double(vr.shimmer.apq5)}, \"apq11\": \{fmt_opt_double(vr.shimmer.apq11)}, \"dda\": \{fmt_opt_double(vr.shimmer.dda)}}"
  sb <+ "}"
  sb.to_string()
}

///|
/// Zero-JSON flat readout for `To Ltas...` + `Get centre of gravity...`:
/// stores `ltas_res.values` directly in `state.out_matrix`.
#export_name("analyze_spectral_flat_json")
pub fn analyze_spectral_flat_json(
  fs : Double,
  bandwidth : Double,
  power : Double,
  fmin : Double,
  fmax : Double,
) -> String {
  let ctx = get_context(fs)
  let ltas_res = ctx.ltas(bandwidth~)
  let (cog, weight) = ctx.centroid_with_weight(power~, fmin~, fmax~)
  state.out_matrix = ltas_res.values
  "{\"f1\": \{fmt_num(ltas_res.f1)}, \"df\": \{fmt_num(ltas_res.df)}, \"len\": \{ltas_res.values.length()}, \"centerOfGravityHz\": \{fmt_opt_double(cog)}, \"centerOfGravityWeight\": \{fmt_num(weight)}}"
}
