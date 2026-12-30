import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;

import '../../domain/asr/asr_segmentation.dart';
import '../../domain/diarization/attribution.dart';
import '../../domain/models/app_settings.dart';
import '../../domain/models/run_models.dart';
import '../../domain/models/transcript_models.dart';
import 'run_logger.dart';

class RunStorage {
  RunStorage(this.baseDir);

  final Directory baseDir;

  Directory get runsDir => Directory(p.join(baseDir.path, 'runs'));
  Directory get exportsDir => Directory(p.join(baseDir.path, 'exports'));
  File get settingsFile => File(p.join(baseDir.path, 'settings.json'));

  Directory runDir(String runId) => Directory(p.join(runsDir.path, runId));
  File eventsFile(String runId) => File(p.join(runDir(runId).path, 'events.jsonl'));
  File resultFile(String runId) => File(p.join(runDir(runId).path, 'result.json'));
  File rttmFile(String runId) => File(p.join(runDir(runId).path, 'diarization.rttm'));
  File rawWordsFile(String runId) => File(p.join(runDir(runId).path, 'raw_words.json'));
  File unitsMetaFile(String runId) => File(p.join(runDir(runId).path, 'units_meta.json'));
  File unitsEmbeddingsFile(String runId) =>
      File(p.join(runDir(runId).path, 'units_embeddings.bin'));
  File windowsMetaFile(String runId) =>
      File(p.join(runDir(runId).path, 'windows_meta.json'));
  File windowsEmbeddingsFile(String runId) =>
      File(p.join(runDir(runId).path, 'windows_embeddings.bin'));
  File vadSegmentsFile(String runId) =>
      File(p.join(runDir(runId).path, 'vad_segments.json'));
  File recordedWavFile(String runId) => File(p.join(runDir(runId).path, 'recording.wav'));
  File decodedWavFile(String runId) =>
      File(p.join(runDir(runId).path, 'decoded_mono16k.wav'));
  File tinyasrFloatDumpFile(String runId) =>
      File(p.join(runDir(runId).path, 'tinyasr_pushed_f32.raw'));
  File get appEventsFile => File(p.join(baseDir.path, 'app_events.jsonl'));

  Future<void> ensureDirs() async {
    await runsDir.create(recursive: true);
    await exportsDir.create(recursive: true);
  }

  /// Generates a sortable, filesystem-safe run ID.
  String createRunId() {
    final now = DateTime.now().toUtc();
    String two(int n) => n.toString().padLeft(2, '0');
    String three(int n) => n.toString().padLeft(3, '0');
    return '${now.year}${two(now.month)}${two(now.day)}_'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}_'
        '${three(now.millisecond)}';
  }

  /// Finds the WAV file belonging to [runId] (or [audioRunId] for Re-run ASR children).
  String resolvePlaybackWav(String runId, {String? audioRunId}) {
    final rec = recordedWavFile(runId);
    if (rec.existsSync()) return rec.path;
    final dec = decodedWavFile(runId);
    if (dec.existsSync()) return dec.path;
    if (audioRunId != null && audioRunId != runId) {
      final parentRec = recordedWavFile(audioRunId);
      if (parentRec.existsSync()) return parentRec.path;
      final parentDec = decodedWavFile(audioRunId);
      if (parentDec.existsSync()) return parentDec.path;
      return parentRec.path;
    }
    return rec.path;
  }

  Future<void> saveRunResult(RunResult result) async {
    final dir = runDir(result.runId);
    await dir.create(recursive: true);
    await resultFile(result.runId).writeAsString(
      const JsonEncoder.withIndent('  ').convert(result.toJson()),
      flush: true,
    );
    await rttmFile(result.runId).writeAsString(
      writeRttm(result.runId, result.segments),
      flush: true,
    );
  }

  Future<void> saveUnitsCache(String runId, List<SpeakerUnit> units) async {
    final dir = runDir(runId);
    await dir.create(recursive: true);
    final dim = units.isEmpty ? 0 : units.first.embedding.length;
    final meta = <String, dynamic>{
      'dim': dim,
      'count': units.length,
      'units': units.map((u) => u.toMetaJson()).toList(),
    };
    await unitsMetaFile(runId).writeAsString(jsonEncode(meta), flush: true);

    final packed = Float32List(units.length * dim);
    for (var i = 0; i < units.length; i++) {
      packed.setAll(i * dim, units[i].embedding);
    }
    await unitsEmbeddingsFile(runId).writeAsBytes(
      packed.buffer.asUint8List(),
      flush: true,
    );
  }

  Future<List<SpeakerUnit>?> loadUnitsCache(String runId) async {
    final metaFile = unitsMetaFile(runId);
    final binFile = unitsEmbeddingsFile(runId);
    if (!metaFile.existsSync() || !binFile.existsSync()) return null;

    final meta = jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
    final dim = (meta['dim'] as num?)?.toInt() ?? 0;
    final list = meta['units'] as List<dynamic>? ?? const [];
    if (dim <= 0 || list.isEmpty) return const [];

    final rawBytes = await binFile.readAsBytes();
    final floats = Float32List.view(
      rawBytes.buffer,
      rawBytes.offsetInBytes,
      rawBytes.lengthInBytes ~/ 4,
    );
    if (floats.length < list.length * dim) return null;

    final units = <SpeakerUnit>[];
    for (var i = 0; i < list.length; i++) {
      final u = list[i] as Map<String, dynamic>;
      final emb = Float32List(dim);
      final off = i * dim;
      for (var d = 0; d < dim; d++) {
        emb[d] = floats[off + d];
      }
      units.add(
        SpeakerUnit(
          id: (u['id'] as num).toInt(),
          segmentIndex: (u['segmentIndex'] as num).toInt(),
          start: (u['start'] as num).toDouble(),
          end: (u['end'] as num).toDouble(),
          embedding: emb,
          windowCount: (u['windowCount'] as num?)?.toInt() ?? 1,
        ),
      );
    }
    return units;
  }

  Future<void> saveWindowsCache(
    String runId,
    List<WindowEmbedding> windows,
  ) async {
    final dir = runDir(runId);
    await dir.create(recursive: true);
    final dim = windows.isEmpty ? 0 : windows.first.embedding.length;
    final meta = <String, dynamic>{
      'dim': dim,
      'count': windows.length,
      'windows': windows
          .map(
            (w) => <String, dynamic>{
              'segmentIndex': w.segmentIndex,
              'start': w.start,
              'end': w.end,
            },
          )
          .toList(),
    };
    await windowsMetaFile(runId).writeAsString(jsonEncode(meta), flush: true);

    final packed = Float32List(windows.length * dim);
    for (var i = 0; i < windows.length; i++) {
      packed.setAll(i * dim, windows[i].embedding);
    }
    await windowsEmbeddingsFile(runId).writeAsBytes(
      packed.buffer.asUint8List(),
      flush: true,
    );
  }

  Future<List<WindowEmbedding>?> loadWindowsCache(String runId) async {
    final metaFile = windowsMetaFile(runId);
    final binFile = windowsEmbeddingsFile(runId);
    if (!metaFile.existsSync() || !binFile.existsSync()) return null;

    final meta =
        jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
    final dim = (meta['dim'] as num?)?.toInt() ?? 0;
    final list = meta['windows'] as List<dynamic>? ?? const [];
    if (dim <= 0 || list.isEmpty) return const [];

    final rawBytes = await binFile.readAsBytes();
    final floats = Float32List.view(
      rawBytes.buffer,
      rawBytes.offsetInBytes,
      rawBytes.lengthInBytes ~/ 4,
    );
    if (floats.length < list.length * dim) return null;

    final windows = <WindowEmbedding>[];
    for (var i = 0; i < list.length; i++) {
      final w = list[i] as Map<String, dynamic>;
      final emb = Float32List(dim);
      final off = i * dim;
      for (var d = 0; d < dim; d++) {
        emb[d] = floats[off + d];
      }
      windows.add(
        WindowEmbedding(
          segmentIndex: (w['segmentIndex'] as num).toInt(),
          start: (w['start'] as num).toDouble(),
          end: (w['end'] as num).toDouble(),
          embedding: emb,
        ),
      );
    }
    return windows;
  }

  bool hasWindowsCache(String runId) =>
      windowsMetaFile(runId).existsSync() &&
      windowsEmbeddingsFile(runId).existsSync();

  Future<void> saveVadSegments(String runId, List<VadSegmentRange> segments) async {
    final dir = runDir(runId);
    await dir.create(recursive: true);
    await vadSegmentsFile(runId).writeAsString(
      jsonEncode(segments.map((s) => s.toJson()).toList()),
      flush: true,
    );
  }

  Future<List<VadSegmentRange>?> loadVadSegments(String runId) async {
    final f = vadSegmentsFile(runId);
    if (!f.existsSync()) return null;
    try {
      final list = jsonDecode(await f.readAsString()) as List<dynamic>;
      return list
          .map((e) => VadSegmentRange.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return null;
    }
  }

  Future<void> saveRawWords(String runId, List<AsrWord> words) async {
    final dir = runDir(runId);
    await dir.create(recursive: true);
    await rawWordsFile(runId).writeAsString(
      jsonEncode(words.map((w) => w.toJson()).toList()),
      flush: true,
    );
  }

  Future<List<AsrWord>> loadRawWords(String runId) async {
    final f = rawWordsFile(runId);
    if (!f.existsSync()) return const [];
    final list = jsonDecode(await f.readAsString()) as List<dynamic>;
    return list
        .map((e) => AsrWord.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// Scans all runs, marks any unfinished runs lacking `run_end` as
  /// `interrupted`, and returns runs newest-first.
  Future<List<RunResult>> loadAllRuns({
    String? activeRunId,
    String appVersion = 'unknown',
    String gitCommit = 'unknown',
    String buildType = 'unknown',
  }) async {
    await ensureDirs();
    final results = <RunResult>[];
    final entries = runsDir.listSync().whereType<Directory>().toList();

    for (final dir in entries) {
      final runId = p.basename(dir.path);
      final resFile = resultFile(runId);
      final logFile = eventsFile(runId);
      var wavPath = resolvePlaybackWav(runId);

      RunResult? run;
      if (resFile.existsSync()) {
        try {
          final json = jsonDecode(await resFile.readAsString()) as Map<String, dynamic>;
          final audioRunId =
              json['audioRunId'] as String? ?? json['parentRunId'] as String?;
          wavPath = resolvePlaybackWav(runId, audioRunId: audioRunId);
          run = RunResult.fromJson(
            json,
            audioPath: wavPath,
            playbackWavPath: wavPath,
          );
        } catch (_) {
          run = null;
        }
      }

      final isActive = activeRunId != null && runId == activeRunId;
      final hasEnd = RunLogger.hasRunEndEvent(logFile);

      if (run == null && logFile.existsSync()) {
        // Run crashed or was killed before writing result.json.
        run = RunResult(
          runId: runId,
          createdAtIso: _isoFromRunId(runId),
          status: isActive ? RunStatus.running : RunStatus.interrupted,
          sourceType: recordedWavFile(runId).existsSync() ? 'recorded' : 'imported',
          audioPath: wavPath,
          playbackWavPath: wavPath,
          audioDurationSec: 0.0,
          appVersion: appVersion,
          gitCommit: gitCommit,
          buildType: buildType,
          settings: const AppSettings(),
          deviceInfo: const {},
          inputInfo: const {},
          stageTimings: const [],
          totalWallSec: 0.0,
          totalRtf: 0.0,
          peakVmHwmKb: null,
          memoryTimeline: const [],
          errorMessage: isActive
              ? null
              : 'Run did not finish (no run_end event found in events.jsonl).',
        );
        if (!isActive) {
          await saveRunResult(run);
        }
      } else if (run != null && !isActive && run.status == RunStatus.running && !hasEnd) {
        run = run.copyWith(
          status: RunStatus.interrupted,
          errorMessage: run.errorMessage ??
              'Marked interrupted on startup (no run_end event found).',
        );
        await saveRunResult(run);
      }

      if (run != null) {
        final hasCache = hasWindowsCache(runId) ||
            (unitsMetaFile(runId).existsSync() &&
                unitsEmbeddingsFile(runId).existsSync());
        results.add(run.copyWith(hasEmbeddingsCache: hasCache));
      }
    }

    results.sort((a, b) => b.runId.compareTo(a.runId));
    return results;
  }

  Future<void> deleteRun(String runId) async {
    final dir = runDir(runId);
    if (dir.existsSync()) {
      await dir.delete(recursive: true);
    }
  }

  /// Builds the log-export ZIP containing ONLY logs, JSON results, RTTM files,
  /// logcat dump, `app_events.jsonl`, and `summary.txt`. Audio/raw files are NEVER included.
  Future<File> buildExportZip({
    required List<RunResult> runs,
    required bool includeTranscript,
    String? logcatPath,
    String? outputZipPath,
  }) async {
    await exportsDir.create(recursive: true);
    final zipBytes = buildExportZipBytes(
      runs: runs,
      includeTranscript: includeTranscript,
      logcatText: (logcatPath != null && File(logcatPath).existsSync())
          ? await File(logcatPath).readAsString()
          : null,
      appEventsText: appEventsFile.existsSync()
          ? await appEventsFile.readAsString()
          : null,
      readEventsJsonl: (runId) {
        final f = eventsFile(runId);
        return f.existsSync() ? f.readAsStringSync() : null;
      },
      readRttm: (runId) {
        final f = rttmFile(runId);
        return f.existsSync() ? f.readAsStringSync() : null;
      },
    );
    final outPath = outputZipPath ??
        p.join(exportsDir.path, 'measure_logs_${createRunId()}.zip');
    final outFile = File(outPath);
    await outFile.writeAsBytes(zipBytes, flush: true);
    return outFile;
  }

  static String _isoFromRunId(String runId) {
    final m = RegExp(r'^(\d{4})(\d{2})(\d{2})_(\d{2})(\d{2})(\d{2})').firstMatch(runId);
    if (m == null) return runId;
    return '${m.group(1)}-${m.group(2)}-${m.group(3)}T${m.group(4)}:${m.group(5)}:${m.group(6)}Z';
  }
}

/// Pure function that constructs the export ZIP bytes (easy to unit test).
Uint8List buildExportZipBytes({
  required List<RunResult> runs,
  required bool includeTranscript,
  String? logcatText,
  String? appEventsText,
  String? Function(String runId)? readEventsJsonl,
  String? Function(String runId)? readRttm,
}) {
  final archive = Archive();

  void addTextFile(String archivePath, String content) {
    final bytes = utf8.encode(content);
    archive.addFile(ArchiveFile(archivePath, bytes.length, bytes));
  }

  final summaryBuf = StringBuffer()
    ..writeln('# ASR Measure Export Summary')
    ..writeln('# includeTranscript=$includeTranscript')
    ..writeln('# runs=${runs.length}');
  for (final r in runs) {
    summaryBuf.writeln(r.toSummaryLine());
  }
  addTextFile('summary.txt', summaryBuf.toString());

  if (logcatText != null && logcatText.isNotEmpty) {
    addTextFile('logcat.txt', logcatText);
  }

  if (appEventsText != null && appEventsText.isNotEmpty) {
    addTextFile('app_events.jsonl', appEventsText);
  }

  for (final run in runs) {
    final prefix = p.posix.join('runs', run.runId);
    final resultJson = const JsonEncoder.withIndent('  ')
        .convert(run.toJson(redactTranscript: !includeTranscript));
    addTextFile(p.posix.join(prefix, 'result.json'), resultJson);

    final rttm = readRttm?.call(run.runId) ?? writeRttm(run.runId, run.segments);
    if (rttm.isNotEmpty) {
      addTextFile(p.posix.join(prefix, 'diarization.rttm'), rttm);
    }

    final rawEvents = readEventsJsonl?.call(run.runId);
    if (rawEvents != null && rawEvents.isNotEmpty) {
      final filtered = RunLogger.maybeRedactTranscript(
        rawEvents,
        includeTranscript: includeTranscript,
      );
      addTextFile(p.posix.join(prefix, 'events.jsonl'), filtered);
    }
  }

  final encoded = ZipEncoder().encode(archive);
  return Uint8List.fromList(encoded);
}
