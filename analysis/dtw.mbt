// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

///|
/// Closed-end dynamic time warping of two row-major feature matrices.
/// Local cost is Euclidean. Distance is total cost divided by path length.
/// A Sakoe-Chiba radius limits |i-j|, including the two endpoints. Retain
/// two cost rows and one traceback byte per visited cell. Ties prefer the
/// diagonal. None signals invalid data, unreachable ends or a cell limit.
pub fn dtw(
  a : FixedArray[Double],
  b : FixedArray[Double],
  dimensions~ : Int32 = 1,
  radius? : Int32,
  max_cells~ : Int32 = 16000000,
) -> @types.DtwResult? {
  let d = dimensions
  if d <= 0 || a.length() % d != 0 || b.length() % d != 0 {
    return None
  }
  let n = a.length() / d
  let m = b.length() / d
  let r = radius.unwrap_or(n.max(m)).min(n.max(m))
  if n == 0 || m == 0 || r < (n - m).abs() || max_cells < n {
    return None
  }
  let mut cells = 0
  for i in 0..<n {
    let width = (i + r + 1).min(m) - (i - r).max(0)
    if width > max_cells - cells {
      return None
    }
    cells += width
  }
  let trace : FixedArray[Byte] = FixedArray::make(cells, 0)
  let inf = 1.0 / 0.0
  let mut prev = FixedArray::make(m + 1, inf)
  let mut cur = FixedArray::make(m + 1, inf)
  prev[0] = 0.0
  let mut pos = 0
  for i in 0..<n {
    let lo = (i - r).max(0)
    let hi = (i + r + 1).min(m)
    cur[lo] = inf
    for j in lo..<hi {
      let mut square = 0.0
      for k in 0..<d {
        let delta = a[i * d + k] - b[j * d + k]
        square += delta * delta
      }
      let mut best = prev[j]
      let mut direction : Byte = 0
      if prev[j + 1] < best {
        best = prev[j + 1]
        direction = 1
      }
      if cur[j] < best {
        best = cur[j]
        direction = 2
      }
      cur[j + 1] = best + square.sqrt()
      trace[pos] = direction
      pos += 1
    }
    let tmp = prev
    prev = cur
    cur = tmp
  }
  let cost = prev[m]
  guard cost < inf else { return None }
  let path : Array[(Int32, Int32)] = []
  let mut i = n - 1
  let mut j = m - 1
  while true {
    path.push((i, j))
    if i == 0 && j == 0 {
      break
    }
    let hi = (i + r + 1).min(m)
    let dir = trace[pos - hi + j]
    if dir != 2 {
      pos -= hi - (i - r).max(0)
      i -= 1
    }
    if dir != 1 {
      j -= 1
    }
  }
  for k in 0..<(path.length() / 2) {
    let other = path.length() - 1 - k
    let tmp = path[k]
    path[k] = path[other]
    path[other] = tmp
  }
  Some({ cost, distance: cost / path.length().to_double(), path, })
}
