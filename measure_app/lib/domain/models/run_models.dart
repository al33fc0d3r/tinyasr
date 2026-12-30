import 'app_settings.dart';
import 'transcript_models.dart';

enum RunStatus { running, completed, failed, interrupted }

class StageTiming {
  const StageTiming({
    required this.stage,
    required this.wallSec,
    required this.rtf,
    this.vmHwmKb,
    this.batteryStartPct,
    this.batteryEndPct,
    this.thermalStart,
    this.thermalEnd,
  });

  final String stage;
  final double wallSec;
  final double rtf;
  final int? vmHwmKb;
  final int? batteryStartPct;
  final int? batteryEndPct;
  final String? thermalStart;
  final String? thermalEnd;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'stage': stage,
        'wallSec': double.parse(wallSec.toStringAsFixed(4)),
        'rtf': double.parse(rtf.toStringAsFixed(4)),
        if (vmHwmKb != null) 'vmHwmKb': vmHwmKb,
        if (batteryStartPct != null) 'batteryStartPct': batteryStartPct,
        if (batteryEndPct != null) 'batteryEndPct': batteryEndPct,
        if (thermalStart != null) 'thermalStart': thermalStart,
        if (thermalEnd != null) 'thermalEnd': thermalEnd,
      };

  factory StageTiming.fromJson(Map<String, dynamic> json) => StageTiming(
        stage: json['stage'] as String,
        wallSec: (json['wallSec'] as num).toDouble(),
        rtf: (json['rtf'] as num).toDouble(),
        vmHwmKb: (json['vmHwmKb'] as num?)?.toInt(),
        batteryStartPct: (json['batteryStartPct'] as num?)?.toInt(),
        batteryEndPct: (json['batteryEndPct'] as num?)?.toInt(),
        thermalStart: json['thermalStart'] as String?,
        thermalEnd: json['thermalEnd'] as String?,
      );
}

class MemorySample {
  const MemorySample({
    required this.elapsedSec,
    required this.vmRssKb,
    this.vmHwmKb,
    this.stage,
  });

  final double elapsedSec;
  final int vmRssKb;
  final int? vmHwmKb;
  final String? stage;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'elapsedSec': double.parse(elapsedSec.toStringAsFixed(2)),
        'vmRssKb': vmRssKb,
        if (vmHwmKb != null) 'vmHwmKb': vmHwmKb,
        if (stage != null) 'stage': stage,
      };

  factory MemorySample.fromJson(Map<String, dynamic> json) => MemorySample(
        elapsedSec: (json['elapsedSec'] as num).toDouble(),
        vmRssKb: (json['vmRssKb'] as num).toInt(),
        vmHwmKb: (json['vmHwmKb'] as num?)?.toInt(),
        stage: json['stage'] as String?,
      );
}

class ClusterMergeRecord {
  const ClusterMergeRecord({
    required this.clusterA,
    required this.clusterB,
    required this.similarity,
  });

  final int clusterA;
  final int clusterB;
  final double similarity;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'a': clusterA,
        'b': clusterB,
        'similarity': double.parse(similarity.toStringAsFixed(4)),
      };

  factory ClusterMergeRecord.fromJson(Map<String, dynamic> json) =>
      ClusterMergeRecord(
        clusterA: (json['a'] as num?)?.toInt() ?? 0,
        clusterB: (json['b'] as num?)?.toInt() ?? 0,
        similarity: (json['similarity'] as num?)?.toDouble() ?? 0.0,
      );
}

class ClusteringStats {
  const ClusteringStats({
    this.method = 'legacy',
    required this.threshold,
    required this.centering,
    required this.maxK,
    this.exactSpeakers,
    required this.totalUnits,
    required this.bigUnits,
    required this.smallUnits,
    required this.subClustersBeforeGlobalMerge,
    required this.clustersBeforeCleanup,
    required this.clustersAfterCleanup,
    required this.clustersFinal,
    required this.capApplied,
    required this.forcedMerges,
    required this.wallSec,
    this.totalWindows = 0,
    this.sampledWindows = 0,
    this.samplingStep = 1,
    this.chosenP,
    this.kmax,
    this.kBeforeMergeGuard,
    this.kAfterMergeGuard,
    this.merges = const [],
    this.extraMemoryKb,
  });

  final String method;
  final double threshold;
  final bool centering;
  final int? maxK;
  final int? exactSpeakers;
  final int totalUnits;
  final int bigUnits;
  final int smallUnits;
  final int subClustersBeforeGlobalMerge;
  final int clustersBeforeCleanup;
  final int clustersAfterCleanup;
  final int clustersFinal;
  final bool capApplied;
  final int forcedMerges;
  final double wallSec;
  final int totalWindows;
  final int sampledWindows;
  final int samplingStep;
  final int? chosenP;
  final int? kmax;
  final int? kBeforeMergeGuard;
  final int? kAfterMergeGuard;
  final List<ClusterMergeRecord> merges;
  final int? extraMemoryKb;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'method': method,
        'threshold': threshold,
        'centering': centering,
        'maxK': maxK,
        if (exactSpeakers != null) 'exactSpeakers': exactSpeakers,
        'totalUnits': totalUnits,
        'bigUnits': bigUnits,
        'smallUnits': smallUnits,
        'subClustersBeforeGlobalMerge': subClustersBeforeGlobalMerge,
        'clustersBeforeCleanup': clustersBeforeCleanup,
        'clustersAfterCleanup': clustersAfterCleanup,
        'clustersFinal': clustersFinal,
        'capApplied': capApplied,
        'forcedMerges': forcedMerges,
        'wallSec': double.parse(wallSec.toStringAsFixed(4)),
        if (totalWindows > 0) 'totalWindows': totalWindows,
        if (sampledWindows > 0) 'sampledWindows': sampledWindows,
        if (totalWindows > 0) 'samplingStep': samplingStep,
        if (chosenP != null) 'chosenP': chosenP,
        if (kmax != null) 'kmax': kmax,
        if (kBeforeMergeGuard != null) 'kBeforeMergeGuard': kBeforeMergeGuard,
        if (kAfterMergeGuard != null) 'kAfterMergeGuard': kAfterMergeGuard,
        if (merges.isNotEmpty)
          'merges': merges.map((m) => m.toJson()).toList(),
        if (extraMemoryKb != null) 'extraMemoryKb': extraMemoryKb,
      };

  factory ClusteringStats.fromJson(Map<String, dynamic> json) =>
      ClusteringStats(
        method: json['method'] as String? ?? 'legacy',
        threshold: (json['threshold'] as num?)?.toDouble() ?? 0.35,
        centering: json['centering'] as bool? ?? false,
        maxK: (json['maxK'] as num?)?.toInt(),
        exactSpeakers: (json['exactSpeakers'] as num?)?.toInt(),
        totalUnits: (json['totalUnits'] as num?)?.toInt() ?? 0,
        bigUnits: (json['bigUnits'] as num?)?.toInt() ?? 0,
        smallUnits: (json['smallUnits'] as num?)?.toInt() ?? 0,
        subClustersBeforeGlobalMerge:
            (json['subClustersBeforeGlobalMerge'] as num?)?.toInt() ?? 0,
        clustersBeforeCleanup:
            (json['clustersBeforeCleanup'] as num?)?.toInt() ?? 0,
        clustersAfterCleanup:
            (json['clustersAfterCleanup'] as num?)?.toInt() ?? 0,
        clustersFinal: (json['clustersFinal'] as num?)?.toInt() ?? 0,
        capApplied: json['capApplied'] as bool? ?? false,
        forcedMerges: (json['forcedMerges'] as num?)?.toInt() ?? 0,
        wallSec: (json['wallSec'] as num?)?.toDouble() ?? 0.0,
        totalWindows: (json['totalWindows'] as num?)?.toInt() ?? 0,
        sampledWindows: (json['sampledWindows'] as num?)?.toInt() ?? 0,
        samplingStep: (json['samplingStep'] as num?)?.toInt() ?? 1,
        chosenP: (json['chosenP'] as num?)?.toInt(),
        kmax: (json['kmax'] as num?)?.toInt(),
        kBeforeMergeGuard: (json['kBeforeMergeGuard'] as num?)?.toInt(),
        kAfterMergeGuard: (json['kAfterMergeGuard'] as num?)?.toInt(),
        merges: (json['merges'] as List<dynamic>? ?? const [])
            .map((e) => ClusterMergeRecord.fromJson(e as Map<String, dynamic>))
            .toList(),
        extraMemoryKb: (json['extraMemoryKb'] as num?)?.toInt(),
      );
}

class ModelMemoryEntry {
  const ModelMemoryEntry({
    required this.model,
    required this.rssBeforeKb,
    required this.rssAfterKb,
    required this.deltaRssKb,
    this.hwmAfterKb,
    this.loadWallSec,
    this.rssAfterFreeKb,
  });

  final String model;
  final int? rssBeforeKb;
  final int? rssAfterKb;
  final int? deltaRssKb;
  final int? hwmAfterKb;
  final double? loadWallSec;
  final int? rssAfterFreeKb;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'model': model,
        if (rssBeforeKb != null) 'rssBeforeKb': rssBeforeKb,
        if (rssAfterKb != null) 'rssAfterKb': rssAfterKb,
        if (deltaRssKb != null) 'deltaRssKb': deltaRssKb,
        if (hwmAfterKb != null) 'hwmAfterKb': hwmAfterKb,
        if (loadWallSec != null)
          'loadWallSec': double.parse(loadWallSec!.toStringAsFixed(4)),
        if (rssAfterFreeKb != null) 'rssAfterFreeKb': rssAfterFreeKb,
      };

  factory ModelMemoryEntry.fromJson(Map<String, dynamic> json) =>
      ModelMemoryEntry(
        model: json['model'] as String? ?? 'unknown',
        rssBeforeKb: (json['rssBeforeKb'] as num?)?.toInt(),
        rssAfterKb: (json['rssAfterKb'] as num?)?.toInt(),
        deltaRssKb: (json['deltaRssKb'] as num?)?.toInt(),
        hwmAfterKb: (json['hwmAfterKb'] as num?)?.toInt(),
        loadWallSec: (json['loadWallSec'] as num?)?.toDouble(),
        rssAfterFreeKb: (json['rssAfterFreeKb'] as num?)?.toInt(),
      );
}

class AsrSegmentLog {
  const AsrSegmentLog({
    required this.index,
    required this.start,
    required this.end,
    required this.duration,
    required this.paddedStart,
    required this.paddedEnd,
    required this.mlWords,
    required this.mlWallSec,
    required this.enRan,
    this.enWords,
    this.enWallSec,
    required this.choice,
    required this.reason,
    required this.wordsKept,
  });

  final int index;
  final double start;
  final double end;
  final double duration;
  final double paddedStart;
  final double paddedEnd;
  final int mlWords;
  final double mlWallSec;
  final bool enRan;
  final int? enWords;
  final double? enWallSec;
  final String choice;
  final String reason;
  final int wordsKept;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'index': index,
        'start': double.parse(start.toStringAsFixed(3)),
        'end': double.parse(end.toStringAsFixed(3)),
        'duration': double.parse(duration.toStringAsFixed(3)),
        'paddedStart': double.parse(paddedStart.toStringAsFixed(3)),
        'paddedEnd': double.parse(paddedEnd.toStringAsFixed(3)),
        'mlWords': mlWords,
        'mlWallSec': double.parse(mlWallSec.toStringAsFixed(4)),
        'enRan': enRan,
        if (enWords != null) 'enWords': enWords,
        if (enWallSec != null)
          'enWallSec': double.parse(enWallSec!.toStringAsFixed(4)),
        'choice': choice,
        'reason': reason,
        'wordsKept': wordsKept,
      };

  factory AsrSegmentLog.fromJson(Map<String, dynamic> json) => AsrSegmentLog(
        index: (json['index'] as num?)?.toInt() ?? 0,
        start: (json['start'] as num?)?.toDouble() ?? 0.0,
        end: (json['end'] as num?)?.toDouble() ?? 0.0,
        duration: (json['duration'] as num?)?.toDouble() ?? 0.0,
        paddedStart: (json['paddedStart'] as num?)?.toDouble() ??
            (json['start'] as num?)?.toDouble() ??
            0.0,
        paddedEnd: (json['paddedEnd'] as num?)?.toDouble() ??
            (json['end'] as num?)?.toDouble() ??
            0.0,
        mlWords: (json['mlWords'] as num?)?.toInt() ?? 0,
        mlWallSec: (json['mlWallSec'] as num?)?.toDouble() ?? 0.0,
        enRan: json['enRan'] as bool? ?? false,
        enWords: (json['enWords'] as num?)?.toInt(),
        enWallSec: (json['enWallSec'] as num?)?.toDouble(),
        choice: json['choice'] as String? ?? 'ml',
        reason: json['reason'] as String? ?? 'ml_ok',
        wordsKept: (json['wordsKept'] as num?)?.toInt() ?? 0,
      );
}

class AsrFallbackSummary {
  const AsrFallbackSummary({
    required this.setting,
    required this.minWordsPerSec,
    required this.minWordRatio,
    required this.segmentCount,
    required this.segmentsKeptMl,
    required this.segmentsKeptEn,
    required this.segmentsFallbackRan,
    required this.extraAsrWallSec,
    this.enModelLoaded = false,
    this.segments = const [],
  });

  final String setting;
  final double minWordsPerSec;
  final double minWordRatio;
  final int segmentCount;
  final int segmentsKeptMl;
  final int segmentsKeptEn;
  final int segmentsFallbackRan;
  final double extraAsrWallSec;
  final bool enModelLoaded;
  final List<AsrSegmentLog> segments;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'englishFallbackSetting': setting,
        'minWordsPerSec': minWordsPerSec,
        'minWordRatio': minWordRatio,
        'segmentCount': segmentCount,
        'segmentsKeptMl': segmentsKeptMl,
        'segmentsKeptEn': segmentsKeptEn,
        'segmentsFallbackRan': segmentsFallbackRan,
        'extraAsrWallSec': double.parse(extraAsrWallSec.toStringAsFixed(4)),
        'enModelLoaded': enModelLoaded,
        'segments': segments.map((s) => s.toJson()).toList(),
      };

  factory AsrFallbackSummary.fromJson(Map<String, dynamic> json) =>
      AsrFallbackSummary(
        setting: json['englishFallbackSetting'] as String? ?? 'auto',
        minWordsPerSec: (json['minWordsPerSec'] as num?)?.toDouble() ?? 0.7,
        minWordRatio: (json['minWordRatio'] as num?)?.toDouble() ?? 1.5,
        segmentCount: (json['segmentCount'] as num?)?.toInt() ?? 0,
        segmentsKeptMl: (json['segmentsKeptMl'] as num?)?.toInt() ?? 0,
        segmentsKeptEn: (json['segmentsKeptEn'] as num?)?.toInt() ?? 0,
        segmentsFallbackRan:
            (json['segmentsFallbackRan'] as num?)?.toInt() ?? 0,
        extraAsrWallSec: (json['extraAsrWallSec'] as num?)?.toDouble() ?? 0.0,
        enModelLoaded: json['enModelLoaded'] as bool? ?? false,
        segments: (json['segments'] as List<dynamic>? ?? const [])
            .map((e) => AsrSegmentLog.fromJson(e as Map<String, dynamic>))
            .toList(),
      );
}

class RunResult {
  const RunResult({
    required this.runId,
    required this.createdAtIso,
    required this.status,
    required this.sourceType, // recorded | imported
    required this.audioPath,
    required this.playbackWavPath,
    required this.audioDurationSec,
    required this.appVersion,
    required this.gitCommit,
    required this.buildType,
    required this.settings,
    required this.deviceInfo,
    required this.inputInfo,
    required this.stageTimings,
    required this.totalWallSec,
    required this.totalRtf,
    required this.peakVmHwmKb,
    this.maxVmRssKb,
    this.hwmResetOk,
    required this.memoryTimeline,
    this.modelMemory = const [],
    this.batteryStartPct,
    this.batteryEndPct,
    this.thermalStart,
    this.thermalEnd,
    this.vadSegmentCount = 0,
    this.windowCount = 0,
    this.unitCount = 0,
    this.wordCount = 0,
    this.clusteringStats,
    this.asrSummary,
    this.speakers = const [],
    this.segments = const [],
    this.words = const [],
    this.errorMessage,
    this.hasEmbeddingsCache = false,
    this.parentRunId,
    this.audioRunId,
  });

  final String runId;
  final String createdAtIso;
  final RunStatus status;
  final String sourceType;
  final String audioPath;
  final String playbackWavPath;
  final double audioDurationSec;
  final String appVersion;
  final String gitCommit;
  final String buildType;
  final AppSettings settings;
  final Map<String, dynamic> deviceInfo;
  final Map<String, dynamic> inputInfo;
  final List<StageTiming> stageTimings;
  final double totalWallSec;
  final double totalRtf;
  final int? peakVmHwmKb;
  final int? maxVmRssKb;
  final bool? hwmResetOk;
  final List<MemorySample> memoryTimeline;
  final List<ModelMemoryEntry> modelMemory;
  final int? batteryStartPct;
  final int? batteryEndPct;
  final String? thermalStart;
  final String? thermalEnd;
  final int vadSegmentCount;
  final int windowCount;
  final int unitCount;
  final int wordCount;
  final ClusteringStats? clusteringStats;
  final AsrFallbackSummary? asrSummary;
  final List<SpeakerInfo> speakers;
  final List<SpeakerSegment> segments;
  final List<AsrWord> words;
  final String? errorMessage;
  final bool hasEmbeddingsCache;
  /// Immediate parent run ID when created via "Re-run ASR".
  final String? parentRunId;
  /// Run ID whose directory stores the original WAV audio (defaults to [runId]).
  final String? audioRunId;

  String get effectiveAudioRunId => audioRunId ?? runId;

  RunResult copyWith({
    RunStatus? status,
    AppSettings? settings,
    ClusteringStats? clusteringStats,
    AsrFallbackSummary? asrSummary,
    List<SpeakerInfo>? speakers,
    List<SpeakerSegment>? segments,
    List<AsrWord>? words,
    String? errorMessage,
    bool? hasEmbeddingsCache,
    String? parentRunId,
    String? audioRunId,
  }) =>
      RunResult(
        runId: runId,
        createdAtIso: createdAtIso,
        status: status ?? this.status,
        sourceType: sourceType,
        audioPath: audioPath,
        playbackWavPath: playbackWavPath,
        audioDurationSec: audioDurationSec,
        appVersion: appVersion,
        gitCommit: gitCommit,
        buildType: buildType,
        settings: settings ?? this.settings,
        deviceInfo: deviceInfo,
        inputInfo: inputInfo,
        stageTimings: stageTimings,
        totalWallSec: totalWallSec,
        totalRtf: totalRtf,
        peakVmHwmKb: peakVmHwmKb,
        maxVmRssKb: maxVmRssKb,
        hwmResetOk: hwmResetOk,
        memoryTimeline: memoryTimeline,
        modelMemory: modelMemory,
        batteryStartPct: batteryStartPct,
        batteryEndPct: batteryEndPct,
        thermalStart: thermalStart,
        thermalEnd: thermalEnd,
        vadSegmentCount: vadSegmentCount,
        windowCount: windowCount,
        unitCount: unitCount,
        wordCount: wordCount,
        clusteringStats: clusteringStats ?? this.clusteringStats,
        asrSummary: asrSummary ?? this.asrSummary,
        speakers: speakers ?? this.speakers,
        segments: segments ?? this.segments,
        words: words ?? this.words,
        errorMessage: errorMessage ?? this.errorMessage,
        hasEmbeddingsCache: hasEmbeddingsCache ?? this.hasEmbeddingsCache,
        parentRunId: parentRunId ?? this.parentRunId,
        audioRunId: audioRunId ?? this.audioRunId,
      );

  Map<String, dynamic> toJson({bool redactTranscript = false}) =>
      <String, dynamic>{
        'runId': runId,
        if (parentRunId != null) 'parentRunId': parentRunId,
        if (audioRunId != null) 'audioRunId': audioRunId,
        'createdAt': createdAtIso,
        'status': status.name,
        'sourceType': sourceType,
        'audioDurationSec': double.parse(audioDurationSec.toStringAsFixed(3)),
        'appVersion': appVersion,
        'gitCommit': gitCommit,
        'buildType': buildType,
        'settings': settings.toJson(),
        'device': deviceInfo,
        'input': inputInfo,
        'timings': <String, dynamic>{
          'stages': stageTimings.map((e) => e.toJson()).toList(),
          'totalWallSec': double.parse(totalWallSec.toStringAsFixed(4)),
          'totalRtf': double.parse(totalRtf.toStringAsFixed(4)),
        },
        'memory': <String, dynamic>{
          'peakVmHwmKb': peakVmHwmKb,
          if (maxVmRssKb != null) 'maxVmRssKb': maxVmRssKb,
          if (hwmResetOk != null) 'hwmResetOk': hwmResetOk,
          if (modelMemory.isNotEmpty)
            'models': modelMemory.map((e) => e.toJson()).toList(),
          'timeline': memoryTimeline.map((e) => e.toJson()).toList(),
        },
        'battery': <String, dynamic>{
          'startPct': batteryStartPct,
          'endPct': batteryEndPct,
        },
        'thermal': <String, dynamic>{
          'start': thermalStart,
          'end': thermalEnd,
        },
        'counts': <String, dynamic>{
          'vadSegments': vadSegmentCount,
          'windows': windowCount,
          'units': unitCount,
          'words': wordCount,
          'speakers': speakers.length,
        },
        if (clusteringStats != null) 'clustering': clusteringStats!.toJson(),
        if (asrSummary != null) 'asr': asrSummary!.toJson(),
        'speakers': speakers.map((e) => e.toJson()).toList(),
        'segments': segments.map((e) => e.toJson()).toList(),
        'words': words.map((e) => e.toJson(redactText: redactTranscript)).toList(),
        if (errorMessage != null) 'error': errorMessage,
        'hasEmbeddingsCache': hasEmbeddingsCache,
      };

  factory RunResult.fromJson(
    Map<String, dynamic> json, {
    required String audioPath,
    required String playbackWavPath,
  }) {
    final timingsMap = json['timings'] as Map<String, dynamic>? ?? const {};
    final memMap = json['memory'] as Map<String, dynamic>? ?? const {};
    final batteryMap = json['battery'] as Map<String, dynamic>? ?? const {};
    final thermalMap = json['thermal'] as Map<String, dynamic>? ?? const {};
    final countsMap = json['counts'] as Map<String, dynamic>? ?? const {};
    final statusName = json['status'] as String? ?? 'interrupted';
    final status = RunStatus.values.firstWhere(
      (s) => s.name == statusName,
      orElse: () => RunStatus.interrupted,
    );
    return RunResult(
      runId: json['runId'] as String,
      parentRunId: json['parentRunId'] as String?,
      audioRunId: json['audioRunId'] as String?,
      createdAtIso: json['createdAt'] as String? ?? '',
      status: status,
      sourceType: json['sourceType'] as String? ?? 'unknown',
      audioPath: audioPath,
      playbackWavPath: playbackWavPath,
      audioDurationSec: (json['audioDurationSec'] as num?)?.toDouble() ?? 0.0,
      appVersion: json['appVersion'] as String? ?? 'unknown',
      gitCommit: json['gitCommit'] as String? ?? 'unknown',
      buildType: json['buildType'] as String? ?? 'unknown',
      settings: AppSettings.fromJson(
        json['settings'] as Map<String, dynamic>? ?? const {},
      ),
      deviceInfo: (json['device'] as Map<String, dynamic>?) ?? const {},
      inputInfo: (json['input'] as Map<String, dynamic>?) ?? const {},
      stageTimings: (timingsMap['stages'] as List<dynamic>? ?? const [])
          .map((e) => StageTiming.fromJson(e as Map<String, dynamic>))
          .toList(),
      totalWallSec: (timingsMap['totalWallSec'] as num?)?.toDouble() ?? 0.0,
      totalRtf: (timingsMap['totalRtf'] as num?)?.toDouble() ?? 0.0,
      peakVmHwmKb: (memMap['peakVmHwmKb'] as num?)?.toInt(),
      maxVmRssKb: (memMap['maxVmRssKb'] as num?)?.toInt(),
      hwmResetOk: memMap['hwmResetOk'] as bool?,
      modelMemory: (memMap['models'] as List<dynamic>? ?? const [])
          .map((e) => ModelMemoryEntry.fromJson(e as Map<String, dynamic>))
          .toList(),
      memoryTimeline: (memMap['timeline'] as List<dynamic>? ?? const [])
          .map((e) => MemorySample.fromJson(e as Map<String, dynamic>))
          .toList(),
      batteryStartPct: (batteryMap['startPct'] as num?)?.toInt(),
      batteryEndPct: (batteryMap['endPct'] as num?)?.toInt(),
      thermalStart: thermalMap['start'] as String?,
      thermalEnd: thermalMap['end'] as String?,
      vadSegmentCount: (countsMap['vadSegments'] as num?)?.toInt() ?? 0,
      windowCount: (countsMap['windows'] as num?)?.toInt() ?? 0,
      unitCount: (countsMap['units'] as num?)?.toInt() ?? 0,
      wordCount: (countsMap['words'] as num?)?.toInt() ?? 0,
      clusteringStats: json['clustering'] is Map<String, dynamic>
          ? ClusteringStats.fromJson(json['clustering'] as Map<String, dynamic>)
          : null,
      asrSummary: json['asr'] is Map<String, dynamic>
          ? AsrFallbackSummary.fromJson(json['asr'] as Map<String, dynamic>)
          : null,
      speakers: (json['speakers'] as List<dynamic>? ?? const [])
          .map((e) => SpeakerInfo.fromJson(e as Map<String, dynamic>))
          .toList(),
      segments: (json['segments'] as List<dynamic>? ?? const [])
          .map((e) => SpeakerSegment.fromJson(e as Map<String, dynamic>))
          .toList(),
      words: (json['words'] as List<dynamic>? ?? const [])
          .map((e) => AsrWord.fromJson(e as Map<String, dynamic>))
          .toList(),
      errorMessage: json['error'] as String?,
      hasEmbeddingsCache: json['hasEmbeddingsCache'] as bool? ?? false,
    );
  }

  /// One-line summary entry used in `summary.txt` inside the export zip.
  String toSummaryLine() {
    final peakMb = peakVmHwmKb == null
        ? 'n/a'
        : '${(peakVmHwmKb! / 1024.0).toStringAsFixed(1)}MB';
    final maxRssMb = maxVmRssKb == null
        ? 'n/a'
        : '${(maxVmRssKb! / 1024.0).toStringAsFixed(1)}MB';
    final micSrc = inputInfo['actualSource'] ?? inputInfo['requestedSource'] ?? '-';
    final fbPart = asrSummary == null
        ? 'fb=${settings.englishFallback}'
        : 'fb=${asrSummary!.setting} enLoad=${asrSummary!.enModelLoaded} segs=${asrSummary!.segmentCount} '
            'ml=${asrSummary!.segmentsKeptMl} en=${asrSummary!.segmentsKeptEn} '
            'fbRan=${asrSummary!.segmentsFallbackRan} fbSec=${asrSummary!.extraAsrWallSec.toStringAsFixed(2)}s';
    final clPart = clusteringStats == null
        ? 'cl=${settings.clusteringMethod}'
        : 'cl=${clusteringStats!.method}(p=${clusteringStats!.chosenP ?? "-"},k=${clusteringStats!.kBeforeMergeGuard ?? "-"}->${clusteringStats!.clustersFinal})';
    final parentPart = parentRunId == null ? '' : ' | parent=$parentRunId';
    return '$createdAtIso | run=$runId$parentPart | ver=$appVersion | src=$sourceType mic=$micSrc | '
        'dur=${audioDurationSec.toStringAsFixed(1)}s | '
        'beam=${settings.asrBeam} thr=${settings.asrThreads} vad=${settings.vadThreshold.toStringAsFixed(2)} '
        '$clPart exact=${settings.exactSpeakers ?? "auto"} asr=${settings.runAsr} spk=${settings.runSpeakers} | '
        '$fbPart | words=$wordCount | '
        'wall=${totalWallSec.toStringAsFixed(2)}s | rtf=${totalRtf.toStringAsFixed(3)} | '
        'hwm=$peakMb maxRss=$maxRssMb reset=$hwmResetOk | speakers=${speakers.length} | status=${status.name}';
  }
}
