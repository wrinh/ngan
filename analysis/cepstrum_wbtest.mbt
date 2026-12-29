// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

// Whitebox tests for `power_cepstrogram` and `cpps`.

///|
test "power_cepstrogram and cpps distinguish harmonic pulse train from noise" {
  let fs = 16000.0
  let n = 16000
  // Periodic glottal pulse train at 200 Hz (T0 = 0.005 s) through an all-pole filter.
  let r = @math.exp(-@math.PI * 100.0 / fs)
  let th = 2.0 * @math.PI * 500.0 / fs
  let a1 = -2.0 * r * @math.cos(th)
  let a2 = r * r
  let harmonic : FixedArray[Double] = FixedArray::make(n, 0.0)
  let mut phase = 0.0
  let mut since = 100
  for i in 0..<n {
    phase += 2.0 * @math.PI * 200.0 / fs
    if phase >= 2.0 * @math.PI {
      phase -= 2.0 * @math.PI
      since = 0
    } else {
      since += 1
    }
    let exc = @math.exp(-since.to_double() * 0.2) + 0.005 * prand(i)
    let p1 = if i >= 1 { a1 * harmonic[i - 1] } else { 0.0 }
    let p2 = if i >= 2 { a2 * harmonic[i - 2] } else { 0.0 }
    harmonic[i] = exc - p1 - p2
  }
  let pc_h = power_cepstrogram(harmonic, sample_rate=fs)
  assert_true(pc_h.number_of_time_frames > 100)
  assert_true(pc_h.number_of_quefrency_bins > 100)
  assert_true(pc_h.db_at(t=0.5, q=0.005) is Some(_))
  guard cpps(pc_h) is Some(cpps_h) else { fail("expected CPPS for harmonic") }
  assert_true(cpps_h > 8.0)

  // Pure noise has flat cepstrum and low CPPS.
  let noise : FixedArray[Double] = FixedArray::make(n, 0.0)
  for i in 0..<n {
    noise[i] = prand(i) * 0.5
  }
  let pc_n = power_cepstrogram(noise, sample_rate=fs)
  guard cpps(pc_n) is Some(cpps_n) else { fail("expected CPPS for noise") }
  assert_true(cpps_h > cpps_n + 4.0)
}

///|
test "two-axis smoothing keeps unit power outside a large DC row and column" {
  let nt = 50
  let nq = 60
  for (wt, wq) in [(5.0, 5.0), (37.0, 41.0), (95.0, 115.0)] {
    let grid = FixedArray::make(nt * nq, 1.0)
    for t in 0..<nt {
      grid[t] = 1.0e18
    }
    for q in 0..<nq {
      grid[q * nt] = 1.0e18
    }
    smooth_cepstral_grid(grid, nq, nt, wt, wq)
    assert_true(approx(grid[nt * nq - 1], 1.0, 1.0e-12))
  }
}

///|
test "interpolated means preserve small powers away from the DC spike" {
  for width in [5.0, 10.0, 36.0, 41.5, 98.0] {
    let n = 60
    let line = FixedArray::make(n, 1.0)
    let tmp = FixedArray::make(n, 0.0)
    let pref = FixedArray::make(n, 0.0)
    let suff = FixedArray::make(n, 0.0)
    line[0] = 1.0e18
    smooth_line(line, n, width, false, pref, suff, tmp)
    assert_true(approx(tmp[n - 1], 1.0, 1.0e-12))
    for i in 0..<n {
      line[i] = 1.0 + 0.5 * prand(i)
    }
    // Independent trapezoidal integration of the piecewise linear signal.
    for time_axis in [false, true] {
      smooth_line(line, n, width, time_axis, pref, suff, tmp)
      for i in 0..<n {
        let left = i.to_double() - width * 0.5
        let right = i.to_double() + width * 0.5
        let mut area = 0.0
        let mut span = 0.0
        for k in 0..<(n - 1) {
          let l = @math.dmax(0.0, left - k.to_double())
          let r = @math.dmin(1.0, right - k.to_double())
          if l < r {
            area += (r - l) *
              (line[k] + 0.5 * (l + r) * (line[k + 1] - line[k]))
            span += r - l
          }
        }
        if time_axis {
          let l = @math.dmin(0.5, @math.dmax(0.0, -left))
          let r = @math.dmin(0.5, @math.dmax(0.0, right - (n - 1).to_double()))
          area += l * line[0] + r * line[n - 1]
          span += l + r
        }
        assert_true(approx(tmp[i], area / span, 1.0e-12))
      }
    }
  }
}

///|
test "Theil-Sen slope selection agrees with sorting every pair, including ties" {
  for n in [3, 4, 11, 13, 14, 15, 16, 17, 42, 64, 85, 111, 490, 491] {
    let xs = FixedArray::make(n, 0.0)
    let ys = FixedArray::make(n, 0.0)
    for mode in 0..<7 {
      let mut sx = 0.0
      let mut sxx = 0.0
      let slopes : Array[Double] = []
      for i in 0..<n {
        xs[i] = if mode == 0 {
          @math.ln((i + 10).to_double() * 0.0001)
        } else {
          i.to_double()
        }
        ys[i] = match mode {
          1 => (i % 4).to_double()
          2 => 1.0
          3 => 1.0 - 2.0 * xs[i]
          4 => if i == 0 { 1.0e6 } else { prand(i) }
          5 => if i == n - 1 { -1.0e6 } else { prand(i) }
          6 => 0.25 * xs[i] + (i % 5).to_double()
          _ => 2.0 - 3.0 * xs[i] + prand(i) * 10.0
        }
        sx += xs[i]
        sxx += xs[i] * xs[i]
        for j in 0..<i {
          slopes.push((ys[i] - ys[j]) / (xs[i] - xs[j]))
        }
      }
      slopes.sort()
      let m = slopes.length()
      let expected = 0.5 * (slopes[(m - 1) / 2] + slopes[m / 2])
      let plan = TrendPlan::new(
        xs,
        sx,
        n.to_double() * sxx - sx * sx,
        "robust_slow",
      )
      let (_, slope) = plan.fit(ys)
      assert_true(
        approx(slope, expected, 1.0e-9),
        msg="n=\{n} mode=\{mode}: \{slope} vs \{expected}",
      )
    }
  }
}

///|
test "median quickselect handles duplicates, constants, and even/odd lengths" {
  let a = FixedArray::make(10, -3.5)
  assert_eq(median_in_place(a, 10), -3.5)
  assert_eq(median_in_place(a, 9), -3.5)
  let dup : FixedArray[Double] = [5.0, -5.0, 4.0, -2.0, 2.0, -2.0, 1.0, 0.0]
  assert_eq(median_in_place(dup, 8), 0.5)
  assert_eq(median_in_place([-1.0, 3.0], 2), 1.0)
}
