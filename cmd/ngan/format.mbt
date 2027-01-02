// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

// Output formatters for JSON, CSV, TSV, human-readable text, and TextGrid.

///|
#derive(Eq, Debug)
pub(all) enum OutputFormat {
  Json
  Csv
  Tsv
  Text
  TextGrid
}

///|
fn json_num(x : Double) -> Json {
  if x.is_nan() || x.is_inf() {
    Json::null()
  } else {
    Json::number(x)
  }
}

///|
fn json_int(x : Int32) -> Json {
  Json::number(x.to_double())
}

///|
fn json_opt_num(v : Double?) -> Json {
  match v {
    Some(x) => json_num(x)
    None => Json::null()
  }
}

///|
fn render_json(v : Json, pretty : Bool) -> String {
  if pretty {
    v.stringify(indent=2) + "\n"
  } else {
    v.stringify() + "\n"
  }
}

///|
fn fmt_opt(v : Double?) -> String {
  match v {
    Some(x) => if x.is_nan() || x.is_inf() { "" } else { "\{x}" }
    None => ""
  }
}

///|
fn fmt_opt_text(v : Double?, unit : String) -> String {
  match v {
    Some(x) =>
      if x.is_nan() || x.is_inf() {
        "--undefined--"
      } else if unit == "" {
        "\{x}"
      } else {
        "\{x} \{unit}"
      }
    None => "--undefined--"
  }
}

///|
fn fmt_num_cell(x : Double) -> String {
  if x.is_nan() || x.is_inf() {
    ""
  } else {
    "\{x}"
  }
}

///|
fn write_delimited_cell(sb : StringBuilder, cell : String, sep : Char) -> Unit {
  let mut needs_quote = false
  for c in cell {
    if c == sep || c == '"' || c == '\n' || c == '\r' {
      needs_quote = true
      break
    }
  }
  if !needs_quote {
    sb.write_string(cell)
  } else {
    sb.write_char('"')
    for c in cell {
      if c == '"' {
        sb.write_string("\"\"")
      } else {
        sb.write_char(c)
      }
    }
    sb.write_char('"')
  }
}

///|
fn write_row(sb : StringBuilder, cols : Array[String], sep : Char) -> Unit {
  for i, c in cols {
    if i > 0 {
      sb.write_char(sep)
    }
    write_delimited_cell(sb, c, sep)
  }
  sb.write_char('\n')
}

///|
fn sep_for(format : OutputFormat) -> Char {
  match format {
    Tsv => '\t'
    _ => ','
  }
}

///|
fn wav_stats(wav : WavData) -> (Double, Double, Double, Double) {
  let n = wav.samples.length()
  let duration = if wav.sample_rate > 0.0 {
    n.to_double() / wav.sample_rate
  } else {
    0.0
  }
  if n == 0 {
    return (duration, 0.0, 0.0, -200.0)
  }
  let mut peak = 0.0
  let mut sum_sq = 0.0
  for i in 0..<n {
    let x = wav.samples[i]
    let ax = if x < 0.0 { -x } else { x }
    if ax > peak {
      peak = ax
    }
    sum_sq += x * x
  }
  let rms = (sum_sq / n.to_double()).sqrt()
  let rms_db = if rms > 0.0 { 20.0 * @math.log10(rms) } else { -200.0 }
  (duration, peak, rms, rms_db)
}

///|
fn format_info(wav : WavData, format : OutputFormat, pretty : Bool) -> String {
  let (duration, peak, rms, rms_db) = wav_stats(wav)
  match format {
    Json =>
      render_json(
        Json::object({
          "sample_rate": json_num(wav.sample_rate),
          "channels": json_int(wav.channels),
          "bits_per_sample": json_int(wav.bits_per_sample),
          "encoding": Json::string(wav.encoding.label()),
          "num_frames": json_int(wav.num_frames),
          "duration": json_num(duration),
          "peak": json_num(peak),
          "rms": json_num(rms),
          "rms_dbfs": json_num(rms_db),
        }),
        pretty,
      )
    Csv | Tsv => {
      let sep = sep_for(format)
      let sb = StringBuilder()
      write_row(
        sb,
        [
          "sample_rate", "channels", "bits_per_sample", "encoding", "num_frames",
          "duration", "peak", "rms", "rms_dbfs",
        ],
        sep,
      )
      write_row(
        sb,
        [
          fmt_num_cell(wav.sample_rate),
          "\{wav.channels}",
          "\{wav.bits_per_sample}",
          wav.encoding.label(),
          "\{wav.num_frames}",
          fmt_num_cell(duration),
          fmt_num_cell(peak),
          fmt_num_cell(rms),
          fmt_num_cell(rms_db),
        ],
        sep,
      )
      sb.to_string()
    }
    Text | TextGrid =>
      (
        $|Sample rate:     \{wav.sample_rate} Hz
        $|Channels:        \{wav.channels}
        $|Encoding:        \{wav.encoding.label()} (\{wav.bits_per_sample}-bit)
        $|Frames:          \{wav.num_frames}
        $|Duration:        \{duration} s
        $|Peak amplitude:  \{peak}
        $|RMS:             \{rms} (\{rms_db} dBFS)
        $|
      )
  }
}

///|
fn pitch_tier_to_json(pt : @lib.PitchTier) -> Json {
  let frames : Array[Json] = Array(capacity=pt.frames.length())
  for fr in pt.frames {
    frames.push(
      Json::object({
        "time": json_num(fr.time),
        "frequency": json_opt_num(fr.frequency),
        "strength": json_num(fr.strength),
      }),
    )
  }
  Json::object({
    "t1": json_num(pt.t1),
    "dt": json_num(pt.dt),
    "frames": Json::array(frames),
  })
}

///|
fn format_pitch(
  pt : @lib.PitchTier,
  format : OutputFormat,
  pretty : Bool,
) -> String {
  match format {
    Json => render_json(pitch_tier_to_json(pt), pretty)
    Csv | Tsv => {
      let sep = sep_for(format)
      let sb = StringBuilder()
      write_row(sb, ["time", "frequency", "strength"], sep)
      for fr in pt.frames {
        write_row(
          sb,
          [
            fmt_num_cell(fr.time),
            fmt_opt(fr.frequency),
            fmt_num_cell(fr.strength),
          ],
          sep,
        )
      }
      sb.to_string()
    }
    Text | TextGrid => {
      let mut voiced = 0
      let mut min_f : Double? = None
      let mut max_f : Double? = None
      for fr in pt.frames {
        match fr.frequency {
          Some(f) => {
            voiced += 1
            min_f = match min_f {
              Some(m) => Some(if f < m { f } else { m })
              None => Some(f)
            }
            max_f = match max_f {
              Some(m) => Some(if f > m { f } else { m })
              None => Some(f)
            }
          }
          None => ()
        }
      }
      let total = pt.frames.length()
      let mean_f = pt.mean()
      (
        $|Pitch frames:  \{total} (voiced: \{voiced})
        $|Mean F0:       \{fmt_opt_text(mean_f, "Hz")}
        $|Min F0:        \{fmt_opt_text(min_f, "Hz")}
        $|Max F0:        \{fmt_opt_text(max_f, "Hz")}
        $|
      )
    }
  }
}

///|
fn intensity_tier_to_json(it : @lib.IntensityTier) -> Json {
  let values : Array[Json] = Array(capacity=it.values.length())
  for i in 0..<it.values.length() {
    values.push(json_num(it.values[i]))
  }
  Json::object({
    "t1": json_num(it.t1),
    "dt": json_num(it.dt),
    "values": Json::array(values),
  })
}

///|
fn format_intensity(
  it : @lib.IntensityTier,
  format : OutputFormat,
  pretty : Bool,
) -> String {
  match format {
    Json => render_json(intensity_tier_to_json(it), pretty)
    Csv | Tsv => {
      let sep = sep_for(format)
      let sb = StringBuilder()
      write_row(sb, ["time", "intensity_db"], sep)
      for i in 0..<it.values.length() {
        let t = it.t1 + i.to_double() * it.dt
        write_row(sb, [fmt_num_cell(t), fmt_num_cell(it.values[i])], sep)
      }
      sb.to_string()
    }
    Text | TextGrid => {
      let n = it.values.length()
      let mut min_v : Double? = None
      let mut max_v : Double? = None
      for i in 0..<n {
        let v = it.values[i]
        if !v.is_nan() && !v.is_inf() {
          min_v = match min_v {
            Some(m) => Some(if v < m { v } else { m })
            None => Some(v)
          }
          max_v = match max_v {
            Some(m) => Some(if v > m { v } else { m })
            None => Some(v)
          }
        }
      }
      let mean_e = it.mean(energy=true)
      let mean_db = it.mean(energy=false)
      (
        $|Intensity frames:    \{n}
        $|Mean (energy):       \{fmt_opt_text(mean_e, "dB")}
        $|Mean (dB):           \{fmt_opt_text(mean_db, "dB")}
        $|Min intensity:       \{fmt_opt_text(min_v, "dB")}
        $|Max intensity:       \{fmt_opt_text(max_v, "dB")}
        $|
      )
    }
  }
}

///|
fn formant_tier_to_json(ft : @lib.FormantTier) -> Json {
  let frames : Array[Json] = Array(capacity=ft.frames.length())
  for fr in ft.frames {
    let fvals : Array[Json] = Array(capacity=fr.formants.length())
    for fv in fr.formants {
      fvals.push(
        Json::object({
          "frequency": json_num(fv.frequency),
          "bandwidth": json_num(fv.bandwidth),
        }),
      )
    }
    frames.push(
      Json::object({ "time": json_num(fr.time), "formants": Json::array(fvals) }),
    )
  }
  Json::object({
    "t1": json_num(ft.t1),
    "dt": json_num(ft.dt),
    "frames": Json::array(frames),
  })
}

///|
fn format_formants(
  ft : @lib.FormantTier,
  max_cols : Int32,
  format : OutputFormat,
  pretty : Bool,
) -> String {
  match format {
    Json => render_json(formant_tier_to_json(ft), pretty)
    Csv | Tsv => {
      let sep = sep_for(format)
      let mut ncols = max_cols
      for fr in ft.frames {
        if fr.formants.length() > ncols {
          ncols = fr.formants.length()
        }
      }
      if ncols < 1 {
        ncols = 1
      }
      let sb = StringBuilder()
      let header : Array[String] = ["time"]
      for k in 1..<=ncols {
        header.push("F\{k}")
        header.push("B\{k}")
      }
      write_row(sb, header, sep)
      for fr in ft.frames {
        let row : Array[String] = [fmt_num_cell(fr.time)]
        for k in 0..<ncols {
          if k < fr.formants.length() {
            row.push(fmt_num_cell(fr.formants[k].frequency))
            row.push(fmt_num_cell(fr.formants[k].bandwidth))
          } else {
            row.push("")
            row.push("")
          }
        }
        write_row(sb, row, sep)
      }
      sb.to_string()
    }
    Text | TextGrid => {
      let sb = StringBuilder()
      sb.write_string("Formant frames: \{ft.frames.length()}\n")
      let shown = if max_cols > 5 {
        5
      } else if max_cols < 1 {
        3
      } else {
        max_cols
      }
      for k in 1..<=shown {
        let m = ft.mean(k)
        sb.write_string("Mean F\{k}:        \{fmt_opt_text(m, "Hz")}\n")
      }
      sb.to_string()
    }
  }
}

///|
fn voice_report_to_json(vr : @lib.VoiceReport, cpps_val : Double?) -> Json {
  let obj : Map[String, Json] = {
    "mean_pitch_hz": json_opt_num(vr.mean_pitch_hz),
    "mean_hnr_db": json_opt_num(vr.mean_hnr_db),
    "num_pulses": json_int(vr.pulses.length()),
    "fraction_locally_unvoiced": json_num(vr.fraction_locally_unvoiced),
    "number_of_voice_breaks": json_int(vr.number_of_voice_breaks),
    "degree_of_voice_breaks": json_num(vr.degree_of_voice_breaks),
    "jitter": Json::object({
      "local": json_opt_num(vr.jitter.local_rel),
      "local_abs": json_opt_num(vr.jitter.local_abs),
      "rap": json_opt_num(vr.jitter.rap),
      "ppq5": json_opt_num(vr.jitter.ppq5),
      "ddp": json_opt_num(vr.jitter.ddp),
    }),
    "shimmer": Json::object({
      "local": json_opt_num(vr.shimmer.local_rel),
      "local_db": json_opt_num(vr.shimmer.local_db),
      "apq3": json_opt_num(vr.shimmer.apq3),
      "apq5": json_opt_num(vr.shimmer.apq5),
      "apq11": json_opt_num(vr.shimmer.apq11),
      "dda": json_opt_num(vr.shimmer.dda),
    }),
  }
  match cpps_val {
    Some(v) => obj["cpps_db"] = json_num(v)
    None => ()
  }
  Json::object(obj)
}

///|
fn format_voice_report(
  vr : @lib.VoiceReport,
  cpps_val : Double?,
  format : OutputFormat,
  pretty : Bool,
) -> String {
  match format {
    Json => render_json(voice_report_to_json(vr, cpps_val), pretty)
    Csv | Tsv => {
      let sep = sep_for(format)
      let sb = StringBuilder()
      let cols = [
        "mean_pitch_hz", "mean_hnr_db", "num_pulses", "fraction_locally_unvoiced",
        "number_of_voice_breaks", "degree_of_voice_breaks", "jitter_local", "jitter_local_abs",
        "jitter_rap", "jitter_ppq5", "jitter_ddp", "shimmer_local", "shimmer_local_db",
        "shimmer_apq3", "shimmer_apq5", "shimmer_apq11", "shimmer_dda",
      ]
      let vals = [
        fmt_opt(vr.mean_pitch_hz),
        fmt_opt(vr.mean_hnr_db),
        "\{vr.pulses.length()}",
        fmt_num_cell(vr.fraction_locally_unvoiced),
        "\{vr.number_of_voice_breaks}",
        fmt_num_cell(vr.degree_of_voice_breaks),
        fmt_opt(vr.jitter.local_rel),
        fmt_opt(vr.jitter.local_abs),
        fmt_opt(vr.jitter.rap),
        fmt_opt(vr.jitter.ppq5),
        fmt_opt(vr.jitter.ddp),
        fmt_opt(vr.shimmer.local_rel),
        fmt_opt(vr.shimmer.local_db),
        fmt_opt(vr.shimmer.apq3),
        fmt_opt(vr.shimmer.apq5),
        fmt_opt(vr.shimmer.apq11),
        fmt_opt(vr.shimmer.dda),
      ]
      match cpps_val {
        Some(v) => {
          cols.push("cpps_db")
          vals.push(fmt_num_cell(v))
        }
        None => ()
      }
      write_row(sb, cols, sep)
      write_row(sb, vals, sep)
      sb.to_string()
    }
    Text | TextGrid => {
      let sb = StringBuilder()
      sb.write_string("Pitch:\n")
      sb.write_string(
        "  Mean pitch:    \{fmt_opt_text(vr.mean_pitch_hz, "Hz")}\n",
      )
      sb.write_string("Pulses:\n")
      sb.write_string("  Number of pulses: \{vr.pulses.length()}\n")
      sb.write_string("Voicing:\n")
      let unv_pct = vr.fraction_locally_unvoiced * 100.0
      let brk_pct = vr.degree_of_voice_breaks * 100.0
      sb.write_string("  Fraction of locally unvoiced frames: \{unv_pct}%\n")
      sb.write_string(
        "  Number of voice breaks:              \{vr.number_of_voice_breaks}\n",
      )
      sb.write_string("  Degree of voice breaks:              \{brk_pct}%\n")
      sb.write_string("Jitter:\n")
      let pct_opt = fn(v : Double?) -> String {
        match v {
          Some(x) => "\{x * 100.0}%"
          None => "--undefined--"
        }
      }
      sb.write_string(
        "  Jitter (local):          \{pct_opt(vr.jitter.local_rel)}\n",
      )
      sb.write_string(
        "  Jitter (local, absolute): \{fmt_opt_text(vr.jitter.local_abs, "s")}\n",
      )
      sb.write_string("  Jitter (rap):            \{pct_opt(vr.jitter.rap)}\n")
      sb.write_string("  Jitter (ppq5):           \{pct_opt(vr.jitter.ppq5)}\n")
      sb.write_string("  Jitter (ddp):            \{pct_opt(vr.jitter.ddp)}\n")
      sb.write_string("Shimmer:\n")
      sb.write_string(
        "  Shimmer (local):         \{pct_opt(vr.shimmer.local_rel)}\n",
      )
      sb.write_string(
        "  Shimmer (local, dB):     \{fmt_opt_text(vr.shimmer.local_db, "dB")}\n",
      )
      sb.write_string(
        "  Shimmer (apq3):          \{pct_opt(vr.shimmer.apq3)}\n",
      )
      sb.write_string(
        "  Shimmer (apq5):          \{pct_opt(vr.shimmer.apq5)}\n",
      )
      sb.write_string(
        "  Shimmer (apq11):         \{pct_opt(vr.shimmer.apq11)}\n",
      )
      sb.write_string("  Shimmer (dda):           \{pct_opt(vr.shimmer.dda)}\n")
      sb.write_string("Harmonicity:\n")
      sb.write_string(
        "  Mean HNR:      \{fmt_opt_text(vr.mean_hnr_db, "dB")}\n",
      )
      match cpps_val {
        Some(v) => sb.write_string("  CPPS:          \{v} dB\n")
        None => ()
      }
      sb.to_string()
    }
  }
}

///|
fn format_cpps(
  cpps_val : Double?,
  pc : @lib.PowerCepstrogram,
  format : OutputFormat,
  pretty : Bool,
) -> String {
  match format {
    Json =>
      render_json(
        Json::object({
          "cpps_db": json_opt_num(cpps_val),
          "number_of_time_frames": json_int(pc.number_of_time_frames),
          "number_of_quefrency_bins": json_int(pc.number_of_quefrency_bins),
          "t1": json_num(pc.t1),
          "dt": json_num(pc.dt),
          "q1": json_num(pc.q1),
          "dq": json_num(pc.dq),
        }),
        pretty,
      )
    Csv | Tsv => {
      let sep = sep_for(format)
      let sb = StringBuilder()
      write_row(
        sb,
        [
          "cpps_db", "number_of_time_frames", "number_of_quefrency_bins", "t1", "dt",
          "q1", "dq",
        ],
        sep,
      )
      write_row(
        sb,
        [
          fmt_opt(cpps_val),
          "\{pc.number_of_time_frames}",
          "\{pc.number_of_quefrency_bins}",
          fmt_num_cell(pc.t1),
          fmt_num_cell(pc.dt),
          fmt_num_cell(pc.q1),
          fmt_num_cell(pc.dq),
        ],
        sep,
      )
      sb.to_string()
    }
    Text | TextGrid =>
      (
        $|CPPS:             \{fmt_opt_text(cpps_val, "dB")}
        $|Cepstrogram grid: \{pc.number_of_time_frames} frames x \{pc.number_of_quefrency_bins} quefrency bins
        $|
      )
  }
}

///|
fn format_harmonicity(
  ht : @lib.HarmonicityTier,
  format : OutputFormat,
  pretty : Bool,
) -> String {
  match format {
    Json => {
      let vals : Array[Json] = Array(capacity=ht.values.length())
      for v in ht.values {
        vals.push(json_opt_num(v))
      }
      render_json(
        Json::object({
          "t1": json_num(ht.t1),
          "dt": json_num(ht.dt),
          "mean_hnr_db": json_opt_num(ht.mean()),
          "values": Json::array(vals),
        }),
        pretty,
      )
    }
    Csv | Tsv => {
      let sep = sep_for(format)
      let sb = StringBuilder()
      write_row(sb, ["time", "hnr_db"], sep)
      for i, v in ht.values {
        let t = ht.t1 + i.to_double() * ht.dt
        write_row(sb, [fmt_num_cell(t), fmt_opt(v)], sep)
      }
      sb.to_string()
    }
    Text | TextGrid => {
      let mut voiced = 0
      for v in ht.values {
        if v is Some(_) {
          voiced += 1
        }
      }
      (
        $|Harmonicity frames: \{ht.values.length()} (voiced: \{voiced})
        $|Mean HNR:           \{fmt_opt_text(ht.mean(), "dB")}
        $|
      )
    }
  }
}

///|
fn format_spectrogram(
  sg : @lib.Spectrogram,
  format : OutputFormat,
  pretty : Bool,
) -> String {
  let nf = sg.number_of_frequency_bands
  let nt = sg.number_of_time_frames
  match format {
    Json => {
      let rows : Array[Json] = Array(capacity=nf)
      for b in 0..<nf {
        let row : Array[Json] = Array(capacity=nt)
        let base = b * nt
        for t in 0..<nt {
          row.push(json_num(sg.power[base + t]))
        }
        rows.push(Json::array(row))
      }
      render_json(
        Json::object({
          "scale": Json::string("linear"),
          "t1": json_num(sg.t1),
          "dt": json_num(sg.dt),
          "number_of_time_frames": json_int(nt),
          "f1": json_num(sg.f1),
          "df": json_num(sg.df),
          "number_of_frequency_bands": json_int(nf),
          "max_power": json_num(sg.max_power()),
          "power": Json::array(rows),
        }),
        pretty,
      )
    }
    Csv | Tsv => {
      let sep = sep_for(format)
      let sb = StringBuilder()
      write_row(sb, ["time", "frequency", "power"], sep)
      for t in 0..<nt {
        let time = sg.t1 + t.to_double() * sg.dt
        for b in 0..<nf {
          let freq = sg.f1 + b.to_double() * sg.df
          write_row(
            sb,
            [
              fmt_num_cell(time),
              fmt_num_cell(freq),
              fmt_num_cell(sg.power[b * nt + t]),
            ],
            sep,
          )
        }
      }
      sb.to_string()
    }
    Text | TextGrid =>
      (
        $|Spectrogram (linear): \{nt} frames x \{nf} frequency bands
        $|Time grid:            t1=\{sg.t1} s, dt=\{sg.dt} s
        $|Frequency grid:       f1=\{sg.f1} Hz, df=\{sg.df} Hz
        $|Max power:            \{sg.max_power()}
        $|
      )
  }
}

///|
fn format_filterbank(
  fb : @lib.FilterBankMatrix,
  scale_name : String,
  format : OutputFormat,
  pretty : Bool,
) -> String {
  let nf = fb.number_of_filters
  let nt = fb.number_of_time_frames
  match format {
    Json => {
      let rows : Array[Json] = Array(capacity=nf)
      for b in 0..<nf {
        let row : Array[Json] = Array(capacity=nt)
        let base = b * nt
        for t in 0..<nt {
          row.push(json_num(fb.values[base + t]))
        }
        rows.push(Json::array(row))
      }
      render_json(
        Json::object({
          "scale": Json::string(scale_name),
          "t1": json_num(fb.t1),
          "dt": json_num(fb.dt),
          "number_of_time_frames": json_int(nt),
          "f1": json_num(fb.f1),
          "df": json_num(fb.df),
          "number_of_filters": json_int(nf),
          "values": Json::array(rows),
        }),
        pretty,
      )
    }
    Csv | Tsv => {
      let sep = sep_for(format)
      let sb = StringBuilder()
      write_row(sb, ["time", scale_name, "value"], sep)
      for t in 0..<nt {
        let time = fb.t1 + t.to_double() * fb.dt
        for b in 0..<nf {
          let f = fb.f1 + b.to_double() * fb.df
          write_row(
            sb,
            [
              fmt_num_cell(time),
              fmt_num_cell(f),
              fmt_num_cell(fb.values[b * nt + t]),
            ],
            sep,
          )
        }
      }
      sb.to_string()
    }
    Text | TextGrid =>
      (
        $|Filter bank (\{scale_name}): \{nt} frames x \{nf} filters
        $|Time grid:      t1=\{fb.t1} s, dt=\{fb.dt} s
        $|Filter grid:    f1=\{fb.f1}, df=\{fb.df}
        $|
      )
  }
}

///|
fn format_mfcc(m : @lib.Mfcc, format : OutputFormat, pretty : Bool) -> String {
  match format {
    Json => {
      let frames : Array[Json] = Array(capacity=m.frames.length())
      for fr in m.frames {
        let coeffs : Array[Json] = Array(capacity=fr.coeffs.length())
        for i in 0..<fr.coeffs.length() {
          coeffs.push(json_num(fr.coeffs[i]))
        }
        frames.push(
          Json::object({
            "time": json_num(fr.time),
            "c0": json_num(fr.c0),
            "coeffs": Json::array(coeffs),
          }),
        )
      }
      render_json(
        Json::object({
          "t1": json_num(m.t1),
          "dt": json_num(m.dt),
          "fmin_mel": json_num(m.fmin_mel),
          "fmax_mel": json_num(m.fmax_mel),
          "frames": Json::array(frames),
        }),
        pretty,
      )
    }
    Csv | Tsv => {
      let sep = sep_for(format)
      let ncoeff = if m.frames.length() > 0 {
        m.frames[0].coeffs.length()
      } else {
        0
      }
      let sb = StringBuilder()
      let header = ["time", "c0"]
      for k in 1..<=ncoeff {
        header.push("c\{k}")
      }
      write_row(sb, header, sep)
      for fr in m.frames {
        let row = [fmt_num_cell(fr.time), fmt_num_cell(fr.c0)]
        for k in 0..<ncoeff {
          if k < fr.coeffs.length() {
            row.push(fmt_num_cell(fr.coeffs[k]))
          } else {
            row.push("")
          }
        }
        write_row(sb, row, sep)
      }
      sb.to_string()
    }
    Text | TextGrid => {
      let ncoeff = if m.frames.length() > 0 {
        m.frames[0].coeffs.length()
      } else {
        0
      }
      (
        $|MFCC frames:   \{m.frames.length()} (c0 + \{ncoeff} coefficients)
        $|Mel range:     \{m.fmin_mel} .. \{m.fmax_mel} mel
        $|Time grid:     t1=\{m.t1} s, dt=\{m.dt} s
        $|
      )
    }
  }
}

///|
fn format_spectral(
  cog : Double?,
  ltas : @lib.Ltas,
  tilt : @lib.SpectralTiltTier,
  format : OutputFormat,
  pretty : Bool,
) -> String {
  let ltas_slope = ltas.slope()
  match format {
    Json => {
      let ltas_vals : Array[Json] = Array(capacity=ltas.values.length())
      for i in 0..<ltas.values.length() {
        ltas_vals.push(json_num(ltas.values[i]))
      }
      let tilt_frames : Array[Json] = Array(capacity=tilt.frames.length())
      for fr in tilt.frames {
        tilt_frames.push(
          Json::object({
            "time": json_num(fr.time),
            "f0": json_opt_num(fr.f0),
            "h1": json_opt_num(fr.h1),
            "h2": json_opt_num(fr.h2),
            "h1_minus_h2": json_opt_num(fr.h1_minus_h2),
            "h1_minus_h2_corrected": json_opt_num(fr.h1_minus_h2_corrected),
            "h1_minus_a1": json_opt_num(fr.h1_minus_a1),
            "h1_minus_a2": json_opt_num(fr.h1_minus_a2),
            "h1_minus_a3": json_opt_num(fr.h1_minus_a3),
            "spectral_slope": json_opt_num(fr.spectral_slope),
          }),
        )
      }
      render_json(
        Json::object({
          "center_of_gravity_hz": json_opt_num(cog),
          "ltas": Json::object({
            "f1": json_num(ltas.f1),
            "df": json_num(ltas.df),
            "slope_db": json_opt_num(ltas_slope),
            "values": Json::array(ltas_vals),
          }),
          "spectral_tilt": Json::object({
            "t1": json_num(tilt.t1),
            "dt": json_num(tilt.dt),
            "frames": Json::array(tilt_frames),
          }),
        }),
        pretty,
      )
    }
    Csv | Tsv => {
      let sep = sep_for(format)
      let sb = StringBuilder()
      write_row(
        sb,
        [
          "time", "f0", "h1", "h2", "h1_minus_h2", "h1_minus_h2_corrected", "h1_minus_a1",
          "h1_minus_a2", "h1_minus_a3", "spectral_slope",
        ],
        sep,
      )
      for fr in tilt.frames {
        write_row(
          sb,
          [
            fmt_num_cell(fr.time),
            fmt_opt(fr.f0),
            fmt_opt(fr.h1),
            fmt_opt(fr.h2),
            fmt_opt(fr.h1_minus_h2),
            fmt_opt(fr.h1_minus_h2_corrected),
            fmt_opt(fr.h1_minus_a1),
            fmt_opt(fr.h1_minus_a2),
            fmt_opt(fr.h1_minus_a3),
            fmt_opt(fr.spectral_slope),
          ],
          sep,
        )
      }
      sb.to_string()
    }
    Text | TextGrid => {
      let mut h1h2_sum = 0.0
      let mut h1h2_n = 0
      let mut h1h2c_sum = 0.0
      let mut h1h2c_n = 0
      for fr in tilt.frames {
        match fr.h1_minus_h2 {
          Some(v) => {
            h1h2_sum += v
            h1h2_n += 1
          }
          None => ()
        }
        match fr.h1_minus_h2_corrected {
          Some(v) => {
            h1h2c_sum += v
            h1h2c_n += 1
          }
          None => ()
        }
      }
      let mean_h1h2 = if h1h2_n > 0 {
        Some(h1h2_sum / h1h2_n.to_double())
      } else {
        None
      }
      let mean_h1h2c = if h1h2c_n > 0 {
        Some(h1h2c_sum / h1h2c_n.to_double())
      } else {
        None
      }
      (
        $|Center of gravity:    \{fmt_opt_text(cog, "Hz")}
        $|LTAS bins:            \{ltas.values.length()} (df=\{ltas.df} Hz)
        $|LTAS slope:           \{fmt_opt_text(ltas_slope, "dB")}
        $|Spectral tilt frames: \{tilt.frames.length()}
        $|Mean H1-H2:           \{fmt_opt_text(mean_h1h2, "dB")}
        $|Mean H1*-H2*:         \{fmt_opt_text(mean_h1h2c, "dB")}
        $|
      )
    }
  }
}

///|
fn format_textgrid_result(
  tg : @lib.TextGrid,
  format : OutputFormat,
  pretty : Bool,
) -> String {
  match format {
    TextGrid | Text => @lib.to_textgrid_string(tg)
    Json => {
      let tiers_json : Array[Json] = []
      for tier in tg.tiers {
        match tier {
          Intervals(it) => {
            let ivs : Array[Json] = []
            for iv in it.intervals {
              ivs.push(
                Json::object({
                  "xmin": json_num(iv.xmin),
                  "xmax": json_num(iv.xmax),
                  "duration": json_num(iv.duration()),
                  "text": Json::string(iv.text),
                }),
              )
            }
            tiers_json.push(
              Json::object({
                "class": Json::string("IntervalTier"),
                "name": Json::string(it.name),
                "xmin": json_num(it.xmin),
                "xmax": json_num(it.xmax),
                "intervals": Json::array(ivs),
              }),
            )
          }
          Points(pt) => {
            let pts : Array[Json] = []
            for p in pt.points {
              pts.push(
                Json::object({
                  "time": json_num(p.time),
                  "mark": Json::string(p.mark),
                }),
              )
            }
            tiers_json.push(
              Json::object({
                "class": Json::string("TextTier"),
                "name": Json::string(pt.name),
                "xmin": json_num(pt.xmin),
                "xmax": json_num(pt.xmax),
                "points": Json::array(pts),
              }),
            )
          }
        }
      }
      render_json(
        Json::object({
          "xmin": json_num(tg.xmin),
          "xmax": json_num(tg.xmax),
          "tiers": Json::array(tiers_json),
        }),
        pretty,
      )
    }
    Csv | Tsv => {
      let sep = sep_for(format)
      let sb = StringBuilder()
      write_row(sb, ["tier", "index", "xmin", "xmax", "duration", "label"], sep)
      for tier in tg.tiers {
        match tier {
          Intervals(it) =>
            for i, iv in it.intervals {
              write_row(
                sb,
                [
                  it.name,
                  "\{i + 1}",
                  fmt_num_cell(iv.xmin),
                  fmt_num_cell(iv.xmax),
                  fmt_num_cell(iv.duration()),
                  iv.text,
                ],
                sep,
              )
            }
          Points(pt) =>
            for i, p in pt.points {
              write_row(
                sb,
                [
                  pt.name,
                  "\{i + 1}",
                  fmt_num_cell(p.time),
                  fmt_num_cell(p.time),
                  "0",
                  p.mark,
                ],
                sep,
              )
            }
        }
      }
      sb.to_string()
    }
  }
}

///|
fn format_segments(
  segs : Array[@lib.SegmentSummary],
  format : OutputFormat,
  pretty : Bool,
) -> String {
  match format {
    Json => {
      let arr : Array[Json] = Array(capacity=segs.length())
      for s in segs {
        let traj : Array[Json] = Array(capacity=s.trajectory.length())
        for tp in s.trajectory {
          traj.push(
            Json::object({
              "proportion": json_num(tp.proportion),
              "time": json_num(tp.time),
              "f0": json_opt_num(tp.f0),
              "f1": json_opt_num(tp.f1),
              "f2": json_opt_num(tp.f2),
              "f3": json_opt_num(tp.f3),
              "intensity": json_opt_num(tp.intensity),
            }),
          )
        }
        arr.push(
          Json::object({
            "tier_name": Json::string(s.tier_name),
            "index": json_int(s.index),
            "label": Json::string(s.label),
            "xmin": json_num(s.xmin),
            "xmax": json_num(s.xmax),
            "duration": json_num(s.duration),
            "f0_mean": json_opt_num(s.f0_mean),
            "f0_min": json_opt_num(s.f0_min),
            "f0_max": json_opt_num(s.f0_max),
            "f0_sd": json_opt_num(s.f0_sd),
            "voiced_fraction": json_num(s.voiced_fraction),
            "f1_mean": json_opt_num(s.f1_mean),
            "f2_mean": json_opt_num(s.f2_mean),
            "f3_mean": json_opt_num(s.f3_mean),
            "intensity_mean": json_opt_num(s.intensity_mean),
            "intensity_max": json_opt_num(s.intensity_max),
            "trajectory": Json::array(traj),
          }),
        )
      }
      render_json(Json::array(arr), pretty)
    }
    Csv | Tsv => {
      let sep = sep_for(format)
      let n_traj = if segs.length() > 0 {
        segs[0].trajectory.length()
      } else {
        0
      }
      let sb = StringBuilder()
      let header = [
        "tier_name", "index", "label", "xmin", "xmax", "duration", "f0_mean", "f0_min",
        "f0_max", "f0_sd", "voiced_fraction", "f1_mean", "f2_mean", "f3_mean", "intensity_mean",
        "intensity_max",
      ]
      for k in 0..<n_traj {
        let pct = (segs[0].trajectory[k].proportion * 100.0 + 0.5).to_int()
        header.push("f0_p\{pct}")
        header.push("f1_p\{pct}")
        header.push("f2_p\{pct}")
        header.push("f3_p\{pct}")
        header.push("intensity_p\{pct}")
      }
      write_row(sb, header, sep)
      for s in segs {
        let row = [
          s.tier_name,
          "\{s.index}",
          s.label,
          fmt_num_cell(s.xmin),
          fmt_num_cell(s.xmax),
          fmt_num_cell(s.duration),
          fmt_opt(s.f0_mean),
          fmt_opt(s.f0_min),
          fmt_opt(s.f0_max),
          fmt_opt(s.f0_sd),
          fmt_num_cell(s.voiced_fraction),
          fmt_opt(s.f1_mean),
          fmt_opt(s.f2_mean),
          fmt_opt(s.f3_mean),
          fmt_opt(s.intensity_mean),
          fmt_opt(s.intensity_max),
        ]
        for k in 0..<n_traj {
          if k < s.trajectory.length() {
            let tp = s.trajectory[k]
            row.push(fmt_opt(tp.f0))
            row.push(fmt_opt(tp.f1))
            row.push(fmt_opt(tp.f2))
            row.push(fmt_opt(tp.f3))
            row.push(fmt_opt(tp.intensity))
          } else {
            row.push("")
            row.push("")
            row.push("")
            row.push("")
            row.push("")
          }
        }
        write_row(sb, row, sep)
      }
      sb.to_string()
    }
    Text | TextGrid => {
      let sb = StringBuilder()
      sb.write_string("Segments: \{segs.length()}\n")
      for s in segs {
        sb.write_string(
          "[\{s.tier_name}#\{s.index}] \"\{s.label}\" (\{s.xmin}..\{s.xmax}s, dur=\{s.duration}s): ",
        )
        sb.write_string(
          "F0=\{fmt_opt_text(s.f0_mean, "Hz")}, F1=\{fmt_opt_text(s.f1_mean, "Hz")}, F2=\{fmt_opt_text(s.f2_mean, "Hz")}, I=\{fmt_opt_text(s.intensity_mean, "dB")}\n",
        )
      }
      sb.to_string()
    }
  }
}

///|
fn format_analyze_all(
  wav : WavData,
  it : @lib.IntensityTier,
  pt : @lib.PitchTier,
  ft : @lib.FormantTier,
  vr : @lib.VoiceReport,
  cpps_val : Double?,
  include_frames : Bool,
  format : OutputFormat,
  pretty : Bool,
) -> String {
  let (duration, peak, rms, rms_db) = wav_stats(wav)
  match format {
    Json => {
      let obj : Map[String, Json] = {
        "audio": Json::object({
          "sample_rate": json_num(wav.sample_rate),
          "channels": json_int(wav.channels),
          "bits_per_sample": json_int(wav.bits_per_sample),
          "encoding": Json::string(wav.encoding.label()),
          "num_frames": json_int(wav.num_frames),
          "duration": json_num(duration),
          "peak": json_num(peak),
          "rms": json_num(rms),
          "rms_dbfs": json_num(rms_db),
        }),
        "summary": Json::object({
          "intensity_mean_db": json_opt_num(it.mean(energy=true)),
          "f0_mean_hz": json_opt_num(pt.mean()),
          "f1_mean_hz": json_opt_num(ft.mean(1)),
          "f2_mean_hz": json_opt_num(ft.mean(2)),
          "f3_mean_hz": json_opt_num(ft.mean(3)),
          "hnr_mean_db": json_opt_num(vr.mean_hnr_db),
          "cpps_db": json_opt_num(cpps_val),
        }),
        "voice_report": voice_report_to_json(vr, cpps_val),
      }
      if include_frames {
        obj["intensity"] = intensity_tier_to_json(it)
        obj["pitch"] = pitch_tier_to_json(pt)
        obj["formants"] = formant_tier_to_json(ft)
      }
      render_json(Json::object(obj), pretty)
    }
    Csv | Tsv => {
      let sep = sep_for(format)
      let sb = StringBuilder()
      write_row(
        sb,
        [
          "duration", "sample_rate", "intensity_mean_db", "f0_mean_hz", "f1_mean_hz",
          "f2_mean_hz", "f3_mean_hz", "hnr_mean_db", "cpps_db", "jitter_local", "shimmer_local",
        ],
        sep,
      )
      write_row(
        sb,
        [
          fmt_num_cell(duration),
          fmt_num_cell(wav.sample_rate),
          fmt_opt(it.mean(energy=true)),
          fmt_opt(pt.mean()),
          fmt_opt(ft.mean(1)),
          fmt_opt(ft.mean(2)),
          fmt_opt(ft.mean(3)),
          fmt_opt(vr.mean_hnr_db),
          fmt_opt(cpps_val),
          fmt_opt(vr.jitter.local_rel),
          fmt_opt(vr.shimmer.local_rel),
        ],
        sep,
      )
      sb.to_string()
    }
    Text | TextGrid =>
      (
        $|Audio:          \{wav.sample_rate} Hz, \{wav.channels} ch, \{wav.encoding.label()} \{wav.bits_per_sample}-bit, \{duration} s
        $|Intensity mean: \{fmt_opt_text(it.mean(energy=true), "dB")}
        $|Mean F0:        \{fmt_opt_text(pt.mean(), "Hz")}
        $|Mean F1/F2/F3:  \{fmt_opt_text(ft.mean(1), "Hz")} / \{fmt_opt_text(ft.mean(2), "Hz")} / \{fmt_opt_text(ft.mean(3), "Hz")}
        $|Mean HNR:       \{fmt_opt_text(vr.mean_hnr_db, "dB")}
        $|CPPS:           \{fmt_opt_text(cpps_val, "dB")}
        $|Pulses:         \{vr.pulses.length()}
        $|
      )
  }
}
