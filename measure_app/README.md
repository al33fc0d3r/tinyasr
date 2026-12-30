# ASR & Speaker Diarization Measurement App (`measure_app`)

Android (`arm64-v8a`) Flutter measurement app built to benchmark on-device
Malayalam/English transcription (**tinyasr**, recording mode, `beam=1`) and
speaker diarization (**sherpa_onnx 2.0.4** Silero VAD + CAM++ zh-en embeddings
+ custom two-stage clustering in Dart).

Application ID: `dev.measure.app` (installs alongside other Flutter apps).

> Phase 2 (`pyannote segmentation-3.0` front end) is not included in this build.

---

## 1. Install and run the first test (phone testing)

1. Open the repository's **Actions** tab on GitHub and open the latest green
   run of **Build measure_app (arm64 release APK)** on branch
   `feat/phone-measure-app`.
2. Download the **`measure-app-arm64-release`** artifact and extract
   `app-release.apk`.
3. Install the APK on your Android arm64 phone (either tap the APK in Files and
   allow installing from unknown sources, or run
   `adb install -r app-release.apk`).
4. **First smoke test (single voice, 30 s):**
   - Launch **ASR Measure**. Wait for the brief first-run model extraction
     banner to clear.
   - Keep default settings (`Source: AUTO`, `Stereo: on`, `English fallback: auto`,
     `beam = 1`, `threads = auto`, `VAD = 0.50`, `Clustering: auto (spectral)`,
     `Speakers: Auto`).
   - You can switch the recording source directly from the **Home** screen
     (`UNPROCESSED`, `VOICE_RECOGNITION`, `MIC`, `VOICE_COMMUNICATION`,
     `CAMCORDER`) to compare built-in device processing in noisy rooms. The
     actual source used is shown on each run in **Past Runs**.
   - Tap **Record Meeting** (grant Microphone & Notifications permissions),
     speak continuously for ~30 seconds in a single voice (Malayalam, English,
     or mixed), then tap **Stop & Process**.
   - Processing runs automatically off the UI thread. When it finishes, the
     **Transcript** tab opens automatically showing the run's date/time and
     duration.
   - **Expected result:** **1 speaker** (`Speaker 1`), accurate transcript with
     per-turn **`ML`**, **`EN`**, or **`ML+EN`** model tags, and tap-to-play
     turns matching the recording.
   - Open the **Measurements & Logs** tab to inspect `Stereo check (first 10s)`,
     **Spectral stats** (`p`, `kmax`, `k` before/after merge guard, merges, wall
     time, extra memory), **ASR English Fallback** segment decisions (`enLoaded`),
     **Model Memory Breakdown** (before/after/free RSS deltas for each model),
     stage timings, peak `VmHWM` (with `/proc/self/clear_refs` reset status), max
     sampled `VmRSS`, and thermal/battery deltas.
5. **Speaker counting and clustering method (`Settings` & Transcript card):**
   - **Clustering method** (in **Settings → Speaker Pipeline** and directly on
     the **Transcript** tab's re-cluster card):
     - **`auto (spectral)` (default):** runs **NME-SC spectral clustering**
       (Park et al. 2019) directly on L2-normalised CAM++ **VAD window**
       embeddings (`1.5 s`, `0.75 s` hop — never pre-merged into units). Large
       recordings over `2,000` windows are uniformly stride-sampled to bound the
       affinity matrix to `16 MB`, then every window is assigned to the nearest
       centroid. The timeline labels each window over its central `0.75 s` hop
       region, extending the first and last windows to the VAD segment edges.
     - **`legacy (threshold)`:** keeps the earlier two-stage threshold
       clustering (`t`, `Centring`, optional `Max speakers`) for comparison.
   - **Speakers: `Auto` | `Exact N`** (replaces the old optional max-speakers
     field):
     - **`Auto` (default):** sweeps 12 `p` values (`f ∈ [0.01, 0.30]`), picks
       the speaker count `k` from the minimum NME-SC ratio `p / max(gap)` with
       `kmax = max(1, min(16, n_s / 4))`, then applies the single-voice merge
       guard (merges clusters whose L2-normalised centroids have cosine `> 0.75`).
     - **`Exact N` (`1..16`):** skips the `p`-sweep and merge guard, using
       `p = max(3, floor(n_s × 0.05))` and k-means++ with `k = N`.
     - Changing **Clustering method** or **Speakers** on the **Transcript** tab
       re-clusters instantly from cached `windows_embeddings.bin` without
       re-running VAD, CAM++, or ASR. *(Runs saved before `0.4.0+4` only cached
       unit embeddings, so they stay on `legacy`.)*
6. **Comparing ASR modes on the same recording ("Re-run ASR"):**
   - Open any past run and go to **Measurements & Logs** → **Re-run ASR**.
   - Change **Settings → English fallback** between:
     - **`auto` (default):** reuses Silero VAD segments (merged `< 0.5 s` gaps,
       split `> 20 s` at largest internal gap, padded `±0.2 s`). Runs `ml`
       (`ta-te-kn-ml`) on every segment; if a segment is `≥ 1.5 s` and `ml`
       outputs `< 0.7` words/s (adjustable in **Advanced ASR & debug settings**),
       **lazy-loads** `en` (`en-ru-uk`) on first trigger and keeps `en` if it
       yields `≥ 1.5×` as many words (also adjustable). If no segment triggers
       fallback, `en` is never loaded (saving ~`49 MiB` RSS).
     - **`off`:** original single continuous `ml` pass over the whole file.
     - **`always_both`:** runs both `ml` and `en` on every segment using the
       same selection rule, to measure the full extra ASR cost.
   - **Re-run ASR** reuses the cached VAD segments and speaker diarization
     clusters and saves a new run linked to the original (`Re-run of: <runId>`),
     without duplicating the WAV file on disk.
7. **Export logs to send to the reviewer:**
   - On either the **Home** screen (archive icon in the top bar) or inside a
     run's **Measurements & Logs** tab, tap **Export logs zip**.
   - Keep **Include transcript text** enabled (or toggle it off to redact words).
   - Share the generated `.zip` through the Android share sheet.
   - **Audio is never included in the log export zip.** To share the raw WAV
     file separately, use **Share recording** inside a run (confirmation dialog
     required).

---

## 2. Toolchain and native build

- **Flutter / Dart:** Flutter `3.50.0` (stable), Dart `3.14.0`
- **Rust:** `1.100.0` (requires ≥ `1.85` for edition 2024), target
  `aarch64-linux-android`
- **cargo-ndk:** `4.1.2`
- **Android NDK:** `28.2.13676358` (default for Flutter 3.50.0)
- **JDK:** OpenJDK 21
- **How `libtinyasr_ffi.so` is built:**
  - `measure_app/native/tinyasr_ffi` is a standalone wrapper `cdylib` crate
    depending on `tinyasr = { path = "../../..", features = ["c-api", "std"] }`.
  - Upstream `src/` is **not modified**.
  - An `EXPORT_ANCHOR` array of `SyncPtr` keeps all 26 C API symbols from
    `include/tinyasr.h` alive against `--gc-sections` / LTO.
  - Extra helpers exported: `tinyasr_ffi_init_logging` (panic hook + signal
    logger to logcat tag `tinyasr_ffi`), `tinyasr_android_pin_big_cores`
    (`cpu_capacity` with `cpuinfo_max_freq` fallback + `sched_setaffinity`),
    `tinyasr_ffi_kernel_info`, `tinyasr_ffi_set_kernel_override`,
    `tinyasr_ffi_ping`, `tinyasr_ffi_log_info`.
  - `scripts/build_native.sh` runs `cargo ndk -t arm64-v8a --platform 24` and
    verifies every required `tinyasr_*` symbol with `llvm-nm -D`.
- **FFI bindings:** Generated from `native/tinyasr_ffi/tinyasr_ffi.h` (which
  includes `../../../include/tinyasr.h`) via `dart run tool/ffigen.dart` into
  `lib/src/third_party/tinyasr_bindings.g.dart`.

---

## 3. Fetch models, build, and test locally

From `measure_app/`:

```bash
# 1. Extract ../models/{ta-te-kn-ml.tzf.gz,en-ru-uk.tzf.gz,silero_vad.onnx.gz} -> assets/models/*.{tzf,onnx} and download + SHA-256 verify CAM++ zh-en
./scripts/fetch_models.sh

# 2. Cross-compile libtinyasr_ffi.so for arm64-v8a and verify exported symbols
./scripts/build_native.sh

# 3. Install Dart dependencies, analyze, and run unit tests
flutter pub get
flutter analyze
flutter test

# 4. Build release arm64 APK (pass git commit hash for run logs)
flutter build apk --release --target-platform android-arm64 \
  --dart-define=GIT_COMMIT=$(git rev-parse --short HEAD)
```

Output APK: `build/app/outputs/flutter-apk/app-release.apk`.

To regenerate FFI bindings (requires `libclang`):

```bash
dart run tool/ffigen.dart
```

---

## 4. What each measurement means

| Measurement | Meaning |
|---|---|
| `wallSec` | Real wall-clock duration of a stage (`decode`, `vad`, `embeddings`, `clustering`, `asr`) run sequentially. |
| `rtf` | Realtime factor (`stage wallSec ÷ audio duration`). `< 1.0` means faster than real time. |
| `peakVmHwmKb` / `Peak VmHWM` | Peak resident memory of the process from Linux `/proc/self/status` (`VmHWM`). At run start, the app writes `5` to `/proc/self/clear_refs` to reset it and records `hwmResetOk`. Target: `< 300 MB` for 2-hour meetings. |
| `maxVmRssKb` / `Max VmRSS` | Maximum sampled `VmRSS` during the run (2 s telemetry timer plus stage/model load/free boundaries). |
| `memory.models` | Per-model RSS before load, RSS after load, `deltaRssKb`, `hwmAfterKb`, `loadWallSec`, and `rssAfterFreeKb` for `sherpa_vad`, `campplus`, `tinyasr_ml`, and (when lazy-loaded) `tinyasr_en`. |
| `VmRSS` timeline | Resident set size sampled every 2 s during processing (`memory_sample` events). |
| `clustering` | Method (`spectral` or `legacy`), `exactSpeakers`, `totalWindows`, `sampledWindows`, `samplingStep`, `chosenP`, `kmax`, `kBeforeMergeGuard`, `kAfterMergeGuard`, merge-guard pairs with cosine similarities, `wallSec`, and `extraMemoryKb`. |
| `asr` (`asr_segment`) | Per-segment start/end/duration, `ml`/`en` word counts and wall time, chosen model, reason (`ml_ok`, `en_better`, `en_not_better`, `too_short`), `enModelLoaded`, and summary counts/extra wall time. |
| `batteryStartPct` / `batteryEndPct` | Battery % from `BatteryManager` before and after the run/stage. |
| `thermalStatus` | `PowerManager.getCurrentThermalStatus()` (`NONE`, `LIGHT`, `MODERATE`, `SEVERE`, `CRITICAL`, `EMERGENCY`, `SHUTDOWN`). |
| `channelStats` | Pearson correlation, L/R/diff RMS, and exact identical-sample fraction over the first 10 s of stereo recording; flags `duplicatedMono` when `corr > 0.99`, `identicalFraction > 0.5`, or `diffRms <= 1e-5`. |
| `counts` | Counts of Silero VAD segments, embedding windows (1.5 s / 0.75 s hop), legacy units (`0` in spectral mode), speakers, and ASR words. |
| `events.jsonl` | Per-run append-only JSONL log flushed after every line (`ts_ms`, `mono_ms`, `level`, `event`, `fields`). Runs without `run_end` are marked `interrupted` at next startup. |

---

## 5. Desktop reference numbers (i5-6200U, 2 threads, CPU only)

Per 30 minutes of far-field meeting audio:
- Silero VAD: `15–21 s`
- CAM++ zh-en over VAD windows (1,080–1,800 windows): `55–88 s`

---

## 6. Licenses

See [`NOTICE`](NOTICE) for full license attributions (tinyasr & models GPL-3.0-or-later,
sherpa-onnx & CAM++ Apache-2.0, ONNX Runtime & Silero VAD MIT).
