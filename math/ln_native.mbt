// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

///|
// The native core ln allocates tuples for normalize and frexp. Reduce
// positive normal binary64 values directly on this hot path for cepstral
// and filterbank powers. Keep the core's split ln(2) and evaluation order.
//
// Logarithm coefficients from fdlibm (as used by moonbitlang/core/math).
// Copyright (C) 1993 by Sun Microsystems, Inc. All rights reserved.
// Developed at SunPro, a Sun Microsystems, Inc. business.
// Permission to use, copy, modify, and distribute this
// software is freely granted, provided that this notice
// is preserved.
#cfg(target="native")
pub fn ln(x : Double) -> Double {
  let bits = x.reinterpret_as_uint64()
  let exponent = bits >> 52
  if exponent == 0 || exponent >= 2047 {
    return @m.ln(x)
  }
  // x = 2^k * (1+f), with sqrt(1/2) <= 1+f < sqrt(2).
  let mantissa = bits & 0x000fffffffffffffUL
  let adjust = (mantissa >= 0x6a09e667f3bcdUL).to_int()
  let k = (exponent.to_int() - 1023 + adjust).to_double()
  let f = (((1023 - adjust).to_uint64() << 52) | mantissa).reinterpret_as_double() -
    1.0
  let s = f / (2.0 + f)
  let z = s * s
  let w = z * z
  let odd = z *
    (
      0.6666666666666735130 +
      w *
      (
        0.2857142874366239149 +
        w * (0.1818357216161805012 + w * 0.1479819860511658591)
      )
    )
  let even = w *
    (
      0.3999999999940941908 +
      w * (0.2222219843214978396 + w * 0.1531383769920937332)
    )
  let h = 0.5 * f * f
  k * 0.69314718036912381649 -
  (h - (s * (h + (odd + even)) + k * 1.90821492927058770002e-10) - f)
}
