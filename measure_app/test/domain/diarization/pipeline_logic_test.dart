import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:measure_app/domain/diarization/attribution.dart';
import 'package:measure_app/domain/diarization/unit_builder.dart';
import 'package:measure_app/domain/models/transcript_models.dart';
import 'package:measure_app/domain/parsing/tinyasr_parser.dart';

Float32List _basis(int idx) {
  final v = Float32List(8);
  v[idx] = 1.0;
  return v;
}

void main() {
  group('buildWindowsForSegment', () {
    test('segment <= 2.25 s produces one window', () {
      final wins = buildWindowsForSegment(
        segmentIndex: 0,
        segmentStartSample: 16000,
        segmentLengthSamples: (2.25 * 16000).round(),
      );
      expect(wins.length, equals(1));
      expect(wins.first.startSample, equals(16000));
      expect(wins.first.endSample, equals(16000 + 36000));
    });

    test('segment > 2.25 s uses 1.5 s windows at 0.75 s hop and covers tail', () {
      final wins = buildWindowsForSegment(
        segmentIndex: 1,
        segmentStartSample: 0,
        segmentLengthSamples: 40000, // 2.5 s
      );
      expect(wins.length, equals(3));
      expect(wins[0].startSample, equals(0));
      expect(wins[0].endSample, equals(24000));
      expect(wins[1].startSample, equals(12000));
      expect(wins[1].endSample, equals(36000));
      expect(wins[2].startSample, equals(16000));
      expect(wins[2].endSample, equals(40000));
    });
  });

  group('buildUnitsFromWindows', () {
    test('splits unit when adjacent cosine similarity < 0.5', () {
      final windows = <WindowEmbedding>[
        WindowEmbedding(segmentIndex: 0, start: 0.0, end: 1.5, embedding: _basis(0)),
        WindowEmbedding(segmentIndex: 0, start: 0.75, end: 2.25, embedding: _basis(0)),
        // Orthogonal window -> cosine sim 0.0 < 0.5 -> new unit!
        WindowEmbedding(segmentIndex: 0, start: 1.5, end: 3.0, embedding: _basis(1)),
        WindowEmbedding(segmentIndex: 0, start: 2.25, end: 3.75, embedding: _basis(1)),
        // Different VAD segment -> always starts a new unit even if identical vector.
        WindowEmbedding(segmentIndex: 1, start: 5.0, end: 6.5, embedding: _basis(1)),
      ];

      final units = buildUnitsFromWindows(windows);
      expect(units.length, equals(3));
      expect(units[0].start, equals(0.0));
      expect(units[0].end, equals(2.25));
      expect(units[0].windowCount, equals(2));
      expect(units[1].start, equals(1.5));
      expect(units[1].end, equals(3.75));
      expect(units[2].start, equals(5.0));
      expect(units[2].end, equals(6.5));
    });
  });

  group('attributeWordsToSpeakers', () {
    test('picks max-overlap speaker and nearest unit when no overlap exists', () {
      final segments = <SpeakerSegment>[
        const SpeakerSegment(start: 1.0, end: 3.0, speaker: 0),
        const SpeakerSegment(start: 3.2, end: 6.0, speaker: 1),
      ];
      final words = <AsrWord>[
        const AsrWord(text: 'overlap0', start: 1.5, end: 2.5),
        const AsrWord(text: 'mostly1', start: 2.8, end: 4.0),
        const AsrWord(text: 'before0', start: 0.1, end: 0.4), // no overlap -> nearest 0
        const AsrWord(text: 'after1', start: 7.0, end: 7.5), // no overlap -> nearest 1
      ];

      final attributed = attributeWordsToSpeakers(words, segments);
      expect(attributed.map((w) => w.speaker).toList(), equals([0, 1, 0, 1]));
    });
  });

  group('buildTranscriptTurns and formatting', () {
    test('splits turns on speaker change and >2s pauses, respects join flag', () {
      final words = <AsrWord>[
        const AsrWord(text: 'ഇന്നത്തെ', start: 0.0, end: 0.5, speaker: 0),
        const AsrWord(text: 'budget', start: 0.6, end: 1.0, speaker: 0),
        // 2.5 s pause -> new turn for same speaker
        const AsrWord(text: 'തുടങ്ങാം', start: 3.5, end: 4.0, speaker: 0),
        const AsrWord(text: '!', start: 4.0, end: 4.1, join: true, speaker: 0),
        const AsrWord(text: 'Okay', start: 4.2, end: 4.7, speaker: 1),
      ];
      final turns = buildTranscriptTurns(words, {0: 'Speaker 1', 1: 'Speaker 2'});
      expect(turns.length, equals(3));
      expect(turns[0].text, equals('ഇന്നത്തെ budget'));
      expect(turns[1].text, equals('തുടങ്ങാം!'));
      expect(turns[2].text, equals('Okay'));

      final plain = formatTurnsPlainText(turns);
      expect(
        plain,
        equals(
          '[Speaker 1] 00:00  ഇന്നത്തെ budget\n'
          '[Speaker 1] 00:03  തുടങ്ങാം!\n'
          '[Speaker 2] 00:04  Okay',
        ),
      );
    });
  });

  group('writeRttm', () {
    test('writes NIST RTTM lines sorted by start time', () {
      final rttm = writeRttm('meeting 1', const [
        SpeakerSegment(start: 4.5, end: 6.25, speaker: 1),
        SpeakerSegment(start: 0.0, end: 2.0, speaker: 0),
      ]);
      expect(
        rttm,
        equals(
          'SPEAKER meeting_1 1 0.000 2.000 <NA> <NA> spk0 <NA> <NA>\n'
          'SPEAKER meeting_1 1 4.500 1.750 <NA> <NA> spk1 <NA> <NA>\n',
        ),
      );
    });
  });

  group('parseTinyAsrWordsJson', () {
    test('parses Malayalam + Latin words including join flag', () {
      const raw =
          '[{"text":"ശരി,","start":0.52,"end":0.90},{"text":"budget","start":1.00,"end":1.42},{"text":"!","start":1.42,"end":1.50,"join":true}]';
      final words = parseTinyAsrWordsJson(raw);
      expect(words.length, equals(3));
      expect(words[0].text, equals('ശരി,'));
      expect(words[1].text, equals('budget'));
      expect(words[2].join, isTrue);
      expect(words[2].end, closeTo(1.50, 1e-6));
    });

    test('handles empty output and rejects non-array JSON', () {
      expect(parseTinyAsrWordsJson('  '), isEmpty);
      expect(() => parseTinyAsrWordsJson('{"oops":1}'), throwsFormatException);
    });
  });
}
