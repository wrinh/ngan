// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

// Native CLI entrypoint for ngan.

///|
async fn write_stderr_line(msg : String) -> Unit noraise {
  @stdio.stderr.text.write(msg + "\n") catch {
    _ => ()
  }
}

///|
async fn run_cli(root_matches : @argparse.Matches) -> Unit raise CliError {
  let (sub_name, sub_matches) = match root_matches.subcommand {
    Some(pair) => pair
    None => raise InvalidArg("a subcommand is required (run with --help)")
  }
  let input_path = match sub_matches.values.get("input") {
    Some(arr) if arr.length() > 0 => arr[0]
    _ => raise InvalidArg("missing required <input> WAV path")
  }
  let channel_raw = get_opt_string(sub_matches, root_matches, "channel").unwrap_or(
    "mix",
  )
  let channel = parse_channel_mode(channel_raw)
  let raw_bytes : Bytes = if input_path == "-" {
    @stdio.stdin.read_all() catch {
      err => raise IoError("failed to read WAV from stdin: \{Repr(err)}")
    }
  } else {
    @fs.read_binary(input_path) catch {
      err =>
        raise IoError("failed to read audio file '\{input_path}': \{Repr(err)}")
    }
  }
  let wav = decode_wav(raw_bytes, channel~) catch {
    err => raise IoError("failed to decode '\{input_path}': \{err.message()}")
  }
  let textgrid_src : String? = if sub_name == "segments" {
    match get_opt_string(sub_matches, root_matches, "textgrid") {
      Some(tg_path) => {
        let text = @fs.read_text(tg_path) catch {
          err =>
            raise IoError(
              "failed to read TextGrid file '\{tg_path}': \{Repr(err)}",
            )
        }
        Some(text)
      }
      None => None
    }
  } else {
    None
  }
  let out_path = get_opt_string(sub_matches, root_matches, "output")
  if sub_name == "psola" && out_path is None {
    raise InvalidArg(
      "psola requires -o / --output <output.wav> (or '-o -' to write WAV bytes to stdout)",
    )
  }
  let result = execute_subcommand(
    sub_name, sub_matches, root_matches, wav, textgrid_src,
  )
  match result {
    TextOut(text) =>
      match out_path {
        Some(path) if path != "-" =>
          @fs.write_text(path, text, create_mode=CreateOrTruncate) catch {
            err =>
              raise IoError("failed to write output '\{path}': \{Repr(err)}")
          }
        _ =>
          @stdio.stdout.text.write(text) catch {
            err => raise IoError("failed to write to stdout: \{Repr(err)}")
          }
      }
    BinaryOut(bytes) =>
      match out_path {
        Some(path) if path != "-" =>
          @fs.write_binary(path, bytes[:], create_mode=CreateOrTruncate) catch {
            err =>
              raise IoError(
                "failed to write binary output '\{path}': \{Repr(err)}",
              )
          }
        _ =>
          @stdio.stdout.write(bytes[:]) catch {
            err =>
              raise IoError("failed to write binary to stdout: \{Repr(err)}")
          }
      }
  }
}

///|
async fn main {
  let raw_args = @env.args()
  let argv : Array[String] = if raw_args.length() > 1 {
    let sliced : Array[String] = Array(capacity=raw_args.length() - 1)
    for i in 1..<raw_args.length() {
      sliced.push(raw_args[i])
    }
    sliced
  } else {
    []
  }
  let cmd = build_command()
  match @argparse.parse_outcome(cmd, argv=argv[:], env=@env.get_env_vars()) {
    Help(text) => {
      @stdio.stdout.text.write(text + "\n") catch {
        _ => ()
      }
      @env.exit(0)
    }
    Version(text) => {
      @stdio.stdout.text.write(text + "\n") catch {
        _ => ()
      }
      @env.exit(0)
    }
    Failed(err) => {
      write_stderr_line("\{err}")
      @env.exit(2)
    }
    Parsed(matches) =>
      run_cli(matches) catch {
        err => {
          write_stderr_line("ngan: error: \{err.message()}")
          @env.exit(1)
        }
      }
  }
}
