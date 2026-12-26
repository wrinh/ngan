# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 ngan contributors
"""Regenerate the independent PCM inputs and Praat outputs used by CI.

Run with Python 3.12, numpy==2.3.5 and praat-parselmouth==0.4.7.
No ngan code or compiled artifacts are used here.
"""

import json
import math
from pathlib import Path

import numpy as np
import parselmouth as pm

DEST = Path(__file__).resolve().parents[1] / "test" / "fixtures"
FS = 16000
N = 8192


def sound(name, values):
    scaled = np.rint(values * 32768)
    if not np.all((-32768 <= scaled) & (scaled <= 32767)):
        raise ValueError(f"{name} would overflow 16-bit PCM")
    pcm = scaled.astype("<i2")
    (DEST / f"{name}.s16le").write_bytes(pcm.tobytes())
    # Run Praat on exactly the quantized values the SDK will read.
    return pm.Sound(pcm.astype(float) / 32768, sampling_frequency=FS)


def contour(obj, values):
    return dict(t1=obj.x1, dt=obj.dx, frames=obj.nx, values=values)


def main():
    if (pm.VERSION, pm.PRAAT_VERSION) != ("0.4.7", "6.1.38"):
        raise RuntimeError("Expected praat-parselmouth 0.4.7 with Praat 6.1.38")
    DEST.mkdir(exist_ok=True)
    rng = np.random.default_rng(42)
    t = np.arange(N) / FS
    phase = 2 * np.pi * (160 * t + 90 * t**2)
    glide = (0.32 + 0.18 * t) * np.sin(phase) + 0.09 * np.sin(2 * phase)
    glide += 0.012 * rng.standard_normal(N)
    # A 30 ms fade on either side of the silent interval.
    glide *= np.clip(np.maximum(0.2 - t, t - 0.3) / 0.03, 0.0, 1.0)
    s = sound("glide", glide)
    ref = dict(praat=pm.PRAAT_VERSION, parselmouth=pm.VERSION, sampleRate=FS)
    for method, pitch, hnr in [
        ("ac", s.to_pitch_ac(), s.to_harmonicity_ac(periods_per_window=4.5)),
        ("cc", s.to_pitch_cc(), s.to_harmonicity_cc(periods_per_window=1.0)),
    ]:
        ref["pitch_" + method] = contour(pitch, [
            float(f) if f else None for f in pitch.selected_array["frequency"]
        ])
        ref["hnr_" + method] = contour(hnr, [
            float(db) if db > -200 else None for db in hnr.values[0]
        ])

    intensity = s.to_intensity()
    ref["intensity"] = contour(intensity, intensity.values[0].tolist())
    spec = s.to_spectrogram()
    # Keep a cross-section of the PSD including edges and the internal pause.
    ref["spectrogram"] = dict(
        t1=spec.x1, dt=spec.dx, frames=spec.nx, f1=spec.y1, df=spec.dy, bands=spec.ny,
        bins=[[b, i, float(spec.values[b, i])] for b in [0, 5, 7, 12, 40, spec.ny - 1]
              for i in [0, 30, 92, 125, 178, 202, spec.nx - 1]],
    )
    ref["centroid"] = s.to_spectrum().get_center_of_gravity(power=2.0)

    # Isolate a single Burg pole pair and compensate for 50 Hz pre-emphasis.
    radius = math.exp(-math.pi * 150 / FS)
    c = 2 * radius * math.cos(2 * math.pi * 1500 / FS)
    alpha = math.exp(-2 * math.pi * 50 / FS)
    y = np.zeros(N)
    x = np.zeros(N)
    for i, noise in enumerate(rng.uniform(-0.005, 0.005, N)):
        y[i] = c * y[i - 1] - radius**2 * y[i - 2] + noise
        x[i] = y[i] + alpha * x[i - 1]
    resonance = sound("resonance", x)
    burg = resonance.to_formant_burg(max_number_of_formants=1, maximum_formant=FS / 2)
    ref["burg"] = contour(burg, [
        [burg.get_value_at_time(1, t), burg.get_bandwidth_at_time(1, t)]
        for t in burg.xs()
    ])
    (DEST / "praat.json").write_text(json.dumps(ref, indent=2, allow_nan=False) + "\n")


if __name__ == "__main__":
    main()
