import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:measure_app/data/services/run_storage.dart';
import 'package:measure_app/domain/asr/asr_segmentation.dart';
import 'package:measure_app/domain/diarization/attribution.dart';
import 'package:measure_app/domain/models/app_settings.dart';
import 'package:measure_app/domain/models/run_models.dart';
import 'package:measure_app/domain/models/transcript_models.dart';
import 'package:path/path.dart' as p;

void main() {
  group('English fallback decision rules', () {
    test('ml 0 words and en 10 words on 5 s chooses en (en_better)', () {
      const dur = 5.0;
      const ml = 0;
      const en = 10;
      expect(
        shouldRunEnglishFallback(
          mode: 'auto',
          segmentDurationSec: dur,
          mlWordCount: ml,
        ),
        isTrue,
      );
      final d = pickAsrModel(
        mode: 'auto',
        segmentDurationSec: dur,
        mlWordCount: ml,
        enWordCount: en,
      );
      expect(d.choice, equals('en'));
      expect(d.reason, equals('en_better'));
    });

    test('ml 8 words on 5 s skips en and keeps ml (ml_ok)', () {
      const dur = 5.0;
      const ml = 8;
      expect(
        shouldRunEnglishFallback(
          mode: 'auto',
          segmentDurationSec: dur,
          mlWordCount: ml,
        ),
        isFalse,
      );
      final d = pickAsrModel(
        mode: 'auto',
        segmentDurationSec: dur,
        mlWordCount: ml,
        enWordCount: null, // en never ran
      );
      expect(d.choice, equals('ml'));
      expect(d.reason, equals('ml_ok'));
    });

    test('ml 2 and en 2 on 5 s keeps ml (en_not_better)', () {
      const dur = 5.0;
      const ml = 2;
      const en = 2;
      expect(
        shouldRunEnglishFallback(
          mode: 'auto',
          segmentDurationSec: dur,
          mlWordCount: ml,
        ),
        isTrue,
      );
      final d = pickAsrModel(
        mode: 'auto',
        segmentDurationSec: dur,
        mlWordCount: ml,
        enWordCount: en,
      );
      expect(d.choice, equals('ml'));
      expect(d.reason, equals('en_not_better'));
    });

    test('1.0 s segment never runs en in auto mode (too_short)', () {
      expect(
        shouldRunEnglishFallback(
          mode: 'auto',
          segmentDurationSec: 1.0,
          mlWordCount: 0,
        ),
        isFalse,
      );
      final d = pickAsrModel(
        mode: 'auto',
        segmentDurationSec: 1.0,
        mlWordCount: 0,
        enWordCount: null,
      );
      expect(d.choice, equals('ml'));
      expect(d.reason, equals('too_short'));
    });

    test('exact 1.5x boundary picks en, and 0/0 keeps ml', () {
      final exact = pickAsrModel(
        mode: 'auto',
        segmentDurationSec: 5.0,
        mlWordCount: 2,
        enWordCount: 3,
      );
      expect(exact.choice, equals('en'));
      expect(exact.reason, equals('en_better'));

      final bothZero = pickAsrModel(
        mode: 'auto',
        segmentDurationSec: 5.0,
        mlWordCount: 0,
        enWordCount: 0,
      );
      expect(bothZero.choice, equals('ml'));
      expect(bothZero.reason, equals('en_not_better'));
    });

    test('always_both runs en even for short or dense segments; off never runs en', () {
      expect(
        shouldRunEnglishFallback(
          mode: 'always_both',
          segmentDurationSec: 0.8,
          mlWordCount: 10,
        ),
        isTrue,
      );
      expect(
        shouldRunEnglishFallback(
          mode: 'off',
          segmentDurationSec: 10.0,
          mlWordCount: 0,
        ),
        isFalse,
      );
    });
  });

  group('buildAsrSegments', () {
    VadSegmentRange seg(double s, double e) => VadSegmentRange(
          startSample: (s * 16000).round(),
          lengthSamples: ((e - s) * 16000).round(),
        );

    test('merges gaps < 0.5 s and keeps gaps >= 0.5 s separate', () {
      final res = buildAsrSegments(
        [seg(1.0, 3.0), seg(3.3, 5.0), seg(5.6, 8.0)],
        audioDurationSec: 10.0,
      );
      expect(res.length, equals(2));
      expect(res[0].coreStart, closeTo(1.0, 1e-6));
      expect(res[0].coreEnd, closeTo(5.0, 1e-6));
      expect(res[0].paddedStart, closeTo(0.8, 1e-6));
      expect(res[0].paddedEnd, closeTo(5.2, 1e-6));
      expect(res[1].coreStart, closeTo(5.6, 1e-6));
      expect(res[1].coreEnd, closeTo(8.0, 1e-6));
    });

    test('splits segments > 20 s at largest internal gap', () {
      // Total merged span is 24.0 s: internal gaps are 0.2 s (at 9.0) and 0.4 s (at 14.2).
      final res = buildAsrSegments(
        [seg(0.0, 9.0), seg(9.2, 14.2), seg(14.6, 24.0)],
        audioDurationSec: 25.0,
      );
      expect(res.length, equals(2));
      expect(res[0].coreStart, closeTo(0.0, 1e-6));
      expect(res[0].coreEnd, closeTo(14.2, 1e-6));
      expect(res[1].coreStart, closeTo(14.6, 1e-6));
      expect(res[1].coreEnd, closeTo(24.0, 1e-6));
    });

    test('hard-splits continuous segment > 20 s at 20.0 s with no internal gap', () {
      final res = buildAsrSegments(
        [seg(0.0, 26.0)],
        audioDurationSec: 26.0,
      );
      expect(res.length, equals(2));
      expect(res[0].coreStart, closeTo(0.0, 1e-6));
      expect(res[0].coreEnd, closeTo(20.0, 1e-6));
      expect(res[0].paddedStart, closeTo(0.0, 1e-6)); // clamped at start
      expect(res[0].paddedEnd, closeTo(20.2, 1e-6));
      expect(res[1].coreStart, closeTo(20.0, 1e-6));
      expect(res[1].coreEnd, closeTo(26.0, 1e-6));
      expect(res[1].paddedStart, closeTo(19.8, 1e-6));
      expect(res[1].paddedEnd, closeTo(26.0, 1e-6)); // clamped at end
    });

    test('clamps padding at both ends of audio', () {
      final res = buildAsrSegments(
        [seg(0.05, 2.0), seg(9.0, 9.95)],
        audioDurationSec: 10.0,
      );
      expect(res.length, equals(2));
      expect(res[0].paddedStart, equals(0.0));
      expect(res[0].paddedEnd, closeTo(2.2, 1e-6));
      expect(res[1].paddedStart, closeTo(8.8, 1e-6));
      expect(res[1].paddedEnd, equals(10.0));
    });
  });

  group('shiftAndFilterSegmentWords', () {
    test('shifts timestamps and drops words inside neighbouring padding (hard split)', () {
      const s0 = AsrSegment(
        index: 0,
        coreStart: 0.0,
        coreEnd: 20.0,
        paddedStart: 0.0,
        paddedEnd: 20.2,
      );
      const s1 = AsrSegment(
        index: 1,
        coreStart: 20.0,
        coreEnd: 26.0,
        paddedStart: 19.8,
        paddedEnd: 26.0,
      );

      final w0 = shiftAndFilterSegmentWords(
        words: const [
          AsrWord(text: 'keep0', start: 19.5, end: 19.9),
          AsrWord(text: 'drop_right_pad', start: 20.02, end: 20.18),
        ],
        segment: s0,
        lang: 'ml',
        nextSegment: s1,
      );
      expect(w0.map((w) => w.text).toList(), equals(['keep0']));
      expect(w0.first.lang, equals('ml'));

      final w1 = shiftAndFilterSegmentWords(
        words: const [
          AsrWord(text: 'drop_left_pad', start: 0.02, end: 0.18), // abs 19.82..19.98
          AsrWord(text: 'keep1', start: 0.25, end: 0.70), // abs 20.05..20.50
        ],
        segment: s1,
        lang: 'en',
        prevSegment: s0,
      );
      expect(w1.map((w) => w.text).toList(), equals(['keep1']));
      expect(w1.first.start, closeTo(20.05, 1e-6));
      expect(w1.first.end, closeTo(20.50, 1e-6));
      expect(w1.first.lang, equals('en'));
    });

    test('overlapping gap padding partitions strictly without losing or duplicating words', () {
      const s0 = AsrSegment(
        index: 0,
        coreStart: 0.0,
        coreEnd: 10.0,
        paddedStart: 0.0,
        paddedEnd: 10.2,
      );
      const s1 = AsrSegment(
        index: 1,
        coreStart: 10.2,
        coreEnd: 15.0,
        paddedStart: 10.0,
        paddedEnd: 15.2,
      );

      // Same boundary word emitted by both segments at abs [10.02, 10.16] (mid 10.09 < 10.1).
      final w0 = shiftAndFilterSegmentWords(
        words: const [AsrWord(text: 'edge', start: 10.02, end: 10.16)],
        segment: s0,
        lang: 'ml',
        nextSegment: s1,
      );
      final w1 = shiftAndFilterSegmentWords(
        words: const [AsrWord(text: 'edge', start: 0.02, end: 0.16)],
        segment: s1,
        lang: 'en',
        prevSegment: s0,
      );
      expect(w0.length + w1.length, equals(1));
      expect(w0.length, equals(1));
    });

    test('non-overlapping padded neighbours keep trailing words', () {
      const s0 = AsrSegment(
        index: 0,
        coreStart: 0.0,
        coreEnd: 5.0,
        paddedStart: 0.0,
        paddedEnd: 5.2,
      );
      const s1 = AsrSegment(
        index: 1,
        coreStart: 5.6,
        coreEnd: 9.0,
        paddedStart: 5.4,
        paddedEnd: 9.2,
      );
      final w0 = shiftAndFilterSegmentWords(
        words: const [AsrWord(text: 'tail', start: 5.02, end: 5.18)],
        segment: s0,
        lang: 'ml',
        nextSegment: s1,
      );
      expect(w0.length, equals(1));
    });
  });

  group('Model tags, settings, serialization, and VAD cache', () {
    test('buildTranscriptTurns sets ML, EN, and ML+EN tags', () {
      final words = const [
        AsrWord(text: 'ശരി', start: 0.0, end: 0.4, speaker: 0, lang: 'ml'),
        AsrWord(text: 'Okay', start: 0.6, end: 1.0, speaker: 0, lang: 'en'),
        AsrWord(text: 'Hello', start: 1.1, end: 1.5, speaker: 1, lang: 'en'),
        AsrWord(text: 'നമസ്കാരം', start: 4.0, end: 4.6, speaker: 1, lang: 'ml'),
      ];
      final turns = buildTranscriptTurns(words, {0: 'S1', 1: 'S2'});
      expect(turns.map((t) => t.modelTag).toList(), equals(['ML+EN', 'EN', 'ML']));
    });

    test('AppSettings and RunResult round-trip new fallback, memory, and parent fields', () {
      const s = AppSettings(
        audioSource: 'VOICE_COMMUNICATION',
        englishFallback: 'always_both',
        fallbackMinWordsPerSec: 0.9,
        fallbackMinWordRatio: 1.8,
      );
      final s2 = AppSettings.fromJson(s.toJson());
      expect(s2.audioSource, equals('VOICE_COMMUNICATION'));
      expect(s2.englishFallback, equals('always_both'));
      expect(s2.fallbackMinWordsPerSec, closeTo(0.9, 1e-6));
      expect(s2.fallbackMinWordRatio, closeTo(1.8, 1e-6));

      final run = RunResult(
        runId: 'child_run',
        parentRunId: 'parent_run',
        audioRunId: 'parent_run',
        createdAtIso: '2026-12-30T06:00:00Z',
        status: RunStatus.completed,
        sourceType: 'recorded',
        audioPath: '/tmp/recording.wav',
        playbackWavPath: '/tmp/recording.wav',
        audioDurationSec: 20.0,
        appVersion: '0.3.0+3',
        gitCommit: 'abc',
        buildType: 'release',
        settings: s,
        deviceInfo: const {},
        inputInfo: const {'actualSource': 'VOICE_COMMUNICATION'},
        stageTimings: const [],
        totalWallSec: 4.2,
        totalRtf: 0.21,
        peakVmHwmKb: 250 * 1024,
        memoryTimeline: const [],
        modelMemory: const [
          ModelMemoryEntry(
            model: 'tinyasr_ml',
            rssBeforeKb: 10000,
            rssAfterKb: 63000,
            deltaRssKb: 53000,
            hwmAfterKb: 65000,
            loadWallSec: 0.4,
            rssAfterFreeKb: 60000,
          ),
        ],
        asrSummary: const AsrFallbackSummary(
          setting: 'always_both',
          minWordsPerSec: 0.9,
          minWordRatio: 1.8,
          segmentCount: 2,
          segmentsKeptMl: 1,
          segmentsKeptEn: 1,
          segmentsFallbackRan: 2,
          extraAsrWallSec: 1.25,
        ),
        words: const [
          AsrWord(text: 'hi', start: 0.1, end: 0.4, lang: 'en'),
        ],
      );
      final parsed = RunResult.fromJson(
        run.toJson(),
        audioPath: run.audioPath,
        playbackWavPath: run.playbackWavPath,
      );
      expect(parsed.parentRunId, equals('parent_run'));
      expect(parsed.audioRunId, equals('parent_run'));
      expect(parsed.modelMemory.single.model, equals('tinyasr_ml'));
      expect(parsed.asrSummary?.segmentsKeptEn, equals(1));
      expect(parsed.words.single.lang, equals('en'));
      expect(parsed.toSummaryLine(), contains('fb=always_both'));
      expect(parsed.toSummaryLine(), contains('parent=parent_run'));
      expect(parsed.toSummaryLine(), contains('mic=VOICE_COMMUNICATION'));
    });

    test('RunStorage saves/loads VAD segments and resolves parent audioRunId WAV', () async {
      final tmp = Directory.systemTemp.createTempSync('vad_cache_test_');
      try {
        final storage = RunStorage(tmp);
        final parentWav = storage.recordedWavFile('parent_1');
        parentWav.parent.createSync(recursive: true);
        parentWav.writeAsBytesSync([0, 1, 2, 3]);

        await storage.saveVadSegments('parent_1', const [
          VadSegmentRange(startSample: 0, lengthSamples: 32000),
          VadSegmentRange(startSample: 48000, lengthSamples: 16000),
        ]);
        final loaded = await storage.loadVadSegments('parent_1');
        expect(loaded?.length, equals(2));
        expect(loaded![1].startSec, closeTo(3.0, 1e-6));

        expect(
          storage.resolvePlaybackWav('child_2', audioRunId: 'parent_1'),
          equals(p.normalize(parentWav.path)),
        );
      } finally {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      }
    });
  });
}
