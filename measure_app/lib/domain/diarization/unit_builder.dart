import 'dart:typed_data';

import '../models/transcript_models.dart';
import 'vector_math.dart';

/// Builds window sample ranges for a single VAD speech segment.
///
/// Matches the brief:
/// - Segment <= 2.25 s -> 1 window covering the entire segment.
/// - Longer segments -> 1.5 s windows with 0.75 s hop (plus final tail window
///   aligned to segment end so trailing speech is covered).
List<WindowSpan> buildWindowsForSegment({
  required int segmentIndex,
  required int segmentStartSample,
  required int segmentLengthSamples,
  int sampleRate = 16000,
}) {
  if (segmentLengthSamples <= 0) return const [];
  final singleWindowMax = (2.25 * sampleRate).round(); // 36,000 samples
  final windowLen = (1.5 * sampleRate).round(); // 24,000 samples
  final hopLen = (0.75 * sampleRate).round(); // 12,000 samples

  if (segmentLengthSamples <= singleWindowMax) {
    return [
      WindowSpan(
        segmentIndex: segmentIndex,
        startSample: segmentStartSample,
        endSample: segmentStartSample + segmentLengthSamples,
      ),
    ];
  }

  final spans = <WindowSpan>[];
  var pos = 0;
  var lastStart = -1;
  while (pos + windowLen <= segmentLengthSamples) {
    spans.add(
      WindowSpan(
        segmentIndex: segmentIndex,
        startSample: segmentStartSample + pos,
        endSample: segmentStartSample + pos + windowLen,
      ),
    );
    lastStart = pos;
    pos += hopLen;
  }

  // Cover trailing remainder if the last full window did not reach segment end.
  final tailStart = segmentLengthSamples - windowLen;
  if (tailStart > lastStart && lastStart + windowLen < segmentLengthSamples) {
    spans.add(
      WindowSpan(
        segmentIndex: segmentIndex,
        startSample: segmentStartSample + tailStart,
        endSample: segmentStartSample + segmentLengthSamples,
      ),
    );
  }
  return spans;
}

/// Groups consecutive window embeddings within each VAD segment into speaker
/// units, starting a new unit whenever adjacent cosine similarity falls below
/// [splitSimilarityThreshold] (default 0.5).
///
/// Each unit's embedding is the L2-normalised mean of its member windows; its
/// span runs from its first window's start to its last window's end.
List<SpeakerUnit> buildUnitsFromWindows(
  List<WindowEmbedding> windows, {
  double splitSimilarityThreshold = 0.5,
}) {
  if (windows.isEmpty) return const [];

  // Preserve segment grouping order and time order inside each segment.
  final bySegment = <int, List<WindowEmbedding>>{};
  for (final w in windows) {
    bySegment.putIfAbsent(w.segmentIndex, () => []).add(w);
  }
  final segKeys = bySegment.keys.toList()..sort();

  final units = <SpeakerUnit>[];
  var nextUnitId = 0;

  for (final segIdx in segKeys) {
    final segWins = bySegment[segIdx]!..sort((a, b) => a.start.compareTo(b.start));
    var group = <WindowEmbedding>[segWins.first];

    void flushGroup() {
      if (group.isEmpty) return;
      final mean = meanVector(group.map((w) => w.embedding).toList(growable: false));
      final emb = l2NormalizeF32(mean);
      units.add(
        SpeakerUnit(
          id: nextUnitId++,
          segmentIndex: segIdx,
          start: group.first.start,
          end: group.last.end,
          embedding: emb,
          windowCount: group.length,
        ),
      );
      group = <WindowEmbedding>[];
    }

    for (var i = 1; i < segWins.length; i++) {
      final prev = segWins[i - 1];
      final curr = segWins[i];
      final sim = cosineSimilarity(prev.embedding, curr.embedding);
      if (sim < splitSimilarityThreshold) {
        flushGroup();
      }
      group.add(curr);
    }
    flushGroup();
  }

  return units;
}
