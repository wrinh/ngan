// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

///|
fn synth_test_vowel(
  sample_rate : Double,
  duration_s : Double,
) -> FixedArray[Double] {
  let n = (sample_rate * duration_s).to_int()
  let x : FixedArray[Double] = FixedArray::make(n, 0.0)
  let period = (sample_rate / 220.0 + 0.5).to_int()
  let r1 = @math.exp(-@math.PI * 120.0 / sample_rate)
  let t1 = 6.283185307179586476925 * 500.0 / sample_rate
  let s1a = -2.0 * r1 * @math.cos(t1)
  let s2 = r1 * r1
  let t2 = 6.283185307179586476925 * 1500.0 / sample_rate
  let s1b = -2.0 * r1 * @math.cos(t2)
  let a1 = s1a + s1b
  let a2 = s1a * s1b + 2.0 * s2
  let a3 = (s1a + s1b) * s2
  let a4 = s2 * s2
  for i in 0..<n {
    let k = i % period
    let pulse = @math.exp(-k.to_double() * 0.15) * 0.4
    let xm1 = if i >= 1 { x[i - 1] } else { 0.0 }
    let xm2 = if i >= 2 { x[i - 2] } else { 0.0 }
    let xm3 = if i >= 3 { x[i - 3] } else { 0.0 }
    let xm4 = if i >= 4 { x[i - 4] } else { 0.0 }
    x[i] = -a1 * xm1 - a2 * xm2 - a3 * xm3 - a4 * xm4 + pulse
  }
  let mut k = n - 1
  while k >= 1 {
    x[k] -= x[k - 1]
    k -= 1
  }
  let mut peak = 0.0
  for i in 0..<n {
    let ax = if x[i] < 0.0 { -x[i] } else { x[i] }
    if ax > peak {
      peak = ax
    }
  }
  if peak > 0.0 {
    let gain = 0.8 / peak
    for i in 0..<n {
      x[i] *= gain
    }
  }
  x
}

///|
fn make_wav_header_custom(
  fmt_tag : Int32,
  channels : Int32,
  sample_rate : Int32,
  bits_per_sample : Int32,
  data : Array[Byte],
  extra_junk~ : Bool = false,
) -> Bytes {
  let bytes_per_sample = bits_per_sample / 8
  let block_align = channels * bytes_per_sample
  let byte_rate = sample_rate * block_align
  let out : Array[Byte] = []
  let push_fourcc = fn(tag : Bytes) {
    for i in 0..<4 {
      out.push(tag[i])
    }
  }
  let push_u16 = fn(v : Int32) {
    out.push((v & 0xFF).to_byte())
    out.push(((v >> 8) & 0xFF).to_byte())
  }
  let push_u32 = fn(v : Int32) {
    out.push((v & 0xFF).to_byte())
    out.push(((v >> 8) & 0xFF).to_byte())
    out.push(((v >> 16) & 0xFF).to_byte())
    out.push(((v >> 24) & 0xFF).to_byte())
  }
  let junk_bytes = if extra_junk { 8 + 4 } else { 0 }
  let riff_size = 4 + 24 + junk_bytes + 8 + data.length()
  push_fourcc(b"RIFF")
  push_u32(riff_size)
  push_fourcc(b"WAVE")
  push_fourcc(b"fmt ")
  push_u32(16)
  push_u16(fmt_tag)
  push_u16(channels)
  push_u32(sample_rate)
  push_u32(byte_rate)
  push_u16(block_align)
  push_u16(bits_per_sample)
  if extra_junk {
    push_fourcc(b"JUNK")
    push_u32(3)
    out.push(b'\xAA')
    out.push(b'\xBB')
    out.push(b'\xCC')
    out.push(b'\x00')
  }
  push_fourcc(b"data")
  push_u32(data.length())
  for b in data {
    out.push(b)
  }
  Bytes::from_array(out)
}

///|
fn make_wav_extensible(
  sub_tag : Int32,
  sample_rate : Int32,
  bits_per_sample : Int32,
  data : Array[Byte],
) -> Bytes {
  let bytes_per_sample = bits_per_sample / 8
  let out : Array[Byte] = []
  let push_fourcc = fn(tag : Bytes) {
    for i in 0..<4 {
      out.push(tag[i])
    }
  }
  let push_u16 = fn(v : Int32) {
    out.push((v & 0xFF).to_byte())
    out.push(((v >> 8) & 0xFF).to_byte())
  }
  let push_u32 = fn(v : Int32) {
    out.push((v & 0xFF).to_byte())
    out.push(((v >> 8) & 0xFF).to_byte())
    out.push(((v >> 16) & 0xFF).to_byte())
    out.push(((v >> 24) & 0xFF).to_byte())
  }
  push_fourcc(b"RIFF")
  push_u32(4 + 48 + 8 + data.length())
  push_fourcc(b"WAVE")
  push_fourcc(b"fmt ")
  push_u32(40)
  push_u16(0xFFFE)
  push_u16(1)
  push_u32(sample_rate)
  push_u32(sample_rate * bytes_per_sample)
  push_u16(bytes_per_sample)
  push_u16(bits_per_sample)
  push_u16(22) // cbSize
  push_u16(bits_per_sample) // wValidBitsPerSample
  push_u32(4) // dwChannelMask (mono center)
  // SubFormat GUID: sub_tag (u16 LE) + standard tail
  push_u16(sub_tag)
  let tail : Bytes = b"\x00\x00\x00\x00\x10\x00\x80\x00\x00\xAA\x00\x38\x9B\x71"
  for i in 0..<14 {
    out.push(tail[i])
  }
  push_fourcc(b"data")
  push_u32(data.length())
  for b in data {
    out.push(b)
  }
  Bytes::from_array(out)
}

///|
fn run_in_memory(
  argv : Array[String],
  wav : WavData,
  textgrid_src? : String,
) -> CommandOutput raise {
  let cmd = build_command()
  match @argparse.parse_outcome(cmd, argv=argv[:], env=Map([])) {
    Parsed(root) =>
      match root.subcommand {
        Some((sub_name, sub_matches)) =>
          execute_subcommand(sub_name, sub_matches, root, wav, textgrid_src)
        None => fail("expected subcommand")
      }
    Help(h) => fail("unexpected help: \{h}")
    Version(v) => fail("unexpected version: \{v}")
    Failed(e) => fail("unexpected parse failure: \{e}")
  }
}

///|
test "wav encode/decode 16-bit PCM and 32-bit float round-trip" {
  let orig : FixedArray[Double] = [-1.0, -0.5, 0.0, 0.25, 0.5, 0.9999]
  let bytes16 = encode_wav(orig, 16000.0, bits_per_sample=16)
  let dec16 = decode_wav(bytes16)
  inspect(dec16.sample_rate, content="16000")
  inspect(dec16.channels, content="1")
  inspect(dec16.bits_per_sample, content="16")
  inspect(dec16.encoding.label(), content="pcm")
  inspect(dec16.num_frames, content="6")
  for i in 0..<orig.length() {
    let diff = (dec16.samples[i] - orig[i]).abs()
    assert_true(diff < 1.0e-4)
  }
  let bytes32 = encode_wav(orig, 44100.0, bits_per_sample=32)
  let dec32 = decode_wav(bytes32)
  inspect(dec32.sample_rate, content="44100")
  inspect(dec32.bits_per_sample, content="32")
  inspect(dec32.encoding.label(), content="ieee_float")
  for i in 0..<orig.length() {
    let diff = (dec32.samples[i] - orig[i]).abs()
    assert_true(diff < 1.0e-6)
  }
}

///|
test "wav decode stereo, 8/24-bit PCM, 64-bit float, extensible, and odd JUNK" {
  let push_i16 = fn(arr : Array[Byte], v : Int32) {
    arr.push((v & 0xFF).to_byte())
    arr.push(((v >> 8) & 0xFF).to_byte())
  }
  let data : Array[Byte] = []
  push_i16(data, 16384)
  push_i16(data, -16384)
  push_i16(data, 8192)
  push_i16(data, 24576)
  let wav_bytes = make_wav_header_custom(1, 2, 16000, 16, data, extra_junk=true)
  let mixed = decode_wav(wav_bytes, channel=Mix)
  inspect(mixed.channels, content="2")
  inspect(mixed.num_frames, content="2")
  assert_true(mixed.samples[0].abs() < 1.0e-9)
  assert_true((mixed.samples[1] - 0.5).abs() < 1.0e-9)
  let ch1 = decode_wav(wav_bytes, channel=Channel(1))
  assert_true((ch1.samples[0] - 0.5).abs() < 1.0e-9)
  assert_true((ch1.samples[1] - 0.25).abs() < 1.0e-9)
  let ch2 = decode_wav(wav_bytes, channel=Channel(2))
  assert_true((ch2.samples[0] + 0.5).abs() < 1.0e-9)
  assert_true((ch2.samples[1] - 0.75).abs() < 1.0e-9)
  try decode_wav(wav_bytes, channel=Channel(3)) catch {
    err => assert_true(err.message().contains("out of range"))
  } noraise {
    _ => fail("expected channel out of range error")
  }
  let pcm8 = make_wav_header_custom(1, 1, 8000, 8, [b'\x80', b'\xC0', b'\x40'])
  let dec8 = decode_wav(pcm8)
  assert_true(dec8.samples[0].abs() < 1.0e-9)
  assert_true((dec8.samples[1] - 0.5).abs() < 1.0e-9)
  assert_true((dec8.samples[2] + 0.5).abs() < 1.0e-9)
  let pcm24 = make_wav_header_custom(1, 1, 48000, 24, [
    b'\x00', b'\x00', b'\x40', b'\x00', b'\x00', b'\xC0',
  ])
  let dec24 = decode_wav(pcm24)
  assert_true((dec24.samples[0] - 0.5).abs() < 1.0e-9)
  assert_true((dec24.samples[1] + 0.5).abs() < 1.0e-9)
  // 64-bit IEEE float (-0.25)
  let f64_bits = (-0.25).reinterpret_as_uint64()
  let f64_bytes : Array[Byte] = []
  for s in 0..<8 {
    f64_bytes.push(((f64_bits >> (s * 8)) & 0xFFUL).to_int().to_byte())
  }
  let wav64 = make_wav_header_custom(3, 1, 48000, 64, f64_bytes)
  let dec64 = decode_wav(wav64)
  assert_true((dec64.samples[0] + 0.25).abs() < 1.0e-12)
  // WAVE_FORMAT_EXTENSIBLE (PCM 16-bit)
  let ext_data : Array[Byte] = []
  push_i16(ext_data, 16384)
  let ext_wav = make_wav_extensible(1, 22050, 16, ext_data)
  let dec_ext = decode_wav(ext_wav)
  inspect(dec_ext.sample_rate, content="22050")
  inspect(dec_ext.encoding.label(), content="pcm")
  assert_true((dec_ext.samples[0] - 0.5).abs() < 1.0e-9)
}

///|
test "wav decode invalid inputs raise descriptive errors" {
  try decode_wav(b"short") catch {
    err => assert_true(err.message().contains("too short"))
  } noraise {
    _ => fail("expected error")
  }
  try decode_wav(b"NOT_A_WAV_FILE_HEADER") catch {
    err => assert_true(err.message().contains("RIFF/WAVE"))
  } noraise {
    _ => fail("expected error")
  }
}

///|
test "cli help, version, and core acoustic subcommands" {
  let cmd = build_command()
  match @argparse.parse_outcome(cmd, argv=["--version"], env=Map([])) {
    Version(v) => inspect(v, content="0.6.0")
    _ => fail("expected version")
  }
  match @argparse.parse_outcome(cmd, argv=["--help"], env=Map([])) {
    Help(h) => {
      assert_true(h.contains("pitch"))
      assert_true(h.contains("voice-report"))
      assert_true(h.contains("segments"))
      assert_true(h.contains("psola"))
    }
    _ => fail("expected help")
  }
  let samples = synth_test_vowel(16000.0, 0.5)
  let wav_bytes = encode_wav(samples, 16000.0, bits_per_sample=16)
  let wav = decode_wav(wav_bytes)
  match run_in_memory(["info", "-f", "json", "in.wav"], wav) {
    TextOut(s) => {
      let j = @json.parse(s)
      match j {
        { "sample_rate": Number(16000.0, ..), "encoding": String("pcm"), .. } =>
          ()
        _ => fail("unexpected info json: \{s}")
      }
    }
    _ => fail("expected text")
  }
  match run_in_memory(["pitch", "-m", "ac", "--pretty", "in.wav"], wav) {
    TextOut(s) => {
      let j = @json.parse(s)
      match j {
        { "frames": Array(frames), .. } => assert_true(frames.length() > 10)
        _ => fail("unexpected pitch json")
      }
    }
    _ => fail("expected text")
  }
  match run_in_memory(["pitch", "-m", "cc", "-f", "csv", "in.wav"], wav) {
    TextOut(s) => assert_true(s.has_prefix("time,frequency,strength\n"))
    _ => fail("expected text")
  }
  match
    run_in_memory(["pitch", "-m", "filtered-ac", "-f", "text", "in.wav"], wav) {
    TextOut(s) => assert_true(s.contains("Mean F0:"))
    _ => fail("expected text")
  }
  match run_in_memory(["intensity", "-f", "tsv", "in.wav"], wav) {
    TextOut(s) => assert_true(s.has_prefix("time\tintensity_db\n"))
    _ => fail("expected text")
  }
  match
    run_in_memory(
      ["formants", "--track", "--num-tracks", "2", "-f", "csv", "in.wav"],
      wav,
    ) {
    TextOut(s) => assert_true(s.has_prefix("time,F1,B1,F2,B2"))
    _ => fail("expected text")
  }
  match run_in_memory(["voice-report", "--cpps", "-f", "json", "in.wav"], wav) {
    TextOut(s) => {
      let j = @json.parse(s)
      match j {
        {
          "jitter": Object(_),
          "shimmer": Object(_),
          "cpps_db": Number(_, ..),
          ..
        } => ()
        _ => fail("unexpected voice-report json: \{s}")
      }
    }
    _ => fail("expected text")
  }
  match run_in_memory(["cpps", "in.wav"], wav) {
    TextOut(s) => {
      let j = @json.parse(s)
      match j {
        { "cpps_db": Number(_, ..), .. } => ()
        _ => fail("unexpected cpps json")
      }
    }
    _ => fail("expected text")
  }
  match run_in_memory(["harmonicity", "-m", "ac", "in.wav"], wav) {
    TextOut(s) => {
      let j = @json.parse(s)
      match j {
        { "mean_hnr_db": Number(_, ..), .. } => ()
        _ => fail("unexpected harmonicity json")
      }
    }
    _ => fail("expected text")
  }
  for scale in ["linear", "mel", "bark"] {
    match
      run_in_memory(["spectrogram", "-s", scale, "-f", "text", "in.wav"], wav) {
      TextOut(s) => assert_true(s.contains(scale))
      _ => fail("expected text")
    }
  }
  match run_in_memory(["mfcc", "-c", "12", "-f", "csv", "in.wav"], wav) {
    TextOut(s) => assert_true(s.has_prefix("time,c0,c1,"))
    _ => fail("expected text")
  }
  match run_in_memory(["spectral", "-f", "json", "in.wav"], wav) {
    TextOut(s) => {
      let j = @json.parse(s)
      match j {
        { "center_of_gravity_hz": Number(_, ..), "ltas": Object(_), .. } => ()
        _ => fail("unexpected spectral json")
      }
    }
    _ => fail("expected text")
  }
  match run_in_memory(["silences", "in.wav"], wav) {
    TextOut(s) => assert_true(s.contains("Object class = \"TextGrid\""))
    _ => fail("expected textgrid")
  }
  let tg_src =
    #|File type = "ooTextFile"
    #|Object class = "TextGrid"
    #|xmin = 0
    #|xmax = 0.5
    #|tiers? <exists>
    #|size = 1
    #|item []:
    #|    item [1]:
    #|        class = "IntervalTier"
    #|        name = "vowels"
    #|        xmin = 0
    #|        xmax = 0.5
    #|        intervals: size = 1
    #|        intervals [1]:
    #|            xmin = 0.05
    #|            xmax = 0.45
    #|            text = "a"
  match
    run_in_memory(
      ["segments", "-t", "ann.TextGrid", "-f", "json", "in.wav"],
      wav,
      textgrid_src=tg_src,
    ) {
    TextOut(s) => {
      let j = @json.parse(s)
      match j {
        Array([{ "label": String("a"), "f0_mean": Number(_, ..), .. }]) => ()
        _ => fail("unexpected segments json: \{s}")
      }
    }
    _ => fail("expected text")
  }
  match
    run_in_memory(
      ["psola", "--pitch-shift", "2.0", "--duration-factor", "1.1", "in.wav"],
      wav,
    ) {
    BinaryOut(out_wav) => {
      let decoded = decode_wav(out_wav)
      inspect(decoded.sample_rate, content="16000")
      assert_true(decoded.num_frames > wav.num_frames)
    }
    _ => fail("expected binary wav")
  }
  match run_in_memory(["analyze", "--frames", "in.wav"], wav) {
    TextOut(s) => {
      let j = @json.parse(s)
      match j {
        {
          "audio": Object(_),
          "summary": Object(_),
          "voice_report": Object(_),
          "pitch": Object(_),
          ..
        } => ()
        _ => fail("unexpected analyze json")
      }
    }
    _ => fail("expected text")
  }
  // Validation error paths
  try run_in_memory(["pitch", "-m", "bogus", "in.wav"], wav) catch {
    InvalidArg(msg) => assert_true(msg.contains("unsupported pitch"))
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected InvalidArg")
  }
}
