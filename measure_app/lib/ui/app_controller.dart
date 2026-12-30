import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../data/services/model_manager.dart';
import '../data/services/pipeline_runner.dart';
import '../data/services/platform_service.dart';
import '../data/services/run_logger.dart';
import '../data/services/run_storage.dart';
import '../data/services/wav_reader.dart';
import '../domain/asr/asr_segmentation.dart';
import '../domain/diarization/attribution.dart';
import '../domain/diarization/clustering.dart';
import '../domain/diarization/spectral_clustering.dart';
import '../domain/diarization/unit_builder.dart';
import '../domain/models/app_settings.dart';
import '../domain/models/run_models.dart';
import '../domain/models/transcript_models.dart';
import '../data/services/tinyasr_runner.dart';

const String kAppVersion = '0.4.0+4';
const String kGitCommit = String.fromEnvironment('GIT_COMMIT', defaultValue: 'dev');
const String kBuildType = kReleaseMode
    ? 'release'
    : (kProfileMode ? 'profile' : 'debug');

class AppController extends ChangeNotifier {
  AppController({PlatformService? platformService})
      : _platform = platformService ?? PlatformService();

  final PlatformService _platform;

  RunStorage? _storage;
  ModelManager? _modelManager;
  ModelPaths? _modelPaths;
  RunLogger? _appLogger;
  StreamSubscription<Map<String, dynamic>>? _eventSub;

  bool isInitialized = false;
  String? initError;
  String? modelStatusText;

  AppSettings settings = const AppSettings();
  Map<String, dynamic> deviceInfo = const {};
  List<RunResult> runs = const [];

  // Recording state
  bool isRecording = false;
  double recordingDurationSec = 0.0;
  String? activeRecordingRunId;
  Map<String, dynamic>? activeRecordingInfo;
  Timer? _recordTimer;

  // Processing state
  bool isProcessing = false;
  String? activeProcessingRunId;
  String currentStage = '';
  double currentStageProgress = 0.0;
  String progressMessage = '';
  int liveVadSegments = 0;
  int liveWindowsDone = 0;
  int liveWindowsTotal = 0;
  int liveWordsCount = 0;
  int? liveVmRssKb;
  List<String> liveLogTail = const [];
  Timer? _telemetryTimer;

  // Stage telemetry tracking for active run
  RunLogger? _activeRunLogger;
  final Stopwatch _runClock = Stopwatch();
  final List<MemorySample> _activeMemoryTimeline = [];
  int? _maxSampledVmRssKb;
  String _lastStageSeen = '';
  int? _stageStartBattery;
  String? _stageStartThermal;
  final Map<String, Map<String, dynamic>> _stageEnvMetrics = {};

  // Playback state
  String? activePlayId;

  // Pending completed run to open automatically
  RunResult? pendingOpenResult;

  RunStorage? get storage => _storage;

  Future<void> init() async {
    try {
      final filesDir = await getApplicationSupportDirectory();
      _storage = RunStorage(filesDir);
      await _storage!.ensureDirs();
      _modelManager = ModelManager(Directory(p.join(filesDir.path, 'models')));

      final appLogFile = File(p.join(filesDir.path, 'app_events.jsonl'));
      _appLogger = RunLogger(appLogFile);

      try {
        deviceInfo = await _platform.getDeviceInfo();
      } catch (e, st) {
        _appLogger!.error('get_device_info_failed', err: e, stackTrace: st);
      }

      settings = await AppSettings.load(_storage!.settingsFile);
      _appLogger!.log('app_start', fields: {
        'appVersion': kAppVersion,
        'gitCommit': kGitCommit,
        'buildType': kBuildType,
        'device': deviceInfo,
      });

      _eventSub = _platform.events.listen(_handlePlatformEvent);
      runs = await _storage!.loadAllRuns(
        appVersion: kAppVersion,
        gitCommit: kGitCommit,
        buildType: kBuildType,
      );

      final interruptedCount =
          runs.where((r) => r.status == RunStatus.interrupted).length;
      if (interruptedCount > 0) {
        _appLogger!.warn('interrupted_runs_detected', {'count': interruptedCount});
      }

      isInitialized = true;
      notifyListeners();

      // Pre-extract models lazily in the background so first run starts quickly.
      unawaited(_ensureModelsReady());
    } catch (e, st) {
      initError = e.toString();
      _appLogger?.error('app_init_failed', err: e, stackTrace: st);
      isInitialized = true;
      notifyListeners();
    }
  }

  void logGlobalError(String source, Object err, StackTrace? stackTrace) {
    _activeRunLogger?.error(source, err: err, stackTrace: stackTrace);
    _appLogger?.error(source, err: err, stackTrace: stackTrace);
  }

  Future<ModelPaths> _ensureModelsReady() async {
    if (_modelPaths != null) return _modelPaths!;
    modelStatusText = 'Preparing bundled models...';
    notifyListeners();
    try {
      _modelPaths = await _modelManager!.ensureModelsExtracted(
        onStatus: (msg) {
          modelStatusText = msg;
          notifyListeners();
        },
      );
      modelStatusText = null;
      notifyListeners();
      return _modelPaths!;
    } catch (e, st) {
      modelStatusText = 'Model extract error: $e';
      _appLogger?.error('model_extract_failed', err: e, stackTrace: st);
      notifyListeners();
      rethrow;
    }
  }

  Future<void> updateSettings(AppSettings next) async {
    settings = next;
    notifyListeners();
    if (_storage != null) {
      await next.save(_storage!.settingsFile);
    }
  }

  void _handlePlatformEvent(Map<String, dynamic> event) {
    final type = event['type'] as String?;
    if (type == 'playback_finished') {
      final finishedId = event['playId'] as String?;
      if (finishedId == activePlayId) {
        activePlayId = null;
        notifyListeners();
      }
      final err = event['error'] as String?;
      if (err != null && err.isNotEmpty) {
        _appLogger?.error('playback_error', fields: {'error': err, 'playId': finishedId});
      }
    } else if (type == 'decode_progress' && isProcessing && currentStage == 'decode') {
      final prog = (event['progress'] as num?)?.toDouble() ?? 0.0;
      currentStageProgress = prog;
      progressMessage = 'Decoding audio ${(prog * 100).round()}%';
      _activeRunLogger?.log('stage_progress', fields: {
        'stage': 'decode',
        'pct': (prog * 100).round(),
      });
      notifyListeners();
    }
  }

  Future<String?> startRecording() async {
    if (isRecording || isProcessing || _storage == null) return null;
    final perms = await _platform.requestPermissions();
    if (perms['recordAudio'] != true) {
      _appLogger?.warn('mic_permission_denied', perms);
      return 'Microphone permission denied.';
    }

    final runId = _storage!.createRunId();
    final wavFile = _storage!.recordedWavFile(runId);
    final unprocessedSupported = deviceInfo['unprocessedSupported'] as bool? ?? false;
    final requestedSource = settings.resolveAudioSource(
      unprocessedSupported: unprocessedSupported,
    );

    final logger = RunLogger(_storage!.eventsFile(runId));
    _logRunHeader(logger, runId, 'recorded');
    logger.log('recording_requested', fields: {
      'requestedSource': requestedSource,
      'settingAudioSource': settings.audioSource,
      'unprocessedSupported': unprocessedSupported,
      'stereo': settings.stereo,
    });

    try {
      await _platform.startForegroundService(
        mode: 'record',
        title: 'Recording meeting',
        text: 'Recording PCM16 WAV ($requestedSource)...',
      );
      final info = await _platform.startRecording(
        outputPath: wavFile.path,
        source: requestedSource,
        stereo: settings.stereo,
      );
      logger.log('recording_started', fields: info);
      activeRecordingRunId = runId;
      activeRecordingInfo = info;
      isRecording = true;
      recordingDurationSec = 0.0;
      _recordTimer?.cancel();
      _recordTimer = Timer.periodic(const Duration(milliseconds: 250), (_) async {
        try {
          final dur = await _platform.getRecordingDuration();
          recordingDurationSec = dur;
          notifyListeners();
        } catch (_) {
        }
      });
      notifyListeners();
      return null;
    } catch (e, st) {
      logger.error('recording_start_failed', err: e, stackTrace: st);
      logger.log('run_end', fields: {'status': 'failed', 'stage': 'record_start'});
      await _safeStopFgs();
      notifyListeners();
      return 'Failed to start recording: $e';
    }
  }

  Future<RunResult?> stopRecordingAndProcess() async {
    if (!isRecording || activeRecordingRunId == null || _storage == null) {
      return null;
    }
    _recordTimer?.cancel();
    _recordTimer = null;

    final runId = activeRecordingRunId!;
    final logger = RunLogger(_storage!.eventsFile(runId));
    isRecording = false;
    notifyListeners();

    Map<String, dynamic> stopInfo;
    try {
      stopInfo = await _platform.stopRecording();
      logger.log('recording_stopped', fields: stopInfo);
      final cs = stopInfo['channelStats'];
      if (cs is Map<Object?, Object?> && cs['duplicatedMono'] == true) {
        logger.warn('stereo_duplicated_mono', {
          'actualSource': stopInfo['actualSource'],
          'correlation': cs['correlation'],
          'identicalFraction': cs['identicalFraction'],
          'diffRms': cs['diffRms'],
          'hint': 'Try CAMCORDER source or run Probe stereo sources in Settings.',
        });
      }
    } catch (e, st) {
      logger.error('recording_stop_failed', err: e, stackTrace: st);
      logger.log('run_end', fields: {'status': 'failed', 'stage': 'record_stop'});
      await _safeStopFgs();
      activeRecordingRunId = null;
      notifyListeners();
      return null;
    }

    final wavPath = _storage!.recordedWavFile(runId).path;
    final durSec = (stopInfo['durationSec'] as num?)?.toDouble() ?? recordingDurationSec;
    final inputInfo = <String, dynamic>{
      'source': 'recorded',
      'container': 'wav',
      'codec': 'pcm_s16le',
      'sampleRate': stopInfo['sampleRate'] ?? 16000,
      'channels': stopInfo['actualChannels'] ?? 1,
      'requestedChannels': stopInfo['requestedChannels'] ?? 1,
      'requestedSource': stopInfo['requestedSource'],
      'actualSource': stopInfo['actualSource'],
      'unprocessedSupported': stopInfo['unprocessedSupported'],
      'activeMicrophones': stopInfo['activeMicrophones'],
      'channelStats': stopInfo['channelStats'],
      'fallbackNotes': stopInfo['fallbackNotes'],
      'droppedReads': stopInfo['droppedReads'],
      'durationSec': durSec,
      'fileSizeBytes': stopInfo['fileSizeBytes'] ?? 0,
    };

    activeRecordingRunId = null;
    activeRecordingInfo = null;
    recordingDurationSec = 0.0;

    return _executePipelineForRun(
      runId: runId,
      sourceType: 'recorded',
      playbackWavPath: wavPath,
      audioDurationSec: durSec,
      decodeWallSec: 0.0,
      inputInfo: inputInfo,
      logger: logger,
    );
  }

  Future<RunResult?> importAndProcess() async {
    if (isRecording || isProcessing || _storage == null) return null;
    Map<String, dynamic>? picked;
    try {
      picked = await _platform.pickAudioFile();
    } catch (e, st) {
      _appLogger?.error('pick_audio_failed', err: e, stackTrace: st);
      return null;
    }
    if (picked == null) return null;

    final uri = picked['uri'] as String? ?? '';
    final displayName = picked['displayName'] as String? ?? 'imported';
    final runId = _storage!.createRunId();
    final logger = RunLogger(_storage!.eventsFile(runId));
    _logRunHeader(logger, runId, 'imported');

    // Enter processing state immediately so ProcessingScreen displays decode progress.
    isProcessing = true;
    activeProcessingRunId = runId;
    currentStage = 'decode';
    currentStageProgress = 0.0;
    progressMessage = 'Decoding $displayName...';
    liveLogTail = logger.recentTail();
    _activeRunLogger = logger;
    notifyListeners();

    await _platform.requestPermissions(); // optional notifications permission
    await _platform.startForegroundService(
      mode: 'process',
      title: 'Processing audio',
      text: 'Decoding $displayName...',
    );

    final (resetOk, resetErr) = resetProcVmHwm();
    logger.log('clear_refs', fields: {
      'ok': resetOk,
      'scope': 'import_start',
      'error': ?resetErr,
    });

    final startTelemetry = await _safeTelemetry();
    final outWav = _storage!.decodedWavFile(runId);
    final decodeSw = Stopwatch()..start();
    logger.log('stage_start', fields: {
      'stage': 'decode',
      'displayName': displayName,
      'uri': uri,
      'batteryPct': startTelemetry['batteryPct'],
      'thermalStatus': startTelemetry['thermalStatusName'],
    });

    Map<String, dynamic> decodeInfo;
    try {
      decodeInfo = await _platform.decodeAudioToWav(
        uriOrPath: uri,
        outputPath: outWav.path,
      );
    } catch (e, st) {
      decodeSw.stop();
      logger.error('decode_failed', err: e, stackTrace: st);
      logger.log('run_end', fields: {'status': 'failed', 'stage': 'decode'});
      await _safeStopFgs();
      isProcessing = false;
      activeProcessingRunId = null;
      _activeRunLogger = null;
      runs = await _storage!.loadAllRuns(
        appVersion: kAppVersion,
        gitCommit: kGitCommit,
        buildType: kBuildType,
      );
      notifyListeners();
      return null;
    }

    decodeSw.stop();
    final decodeWall = decodeSw.elapsedMicroseconds / 1e6;
    final durSec = (decodeInfo['durationSec'] as num?)?.toDouble() ?? 0.0;
    final endDecodeTel = await _safeTelemetry();
    logger.log('stage_end', fields: {
      'stage': 'decode',
      'wallSec': decodeWall,
      'rtf': durSec > 0 ? decodeWall / durSec : 0.0,
      'vmHwmKb': endDecodeTel['vmHwmKb'],
      'batteryPct': endDecodeTel['batteryPct'],
      'thermalStatus': endDecodeTel['thermalStatusName'],
      ...decodeInfo,
    });
    _stageEnvMetrics['decode'] = {
      'batteryStartPct': startTelemetry['batteryPct'],
      'batteryEndPct': endDecodeTel['batteryPct'],
      'thermalStart': startTelemetry['thermalStatusName'],
      'thermalEnd': endDecodeTel['thermalStatusName'],
    };

    final inputInfo = <String, dynamic>{
      'source': 'imported',
      ...decodeInfo,
    };

    return _executePipelineForRun(
      runId: runId,
      sourceType: 'imported',
      playbackWavPath: outWav.path,
      audioDurationSec: durSec,
      decodeWallSec: decodeWall,
      decodeVmHwmKb: (endDecodeTel['vmHwmKb'] as num?)?.toInt(),
      hwmResetDone: true,
      hwmResetOk: resetOk,
      inputInfo: inputInfo,
      logger: logger,
    );
  }

  Future<RunResult?> _executePipelineForRun({
    required String runId,
    required String sourceType,
    required String playbackWavPath,
    required double audioDurationSec,
    required double decodeWallSec,
    required Map<String, dynamic> inputInfo,
    required RunLogger logger,
    int? decodeVmHwmKb,
    bool hwmResetDone = false,
    bool? hwmResetOk,
    String? parentRunId,
    String? audioRunId,
    List<VadSegmentRange>? cachedVadSegments,
    List<WindowEmbedding>? cachedWindows,
    List<SpeakerUnit>? cachedUnits,
    List<SpeakerSegment>? cachedSpeakerSegments,
    List<SpeakerInfo>? cachedSpeakers,
    ClusteringStats? cachedClusteringStats,
    int cachedWindowCount = 0,
    int cachedUnitCount = 0,
  }) async {
    final createdAtIso = DateTime.now().toUtc().toIso8601String();
    final runSettings = parentRunId == null
        ? settings
        : settings.copyWith(runAsr: true);
    _activeRunLogger = logger;
    _activeMemoryTimeline.clear();
    _maxSampledVmRssKb = null;
    _lastStageSeen = '';
    _stageStartBattery = null;
    _stageStartThermal = null;
    if (decodeWallSec == 0.0) {
      _stageEnvMetrics.clear();
    }

    var effectiveHwmResetOk = hwmResetOk;
    if (!hwmResetDone) {
      final (ok, err) = resetProcVmHwm();
      effectiveHwmResetOk = ok;
      logger.log('clear_refs', fields: {
        'ok': ok,
        'scope': 'run_start',
        'error': ?err,
      });
    }

    isProcessing = true;
    activeProcessingRunId = runId;
    currentStage = 'preparing';
    currentStageProgress = 0.0;
    progressMessage = 'Preparing models...';
    liveVadSegments = cachedVadSegments?.length ?? 0;
    liveWindowsDone = cachedWindowCount;
    liveWindowsTotal = cachedWindowCount;
    liveWordsCount = 0;
    liveLogTail = logger.recentTail();
    notifyListeners();

    await _platform.startForegroundService(
      mode: 'process',
      title: parentRunId == null ? 'Processing meeting' : 'Re-running ASR',
      text: 'Preparing models...',
    );

    final startTel = await _safeTelemetry();
    final startRss = (startTel['vmRssKb'] as num?)?.toInt();
    if (startRss != null) {
      _maxSampledVmRssKb = startRss;
    }
    final batteryStart = (startTel['batteryPct'] as num?)?.toInt();
    final thermalStart = startTel['thermalStatusName'] as String?;

    // Save initial "running" marker so startup recovery detects killed runs.
    final initialRun = RunResult(
      runId: runId,
      parentRunId: parentRunId,
      audioRunId: audioRunId,
      createdAtIso: createdAtIso,
      status: RunStatus.running,
      sourceType: sourceType,
      audioPath: playbackWavPath,
      playbackWavPath: playbackWavPath,
      audioDurationSec: audioDurationSec,
      appVersion: kAppVersion,
      gitCommit: kGitCommit,
      buildType: kBuildType,
      settings: runSettings,
      deviceInfo: deviceInfo,
      inputInfo: inputInfo,
      stageTimings: const [],
      totalWallSec: 0,
      totalRtf: 0,
      peakVmHwmKb: (startTel['vmHwmKb'] as num?)?.toInt(),
      maxVmRssKb: _maxSampledVmRssKb,
      hwmResetOk: effectiveHwmResetOk,
      memoryTimeline: const [],
      batteryStartPct: batteryStart,
      thermalStart: thermalStart,
    );
    await _storage!.saveRunResult(initialRun);

    logger.log('input_summary', fields: inputInfo);

    _runClock
      ..reset()
      ..start();
    _telemetryTimer?.cancel();
    _telemetryTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      final tel = await _safeTelemetry();
      final rss = (tel['vmRssKb'] as num?)?.toInt();
      final hwm = (tel['vmHwmKb'] as num?)?.toInt();
      if (rss != null) {
        liveVmRssKb = rss;
        if (_maxSampledVmRssKb == null || rss > _maxSampledVmRssKb!) {
          _maxSampledVmRssKb = rss;
        }
        final sample = MemorySample(
          elapsedSec: _runClock.elapsedMicroseconds / 1e6,
          vmRssKb: rss,
          vmHwmKb: hwm,
          stage: currentStage,
        );
        _activeMemoryTimeline.add(sample);
        logger.log('memory_sample', fields: {
          'stage': currentStage,
          'vmRssKb': rss,
          'vmHwmKb': hwm,
          'batteryPct': tel['batteryPct'],
          'thermalStatus': tel['thermalStatusName'],
          'threads': tel['threads'],
        });
        liveLogTail = RunLogger.readTailFromFile(_storage!.eventsFile(runId));
        notifyListeners();
      }
    });

    try {
      final models = await _ensureModelsReady();
      double effectiveDuration = audioDurationSec;
      if (effectiveDuration <= 0) {
        try {
          effectiveDuration = StreamingWavReader.readHeaderSync(playbackWavPath).durationSec;
        } catch (_) {
        }
      }

      final outcome = await runPipelineInIsolate(
        request: PipelineRequest(
          runId: runId,
          createdAtIso: createdAtIso,
          sourceType: sourceType,
          playbackWavPath: playbackWavPath,
          eventsLogPath: _storage!.eventsFile(runId).path,
          asrModelPath: models.asrModelPath,
          enAsrModelPath: models.enAsrModelPath,
          vadModelPath: models.vadModelPath,
          campplusModelPath: models.campplusModelPath,
          audioDurationSec: effectiveDuration,
          decodeWallSec: decodeWallSec,
          decodeVmHwmKb: decodeVmHwmKb,
          hwmResetDone: true,
          hwmResetOk: effectiveHwmResetOk,
          appVersion: kAppVersion,
          gitCommit: kGitCommit,
          buildType: kBuildType,
          settings: runSettings,
          deviceInfo: deviceInfo,
          inputInfo: inputInfo,
          batteryStartPct: batteryStart,
          thermalStart: thermalStart,
          dumpFloatOutputPath: runSettings.dumpTinyAsrInput
              ? _storage!.tinyasrFloatDumpFile(runId).path
              : null,
          cachedVadSegments: cachedVadSegments,
          cachedSpeakerSegments: cachedSpeakerSegments,
          cachedSpeakers: cachedSpeakers,
          cachedClusteringStats: cachedClusteringStats,
          cachedWindowCount: cachedWindowCount,
          cachedUnitCount: cachedUnitCount,
        ),
        onProgress: (update) {
          if (update.stage != _lastStageSeen) {
            unawaited(_recordStageTransition(update.stage));
          }
          currentStage = update.stage;
          currentStageProgress = update.progress;
          progressMessage = update.message;
          liveVadSegments = update.vadSegments;
          liveWindowsDone = update.windowsProcessed;
          liveWindowsTotal = update.windowsTotal;
          liveWordsCount = update.wordsCount;
          liveLogTail = RunLogger.readTailFromFile(_storage!.eventsFile(runId));
          unawaited(
            _platform.updateForegroundService(
              title: 'Processing: ${update.stage.toUpperCase()}',
              text: update.message,
            ),
          );
          notifyListeners();
        },
      );

      if (_lastStageSeen.isNotEmpty) {
        await _recordStageTransition('');
      }
      final endTel = await _safeTelemetry();
      final endRss = (endTel['vmRssKb'] as num?)?.toInt();
      if (endRss != null &&
          (_maxSampledVmRssKb == null || endRss > _maxSampledVmRssKb!)) {
        _maxSampledVmRssKb = endRss;
      }
      int? combinedMaxRssKb = _maxSampledVmRssKb;
      if (outcome.maxVmRssKb != null &&
          (combinedMaxRssKb == null ||
              outcome.maxVmRssKb! > combinedMaxRssKb)) {
        combinedMaxRssKb = outcome.maxVmRssKb;
      }
      final batteryEnd = (endTel['batteryPct'] as num?)?.toInt();
      final thermalEnd = endTel['thermalStatusName'] as String?;

      // Attach battery/thermal snapshots to each stage timing.
      final enrichedStages = outcome.stageTimings.map((st) {
        final env = _stageEnvMetrics[st.stage];
        return StageTiming(
          stage: st.stage,
          wallSec: st.wallSec,
          rtf: st.rtf,
          vmHwmKb: st.vmHwmKb,
          batteryStartPct: env?['batteryStartPct'] as int? ?? batteryStart,
          batteryEndPct: env?['batteryEndPct'] as int? ?? batteryEnd,
          thermalStart: env?['thermalStart'] as String? ?? thermalStart,
          thermalEnd: env?['thermalEnd'] as String? ?? thermalEnd,
        );
      }).toList();

      final windowsToSave = outcome.windowEmbeddings.isNotEmpty
          ? outcome.windowEmbeddings
          : (cachedWindows ?? const []);
      if (windowsToSave.isNotEmpty) {
        await _storage!.saveWindowsCache(runId, windowsToSave);
      }
      final unitsToSave =
          outcome.units.isNotEmpty ? outcome.units : (cachedUnits ?? const []);
      if (unitsToSave.isNotEmpty) {
        await _storage!.saveUnitsCache(runId, unitsToSave);
      }
      if (outcome.vadSegments.isNotEmpty) {
        await _storage!.saveVadSegments(runId, outcome.vadSegments);
      }
      if (outcome.words.isNotEmpty) {
        await _storage!.saveRawWords(runId, outcome.words);
      }

      final hasErr = outcome.errorMessage != null;
      final finalResult = RunResult(
        runId: runId,
        parentRunId: parentRunId,
        audioRunId: audioRunId,
        createdAtIso: createdAtIso,
        status: hasErr ? RunStatus.failed : RunStatus.completed,
        sourceType: sourceType,
        audioPath: playbackWavPath,
        playbackWavPath: playbackWavPath,
        audioDurationSec: effectiveDuration,
        appVersion: kAppVersion,
        gitCommit: kGitCommit,
        buildType: kBuildType,
        settings: runSettings,
        deviceInfo: deviceInfo,
        inputInfo: inputInfo,
        stageTimings: enrichedStages,
        totalWallSec: outcome.totalWallSec,
        totalRtf: outcome.totalRtf,
        peakVmHwmKb: outcome.peakVmHwmKb ?? (endTel['vmHwmKb'] as num?)?.toInt(),
        maxVmRssKb: combinedMaxRssKb,
        hwmResetOk: outcome.hwmResetOk ?? effectiveHwmResetOk,
        memoryTimeline: List<MemorySample>.from(_activeMemoryTimeline),
        modelMemory: outcome.modelMemory,
        batteryStartPct: batteryStart,
        batteryEndPct: batteryEnd,
        thermalStart: thermalStart,
        thermalEnd: thermalEnd,
        vadSegmentCount: outcome.vadSegmentCount,
        windowCount: outcome.windowCount,
        unitCount: outcome.unitCount,
        wordCount: outcome.words.length,
        clusteringStats: outcome.clustering?.stats,
        asrSummary: outcome.asrSummary,
        speakers: outcome.clustering?.speakers ?? const [],
        segments: outcome.clustering?.segments ?? const [],
        words: outcome.words,
        errorMessage: outcome.errorMessage,
        hasEmbeddingsCache: windowsToSave.isNotEmpty || unitsToSave.isNotEmpty,
      );

      await _storage!.saveRunResult(finalResult);
      logger.log('run_end', fields: {
        'status': finalResult.status.name,
        'parentRunId': ?parentRunId,
        'totalWallSec': finalResult.totalWallSec,
        'totalRtf': finalResult.totalRtf,
        'peakVmHwmKb': finalResult.peakVmHwmKb,
        'maxVmRssKb': finalResult.maxVmRssKb,
        'hwmResetOk': finalResult.hwmResetOk,
        'speakers': finalResult.speakers.length,
        'words': finalResult.wordCount,
        if (finalResult.asrSummary != null)
          'asrSummary': finalResult.asrSummary!.toJson()..remove('segments'),
        if (finalResult.modelMemory.isNotEmpty)
          'modelMemory': finalResult.modelMemory.map((m) => m.toJson()).toList(),
        'batteryEndPct': batteryEnd,
        'thermalEnd': thermalEnd,
        if (hasErr) 'error': outcome.errorMessage,
      });

      await _platform.notifyComplete(
        title: hasErr ? 'Processing failed' : 'Processing complete',
        text: hasErr
            ? outcome.errorMessage!
            : '${finalResult.speakers.length} speakers · ${finalResult.wordCount} words · RTF ${finalResult.totalRtf.toStringAsFixed(2)}',
        onlyIfBackground: true,
      );

      runs = await _storage!.loadAllRuns(
        appVersion: kAppVersion,
        gitCommit: kGitCommit,
        buildType: kBuildType,
      );
      pendingOpenResult = finalResult;
      return finalResult;
    } catch (e, st) {
      logger.error('run_failed_outer', err: e, stackTrace: st);
      logger.log('run_end', fields: {'status': 'failed', 'error': e.toString()});
      final failed = initialRun.copyWith(
        status: RunStatus.failed,
        errorMessage: e.toString(),
      );
      await _storage!.saveRunResult(failed);
      runs = await _storage!.loadAllRuns(
        appVersion: kAppVersion,
        gitCommit: kGitCommit,
        buildType: kBuildType,
      );
      pendingOpenResult = failed;
      return failed;
    } finally {
      _telemetryTimer?.cancel();
      _telemetryTimer = null;
      _runClock.stop();
      await _safeStopFgs();
      isProcessing = false;
      activeProcessingRunId = null;
      _activeRunLogger = null;
      notifyListeners();
    }
  }

  /// Re-transcribes the stored recording of [original] with the current ASR
  /// settings, reusing cached VAD segments and speaker diarization results,
  /// and saves the output as a new run linked to [original.runId].
  Future<RunResult?> rerunAsr(RunResult original) async {
    if (isRecording || isProcessing || _storage == null) return null;
    final audioRunId = original.effectiveAudioRunId;
    final wavPath = _storage!.resolvePlaybackWav(
      original.runId,
      audioRunId: audioRunId,
    );
    if (!File(wavPath).existsSync()) {
      throw StateError('Original recording WAV not found on disk: $wavPath');
    }

    final cachedVad = await _storage!.loadVadSegments(original.runId) ??
        await _storage!.loadVadSegments(audioRunId);
    final cachedWindows = await _storage!.loadWindowsCache(original.runId) ??
        await _storage!.loadWindowsCache(audioRunId);
    final cachedUnits = await _storage!.loadUnitsCache(original.runId) ??
        await _storage!.loadUnitsCache(audioRunId);

    final hasSpeakers = original.clusteringStats != null &&
        original.speakers.isNotEmpty &&
        original.segments.isNotEmpty;

    final newRunId = _storage!.createRunId();
    final logger = RunLogger(_storage!.eventsFile(newRunId));
    _logRunHeader(logger, newRunId, original.sourceType);
    logger.log('rerun_asr_requested', fields: {
      'parentRunId': original.runId,
      'audioRunId': audioRunId,
      'reusedVadSegments': cachedVad?.length ?? 0,
      'reusedWindows': cachedWindows?.length ?? 0,
      'reusedSpeakers': hasSpeakers ? original.speakers.length : 0,
      'englishFallback': settings.englishFallback,
      'asrBeam': settings.asrBeam,
      'asrThreads': settings.asrThreads,
    });

    final inputInfo = Map<String, dynamic>.from(original.inputInfo)
      ..['parentRunId'] = original.runId
      ..['audioRunId'] = audioRunId;

    return _executePipelineForRun(
      runId: newRunId,
      sourceType: original.sourceType,
      playbackWavPath: wavPath,
      audioDurationSec: original.audioDurationSec,
      decodeWallSec: 0.0,
      inputInfo: inputInfo,
      logger: logger,
      parentRunId: original.runId,
      audioRunId: audioRunId,
      cachedVadSegments: cachedVad,
      cachedWindows: cachedWindows,
      cachedUnits: cachedUnits,
      cachedSpeakerSegments: hasSpeakers ? original.segments : null,
      cachedSpeakers: hasSpeakers ? original.speakers : null,
      cachedClusteringStats: hasSpeakers ? original.clusteringStats : null,
      cachedWindowCount: original.windowCount,
      cachedUnitCount: original.unitCount,
    );
  }

  Future<void> _recordStageTransition(String nextStage) async {
    final tel = await _safeTelemetry();
    final bat = (tel['batteryPct'] as num?)?.toInt();
    final therm = tel['thermalStatusName'] as String?;
    if (_lastStageSeen.isNotEmpty) {
      _stageEnvMetrics[_lastStageSeen] = {
        'batteryStartPct': _stageStartBattery,
        'batteryEndPct': bat,
        'thermalStart': _stageStartThermal,
        'thermalEnd': therm,
      };
    }
    _lastStageSeen = nextStage;
    _stageStartBattery = bat;
    _stageStartThermal = therm;
  }

  void _logRunHeader(RunLogger logger, String runId, String sourceType) {
    logger.log('run_start', fields: {
      'runId': runId,
      'sourceType': sourceType,
      'appVersion': kAppVersion,
      'gitCommit': kGitCommit,
      'buildType': kBuildType,
      'device': deviceInfo,
      'settings': settings.toJson(),
    });
  }

  /// Checks whether raw VAD window embeddings exist for [run] (required for spectral re-clustering).
  bool hasWindowEmbeddingsCache(RunResult run) {
    if (_storage == null) return false;
    return _storage!.hasWindowsCache(run.runId) ||
        _storage!.hasWindowsCache(run.effectiveAudioRunId);
  }

  /// Instant re-clustering from cached embeddings on disk (spectral or legacy).
  Future<RunResult> reclusterRun(
    RunResult run, {
    String clusteringMethod = 'spectral',
    int? exactSpeakers,
    required double threshold,
    required bool centering,
    required int? maxK,
  }) async {
    if (_storage == null) return run;
    final audioRunId = run.effectiveAudioRunId;
    final rawWords = run.words.isNotEmpty
        ? run.words
        : await _storage!.loadRawWords(run.runId);

    final useSpectral = clusteringMethod != 'legacy';
    ClusteringOutput clustering;
    String effectiveMethod;

    if (useSpectral) {
      final windows = await _storage!.loadWindowsCache(run.runId) ??
          await _storage!.loadWindowsCache(audioRunId);
      if (windows != null) {
        clustering = clusterWindowsSpectral(
          windows,
          exactSpeakers: exactSpeakers,
        );
        effectiveMethod = 'spectral';
      } else {
        // Older v0.1-v0.3 runs only persisted averaged unit embeddings.
        final units = await _storage!.loadUnitsCache(run.runId) ??
            await _storage!.loadUnitsCache(audioRunId);
        if (units == null) return run;
        clustering = clusterUnits(
          units,
          threshold: threshold,
          centering: centering,
          maxK: maxK,
        );
        effectiveMethod = 'legacy';
      }
    } else {
      var units = await _storage!.loadUnitsCache(run.runId) ??
          await _storage!.loadUnitsCache(audioRunId);
      if (units == null) {
        final windows = await _storage!.loadWindowsCache(run.runId) ??
            await _storage!.loadWindowsCache(audioRunId);
        if (windows == null) return run;
        units = buildUnitsFromWindows(windows);
      }
      clustering = clusterUnits(
        units,
        threshold: threshold,
        centering: centering,
        maxK: maxK,
      );
      effectiveMethod = 'legacy';
    }

    final reattributedWords =
        rawWords.isNotEmpty && clustering.segments.isNotEmpty
            ? attributeWordsToSpeakers(rawWords, clustering.segments)
            : rawWords;

    final updatedSettings = run.settings.copyWith(
      clusteringMethod: effectiveMethod,
      exactSpeakers: exactSpeakers,
      clearExactSpeakers: exactSpeakers == null,
      clusterThreshold: threshold,
      centering: centering,
      maxK: maxK,
      clearMaxK: maxK == null,
    );
    final updated = run.copyWith(
      settings: updatedSettings,
      clusteringStats: clustering.stats,
      speakers: clustering.speakers,
      segments: clustering.segments,
      words: reattributedWords,
    );
    await _storage!.saveRunResult(updated);

    final logger = RunLogger(_storage!.eventsFile(run.runId));
    logger.log('reclustered', fields: {
      'method': clustering.stats.method,
      'exactSpeakers': clustering.stats.exactSpeakers,
      'windows': clustering.stats.totalWindows,
      'sampledWindows': clustering.stats.sampledWindows,
      'samplingStep': clustering.stats.samplingStep,
      'chosenP': clustering.stats.chosenP,
      'kmax': clustering.stats.kmax,
      'kBeforeMergeGuard': clustering.stats.kBeforeMergeGuard,
      'kAfterMergeGuard': clustering.stats.kAfterMergeGuard,
      'merges': clustering.stats.merges.map((m) => m.toJson()).toList(),
      'extraMemoryKb': clustering.stats.extraMemoryKb,
      'threshold': threshold,
      'centering': centering,
      'maxK': maxK,
      'clustersBeforeCleanup': clustering.stats.clustersBeforeCleanup,
      'clustersAfterCleanup': clustering.stats.clustersAfterCleanup,
      'clustersFinal': clustering.stats.clustersFinal,
      'capApplied': clustering.stats.capApplied,
      'forcedMerges': clustering.stats.forcedMerges,
      'wallSec': clustering.stats.wallSec,
    });

    final idx = runs.indexWhere((r) => r.runId == run.runId);
    if (idx >= 0) {
      final copy = List<RunResult>.from(runs);
      copy[idx] = updated;
      runs = copy;
    }
    notifyListeners();
    return updated;
  }

  Future<void> playRange({
    required String wavPath,
    required double startSec,
    required double endSec,
    required String playId,
  }) async {
    if (activePlayId == playId) {
      await stopPlayback();
      return;
    }
    activePlayId = playId;
    notifyListeners();
    try {
      await _platform.playWavRange(
        path: wavPath,
        startSec: startSec,
        endSec: endSec,
        playId: playId,
      );
    } catch (e, st) {
      activePlayId = null;
      _appLogger?.error('play_range_failed', err: e, stackTrace: st);
      notifyListeners();
    }
  }

  Future<void> stopPlayback() async {
    activePlayId = null;
    notifyListeners();
    try {
      await _platform.stopPlayback();
    } catch (_) {
    }
  }

  Future<void> deleteRun(String runId) async {
    if (_storage == null) return;
    await stopPlayback();
    await _storage!.deleteRun(runId);
    runs = runs.where((r) => r.runId != runId).toList();
    notifyListeners();
  }

  Future<void> exportLogsZip({required bool includeTranscript}) async {
    if (_storage == null) return;
    final logcatFile = File(p.join(_storage!.exportsDir.path, 'logcat_latest.txt'));
    try {
      await _platform.dumpLogcat(logcatFile.path);
    } catch (e, st) {
      _appLogger?.error('logcat_dump_failed', err: e, stackTrace: st);
    }
    final zipFile = await _storage!.buildExportZip(
      runs: runs,
      includeTranscript: includeTranscript,
      logcatPath: logcatFile.existsSync() ? logcatFile.path : null,
    );
    await _platform.shareFile(
      path: zipFile.path,
      mimeType: 'application/zip',
      title: 'Export measurement logs',
    );
  }

  Future<void> shareRunJson(RunResult run, {bool includeTranscript = true}) async {
    if (_storage == null) return;
    final file = File(p.join(_storage!.exportsDir.path, '${run.runId}_result.json'));
    await file.writeAsString(
      const JsonEncoder.withIndent('  ')
          .convert(run.toJson(redactTranscript: !includeTranscript)),
      flush: true,
    );
    await _platform.shareFile(
      path: file.path,
      mimeType: 'application/json',
      title: 'Share result JSON',
    );
  }

  Future<void> shareRunRttm(RunResult run) async {
    if (_storage == null) return;
    final file = _storage!.rttmFile(run.runId);
    if (!file.existsSync()) {
      await file.writeAsString(writeRttm(run.runId, run.segments), flush: true);
    }
    await _platform.shareFile(
      path: file.path,
      mimeType: 'text/plain',
      title: 'Share RTTM',
    );
  }

  Future<void> shareRecording(RunResult run) async {
    await _platform.shareFile(
      path: run.playbackWavPath,
      mimeType: 'audio/wav',
      title: 'Share meeting recording (WAV)',
    );
  }

  Future<void> shareFloatDump(RunResult run) async {
    if (_storage == null) return;
    final dumpFile = _storage!.tinyasrFloatDumpFile(run.runId);
    if (!dumpFile.existsSync()) return;
    await _platform.shareFile(
      path: dumpFile.path,
      mimeType: 'application/octet-stream',
      title: 'Share tinyasr float32 input dump (.raw)',
    );
  }

  bool hasFloatDump(String runId) {
    return _storage?.tinyasrFloatDumpFile(runId).existsSync() ?? false;
  }

  Future<List<Map<String, dynamic>>> probeStereoSources({
    int durationMs = 1500,
  }) async {
    final perms = await _platform.requestPermissions();
    if (perms['recordAudio'] != true) {
      _appLogger?.warn('stereo_probe_permission_denied', perms);
      throw StateError('Microphone permission denied.');
    }
    _appLogger?.log('stereo_probe_start', fields: {'durationMs': durationMs});
    final results = await _platform.probeStereoSources(durationMs: durationMs);
    for (final entry in results) {
      _appLogger?.log('stereo_probe_result', fields: entry);
    }
    return results;
  }

  Future<void> shareTranscriptText(String text) async {
    await _platform.shareText(text: text, title: 'Share transcript');
  }

  Future<void> copyTranscriptText(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
  }

  List<String> readRunLogTail(String runId, [int limit = 200]) {
    if (_storage == null) return const [];
    return RunLogger.readTailFromFile(_storage!.eventsFile(runId), limit);
  }

  RunResult? consumePendingOpenResult() {
    final r = pendingOpenResult;
    pendingOpenResult = null;
    return r;
  }

  Future<Map<String, dynamic>> _safeTelemetry() async {
    try {
      return await _platform.getRuntimeTelemetry();
    } catch (_) {
      return const {};
    }
  }

  Future<void> _safeStopFgs() async {
    try {
      await _platform.stopForegroundService();
    } catch (_) {
    }
  }

  @override
  void dispose() {
    _recordTimer?.cancel();
    _telemetryTimer?.cancel();
    _eventSub?.cancel();
    super.dispose();
  }
}
