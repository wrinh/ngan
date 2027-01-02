// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

///|
priv enum PitchJob {
  Ac(PitchBlock, PitchBuffers)
  Cc(PitchBlock, Int32, Double) // template length and physical window duration
}

///|
priv struct PitchBlock {
  samples : FixedArray[Double]
  base : Int32
  grid : FrameGrid
  sample_rate : Double
  pitch_floor : Double
  global_peak : Double
  minimum_lag : Int32
  lag_limit : Int32
  max_depth : Int32
  keep_limit : Int32
  silence_threshold : Double
  voicing_threshold : Double
  octave_cost : Double
  candidates : Array[Array[PitchCand]]
  unvoiced : FixedArray[Double]
}

///|
#cfg(target="native")
fn PitchJob::block(self : PitchJob) -> PitchBlock {
  match self {
    Ac(b, _) | Cc(b, _, _) => b
  }
}

///|
fn PitchJob::run(self : PitchJob) -> Unit {
  match self {
    Ac(b, scratch) => b.run_ac(scratch)
    Cc(b, n_tpl, window_dur) => b.run_cc(n_tpl, window_dur)
  }
}

///|
#cfg(target="native")
extern "C" fn pitch_worker_limit() -> Int32 = "ngan_pitch_workers"

///|
#cfg(target="native")
#borrow(blocks)
extern "C" fn pitch_fork_join(
  blocks : FixedArray[PitchJob],
  run : FuncRef[(PitchJob) -> Unit],
) -> Unit = "ngan_pitch_run"

///|
#cfg(not(target="native"))
fn PitchJob::analyze(self : PitchJob, workers? : Int32) -> Unit {
  ignore(workers)
  self.run()
}

///|
// Use the recording grid to round sample positions before subtracting
// the integer block offset. Include all samples needed for the local
// mean, peak, and correlation window on either side of each boundary.
#cfg(target="native")
fn PitchJob::slice(self : PitchJob, start : Int32, count : Int32) -> PitchJob {
  let b = self.block()
  let fs = b.sample_rate
  let period = @math.floor_int(fs / b.pitch_floor)
  let radius = 2 +
    (match self {
      Ac(_, p) => (p.win.length() / 2).max(period)
      Cc(_, n, width) =>
        (n + b.lag_limit).max(@math.ceil_int(width * fs)).max(period)
    })
  let lo = (b.grid.low_index(start, fs) - radius).max(0)
  let hi = (b.grid.low_index(start + count - 1, fs) + radius + 1).min(
    b.samples.length(),
  )
  // Native reference counts are not atomic. Each worker gets its own
  // sample interval, grid, outputs and FFT plan, built before dispatch.
  let samples = b.samples.make_and_blit(
    allocate_len=hi - lo,
    init=0.0,
    src_offset=lo,
    len=hi - lo,
  )
  let grid = {
    ..b.grid,
    first: b.grid.first + start,
    count,
    t1: b.grid.t1 + start.to_double() * b.grid.dt,
  }
  let block = {
    ..b,
    samples,
    base: lo,
    grid,
    candidates: Array(capacity=count),
    unvoiced: FixedArray::make(count, 0.0),
  }
  match self {
    Ac(_, p) =>
      Ac(
        block,
        if start == 0 {
          p
        } else {
          PitchBuffers::new(p.win.length(), p.gaussian)
        },
      )
    Cc(_, n, width) => Cc(block, n, width)
  }
}

///|
// Only frame analysis is independent. Join in grid order before running
// the single global Viterbi pass. No split or sample copy for short inputs.
#cfg(target="native")
fn PitchJob::analyze(self : PitchJob, workers? : Int32) -> Unit {
  let output = self.block()
  let n = output.grid.count
  // Amortize copying and plan setup across at least 48 frames per job.
  let size = if n < 128 {
    1
  } else {
    let limit = pitch_worker_limit().min(n / 48)
    workers.unwrap_or(limit).min(limit)
  }
  if size <= 1 {
    self.run()
    return
  }
  let blocks = FixedArray::makei(size, i => {
    let start = i * (n / size) + i.min(n % size)
    self.slice(start, n / size + (i < n % size).to_int())
  })
  pitch_fork_join(blocks, job => job.run())
  for job in blocks {
    let block = job.block()
    let offset = output.candidates.length()
    block.unvoiced.blit_to(
      output.unvoiced,
      dst_offset=offset,
      len=block.grid.count,
    )
    output.candidates.append(block.candidates[:])
  }
}
