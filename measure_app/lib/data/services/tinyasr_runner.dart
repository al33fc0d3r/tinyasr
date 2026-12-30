import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../../domain/asr/asr_segmentation.dart';
import '../../domain/models/run_models.dart';
import '../../domain/models/transcript_models.dart';
import '../../domain/parsing/tinyasr_parser.dart';
import '../../src/third_party/tinyasr_bindings.g.dart';
import 'run_logger.dart';
import 'wav_reader.dart';

int? readProcStatusKb(String key) {
  try {
    final prefix = '$key:';
    final lines = File('/proc/self/status').readAsLinesSync();
    for (final line in lines) {
      if (line.startsWith(prefix)) {
        final parts = line.trim().split(RegExp(r'\s+'));
        if (parts.length >= 2) return int.tryParse(parts[1]);
      }
    }
  } catch (_) {
  }
  return null;
}

int? readProcVmHwmKb() => readProcStatusKb('VmHWM');
int? readProcVmRssKb() => readProcStatusKb('VmRSS');

/// Resets Linux per-process `VmHWM` peak by writing `5` to `/proc/self/clear_refs`.
/// Returns `(ok, errorMessage)`.
(bool, String?) resetProcVmHwm() {
  try {
    File('/proc/self/clear_refs').writeAsStringSync('5', flush: true);
    return (true, null);
  } catch (e) {
    return (false, e.toString());
  }
}

class TinyAsrChunkStats {
  const TinyAsrChunkStats({
    required this.chunkIndex,
    required this.sampleCount,
    required this.totalSamplesPushed,
    required this.minVal,
    required this.maxVal,
    required this.meanVal,
    required this.rmsVal,
    required this.zeroFraction,
    required this.nonFiniteCount,
    required this.first8Samples,
  });

  final int chunkIndex;
  final int sampleCount;
  final int totalSamplesPushed;
  final double minVal;
  final double maxVal;
  final double meanVal;
  final double rmsVal;
  final double zeroFraction;
  final int nonFiniteCount;
  final List<double> first8Samples;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'chunkIndex': chunkIndex,
        'sampleCount': sampleCount,
        'totalSamplesPushed': totalSamplesPushed,
        'min': double.parse(minVal.toStringAsFixed(6)),
        'max': double.parse(maxVal.toStringAsFixed(6)),
        'mean': double.parse(meanVal.toStringAsFixed(6)),
        'rms': double.parse(rmsVal.toStringAsFixed(6)),
        'zeroFraction': double.parse(zeroFraction.toStringAsFixed(4)),
        'nonFiniteCount': nonFiniteCount,
        'first8Samples': first8Samples
            .map((v) => v.isFinite ? double.parse(v.toStringAsFixed(6)) : v.toString())
            .toList(),
      };
}

class TinyAsrRunResult {
  const TinyAsrRunResult({
    required this.words,
    required this.apiVersion,
    required this.bigCoresPinned,
    required this.pinSummary,
    required this.threads,
    required this.beam,
    required this.sampleRate,
    required this.channels,
    required this.totalSamplesPushed,
    required this.nextNonNullCount,
    required this.nextEmptyArrayCount,
    required this.finalPositionSec,
    required this.chunkStats,
    this.firstNextVerbatim,
    this.dumpedFloatPath,
    this.dumpedBytes = 0,
    this.modelMemory = const [],
    this.asrSummary,
  });

  final List<AsrWord> words;
  final int apiVersion;
  final int bigCoresPinned;
  final String pinSummary;
  final int threads;
  final int beam;
  final int sampleRate;
  final int channels;
  final int totalSamplesPushed;
  final int nextNonNullCount;
  final int nextEmptyArrayCount;
  final double finalPositionSec;
  final List<TinyAsrChunkStats> chunkStats;
  final String? firstNextVerbatim;
  final String? dumpedFloatPath;
  final int dumpedBytes;
  final List<ModelMemoryEntry> modelMemory;
  final AsrFallbackSummary? asrSummary;
}

TinyAsrChunkStats computeChunkStats({
  required int chunkIndex,
  required Float32List samples,
  required int totalSamplesPushed,
}) {
  var minV = double.infinity;
  var maxV = -double.infinity;
  var sum = 0.0;
  var sumSq = 0.0;
  var zeros = 0;
  var nonFinite = 0;
  for (var i = 0; i < samples.length; i++) {
    final v = samples[i];
    if (!v.isFinite) {
      nonFinite++;
      continue;
    }
    if (v == 0.0) zeros++;
    if (v < minV) minV = v;
    if (v > maxV) maxV = v;
    sum += v;
    sumSq += v * v;
  }
  final finiteCount = samples.length - nonFinite;
  final mean = finiteCount > 0 ? sum / finiteCount : 0.0;
  final rms = finiteCount > 0 ? math.sqrt(sumSq / finiteCount) : 0.0;
  if (!minV.isFinite) minV = 0.0;
  if (!maxV.isFinite) maxV = 0.0;
  final first8 = <double>[
    for (var i = 0; i < math.min(8, samples.length); i++) samples[i],
  ];
  return TinyAsrChunkStats(
    chunkIndex: chunkIndex,
    sampleCount: samples.length,
    totalSamplesPushed: totalSamplesPushed,
    minVal: minV,
    maxVal: maxV,
    meanVal: mean,
    rmsVal: rms,
    zeroFraction: samples.isNotEmpty ? zeros / samples.length : 0.0,
    nonFiniteCount: nonFinite,
    first8Samples: first8,
  );
}

class _TinyAsrEnv {
  _TinyAsrEnv({
    required this.bindings,
    required this.version,
    required this.bigCores,
    required this.pinSummary,
    required this.resolvedThreads,
    required this.kernelInfo,
  });

  final TinyAsrBindings bindings;
  final int version;
  final int bigCores;
  final String pinSummary;
  final int resolvedThreads;
  final String kernelInfo;
}

_TinyAsrEnv _initTinyAsrEnv({
  required String libraryPath,
  required int requestedThreads,
  required bool pinBigCores,
  required String kernelOverride,
  required int beam,
  required String langLabel,
  required bool dumpEnabled,
  required ffi.Pointer<ffi.Char> infoBuf,
  required ffi.Pointer<ffi.Char> kernelBuf,
  RunLogger? logger,
}) {
  final dylib = ffi.DynamicLibrary.open(libraryPath);
  final bindings = TinyAsrBindings(dylib);
  bindings.tinyasr_ffi_init_logging();

  final kernelArg = kernelOverride.trim();
  if (kernelArg.isNotEmpty) {
    final kPtr = kernelArg.toNativeUtf8();
    try {
      final rc = bindings.tinyasr_ffi_set_kernel_override(kPtr.cast());
      if (rc != 0) {
        logger?.warn(
          'tinyasr_kernel_override_failed',
          {'kernel': kernelArg, 'rc': rc},
        );
      }
    } finally {
      calloc.free(kPtr);
    }
  }
  bindings.tinyasr_ffi_kernel_info(kernelBuf, 256);
  final kernelInfo = kernelBuf.cast<Utf8>().toDartString();

  final bigCores = pinBigCores
      ? bindings.tinyasr_android_pin_big_cores(infoBuf, 512)
      : 0;
  final pinSummary =
      pinBigCores ? infoBuf.cast<Utf8>().toDartString() : 'disabled';
  final resolvedThreads = requestedThreads > 0
      ? requestedThreads
      : (bigCores > 0 ? bigCores : 1);

  final version = bindings.tinyasr_version();
  logger?.log('tinyasr_init', fields: {
    'apiVersion': version,
    'kernelInfo': kernelInfo,
    'requestedKernel': kernelOverride,
    'bigCoresPinned': bigCores,
    'pinSummary': pinSummary,
    'threads': resolvedThreads,
    'beam': beam,
    'lang': langLabel,
    'dumpEnabled': dumpEnabled,
  });

  return _TinyAsrEnv(
    bindings: bindings,
    version: version,
    bigCores: bigCores,
    pinSummary: pinSummary,
    resolvedThreads: resolvedThreads,
    kernelInfo: kernelInfo,
  );
}

(ffi.Pointer<tinyasr_models>, ModelMemoryEntry) _loadTinyAsrModelWithMemory({
  required TinyAsrBindings bindings,
  required String modelLabel,
  required String asrModelPath,
  required String vadModelPath,
  required int threads,
  required ffi.Pointer<ffi.Char> errBuf,
  RunLogger? logger,
}) {
  final rssBefore = readProcVmRssKb();
  final sw = Stopwatch()..start();
  final asrPathPtr = asrModelPath.toNativeUtf8();
  final vadPathPtr = vadModelPath.toNativeUtf8();
  ffi.Pointer<tinyasr_models> models = ffi.nullptr;
  try {
    models = bindings.tinyasr_load_file(
      asrPathPtr.cast(),
      vadPathPtr.cast(),
      errBuf,
      512,
    );
  } finally {
    calloc.free(asrPathPtr);
    calloc.free(vadPathPtr);
  }
  sw.stop();
  if (models == ffi.nullptr) {
    final errMsg = errBuf.cast<Utf8>().toDartString();
    logger?.error('tinyasr_load_failed', fields: {'model': modelLabel, 'err': errMsg});
    throw StateError('tinyasr_load_file failed ($modelLabel): $errMsg');
  }
  bindings.tinyasr_set_threads(models, threads);
  final rssAfter = readProcVmRssKb();
  final hwmAfter = readProcVmHwmKb();
  final loadWallSec = sw.elapsedMicroseconds / 1e6;
  final delta = (rssBefore != null && rssAfter != null) ? rssAfter - rssBefore : null;
  final entry = ModelMemoryEntry(
    model: modelLabel,
    rssBeforeKb: rssBefore,
    rssAfterKb: rssAfter,
    deltaRssKb: delta,
    hwmAfterKb: hwmAfter,
    loadWallSec: loadWallSec,
  );
  logger?.log('model_memory', fields: entry.toJson());
  return (models, entry);
}

void _freeTinyAsrModelWithMemory({
  required TinyAsrBindings bindings,
  required ffi.Pointer<tinyasr_models> models,
  required int memIndex,
  required List<ModelMemoryEntry> modelMemory,
  RunLogger? logger,
}) {
  if (models == ffi.nullptr) return;
  bindings.tinyasr_free(models);
  final rssAfterFree = readProcVmRssKb();
  final prev = modelMemory[memIndex];
  final updated = ModelMemoryEntry(
    model: prev.model,
    rssBeforeKb: prev.rssBeforeKb,
    rssAfterKb: prev.rssAfterKb,
    deltaRssKb: prev.deltaRssKb,
    hwmAfterKb: prev.hwmAfterKb,
    loadWallSec: prev.loadWallSec,
    rssAfterFreeKb: rssAfterFree,
  );
  modelMemory[memIndex] = updated;
  logger?.log('model_freed', fields: {
    'model': prev.model,
    'rssAfterFreeKb': rssAfterFree,
  });
}

/// Runs a single full-buffer push/finish/drain pass on a loaded [models] handle
/// with [pcmPtr] containing [sampleCount] mono float32 samples at 16 kHz.
({List<AsrWord> words, double finalPosSec, int nonNull, int emptyArrays})
    _runSingleFilePass({
  required TinyAsrBindings bindings,
  required ffi.Pointer<tinyasr_models> models,
  required String lang,
  required int beam,
  required ffi.Pointer<ffi.Float> pcmPtr,
  required int sampleCount,
  required ffi.Pointer<ffi.Char> errBuf,
  required String phasePrefix,
  required void Function(String jsonText, String phase) onNextJson,
}) {
  final langPtr = lang.toNativeUtf8();
  ffi.Pointer<tinyasr_file> session = ffi.nullptr;
  try {
    session = bindings.tinyasr_file_new(models, langPtr.cast(), beam, errBuf, 512);
  } finally {
    calloc.free(langPtr);
  }
  if (session == ffi.nullptr) {
    final errMsg = errBuf.cast<Utf8>().toDartString();
    throw StateError('tinyasr_file_new ($lang) failed: $errMsg');
  }

  final words = <AsrWord>[];
  var nonNull = 0;
  var emptyArrays = 0;
  var finalPosSec = 0.0;
  try {
    bindings.tinyasr_file_push(session, pcmPtr, sampleCount);
    while (true) {
      final resPtr = bindings.tinyasr_file_next(session);
      if (resPtr == ffi.nullptr) break;
      final jsonText = resPtr.cast<Utf8>().toDartString();
      nonNull++;
      onNextJson(jsonText, '${phasePrefix}_push');
      final chunkWords = parseTinyAsrWordsJson(jsonText);
      if (chunkWords.isEmpty) emptyArrays++;
      for (final w in chunkWords) {
        words.add(w.copyWith(lang: lang));
      }
    }
    bindings.tinyasr_file_finish(session);
    while (true) {
      final resPtr = bindings.tinyasr_file_next(session);
      if (resPtr == ffi.nullptr) break;
      final jsonText = resPtr.cast<Utf8>().toDartString();
      nonNull++;
      onNextJson(jsonText, '${phasePrefix}_finish');
      final chunkWords = parseTinyAsrWordsJson(jsonText);
      if (chunkWords.isEmpty) emptyArrays++;
      for (final w in chunkWords) {
        words.add(w.copyWith(lang: lang));
      }
    }
    finalPosSec = bindings.tinyasr_file_position(session);
  } finally {
    bindings.tinyasr_file_free(session);
  }
  return (
    words: words,
    finalPosSec: finalPosSec,
    nonNull: nonNull,
    emptyArrays: emptyArrays,
  );
}

/// Runs tinyasr continuous recording mode (`off` fallback mode) on a PCM16 WAV file
/// using streaming mono-mean float32 chunks.
///
/// Reused by both `pipeline_runner.dart` and the automated FFI integration test.
TinyAsrRunResult transcribeWavWithTinyAsr({
  required String libraryPath,
  required String asrModelPath,
  required String vadModelPath,
  required String wavPath,
  required String lang,
  int beam = 1,
  int requestedThreads = 0,
  bool pinBigCores = true,
  String kernelOverride = 'auto',
  int chunkFrames = 16000 * 10,
  String? dumpFloatOutputPath,
  RunLogger? logger,
  void Function({
    required double overallRatio,
    required int wordsCount,
    required double decodedSec,
    required double tinyProg,
  })? onProgress,
}) {
  final infoBuf = calloc<ffi.Char>(512);
  final kernelBuf = calloc<ffi.Char>(256);
  final errBuf = calloc<ffi.Char>(512);
  ffi.Pointer<tinyasr_models> models = ffi.nullptr;
  ffi.Pointer<tinyasr_file> fileSession = ffi.nullptr;
  RandomAccessFile? dumpFile;
  var dumpedBytes = 0;

  final words = <AsrWord>[];
  final allStats = <TinyAsrChunkStats>[];
  final modelMemory = <ModelMemoryEntry>[];
  String? firstNextVerbatim;
  var nextNonNullCount = 0;
  var nextEmptyArrayCount = 0;
  var totalSamplesPushed = 0;
  var finalPositionSec = 0.0;
  TinyAsrBindings? bindingsRef;

  try {
    final env = _initTinyAsrEnv(
      libraryPath: libraryPath,
      requestedThreads: requestedThreads,
      pinBigCores: pinBigCores,
      kernelOverride: kernelOverride,
      beam: beam,
      langLabel: lang,
      dumpEnabled: dumpFloatOutputPath != null,
      infoBuf: infoBuf,
      kernelBuf: kernelBuf,
      logger: logger,
    );
    final bindings = env.bindings;
    bindingsRef = bindings;

    final loaded = _loadTinyAsrModelWithMemory(
      bindings: bindings,
      modelLabel: 'tinyasr_$lang',
      asrModelPath: asrModelPath,
      vadModelPath: vadModelPath,
      threads: env.resolvedThreads,
      errBuf: errBuf,
      logger: logger,
    );
    models = loaded.$1;
    modelMemory.add(loaded.$2);

    final langPtr = lang.toNativeUtf8();
    try {
      fileSession = bindings.tinyasr_file_new(
        models,
        langPtr.cast(),
        beam,
        errBuf,
        512,
      );
    } finally {
      calloc.free(langPtr);
    }
    if (fileSession == ffi.nullptr) {
      final errMsg = errBuf.cast<Utf8>().toDartString();
      logger?.error('tinyasr_file_new_failed', fields: {'err': errMsg});
      throw StateError('tinyasr_file_new failed: $errMsg');
    }

    if (dumpFloatOutputPath != null) {
      final f = File(dumpFloatOutputPath);
      f.parent.createSync(recursive: true);
      dumpFile = f.openSync(mode: FileMode.write);
    }

    final asrReader = StreamingWavReader.openSync(wavPath);
    final sampleRate = asrReader.header.sampleRate;
    final channels = asrReader.header.channels;
    final safeAudioSec = asrReader.header.durationSec > 0
        ? asrReader.header.durationSec
        : 0.001;

    if (sampleRate != 16000) {
      logger?.warn('tinyasr_unexpected_sample_rate', {
        'sampleRate': sampleRate,
        'expected': 16000,
      });
    }

    void drainNext(String phase) {
      while (true) {
        final resPtr = bindings.tinyasr_file_next(fileSession);
        if (resPtr == ffi.nullptr) break;
        // Copy UTF-8 string into Dart heap before the next tinyasr call invalidates the buffer.
        final jsonText = resPtr.cast<Utf8>().toDartString();
        nextNonNullCount++;
        if (firstNextVerbatim == null) {
          firstNextVerbatim = jsonText;
          logger?.log('tinyasr_first_next_verbatim', fields: {
            'phase': phase,
            'rawLength': jsonText.length,
            'raw': jsonText.length > 2000
                ? '${jsonText.substring(0, 2000)}...(truncated)'
                : jsonText,
          });
        }
        final chunkWords = parseTinyAsrWordsJson(jsonText);
        if (chunkWords.isEmpty) {
          nextEmptyArrayCount++;
        }
        for (final w in chunkWords) {
          words.add(w.copyWith(lang: lang));
        }
      }
    }

    final pcmPtr = calloc<ffi.Float>(chunkFrames);
    try {
      final totalFrames = asrReader.header.totalFrames;
      var pos = 0;
      var chunkIndex = 0;
      var lastBucket = -1;

      while (pos < totalFrames) {
        final samples = asrReader.readMonoChunkSync(pos, chunkFrames);
        if (samples.isEmpty) break;
        // Copy float32 mono samples into native buffer kept valid across push/drain/finish.
        final nativeFloats = pcmPtr.asTypedList(samples.length);
        nativeFloats.setAll(0, samples);

        if (dumpFile != null) {
          final rawBytes =
              pcmPtr.cast<ffi.Uint8>().asTypedList(samples.length * 4);
          dumpFile.writeFromSync(rawBytes);
          dumpedBytes += rawBytes.length;
        }

        totalSamplesPushed += samples.length;
        final stats = computeChunkStats(
          chunkIndex: chunkIndex,
          samples: nativeFloats,
          totalSamplesPushed: totalSamplesPushed,
        );
        allStats.add(stats);
        logger?.log('tinyasr_push_chunk', fields: {
          ...stats.toJson(),
          'sampleRate': sampleRate,
          'inputChannels': channels,
        });

        bindings.tinyasr_file_push(fileSession, pcmPtr, samples.length);
        drainNext('push_$chunkIndex');
        pos += samples.length;
        chunkIndex++;

        final decodedSec = bindings.tinyasr_file_position(fileSession);
        final tinyProg = bindings.tinyasr_file_progress(fileSession);
        final overallRatio = (decodedSec / safeAudioSec).clamp(0.0, 1.0);
        final pct = (overallRatio * 100.0).floor();
        final bucket = pct ~/ 5;
        if (bucket > lastBucket) {
          lastBucket = bucket;
          final clampedPct = (bucket * 5).clamp(0, 100);
          logger?.log('stage_progress', fields: {
            'stage': 'asr',
            'pct': clampedPct,
            'tinyasrFileProgress': tinyProg,
            'decodedSec': decodedSec,
            'words': words.length,
          });
          onProgress?.call(
            overallRatio: overallRatio,
            wordsCount: words.length,
            decodedSec: decodedSec,
            tinyProg: tinyProg,
          );
        }
      }

      bindings.tinyasr_file_finish(fileSession);
      drainNext('finish');
      finalPositionSec = bindings.tinyasr_file_position(fileSession);
      if (dumpFile != null) {
        dumpFile.flushSync();
        logger?.log('tinyasr_float_dump_written', fields: {
          'path': dumpFloatOutputPath,
          'bytes': dumpedBytes,
          'samples': totalSamplesPushed,
          'expectedBytes': totalSamplesPushed * 4,
        });
      }
      logger?.log('tinyasr_drain_summary', fields: {
        'nextNonNullCount': nextNonNullCount,
        'nextEmptyArrayCount': nextEmptyArrayCount,
        'firstNextSeen': firstNextVerbatim != null,
        'finalPositionSec': finalPositionSec,
        'totalSamplesPushed': totalSamplesPushed,
        'words': words.length,
      });
    } finally {
      calloc.free(pcmPtr);
      asrReader.closeSync();
    }

    return TinyAsrRunResult(
      words: words,
      apiVersion: env.version,
      bigCoresPinned: env.bigCores,
      pinSummary: env.pinSummary,
      threads: env.resolvedThreads,
      beam: beam,
      sampleRate: sampleRate,
      channels: channels,
      totalSamplesPushed: totalSamplesPushed,
      nextNonNullCount: nextNonNullCount,
      nextEmptyArrayCount: nextEmptyArrayCount,
      finalPositionSec: finalPositionSec,
      chunkStats: allStats,
      firstNextVerbatim: firstNextVerbatim,
      dumpedFloatPath: dumpFloatOutputPath,
      dumpedBytes: dumpedBytes,
      modelMemory: modelMemory,
      asrSummary: AsrFallbackSummary(
        setting: 'off',
        minWordsPerSec: 0.7,
        minWordRatio: 1.5,
        segmentCount: 1,
        segmentsKeptMl: 1,
        segmentsKeptEn: 0,
        segmentsFallbackRan: 0,
        extraAsrWallSec: 0.0,
      ),
    );
  } finally {
    dumpFile?.closeSync();
    if (bindingsRef != null) {
      if (fileSession != ffi.nullptr) {
        bindingsRef.tinyasr_file_free(fileSession);
      }
      if (models != ffi.nullptr && modelMemory.isNotEmpty) {
        _freeTinyAsrModelWithMemory(
          bindings: bindingsRef,
          models: models,
          memIndex: 0,
          modelMemory: modelMemory,
          logger: logger,
        );
      } else if (models != ffi.nullptr) {
        bindingsRef.tinyasr_free(models);
      }
    }
    calloc.free(infoBuf);
    calloc.free(kernelBuf);
    calloc.free(errBuf);
  }
}

/// Loads both the Malayalam (`ta-te-kn-ml.tzf`) and English (`en-ru-uk.tzf`)
/// tinyasr models once, transcribes each [AsrSegment] independently with `ml`,
/// applies the English fallback rule (`auto` or `always_both`), shifts word
/// timestamps, removes duplicates in overlapping padding zones, and frees both
/// models before returning.
TinyAsrRunResult transcribeSegmentsWithTinyAsr({
  required String libraryPath,
  required String mlAsrModelPath,
  required String enAsrModelPath,
  required String vadModelPath,
  required String wavPath,
  required List<AsrSegment> segments,
  required String fallbackMode,
  double minWordsPerSec = 0.7,
  double minWordRatio = 1.5,
  double minSegmentDurationSec = 1.5,
  int beam = 1,
  int requestedThreads = 0,
  bool pinBigCores = true,
  String kernelOverride = 'auto',
  String? dumpFloatOutputPath,
  RunLogger? logger,
  void Function({
    required double overallRatio,
    required int wordsCount,
    required double decodedSec,
    required double tinyProg,
  })? onProgress,
}) {
  final infoBuf = calloc<ffi.Char>(512);
  final kernelBuf = calloc<ffi.Char>(256);
  final errBuf = calloc<ffi.Char>(512);
  ffi.Pointer<tinyasr_models> mlModels = ffi.nullptr;
  ffi.Pointer<tinyasr_models> enModels = ffi.nullptr;
  TinyAsrBindings? bindingsRef;
  RandomAccessFile? dumpFile;
  var dumpedBytes = 0;

  final allWords = <AsrWord>[];
  final allStats = <TinyAsrChunkStats>[];
  final modelMemory = <ModelMemoryEntry>[];
  final segLogs = <AsrSegmentLog>[];
  String? firstNextVerbatim;
  var nextNonNullCount = 0;
  var nextEmptyArrayCount = 0;
  var totalSamplesPushed = 0;
  var lastPositionSec = 0.0;
  var keptMl = 0;
  var keptEn = 0;
  var fallbackRan = 0;
  var extraAsrWallSec = 0.0;

  try {
    final env = _initTinyAsrEnv(
      libraryPath: libraryPath,
      requestedThreads: requestedThreads,
      pinBigCores: pinBigCores,
      kernelOverride: kernelOverride,
      beam: beam,
      langLabel: 'ml+en($fallbackMode)',
      dumpEnabled: dumpFloatOutputPath != null,
      infoBuf: infoBuf,
      kernelBuf: kernelBuf,
      logger: logger,
    );
    final bindings = env.bindings;
    bindingsRef = bindings;

    final mlLoaded = _loadTinyAsrModelWithMemory(
      bindings: bindings,
      modelLabel: 'tinyasr_ml',
      asrModelPath: mlAsrModelPath,
      vadModelPath: vadModelPath,
      threads: env.resolvedThreads,
      errBuf: errBuf,
      logger: logger,
    );
    mlModels = mlLoaded.$1;
    final mlMemIdx = modelMemory.length;
    modelMemory.add(mlLoaded.$2);

    var enMemIdx = -1;
    var enModelLoaded = false;

    if (dumpFloatOutputPath != null) {
      final f = File(dumpFloatOutputPath);
      f.parent.createSync(recursive: true);
      dumpFile = f.openSync(mode: FileMode.write);
    }

    final reader = StreamingWavReader.openSync(wavPath);
    final sampleRate = reader.header.sampleRate;
    final channels = reader.header.channels;
    final totalFrames = reader.header.totalFrames;

    if (sampleRate != 16000) {
      logger?.warn('tinyasr_unexpected_sample_rate', {
        'sampleRate': sampleRate,
        'expected': 16000,
      });
    }

    void recordFirstNext(String jsonText, String phase) {
      if (firstNextVerbatim == null) {
        firstNextVerbatim = jsonText;
        logger?.log('tinyasr_first_next_verbatim', fields: {
          'phase': phase,
          'rawLength': jsonText.length,
          'raw': jsonText.length > 2000
              ? '${jsonText.substring(0, 2000)}...(truncated)'
              : jsonText,
        });
      }
    }

    try {
      for (var i = 0; i < segments.length; i++) {
        final seg = segments[i];
        final startFrame = seg.startSample(sampleRate).clamp(0, totalFrames);
        final lengthFrames =
            seg.lengthSamples(sampleRate, totalFrames: totalFrames);
        if (lengthFrames <= 0) continue;

        final samples = reader.readMonoChunkSync(startFrame, lengthFrames);
        if (samples.isEmpty) continue;

        final pcmPtr = calloc<ffi.Float>(samples.length);
        try {
          final nativeFloats = pcmPtr.asTypedList(samples.length);
          nativeFloats.setAll(0, samples);

          if (dumpFile != null) {
            final rawBytes =
                pcmPtr.cast<ffi.Uint8>().asTypedList(samples.length * 4);
            dumpFile.writeFromSync(rawBytes);
            dumpedBytes += rawBytes.length;
          }

          totalSamplesPushed += samples.length;
          final stats = computeChunkStats(
            chunkIndex: i,
            samples: nativeFloats,
            totalSamplesPushed: totalSamplesPushed,
          );
          allStats.add(stats);
          logger?.log('tinyasr_push_chunk', fields: {
            ...stats.toJson(),
            'sampleRate': sampleRate,
            'inputChannels': channels,
            'segmentStart': double.parse(seg.coreStart.toStringAsFixed(3)),
            'segmentEnd': double.parse(seg.coreEnd.toStringAsFixed(3)),
          });

          // 1) Primary Malayalam pass.
          final mlSw = Stopwatch()..start();
          final mlRes = _runSingleFilePass(
            bindings: bindings,
            models: mlModels,
            lang: 'ml',
            beam: beam,
            pcmPtr: pcmPtr,
            sampleCount: samples.length,
            errBuf: errBuf,
            phasePrefix: 'seg${i}_ml',
            onNextJson: recordFirstNext,
          );
          mlSw.stop();
          final mlWallSec = mlSw.elapsedMicroseconds / 1e6;
          nextNonNullCount += mlRes.nonNull;
          nextEmptyArrayCount += mlRes.emptyArrays;
          lastPositionSec = seg.paddedStart + mlRes.finalPosSec;

          // 2) Lazy English fallback pass on the same native float buffer.
          final runEn = shouldRunEnglishFallback(
            mode: fallbackMode,
            segmentDurationSec: seg.coreDurationSec,
            mlWordCount: mlRes.words.length,
            minSegmentDurationSec: minSegmentDurationSec,
            minWordsPerSec: minWordsPerSec,
          );

          List<AsrWord>? enWords;
          double? enWallSec;
          if (runEn) {
            if (enModels == ffi.nullptr) {
              final enLoaded = _loadTinyAsrModelWithMemory(
                bindings: bindings,
                modelLabel: 'tinyasr_en',
                asrModelPath: enAsrModelPath,
                vadModelPath: vadModelPath,
                threads: env.resolvedThreads,
                errBuf: errBuf,
                logger: logger,
              );
              enModels = enLoaded.$1;
              enMemIdx = modelMemory.length;
              modelMemory.add(enLoaded.$2);
              enModelLoaded = true;
            }
            fallbackRan++;
            final enSw = Stopwatch()..start();
            final enRes = _runSingleFilePass(
              bindings: bindings,
              models: enModels,
              lang: 'en',
              beam: beam,
              pcmPtr: pcmPtr,
              sampleCount: samples.length,
              errBuf: errBuf,
              phasePrefix: 'seg${i}_en',
              onNextJson: recordFirstNext,
            );
            enSw.stop();
            enWallSec = enSw.elapsedMicroseconds / 1e6;
            extraAsrWallSec += enWallSec;
            nextNonNullCount += enRes.nonNull;
            nextEmptyArrayCount += enRes.emptyArrays;
            enWords = enRes.words;
          }

          final decision = pickAsrModel(
            mode: fallbackMode,
            segmentDurationSec: seg.coreDurationSec,
            mlWordCount: mlRes.words.length,
            enWordCount: enWords?.length,
            minSegmentDurationSec: minSegmentDurationSec,
            minWordsPerSec: minWordsPerSec,
            minWordRatio: minWordRatio,
          );
          if (decision.choice == 'en') {
            keptEn++;
          } else {
            keptMl++;
          }

          final chosenRaw = decision.choice == 'en' ? enWords! : mlRes.words;
          final keptWords = shiftAndFilterSegmentWords(
            words: chosenRaw,
            segment: seg,
            lang: decision.choice,
            prevSegment: i > 0 ? segments[i - 1] : null,
            nextSegment: i + 1 < segments.length ? segments[i + 1] : null,
          );
          allWords.addAll(keptWords);

          final segLog = AsrSegmentLog(
            index: i,
            start: seg.coreStart,
            end: seg.coreEnd,
            duration: seg.coreDurationSec,
            paddedStart: seg.paddedStart,
            paddedEnd: seg.paddedEnd,
            mlWords: mlRes.words.length,
            mlWallSec: mlWallSec,
            enRan: runEn,
            enWords: enWords?.length,
            enWallSec: enWallSec,
            choice: decision.choice,
            reason: decision.reason,
            wordsKept: keptWords.length,
          );
          segLogs.add(segLog);
          logger?.log('asr_segment', fields: segLog.toJson());

          final ratio = (i + 1) / math.max(1, segments.length);
          onProgress?.call(
            overallRatio: ratio,
            wordsCount: allWords.length,
            decodedSec: seg.coreEnd,
            tinyProg: ratio,
          );
        } finally {
          calloc.free(pcmPtr);
        }
      }

      allWords.sort((a, b) => a.start.compareTo(b.start));

      if (dumpFile != null) {
        dumpFile.flushSync();
        logger?.log('tinyasr_float_dump_written', fields: {
          'path': dumpFloatOutputPath,
          'bytes': dumpedBytes,
          'samples': totalSamplesPushed,
          'expectedBytes': totalSamplesPushed * 4,
        });
      }

      logger?.log('tinyasr_drain_summary', fields: {
        'mode': fallbackMode,
        'enModelLoaded': enModelLoaded,
        'segments': segLogs.length,
        'keptMl': keptMl,
        'keptEn': keptEn,
        'fallbackRan': fallbackRan,
        'extraAsrWallSec': double.parse(extraAsrWallSec.toStringAsFixed(4)),
        'nextNonNullCount': nextNonNullCount,
        'nextEmptyArrayCount': nextEmptyArrayCount,
        'firstNextSeen': firstNextVerbatim != null,
        'finalPositionSec': lastPositionSec,
        'totalSamplesPushed': totalSamplesPushed,
        'words': allWords.length,
      });

      final summary = AsrFallbackSummary(
        setting: fallbackMode,
        minWordsPerSec: minWordsPerSec,
        minWordRatio: minWordRatio,
        segmentCount: segLogs.length,
        segmentsKeptMl: keptMl,
        segmentsKeptEn: keptEn,
        segmentsFallbackRan: fallbackRan,
        extraAsrWallSec: extraAsrWallSec,
        enModelLoaded: enModelLoaded,
        segments: segLogs,
      );

      // Free models before returning so caller sees released memory immediately.
      if (enModels != ffi.nullptr && enMemIdx >= 0) {
        _freeTinyAsrModelWithMemory(
          bindings: bindings,
          models: enModels,
          memIndex: enMemIdx,
          modelMemory: modelMemory,
          logger: logger,
        );
        enModels = ffi.nullptr;
      }
      if (mlModels != ffi.nullptr) {
        _freeTinyAsrModelWithMemory(
          bindings: bindings,
          models: mlModels,
          memIndex: mlMemIdx,
          modelMemory: modelMemory,
          logger: logger,
        );
        mlModels = ffi.nullptr;
      }

      return TinyAsrRunResult(
        words: allWords,
        apiVersion: env.version,
        bigCoresPinned: env.bigCores,
        pinSummary: env.pinSummary,
        threads: env.resolvedThreads,
        beam: beam,
        sampleRate: sampleRate,
        channels: channels,
        totalSamplesPushed: totalSamplesPushed,
        nextNonNullCount: nextNonNullCount,
        nextEmptyArrayCount: nextEmptyArrayCount,
        finalPositionSec: lastPositionSec,
        chunkStats: allStats,
        firstNextVerbatim: firstNextVerbatim,
        dumpedFloatPath: dumpFloatOutputPath,
        dumpedBytes: dumpedBytes,
        modelMemory: modelMemory,
        asrSummary: summary,
      );
    } finally {
      reader.closeSync();
    }
  } finally {
    dumpFile?.closeSync();
    if (bindingsRef != null) {
      if (enModels != ffi.nullptr) {
        bindingsRef.tinyasr_free(enModels);
      }
      if (mlModels != ffi.nullptr) {
        bindingsRef.tinyasr_free(mlModels);
      }
    }
    calloc.free(infoBuf);
    calloc.free(kernelBuf);
    calloc.free(errBuf);
  }
}
