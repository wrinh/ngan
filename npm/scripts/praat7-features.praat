# SPDX-License-Identifier: GPL-3.0-or-later
# Numerical checkpoints for the extended analysis API.
if praatVersion$ <> "7.0"
    exitScript: "Expected Praat 7.0"
endif
s = Read Sound from raw 16-bit Little Endian file: "../test/fixtures/glide.s16le"
writeInfoLine: "{ ""lpc"": ["
To LPC (burg): 16, 0.025, 0.005, 50
indices# = {1, 9, 33, 78, 93}
for idx to size(indices#)
    i = indices#[idx]
    gain = Get gain in frame: i
    a# = Get coefficients in frame: i
    row$ = "[" + string$(i) + ", " + string$(gain)
    for j to size(a#)
        row$ += ", " + string$(a#[j])
    endfor
    appendInfoLine: row$, if i = 93 then "]" else "]," fi
endfor
selectObject: s
To Spectrum: "yes"
appendInfoLine: "], ""spectrum"": ["
indices# = {1, 90, 101, 1405, 4097}
for idx to size(indices#)
    i = indices#[idx]
    re = Get real value in bin: i
    im = Get imaginary value in bin: i
    appendInfoLine: "[", i, ", ", re, ", ", im, if i = 4097 then "]" else "]," fi
endfor
c = To Cepstrum
appendInfoLine: "], ""cepstrum"": ["
indices# = {1, 2, 10, 73, 4097}
for idx to size(indices#)
    i = indices#[idx]
    v = object[c, 1, i]
    appendInfoLine: "[", i, ", ", v, if i = 4097 then "]" else "]," fi
endfor
selectObject: s
path = To FormantPath (burg): 0.005, 5, 5500, 0.025, 50, 0.05, 4
To Matrix (qsums): 4
appendInfoLine: "], ""quality"": ["
indices# = {1, 33, 78, 93}
for idx to size(indices#)
    i = indices#[idx]
    row$ = "[" + string$(i)
    for j to 9
        q = Get value in cell: j, i
        row$ += ", " + string$(q)
    endfor
    appendInfoLine: row$, if i = 93 then "]" else "]," fi
endfor
selectObject: path
Extract Formant
n = Get number of frames
appendInfoLine: "], ""frames"": ", n, ", ""middle"": ["
indices# = {1, 9, 33, 78, 93}
for idx to size(indices#)
    i = indices#[idx]
    t = Get time from frame number: i
    f = Get value at time: 1, t, "Hertz", "Linear"
    b = Get bandwidth at time: 1, t, "Hertz", "Linear"
    appendInfoLine: "[", i, ", ", t, ", ", f, ", ", b, if i = 93 then "]" else "]," fi
endfor
padded = Create Sound from formula: "padded", 1, 0, 1, 16000, "if col > 4000 and col <= 12192 then object[s, 1, col - 4000] else 0 fi"
To TextGrid (silences): 100, 0, -25, 0.1, 0.1, "silent", "sounding"
t1 = Get start time of interval: 1, 2
t2 = Get end time of interval: 1, 2
appendInfoLine: "], ""sounding"": [", t1, ", ", t2, "],"
selectObject: path
To Matrix (stress): 0.035, "3 3 3 3", 1.25
appendInfoLine: """stress"": ["
indices# = {1, 2, 9, 33, 47, 78, 93}
for idx to size(indices#)
    i = indices#[idx]
    row$ = "[" + string$(i)
    for j to 9
        value = Get value in cell: j, i
        row$ += ", " + (if value = undefined then "null" else string$(value) fi)
    endfor
    appendInfoLine: row$, if i = 93 then "]" else "]," fi
endfor
selectObject: path
To Matrix (stress): 0.045, "2 3 4", 1.5
custom = Get value in cell: 3, 33
appendInfoLine: "], ""custom"": ", custom, ","
selectObject: path
Path finder: 1, 1, 1, 1, 5, 0.035, "3 3 3 3", 1.25
Extract Formant
appendInfoLine: """selected"": ["
for i to n
    t = Get time from frame number: i
    f = Get value at time: 1, t, "Hertz", "Linear"
    appendInfo: if f = undefined then "null" else string$(f) fi, if i = n then "]," else "," fi
endfor
appendInfoLine: ""
selectObject: padded
To TextGrid (speech activity, LTSF): 0, 0.3, 0.1, 70, 6000, -10, -35, 0.1, 0.1, "non-speech", "speech"
appendInfoLine: """vad"": ["
for j to 3
    count = Get number of intervals: j
    row$ = "["
    for i to count
        lab$ = Get label of interval: j, i
        stop = Get end time of interval: j, i
        row$ += "[""" + lab$ + """," + string$(stop) + "]" + (if i < count then "," else "" fi)
    endfor
    appendInfoLine: row$, if j = 3 then "]" else "]," fi
endfor
selectObject: path
Path finder: 1, 1, 1, 1, 150, 0.035, "3 3 3 3", 1.25
Extract Formant
appendInfoLine: "], ""wideModulation"": ["
for i to n
    t = Get time from frame number: i
    f = Get value at time: 1, t, "Hertz", "Linear"
    appendInfo: if f = undefined then "null" else string$(f) fi, if i = n then "]," else "," fi
endfor
appendInfoLine: ""
appendInfoLine: """gender"": ["
random_initializeWithSeedUnsafelyButPredictably (5489)
for j to 2
    selectObject: s
    ratio = if j = 1 then 1.2 else 0.85 fi
    Change gender: 75, 600, ratio, 200, 0, 1.25
    length = Get number of samples
    rms = Get root-mean-square: 0.06, 0.19
    To Pitch: 0, 75, 600
    median = Get quantile: 0.06, 0.19, 0.5, "Hertz"
    appendInfoLine: "[", ratio, ",", length, ",", rms, ",", median, if j = 1 then "]," else "]" fi
endfor
appendInfoLine: "] }"
