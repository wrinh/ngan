// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

///|
/// Workspace reused for every track and frame. Each column holds a
/// Legendre basis vector weighted by inverse formant bandwidth.
priv struct StressFit {
  basis : FixedArray[Double]
  design : FixedArray[Double]
  residual : FixedArray[Double]
  norm2 : FixedArray[Double]
  radius : Int32
  stride : Int32
}

///|
fn StressFit::new(
  dt : Double,
  width : Double,
  n : Int32,
  max_terms : Int32,
) -> StressFit {
  let radius = @math.floor_int(@math.dmin(width / (2.0 * dt), n.to_double()))
  let stride = radius * 2 + 1
  let basis = FixedArray::make(stride * max_terms, 1.0)
  for i in 0..<stride {
    let x = (i - radius).to_double() * 2.0 * dt / width
    if max_terms > 1 {
      basis[stride + i] = x
    }
    for j in 2..<max_terms {
      let k = j.to_double()
      basis[j * stride + i] = (
          (2.0 * k - 1.0) * x * basis[(j - 1) * stride + i] -
          (k - 1.0) * basis[(j - 2) * stride + i]
        ) /
        k
    }
  }
  {
    basis,
    radius,
    stride,
    design: FixedArray::make(basis.length(), 0.0),
    residual: FixedArray::make(stride, 0.0),
    norm2: FixedArray::make(max_terms, 0.0),
  }
}

///|
/// One-sided Jacobi SVD. Only the column space and covariance trace
/// are needed, so we can discard the right singular vectors. Avoid
/// forming A'A, especially for one-sided windows at the edges.
fn StressFit::solve(self : StressFit, rows : Int32, p : Int32) -> Double {
  let { design: a, stride, norm2, residual, .. } = self
  if rows < p {
    return 0.0
  }
  for _ in 0..<32 {
    let mut changed = false
    for j in 1..<p {
      let b = j * stride
      for k in 0..<j {
        let l = k * stride
        let mut xx = 0.0
        let mut yy = 0.0
        let mut xy = 0.0
        for i in 0..<rows {
          let x = a[l + i]
          let y = a[b + i]
          xx += x * x
          yy += y * y
          xy += x * y
        }
        if @math.abs(xy) <= 1.0e-14 * (xx * yy).sqrt() {
          continue
        }
        changed = true
        let tau = (yy - xx) / (2.0 * xy)
        let t = (if tau < 0.0 { -1.0 } else { 1.0 }) /
          (@math.abs(tau) + (1.0 + tau * tau).sqrt())
        let c = 1.0 / (1.0 + t * t).sqrt()
        let s = t * c
        for i in 0..<rows {
          let x = a[l + i]
          let y = a[b + i]
          a[l + i] = c * x - s * y
          a[b + i] = s * x + c * y
        }
      }
    }
    if !changed {
      break
    }
  }
  let mut max2 = 0.0
  for j in 0..<p {
    let mut ss = 0.0
    for i in 0..<rows {
      let v = a[j * stride + i]
      ss += v * v
    }
    norm2[j] = ss
    max2 = @math.dmax(max2, ss)
  }
  let mut trace = 0.0
  for j in 0..<p {
    // DataModeler::tolerance = 1e-5 on singular values.
    if norm2[j] <= max2 * 1.0e-10 {
      continue
    }
    trace += 1.0 / norm2[j]
    let mut dot = 0.0
    for i in 0..<rows {
      dot += a[j * stride + i] * residual[i]
    }
    let scale = dot / norm2[j]
    for i in 0..<rows {
      residual[i] -= scale * a[j * stride + i]
    }
  }
  trace
}

///|
/// Praat FormantModeler_getStress. Each track contributes its own
/// degrees of freedom to the weighted chi-square before normalization.
fn StressFit::at(
  self : StressFit,
  tier : @types.FormantTier,
  t : Int32,
  terms : FixedArray[Int32],
  power : Double,
) -> Double? {
  let mut variance = 0.0
  let mut chi = 0.0
  let mut df = 0
  let mut parameters = 0
  let left = t - self.radius
  let right = (t + self.radius).min(tier.frames.length() - 1)
  for r, p in terms {
    let mut rows = 0
    for i in left.max(0)..<=right {
      let peaks = tier.frames[i].formants
      if r >= peaks.length() {
        continue
      }
      let peak = peaks[r]
      let w = if peak.bandwidth > 0.0 { 1.0 / peak.bandwidth } else { 1.0 }
      for j in 0..<p {
        self.design[j * self.stride + rows] = self.basis[j * self.stride +
          i -
          left] *
          w
      }
      self.residual[rows] = peak.frequency * w
      rows += 1
    }
    variance += self.solve(rows, p)
    let mut rss = 0.0
    for i in 0..<rows {
      rss += self.residual[i] * self.residual[i]
    }
    chi += (rows - p).to_double() * rss
    df += rows - p
    parameters += p
  }
  if df <= 0 || chi < 0.0 {
    return None
  }
  let value = (@math.pow(variance / parameters.to_double(), power) * chi).sqrt() /
    df.to_double()
  if value < 1.0 / 0.0 {
    Some(value)
  } else {
    None
  }
}
