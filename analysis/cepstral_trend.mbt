// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

// Praat 7's PowerCepstrumWorkspace maps Robust slow to Theil-Sen,
// Robust to Siegel's repeated median, and Least squares to OLS.

///|
priv struct TrendPlan {
  x : FixedArray[Double]
  sx : Double
  denom : Double
  fit_method : String
  slope_scale : Double
  slopes : FixedArray[Double]
  residual : FixedArray[Double]
  order : FixedArray[Int32]
  temp : FixedArray[Int32]
}

///|
fn TrendPlan::new(
  x : FixedArray[Double],
  sx : Double,
  denom : Double,
  fit_method : String,
) -> TrendPlan {
  let n = x.length()
  // Mean |x[j]-x[i]| for increasing x in linear time. The scale
  // estimates an initial step only. Exact ranks decide the result.
  let mut sum_dx = 0.0
  for i in 0..<n {
    sum_dx += x[i] * (2 * i + 1 - n).to_double()
  }
  let slope_scale = if sum_dx > 0.0 {
    2.0 * @math.PI.sqrt() / sum_dx
  } else {
    0.0
  }
  {
    x,
    sx,
    denom,
    fit_method,
    slope_scale,
    slopes: FixedArray::make(6 * n, 0.0),
    residual: FixedArray::make(n, 0.0),
    order: FixedArray::make(n, 0),
    temp: FixedArray::make(n, 0),
  }
}

///|
// For increasing x, a slope (i,j) is below m exactly when the two
// residuals y-m*x are inverted. Count inversions with a stable merge
// sort, retaining the permutation so we can enumerate a narrow bracket.
fn TrendPlan::rank(
  self : TrendPlan,
  y : FixedArray[Double],
  m : Double,
) -> Double {
  let n = y.length()
  let v = self.residual
  let mut src = self.order
  let mut dst = self.temp
  let mut rank = 0.0
  // Insertion-sort short runs directly while building the residuals.
  // Equal values keep their original order (strict inversions).
  for i in 0..<n {
    let z = y[i] - m * self.x[i]
    v[i] = z
    let start = i - (i & 7)
    let mut j = i
    while j > start && v[src[j - 1]] > z {
      src[j] = src[j - 1]
      j -= 1
    }
    src[j] = i
    rank += (i - j).to_double()
  }
  let mut w = 8
  while w < n {
    let mut start = 0
    while start < n {
      let mid = (start + w).min(n)
      let end = (mid + w).min(n)
      let mut i = start
      let mut j = mid
      let mut k = start
      while i < mid && j < end {
        let a = src[i]
        let b = src[j]
        if v[a] <= v[b] {
          dst[k] = a
          i += 1
        } else {
          rank += (mid - i).to_double()
          dst[k] = b
          j += 1
        }
        k += 1
      }
      while i < mid {
        dst[k] = src[i]
        i += 1
        k += 1
      }
      while j < end {
        dst[k] = src[j]
        j += 1
        k += 1
      }
      start = end
    }
    let swap = src
    src = dst
    dst = swap
    w *= 2
  }
  if !physical_equal(src, self.order) {
    for i in 0..<n {
      self.order[i] = src[i]
    }
  }
  rank
}

///|
// Move an existing residual order to a nearby trial slope. The lines
// have distinct, increasing x coordinates, so every inversion is one
// pair crossing the interval. A wide interval falls back to a full
// rank query and overwrites the partially sorted order.
fn TrendPlan::crossings(
  self : TrendPlan,
  y : FixedArray[Double],
  m : Double,
  forward : Bool,
) -> Int32 {
  let x = self.x
  let order = self.order
  let v = self.residual
  let n = x.length()
  for i in 0..<n {
    v[i] = y[i] - m * x[i]
  }
  let mut count = 0
  for k in 1..<n {
    let j = order[k]
    let mut p = k
    while p > 0 {
      let i = order[p - 1]
      if v[i] < v[j] || (v[i] == v[j] && i < j) {
        break
      }
      if (i < j) != forward || count == self.slopes.length() {
        return -1
      }
      self.slopes[count] = (y[j] - y[i]) / (x[j] - x[i])
      count += 1
      order[p] = i
      p -= 1
    }
    order[p] = j
  }
  count
}

///|
fn TrendPlan::select_slope(
  self : TrendPlan,
  count : Int32,
  k : Int32,
  even : Bool,
) -> Double {
  let upper = quickselect(self.slopes, count, k)
  if even {
    let mut lower = self.slopes[0]
    for i in 1..<k {
      lower = @math.dmax(lower, self.slopes[i])
    }
    return 0.5 * (lower + upper)
  }
  upper
}

///|
// Select the median slope with linear storage. Rank queries bound the
// median. Near the target reuse the order and select from the crossings
// directly instead of running another full sort and a separate final pass.
fn TrendPlan::theil(
  self : TrendPlan,
  y : FixedArray[Double],
  guess : Double,
) -> Double {
  let n = y.length()
  let x = self.x
  let pairs = n.to_double() * (n - 1).to_double() * 0.5
  let mid = @math.floor(pairs * 0.5)
  let even = 2.0 * mid == pairs
  let capacity = self.slopes.length().to_double()
  if pairs <= capacity {
    let mut count = 0
    for i in 1..<n {
      for j in 0..<i {
        self.slopes[count] = (y[i] - y[j]) / (x[i] - x[j])
        count += 1
      }
    }
    return self.select_slope(count, mid.to_int(), even)
  }
  let mut lo = 0.0
  let mut hi = 0.0
  let mut low_rank = 0.0
  let mut high_rank = pairs
  let mut sum = 0.0
  let mut sum_sq = 0.0
  let mut min_y = y[0]
  let mut max_y = y[0]
  for i in 0..<n {
    let z = y[i] - guess * x[i]
    sum += z
    sum_sq += z * z
    min_y = @math.dmin(min_y, y[i])
    max_y = @math.dmax(max_y, y[i])
  }
  if min_y == max_y {
    return 0.0
  }
  let mut have_lo = false
  let mut have_hi = false
  let mut m = guess
  let mut rank = self.rank(y, m)
  // Estimate rank density under Gaussian residuals only to choose the
  // first step. Double it until we have a bracket.
  let mean = sum / n.to_double()
  let variance = sum_sq / n.to_double() - mean * mean
  let mut step = if variance > 0.0 && self.slope_scale > 0.0 {
    variance.sqrt() *
    self.slope_scale *
    (@math.abs(rank - mid) + 0.5 * n.to_double())
  } else {
    (max_y - min_y) / (x[n - 1] - x[0])
  }
  for _ in 0..<80 {
    if even && rank == mid {
      // The nearest crossing on either side must be between two
      // adjacent lines in the residual order at this slope.
      let mut before = -1.0e300
      let mut after = 1.0e300
      for k in 1..<n {
        let i = self.order[k - 1]
        let j = self.order[k]
        let slope = (y[j] - y[i]) / (x[j] - x[i])
        if i > j {
          before = @math.dmax(before, slope)
        } else {
          after = @math.dmin(after, slope)
        }
      }
      return 0.5 * (before + after)
    }
    let forward = rank <= mid
    if forward {
      have_lo = true
      lo = m
      low_rank = rank
    } else {
      have_hi = true
      hi = m
      high_rank = rank
    }
    let narrow = have_lo && have_hi && high_rank - low_rank <= capacity
    let next = if narrow {
      if forward {
        hi
      } else {
        lo
      }
    } else if !have_lo {
      let next = m - step
      step *= 2.0
      next
    } else if !have_hi {
      let next = m + step
      step *= 2.0
      next
    } else {
      let f = @math.dmin(
        0.85,
        @math.dmax(0.15, (mid + 0.5 - low_rank) / (high_rank - low_rank)),
      )
      let trial = lo + f * (hi - lo)
      if trial <= lo || trial >= hi {
        return trial
      }
      trial
    }
    if narrow || @math.abs(rank - mid) <= 0.5 * capacity {
      let count = self.crossings(y, next, forward)
      if count >= 0 {
        let new_rank = if forward {
          rank + count.to_double()
        } else {
          rank - count.to_double()
        }
        let lower = @math.dmin(rank, new_rank)
        let upper = @math.dmax(rank, new_rank)
        if (lower < mid || (!even && lower == mid)) && upper > mid {
          return self.select_slope(count, (mid - lower).to_int(), even)
        }
        rank = new_rank
        m = next
        continue
      }
    }
    m = next
    rank = self.rank(y, m)
  }
  // A group of coincident slopes may straddle the target at every
  // representable trial. In that case the common limit is the median.
  m
}

///|
fn TrendPlan::fit(self : TrendPlan, y : FixedArray[Double]) -> (Double, Double) {
  let x = self.x
  let n = x.length()
  let mut sy = 0.0
  let mut sxy = 0.0
  for i in 0..<n {
    sy += y[i]
    sxy += x[i] * y[i]
  }
  let nf = n.to_double()
  let ls = if self.denom > 0.0 {
    (nf * sxy - self.sx * sy) / self.denom
  } else {
    0.0
  }
  if self.fit_method == "least_squares" {
    return ((sy - ls * self.sx) / nf, ls)
  }
  let slope = if self.fit_method == "robust" {
    // Praat 7.0 SlopeSelector::getSlope_Siegel takes the outer median
    // over a view of length n - 1. Skip the unused last row entirely.
    for i in 0..<(n - 1) {
      let mut k = 0
      for j in 0..<n {
        if i != j {
          self.slopes[k] = (y[j] - y[i]) / (x[j] - x[i])
          k += 1
        }
      }
      self.residual[i] = median_in_place(self.slopes, n - 1)
    }
    median_in_place(self.residual, n - 1)
  } else {
    self.theil(y, ls)
  }
  for i in 0..<n {
    self.residual[i] = y[i] - slope * x[i]
  }
  (median_in_place(self.residual, n), slope)
}
