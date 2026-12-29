import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:measure_app/data/services/run_logger.dart';
import 'package:measure_app/data/services/run_storage.dart';
import 'package:measure_app/data/services/tinyasr_runner.dart';
import 'package:measure_app/data/services/wav_reader.dart';
import 'package:measure_app/domain/models/app_settings.dart';
import 'package:measure_app/domain/models/run_models.dart';
import 'package:measure_app/domain/models/transcript_models.dart';
import 'package:path/path.dart' as p;

void main() {
  group('RunLogger and RunStorage export zip', () {
    late Directory tmpDir;

    setUp(() {
      tmpDir = Directory.systemTemp.createTempSync('measure_test_');
    });

    tearDown(() {
      if (tmpDir.existsSync()) {
        tmpDir.deleteSync(recursive: true);
      }
    });

    test('flushes JSONL lines immediately and detects interrupted runs', () async {
      final storage = RunStorage(tmpDir);
      final runId = '20261229_100000_000';
      final logFile = storage.eventsFile(runId);
      final logger = RunLogger(logFile);
      logger.log('run_start', fields: {'runId': runId});
      logger.log('stage_start', fields: {'stage': 'vad'});

      expect(RunLogger.hasRunEndEvent(logFile), isFalse);
      final tail = RunLogger.readTailFromFile(logFile, 200);
      expect(tail.length, equals(2));

      final runs = await storage.loadAllRuns();
      expect(runs.length, equals(1));
      expect(runs.first.runId, equals(runId));
      expect(runs.first.status, equals(RunStatus.interrupted));

      logger.log('run_end', fields: {'status': 'completed'});
      expect(RunLogger.hasRunEndEvent(logFile), isTrue);
    });

    test('export zip contains summary, logs, json, rttm, logcat, no audio, and supports transcript redaction', () {
      final run = RunResult(
        runId: '20261229_120000_001',
        createdAtIso: '2026-12-29T12:00:00Z',
        status: RunStatus.completed,
        sourceType: 'recorded',
        audioPath: '/tmp/recording.wav',
        playbackWavPath: '/tmp/recording.wav',
        audioDurationSec: 30.0,
        appVersion: '0.1.0+1',
        gitCommit: 'abc123',
        buildType: 'release',
        settings: const AppSettings(),
        deviceInfo: const {'model': 'TestPhone'},
        inputInfo: const {'codec': 'pcm_s16le'},
        stageTimings: const [
          StageTiming(stage: 'vad', wallSec: 0.4, rtf: 0.013),
        ],
        totalWallSec: 2.0,
        totalRtf: 0.067,
        peakVmHwmKb: 120 * 1024,
        memoryTimeline: const [],
        speakers: const [
          SpeakerInfo(
            id: 0,
            label: 'Speaker 1',
            totalSpeechSec: 20.0,
            sharePct: 100.0,
            unitCount: 4,
            samples: [],
          ),
        ],
        segments: const [
          SpeakerSegment(start: 0.0, end: 20.0, speaker: 0),
        ],
        words: const [
          AsrWord(text: 'secret_meeting_word', start: 0.5, end: 1.0, speaker: 0),
        ],
      );

      final eventsJsonl =
          '${jsonEncode({"ts_ms": 1, "mono_ms": 1, "level": "INFO", "event": "sample", "fields": {"text": "secret_meeting_word"}})}\n';

      // With transcript included:
      final fullBytes = buildExportZipBytes(
        runs: [run],
        includeTranscript: true,
        logcatText: 'I/tinyasr_ffi: ok\n',
        appEventsText: '{"event":"stereo_probe_result","fields":{"source":"CAMCORDER"}}\n',
        readEventsJsonl: (_) => eventsJsonl,
      );
      final fullArchive = ZipDecoder().decodeBytes(fullBytes);
      final fullNames = fullArchive.map((f) => f.name).toSet();
      expect(fullNames, contains('summary.txt'));
      expect(fullNames, contains('logcat.txt'));
      expect(fullNames, contains('app_events.jsonl'));
      expect(fullNames, contains('runs/20261229_120000_001/result.json'));
      expect(fullNames, contains('runs/20261229_120000_001/diarization.rttm'));
      expect(fullNames, contains('runs/20261229_120000_001/events.jsonl'));
      expect(fullNames.any((n) => n.endsWith('.wav') || n.endsWith('.raw')), isFalse);

      final fullJsonStr = utf8.decode(
        fullArchive.findFile('runs/20261229_120000_001/result.json')!.content as List<int>,
      );
      expect(fullJsonStr, contains('secret_meeting_word'));

      // With transcript excluded:
      final redactedBytes = buildExportZipBytes(
        runs: [run],
        includeTranscript: false,
        logcatText: 'I/tinyasr_ffi: ok\n',
        readEventsJsonl: (_) => eventsJsonl,
      );
      final redactedArchive = ZipDecoder().decodeBytes(redactedBytes);
      final redactedJsonStr = utf8.decode(
        redactedArchive.findFile('runs/20261229_120000_001/result.json')!.content as List<int>,
      );
      final redactedEventsStr = utf8.decode(
        redactedArchive.findFile('runs/20261229_120000_001/events.jsonl')!.content as List<int>,
      );
      expect(redactedJsonStr, isNot(contains('secret_meeting_word')));
      expect(redactedEventsStr, isNot(contains('secret_meeting_word')));
    });

    test('computeChunkStats reports RMS, mean, range, zeros, and non-finite count', () {
      final samples = Float32List.fromList([0.0, 0.5, -0.5, double.nan]);
      final stats = computeChunkStats(
        chunkIndex: 0,
        samples: samples,
        totalSamplesPushed: 4,
      );
      expect(stats.sampleCount, equals(4));
      expect(stats.nonFiniteCount, equals(1));
      expect(stats.minVal, closeTo(-0.5, 1e-6));
      expect(stats.maxVal, closeTo(0.5, 1e-6));
      expect(stats.meanVal, closeTo(0.0, 1e-6));
      expect(stats.zeroFraction, closeTo(0.25, 1e-6));
    });

    test('duplicated mono rule catches corr=0.9993 identicalFraction=0.936', () {
      bool isDuplicatedMono(double? corr, double identicalFrac, double diffRms) =>
          (corr != null && corr > 0.99) || identicalFrac > 0.5 || diffRms <= 1e-5;

      // Exact values reported from device runs 20261229_144528_233 / 20261229_144801_138.
      expect(isDuplicatedMono(0.9993, 0.936, 0.001), isTrue);
      // High correlation alone even with identicalFraction < 0.5.
      expect(isDuplicatedMono(0.995, 0.1, 0.01), isTrue);
      // High identicalFraction alone.
      expect(isDuplicatedMono(0.90, 0.51, 0.01), isTrue);
      // Genuine stereo signal.
      expect(isDuplicatedMono(0.35, 0.01, 0.05), isFalse);
    });

    test('StreamingWavReader downmixes stereo PCM16 to mono mean', () {
      final wavPath = p.join(tmpDir.path, 'stereo.wav');
      final bytes = _makeStereoWav(frames: [
        (16384, -16384), // mean = 0.0
        (32767, 0), // mean ~ 0.5
        (-16384, -16384), // mean = -0.5
      ]);
      File(wavPath).writeAsBytesSync(bytes);

      final reader = StreamingWavReader.openSync(wavPath);
      try {
        expect(reader.header.channels, equals(2));
        expect(reader.header.totalFrames, equals(3));
        final mono = reader.readMonoChunkSync(0, 10);
        expect(mono.length, equals(3));
        expect(mono[0], closeTo(0.0, 1e-4));
        expect(mono[1], closeTo(0.5, 1e-3));
        expect(mono[2], closeTo(-0.5, 1e-4));
      } finally {
        reader.closeSync();
      }
    });
  });
}

Uint8List _makeStereoWav({required List<(int, int)> frames}) {
  const sampleRate = 16000;
  const channels = 2;
  final dataLen = frames.length * channels * 2;
  final out = ByteData(44 + dataLen);
  void writeAscii(int off, String s) {
    for (var i = 0; i < s.length; i++) {
      out.setUint8(off + i, s.codeUnitAt(i));
    }
  }

  writeAscii(0, 'RIFF');
  out.setUint32(4, 36 + dataLen, Endian.little);
  writeAscii(8, 'WAVE');
  writeAscii(12, 'fmt ');
  out.setUint32(16, 16, Endian.little);
  out.setUint16(20, 1, Endian.little);
  out.setUint16(22, channels, Endian.little);
  out.setUint32(24, sampleRate, Endian.little);
  out.setUint32(28, sampleRate * channels * 2, Endian.little);
  out.setUint16(32, channels * 2, Endian.little);
  out.setUint16(34, 16, Endian.little);
  writeAscii(36, 'data');
  out.setUint32(40, dataLen, Endian.little);
  for (var i = 0; i < frames.length; i++) {
    out.setInt16(44 + i * 4, frames[i].$1, Endian.little);
    out.setInt16(44 + i * 4 + 2, frames[i].$2, Endian.little);
  }
  return out.buffer.asUint8List();
}
