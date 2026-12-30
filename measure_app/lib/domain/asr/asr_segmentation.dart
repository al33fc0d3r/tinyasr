import 'dart:math' as math;

import '../models/transcript_models.dart';

/// Raw speech interval emitted by Silero VAD (sample indices at [sampleRate]).
class VadSegmentRange {
  const VadSegmentRange({
    required this.startSample,
    required this.lengthSamples,
    this.sampleRate = 16000,
  });

  final int startSample;
  final int lengthSamples;
  final int sampleRate;

  double get startSec => startSample / sampleRate;
  double get endSec => (startSample + lengthSamples) / sampleRate;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'startSample': startSample,
        'lengthSamples': lengthSamples,
        'sampleRate': sampleRate,
      };

  factory VadSegmentRange.fromJson(Map<String, dynamic> json) => VadSegmentRange(
        startSample: (json['startSample'] as num).toInt(),
        lengthSamples: (json['lengthSamples'] as num).toInt(),
        sampleRate: (json['sampleRate'] as num?)?.toInt() ?? 16000,
      );
}

/// Prepared ASR segment carrying both unpadded speech [coreStart]/[coreEnd]
/// and clamped padded audio bounds [paddedStart]/[paddedEnd].
class AsrSegment {
  const AsrSegment({
    required this.index,
    required this.coreStart,
    required this.coreEnd,
    required this.paddedStart,
    required this.paddedEnd,
  });

  final int index;
  final double coreStart;
  final double coreEnd;
  final double paddedStart;
  final double paddedEnd;

  double get coreDurationSec => (coreEnd - coreStart).clamp(0.0, double.infinity);
  double get paddedDurationSec =>
      (paddedEnd - paddedStart).clamp(0.0, double.infinity);

  int startSample(int sampleRate) => (paddedStart * sampleRate).round();

  int lengthSamples(int sampleRate, {int? totalFrames}) {
    final s = startSample(sampleRate);
    var e = (paddedEnd * sampleRate).round();
    if (totalFrames != null && e > totalFrames) e = totalFrames;
    return (e - s).clamp(0, totalFrames ?? (e - s));
  }
}

class _MergedPiece {
  _MergedPiece(this.subIntervals);

  /// Original sorted non-overlapping speech intervals `[start, end]` inside this piece.
  final List<(double, double)> subIntervals;

  double get start => subIntervals.first.$1;
  double get end => subIntervals.last.$2;
  double get duration => end - start;
}

/// Builds ASR segments from raw Silero VAD segments:
/// 1. Sort & clamp to `[0, audioDurationSec]`.
/// 2. Merge consecutive segments separated by gaps strictly under [mergeGapSec] (0.5 s).
/// 3. Recursively split any segment longer than [maxSegmentSec] (20 s) at its
///    largest internal gap, or at `start + maxSegmentSec` if no internal gap exists.
/// 4. Pad each segment by [padSec] (0.2 s) on both sides, clamped to `[0, audioDurationSec]`.
List<AsrSegment> buildAsrSegments(
  List<VadSegmentRange> rawSegments, {
  required double audioDurationSec,
  double mergeGapSec = 0.5,
  double maxSegmentSec = 20.0,
  double padSec = 0.2,
}) {
  if (audioDurationSec <= 0 || rawSegments.isEmpty) return const [];

  final clamped = <(double, double)>[];
  for (final r in rawSegments) {
    final s = r.startSec.clamp(0.0, audioDurationSec);
    final e = r.endSec.clamp(0.0, audioDurationSec);
    if (e > s) clamped.add((s, e));
  }
  if (clamped.isEmpty) return const [];
  clamped.sort((a, b) => a.$1.compareTo(b.$1));

  // Step 1: Merge gaps < mergeGapSec while preserving internal sub-intervals.
  final merged = <_MergedPiece>[
    _MergedPiece([clamped.first]),
  ];
  for (var i = 1; i < clamped.length; i++) {
    final cur = clamped[i];
    final prevPiece = merged.last;
    final gap = cur.$1 - prevPiece.end;
    if (gap < mergeGapSec) {
      if (cur.$2 > prevPiece.end) {
        if (gap <= 0) {
          final last = prevPiece.subIntervals.removeLast();
          prevPiece.subIntervals.add((last.$1, math.max(last.$2, cur.$2)));
        } else {
          prevPiece.subIntervals.add(cur);
        }
      }
    } else {
      merged.add(_MergedPiece([cur]));
    }
  }

  // Step 2: Split any piece > maxSegmentSec at its largest internal gap, or hard-split.
  final finalPieces = <(double, double)>[];
  void splitPiece(_MergedPiece piece) {
    if (piece.duration <= maxSegmentSec + 1e-9) {
      finalPieces.add((piece.start, piece.end));
      return;
    }

    if (piece.subIntervals.length > 1) {
      var bestGapIdx = -1;
      var bestGap = -1.0;
      for (var i = 0; i < piece.subIntervals.length - 1; i++) {
        final gap = piece.subIntervals[i + 1].$1 - piece.subIntervals[i].$2;
        if (gap > bestGap) {
          bestGap = gap;
          bestGapIdx = i;
        }
      }
      if (bestGapIdx >= 0 && bestGap > 0) {
        splitPiece(_MergedPiece(piece.subIntervals.sublist(0, bestGapIdx + 1)));
        splitPiece(_MergedPiece(piece.subIntervals.sublist(bestGapIdx + 1)));
        return;
      }
    }

    // No internal gap: hard-split at start + maxSegmentSec.
    final splitAt = piece.start + maxSegmentSec;
    final leftSubs = <(double, double)>[];
    final rightSubs = <(double, double)>[];
    for (final (s, e) in piece.subIntervals) {
      if (e <= splitAt) {
        leftSubs.add((s, e));
      } else if (s >= splitAt) {
        rightSubs.add((s, e));
      } else {
        leftSubs.add((s, splitAt));
        rightSubs.add((splitAt, e));
      }
    }
    if (leftSubs.isEmpty || rightSubs.isEmpty) {
      // Degenerate numerical guard.
      finalPieces.add((piece.start, splitAt));
      if (piece.end > splitAt) {
        splitPiece(_MergedPiece([(splitAt, piece.end)]));
      }
      return;
    }
    splitPiece(_MergedPiece(leftSubs));
    splitPiece(_MergedPiece(rightSubs));
  }

  for (final piece in merged) {
    splitPiece(piece);
  }

  // Step 3: Pad each segment by padSec, clamped to [0, audioDurationSec].
  return [
    for (var i = 0; i < finalPieces.length; i++)
      AsrSegment(
        index: i,
        coreStart: finalPieces[i].$1,
        coreEnd: finalPieces[i].$2,
        paddedStart: math.max(0.0, finalPieces[i].$1 - padSec),
        paddedEnd: math.min(audioDurationSec, finalPieces[i].$2 + padSec),
      ),
  ];
}

class FallbackDecision {
  const FallbackDecision({
    required this.choice,
    required this.reason,
  });

  /// `'ml'` or `'en'`.
  final String choice;

  /// One of `'ml_ok'`, `'en_better'`, `'en_not_better'`, `'too_short'`.
  final String reason;
}

/// Returns whether the English model should be run for a segment after `ml`.
bool shouldRunEnglishFallback({
  required String mode,
  required double segmentDurationSec,
  required int mlWordCount,
  double minSegmentDurationSec = 1.5,
  double minWordsPerSec = 0.7,
}) {
  if (mode == 'off') return false;
  if (mode == 'always_both') return true;
  if (segmentDurationSec < minSegmentDurationSec) return false;
  final wps = segmentDurationSec > 0 ? mlWordCount / segmentDurationSec : 0.0;
  return wps < minWordsPerSec;
}

/// Chooses between `ml` and `en` output for a segment under the brief's rules.
///
/// Pass `enWordCount == null` when the English model was not run.
FallbackDecision pickAsrModel({
  required String mode,
  required double segmentDurationSec,
  required int mlWordCount,
  int? enWordCount,
  double minSegmentDurationSec = 1.5,
  double minWordsPerSec = 0.7,
  double minWordRatio = 1.5,
}) {
  if (enWordCount == null) {
    if (mode == 'auto' && segmentDurationSec < minSegmentDurationSec) {
      return const FallbackDecision(choice: 'ml', reason: 'too_short');
    }
    return const FallbackDecision(choice: 'ml', reason: 'ml_ok');
  }
  final enIsBetter = enWordCount > 0 && enWordCount >= minWordRatio * mlWordCount;
  if (enIsBetter) {
    return const FallbackDecision(choice: 'en', reason: 'en_better');
  }
  return const FallbackDecision(choice: 'ml', reason: 'en_not_better');
}

/// Shifts word times from segment-local seconds (relative to [segment.paddedStart])
/// to absolute recording seconds, tags each word with [lang], and drops words
/// that belong to the overlapping padding zone of a neighbouring segment.
List<AsrWord> shiftAndFilterSegmentWords({
  required List<AsrWord> words,
  required AsrSegment segment,
  required String lang,
  AsrSegment? prevSegment,
  AsrSegment? nextSegment,
}) {
  if (words.isEmpty) return const [];

  final overlapPrev =
      prevSegment != null && segment.paddedStart < prevSegment.paddedEnd;
  final overlapNext =
      nextSegment != null && segment.paddedEnd > nextSegment.paddedStart;

  // Midpoint between neighbouring core edges gives a strict partition when paddings overlap:
  // words < prevBound belong to prevSegment; words >= nextBound belong to nextSegment.
  final prevBound = overlapPrev
      ? 0.5 * (prevSegment.coreEnd + segment.coreStart)
      : double.negativeInfinity;
  final nextBound = overlapNext
      ? 0.5 * (segment.coreEnd + nextSegment.coreStart)
      : double.infinity;

  final out = <AsrWord>[];
  for (final w in words) {
    final absStart = segment.paddedStart + w.start;
    final absEnd = segment.paddedStart + w.end;
    final mid = 0.5 * (absStart + absEnd);

    if (overlapPrev && (absEnd <= prevSegment.coreEnd || mid < prevBound)) {
      continue;
    }
    if (overlapNext && (absStart >= nextSegment.coreStart || mid >= nextBound)) {
      continue;
    }
    out.add(
      AsrWord(
        text: w.text,
        start: absStart,
        end: absEnd,
        join: w.join,
        speaker: w.speaker,
        lang: lang,
      ),
    );
  }
  return out;
}
