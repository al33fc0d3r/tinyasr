import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import '../../domain/diarization/attribution.dart';
import '../../domain/diarization/clustering.dart';
import '../../domain/diarization/unit_builder.dart';
import '../../domain/diarization/vector_math.dart';
import '../../domain/models/app_settings.dart';
import '../../domain/models/run_models.dart';
import '../../domain/models/transcript_models.dart';
import '../../domain/parsing/tinyasr_parser.dart';
import '../../src/third_party/tinyasr_bindings.g.dart';
import 'run_logger.dart';
import 'wav_reader.dart';

class PipelineRequest {
  const PipelineRequest({
    required this.runId,
    required this.createdAtIso,
    required this.sourceType,
    required this.playbackWavPath,
    required this.eventsLogPath,
    required this.asrModelPath,
    required this.vadModelPath,
    required this.campplusModelPath,
    required this.audioDurationSec,
    required this.decodeWallSec,
    required this.appVersion,
    required this.gitCommit,
    required this.buildType,
    required this.settings,
    required this.deviceInfo,
    required this.inputInfo,
    this.batteryStartPct,
    this.thermalStart,
    this.decodeVmHwmKb,
  });

  final String runId;
  final String createdAtIso;
  final String sourceType;
  final String playbackWavPath;
  final String eventsLogPath;
  final String asrModelPath;
  final String vadModelPath;
  final String campplusModelPath;
  final double audioDurationSec;
  final double decodeWallSec;
  final String appVersion;
  final String gitCommit;
  final String buildType;
  final AppSettings settings;
  final Map<String, dynamic> deviceInfo;
  final Map<String, dynamic> inputInfo;
  final int? batteryStartPct;
  final String? thermalStart;
  final int? decodeVmHwmKb;
}

class PipelineProgressUpdate {
  const PipelineProgressUpdate({
    required this.stage,
    required this.progress,
    required this.message,
    this.vadSegments = 0,
    this.windowsProcessed = 0,
    this.windowsTotal = 0,
    this.wordsCount = 0,
  });

  final String stage;
  final double progress;
  final String message;
  final int vadSegments;
  final int windowsProcessed;
  final int windowsTotal;
  final int wordsCount;
}

class PipelineOutcome {
  const PipelineOutcome({
    required this.stageTimings,
    required this.totalWallSec,
    required this.totalRtf,
    required this.peakVmHwmKb,
    required this.vadSegmentCount,
    required this.windowCount,
    required this.unitCount,
    required this.units,
    required this.words,
    required this.clustering,
    this.errorMessage,
    this.errorStack,
  });

  final List<StageTiming> stageTimings;
  final double totalWallSec;
  final double totalRtf;
  final int? peakVmHwmKb;
  final int vadSegmentCount;
  final int windowCount;
  final int unitCount;
  final List<SpeakerUnit> units;
  final List<AsrWord> words;
  final ClusteringOutput? clustering;
  final String? errorMessage;
  final String? errorStack;
}

/// Runs the sequential offline measurement pipeline inside a dedicated worker
/// isolate so the UI isolate stays responsive for hour-long meetings.
Future<PipelineOutcome> runPipelineInIsolate({
  required PipelineRequest request,
  required void Function(PipelineProgressUpdate update) onProgress,
}) async {
  final receivePort = ReceivePort();
  final errorPort = ReceivePort();
  final completer = Completer<PipelineOutcome>();

  receivePort.listen((dynamic message) {
    if (message is Map<String, dynamic>) {
      final type = message['type'] as String?;
      if (type == 'progress') {
        onProgress(
          PipelineProgressUpdate(
            stage: message['stage'] as String? ?? '',
            progress: (message['progress'] as num?)?.toDouble() ?? 0.0,
            message: message['message'] as String? ?? '',
            vadSegments: (message['vadSegments'] as num?)?.toInt() ?? 0,
            windowsProcessed: (message['windowsProcessed'] as num?)?.toInt() ?? 0,
            windowsTotal: (message['windowsTotal'] as num?)?.toInt() ?? 0,
            wordsCount: (message['wordsCount'] as num?)?.toInt() ?? 0,
          ),
        );
      } else if (type == 'done') {
        if (!completer.isCompleted) {
          completer.complete(message['outcome'] as PipelineOutcome);
        }
      }
    }
  });

  errorPort.listen((dynamic errorData) {
    final errStr = errorData is List && errorData.isNotEmpty
        ? errorData[0].toString()
        : errorData.toString();
    final stackStr = errorData is List && errorData.length > 1
        ? errorData[1].toString()
        : '';
    if (!completer.isCompleted) {
      completer.complete(
        PipelineOutcome(
          stageTimings: const [],
          totalWallSec: 0,
          totalRtf: 0,
          peakVmHwmKb: _readProcVmHwmKb(),
          vadSegmentCount: 0,
          windowCount: 0,
          unitCount: 0,
          units: const [],
          words: const [],
          clustering: null,
          errorMessage: 'Worker isolate uncaught error: $errStr',
          errorStack: stackStr,
        ),
      );
    }
  });

  final isolate = await Isolate.spawn<_IsolateArgs>(
    _pipelineEntry,
    _IsolateArgs(request: request, sendPort: receivePort.sendPort),
    onError: errorPort.sendPort,
    debugName: 'measure_pipeline',
  );

  try {
    return await completer.future;
  } finally {
    receivePort.close();
    errorPort.close();
    isolate.kill(priority: Isolate.immediate);
  }
}

class _IsolateArgs {
  const _IsolateArgs({required this.request, required this.sendPort});
  final PipelineRequest request;
  final SendPort sendPort;
}

int? _readProcVmHwmKb() {
  try {
    final lines = File('/proc/self/status').readAsLinesSync();
    for (final line in lines) {
      if (line.startsWith('VmHWM:')) {
        final parts = line.trim().split(RegExp(r'\s+'));
        if (parts.length >= 2) return int.tryParse(parts[1]);
      }
    }
  } catch (_) {
  }
  return null;
}

int? _readProcVmRssKb() {
  try {
    final lines = File('/proc/self/status').readAsLinesSync();
    for (final line in lines) {
      if (line.startsWith('VmRSS:')) {
        final parts = line.trim().split(RegExp(r'\s+'));
        if (parts.length >= 2) return int.tryParse(parts[1]);
      }
    }
  } catch (_) {
  }
  return null;
}

class _SegRange {
  const _SegRange({required this.startSample, required this.lengthSamples});
  final int startSample;
  final int lengthSamples;
}

Future<void> _pipelineEntry(_IsolateArgs args) async {
  final req = args.request;
  final send = args.sendPort;
  final logger = RunLogger(File(req.eventsLogPath));
  final totalSw = Stopwatch()..start();

  final stageTimings = <StageTiming>[];
  var peakHwmKb = req.decodeVmHwmKb ?? _readProcVmHwmKb();
  final wavHeader = StreamingWavReader.readHeaderSync(req.playbackWavPath);
  final sampleRate = wavHeader.sampleRate;
  final audioSec = req.audioDurationSec > 0
      ? req.audioDurationSec
      : wavHeader.durationSec;
  final safeAudioSec = audioSec > 0 ? audioSec : 0.001;

  void updatePeak() {
    final hwm = _readProcVmHwmKb();
    if (hwm != null && (peakHwmKb == null || hwm > peakHwmKb!)) {
      peakHwmKb = hwm;
    }
  }

  void sendProgress(
    String stage,
    double progress,
    String message, {
    int vadSegments = 0,
    int windowsProcessed = 0,
    int windowsTotal = 0,
    int wordsCount = 0,
  }) {
    send.send(<String, dynamic>{
      'type': 'progress',
      'stage': stage,
      'progress': progress.clamp(0.0, 1.0),
      'message': message,
      'vadSegments': vadSegments,
      'windowsProcessed': windowsProcessed,
      'windowsTotal': windowsTotal,
      'wordsCount': wordsCount,
    });
  }

  if (req.decodeWallSec > 0) {
    stageTimings.add(
      StageTiming(
        stage: 'decode',
        wallSec: req.decodeWallSec,
        rtf: req.decodeWallSec / safeAudioSec,
        vmHwmKb: req.decodeVmHwmKb,
      ),
    );
  }

  var vadSegCount = 0;
  var windowCount = 0;
  var units = <SpeakerUnit>[];
  ClusteringOutput? clustering;
  var words = <AsrWord>[];

  try {
    sherpa.initBindings();

    // Stage 1 + 2 + 3: Speaker diarization (VAD -> Embeddings -> Clustering).
    if (req.settings.runSpeakers) {
      // --- Stage 1: VAD ---
      final segRanges = <_SegRange>[];
      final vadSw = Stopwatch()..start();
      logger.log('stage_start', fields: {'stage': 'vad', 'threshold': req.settings.vadThreshold});
      sendProgress('vad', 0.0, 'Running Silero VAD...');

      final vad = sherpa.VoiceActivityDetector(
        config: sherpa.VadModelConfig(
          sileroVad: sherpa.SileroVadModelConfig(
            model: req.vadModelPath,
            threshold: req.settings.vadThreshold,
            minSilenceDuration: 0.3,
            minSpeechDuration: 0.25,
            windowSize: 512,
            maxSpeechDuration: 20.0,
          ),
          sampleRate: 16000,
          numThreads: 1,
          debug: false,
        ),
        bufferSizeInSeconds: 60.0,
      );

      final reader = StreamingWavReader.openSync(req.playbackWavPath);
      try {
        final totalFrames = reader.header.totalFrames;
        const chunk = 512;
        var pos = 0;
        var lastPctBucket = -1;

        while (pos < totalFrames) {
          final samples = reader.readMonoChunkSync(pos, chunk);
          if (samples.isEmpty) break;
          // Zero-pad final partial 512-sample frame if needed.
          final feed = samples.length == chunk
              ? samples
              : (Float32List(chunk)..setAll(0, samples));
          vad.acceptWaveform(feed);
          while (!vad.isEmpty()) {
            final seg = vad.front();
            vad.pop();
            if (seg.samples.isNotEmpty) {
              segRanges.add(
                _SegRange(
                  startSample: seg.start,
                  lengthSamples: seg.samples.length,
                ),
              );
            }
          }
          pos += samples.length;
          final pct = ((pos * 100.0) / (totalFrames > 0 ? totalFrames : 1)).floor();
          final bucket = pct ~/ 5;
          if (bucket > lastPctBucket) {
            lastPctBucket = bucket;
            final clampedPct = (bucket * 5).clamp(0, 100);
            logger.log('stage_progress', fields: {
              'stage': 'vad',
              'pct': clampedPct,
              'segments': segRanges.length,
              'vmRssKb': _readProcVmRssKb(),
            });
            sendProgress(
              'vad',
              clampedPct / 100.0,
              'VAD $clampedPct% (${segRanges.length} segments)',
              vadSegments: segRanges.length,
            );
          }
        }
        vad.flush();
        while (!vad.isEmpty()) {
          final seg = vad.front();
          vad.pop();
          if (seg.samples.isNotEmpty) {
            segRanges.add(
              _SegRange(
                startSample: seg.start,
                lengthSamples: seg.samples.length,
              ),
            );
          }
        }
      } finally {
        reader.closeSync();
        vad.free();
      }

      vadSw.stop();
      vadSegCount = segRanges.length;
      updatePeak();
      final vadWall = vadSw.elapsedMicroseconds / 1e6;
      final vadRtf = vadWall / safeAudioSec;
      stageTimings.add(
        StageTiming(stage: 'vad', wallSec: vadWall, rtf: vadRtf, vmHwmKb: _readProcVmHwmKb()),
      );
      logger.log('stage_end', fields: {
        'stage': 'vad',
        'wallSec': vadWall,
        'rtf': vadRtf,
        'segments': vadSegCount,
        'vmHwmKb': _readProcVmHwmKb(),
      });

      // --- Stage 2: Windowing + CAM++ Embeddings ---
      final allWindows = <WindowSpan>[];
      for (var s = 0; s < segRanges.length; s++) {
        allWindows.addAll(
          buildWindowsForSegment(
            segmentIndex: s,
            segmentStartSample: segRanges[s].startSample,
            segmentLengthSamples: segRanges[s].lengthSamples,
            sampleRate: sampleRate,
          ),
        );
      }
      windowCount = allWindows.length;

      final embSw = Stopwatch()..start();
      logger.log('stage_start', fields: {
        'stage': 'embeddings',
        'segments': vadSegCount,
        'windows': windowCount,
      });
      sendProgress(
        'embeddings',
        0.0,
        'Extracting speaker embeddings (0/$windowCount)...',
        vadSegments: vadSegCount,
        windowsTotal: windowCount,
      );

      final windowEmbeddings = <WindowEmbedding>[];
      if (allWindows.isNotEmpty) {
        final extractor = sherpa.SpeakerEmbeddingExtractor(
          config: sherpa.SpeakerEmbeddingExtractorConfig(
            model: req.campplusModelPath,
            numThreads: 2,
            debug: false,
          ),
        );
        final embReader = StreamingWavReader.openSync(req.playbackWavPath);
        try {
          var lastBucket = -1;
          for (var i = 0; i < allWindows.length; i++) {
            final w = allWindows[i];
            final samples = embReader.readMonoChunkSync(
              w.startSample,
              w.lengthSamples,
            );
            if (samples.isEmpty) continue;
            final stream = extractor.createStream();
            try {
              stream.acceptWaveform(samples: samples, sampleRate: sampleRate);
              stream.inputFinished();
              if (extractor.isReady(stream)) {
                final rawEmb = extractor.compute(stream);
                if (rawEmb.isNotEmpty) {
                  windowEmbeddings.add(
                    WindowEmbedding(
                      segmentIndex: w.segmentIndex,
                      start: w.startSec(sampleRate),
                      end: w.endSec(sampleRate),
                      embedding: l2NormalizeF32(rawEmb),
                    ),
                  );
                }
              }
            } finally {
              stream.free();
            }

            final pct = (((i + 1) * 100.0) / allWindows.length).floor();
            final bucket = pct ~/ 5;
            if (bucket > lastBucket) {
              lastBucket = bucket;
              final clampedPct = (bucket * 5).clamp(0, 100);
              logger.log('stage_progress', fields: {
                'stage': 'embeddings',
                'pct': clampedPct,
                'windowsDone': i + 1,
                'windowsTotal': allWindows.length,
                'vmRssKb': _readProcVmRssKb(),
              });
              sendProgress(
                'embeddings',
                clampedPct / 100.0,
                'Embeddings ${i + 1}/$windowCount ($clampedPct%)',
                vadSegments: vadSegCount,
                windowsProcessed: i + 1,
                windowsTotal: allWindows.length,
              );
            }
          }
        } finally {
          embReader.closeSync();
          extractor.free();
        }
      }

      units = buildUnitsFromWindows(windowEmbeddings);
      embSw.stop();
      updatePeak();
      final embWall = embSw.elapsedMicroseconds / 1e6;
      final embRtf = embWall / safeAudioSec;
      stageTimings.add(
        StageTiming(
          stage: 'embeddings',
          wallSec: embWall,
          rtf: embRtf,
          vmHwmKb: _readProcVmHwmKb(),
        ),
      );
      logger.log('stage_end', fields: {
        'stage': 'embeddings',
        'wallSec': embWall,
        'rtf': embRtf,
        'windows': windowEmbeddings.length,
        'units': units.length,
        'vmHwmKb': _readProcVmHwmKb(),
      });

      // --- Stage 3: Clustering ---
      final clSw = Stopwatch()..start();
      logger.log('stage_start', fields: {
        'stage': 'clustering',
        'units': units.length,
        'threshold': req.settings.clusterThreshold,
        'centering': req.settings.centering,
        'maxK': req.settings.maxK,
      });
      sendProgress(
        'clustering',
        0.5,
        'Clustering ${units.length} speech units...',
        vadSegments: vadSegCount,
        windowsProcessed: windowCount,
        windowsTotal: windowCount,
      );

      clustering = clusterUnits(
        units,
        threshold: req.settings.clusterThreshold,
        centering: req.settings.centering,
        maxK: req.settings.maxK,
      );
      clSw.stop();
      updatePeak();
      final clWall = clSw.elapsedMicroseconds / 1e6;
      stageTimings.add(
        StageTiming(
          stage: 'clustering',
          wallSec: clWall,
          rtf: clWall / safeAudioSec,
          vmHwmKb: _readProcVmHwmKb(),
        ),
      );
      logger.log('stage_end', fields: {
        'stage': 'clustering',
        'wallSec': clWall,
        'rtf': clWall / safeAudioSec,
        'clustersBeforeCleanup': clustering.stats.clustersBeforeCleanup,
        'clustersAfterCleanup': clustering.stats.clustersAfterCleanup,
        'clustersFinal': clustering.stats.clustersFinal,
        'capApplied': clustering.stats.capApplied,
        'forcedMerges': clustering.stats.forcedMerges,
        'vmHwmKb': _readProcVmHwmKb(),
      });
    }

    // --- Stage 4: ASR via tinyasr recording mode ---
    if (req.settings.runAsr) {
      final asrSw = Stopwatch()..start();
      logger.log('stage_start', fields: {
        'stage': 'asr',
        'lang': 'ml',
        'beam': req.settings.asrBeam,
        'requestedThreads': req.settings.asrThreads,
      });
      sendProgress(
        'asr',
        0.0,
        'Loading tinyasr model...',
        vadSegments: vadSegCount,
        windowsProcessed: windowCount,
        windowsTotal: windowCount,
      );

      final dylib = ffi.DynamicLibrary.open('libtinyasr_ffi.so');
      final bindings = TinyAsrBindings(dylib);
      bindings.tinyasr_ffi_init_logging();

      final infoBuf = calloc<ffi.Char>(512);
      final errBuf = calloc<ffi.Char>(512);
      ffi.Pointer<tinyasr_models> models = ffi.nullptr;
      ffi.Pointer<tinyasr_file> fileSession = ffi.nullptr;

      try {
        final bigCores = bindings.tinyasr_android_pin_big_cores(infoBuf, 512);
        final pinSummary = infoBuf.cast<Utf8>().toDartString();
        final resolvedThreads = req.settings.asrThreads > 0
            ? req.settings.asrThreads
            : (bigCores > 0 ? bigCores : 1);

        final version = bindings.tinyasr_version();
        logger.log('tinyasr_init', fields: {
          'apiVersion': version,
          'bigCoresPinned': bigCores,
          'pinSummary': pinSummary,
          'threads': resolvedThreads,
          'beam': req.settings.asrBeam,
        });

        final asrPathPtr = req.asrModelPath.toNativeUtf8();
        final vadPathPtr = req.vadModelPath.toNativeUtf8();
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
          logger.error('tinyasr_load_failed', fields: {'err': errMsg});
          throw StateError('tinyasr_load_file failed: $errMsg');
        }

        bindings.tinyasr_set_threads(models, resolvedThreads);
        final langPtr = 'ml'.toNativeUtf8();
        try {
          fileSession = bindings.tinyasr_file_new(
            models,
            langPtr.cast(),
            req.settings.asrBeam,
            errBuf,
            512,
          );
        } finally {
          calloc.free(langPtr);
        }
        if (fileSession == ffi.nullptr) {
          final errMsg = errBuf.cast<Utf8>().toDartString();
          logger.error('tinyasr_file_new_failed', fields: {'err': errMsg});
          throw StateError('tinyasr_file_new failed: $errMsg');
        }

        void drainNext() {
          while (true) {
            final resPtr = bindings.tinyasr_file_next(fileSession);
            if (resPtr == ffi.nullptr) break;
            final jsonText = resPtr.cast<Utf8>().toDartString();
            final chunkWords = parseTinyAsrWordsJson(jsonText);
            words.addAll(chunkWords);
          }
        }

        final asrReader = StreamingWavReader.openSync(req.playbackWavPath);
        const pushChunkFrames = 16000 * 10; // 10 s (~640 KB float32)
        final pcmPtr = calloc<ffi.Float>(pushChunkFrames);
        try {
          final totalFrames = asrReader.header.totalFrames;
          var pos = 0;
          var lastBucket = -1;

          while (pos < totalFrames) {
            final samples = asrReader.readMonoChunkSync(pos, pushChunkFrames);
            if (samples.isEmpty) break;
            pcmPtr.asTypedList(samples.length).setAll(0, samples);
            bindings.tinyasr_file_push(fileSession, pcmPtr, samples.length);
            drainNext();
            pos += samples.length;

            final decodedSec = bindings.tinyasr_file_position(fileSession);
            final tinyProg = bindings.tinyasr_file_progress(fileSession);
            final overallRatio = (decodedSec / safeAudioSec).clamp(0.0, 1.0);
            final pct = (overallRatio * 100.0).floor();
            final bucket = pct ~/ 5;
            if (bucket > lastBucket) {
              lastBucket = bucket;
              final clampedPct = (bucket * 5).clamp(0, 100);
              logger.log('stage_progress', fields: {
                'stage': 'asr',
                'pct': clampedPct,
                'tinyasrFileProgress': tinyProg,
                'decodedSec': decodedSec,
                'words': words.length,
                'vmRssKb': _readProcVmRssKb(),
              });
              sendProgress(
                'asr',
                overallRatio,
                'Transcribing $clampedPct% (${words.length} words)',
                vadSegments: vadSegCount,
                windowsProcessed: windowCount,
                windowsTotal: windowCount,
                wordsCount: words.length,
              );
            }
          }

          bindings.tinyasr_file_finish(fileSession);
          drainNext();
          sendProgress(
            'asr',
            1.0,
            'Transcription complete (${words.length} words)',
            vadSegments: vadSegCount,
            windowsProcessed: windowCount,
            windowsTotal: windowCount,
            wordsCount: words.length,
          );
        } finally {
          calloc.free(pcmPtr);
          asrReader.closeSync();
        }
      } finally {
        if (fileSession != ffi.nullptr) {
          bindings.tinyasr_file_free(fileSession);
        }
        if (models != ffi.nullptr) {
          bindings.tinyasr_free(models);
        }
        calloc.free(infoBuf);
        calloc.free(errBuf);
      }

      asrSw.stop();
      updatePeak();
      final asrWall = asrSw.elapsedMicroseconds / 1e6;
      stageTimings.add(
        StageTiming(
          stage: 'asr',
          wallSec: asrWall,
          rtf: asrWall / safeAudioSec,
          vmHwmKb: _readProcVmHwmKb(),
        ),
      );
      logger.log('stage_end', fields: {
        'stage': 'asr',
        'wallSec': asrWall,
        'rtf': asrWall / safeAudioSec,
        'words': words.length,
        'vmHwmKb': _readProcVmHwmKb(),
      });
    }

    // --- Attribution ---
    if (words.isNotEmpty && clustering != null && clustering.segments.isNotEmpty) {
      words = attributeWordsToSpeakers(words, clustering.segments);
    }

    totalSw.stop();
    final totalWall = req.decodeWallSec + (totalSw.elapsedMicroseconds / 1e6);
    final totalRtf = totalWall / safeAudioSec;
    updatePeak();

    send.send(<String, dynamic>{
      'type': 'done',
      'outcome': PipelineOutcome(
        stageTimings: stageTimings,
        totalWallSec: totalWall,
        totalRtf: totalRtf,
        peakVmHwmKb: peakHwmKb,
        vadSegmentCount: vadSegCount,
        windowCount: windowCount,
        unitCount: units.length,
        units: units,
        words: words,
        clustering: clustering,
      ),
    });
  } catch (err, stack) {
    totalSw.stop();
    logger.error('pipeline_failed', err: err, stackTrace: stack);
    send.send(<String, dynamic>{
      'type': 'done',
      'outcome': PipelineOutcome(
        stageTimings: stageTimings,
        totalWallSec: req.decodeWallSec + (totalSw.elapsedMicroseconds / 1e6),
        totalRtf: (req.decodeWallSec + (totalSw.elapsedMicroseconds / 1e6)) / safeAudioSec,
        peakVmHwmKb: peakHwmKb,
        vadSegmentCount: vadSegCount,
        windowCount: windowCount,
        unitCount: units.length,
        units: units,
        words: words,
        clustering: clustering,
        errorMessage: err.toString(),
        errorStack: stack.toString(),
      ),
    });
  }
}
