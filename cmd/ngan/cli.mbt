// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

// Declarative CLI specification and argument parsing helpers.

///|
pub const CLI_VERSION : String = "0.6.0"

///|
pub(all) suberror CliError {
  InvalidArg(String)
  IoError(String)
  AnalysisError(String)
}

///|
pub fn CliError::message(self : CliError) -> String {
  match self {
    InvalidArg(msg) => msg
    IoError(msg) => msg
    AnalysisError(msg) => msg
  }
}

///|
fn input_arg() -> @argparse.PositionArg {
  @argparse.PositionArg(
    "input",
    about="Input WAV file path (use '-' to read from stdin)",
    num_args=@argparse.ValueRange::single(),
  )
}

///|
pub fn build_command() -> @argparse.Command {
  @argparse.Command(
    "ngan",
    version=CLI_VERSION,
    about="Praat-compatible native acoustic analysis CLI (pure MoonBit)",
    subcommand_required=true,
    arg_required_else_help=true,
    flags=[
      @argparse.FlagArg(
        "pretty",
        about="Pretty-print JSON output with indentation",
        global=true,
      ),
    ],
    options=[
      @argparse.OptionArg(
        "format",
        short='f',
        about="Output format: json, csv, tsv, text, textgrid",
        global=true,
      ),
      @argparse.OptionArg(
        "output",
        short='o',
        about="Write output to file instead of stdout",
        global=true,
      ),
      @argparse.OptionArg(
        "channel",
        about="Channel selector for multi-channel WAV: mix (default) or 1-based channel index",
        default_values=["mix"],
        global=true,
      ),
    ],
    subcommands=[
      @argparse.Command(
        "info",
        about="Show WAV header metadata and signal level statistics",
        positionals=[input_arg()],
      ),
      @argparse.Command(
        "pitch",
        about="Extract fundamental frequency contour (Praat To Pitch)",
        positionals=[input_arg()],
        flags=[
          @argparse.FlagArg(
            "very-accurate",
            about="Use Gaussian window (filtered-ac only)",
          ),
        ],
        options=[
          @argparse.OptionArg(
            "method",
            short='m',
            about="Pitch method: ac, cc, filtered-ac",
            default_values=["ac"],
          ),
          @argparse.OptionArg(
            "floor",
            about="Pitch floor in Hz (default: 75, or 50 for filtered-ac)",
          ),
          @argparse.OptionArg(
            "ceiling",
            about="Pitch ceiling in Hz (default: 600, or 800 for filtered-ac)",
          ),
          @argparse.OptionArg(
            "time-step",
            about="Time step in seconds (0 = Praat auto)",
            default_values=["0"],
          ),
          @argparse.OptionArg(
            "max-candidates",
            about="Maximum candidates per frame",
            default_values=["15"],
          ),
          @argparse.OptionArg(
            "voicing-threshold",
            about="Voicing threshold (default: 0.45, or 0.50 for filtered-ac)",
          ),
          @argparse.OptionArg(
            "silence-threshold",
            about="Silence threshold (default: 0.03, or 0.09 for filtered-ac)",
          ),
          @argparse.OptionArg(
            "octave-cost",
            about="Octave cost (default: 0.01, or 0.055 for filtered-ac)",
          ),
          @argparse.OptionArg("octave-jump-cost", about="Octave-jump cost", default_values=[
            "0.35",
          ]),
          @argparse.OptionArg(
            "voiced-unvoiced-cost",
            about="Voiced/unvoiced transition cost",
            default_values=["0.14"],
          ),
          @argparse.OptionArg(
            "attenuation-at-top",
            about="Attenuation at pitch ceiling (filtered-ac only)",
            default_values=["0.03"],
          ),
        ],
      ),
      @argparse.Command(
        "intensity",
        about="Extract intensity contour in dB SPL (Praat To Intensity)",
        positionals=[input_arg()],
        flags=[
          @argparse.FlagArg(
            "no-subtract-mean",
            about="Disable DC mean subtraction before computing intensity",
          ),
        ],
        options=[
          @argparse.OptionArg(
            "min-pitch",
            about="Minimum pitch in Hz (controls window length)",
            default_values=["100"],
          ),
          @argparse.OptionArg(
            "time-step",
            about="Time step in seconds (0 = Praat auto)",
            default_values=["0"],
          ),
        ],
      ),
      @argparse.Command(
        "formants",
        about="Extract Burg formants with optional Viterbi tracking or FormantPath",
        positionals=[input_arg()],
        flags=[
          @argparse.FlagArg(
            "track",
            about="Apply Viterbi formant tracking (Formant: Track...)",
          ),
          @argparse.FlagArg(
            "formant-path",
            about="Use adaptive ceiling selection (Praat To FormantPath)",
          ),
        ],
        options=[
          @argparse.OptionArg(
            "max-formants",
            about="Maximum number of formants",
            default_values=["5"],
          ),
          @argparse.OptionArg(
            "max-freq",
            about="Formant ceiling in Hz (default 5500; 5000 for male, 5500 for female)",
            default_values=["5500"],
          ),
          @argparse.OptionArg(
            "time-step",
            about="Time step in seconds (0 = Praat auto)",
            default_values=["0"],
          ),
          @argparse.OptionArg(
            "window-length",
            about="Analysis window length in seconds",
            default_values=["0.025"],
          ),
          @argparse.OptionArg(
            "pre-emphasis",
            about="Pre-emphasis cutoff frequency in Hz",
            default_values=["50"],
          ),
          @argparse.OptionArg(
            "num-tracks",
            about="Number of tracks when --track is enabled",
            default_values=["3"],
          ),
          @argparse.OptionArg(
            "middle-ceiling",
            about="Middle ceiling in Hz when --formant-path is enabled",
            default_values=["5500"],
          ),
        ],
      ),
      @argparse.Command(
        "voice-report",
        about="Compute Praat Voice Report (pitch, HNR, pulses, breaks, jitter, shimmer)",
        positionals=[input_arg()],
        flags=[
          @argparse.FlagArg(
            "filtered-ac",
            about="Use filtered-ac pitch instead of standard cc",
          ),
          @argparse.FlagArg(
            "cpps",
            about="Also compute CPPS (dB) and include it in the report",
          ),
        ],
        options=[
          @argparse.OptionArg("floor", about="Pitch floor in Hz", default_values=[
            "75",
          ]),
          @argparse.OptionArg("ceiling", about="Pitch ceiling in Hz", default_values=[
            "600",
          ]),
          @argparse.OptionArg(
            "tmin",
            about="Start time in seconds (0 = full recording)",
            default_values=["0"],
          ),
          @argparse.OptionArg(
            "tmax",
            about="End time in seconds (0 = full recording)",
            default_values=["0"],
          ),
        ],
      ),
      @argparse.Command(
        "cpps",
        about="Compute PowerCepstrogram and CPPS in dB (Praat Get CPPS)",
        positionals=[input_arg()],
        options=[
          @argparse.OptionArg("floor", about="Pitch floor in Hz", default_values=[
            "60",
          ]),
          @argparse.OptionArg("time-step", about="Time step in seconds", default_values=[
            "0.002",
          ]),
          @argparse.OptionArg("max-freq", about="Maximum frequency in Hz", default_values=[
            "5000",
          ]),
          @argparse.OptionArg(
            "pre-emphasis",
            about="Pre-emphasis cutoff in Hz",
            default_values=["50"],
          ),
        ],
      ),
      @argparse.Command(
        "harmonicity",
        about="Compute Harmonics-to-Noise Ratio (Praat To Harmonicity)",
        positionals=[input_arg()],
        options=[
          @argparse.OptionArg(
            "method",
            short='m',
            about="Harmonicity method: ac or cc",
            default_values=["cc"],
          ),
          @argparse.OptionArg("min-pitch", about="Minimum pitch in Hz", default_values=[
            "75",
          ]),
          @argparse.OptionArg("time-step", about="Time step in seconds", default_values=[
            "0.01",
          ]),
          @argparse.OptionArg("silence-threshold", about="Silence threshold", default_values=[
            "0.1",
          ]),
          @argparse.OptionArg(
            "periods-per-window",
            about="Periods per window (default: 4.5 for ac, 1.0 for cc)",
          ),
        ],
      ),
      @argparse.Command(
        "spectrogram",
        about="Compute Linear, Mel, or Bark spectrogram",
        positionals=[input_arg()],
        options=[
          @argparse.OptionArg(
            "scale",
            short='s',
            about="Frequency scale: linear, mel, bark",
            default_values=["linear"],
          ),
          @argparse.OptionArg(
            "window-length",
            about="Window length in seconds (default: 0.005 linear, 0.015 mel/bark)",
          ),
          @argparse.OptionArg(
            "max-freq",
            about="Maximum frequency in Hz (default: 5000 linear, 0=Nyquist for mel/bark)",
          ),
          @argparse.OptionArg(
            "time-step",
            about="Time step in seconds (default: 0.002 linear, 0.005 mel/bark)",
          ),
          @argparse.OptionArg(
            "freq-step",
            about="Frequency step in Hz (linear spectrogram only)",
            default_values=["20"],
          ),
        ],
      ),
      @argparse.Command(
        "mfcc",
        about="Compute Mel-Frequency Cepstral Coefficients (Praat To MFCC)",
        positionals=[input_arg()],
        options=[
          @argparse.OptionArg(
            "coeffs",
            short='c',
            about="Number of cepstral coefficients (excluding c0)",
            default_values=["12"],
          ),
          @argparse.OptionArg(
            "window-length",
            about="Window length in seconds",
            default_values=["0.015"],
          ),
          @argparse.OptionArg("time-step", about="Time step in seconds", default_values=[
            "0.005",
          ]),
          @argparse.OptionArg(
            "max-freq",
            about="Maximum frequency in Hz (0 = Nyquist)",
            default_values=["0"],
          ),
        ],
      ),
      @argparse.Command(
        "spectral",
        about="Compute Center of Gravity, LTAS, and Spectral Tilt (H1-H2 / H1*-H2*)",
        positionals=[input_arg()],
        options=[
          @argparse.OptionArg("bandwidth", about="LTAS bin bandwidth in Hz", default_values=[
            "100",
          ]),
          @argparse.OptionArg(
            "floor",
            about="Pitch floor in Hz for H1-H2 tracking",
            default_values=["75"],
          ),
          @argparse.OptionArg(
            "ceiling",
            about="Pitch ceiling in Hz for H1-H2 tracking",
            default_values=["600"],
          ),
          @argparse.OptionArg(
            "max-formants",
            about="Max formants for formant-corrected H1*-H2*",
            default_values=["5"],
          ),
          @argparse.OptionArg(
            "max-freq",
            about="Formant ceiling in Hz for formant-corrected H1*-H2*",
            default_values=["5500"],
          ),
        ],
      ),
      @argparse.Command(
        "silences",
        about="Detect silences or speech activity and emit a Praat TextGrid",
        positionals=[input_arg()],
        options=[
          @argparse.OptionArg(
            "mode",
            short='m',
            about="Detection mode: silence (intensity-based) or vad (spectral flatness + intensity)",
            default_values=["silence"],
          ),
          @argparse.OptionArg(
            "threshold-db",
            about="Silence threshold in dB relative to peak (negative)",
            default_values=["-25"],
          ),
          @argparse.OptionArg(
            "min-silence",
            about="Minimum silent interval duration in seconds",
            default_values=["0.1"],
          ),
          @argparse.OptionArg(
            "min-sounding",
            about="Minimum sounding interval duration in seconds",
            default_values=["0.1"],
          ),
          @argparse.OptionArg(
            "pitch-floor",
            about="Minimum pitch in Hz (silence mode)",
            default_values=["100"],
          ),
          @argparse.OptionArg(
            "silent-label",
            about="Label for silent intervals",
            default_values=["silent"],
          ),
          @argparse.OptionArg(
            "sounding-label",
            about="Label for sounding intervals",
            default_values=["sounding"],
          ),
        ],
      ),
      @argparse.Command(
        "segments",
        about="Summarize acoustic features across TextGrid intervals",
        positionals=[input_arg()],
        flags=[
          @argparse.FlagArg(
            "include-empty",
            about="Include empty-label intervals in the summary",
          ),
          @argparse.FlagArg(
            "track",
            about="Apply Viterbi formant tracking before summarizing",
          ),
        ],
        options=[
          @argparse.OptionArg(
            "textgrid",
            short='t',
            about="Path to Praat .TextGrid annotation file",
            required=true,
          ),
          @argparse.OptionArg(
            "tier",
            about="IntervalTier name to summarize (default: all interval tiers)",
          ),
          @argparse.OptionArg(
            "points",
            about="Comma-separated normalized trajectory points in [0,1]",
            default_values=["0.2,0.5,0.8"],
          ),
          @argparse.OptionArg(
            "min-pitch",
            about="Minimum pitch in Hz for intensity",
            default_values=["100"],
          ),
          @argparse.OptionArg("floor", about="Pitch floor in Hz", default_values=[
            "75",
          ]),
          @argparse.OptionArg("ceiling", about="Pitch ceiling in Hz", default_values=[
            "600",
          ]),
          @argparse.OptionArg(
            "max-formants",
            about="Maximum number of formants",
            default_values=["5"],
          ),
          @argparse.OptionArg("max-freq", about="Formant ceiling in Hz", default_values=[
            "5500",
          ]),
        ],
      ),
      @argparse.Command(
        "psola",
        about="Resynthesize audio via TD-PSOLA or Praat Change Gender",
        positionals=[input_arg()],
        options=[
          @argparse.OptionArg(
            "pitch-scale",
            about="Multiplicative pitch scale factor (e.g. 1.2)",
            default_values=["1.0"],
          ),
          @argparse.OptionArg(
            "pitch-shift",
            about="Pitch shift in semitones (overrides --pitch-scale when non-zero)",
            default_values=["0.0"],
          ),
          @argparse.OptionArg(
            "duration-factor",
            about="Duration stretch factor (e.g. 1.2 = 20% slower)",
            default_values=["1.0"],
          ),
          @argparse.OptionArg(
            "formant-shift",
            about="Formant shift ratio (>1 raises formants; triggers Change Gender mode)",
          ),
          @argparse.OptionArg(
            "pitch-median",
            about="Target median pitch in Hz (Change Gender mode; 0 = keep)",
            default_values=["0.0"],
          ),
          @argparse.OptionArg(
            "pitch-range",
            about="Pitch range factor (Change Gender mode; 1.0 = keep)",
            default_values=["1.0"],
          ),
          @argparse.OptionArg("floor", about="Pitch floor in Hz", default_values=[
            "75",
          ]),
          @argparse.OptionArg("ceiling", about="Pitch ceiling in Hz", default_values=[
            "600",
          ]),
          @argparse.OptionArg(
            "bit-depth",
            about="Output WAV bit depth: 16 (PCM) or 32 (IEEE float)",
            default_values=["16"],
          ),
        ],
      ),
      @argparse.Command(
        "analyze",
        about="Run combined intensity, pitch, formants, voice report, and CPPS in one pass",
        positionals=[input_arg()],
        flags=[
          @argparse.FlagArg(
            "frames",
            about="Include full frame-by-frame intensity, pitch, and formant arrays in JSON",
          ),
        ],
        options=[
          @argparse.OptionArg(
            "min-pitch",
            about="Minimum pitch in Hz for intensity",
            default_values=["100"],
          ),
          @argparse.OptionArg("floor", about="Pitch floor in Hz", default_values=[
            "75",
          ]),
          @argparse.OptionArg("ceiling", about="Pitch ceiling in Hz", default_values=[
            "600",
          ]),
          @argparse.OptionArg(
            "max-formants",
            about="Maximum number of formants",
            default_values=["5"],
          ),
          @argparse.OptionArg("max-freq", about="Formant ceiling in Hz", default_values=[
            "5500",
          ]),
        ],
      ),
    ],
  )
}

///|
fn get_opt_string(
  m : @argparse.Matches,
  parent : @argparse.Matches,
  name : String,
) -> String? {
  match m.values.get(name) {
    Some(arr) if arr.length() > 0 => Some(arr[arr.length() - 1])
    _ =>
      match parent.values.get(name) {
        Some(arr) if arr.length() > 0 => Some(arr[arr.length() - 1])
        _ => None
      }
  }
}

///|
fn get_flag(
  m : @argparse.Matches,
  parent : @argparse.Matches,
  name : String,
) -> Bool {
  match m.flags.get(name) {
    Some(true) => true
    _ =>
      match parent.flags.get(name) {
        Some(true) => true
        _ => false
      }
  }
}

///|
fn parse_double_opt(
  m : @argparse.Matches,
  parent : @argparse.Matches,
  name : String,
  default_val : Double,
) -> Double raise CliError {
  match get_opt_string(m, parent, name) {
    None => default_val
    Some(s) =>
      @string.parse_double(s) catch {
        _ =>
          raise InvalidArg("invalid floating-point value for --\{name}: '\{s}'")
      }
  }
}

///|
fn parse_int_opt(
  m : @argparse.Matches,
  parent : @argparse.Matches,
  name : String,
  default_val : Int32,
) -> Int32 raise CliError {
  match get_opt_string(m, parent, name) {
    None => default_val
    Some(s) =>
      @string.parse_int(s) catch {
        _ => raise InvalidArg("invalid integer value for --\{name}: '\{s}'")
      }
  }
}

///|
fn parse_channel_mode(raw : String) -> ChannelMode raise CliError {
  let s = raw.trim().to_lower()
  if s == "" || s == "mix" || s == "mono" {
    Mix
  } else {
    let ch = @string.parse_int(s) catch {
      _ =>
        raise InvalidArg(
          "invalid --channel value '\{raw}' (expected 'mix' or 1-based channel integer)",
        )
    }
    if ch < 1 {
      raise InvalidArg("--channel index must be >= 1, got \{ch}")
    }
    Channel(ch)
  }
}

///|
fn parse_output_format(
  raw : String?,
  default_fmt : OutputFormat,
) -> OutputFormat raise CliError {
  match raw {
    None => default_fmt
    Some(s) =>
      match s.trim().to_lower() {
        "json" => Json
        "csv" => Csv
        "tsv" => Tsv
        "text" | "txt" => Text
        "textgrid" | "tg" => TextGrid
        _ =>
          raise InvalidArg(
            "unsupported --format '\{s}' (expected: json, csv, tsv, text, textgrid)",
          )
      }
  }
}

///|
fn parse_trajectory_points(raw : String) -> Array[Double] raise CliError {
  let pts : Array[Double] = []
  for part in raw.split(",") {
    let trimmed = part.trim()
    if trimmed.is_empty() {
      continue
    }
    let v = @string.parse_double(trimmed) catch {
      _ =>
        raise InvalidArg(
          "invalid trajectory point '\{trimmed}' in --points '\{raw}'",
        )
    }
    if v < 0.0 || v > 1.0 {
      raise InvalidArg(
        "trajectory point \{v} out of [0, 1] range in --points '\{raw}'",
      )
    }
    pts.push(v)
  }
  if pts.is_empty() {
    raise InvalidArg("--points must contain at least one value in [0, 1]")
  }
  pts
}
