import 'dart:typed_data';

class AsrWord {
  const AsrWord({
    required this.text,
    required this.start,
    required this.end,
    this.join = false,
    this.speaker,
    this.lang,
  });

  final String text;
  final double start;
  final double end;
  final bool join;
  final int? speaker;
  /// Model language code that produced this word (`'ml'` or `'en'`), if known.
  final String? lang;

  AsrWord copyWith({int? speaker, String? lang}) => AsrWord(
        text: text,
        start: start,
        end: end,
        join: join,
        speaker: speaker ?? this.speaker,
        lang: lang ?? this.lang,
      );

  Map<String, dynamic> toJson({bool redactText = false}) => <String, dynamic>{
        'text': redactText ? '[REDACTED]' : text,
        'start': double.parse(start.toStringAsFixed(3)),
        'end': double.parse(end.toStringAsFixed(3)),
        if (join) 'join': true,
        if (speaker != null) 'speaker': speaker,
        if (lang != null) 'lang': lang,
      };

  factory AsrWord.fromJson(Map<String, dynamic> json) {
    final textVal = json['text'];
    final startVal = json['start'];
    final endVal = json['end'];
    if (textVal is! String || startVal is! num || endVal is! num) {
      throw FormatException('Invalid ASR word JSON: $json');
    }
    return AsrWord(
      text: textVal,
      start: startVal.toDouble(),
      end: endVal.toDouble(),
      join: json['join'] as bool? ?? false,
      speaker: (json['speaker'] as num?)?.toInt(),
      lang: json['lang'] as String?,
    );
  }
}

class WindowSpan {
  const WindowSpan({
    required this.segmentIndex,
    required this.startSample,
    required this.endSample,
  });

  final int segmentIndex;
  final int startSample;
  final int endSample;

  double startSec(int sampleRate) => startSample / sampleRate;
  double endSec(int sampleRate) => endSample / sampleRate;
  int get lengthSamples => endSample - startSample;
}

class WindowEmbedding {
  const WindowEmbedding({
    required this.segmentIndex,
    required this.start,
    required this.end,
    required this.embedding,
  });

  final int segmentIndex;
  final double start;
  final double end;
  final Float32List embedding;
}

class SpeakerUnit {
  const SpeakerUnit({
    required this.id,
    required this.segmentIndex,
    required this.start,
    required this.end,
    required this.embedding,
    this.windowCount = 1,
  });

  final int id;
  final int segmentIndex;
  final double start;
  final double end;
  final Float32List embedding;
  final int windowCount;

  double get dur => (end - start).clamp(0.0, double.infinity);

  Map<String, dynamic> toMetaJson() => <String, dynamic>{
        'id': id,
        'segmentIndex': segmentIndex,
        'start': start,
        'end': end,
        'windowCount': windowCount,
      };
}

class SpeakerSegment {
  const SpeakerSegment({
    required this.start,
    required this.end,
    required this.speaker,
  });

  final double start;
  final double end;
  final int speaker;

  double get dur => (end - start).clamp(0.0, double.infinity);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'start': double.parse(start.toStringAsFixed(3)),
        'end': double.parse(end.toStringAsFixed(3)),
        'speaker': speaker,
      };

  factory SpeakerSegment.fromJson(Map<String, dynamic> json) => SpeakerSegment(
        start: (json['start'] as num).toDouble(),
        end: (json['end'] as num).toDouble(),
        speaker: (json['speaker'] as num).toInt(),
      );
}

class SpeakerSampleClip {
  const SpeakerSampleClip({
    required this.label,
    required this.start,
    required this.end,
  });

  final String label;
  final double start;
  final double end;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'label': label,
        'start': double.parse(start.toStringAsFixed(3)),
        'end': double.parse(end.toStringAsFixed(3)),
      };

  factory SpeakerSampleClip.fromJson(Map<String, dynamic> json) =>
      SpeakerSampleClip(
        label: json['label'] as String? ?? 'clip',
        start: (json['start'] as num).toDouble(),
        end: (json['end'] as num).toDouble(),
      );
}

class SpeakerInfo {
  const SpeakerInfo({
    required this.id,
    required this.label,
    required this.totalSpeechSec,
    required this.sharePct,
    required this.unitCount,
    required this.samples,
  });

  final int id;
  final String label;
  final double totalSpeechSec;
  final double sharePct;
  final int unitCount;
  final List<SpeakerSampleClip> samples;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'label': label,
        'totalSpeechSec': double.parse(totalSpeechSec.toStringAsFixed(3)),
        'sharePct': double.parse(sharePct.toStringAsFixed(2)),
        'unitCount': unitCount,
        'samples': samples.map((s) => s.toJson()).toList(),
      };

  factory SpeakerInfo.fromJson(Map<String, dynamic> json) => SpeakerInfo(
        id: (json['id'] as num).toInt(),
        label: json['label'] as String,
        totalSpeechSec: (json['totalSpeechSec'] as num).toDouble(),
        sharePct: (json['sharePct'] as num?)?.toDouble() ?? 0.0,
        unitCount: (json['unitCount'] as num?)?.toInt() ?? 0,
        samples: (json['samples'] as List<dynamic>? ?? const [])
            .map((e) => SpeakerSampleClip.fromJson(e as Map<String, dynamic>))
            .toList(),
      );
}

class TranscriptTurn {
  const TranscriptTurn({
    required this.speaker,
    required this.label,
    required this.start,
    required this.end,
    required this.text,
    this.modelTag,
  });

  final int speaker;
  final String label;
  final double start;
  final double end;
  final String text;
  /// `'ML'`, `'EN'`, or `'ML+EN'` when word model origins are known.
  final String? modelTag;
}
