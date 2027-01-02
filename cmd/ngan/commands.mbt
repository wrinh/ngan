// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

// Pure command execution engine (decoupled from filesystem / stdio I/O
// so every subcommand is unit-testable in memory).

///|
pub(all) enum CommandOutput {
  TextOut(String)
  BinaryOut(Bytes)
}

///|
pub fn execute_subcommand(
  sub_name : String,
  sub_matches : @argparse.Matches,
  root_matches : @argparse.Matches,
  wav : WavData,
  textgrid_src : String?,
) -> CommandOutput raise CliError {
  let pretty = get_flag(sub_matches, root_matches, "pretty")
  let fmt_opt = get_opt_string(sub_matches, root_matches, "format")
  let fs = wav.sample_rate
  let samples = wav.samples
  match sub_name {
    "info" => {
      let fmt = parse_output_format(fmt_opt, Text)
      TextOut(format_info(wav, fmt, pretty))
    }
    "pitch" => {
      let fmt = parse_output_format(fmt_opt, Json)
      let method_name = get_opt_string(sub_matches, root_matches, "method")
        .unwrap_or("ac")
        .trim()
        .to_lower()
      let time_step = parse_double_opt(
        sub_matches, root_matches, "time-step", 0.0,
      )
      let max_candidates = parse_int_opt(
        sub_matches, root_matches, "max-candidates", 15,
      )
      let octave_jump_cost = parse_double_opt(
        sub_matches, root_matches, "octave-jump-cost", 0.35,
      )
      let voiced_unvoiced_cost = parse_double_opt(
        sub_matches, root_matches, "voiced-unvoiced-cost", 0.14,
      )
      let pt = match method_name {
        "ac" => {
          let floor = parse_double_opt(sub_matches, root_matches, "floor", 75.0)
          let ceiling = parse_double_opt(
            sub_matches, root_matches, "ceiling", 600.0,
          )
          let voicing_threshold = parse_double_opt(
            sub_matches, root_matches, "voicing-threshold", 0.45,
          )
          let silence_threshold = parse_double_opt(
            sub_matches, root_matches, "silence-threshold", 0.03,
          )
          let octave_cost = parse_double_opt(
            sub_matches, root_matches, "octave-cost", 0.01,
          )
          @lib.pitch_ac(
            samples,
            sample_rate=fs,
            time_step~,
            pitch_floor=floor,
            pitch_ceiling=ceiling,
            max_candidates~,
            voicing_threshold~,
            silence_threshold~,
            octave_cost~,
            octave_jump_cost~,
            voiced_unvoiced_cost~,
          )
        }
        "cc" => {
          let floor = parse_double_opt(sub_matches, root_matches, "floor", 75.0)
          let ceiling = parse_double_opt(
            sub_matches, root_matches, "ceiling", 600.0,
          )
          let voicing_threshold = parse_double_opt(
            sub_matches, root_matches, "voicing-threshold", 0.45,
          )
          let silence_threshold = parse_double_opt(
            sub_matches, root_matches, "silence-threshold", 0.03,
          )
          let octave_cost = parse_double_opt(
            sub_matches, root_matches, "octave-cost", 0.01,
          )
          @lib.pitch_cc(
            samples,
            sample_rate=fs,
            time_step~,
            pitch_floor=floor,
            pitch_ceiling=ceiling,
            max_candidates~,
            voicing_threshold~,
            silence_threshold~,
            octave_cost~,
            octave_jump_cost~,
            voiced_unvoiced_cost~,
          )
        }
        "filtered-ac" | "filtered_ac" | "fac" => {
          let floor = parse_double_opt(sub_matches, root_matches, "floor", 50.0)
          let ceiling = parse_double_opt(
            sub_matches, root_matches, "ceiling", 800.0,
          )
          let voicing_threshold = parse_double_opt(
            sub_matches, root_matches, "voicing-threshold", 0.5,
          )
          let silence_threshold = parse_double_opt(
            sub_matches, root_matches, "silence-threshold", 0.09,
          )
          let octave_cost = parse_double_opt(
            sub_matches, root_matches, "octave-cost", 0.055,
          )
          let very_accurate = get_flag(
            sub_matches, root_matches, "very-accurate",
          )
          let attenuation_at_top = parse_double_opt(
            sub_matches, root_matches, "attenuation-at-top", 0.03,
          )
          @lib.pitch_filtered_ac(
            samples,
            sample_rate=fs,
            time_step~,
            pitch_floor=floor,
            pitch_ceiling=ceiling,
            max_candidates~,
            very_accurate~,
            attenuation_at_top~,
            voicing_threshold~,
            silence_threshold~,
            octave_cost~,
            octave_jump_cost~,
            voiced_unvoiced_cost~,
          )
        }
        _ =>
          raise InvalidArg(
            "unsupported pitch --method '\{method_name}' (expected: ac, cc, filtered-ac)",
          )
      }
      TextOut(format_pitch(pt, fmt, pretty))
    }
    "intensity" => {
      let fmt = parse_output_format(fmt_opt, Json)
      let min_pitch = parse_double_opt(
        sub_matches, root_matches, "min-pitch", 100.0,
      )
      let time_step = parse_double_opt(
        sub_matches, root_matches, "time-step", 0.0,
      )
      let subtract_mean = !get_flag(
        sub_matches, root_matches, "no-subtract-mean",
      )
      let it = @lib.intensity(
        samples,
        sample_rate=fs,
        min_pitch~,
        time_step~,
        subtract_mean~,
      )
      TextOut(format_intensity(it, fmt, pretty))
    }
    "formants" => {
      let fmt = parse_output_format(fmt_opt, Json)
      let max_num_formants = parse_int_opt(
        sub_matches, root_matches, "max-formants", 5,
      )
      let max_formant_freq = parse_double_opt(
        sub_matches, root_matches, "max-freq", 5500.0,
      )
      let time_step = parse_double_opt(
        sub_matches, root_matches, "time-step", 0.0,
      )
      let window_length = parse_double_opt(
        sub_matches, root_matches, "window-length", 0.025,
      )
      let pre_emphasis_from = parse_double_opt(
        sub_matches, root_matches, "pre-emphasis", 50.0,
      )
      let use_track = get_flag(sub_matches, root_matches, "track")
      let use_path = get_flag(sub_matches, root_matches, "formant-path")
      let ft = if use_path {
        let middle_ceiling = parse_double_opt(
          sub_matches, root_matches, "middle-ceiling", 5500.0,
        )
        match
          @lib.formant_path(
            samples,
            sample_rate=fs,
            middle_ceiling~,
            time_step~,
            window_length~,
            max_num_formants~,
            pre_emphasis_from~,
          ) {
          Some(fp) => fp.selected
          None => raise AnalysisError("FormantPath failed to produce a path")
        }
      } else {
        let raw = @lib.formants(
          samples,
          sample_rate=fs,
          time_step~,
          max_num_formants~,
          max_formant_freq~,
          window_length~,
          pre_emphasis_from~,
        )
        if use_track {
          let num_tracks = parse_int_opt(
            sub_matches, root_matches, "num-tracks", 3,
          )
          @lib.track_formants(raw, num_tracks~)
        } else {
          raw
        }
      }
      TextOut(format_formants(ft, max_num_formants, fmt, pretty))
    }
    "voice-report" => {
      let fmt = parse_output_format(fmt_opt, Text)
      let pitch_floor = parse_double_opt(
        sub_matches, root_matches, "floor", 75.0,
      )
      let pitch_ceiling = parse_double_opt(
        sub_matches, root_matches, "ceiling", 600.0,
      )
      let tmin = parse_double_opt(sub_matches, root_matches, "tmin", 0.0)
      let tmax = parse_double_opt(sub_matches, root_matches, "tmax", 0.0)
      let use_filtered_ac = get_flag(sub_matches, root_matches, "filtered-ac")
      let include_cpps = get_flag(sub_matches, root_matches, "cpps")
      let ctx = @lib.AnalysisContext::new(samples, sample_rate=fs)
      let vr = ctx.voice_report(
        tmin~,
        tmax~,
        pitch_floor~,
        pitch_ceiling~,
        use_filtered_ac~,
      )
      let cpps_val = if include_cpps {
        let pc = ctx.power_cepstrogram()
        @lib.cpps(pc)
      } else {
        None
      }
      TextOut(format_voice_report(vr, cpps_val, fmt, pretty))
    }
    "cpps" => {
      let fmt = parse_output_format(fmt_opt, Json)
      let pitch_floor = parse_double_opt(
        sub_matches, root_matches, "floor", 60.0,
      )
      let time_step = parse_double_opt(
        sub_matches, root_matches, "time-step", 0.002,
      )
      let maximum_frequency = parse_double_opt(
        sub_matches, root_matches, "max-freq", 5000.0,
      )
      let pre_emphasis_from = parse_double_opt(
        sub_matches, root_matches, "pre-emphasis", 50.0,
      )
      let pc = @lib.power_cepstrogram(
        samples,
        sample_rate=fs,
        pitch_floor~,
        time_step~,
        maximum_frequency~,
        pre_emphasis_from~,
      )
      let val = @lib.cpps(pc)
      TextOut(format_cpps(val, pc, fmt, pretty))
    }
    "harmonicity" => {
      let fmt = parse_output_format(fmt_opt, Json)
      let method_name = get_opt_string(sub_matches, root_matches, "method")
        .unwrap_or("cc")
        .trim()
        .to_lower()
      let min_pitch = parse_double_opt(
        sub_matches, root_matches, "min-pitch", 75.0,
      )
      let time_step = parse_double_opt(
        sub_matches, root_matches, "time-step", 0.01,
      )
      let silence_threshold = parse_double_opt(
        sub_matches, root_matches, "silence-threshold", 0.1,
      )
      let ht = match method_name {
        "ac" => {
          let periods_per_window = parse_double_opt(
            sub_matches, root_matches, "periods-per-window", 4.5,
          )
          @lib.harmonicity_ac(
            samples,
            sample_rate=fs,
            time_step~,
            min_pitch~,
            silence_threshold~,
            periods_per_window~,
          )
        }
        "cc" => {
          let periods_per_window = parse_double_opt(
            sub_matches, root_matches, "periods-per-window", 1.0,
          )
          @lib.harmonicity_cc(
            samples,
            sample_rate=fs,
            time_step~,
            min_pitch~,
            silence_threshold~,
            periods_per_window~,
          )
        }
        _ =>
          raise InvalidArg(
            "unsupported harmonicity --method '\{method_name}' (expected: ac, cc)",
          )
      }
      TextOut(format_harmonicity(ht, fmt, pretty))
    }
    "spectrogram" => {
      let fmt = parse_output_format(fmt_opt, Json)
      let scale = get_opt_string(sub_matches, root_matches, "scale")
        .unwrap_or("linear")
        .trim()
        .to_lower()
      match scale {
        "linear" => {
          let window_length = parse_double_opt(
            sub_matches, root_matches, "window-length", 0.005,
          )
          let maximum_frequency = parse_double_opt(
            sub_matches, root_matches, "max-freq", 5000.0,
          )
          let time_step = parse_double_opt(
            sub_matches, root_matches, "time-step", 0.002,
          )
          let frequency_step = parse_double_opt(
            sub_matches, root_matches, "freq-step", 20.0,
          )
          let sg = @lib.spectrogram(
            samples,
            sample_rate=fs,
            window_length~,
            maximum_frequency~,
            time_step~,
            frequency_step~,
          )
          TextOut(format_spectrogram(sg, fmt, pretty))
        }
        "mel" => {
          let window_length = parse_double_opt(
            sub_matches, root_matches, "window-length", 0.015,
          )
          let maximum_frequency = parse_double_opt(
            sub_matches, root_matches, "max-freq", 0.0,
          )
          let time_step = parse_double_opt(
            sub_matches, root_matches, "time-step", 0.005,
          )
          let fb = @lib.mel_spectrogram(
            samples,
            sample_rate=fs,
            window_length~,
            time_step~,
            maximum_frequency~,
          )
          TextOut(format_filterbank(fb, "mel", fmt, pretty))
        }
        "bark" => {
          let window_length = parse_double_opt(
            sub_matches, root_matches, "window-length", 0.015,
          )
          let maximum_frequency = parse_double_opt(
            sub_matches, root_matches, "max-freq", 0.0,
          )
          let time_step = parse_double_opt(
            sub_matches, root_matches, "time-step", 0.005,
          )
          let fb = @lib.bark_spectrogram(
            samples,
            sample_rate=fs,
            window_length~,
            time_step~,
            maximum_frequency~,
          )
          TextOut(format_filterbank(fb, "bark", fmt, pretty))
        }
        _ =>
          raise InvalidArg(
            "unsupported spectrogram --scale '\{scale}' (expected: linear, mel, bark)",
          )
      }
    }
    "mfcc" => {
      let fmt = parse_output_format(fmt_opt, Json)
      let number_of_coefficients = parse_int_opt(
        sub_matches, root_matches, "coeffs", 12,
      )
      let window_length = parse_double_opt(
        sub_matches, root_matches, "window-length", 0.015,
      )
      let time_step = parse_double_opt(
        sub_matches, root_matches, "time-step", 0.005,
      )
      let maximum_frequency = parse_double_opt(
        sub_matches, root_matches, "max-freq", 0.0,
      )
      let m = @lib.mfcc(
        samples,
        sample_rate=fs,
        number_of_coefficients~,
        window_length~,
        time_step~,
        maximum_frequency~,
      )
      TextOut(format_mfcc(m, fmt, pretty))
    }
    "spectral" => {
      let fmt = parse_output_format(fmt_opt, Json)
      let bandwidth = parse_double_opt(
        sub_matches, root_matches, "bandwidth", 100.0,
      )
      let pitch_floor = parse_double_opt(
        sub_matches, root_matches, "floor", 75.0,
      )
      let pitch_ceiling = parse_double_opt(
        sub_matches, root_matches, "ceiling", 600.0,
      )
      let max_num_formants = parse_int_opt(
        sub_matches, root_matches, "max-formants", 5,
      )
      let max_formant_freq = parse_double_opt(
        sub_matches, root_matches, "max-freq", 5500.0,
      )
      let ctx = @lib.AnalysisContext::new(samples, sample_rate=fs)
      let cog = ctx.center_of_gravity()
      let lt = ctx.ltas(bandwidth~)
      let pt = ctx.pitch_cc(pitch_floor~, pitch_ceiling~)
      let ft = ctx.formants(max_num_formants~, max_formant_freq~)
      let tilt = @lib.spectral_tilt(
        samples,
        sample_rate=fs,
        pitch=pt,
        formants=Some(ft),
      )
      TextOut(format_spectral(cog, lt, tilt, fmt, pretty))
    }
    "silences" => {
      let fmt = parse_output_format(fmt_opt, TextGrid)
      let mode = get_opt_string(sub_matches, root_matches, "mode")
        .unwrap_or("silence")
        .trim()
        .to_lower()
      let threshold_db = parse_double_opt(
        sub_matches, root_matches, "threshold-db", -25.0,
      )
      let min_silence = parse_double_opt(
        sub_matches, root_matches, "min-silence", 0.1,
      )
      let min_sounding = parse_double_opt(
        sub_matches, root_matches, "min-sounding", 0.1,
      )
      let silent_label = get_opt_string(
        sub_matches, root_matches, "silent-label",
      ).unwrap_or("silent")
      let sounding_label = get_opt_string(
        sub_matches, root_matches, "sounding-label",
      ).unwrap_or("sounding")
      let tg = match mode {
        "silence" | "silences" => {
          let pitch_floor = parse_double_opt(
            sub_matches, root_matches, "pitch-floor", 100.0,
          )
          @lib.detect_silences(
            samples,
            sample_rate=fs,
            pitch_floor~,
            threshold_db~,
            min_silence~,
            min_sounding~,
            silent_label~,
            sounding_label~,
          )
        }
        "vad" | "speech" =>
          @lib.detect_speech_activity(
            samples,
            sample_rate=fs,
            threshold_db~,
            min_silence~,
            min_sounding~,
            silent_label~,
            sounding_label~,
          )
        _ =>
          raise InvalidArg(
            "unsupported silences --mode '\{mode}' (expected: silence, vad)",
          )
      }
      TextOut(format_textgrid_result(tg, fmt, pretty))
    }
    "segments" => {
      let fmt = parse_output_format(fmt_opt, Json)
      let tg_text = match textgrid_src {
        Some(s) => s
        None => raise InvalidArg("--textgrid <path> is required for segments")
      }
      let tier_name = get_opt_string(sub_matches, root_matches, "tier")
      let points_raw = get_opt_string(sub_matches, root_matches, "points").unwrap_or(
        "0.2,0.5,0.8",
      )
      let trajectory_points = parse_trajectory_points(points_raw)
      let skip_empty = !get_flag(sub_matches, root_matches, "include-empty")
      let use_formant_tracking = get_flag(sub_matches, root_matches, "track")
      let min_pitch = parse_double_opt(
        sub_matches, root_matches, "min-pitch", 100.0,
      )
      let pitch_floor = parse_double_opt(
        sub_matches, root_matches, "floor", 75.0,
      )
      let pitch_ceiling = parse_double_opt(
        sub_matches, root_matches, "ceiling", 600.0,
      )
      let max_num_formants = parse_int_opt(
        sub_matches, root_matches, "max-formants", 5,
      )
      let max_formant_freq = parse_double_opt(
        sub_matches, root_matches, "max-freq", 5500.0,
      )
      let segs = @lib.analyze_textgrid_segments(
        samples,
        sample_rate=fs,
        tg_text,
        tier_name?,
        trajectory_points~,
        skip_empty~,
        min_pitch~,
        pitch_floor~,
        pitch_ceiling~,
        max_num_formants~,
        max_formant_freq~,
        use_formant_tracking~,
      ) catch {
        InvalidFormat(line~, message~) =>
          raise AnalysisError(
            "TextGrid parse error at line \{line}: \{message}",
          )
      }
      TextOut(format_segments(segs, fmt, pretty))
    }
    "psola" => {
      let pitch_floor = parse_double_opt(
        sub_matches, root_matches, "floor", 75.0,
      )
      let pitch_ceiling = parse_double_opt(
        sub_matches, root_matches, "ceiling", 600.0,
      )
      let duration_factor = parse_double_opt(
        sub_matches, root_matches, "duration-factor", 1.0,
      )
      let bit_depth = parse_int_opt(sub_matches, root_matches, "bit-depth", 16)
      let out_samples = match
        get_opt_string(sub_matches, root_matches, "formant-shift") {
        Some(fs_raw) => {
          let formant_shift_ratio = @string.parse_double(fs_raw) catch {
            _ =>
              raise InvalidArg(
                "invalid floating-point value for --formant-shift: '\{fs_raw}'",
              )
          }
          let pitch_median = parse_double_opt(
            sub_matches, root_matches, "pitch-median", 0.0,
          )
          let pitch_range_factor = parse_double_opt(
            sub_matches, root_matches, "pitch-range", 1.0,
          )
          match
            @lib.change_gender(
              samples,
              sample_rate=fs,
              pitch_floor~,
              pitch_ceiling~,
              formant_shift_ratio~,
              pitch_median~,
              pitch_range_factor~,
              duration_factor~,
            ) {
            Some(y) => y
            None =>
              raise AnalysisError(
                "change_gender failed (check formant-shift / duration-factor parameters)",
              )
          }
        }
        None => {
          let pitch_scale = parse_double_opt(
            sub_matches, root_matches, "pitch-scale", 1.0,
          )
          let pitch_shift_semitones = parse_double_opt(
            sub_matches, root_matches, "pitch-shift", 0.0,
          )
          @lib.resynthesize_psola(
            samples,
            sample_rate=fs,
            pitch_scale~,
            pitch_shift_semitones~,
            duration_factor~,
            pitch_floor~,
            pitch_ceiling~,
          )
        }
      }
      let wav_bytes = encode_wav(out_samples, fs, bits_per_sample=bit_depth) catch {
        err => raise AnalysisError(err.message())
      }
      BinaryOut(wav_bytes)
    }
    "analyze" => {
      let fmt = parse_output_format(fmt_opt, Json)
      let include_frames = get_flag(sub_matches, root_matches, "frames")
      let min_pitch = parse_double_opt(
        sub_matches, root_matches, "min-pitch", 100.0,
      )
      let pitch_floor = parse_double_opt(
        sub_matches, root_matches, "floor", 75.0,
      )
      let pitch_ceiling = parse_double_opt(
        sub_matches, root_matches, "ceiling", 600.0,
      )
      let max_num_formants = parse_int_opt(
        sub_matches, root_matches, "max-formants", 5,
      )
      let max_formant_freq = parse_double_opt(
        sub_matches, root_matches, "max-freq", 5500.0,
      )
      let ctx = @lib.AnalysisContext::new(samples, sample_rate=fs)
      let it = ctx.intensity(min_pitch~)
      let pt = ctx.pitch_ac(pitch_floor~, pitch_ceiling~)
      let ft = ctx.formants(max_num_formants~, max_formant_freq~)
      let vr = ctx.voice_report(pitch_floor~, pitch_ceiling~)
      let pc = ctx.power_cepstrogram()
      let cpps_val = @lib.cpps(pc)
      TextOut(
        format_analyze_all(
          wav, it, pt, ft, vr, cpps_val, include_frames, fmt, pretty,
        ),
      )
    }
    _ => raise InvalidArg("unknown subcommand '\{sub_name}'")
  }
}
