# SPDX-License-Identifier: GPL-3.0-or-later
# Run with Praat 7.0. The command reads signed 16-bit LE mono at 16000 Hz.
if praatVersion$ <> "7.0"
    exitScript: "Expected Praat 7.0"
endif
writeInfoLine: "{ ""praat"": """, praatVersion$, """, ""sounds"": ["
for index from 1 to 2
    sound$ = if index = 1 then "glide" else "resonance" fi
    if sound$ <> "glide"
        appendInfoLine: ","
    endif
    s = Read Sound from raw 16-bit Little Endian file: "../test/fixtures/" + sound$ + ".s16le"
    appendInfoLine: "{ ""name"": """, sound$, """, ""formants"": ["
    To Formant (burg): 0, 5, 5500, 0.025, 50
    n = Get number of frames
    for i from 1 to n
        t = Get time from frame number: i
        nf = Get number of formants: i
        line$ = "[" + string$(t)
        for j from 1 to nf
            f = Get value at time: j, t, "Hertz", "Linear"
            b = Get bandwidth at time: j, t, "Hertz", "Linear"
            line$ += ", " + string$(f) + ", " + string$(b)
        endfor
        appendInfoLine: line$, if i < n then "]," else "]" fi
    endfor
    appendInfoLine: "], ""mfcc"": ["
    selectObject: s
    To MFCC: 12, 0.015, 0.005, 100, 100, 0
    n = Get number of frames
    for i from 1 to n
        c0 = Get c0 value in frame: i
        line$ = "[" + string$(c0)
        for j from 1 to 12
            c = Get value in frame: i, j
            line$ += ", " + string$(c)
        endfor
        appendInfoLine: line$, if i < n then "]," else "]" fi
    endfor
    selectObject: s
    To PowerCepstrogram: 60, 0.002, 5000, 50
    # The 7.0 executable uses randomized slope selection on large fits.
    # Keep all pairs in the direct branch for a reproducible Theil-Sen test.
    cpp = Get CPPS: "yes", 0.02, 0.0005, 60, 330, 0.05, "Parabolic", 0.001, 0.002, "Exponential decay", "Robust slow"
    tilted = Get CPPS: "yes", 0.02, 0.0005, 60, 330, 0.05, "Parabolic", 0.001, 0.05, "Exponential decay", "Least squares"
    siegel = Get CPPS: "yes", 0.02, 0.0005, 60, 330, 0.05, "Parabolic", 0.001, 0.021, "Exponential decay", "Robust"
    ls = Get CPPS: "no", 0.01, 0.001, 60, 330, 0.05, "Parabolic", 0.001, 0.05, "Straight", "Least squares"
    appendInfoLine: "], ""theilShort"": ", cpp, ", ""leastSquares"": ", ls, ", ""tilted"": ", tilted, ", ""siegel"": ", siegel
    if sound$ = "glide"
        selectObject: s
        To Pitch (ac): 0, 75, 15, "no", 0.03, 0.45, 0.01, 0.35, 0.14, 600
        plusObject: s
        To PointProcess (cc)
        np = Get number of points
        plusObject: s
        loc = Get shimmer (local): 0, 0, 0.8/600, 1.25/75, 1.3, 1.6
        db = Get shimmer (local_dB): 0, 0, 0.8/600, 1.25/75, 1.3, 1.6
        a3 = Get shimmer (apq3): 0, 0, 0.8/600, 1.25/75, 1.3, 1.6
        a5 = Get shimmer (apq5): 0, 0, 0.8/600, 1.25/75, 1.3, 1.6
        a11 = Get shimmer (apq11): 0, 0, 0.8/600, 1.25/75, 1.3, 1.6
        dda = Get shimmer (dda): 0, 0, 0.8/600, 1.25/75, 1.3, 1.6
        appendInfoLine: ", ""pulses"": ", np, ", ""shimmer"": [", loc, ", ", db, ", ", a3, ", ", a5, ", ", a11, ", ", dda, "]"
    endif
    appendInfoLine: "}"
endfor
appendInfoLine: "]}"
