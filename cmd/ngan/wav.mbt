// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

// Pure MoonBit RIFF/WAVE decoder and encoder for the native CLI.
// Supports PCM (8/16/24/32-bit), IEEE Float (32/64-bit), and
// WAVE_FORMAT_EXTENSIBLE, with channel selection or mono downmix.

///|
#derive(Eq, Debug)
pub(all) enum WavEncoding {
  Pcm
  IeeeFloat
}

///|
pub fn WavEncoding::label(self : WavEncoding) -> String {
  match self {
    Pcm => "pcm"
    IeeeFloat => "ieee_float"
  }
}

///|
#derive(Eq, Debug)
pub(all) enum ChannelMode {
  Mix
  Channel(Int32)
}

///|
pub(all) struct WavData {
  sample_rate : Double
  channels : Int32
  bits_per_sample : Int32
  encoding : WavEncoding
  num_frames : Int32
  samples : FixedArray[Double]
}

///|
pub(all) suberror WavError {
  InvalidWav(String)
}

///|
pub fn WavError::message(self : WavError) -> String {
  match self {
    InvalidWav(msg) => msg
  }
}

///|
fn read_u16_le(bytes : Bytes, off : Int32) -> Int32 {
  bytes[off].to_int() | (bytes[off + 1].to_int() << 8)
}

///|
fn read_i16_le(bytes : Bytes, off : Int32) -> Int32 {
  let u = read_u16_le(bytes, off)
  if u >= 0x8000 {
    u - 0x10000
  } else {
    u
  }
}

///|
fn read_i24_le(bytes : Bytes, off : Int32) -> Int32 {
  let u = bytes[off].to_int() |
    (bytes[off + 1].to_int() << 8) |
    (bytes[off + 2].to_int() << 16)
  if u >= 0x800000 {
    u - 0x1000000
  } else {
    u
  }
}

///|
fn read_u32_le(bytes : Bytes, off : Int32) -> UInt32 {
  bytes[off].to_int().reinterpret_as_uint() |
  (bytes[off + 1].to_int().reinterpret_as_uint() << 8) |
  (bytes[off + 2].to_int().reinterpret_as_uint() << 16) |
  (bytes[off + 3].to_int().reinterpret_as_uint() << 24)
}

///|
fn read_u64_le(bytes : Bytes, off : Int32) -> UInt64 {
  let lo = read_u32_le(bytes, off).to_uint64()
  let hi = read_u32_le(bytes, off + 4).to_uint64()
  lo | (hi << 32)
}

///|
fn matches_fourcc(bytes : Bytes, off : Int32, tag : Bytes) -> Bool {
  if off < 0 || off + 4 > bytes.length() {
    return false
  }
  bytes[off] == tag[0] &&
  bytes[off + 1] == tag[1] &&
  bytes[off + 2] == tag[2] &&
  bytes[off + 3] == tag[3]
}

///|
fn decode_sample(
  bytes : Bytes,
  off : Int32,
  encoding : WavEncoding,
  bits_per_sample : Int32,
) -> Double {
  match encoding {
    Pcm =>
      match bits_per_sample {
        8 => (bytes[off].to_int().to_double() - 128.0) / 128.0
        16 => read_i16_le(bytes, off).to_double() / 32768.0
        24 => read_i24_le(bytes, off).to_double() / 8388608.0
        32 =>
          read_u32_le(bytes, off).reinterpret_as_int().to_double() /
          2147483648.0
        _ => 0.0
      }
    IeeeFloat =>
      match bits_per_sample {
        32 => Float::reinterpret_from_uint(read_u32_le(bytes, off)).to_double()
        64 => read_u64_le(bytes, off).reinterpret_as_double()
        _ => 0.0
      }
  }
}

///|
fn is_standard_wav_guid_tail(bytes : Bytes, off : Int32) -> Bool {
  // Tail of KSDATAFORMAT_SUBTYPE_{PCM,IEEE_FLOAT}:
  // 00 00 00 00 10 00 80 00 00 AA 00 38 9B 71 (bytes 2..16 of GUID)
  let tail : Bytes = b"\x00\x00\x00\x00\x10\x00\x80\x00\x00\xAA\x00\x38\x9B\x71"
  for i in 0..<14 {
    if bytes[off + 2 + i] != tail[i] {
      return false
    }
  }
  true
}

///|
/// Decode a RIFF/WAVE byte buffer into normalized `[-1.0, 1.0]` mono samples.
pub fn decode_wav(
  bytes : Bytes,
  channel~ : ChannelMode = Mix,
) -> WavData raise WavError {
  let len = bytes.length()
  if len < 12 {
    raise InvalidWav("file is too short to be a WAV file (\{len} bytes)")
  }
  if !matches_fourcc(bytes, 0, b"RIFF") || !matches_fourcc(bytes, 8, b"WAVE") {
    raise InvalidWav("missing RIFF/WAVE header")
  }
  let mut has_fmt = false
  let mut encoding : WavEncoding = Pcm
  let mut channels : Int32 = 0
  let mut sample_rate : Double = 0.0
  let mut block_align : Int32 = 0
  let mut bits_per_sample : Int32 = 0
  let mut data_off : Int32 = -1
  let mut data_len : Int32 = 0
  let mut pos : Int32 = 12
  while pos + 8 <= len {
    let chunk_size_u = read_u32_le(bytes, pos + 4)
    let chunk_start = pos + 8
    let avail = len - chunk_start
    let chunk_size = if chunk_size_u > avail.reinterpret_as_uint() {
      avail
    } else {
      chunk_size_u.reinterpret_as_int()
    }
    if matches_fourcc(bytes, pos, b"fmt ") {
      if chunk_size < 16 {
        raise InvalidWav("fmt chunk is too short (\{chunk_size} bytes)")
      }
      let fmt_tag = read_u16_le(bytes, chunk_start)
      channels = read_u16_le(bytes, chunk_start + 2)
      let sr_u = read_u32_le(bytes, chunk_start + 4)
      sample_rate = sr_u.to_double()
      block_align = read_u16_le(bytes, chunk_start + 12)
      bits_per_sample = read_u16_le(bytes, chunk_start + 14)
      if fmt_tag == 1 {
        encoding = Pcm
      } else if fmt_tag == 3 {
        encoding = IeeeFloat
      } else if fmt_tag == 0xFFFE {
        if chunk_size < 40 {
          raise InvalidWav(
            "WAVE_FORMAT_EXTENSIBLE fmt chunk too short (\{chunk_size} bytes)",
          )
        }
        let guid_off = chunk_start + 24
        let sub_tag = read_u16_le(bytes, guid_off)
        if !is_standard_wav_guid_tail(bytes, guid_off) {
          raise InvalidWav("unsupported WAVE_FORMAT_EXTENSIBLE subformat GUID")
        }
        if sub_tag == 1 {
          encoding = Pcm
        } else if sub_tag == 3 {
          encoding = IeeeFloat
        } else {
          raise InvalidWav(
            "unsupported WAVE_FORMAT_EXTENSIBLE subformat tag \{sub_tag}",
          )
        }
      } else {
        raise InvalidWav(
          "unsupported WAV format tag \{fmt_tag} (only PCM=1 and IEEE float=3 are supported)",
        )
      }
      has_fmt = true
    } else if matches_fourcc(bytes, pos, b"data") {
      data_off = chunk_start
      data_len = chunk_size
    }
    // Chunks are word-aligned (padded by 1 byte if chunk_size is odd).
    let padded = if (chunk_size & 1) == 1 && chunk_start + chunk_size < len {
      chunk_size + 1
    } else {
      chunk_size
    }
    pos = chunk_start + padded
  }
  if !has_fmt {
    raise InvalidWav("missing fmt chunk in WAV file")
  }
  if data_off < 0 {
    raise InvalidWav("missing data chunk in WAV file")
  }
  if channels <= 0 {
    raise InvalidWav("invalid channel count: \{channels}")
  }
  if sample_rate <= 0.0 {
    raise InvalidWav("invalid sample rate: \{sample_rate}")
  }
  let valid_bps = match encoding {
    Pcm =>
      bits_per_sample == 8 ||
      bits_per_sample == 16 ||
      bits_per_sample == 24 ||
      bits_per_sample == 32
    IeeeFloat => bits_per_sample == 32 || bits_per_sample == 64
  }
  if !valid_bps {
    raise InvalidWav(
      "unsupported bit depth \{bits_per_sample} for \{encoding.label()} WAV",
    )
  }
  let bytes_per_sample = bits_per_sample / 8
  let expected_align = channels * bytes_per_sample
  let frame_stride = if block_align >= expected_align {
    block_align
  } else {
    expected_align
  }
  if frame_stride <= 0 {
    raise InvalidWav("invalid block alignment: \{block_align}")
  }
  match channel {
    Channel(ch) =>
      if ch < 1 || ch > channels {
        raise InvalidWav(
          "channel \{ch} out of range for \{channels}-channel audio (1..\{channels})",
        )
      }
    Mix => ()
  }
  let num_frames = data_len / frame_stride
  let samples : FixedArray[Double] = FixedArray::make(num_frames, 0.0)
  match channel {
    Channel(ch) => {
      let ch_off = (ch - 1) * bytes_per_sample
      for i in 0..<num_frames {
        let off = data_off + i * frame_stride + ch_off
        samples[i] = decode_sample(bytes, off, encoding, bits_per_sample)
      }
    }
    Mix =>
      if channels == 1 {
        for i in 0..<num_frames {
          let off = data_off + i * frame_stride
          samples[i] = decode_sample(bytes, off, encoding, bits_per_sample)
        }
      } else {
        let inv_ch = 1.0 / channels.to_double()
        for i in 0..<num_frames {
          let frame_base = data_off + i * frame_stride
          let mut sum = 0.0
          for c in 0..<channels {
            sum += decode_sample(
              bytes,
              frame_base + c * bytes_per_sample,
              encoding,
              bits_per_sample,
            )
          }
          samples[i] = sum * inv_ch
        }
      }
  }
  { sample_rate, channels, bits_per_sample, encoding, num_frames, samples, }
}

///|
fn write_u16_le(buf : FixedArray[Byte], off : Int32, val : Int32) -> Unit {
  buf[off] = (val & 0xFF).to_byte()
  buf[off + 1] = ((val >> 8) & 0xFF).to_byte()
}

///|
fn write_u32_le(buf : FixedArray[Byte], off : Int32, val : UInt32) -> Unit {
  buf[off] = (val & 0xFFU).reinterpret_as_int().to_byte()
  buf[off + 1] = ((val >> 8) & 0xFFU).reinterpret_as_int().to_byte()
  buf[off + 2] = ((val >> 16) & 0xFFU).reinterpret_as_int().to_byte()
  buf[off + 3] = ((val >> 24) & 0xFFU).reinterpret_as_int().to_byte()
}

///|
fn write_fourcc(buf : FixedArray[Byte], off : Int32, tag : Bytes) -> Unit {
  for i in 0..<4 {
    buf[off + i] = tag[i]
  }
}

///|
/// Encode mono normalized samples to a RIFF/WAVE file (16-bit PCM or 32-bit IEEE float).
pub fn encode_wav(
  samples : FixedArray[Double],
  sample_rate : Double,
  bits_per_sample~ : Int32 = 16,
) -> Bytes raise WavError {
  if sample_rate <= 0.0 {
    raise InvalidWav("invalid sample rate: \{sample_rate}")
  }
  if bits_per_sample != 16 && bits_per_sample != 32 {
    raise InvalidWav(
      "unsupported output bit depth \{bits_per_sample} (supported: 16, 32)",
    )
  }
  let n = samples.length()
  let bytes_per_sample = bits_per_sample / 8
  let data_bytes = n * bytes_per_sample
  let total_bytes = 44 + data_bytes
  let buf : FixedArray[Byte] = FixedArray::make(total_bytes, b'\x00')
  let sr_u = (sample_rate + 0.5).to_int().reinterpret_as_uint()
  let fmt_tag = if bits_per_sample == 32 { 3 } else { 1 }
  write_fourcc(buf, 0, b"RIFF")
  write_u32_le(buf, 4, (total_bytes - 8).reinterpret_as_uint())
  write_fourcc(buf, 8, b"WAVE")
  write_fourcc(buf, 12, b"fmt ")
  write_u32_le(buf, 16, 16U)
  write_u16_le(buf, 20, fmt_tag)
  write_u16_le(buf, 22, 1)
  write_u32_le(buf, 24, sr_u)
  write_u32_le(buf, 28, sr_u * bytes_per_sample.reinterpret_as_uint())
  write_u16_le(buf, 32, bytes_per_sample)
  write_u16_le(buf, 34, bits_per_sample)
  write_fourcc(buf, 36, b"data")
  write_u32_le(buf, 40, data_bytes.reinterpret_as_uint())
  if bits_per_sample == 16 {
    for i in 0..<n {
      let mut x = samples[i]
      if x.is_nan() {
        x = 0.0
      } else if x > 1.0 {
        x = 1.0
      } else if x < -1.0 {
        x = -1.0
      }
      let scaled = if x >= 0.0 {
        (x * 32767.0 + 0.5).to_int()
      } else {
        (x * 32768.0 - 0.5).to_int()
      }
      let clamped = if scaled > 32767 {
        32767
      } else if scaled < -32768 {
        -32768
      } else {
        scaled
      }
      write_u16_le(buf, 44 + i * 2, clamped)
    }
  } else {
    for i in 0..<n {
      let x = if samples[i].is_nan() { 0.0 } else { samples[i] }
      let u = Float::from_double(x).reinterpret_as_uint()
      write_u32_le(buf, 44 + i * 4, u)
    }
  }
  Bytes::from_array(buf)
}
