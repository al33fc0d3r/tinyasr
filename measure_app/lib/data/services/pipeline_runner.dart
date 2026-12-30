import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import '../../domain/asr/asr_segmentation.dart';
import '../../domain/diarization/attribution.dart';
import '../../domain/diarization/clustering.dart';
import '../../domain/diarization/spectral_clustering.dart';
import '../../domain/diarization/unit_builder.dart';
import '../../domain/diarization/vector_math.dart';
import '../../domain/models/app_settings.dart';
import '../../domain/models/run_models.dart';
import '../../domain/models/transcript_models.dart';
import 'run_logger.dart';
import 'tinyasr_runner.dart';
import 'wav_reader.dart';

class PipelineRequest {
  const PipelineRequest({
    required this.runId,
    required this.createdAtIso,
    required this.sourceType,
    required this.playbackWavPath,
    required this.eventsLogPath,
    required this.asrModelPath,
    required this.enAsrModelPath,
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
    this.hwmResetDone = false,
    this.hwmResetOk,
    this.dumpFloatOutputPath,
    this.cachedVadSegments,
    this.cachedSpeakerSegments,
    this.cachedSpeakers,
    this.cachedClusteringStats,
    this.cachedWindowCount = 0,
    this.cachedUnitCount = 0,
  });

  final String runId;
  final String createdAtIso;
  final String sourceType;
  final String playbackWavPath;
  final String eventsLogPath;
  final String asrModelPath;
  final String enAsrModelPath;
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
  final bool hwmResetDone;
  final bool? hwmResetOk;
  final String? dumpFloatOutputPath;
  /// When provided (e.g. "Re-run ASR"), skips Silero VAD and reuses exact segments.
  final List<VadSegmentRange>? cachedVadSegments;
  /// When provided (e.g. "Re-run ASR"), skips speaker clustering and reuses cached diarization.
  final List<SpeakerSegment>? cachedSpeakerSegments;
  final List<SpeakerInfo>? cachedSpeakers;
  final ClusteringStats? cachedClusteringStats;
  final int cachedWindowCount;
  final int cachedUnitCount;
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
    this.maxVmRssKb,
    this.hwmResetOk,
    required this.vadSegmentCount,
    required this.windowCount,
    required this.unitCount,
    required this.units,
    this.windowEmbeddings = const [],
    required this.words,
    required this.clustering,
    this.vadSegments = const [],
    this.modelMemory = const [],
    this.asrSummary,
    this.errorMessage,
    this.errorStack,
  });

  final List<StageTiming> stageTimings;
  final double totalWallSec;
  final double totalRtf;
  final int? peakVmHwmKb;
  final int? maxVmRssKb;
  final bool? hwmResetOk;
  final int vadSegmentCount;
  final int windowCount;
  final int unitCount;
  final List<SpeakerUnit> units;
  final List<WindowEmbedding> windowEmbeddings;
  final List<AsrWord> words;
  final ClusteringOutput? clustering;
  final List<VadSegmentRange> vadSegments;
  final List<ModelMemoryEntry> modelMemory;
  final AsrFallbackSummary? asrSummary;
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
          peakVmHwmKb: readProcVmHwmKb(),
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

Future<void> _pipelineEntry(_IsolateArgs args) async {
  final req = args.request;
  final send = args.sendPort;
  final logger = RunLogger(File(req.eventsLogPath));
  final totalSw = Stopwatch()..start();

  var hwmResetOk = req.hwmResetOk;
  if (!req.hwmResetDone) {
    final (ok, err) = resetProcVmHwm();
    hwmResetOk = ok;
    logger.log('clear_refs', fields: {
      'ok': ok,
      'scope': 'pipeline_start',
      'error': ?err,
    });
  }

  final stageTimings = <StageTiming>[];
  final modelMemory = <ModelMemoryEntry>[];
  var peakHwmKb = req.decodeVmHwmKb ?? readProcVmHwmKb();
  int? maxVmRssKb = readProcVmRssKb();
  final wavHeader = StreamingWavReader.readHeaderSync(req.playbackWavPath);
  final sampleRate = wavHeader.sampleRate;
  final audioSec = req.audioDurationSec > 0
      ? req.audioDurationSec
      : wavHeader.durationSec;
  final safeAudioSec = audioSec > 0 ? audioSec : 0.001;

  void recordRssSample(int? rss) {
    if (rss != null && (maxVmRssKb == null || rss > maxVmRssKb!)) {
      maxVmRssKb = rss;
    }
  }

  void updatePeak() {
    recordRssSample(readProcVmRssKb());
    for (final m in modelMemory) {
      recordRssSample(m.rssBeforeKb);
      recordRssSample(m.rssAfterKb);
      recordRssSample(m.rssAfterFreeKb);
    }
    final hwm = readProcVmHwmKb();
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

  var segRanges = List<VadSegmentRange>.from(req.cachedVadSegments ?? const []);
  var vadSegCount = segRanges.length;
  var windowCount = req.cachedWindowCount;
  var windowEmbeddings = <WindowEmbedding>[];
  var units = <SpeakerUnit>[];
  ClusteringOutput? clustering = (req.cachedSpeakerSegments != null &&
          req.cachedSpeakers != null &&
          req.cachedClusteringStats != null)
      ? ClusteringOutput(
          unitSpeakers: const {},
          speakers: req.cachedSpeakers!,
          segments: req.cachedSpeakerSegments!,
          stats: req.cachedClusteringStats!,
        )
      : null;
  var unitCount = req.cachedUnitCount;
  var words = <AsrWord>[];
  AsrFallbackSummary? asrSummary;

  void recordModelFree(int memIdx) {
    if (memIdx < 0 || memIdx >= modelMemory.length) return;
    final afterFree = readProcVmRssKb();
    recordRssSample(afterFree);
    final prev = modelMemory[memIdx];
    modelMemory[memIdx] = ModelMemoryEntry(
      model: prev.model,
      rssBeforeKb: prev.rssBeforeKb,
      rssAfterKb: prev.rssAfterKb,
      deltaRssKb: prev.deltaRssKb,
      hwmAfterKb: prev.hwmAfterKb,
      loadWallSec: prev.loadWallSec,
      rssAfterFreeKb: afterFree,
    );
    logger.log('model_freed', fields: {
      'model': prev.model,
      'rssAfterFreeKb': afterFree,
    });
  }

  Future<void> runVadStage() async {
    final vadSw = Stopwatch()..start();
    logger.log('stage_start', fields: {
      'stage': 'vad',
      'threshold': req.settings.vadThreshold,
    });
    sendProgress('vad', 0.0, 'Running Silero VAD...');

    final rssBefore = readProcVmRssKb();
    final loadSw = Stopwatch()..start();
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
    loadSw.stop();
    final rssAfter = readProcVmRssKb();
    final vadMemIdx = modelMemory.length;
    final vadMem = ModelMemoryEntry(
      model: 'sherpa_vad',
      rssBeforeKb: rssBefore,
      rssAfterKb: rssAfter,
      deltaRssKb:
          (rssBefore != null && rssAfter != null) ? rssAfter - rssBefore : null,
      hwmAfterKb: readProcVmHwmKb(),
      loadWallSec: loadSw.elapsedMicroseconds / 1e6,
    );
    modelMemory.add(vadMem);
    logger.log('model_memory', fields: vadMem.toJson());

    final found = <VadSegmentRange>[];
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
            found.add(
              VadSegmentRange(
                startSample: seg.start,
                lengthSamples: seg.samples.length,
                sampleRate: sampleRate,
              ),
            );
          }
        }
        pos += samples.length;
        final pct =
            ((pos * 100.0) / (totalFrames > 0 ? totalFrames : 1)).floor();
        final bucket = pct ~/ 5;
        if (bucket > lastPctBucket) {
          lastPctBucket = bucket;
          final clampedPct = (bucket * 5).clamp(0, 100);
          logger.log('stage_progress', fields: {
            'stage': 'vad',
            'pct': clampedPct,
            'segments': found.length,
            'vmRssKb': readProcVmRssKb(),
          });
          sendProgress(
            'vad',
            clampedPct / 100.0,
            'VAD $clampedPct% (${found.length} segments)',
            vadSegments: found.length,
          );
        }
      }
      vad.flush();
      while (!vad.isEmpty()) {
        final seg = vad.front();
        vad.pop();
        if (seg.samples.isNotEmpty) {
          found.add(
            VadSegmentRange(
              startSample: seg.start,
              lengthSamples: seg.samples.length,
              sampleRate: sampleRate,
            ),
          );
        }
      }
    } finally {
      reader.closeSync();
      vad.free();
      recordModelFree(vadMemIdx);
    }

    vadSw.stop();
    segRanges = found;
    vadSegCount = segRanges.length;
    updatePeak();
    final vadWall = vadSw.elapsedMicroseconds / 1e6;
    final vadRtf = vadWall / safeAudioSec;
    stageTimings.add(
      StageTiming(
        stage: 'vad',
        wallSec: vadWall,
        rtf: vadRtf,
        vmHwmKb: readProcVmHwmKb(),
      ),
    );
    logger.log('stage_end', fields: {
      'stage': 'vad',
      'wallSec': vadWall,
      'rtf': vadRtf,
      'segments': vadSegCount,
      'vmRssKb': readProcVmRssKb(),
      'vmHwmKb': readProcVmHwmKb(),
    });
  }

  try {
    final needVad = (req.settings.runSpeakers && req.cachedSpeakerSegments == null) ||
        (req.settings.runAsr &&
            req.settings.englishFallback != 'off' &&
            segRanges.isEmpty);

    if (needVad) {
      sherpa.initBindings();
      await runVadStage();
    } else if (segRanges.isNotEmpty) {
      logger.log('vad_reused_from_cache', fields: {'segments': segRanges.length});
    }

    // Stage 2 + 3: Speaker embeddings & clustering (unless disabled or reused from cache).
    if (req.settings.runSpeakers && req.cachedSpeakerSegments == null) {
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

      windowEmbeddings = <WindowEmbedding>[];
      if (allWindows.isNotEmpty) {
        final rssBefore = readProcVmRssKb();
        recordRssSample(rssBefore);
        final loadSw = Stopwatch()..start();
        final extractor = sherpa.SpeakerEmbeddingExtractor(
          config: sherpa.SpeakerEmbeddingExtractorConfig(
            model: req.campplusModelPath,
            numThreads: 2,
            debug: false,
          ),
        );
        loadSw.stop();
        final rssAfter = readProcVmRssKb();
        recordRssSample(rssAfter);
        final camMemIdx = modelMemory.length;
        final camMem = ModelMemoryEntry(
          model: 'campplus',
          rssBeforeKb: rssBefore,
          rssAfterKb: rssAfter,
          deltaRssKb: (rssBefore != null && rssAfter != null)
              ? rssAfter - rssBefore
              : null,
          hwmAfterKb: readProcVmHwmKb(),
          loadWallSec: loadSw.elapsedMicroseconds / 1e6,
        );
        modelMemory.add(camMem);
        logger.log('model_memory', fields: camMem.toJson());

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
              final curRss = readProcVmRssKb();
              recordRssSample(curRss);
              logger.log('stage_progress', fields: {
                'stage': 'embeddings',
                'pct': clampedPct,
                'windowsDone': i + 1,
                'windowsTotal': allWindows.length,
                'vmRssKb': curRss,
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
          recordModelFree(camMemIdx);
        }
      }

      final useSpectral = req.settings.clusteringMethod != 'legacy';
      if (!useSpectral) {
        units = buildUnitsFromWindows(windowEmbeddings);
        unitCount = units.length;
      } else {
        units = <SpeakerUnit>[];
        unitCount = 0;
      }
      embSw.stop();
      updatePeak();
      final embWall = embSw.elapsedMicroseconds / 1e6;
      final embRtf = embWall / safeAudioSec;
      stageTimings.add(
        StageTiming(
          stage: 'embeddings',
          wallSec: embWall,
          rtf: embRtf,
          vmHwmKb: readProcVmHwmKb(),
        ),
      );
      logger.log('stage_end', fields: {
        'stage': 'embeddings',
        'wallSec': embWall,
        'rtf': embRtf,
        'windows': windowEmbeddings.length,
        'units': units.length,
        'vmRssKb': readProcVmRssKb(),
        'vmHwmKb': readProcVmHwmKb(),
      });

      // --- Stage 3: Clustering ---
      final clSw = Stopwatch()..start();
      logger.log('stage_start', fields: {
        'stage': 'clustering',
        'method': useSpectral ? 'spectral' : 'legacy',
        'windows': windowEmbeddings.length,
        'units': units.length,
        'exactSpeakers': req.settings.exactSpeakers,
        'threshold': req.settings.clusterThreshold,
        'centering': req.settings.centering,
        'maxK': req.settings.maxK,
      });
      sendProgress(
        'clustering',
        0.5,
        useSpectral
            ? 'Clustering ${windowEmbeddings.length} windows (spectral)...'
            : 'Clustering ${units.length} speech units (legacy)...',
        vadSegments: vadSegCount,
        windowsProcessed: windowCount,
        windowsTotal: windowCount,
      );

      if (useSpectral) {
        clustering = clusterWindowsSpectral(
          windowEmbeddings,
          exactSpeakers: req.settings.exactSpeakers,
        );
      } else {
        clustering = clusterUnits(
          units,
          threshold: req.settings.clusterThreshold,
          centering: req.settings.centering,
          maxK: req.settings.maxK,
        );
      }
      clSw.stop();
      updatePeak();
      final clWall = clSw.elapsedMicroseconds / 1e6;
      stageTimings.add(
        StageTiming(
          stage: 'clustering',
          wallSec: clWall,
          rtf: clWall / safeAudioSec,
          vmHwmKb: readProcVmHwmKb(),
        ),
      );
      logger.log('stage_end', fields: {
        'stage': 'clustering',
        'method': clustering.stats.method,
        'wallSec': clWall,
        'rtf': clWall / safeAudioSec,
        'windows': clustering.stats.totalWindows,
        'sampledWindows': clustering.stats.sampledWindows,
        'samplingStep': clustering.stats.samplingStep,
        'chosenP': clustering.stats.chosenP,
        'kmax': clustering.stats.kmax,
        'kBeforeMergeGuard': clustering.stats.kBeforeMergeGuard,
        'kAfterMergeGuard': clustering.stats.kAfterMergeGuard,
        'merges': clustering.stats.merges.map((m) => m.toJson()).toList(),
        'exactSpeakers': clustering.stats.exactSpeakers,
        'extraMemoryKb': clustering.stats.extraMemoryKb,
        'clustersBeforeCleanup': clustering.stats.clustersBeforeCleanup,
        'clustersAfterCleanup': clustering.stats.clustersAfterCleanup,
        'clustersFinal': clustering.stats.clustersFinal,
        'capApplied': clustering.stats.capApplied,
        'forcedMerges': clustering.stats.forcedMerges,
        'vmRssKb': readProcVmRssKb(),
        'vmHwmKb': readProcVmHwmKb(),
      });
    } else if (clustering != null) {
      logger.log('speakers_reused_from_cache', fields: {
        'speakers': clustering.speakers.length,
        'segments': clustering.segments.length,
      });
    }

    // --- Stage 4: ASR via tinyasr ---
    if (req.settings.runAsr) {
      final asrSw = Stopwatch()..start();
      final fallbackMode = req.settings.englishFallback;
      logger.log('stage_start', fields: {
        'stage': 'asr',
        'lang': fallbackMode == 'off' ? 'ml' : 'ml+en',
        'englishFallback': fallbackMode,
        'minWordsPerSec': req.settings.fallbackMinWordsPerSec,
        'minWordRatio': req.settings.fallbackMinWordRatio,
        'beam': req.settings.asrBeam,
        'requestedThreads': req.settings.asrThreads,
        'kernelOverride': req.settings.tinyAsrKernel,
        'dumpTinyAsrInput': req.dumpFloatOutputPath != null,
        'vadSegmentsAvailable': segRanges.length,
      });
      sendProgress(
        'asr',
        0.0,
        fallbackMode == 'off'
            ? 'Loading tinyasr ML model...'
            : 'Loading tinyasr ML model (EN lazy)...',
        vadSegments: vadSegCount,
        windowsProcessed: windowCount,
        windowsTotal: windowCount,
      );

      TinyAsrRunResult asrRes;
      if (fallbackMode == 'off') {
        asrRes = transcribeWavWithTinyAsr(
          libraryPath: 'libtinyasr_ffi.so',
          asrModelPath: req.asrModelPath,
          vadModelPath: req.vadModelPath,
          wavPath: req.playbackWavPath,
          lang: 'ml',
          beam: req.settings.asrBeam,
          requestedThreads: req.settings.asrThreads,
          pinBigCores: true,
          kernelOverride: req.settings.tinyAsrKernel,
          dumpFloatOutputPath: req.dumpFloatOutputPath,
          logger: logger,
          onProgress: ({
            required overallRatio,
            required wordsCount,
            required decodedSec,
            required tinyProg,
          }) {
            final pct = (overallRatio * 100.0).round().clamp(0, 100);
            sendProgress(
              'asr',
              overallRatio,
              'Transcribing $pct% ($wordsCount words)',
              vadSegments: vadSegCount,
              windowsProcessed: windowCount,
              windowsTotal: windowCount,
              wordsCount: wordsCount,
            );
          },
        );
      } else {
        final asrSegments = buildAsrSegments(
          segRanges,
          audioDurationSec: wavHeader.durationSec,
        );
        logger.log('asr_segments_prepared', fields: {
          'rawVadSegments': segRanges.length,
          'asrSegments': asrSegments.length,
          'mode': fallbackMode,
        });
        asrRes = transcribeSegmentsWithTinyAsr(
          libraryPath: 'libtinyasr_ffi.so',
          mlAsrModelPath: req.asrModelPath,
          enAsrModelPath: req.enAsrModelPath,
          vadModelPath: req.vadModelPath,
          wavPath: req.playbackWavPath,
          segments: asrSegments,
          fallbackMode: fallbackMode,
          minWordsPerSec: req.settings.fallbackMinWordsPerSec,
          minWordRatio: req.settings.fallbackMinWordRatio,
          beam: req.settings.asrBeam,
          requestedThreads: req.settings.asrThreads,
          pinBigCores: true,
          kernelOverride: req.settings.tinyAsrKernel,
          dumpFloatOutputPath: req.dumpFloatOutputPath,
          logger: logger,
          onProgress: ({
            required overallRatio,
            required wordsCount,
            required decodedSec,
            required tinyProg,
          }) {
            final pct = (overallRatio * 100.0).round().clamp(0, 100);
            sendProgress(
              'asr',
              overallRatio,
              'Transcribing segments $pct% ($wordsCount words)',
              vadSegments: vadSegCount,
              windowsProcessed: windowCount,
              windowsTotal: windowCount,
              wordsCount: wordsCount,
            );
          },
        );
      }

      for (final m in asrRes.modelMemory) {
        recordRssSample(m.rssBeforeKb);
        recordRssSample(m.rssAfterKb);
        recordRssSample(m.rssAfterFreeKb);
      }
      modelMemory.addAll(asrRes.modelMemory);
      asrSummary = asrRes.asrSummary;
      words = asrRes.words;
      sendProgress(
        'asr',
        1.0,
        'Transcription complete (${words.length} words)',
        vadSegments: vadSegCount,
        windowsProcessed: windowCount,
        windowsTotal: windowCount,
        wordsCount: words.length,
      );

      asrSw.stop();
      updatePeak();
      final asrWall = asrSw.elapsedMicroseconds / 1e6;
      stageTimings.add(
        StageTiming(
          stage: 'asr',
          wallSec: asrWall,
          rtf: asrWall / safeAudioSec,
          vmHwmKb: readProcVmHwmKb(),
        ),
      );
      logger.log('stage_end', fields: {
        'stage': 'asr',
        'wallSec': asrWall,
        'rtf': asrWall / safeAudioSec,
        'words': words.length,
        'englishFallback': fallbackMode,
        if (asrSummary != null) ...{
          'enModelLoaded': asrSummary.enModelLoaded,
          'segmentCount': asrSummary.segmentCount,
          'segmentsKeptMl': asrSummary.segmentsKeptMl,
          'segmentsKeptEn': asrSummary.segmentsKeptEn,
          'segmentsFallbackRan': asrSummary.segmentsFallbackRan,
          'extraAsrWallSec':
              double.parse(asrSummary.extraAsrWallSec.toStringAsFixed(4)),
        },
        'finalPositionSec': asrRes.finalPositionSec,
        'nextNonNullCount': asrRes.nextNonNullCount,
        'nextEmptyArrayCount': asrRes.nextEmptyArrayCount,
        'vmRssKb': readProcVmRssKb(),
        'vmHwmKb': readProcVmHwmKb(),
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
        maxVmRssKb: maxVmRssKb,
        hwmResetOk: hwmResetOk,
        vadSegmentCount: vadSegCount,
        windowCount: windowCount,
        unitCount: unitCount,
        units: units,
        windowEmbeddings: windowEmbeddings,
        words: words,
        clustering: clustering,
        vadSegments: segRanges,
        modelMemory: modelMemory,
        asrSummary: asrSummary,
      ),
    });
  } catch (err, stack) {
    totalSw.stop();
    updatePeak();
    logger.error('pipeline_failed', err: err, stackTrace: stack);
    send.send(<String, dynamic>{
      'type': 'done',
      'outcome': PipelineOutcome(
        stageTimings: stageTimings,
        totalWallSec: req.decodeWallSec + (totalSw.elapsedMicroseconds / 1e6),
        totalRtf: (req.decodeWallSec + (totalSw.elapsedMicroseconds / 1e6)) / safeAudioSec,
        peakVmHwmKb: peakHwmKb,
        maxVmRssKb: maxVmRssKb,
        hwmResetOk: hwmResetOk,
        vadSegmentCount: vadSegCount,
        windowCount: windowCount,
        unitCount: unitCount,
        units: units,
        windowEmbeddings: windowEmbeddings,
        words: words,
        clustering: clustering,
        vadSegments: segRanges,
        modelMemory: modelMemory,
        asrSummary: asrSummary,
        errorMessage: err.toString(),
        errorStack: stack.toString(),
      ),
    });
  }
}
