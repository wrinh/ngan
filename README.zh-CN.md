# ngan

[English](README.md) · [简体中文](README.zh-CN.md)

[![CI](https://github.com/wrinh/ngan/actions/workflows/ci.yml/badge.svg)](https://github.com/wrinh/ngan/actions/workflows/ci.yml)
[![npm version](https://img.shields.io/npm/v/@wrinh/ngan.svg?logo=npm)](https://www.npmjs.com/package/@wrinh/ngan)
[![License: GPL-3.0-or-later](https://img.shields.io/badge/License-GPL--3.0--or--later-blue.svg)](LICENSE)
[![MoonBit WasmGC](https://img.shields.io/badge/MoonBit-WasmGC-purple.svg)](https://www.moonbitlang.com/)
[![Zero Dependencies](https://img.shields.io/badge/dependencies-0-brightgreen.svg)](npm/package.json)

**ngan [ŋan]**（「[言](https://xtext.kkn.moe/?q=%E8%A8%80&mode=default)」）是一个基于纯 [MoonBit](https://www.moonbitlang.com/) 编写、编译至 **WebAssembly GC** 的 [Praat](https://www.fon.hum.uva.nl/praat/) 兼容声学分析与 TD-PSOLA 语音合成引擎。它从零实现了 Praat 的核心声学分析与语音变换管线，除 `moonbitlang/core` 外无任何第三方依赖，让浏览器、Web Worker 与 Node.js 应用无需引入 20 MB 级的 Emscripten C++ 编译产物即可获得与 Praat 对齐的数值结果。

## 已实现的 Praat 命令对照

| ngan 接口 | 对应 Praat 命令 | 核心算法 |
| --- | --- | --- |
| `@ngan.intensity` | `To Intensity...` | Kaiser-20 加窗平均能量，dB SPL（参考声压 `2e-5 Pa`） |
| `@ngan.pitch_ac` | `To Pitch (ac)...` | Boersma (1993) 归一化自相关 + Viterbi 路径搜索 |
| `@ngan.pitch_cc` | `To Pitch (cc)...` | 前向互相关（`FCC_NORMAL`）+ Viterbi 路径搜索 |
| `@ngan.pitch_filtered_ac` | `To Pitch (filtered ac)...` | Praat 6.4+ 频域高斯低通衰减自相关 + Viterbi 路径搜索 |
| `@ngan.harmonicity_ac` / `harmonicity_cc` | `To Harmonicity (ac/cc)...` | 高斯窗自相关 / 互相关谐噪比 HNR（dB） |
| `@ngan.point_process_cc` | `To PointProcess (periodic, cc)...` | 互相关声门脉冲点序列提取 |
| `@ngan.jitter` / `shimmer` / `voice_breaks` / `voice_report` | `Voice report...` | Local/RAP/PPQ5/DDP 频率微扰、Local/dB/APQ3/5/11/DDA 振幅微扰、清音帧占比与断音次数/程度 |
| `@ngan.formants` | `To Formant (burg)...` | 高斯窗 + Burg LPC + Durand-Kerner 多项式求根 |
| `@ngan.track_formants` | `Formant: Track...` | Viterbi 动态规划共振峰轨迹跟踪 |
| `@ngan.spectrogram` | `To Spectrogram...` | 高斯窗 FFT 功率谱密度语谱图（Pa²/Hz） |
| `@ngan.mel_spectrogram` / `bark_spectrogram` | `To MelSpectrogram...` / `To BarkSpectrogram...` | Mel 三角滤波器组与 Bark（Sekey–Hanson）听觉滤波器组（dB SPL） |
| `@ngan.mfcc` / `mel_spectrogram_to_mfcc` | `To MFCC...` | 基于 Mel 滤波器组的未归一化 DCT-II 倒谱系数 |
| `@ngan.power_cepstrogram` / `cpps` | `To PowerCepstrogram...` / `Get CPPS...` | 对数功率谱实倒谱平方 + 二维平滑 + 稳健/最小二乘基线回归 CPPS（dB） |
| `@ngan.ltas` / `spectrogram_to_ltas` | `To Ltas...` | 长时平均谱（dB/Hz）、频带均值与斜率 |
| `@ngan.center_of_gravity` / `spectral_tilt` | `Get centre of gravity...` | 谱重心、谱斜率、H1–H2、Iseli et al. 共振峰校正 H1\*–H2\*、H1–A1..A3 |
| `hz_to_semitones` / `erb` / `mel` / `bark` | `hertzToSemitones/Erb/Mel/Bark` | Praat 心理声学频率刻度互转 |
| `@ngan.parse_textgrid` / `analyze_textgrid_segments` | `.TextGrid` 与音段汇总 | Long/Short/Chronological TextGrid 解析 + F0/F1–F3/音强及 20%–50%–80% 动态轨迹点 |
| `@ngan.to_manipulation` / `resynthesize_psola` | `To Manipulation` / OLA 重合成 | TD-PSOLA 基频曲线与时长层级（DurationTier）重合成 |

算法移植自 Praat，数值约定、参考测试及已知差异见下文。

## 快速开始（MoonBit）

```bash
moon check --target all                        # 检查 native 与 wasm-gc 目标类型
moon test                                      # 运行全部单元测试、白盒/黑盒测试与 README 文档测试
moon run cmd/main                              # 运行 CLI 示例：合成元音并执行分析
moon build --target wasm-gc --release          # 构建 _build/wasm-gc/release/build/web/web.wasm
moon build cmd/ngan --target native --release  # 构建独立原生 CLI 可执行文件
moon test --target native cmd/ngan             # 运行原生 CLI 与 WAV 编解码测试
```

## MoonBit 使用示例

根包提供简洁的位置参数 ABI 与带命名参数的 Praat 对话框级接口：

```moonbit nocheck
// 一键分析音强、基频与共振峰
let result = @ngan.analyze_all(samples, 16000.0, 100.0, 75.0, 600.0, 5, 5500.0)

// Praat 6.4+ Filtered AC 基频提取
let pt = @ngan.pitch_filtered_ac(samples, sample_rate=16000.0)

// PowerCepstrogram 与 CPPS（平滑倒谱峰突出度）
let pc = @ngan.power_cepstrogram(samples, sample_rate=16000.0)
let cpps_db = @ngan.cpps(pc)

// 完整 Voice Report（含清音帧占比、断音次数与程度、Jitter/Shimmer/HNR）
let vr = @ngan.voice_report(samples, sample_rate=16000.0)

// Mel / Bark 语谱图与 MFCC
let mel_sg = @ngan.mel_spectrogram(samples, sample_rate=16000.0)
let bark_sg = @ngan.bark_spectrogram(samples, sample_rate=16000.0)
let mfcc_res = @ngan.mfcc(samples, sample_rate=16000.0, number_of_coefficients=12)

// TD-PSOLA 音高与时长操作
let out = @ngan.resynthesize_psola(
  samples,
  sample_rate=16000.0,
  pitch_shift_semitones=3.0,
  duration_factor=1.25,
)
```

## TypeScript / JavaScript SDK（`@wrinh/ngan`）

[`npm/`](npm/README.md) 目录提供零运行时依赖的 TypeScript SDK（`@wrinh/ngan`），包含完整 `.d.ts` 类型声明、Web Audio API 解码/重采样桥接（`decodeAudio`）、开箱即用的 **Web Worker 后台线程封装**（`createNganWorker`）、**重叠保留（Overlap-Save）长音频流式分块分析**（`analyzeLongAudio` / `streamLongAudio` + `onProgress`），以及基于 `AudioWorklet` + WASM 环形缓冲区的**实时麦克风流式分析**（`startMicrophoneStream` / `createStreamSession`）。

> **运行环境要求**：支持 WebAssembly GC、标准 128-bit WebAssembly SIMD（`f64x2`）与 `wasm:js-string` builtins 的运行时（Chrome 130+、Firefox 134+、Safari 18.4+ 或 Node.js 22+）。

### 安装

```bash
npm install @wrinh/ngan
```

### 1. 主线程直接分析与语音变换

```ts
import { createNgan, decodeAudio, spectrogramToDbMatrix } from '@wrinh/ngan';

const ngan = await createNgan();
const { samples, sampleRate } = await decodeAudio(audioFile, { targetSampleRate: 16000 });

// 综合声学分析（支持 Praat 6.4+ filtered_ac）
const result = ngan.analyzeAll(samples, sampleRate, {
  pitch: { method: 'filtered_ac', pitchFloor: 50, pitchCeiling: 800 },
  formants: { maxNumFormants: 5, maxFormantFreq: 5500, track: true },
  spectrogram: true,
});

// CPPS / MFCC / Mel & Bark 语谱图 / 完整 Voice Report
const { cppsDb } = ngan.analyzeCpps(samples, sampleRate);
const mfcc = ngan.analyzeMfcc(samples, sampleRate, { numberOfCoefficients: 12 });
const melSpec = ngan.analyzeMelSpectrogram(samples, sampleRate);
const barkSpec = ngan.analyzeBarkSpectrogram(samples, sampleRate);
const voice = ngan.analyzeVoiceReport(samples, sampleRate);

// TD-PSOLA 拖拽曲线移调与变速
const manipulated = ngan.manipulatePsola(samples, sampleRate, {
  pitchPoints: [
    { time: 0.0, frequency: 180 },
    { time: 0.8, frequency: 250 },
  ],
  durationFactor: 1.2,
});
```

### 语音分段、批量特征、声调与对齐

以下方法可在主线程同步使用，也可在 `NganWorkerPool` 上使用 `await` 调用。输入为单声道 PCM，时间单位为秒。

```ts
const { intervals, textGrid } = ngan.detectSilences(samples, sampleRate, {
  thresholdDb: -25, minSilence: 0.1, minSounding: 0.1, silentLabel: '',
});
const rows = ngan.analyzeTextGridBatch([
  { id: '录音一', samples, sampleRate, textGrid },
], { tierName: 'silences', skipEmpty: true, trajectoryPoints: [0.1, 0.5, 0.9] });

const activity = ngan.detectSpeechActivity(samples, sampleRate);
const path = ngan.analyzeFormantPath(samples, sampleRate, {
  middleCeiling: 5500, steps: 4, coefficients: [3, 3, 3, 3],
  stressWindow: 0.035, stressPower: 1.25, stressWeight: 1, intensityStepDb: 5,
});
const lpc = ngan.analyzeLpc(samples, sampleRate, { order: 16 });
const spectrum = ngan.analyzeSpectrum(samples, sampleRate);
const cepstrum = ngan.analyzeCepstrum(samples, sampleRate);
const shifted = ngan.changeGender(samples, sampleRate, {
  formantShiftRatio: 1.15, pitchMedian: 190, pitchRangeFactor: 0.8, durationFactor: 1,
});

const tone = ngan.analyzeTone(samples, sampleRate, { lowHz: 90, highHz: 350, count: 11 });
const alignment = ngan.dtw([1, 2, 4, 5], [1, 2, 2, 4, 5], { radius: 2 });
```

- **VAD 与 TextGrid**　`detectSilences` 先做 80–8000 Hz Hann 带通，再相对最大声强划分静音和有声段，先合并短有声段再合并短静音段。噪声也可能被判为有声。纯静音和不足一个声强分析窗的录音按静音处理。返回区间数组和 Praat 长格式文本。
- **语音活动检测**　`detectSpeechActivity` 通过长期谱平坦度（LTSF）区分稳定背景声与变化的频谱。默认分析 70–6000 Hz，帧移 10 ms，短窗 100 ms，长窗 300 ms，平坦度阈值为 −10，声强阈值为 −35 dB。`intervals` 给出综合判定，`tiers` 和 `textGrid` 保留综合、声强和谱平坦度三层。设置 `thresholdDb: -50` 可单独使用谱平坦度。变化的噪声仍可能被判成语音。
- **批量提取**　`analyzeTextGridBatch` 按输入顺序返回每份录音的 `id` 与 `segments` 或 `error`。默认处理全部区间层，跳过空标签，统计 F0、浊音比例、F1–F3、声强及指定比例的轨迹点。每个文件可用 `options` 覆盖参数。设 `energyIntensity: false` 可对 dB 做算术平均。
- **FormantPath**　默认在 5500 Hz 两侧按指数步长 0.05 各取 4 个候选。最高上限不能超过采样率的一半。`path` 是从 0 开始的候选索引，`selected` 为选中的轨迹。默认使用带宽倒数加权的勒让德多项式拟合、声强调制、频率带宽比、相邻帧频率变化和上限切换代价。`coefficients` 指定各轨系数个数，含常数项，3 表示二次多项式。`stress[候选][帧]` 为拟合应力，未定义或禁用时返回 `null`。`intensityWeights` 同样按候选和帧索引。默认 `pathMode: 'praat'` 遵循 Praat 7.0 的重复帧代价和末帧最大值回溯。如需上一版选轨规则，使用 `{ pathMode: 'minimum', stressWeight: 0, intensityStepDb: 0 }`。设 `findPath: false` 可保留 Praat 初始的中间候选。
- **LPC、频谱与倒谱**　Burg 系数省略首项 1，`gain` 为残差能量。单边复频谱第 k 项对应 k × `df` Hz，带符号实倒谱第 k 项对应 k × `dq` 秒。
- **变声**　`changeGender` 在原采样率下返回新的 Float64Array。`pitchMedian: 0` 保留原基频中位数，`pitchRangeFactor: 0` 拉平有声段音高。TD-PSOLA 的时长倍率 `formantShiftRatio * durationFactor` 范围为 0.1 到 10。有声段按两侧脉冲间距分别确定窗宽，无声段固定使用 10 ms 步长。Praat 使用 8–12 ms 随机步长。引擎会延续末尾有声帧以覆盖分析边缘，并按目标时长一次取整输出样本数。
- **声调**　默认使用整段有声帧的最低和最高基频，也可同时指定说话人音域上下限。`normalizeF0` 将对数基频线性归一化到 0–1，`fiveLevel` 将其乘 5 后向上取整，最低为 1。恒定音域映射为 3，无声帧保留 `null`。结果还含相对几何均值的半音值和对数基频总体 z 分数。指定 `start`、`end`、`count` 可提取等时距轮廓，省略点数可保留原始帧。主线程可调用 `analyzeActiveTone(sampleRate, options)` 复用已上传录音的基频。
- **DTW**　支持一维轮廓及按行展开的多维特征。对 MFCC 指定每帧的 `dimensions`，对声调先处理缺失值。`radius` 限制两边帧索引之差，默认最多访问 1600 万个单元。返回从 0 开始的帧索引对 `path`、累计欧氏距离 `cost` 及按路径长度归一的 `distance`。

MoonBit 对应入口为 `formant_path`、`detect_silences`、`detect_speech_activity`、`lpc_burg`、`spectrum`、`spectrum_to_cepstrum`、`change_gender`、`tone_contour`、`normalize_f0`、`five_level`、`analyze_textgrid_batch` 和 `dtw`。[Praat 7 参考脚本](npm/scripts/praat7-features.praat)可重建[扩展回归数据](npm/test/fixtures/praat7-features.json)。

### 2. Web Worker 后台线程与长音频分块流式分析

内置 `createNganWorker()` 同时支持浏览器 `Worker` 与 Node.js `worker_threads`，无需手动配置路径或胶水代码。配合 `analyzeLongAudio` / `streamLongAudio`，可通过 Overlap-Save 重叠分块分析数十分钟以上的超长录音而不阻塞 UI，并提供 `onProgress`、`onChunk` 与 `AbortSignal` 取消控制：

```ts
import { createNganWorker } from '@wrinh/ngan';

const worker = await createNganWorker();
const controller = new AbortController();

// 方式 A：分块分析并自动拼接为完整连续结果（支持进度与 ETA 回调）
const longResult = await worker.analyzeLongAudio(longSamples, sampleRate, {
  chunkDurationSeconds: 20,
  overlapDurationSeconds: 0.5,
  retainChunks: false, // 只保留合并结果，仍会逐块调用 onChunk
  pitch: { method: 'filtered_ac' },
  formants: { track: true },
  melSpectrogram: true,
  mfcc: true,
  signal: controller.signal,
  onProgress(p) {
    console.log(
      `${p.percent.toFixed(1)}% (${p.chunkIndex + 1}/${p.totalChunks}) · 预计剩余 ${(p.estimatedRemainingMs / 1000).toFixed(1)}s`,
    );
  },
  onChunk(chunk) {
    console.log(`已完成分块 [${chunk.startTime}s .. ${chunk.endTime}s]`);
  },
});

// 方式 B：以 AsyncGenerator 流式逐块消费（适合边分析边渲染超长语谱图）
for await (const chunk of worker.streamLongAudio(longSamples, sampleRate, {
  chunkDurationSeconds: 10,
  spectrogram: true,
})) {
  renderChunkToCanvas(chunk);
}

await worker.terminate();
```

`analyzeLongAudio` 默认同时返回分块和合并结果。设置 `retainChunks: false` 后，SDK 会逐块写入最终矩阵，返回空的 `chunks` 数组，保留 `totalChunks` 和进度回调。为便于回收分块矩阵，请避免在 `onChunk` 中长期保存分块引用。设置 `mergeResults: false` 时始终返回分块。

分块时，所有帧都按整段录音的 Praat 对称时间网格定位。如果分析窗或重采样滤波器需要更多样本，SDK 会自动增加 `overlapDurationSeconds` 指定的边距。合并语音报告时，SDK 按各指标在块内的有效观测数汇总基频、HNR、Jitter 和 Shimmer，根据去掉重叠区后的脉冲间隔统计断音。CPPS 按原始帧数加权，与输出列数无关。手动合并时请保留完整分块，包括 `voiceTotals`、`firstPulsePeriod` 和 `cppCount`。旧版分块缺少计数时仍按时长估算。频谱重心按各块有效区间的频谱权重合并，和整段只做一次 FFT 的结果可能略有差异。

Burg 和 CPPS 降采样时，最多对 1,046,576 个输入样本共享整段 FFT 预处理。更长的录音按带重叠区的块独立滤波，以限制内存使用。滤波边界和各块独立跟踪的脉冲都可能造成与整段分析的差异。

`maxTimeColumns` 限制整段录音的矩阵列数。语谱图、Mel/Bark 谱和功率倒谱图均在线性功率域取平均。如果一个输出列跨越多个块，请保留 `columnEdges`，按顺序把完整分块传给 `mergeChunkAnalyses(chunks, sampleRate, durationSeconds)`，以获得该列的最终结果。

### 3. 实时麦克风流式分析（`AudioWorklet` + O(1) WASM 环形缓冲区）

通过 `createNgan()` 或 `loadNganWasm()` 加载的引擎可以同时运行多个会话。会话共享已编译的模块，各自使用独立的 WASM 实例、音频历史和分析缓冲区。手动实例化 WASM 时，每个实例只支持一个活动会话。

```ts
const mic = await ngan.startMicrophoneStream({
  sampleRate: 16000,
  historyDurationSeconds: 5.0,
  windowDurationSeconds: 0.08,
  hopDurationSeconds: 0.025,
  onFrame(frame) {
    console.log(frame.time, frame.pitch.frequency, frame.formants, frame.intensityDb);
  },
});

// 无需重拷贝即可直接对最近缓冲历史做离线级完整分析
const snapshot = mic.session.analyzeRecentHistory(3.0, { spectrogram: true });
await mic.stop();
```

本地构建与测试 npm SDK（需 Node.js 22+）：

```bash
npm --prefix npm install
npm --prefix npm run build
npm --prefix npm test
```

## 原生 CLI（`cmd/ngan`）

[`cmd/ngan/`](cmd/ngan/README.md) 目录提供基于 MoonBit `native` 后端编译的独立命令行工具（约 1.1 MB，零外部运行时或音频库依赖）。内置纯 MoonBit RIFF/WAVE 解码与编码器（支持 8/16/24/32-bit PCM、32/64-bit IEEE Float、`WAVE_FORMAT_EXTENSIBLE`、多声道混音/指定声道与 `-` 标准输入管道），包含 14 个子命令（`info`、`pitch`、`intensity`、`formants`、`voice-report`、`cpps`、`harmonicity`、`spectrogram`、`mfcc`、`spectral`、`silences`、`segments`、`psola`、`analyze`），支持输出 JSON、CSV、TSV、可读文本、Praat `.TextGrid` 及重合成 `.wav`。

```bash
moon build cmd/ngan --target native --release
./_build/native/release/build/cmd/ngan/ngan analyze -f text speech.wav
./_build/native/release/build/cmd/ngan/ngan voice-report --cpps -f json --pretty speech.wav
./_build/native/release/build/cmd/ngan/ngan psola --pitch-shift 3 --duration-factor 1.1 speech.wav -o shifted.wav
```

## 项目结构

```text
ngan
├── moon.mod / moon.pkg   # MoonBit 模块配置与根导出门面
├── lib.mbt               # analyze_intensity / analyze_pitch / analyze_formants / analyze_all 等导出
├── types/                # 公共结果结构体与 Semitone/ERB/Mel/Bark 刻度换算
├── math/                 # 复数、Bessel I0、Durand-Kerner 多项式求根与 libm 封装
├── dsp/                  # SoA V128 SIMD 基4/基2 FFT、跨后端 f64x2 通道重排、半长实数 FFT/IFFT 与互相关、Kaiser/Hann/Gaussian 窗、V128 多相 sinc 重采样、V128 Burg LPC
├── analysis/             # 音强、基频(ac/cc/filtered ac)、HNR、声门脉冲、Jitter/Shimmer/断音、共振峰与跟踪、语谱图、倒谱/CPPS、Mel/Bark/MFCC、TD-PSOLA、LTAS、谱倾斜、TextGrid 汇总
├── textgrid/             # Praat .TextGrid 解析器与序列化器（Long / Short / Chronological）
├── web/                  # WASM-GC FFI 边界包（web.mbt），产出 @wrinh/ngan 的 ngan.wasm
├── npm/                  # TypeScript SDK（@wrinh/ngan）、Web Worker 封装、长音频分块与 AudioWorklet 流式捕获
├── cmd/ngan/             # 独立原生 CLI（`supported_targets = "native"`，纯 MoonBit WAV 编解码）
└── cmd/main              # 命令行合成元音演示程序
```

## Praat 一致性说明

当早期的工程需求文档与 Praat 实际源码不一致时，ngan 均以 **Praat 实际行为** 为准：

- **Kaiser-20 音强窗**：使用 Praat 精确形状参数 `beta = 2 pi^2 + 0.5`（约 20.24，旁瓣低于 -100 dB），物理窗长 `6.4 / min_pitch` 秒（`3.2 / min_pitch` 为有效窗长）。
- **能量加权**：减去未加权窗均值后计算 `sum w (x - mean)^2 / sum w`。
- **基频窗与自相关归一化**：周期 Hann 窗 `0.5 - 0.5 cos(2 pi (i + 1) / (N + 1))`；局部均值在 ±1 个最长基音周期内计算；自相关同时除以信号与窗函数的零延迟值 `rx(tau) = (ra(tau)/ra(0)) / (rw(tau)/rw(0))`，并使用 Boersma (1993) 式 (22) 的 Hann 加权 sinc 插值精修峰值。
- **Filtered AC（Praat 6.4+）**：在自相关前执行频域高斯低通衰减滤波（`pitch_ceiling` 处衰减至 `attenuation_at_top`），默认采用 Praat 6.4+ 阈值（`50–800 Hz`、`voicing_threshold = 0.50`、`silence_threshold = 0.09`、`octave_cost = 0.055`），并支持 6 周期高斯窗 `very_accurate` 模式。
- **短时分析帧对齐**：统一遵循 Praat `Sampled_shortTermAnalysis` 对称布局公式：`t1 = mid - 0.5 * n * dt + 0.5 * dt`。
- **Burg 共振峰和功率倒谱图** 使用居中的采样网格和深度 50 的 sinc 插值，降采样前先在频域截断。通用重采样接口仍使用 Kaiser 窗。
- **Shimmer** 根据脉冲两侧各 0.2 个相邻周期计算 Hann 加权均方根振幅。
- **CPPS** 默认按 Praat 7 的设置在平滑前去除指数衰减趋势，时间窗为 20 ms，倒频率窗为 0.5 ms。平滑后再次拟合趋势。SDK 的 `fitMethod` 支持 `robust_slow`（默认，Theil–Sen）、`robust`（Siegel）和 `least_squares`（最小二乘）。本项目确定性地选择斜率中位数。Praat 7.0 在默认 1–50 ms 区间的重复运行结果有波动，因此 Theil–Sen 回归使用 1–2 ms 穷举区间，最小二乘覆盖完整区间。
- **Mel 和 MFCC** 使用 `2595 * log10(1 + f / 700)` 布置滤波器，三角权重按 Hz 线性变化。DCT-II 不归一化，`c0` 为各通道电平之和。与 v0.5.0 及更早版本的数据比较前请重新提取特征。独立的 `hz_to_mel` 接口保持原有标度。
- **语音活动检测（LTSF / 自适应模式）**：默认（`adaptive=false` / `mode: 'praat'`）遵循 Praat 7.0 固定阈值 LTSF 行为；针对非平稳或起伏较大的背景噪声，可开启 `adaptive=true`（SDK 中 `{ mode: 'adaptive' }`），结合能量归一化谱形平坦度、三帧相干白化周期性锚点、局部子带噪声底追踪与语音锚定能量门限，抑制调幅噪声、切换色噪声与瞬态敲击误判。
- **Change gender 变声**：采用非对称脉冲限宽 Hann 窗叠加与深度 10 sinc 重采样，无声段使用与 Praat 7.0 一致的 MT19937-64 随机 8–12 ms 步长（默认确定性种子 `seed=5489`，可通过 `seed` 指定）。
- **TD-PSOLA**：基于 `PointProcess` 与分段线性 `DurationTier` 积分进行时间规整，清浊音分段分别采用两周期对称 Hanning 窗基频同步叠加与 5 ms 恒定帧移 COLA 叠加合成。

## 真实浏览器性能与 Praat 对比

CI 使用 [Praat 6.1.38 的固定参考数据](npm/test/fixtures/) 检查 AC/CC 音高、清浊音、谐噪比、声强、第一共振峰及带宽、语谱图和频谱重心。构建 SDK 后可运行 `npm --prefix npm run test:praat` 单独检查。[回归测试](npm/test/praat.test.mjs) 按物理量设置误差上限。仅在有意更新基准时，使用 Python 3.12、NumPy 2.3.5 和 praat-parselmouth 0.4.7 运行 `python3 npm/scripts/generate-praat-reference.py` 并检查差异。

新增的 [Praat 7.0 基准](npm/test/fixtures/praat7.json) 覆盖默认降采样后的全部共振峰及带宽、六项 Shimmer、四组 CPPS 参数和每帧的全部 MFCC 系数。可在仓库根目录用 Praat 7.0 运行 `praat --utf8 --run npm/scripts/praat7.praat > npm/test/fixtures/praat7.json` 重新生成。常规测试直接读取已保存的结果。

运行 `npm --prefix npm ci` 和 `npm --prefix npm run build` 后，首次使用时执行 `node npm/node_modules/playwright/cli.js install chromium firefox webkit`。随后用 `npm --prefix npm run test:browser` 执行真实浏览器测试。CI 在 Linux 上分别运行三种引擎。Windows 版 Playwright WebKit 缺少 Web Audio 接口时，会明确跳过解码和 AudioWorklet 两项。

构建后运行 `npm --prefix npm run bench`，可以在同一段 5 秒合成音频上测量各项分析的耗时中位数。追加 `-- /旧构建的绝对路径/dist/index.js` 可交替运行两版，比较耗时变化。跨版本比较时请注意默认 CPPS 和 Burg 算法的变化。浏览器测试还会报告 512 ms 参考音频的联合分析耗时。

### FormantPath、语音活动检测与变声性能

本机 Windows 无头浏览器测试，单位为毫秒，每格依次为中位数和 P90。输入为 16 kHz 单声道，FormantPath 和变声使用 512 ms 的 `glide`，两种检测使用补静音至 1 s 的同一录音。每个项目预热 3 轮，计时 11 轮，包含样本上传和结果读取。短任务每轮测量多次后取单次平均值。

| 操作 | Chromium 161 | Firefox 162 | WebKit 27.2 |
| --- | ---: | ---: | ---: |
| FormantPath，9 个候选，含拟合与调制 | 31.00 / 35.70 | 45.00 / 65.00 | 45.00 / 47.00 |
| 声强静音检测 | 0.487 / 0.525 | 0.625 / 0.750 | 0.625 / 0.625 |
| LTSF 语音活动检测 | 1.550 / 1.575 | 2.250 / 2.500 | 2.250 / 2.250 |
| Change gender | 1.475 / 1.550 | 2.750 / 3.250 | 2.250 / 2.500 |

通过 `npm --prefix npm run test:browser` 复测。设置 `NGAN_BROWSER_BASELINE` 为可信旧构建的 `dist` 绝对路径，可交替测量新旧版本。表中数据来自本轮与上一轮开发构建的交替测试，未设固定耗时门槛，机器负载会影响结果。

### 原生 CLI 与 Praat 7.0 性能对比（Windows x64，5.0 s / 16 kHz WAV）

下表记录了引入原生多线程之前的结果。新版 Pitch AC、Pitch CC 和 Harmonicity AC 的耗时及复测方法见 [原生音高分析与线程设置](cmd/ngan/README.md#native-pitch-parallelism)。

在同机 Windows x64 上对比 `ngan.exe`（`native --release`，MSVC `/O2`，约 1.1 MB）与原生 **Praat 7.0**（5.0 秒 16 kHz 单声道 WAV，80,000 采样点，含两段 0.3 秒停顿）：

- **端到端 CLI 耗时**（进程启动 + WAV 解码 + 分析 + 输出，交替 5 轮中位数）：`ngan.exe` 在 **15 项中赢了 14 项（快 1.88×～7.18×）**，其中仅启动+读盘为 `20.89 ms` vs Praat `81.95 ms`。
- **纯进程内计算耗时**（`ngan` `@bench.monotonic_clock` vs Praat `stopwatch`）：`ngan` native 在 `BarkSpectrogram`（**21.10×**）、`MFCC`（**2.35×**）、`MelSpectrogram`（**2.28×**）、`Intensity`（**1.52×**）和 `Formant (burg)`（**1.09×**）上超越原生 C++ Praat 7.0。完整对比表见 [`cmd/ngan/README.md`](cmd/ngan/README.md#performance-vs-praat-70)。

### v0.5.0 历史测试结果

以下计时数据采集于本轮 Praat 7 对齐之前。在 **Headless Microsoft Edge 159（V8 WasmGC + 128-bit Wasm SIMD）** 中完成了 **13/13** 项端到端真实浏览器测试：包括浏览器内全部 7 项 Praat 6.1.38 固定参考数据回归测试、Web Audio `decodeAudio()`（单声道与 44.1 kHz 立体声重采样至 16 kHz）、`NganEngine.analyze()` 中间结果复用、`createNganWorkerPool()` 整段对称帧网格对齐 / 跨块断音计数 / 限列矩阵线性功率拼接 / `retainChunks: false` / `streamLongAudio()` / `AbortSignal` 取消、同引擎多并发隔离 `NganStreamSession` 与环形缓冲区回绕、`OfflineAudioContext` 下 `AudioWorkletProcessor`（48 kHz → 16 kHz → `NganStreamSession`）端到端管线，以及 500 区间密集 `TextGrid` 汇总。

以下为在 **Headless Microsoft Edge 159（V8 WasmGC + 128-bit Wasm SIMD）** 中实测 `@wrinh/ngan` v0.5.0（`ngan.wasm` 体积 `223.77 KiB` / `229,138 B`，启用 `moonbitlang/core/simd` `f64x2` 向量化、线性内存 WASM 暂存、会话级工作区复用与 Worker Pool）并与同机原生 **Praat 7.0**（C++）在完全相同的 16 kHz 单声道 WAV 测试集上的对比结果（`speech_5s.wav` 为 5.0 秒含两段 0.3 秒清音/静音断音的多段元音；`long_30s.wav` 为 30.0 秒音频）：

- **冷启动加载耗时（`ngan.wasm`）**：`createNgan()` 冷加载 + 初始化 `6.40 ms`（仅编译 `2.00 ms`）；`createNganWorker()` `30.30 ms`，`createNganWorkerPool({ poolSize: 4 })` `30.20 ms`。
- **30 秒长音频 Worker Pool 分块分析（`analyzeLongAudio`）**：`10 s` 分块、`0.5 s` 重叠（同时计算 Intensity + Pitch AC + Formants + `onProgress` 回调），`poolSize: 4` 中位耗时 `57.90 ms`（**RTF 0.00193**，**518.1 倍实时速度**），开启 `retainChunks: false` 降至 `55.80 ms`（**RTF 0.00186**，**537.6 倍实时速度**）。
- **多任务中间结果复用（`NganEngine.analyze()`，`speech_5s.wav` 同时计算 Pitch + HNR + VoiceReport + Formants + CPPS + Mel + Bark + MFCC 共 8 项）**：`327.60 ms` vs 分别调用 `396.00 ms`（**快 1.21 倍**，7 次缓存命中，数值一致）。
- **流式处理与密集 TextGrid（`speech_5s.wav`）**：`createStreamSession()`（20 ms 帧移，Pitch + Formants + Intensity）单帧仅 `0.246 ms`（约 **81 倍实时余量**）；500 区间 `analyzeTextGridSegments()` 中位耗时 `26.50 ms`（含完整声学分析与二分查找 20%–50%–80% 轨迹汇总）。

### `speech_5s.wav`（5.0 s / 16 kHz / 80,000 采样点）耗时与计算精度对比

| 命令 / 接口 | `ngan` 中位耗时 (ms) | Praat 7.0 平均耗时 (ms) | `ngan` 计算结果 | Praat 7.0 计算结果 | 数值差异 |
| --- | ---: | ---: | --- | --- | --- |
| `To Intensity...` | `1.20` | `1.54` | 618 帧，`77.1978 dB`（**比 Praat 快 1.28 倍**） | 618 帧，`77.1978 dB` | `+0.00001 dB` |
| `To Pitch (ac)...` | `8.50` | `3.30` | 439/497 浊音帧，`194.9926 Hz` | 439/497 浊音帧，`194.9926 Hz` | `+0.000001 Hz` |
| `To Pitch (cc)...` | `25.00` | `12.12` | 1311/1493 浊音帧，`194.9727 Hz` | 1311/1493 浊音帧，`194.9727 Hz` | `0.000000 Hz` |
| `To Pitch (filtered ac)...` | `12.70` | `7.24` | 290/330 浊音帧，`194.9814 Hz` | 290/330 浊音帧，`194.9814 Hz` | `-0.000004 Hz` |
| `To Formant (burg)...` | `8.70` | `21.96` | 793 帧，F1 `716.62` / F2 `1578.02 Hz`（**比 Praat 快 2.52 倍**） | 793 帧，F1 `725.78` / F2 `1596.13 Hz` | `-9.16` / `-18.11 Hz` |
| `To Spectrogram...` | `4.90` | `2.18` | `2496 × 160`（零 JSON FFI） | `2496` 帧 | 帧网格完全一致 |
| `To Harmonicity (ac)...` | `45.70` | `25.82` | 431/489 有效帧，`19.9046 dB` | 431/489 有效帧，`19.9046 dB` | `+0.000001 dB` |
| `Voice report...` | `56.30` | `19.96` | 2 次断音（`12.240%`），jitter `0.564%`，shimmer `1.413%` | 2 次断音（`12.351%`），jitter `0.564%`，shimmer `1.973%` | 断音与 jitter 完全一致，shimmer `-0.56%` |
| `To PowerCepstrogram` + `Get CPPS` | `277.10` | `964.88` | `19.639 dB`（**比 Praat 快 3.48 倍**） | `19.805 dB` | `-0.166 dB` |
| `To MelSpectrogram...` | `2.70` | `13.92` | `994 × 15`（**比 Praat 快 5.16 倍**） | `994` 帧 | 帧网格完全一致 |
| `To BarkSpectrogram...` | `3.50` | `104.11` | `994 × 22`（**比 Praat 快 29.75 倍**） | `994` 帧 | 帧网格完全一致 |
| `To MFCC...` | `2.80` | `12.04` | `994` 帧（**比 Praat 快 4.30 倍**） | `994` 帧（Praat 非正交缩放） | 帧网格完全一致 |
| `To Manipulation` + OLA（`+4 st`） | `11.50` | `11.21` | `5.000 s`，F0 `245.662 Hz` | `5.000 s`，F0 `245.676 Hz` | `-0.015 Hz`（`0.006%`） |

> 说明：在单线程 Edge WasmGC + SIMD 下，`ngan` v0.5.0 的 `Intensity`、`Formants`、`CPPS`、`MFCC`、`MelSpectrogram` 与 `BarkSpectrogram` 共 6 项耗时全面超越原生 C++ 版 `Praat 7.0`，`TD-PSOLA` 与原生持平；`VoiceReport` 顺序执行 `Pitch` + `PointProcess` + `Harmonicity`；`MFCC` 采用标准正交 `sqrt(1/N)` / `sqrt(2/N)` DCT-II 系数缩放。

### `@wrinh/ngan` 与 `praat-wasm` v6.4.6200 浏览器同条件对比（Edge 159）

在相同 Edge 159 环境下与 Emscripten C++ 编译的 `praat-wasm`（v6.4.6200）进行同条件对比：

- **包体积与冷启动**：
  - **WASM 体积**：`ngan.wasm` `229,138 B`（`223.77 KiB`）vs `praat.wasm` `24,665,614 B`（`23.52 MiB`），体积缩小 **107.6 倍**。
  - **本地冷加载 + 初始化**：`ngan` `6.40 ms` vs `praat-wasm` `158.50 ms`，冷启动快 **24.8 倍**；`createNganWorker()` / `createNganWorkerPool({ poolSize: 4 })` 初始化 `30.20–30.30 ms`。

| 操作（`speech_5s.wav`，5.0 s / 16 kHz） | `ngan` 中位耗时 (ms) | `praat-wasm` 中位耗时 (ms) | 速度比（`praat-wasm / ngan`） |
| --- | ---: | ---: | ---: |
| `To Intensity...` | `1.20` | `29.80` | **快 24.83 倍** |
| `To Pitch (ac)...` | `8.50` | `24.70` | **快 2.91 倍** |
| `To Pitch (cc)...` | `25.00` | `1099.90` | **快 44.00 倍** |
| `To Pitch (filtered ac)...` | `12.70` | `28.60` | **快 2.25 倍** |
| `To Formant (burg)...` | `8.70` | `263.20` | **快 30.25 倍** |
| `To Spectrogram...` | `4.90` | `37.10` | **快 7.57 倍** |
| `To Harmonicity (ac)...` | `45.70` | `187.00` | **快 4.09 倍** |
| `Voice report...` | `56.30` | `1297.20` | **快 23.04 倍** |
| `To PowerCepstrogram` + `Get CPPS` | `277.10` | `13,178.15` | **快 47.56 倍** |
| `To MelSpectrogram...` | `2.70` | `80.00` | **快 29.63 倍** |
| `To BarkSpectrogram...` | `3.50` | `310.60` | **快 88.74 倍** |
| `To MFCC...` | `2.80` | `105.20` | **快 37.57 倍** |
| `To Manipulation` + OLA（`+4 st`） | `11.50` | `157.40` | **快 13.69 倍** |

## 开源协议

**GPL-3.0-or-later** — 详见 [LICENSE](LICENSE)。

ngan 的分析模块（`analysis/*.mbt` 与 `dsp/window.mbt`）衍生自 Praat 的 GPL 开源 C++ 源码，因此整个仓库遵循 GPL-3.0-or-later 协议发布。ngan 与 Praat 官方项目无隶属关系；Praat 版权归 Paul Boersma 与 David Weenink 所有（<https://www.fon.hum.uva.nl/praat/>）。
