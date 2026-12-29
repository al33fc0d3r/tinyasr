import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../../domain/models/transcript_models.dart';
import '../../domain/parsing/tinyasr_parser.dart';
import '../../src/third_party/tinyasr_bindings.g.dart';
import 'run_logger.dart';
import 'wav_reader.dart';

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

/// Runs tinyasr recording mode (`tinyasr_file_new` / `_push` / `_next` / `_finish`)
/// on a PCM16 WAV file using streaming mono-mean float32 chunks.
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
  final dylib = ffi.DynamicLibrary.open(libraryPath);
  final bindings = TinyAsrBindings(dylib);
  bindings.tinyasr_ffi_init_logging();

  final infoBuf = calloc<ffi.Char>(512);
  final kernelBuf = calloc<ffi.Char>(256);
  final errBuf = calloc<ffi.Char>(512);
  ffi.Pointer<tinyasr_models> models = ffi.nullptr;
  ffi.Pointer<tinyasr_file> fileSession = ffi.nullptr;
  RandomAccessFile? dumpFile;
  var dumpedBytes = 0;

  final words = <AsrWord>[];
  final allStats = <TinyAsrChunkStats>[];
  String? firstNextVerbatim;
  var nextNonNullCount = 0;
  var nextEmptyArrayCount = 0;
  var totalSamplesPushed = 0;
  var finalPositionSec = 0.0;

  try {
    final kernelArg = kernelOverride.trim();
    if (kernelArg.isNotEmpty) {
      final kPtr = kernelArg.toNativeUtf8();
      try {
        final rc = bindings.tinyasr_ffi_set_kernel_override(kPtr.cast());
        if (rc != 0) {
          logger?.warn('tinyasr_kernel_override_failed', {'kernel': kernelArg, 'rc': rc});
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
    final pinSummary = pinBigCores ? infoBuf.cast<Utf8>().toDartString() : 'disabled';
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
      'lang': lang,
      'dumpEnabled': dumpFloatOutputPath != null,
    });

    final asrPathPtr = asrModelPath.toNativeUtf8();
    final vadPathPtr = vadModelPath.toNativeUtf8();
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
    if (models == ffi.nullptr) {
      final errMsg = errBuf.cast<Utf8>().toDartString();
      logger?.error('tinyasr_load_failed', fields: {'err': errMsg});
      throw StateError('tinyasr_load_file failed: $errMsg');
    }

    bindings.tinyasr_set_threads(models, resolvedThreads);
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
        words.addAll(chunkWords);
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
          final rawBytes = pcmPtr.cast<ffi.Uint8>().asTypedList(samples.length * 4);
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
      apiVersion: version,
      bigCoresPinned: bigCores,
      pinSummary: pinSummary,
      threads: resolvedThreads,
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
    );
  } finally {
    dumpFile?.closeSync();
    if (fileSession != ffi.nullptr) {
      bindings.tinyasr_file_free(fileSession);
    }
    if (models != ffi.nullptr) {
      bindings.tinyasr_free(models);
    }
    calloc.free(infoBuf);
    calloc.free(kernelBuf);
    calloc.free(errBuf);
  }
}
