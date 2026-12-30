import 'dart:math' as math;

import '../models/transcript_models.dart';

/// Assigns each word to the speaker whose segment overlaps it most in time;
/// words with no overlap receive the nearest segment's speaker in time.
List<AsrWord> attributeWordsToSpeakers(
  List<AsrWord> words,
  List<SpeakerSegment> segments,
) {
  if (words.isEmpty) return const [];
  if (segments.isEmpty) return words;

  final sortedSegs = List<SpeakerSegment>.from(segments)
    ..sort((a, b) => a.start.compareTo(b.start));

  final out = <AsrWord>[];
  for (final word in words) {
    var bestOverlap = 0.0;
    int? bestSpeaker;

    for (final seg in sortedSegs) {
      final overlap = math.min(word.end, seg.end) - math.max(word.start, seg.start);
      if (overlap > bestOverlap) {
        bestOverlap = overlap;
        bestSpeaker = seg.speaker;
      }
    }

    if (bestSpeaker == null) {
      // No overlap: choose nearest unit in time (gap distance, then midpoint).
      final wordMid = 0.5 * (word.start + word.end);
      var bestGap = double.infinity;
      var bestMidDist = double.infinity;
      for (final seg in sortedSegs) {
        final gap = math.max(0.0, math.max(word.start - seg.end, seg.start - word.end));
        final segMid = 0.5 * (seg.start + seg.end);
        final midDist = (wordMid - segMid).abs();
        if (gap < bestGap - 1e-9 || ((gap - bestGap).abs() <= 1e-9 && midDist < bestMidDist)) {
          bestGap = gap;
          bestMidDist = midDist;
          bestSpeaker = seg.speaker;
        }
      }
    }

    out.add(word.copyWith(speaker: bestSpeaker));
  }
  return out;
}

/// Joins consecutive words from the same speaker into turns, splitting whenever
/// the speaker changes or the silence gap exceeds [maxPauseSec] (default 2.0 s).
List<TranscriptTurn> buildTranscriptTurns(
  List<AsrWord> words,
  Map<int, String> speakerLabels, {
  double maxPauseSec = 2.0,
}) {
  if (words.isEmpty) return const [];

  final turns = <TranscriptTurn>[];
  var curSpeaker = words.first.speaker ?? -1;
  var curStart = words.first.start;
  var curEnd = words.first.end;
  final curBuf = StringBuffer(words.first.text);
  final curLangs = <String>{
    if (words.first.lang != null) words.first.lang!.toLowerCase(),
  };

  String? resolveModelTag(Set<String> langs) {
    final hasMl = langs.contains('ml');
    final hasEn = langs.contains('en');
    if (hasMl && hasEn) return 'ML+EN';
    if (hasMl) return 'ML';
    if (hasEn) return 'EN';
    if (langs.isEmpty) return null;
    return langs.map((l) => l.toUpperCase()).join('+');
  }

  void flush() {
    final text = curBuf.toString().trim();
    if (text.isEmpty) return;
    final label = speakerLabels[curSpeaker] ??
        (curSpeaker >= 0 ? 'Speaker ${curSpeaker + 1}' : 'Unknown');
    turns.add(
      TranscriptTurn(
        speaker: curSpeaker,
        label: label,
        start: curStart,
        end: curEnd,
        text: text,
        modelTag: resolveModelTag(curLangs),
      ),
    );
  }

  for (var i = 1; i < words.length; i++) {
    final w = words[i];
    final spk = w.speaker ?? -1;
    final gap = w.start - curEnd;
    if (spk != curSpeaker || gap > maxPauseSec) {
      flush();
      curSpeaker = spk;
      curStart = w.start;
      curEnd = w.end;
      curBuf
        ..clear()
        ..write(w.text);
      curLangs.clear();
      if (w.lang != null) curLangs.add(w.lang!.toLowerCase());
    } else {
      if (!w.join && curBuf.isNotEmpty) {
        curBuf.write(' ');
      }
      curBuf.write(w.text);
      if (w.end > curEnd) curEnd = w.end;
      if (w.lang != null) curLangs.add(w.lang!.toLowerCase());
    }
  }
  flush();
  return turns;
}

/// Formats turns as plain text lines: `[Speaker 1] 00:12  text…`.
String formatTurnsPlainText(List<TranscriptTurn> turns) {
  final buf = StringBuffer();
  for (final t in turns) {
    buf.writeln('[${t.label}] ${formatTimestampMmSs(t.start)}  ${t.text}');
  }
  return buf.toString().trimRight();
}

/// Formats seconds as `MM:SS` (or `H:MM:SS` when >= 1 hour).
String formatTimestampMmSs(double seconds) {
  final total = seconds.isFinite && seconds > 0 ? seconds.floor() : 0;
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  final mm = m.toString().padLeft(2, '0');
  final ss = s.toString().padLeft(2, '0');
  return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
}

/// Writes RTTM lines per the NIST format specified in the brief:
/// `SPEAKER <file> 1 <start> <dur> <NA> <NA> spk<N> <NA> <NA>`
String writeRttm(String fileId, List<SpeakerSegment> segments) {
  final sanitizedId = fileId.replaceAll(RegExp(r'\s+'), '_');
  final sorted = List<SpeakerSegment>.from(segments)
    ..sort((a, b) => a.start.compareTo(b.start));
  final buf = StringBuffer();
  for (final seg in sorted) {
    final start = seg.start.clamp(0.0, double.infinity).toStringAsFixed(3);
    final dur = seg.dur.toStringAsFixed(3);
    buf.writeln(
      'SPEAKER $sanitizedId 1 $start $dur <NA> <NA> spk${seg.speaker} <NA> <NA>',
    );
  }
  return buf.toString();
}
