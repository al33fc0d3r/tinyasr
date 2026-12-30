import 'dart:convert';
import 'dart:io';

/// Persistent measurement configuration passed into each run.
class AppSettings {
  const AppSettings({
    this.audioSource = 'AUTO', // AUTO -> UNPROCESSED if supported else VOICE_RECOGNITION
    this.stereo = true,
    this.asrBeam = 1, // Fixed default 1 due to tinyasr beam=4 drop bug.
    this.asrThreads = 0, // 0 = auto (big core count from tinyasr_android_pin_big_cores)
    this.vadThreshold = 0.5,
    this.clusteringMethod = 'spectral', // spectral | legacy
    this.exactSpeakers, // null = Auto, 1..16 = exact N (spectral mode)
    this.clusterThreshold = 0.35,
    this.centering = false,
    this.runAsr = true,
    this.runSpeakers = true,
    this.maxK,
    this.includeTranscriptInLogs = true,
    this.dumpTinyAsrInput = false,
    this.tinyAsrKernel = 'auto',
    this.englishFallback = 'auto', // auto | off | always_both
    this.fallbackMinWordsPerSec = 0.7,
    this.fallbackMinWordRatio = 1.5,
  });

  /// One of: `AUTO`, `UNPROCESSED`, `VOICE_RECOGNITION`, `MIC`, `VOICE_COMMUNICATION`, `CAMCORDER`.
  final String audioSource;
  final bool stereo;
  final int asrBeam;
  final int asrThreads;
  final double vadThreshold;
  /// Clustering backend: `'spectral'` (default, NME-SC on VAD windows) or `'legacy'` (threshold).
  final String clusteringMethod;
  /// Spectral speaker count: `null` = Auto (NME-SC + merge guard), or exact `N >= 1`.
  final int? exactSpeakers;
  final double clusterThreshold;
  final bool centering;
  final bool runAsr;
  final bool runSpeakers;
  final int? maxK;
  final bool includeTranscriptInLogs;
  /// When true, writes the exact float32 PCM buffer pushed to `tinyasr_file_push`
  /// into `<runDir>/tinyasr_pushed_f32.raw` for debugging.
  final bool dumpTinyAsrInput;
  /// Optional `TINYASR_KERNEL` override (`auto`, `f32`, `scalar`, `neon`, `dot`, `i8mm`).
  final String tinyAsrKernel;
  /// English fallback strategy for per-segment ASR: `auto`, `off`, or `always_both`.
  final String englishFallback;
  /// Minimum Malayalam words/sec required to skip running the English fallback in `auto` mode.
  final double fallbackMinWordsPerSec;
  /// Minimum `enWords / mlWords` ratio required to keep the English transcript over Malayalam.
  final double fallbackMinWordRatio;

  /// Resolves `AUTO` based on device support reported by Android AudioManager.
  String resolveAudioSource({required bool unprocessedSupported}) {
    if (audioSource == 'AUTO') {
      return unprocessedSupported ? 'UNPROCESSED' : 'VOICE_RECOGNITION';
    }
    return audioSource;
  }

  AppSettings copyWith({
    String? audioSource,
    bool? stereo,
    int? asrBeam,
    int? asrThreads,
    double? vadThreshold,
    String? clusteringMethod,
    int? exactSpeakers,
    bool clearExactSpeakers = false,
    double? clusterThreshold,
    bool? centering,
    bool? runAsr,
    bool? runSpeakers,
    int? maxK,
    bool clearMaxK = false,
    bool? includeTranscriptInLogs,
    bool? dumpTinyAsrInput,
    String? tinyAsrKernel,
    String? englishFallback,
    double? fallbackMinWordsPerSec,
    double? fallbackMinWordRatio,
  }) {
    return AppSettings(
      audioSource: audioSource ?? this.audioSource,
      stereo: stereo ?? this.stereo,
      asrBeam: asrBeam ?? this.asrBeam,
      asrThreads: asrThreads ?? this.asrThreads,
      vadThreshold: vadThreshold ?? this.vadThreshold,
      clusteringMethod: clusteringMethod ?? this.clusteringMethod,
      exactSpeakers:
          clearExactSpeakers ? null : (exactSpeakers ?? this.exactSpeakers),
      clusterThreshold: clusterThreshold ?? this.clusterThreshold,
      centering: centering ?? this.centering,
      runAsr: runAsr ?? this.runAsr,
      runSpeakers: runSpeakers ?? this.runSpeakers,
      maxK: clearMaxK ? null : (maxK ?? this.maxK),
      includeTranscriptInLogs:
          includeTranscriptInLogs ?? this.includeTranscriptInLogs,
      dumpTinyAsrInput: dumpTinyAsrInput ?? this.dumpTinyAsrInput,
      tinyAsrKernel: tinyAsrKernel ?? this.tinyAsrKernel,
      englishFallback: englishFallback ?? this.englishFallback,
      fallbackMinWordsPerSec:
          fallbackMinWordsPerSec ?? this.fallbackMinWordsPerSec,
      fallbackMinWordRatio: fallbackMinWordRatio ?? this.fallbackMinWordRatio,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'audioSource': audioSource,
        'stereo': stereo,
        'asrBeam': asrBeam,
        'asrThreads': asrThreads,
        'vadThreshold': vadThreshold,
        'clusteringMethod': clusteringMethod,
        'exactSpeakers': exactSpeakers,
        'clusterThreshold': clusterThreshold,
        'centering': centering,
        'runAsr': runAsr,
        'runSpeakers': runSpeakers,
        'maxK': maxK,
        'includeTranscriptInLogs': includeTranscriptInLogs,
        'dumpTinyAsrInput': dumpTinyAsrInput,
        'tinyAsrKernel': tinyAsrKernel,
        'englishFallback': englishFallback,
        'fallbackMinWordsPerSec': fallbackMinWordsPerSec,
        'fallbackMinWordRatio': fallbackMinWordRatio,
      };

  factory AppSettings.fromJson(Map<String, dynamic> json) {
    final fb = json['englishFallback'] as String? ?? 'auto';
    final normalizedFb =
        (fb == 'off' || fb == 'always_both' || fb == 'auto') ? fb : 'auto';
    final cm = json['clusteringMethod'] as String? ?? 'spectral';
    final normalizedCm = (cm == 'legacy' || cm == 'spectral') ? cm : 'spectral';
    return AppSettings(
      audioSource: json['audioSource'] as String? ?? 'AUTO',
      stereo: json['stereo'] as bool? ?? true,
      asrBeam: (json['asrBeam'] as num?)?.toInt() ?? 1,
      asrThreads: (json['asrThreads'] as num?)?.toInt() ?? 0,
      vadThreshold: (json['vadThreshold'] as num?)?.toDouble() ?? 0.5,
      clusteringMethod: normalizedCm,
      exactSpeakers: (json['exactSpeakers'] as num?)?.toInt(),
      clusterThreshold: (json['clusterThreshold'] as num?)?.toDouble() ?? 0.35,
      centering: json['centering'] as bool? ?? false,
      runAsr: json['runAsr'] as bool? ?? true,
      runSpeakers: json['runSpeakers'] as bool? ?? true,
      maxK: (json['maxK'] as num?)?.toInt(),
      includeTranscriptInLogs:
          json['includeTranscriptInLogs'] as bool? ?? true,
      dumpTinyAsrInput: json['dumpTinyAsrInput'] as bool? ?? false,
      tinyAsrKernel: json['tinyAsrKernel'] as String? ?? 'auto',
      englishFallback: normalizedFb,
      fallbackMinWordsPerSec:
          (json['fallbackMinWordsPerSec'] as num?)?.toDouble() ?? 0.7,
      fallbackMinWordRatio:
          (json['fallbackMinWordRatio'] as num?)?.toDouble() ?? 1.5,
    );
  }

  static Future<AppSettings> load(File file) async {
    try {
      if (!file.existsSync()) return const AppSettings();
      final raw = await file.readAsString();
      final map = jsonDecode(raw) as Map<String, dynamic>;
      return AppSettings.fromJson(map);
    } catch (_) {
      return const AppSettings();
    }
  }

  Future<void> save(File file) async {
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode(toJson()), flush: true);
  }
}
