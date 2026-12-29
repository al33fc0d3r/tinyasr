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

class ClusteringStats {
  const ClusteringStats({
    required this.threshold,
    required this.centering,
    required this.maxK,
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
  });

  final double threshold;
  final bool centering;
  final int? maxK;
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

  Map<String, dynamic> toJson() => <String, dynamic>{
        'threshold': threshold,
        'centering': centering,
        'maxK': maxK,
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
      };

  factory ClusteringStats.fromJson(Map<String, dynamic> json) =>
      ClusteringStats(
        threshold: (json['threshold'] as num).toDouble(),
        centering: json['centering'] as bool? ?? false,
        maxK: (json['maxK'] as num?)?.toInt(),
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
    required this.memoryTimeline,
    this.batteryStartPct,
    this.batteryEndPct,
    this.thermalStart,
    this.thermalEnd,
    this.vadSegmentCount = 0,
    this.windowCount = 0,
    this.unitCount = 0,
    this.wordCount = 0,
    this.clusteringStats,
    this.speakers = const [],
    this.segments = const [],
    this.words = const [],
    this.errorMessage,
    this.hasEmbeddingsCache = false,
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
  final List<MemorySample> memoryTimeline;
  final int? batteryStartPct;
  final int? batteryEndPct;
  final String? thermalStart;
  final String? thermalEnd;
  final int vadSegmentCount;
  final int windowCount;
  final int unitCount;
  final int wordCount;
  final ClusteringStats? clusteringStats;
  final List<SpeakerInfo> speakers;
  final List<SpeakerSegment> segments;
  final List<AsrWord> words;
  final String? errorMessage;
  final bool hasEmbeddingsCache;

  RunResult copyWith({
    RunStatus? status,
    AppSettings? settings,
    ClusteringStats? clusteringStats,
    List<SpeakerInfo>? speakers,
    List<SpeakerSegment>? segments,
    List<AsrWord>? words,
    String? errorMessage,
    bool? hasEmbeddingsCache,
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
        memoryTimeline: memoryTimeline,
        batteryStartPct: batteryStartPct,
        batteryEndPct: batteryEndPct,
        thermalStart: thermalStart,
        thermalEnd: thermalEnd,
        vadSegmentCount: vadSegmentCount,
        windowCount: windowCount,
        unitCount: unitCount,
        wordCount: wordCount,
        clusteringStats: clusteringStats ?? this.clusteringStats,
        speakers: speakers ?? this.speakers,
        segments: segments ?? this.segments,
        words: words ?? this.words,
        errorMessage: errorMessage ?? this.errorMessage,
        hasEmbeddingsCache: hasEmbeddingsCache ?? this.hasEmbeddingsCache,
      );

  Map<String, dynamic> toJson({bool redactTranscript = false}) =>
      <String, dynamic>{
        'runId': runId,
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
    return '$createdAtIso | run=$runId | src=$sourceType | dur=${audioDurationSec.toStringAsFixed(1)}s | '
        'beam=${settings.asrBeam} thr=${settings.asrThreads} vad=${settings.vadThreshold.toStringAsFixed(2)} '
        't=${settings.clusterThreshold.toStringAsFixed(2)} center=${settings.centering} '
        'maxK=${settings.maxK ?? "-"} asr=${settings.runAsr} spk=${settings.runSpeakers} | '
        'wall=${totalWallSec.toStringAsFixed(2)}s | rtf=${totalRtf.toStringAsFixed(3)} | '
        'peak=$peakMb | speakers=${speakers.length} | status=${status.name}';
  }
}
