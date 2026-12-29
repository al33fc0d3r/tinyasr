import 'dart:typed_data';

import '../models/run_models.dart';
import '../models/transcript_models.dart';
import 'vector_math.dart';

class ClusteringOutput {
  const ClusteringOutput({
    required this.unitSpeakers,
    required this.speakers,
    required this.segments,
    required this.stats,
  });

  /// Maps `unit.id` (index into input `units`) -> final global speaker ID (`0..K-1`).
  final Map<int, int> unitSpeakers;
  final List<SpeakerInfo> speakers;
  final List<SpeakerSegment> segments;
  final ClusteringStats stats;
}

class _Cluster {
  _Cluster({
    required this.memberIndices,
    required this.weightedSum,
    required this.weight,
  });

  final List<int> memberIndices;
  final Float64List weightedSum;
  double weight;

  Float32List normalizedCentroid() {
    final v = Float32List(weightedSum.length);
    for (var i = 0; i < weightedSum.length; i++) {
      v[i] = weightedSum[i];
    }
    return l2NormalizeF32(v);
  }
}

/// Runs the two-stage speaker clustering algorithm specified in the brief:
///
/// a. Optional centring (`e = l2norm(e - mean(e))`, default OFF).
/// b. Cluster only "big" units (`dur >= 1.0 s`); assign smaller units in step e.
/// c. Split big units into 300-second chunks by `start`. Within each chunk, run
///    average-linkage agglomerative clustering on cosine distance, cut at
///    `0.7 * threshold`. Store duration-weighted centroids and weights.
/// d. Global centroid merge: repeatedly merge closest pair of sub-cluster
///    centroids (cosine distance of L2-normalised centroids) while distance <= `threshold`.
/// e. Clean-up: dissolve clusters with < 8.0 s total speech (if none reaches 8 s,
///    keep only the largest). Reassign dissolved and small units to the nearest
///    kept cluster by highest dot product with L2-normalised mean embedding.
/// f. Optional `maxK` upper bound: while more than `maxK` clusters remain, merge
///    closest pair of kept clusters (duration-weighted centroids) and reassign.
ClusteringOutput clusterUnits(
  List<SpeakerUnit> units, {
  double threshold = 0.35,
  bool centering = false,
  int? maxK,
  double minBigUnitDurSec = 1.0,
  double chunkSizeSec = 300.0,
  double minClusterSpeechSec = 8.0,
}) {
  final sw = Stopwatch()..start();
  if (units.isEmpty) {
    sw.stop();
    return ClusteringOutput(
      unitSpeakers: const {},
      speakers: const [],
      segments: const [],
      stats: ClusteringStats(
        threshold: threshold,
        centering: centering,
        maxK: maxK,
        totalUnits: 0,
        bigUnits: 0,
        smallUnits: 0,
        subClustersBeforeGlobalMerge: 0,
        clustersBeforeCleanup: 0,
        clustersAfterCleanup: 0,
        clustersFinal: 0,
        capApplied: false,
        forcedMerges: 0,
        wallSec: sw.elapsedMicroseconds / 1e6,
      ),
    );
  }

  final dim = units.first.embedding.length;

  // Step a: Optional centring across all units (default off).
  final rawEmbs = units.map((u) => l2NormalizeF32(u.embedding)).toList(growable: false);
  final embs = centering ? centerEmbeddings(rawEmbs) : rawEmbs;

  // Step b: Separate big units (dur >= 1.0 s) and small units.
  final bigIndices = <int>[];
  final smallIndices = <int>[];
  for (var i = 0; i < units.length; i++) {
    if (units[i].dur >= minBigUnitDurSec) {
      bigIndices.add(i);
    } else {
      smallIndices.add(i);
    }
  }
  // Edge case: very short clip where every unit is < 1.0 s -> cluster all units.
  final clusteringIndices = bigIndices.isNotEmpty ? bigIndices : List<int>.generate(units.length, (i) => i);
  final assignedLaterIndices = bigIndices.isNotEmpty ? smallIndices : <int>[];

  // Step c: Bucket big units into 300 s chunks by `start` and run average-linkage.
  final chunks = <int, List<int>>{};
  for (final idx in clusteringIndices) {
    final bucket = (units[idx].start / chunkSizeSec).floor();
    chunks.putIfAbsent(bucket, () => []).add(idx);
  }

  final subClusters = <_Cluster>[];
  final chunkCut = 0.7 * threshold;
  final sortedBuckets = chunks.keys.toList()..sort();

  for (final bucket in sortedBuckets) {
    final members = chunks[bucket]!;
    final localGroups = _averageLinkageCluster(members, embs, chunkCut);
    for (final g in localGroups) {
      final sum = Float64List(dim);
      var w = 0.0;
      for (final idx in g) {
        final dur = units[idx].dur;
        final e = embs[idx];
        for (var d = 0; d < dim; d++) {
          sum[d] += e[d] * dur;
        }
        w += dur;
      }
      subClusters.add(_Cluster(memberIndices: g, weightedSum: sum, weight: w));
    }
  }
  final subClusterCount = subClusters.length;

  // Step d: Global centroid merge (cosine distance of L2-normalised centroids <= threshold).
  final merged = List<_Cluster>.from(subClusters);
  while (merged.length > 1) {
    final norms = merged.map((c) => c.normalizedCentroid()).toList(growable: false);
    var bestI = -1;
    var bestJ = -1;
    var bestDist = double.infinity;

    for (var i = 0; i < merged.length; i++) {
      for (var j = i + 1; j < merged.length; j++) {
        final dist = (1.0 - dotProduct(norms[i], norms[j])).clamp(0.0, 2.0);
        if (dist < bestDist) {
          bestDist = dist;
          bestI = i;
          bestJ = j;
        }
      }
    }

    if (bestI < 0 || bestDist > threshold) break;
    final a = merged[bestI];
    final b = merged[bestJ];
    for (var d = 0; d < dim; d++) {
      a.weightedSum[d] += b.weightedSum[d];
    }
    a.weight += b.weight;
    a.memberIndices.addAll(b.memberIndices);
    merged.removeAt(bestJ);
  }
  final beforeCleanupCount = merged.length;

  // Step e: Clean-up — keep clusters with >= 8 s total speech (else largest only).
  final kept = <_Cluster>[];
  final dissolvedUnitIndices = <int>[...assignedLaterIndices];
  for (final c in merged) {
    if (c.weight >= minClusterSpeechSec) {
      kept.add(c);
    } else {
      dissolvedUnitIndices.addAll(c.memberIndices);
    }
  }

  if (kept.isEmpty && merged.isNotEmpty) {
    merged.sort((a, b) {
      final cmp = b.weight.compareTo(a.weight);
      return cmp != 0 ? cmp : b.memberIndices.length.compareTo(a.memberIndices.length);
    });
    kept.add(merged.first);
    dissolvedUnitIndices.clear();
    dissolvedUnitIndices.addAll(assignedLaterIndices);
    for (var i = 1; i < merged.length; i++) {
      dissolvedUnitIndices.addAll(merged[i].memberIndices);
    }
  }

  _assignUnitsToNearest(kept, dissolvedUnitIndices, units, embs, dim);
  final afterCleanupCount = kept.length;

  // Step f: Optional maxK upper bound (never split).
  var capApplied = false;
  var forcedMerges = 0;
  if (maxK != null && maxK >= 1 && kept.length > maxK) {
    capApplied = true;
    while (kept.length > maxK) {
      final norms = kept.map((c) => c.normalizedCentroid()).toList(growable: false);
      var bestI = -1;
      var bestJ = -1;
      var bestDist = double.infinity;
      for (var i = 0; i < kept.length; i++) {
        for (var j = i + 1; j < kept.length; j++) {
          final dist = (1.0 - dotProduct(norms[i], norms[j])).clamp(0.0, 2.0);
          if (dist < bestDist) {
            bestDist = dist;
            bestI = i;
            bestJ = j;
          }
        }
      }
      if (bestI < 0) break;
      final a = kept[bestI];
      final b = kept[bestJ];
      for (var d = 0; d < dim; d++) {
        a.weightedSum[d] += b.weightedSum[d];
      }
      a.weight += b.weight;
      a.memberIndices.addAll(b.memberIndices);
      kept.removeAt(bestJ);
      forcedMerges++;
    }
    // Reassign dissolved + small units against the updated merged prototypes.
    final coreSets = kept
        .map((c) => c.memberIndices.where((idx) => !dissolvedUnitIndices.contains(idx)).toList())
        .toList();
    // Ensure no cluster loses all core members when reassigning.
    if (coreSets.every((s) => s.isNotEmpty)) {
      for (var k = 0; k < kept.length; k++) {
        kept[k].memberIndices
          ..clear()
          ..addAll(coreSets[k]);
        kept[k].weight = coreSets[k].fold<double>(0.0, (acc, idx) => acc + units[idx].dur);
        kept[k].weightedSum.fillRange(0, dim, 0.0);
        for (final idx in coreSets[k]) {
          final dur = units[idx].dur;
          final e = embs[idx];
          for (var d = 0; d < dim; d++) {
            kept[k].weightedSum[d] += e[d] * dur;
          }
        }
      }
      _assignUnitsToNearest(kept, dissolvedUnitIndices, units, embs, dim);
    }
  }

  // Order final speakers by total speech time descending so Speaker 1 is largest.
  kept.sort((a, b) => b.weight.compareTo(a.weight));

  final totalSpeechAll = kept.fold<double>(0.0, (acc, c) => acc + c.weight);
  final unitSpeakers = <int, int>{};
  final speakers = <SpeakerInfo>[];
  final segments = <SpeakerSegment>[];

  for (var spkId = 0; spkId < kept.length; spkId++) {
    final c = kept[spkId];
    c.memberIndices.sort((a, b) => units[a].start.compareTo(units[b].start));
    for (final idx in c.memberIndices) {
      unitSpeakers[units[idx].id] = spkId;
      segments.add(
        SpeakerSegment(
          start: units[idx].start,
          end: units[idx].end,
          speaker: spkId,
        ),
      );
    }
    final samples = _pickSampleClips(c.memberIndices.map((i) => units[i]).toList(growable: false));
    final sharePct = totalSpeechAll > 0 ? (c.weight / totalSpeechAll) * 100.0 : 0.0;
    speakers.add(
      SpeakerInfo(
        id: spkId,
        label: 'Speaker ${spkId + 1}',
        totalSpeechSec: c.weight,
        sharePct: sharePct,
        unitCount: c.memberIndices.length,
        samples: samples,
      ),
    );
  }

  segments.sort((a, b) => a.start.compareTo(b.start));
  sw.stop();

  return ClusteringOutput(
    unitSpeakers: unitSpeakers,
    speakers: speakers,
    segments: segments,
    stats: ClusteringStats(
      threshold: threshold,
      centering: centering,
      maxK: maxK,
      totalUnits: units.length,
      bigUnits: bigIndices.length,
      smallUnits: smallIndices.length,
      subClustersBeforeGlobalMerge: subClusterCount,
      clustersBeforeCleanup: beforeCleanupCount,
      clustersAfterCleanup: afterCleanupCount,
      clustersFinal: kept.length,
      capApplied: capApplied,
      forcedMerges: forcedMerges,
      wallSec: sw.elapsedMicroseconds / 1e6,
    ),
  );
}

/// Assigns every index in [toAssign] to the kept cluster whose L2-normalised
/// unweighted mean embedding has the highest dot product.
void _assignUnitsToNearest(
  List<_Cluster> kept,
  List<int> toAssign,
  List<SpeakerUnit> units,
  List<Float32List> embs,
  int dim,
) {
  if (kept.isEmpty || toAssign.isEmpty) return;

  final prototypes = kept.map((c) {
    final members = c.memberIndices.map((i) => embs[i]).toList(growable: false);
    return l2NormalizeF32(meanVector(members));
  }).toList(growable: false);

  for (final idx in toAssign) {
    final e = embs[idx];
    var bestK = 0;
    var bestDot = -double.infinity;
    for (var k = 0; k < prototypes.length; k++) {
      final dot = dotProduct(e, prototypes[k]);
      if (dot > bestDot) {
        bestDot = dot;
        bestK = k;
      }
    }
    final target = kept[bestK];
    target.memberIndices.add(idx);
    final dur = units[idx].dur;
    target.weight += dur;
    for (var d = 0; d < dim; d++) {
      target.weightedSum[d] += e[d] * dur;
    }
  }
}

/// Average-linkage (UPGMA) agglomerative clustering on cosine distance, cut at
/// [cutDistance].
List<List<int>> _averageLinkageCluster(
  List<int> unitIndices,
  List<Float32List> embs,
  double cutDistance,
) {
  final n = unitIndices.length;
  if (n <= 1) {
    return unitIndices.isEmpty ? const [] : [List<int>.from(unitIndices)];
  }

  final groups = List<List<int>>.generate(n, (i) => [unitIndices[i]]);
  final sizes = List<int>.filled(n, 1);
  final active = List<bool>.filled(n, true);

  // Flattened upper/full symmetric distance matrix.
  final dist = Float64List(n * n);
  for (var i = 0; i < n; i++) {
    final ei = embs[unitIndices[i]];
    for (var j = i + 1; j < n; j++) {
      final d = cosineDistance(ei, embs[unitIndices[j]]);
      dist[i * n + j] = d;
      dist[j * n + i] = d;
    }
  }

  var remaining = n;
  while (remaining > 1) {
    var bestI = -1;
    var bestJ = -1;
    var bestD = double.infinity;

    for (var i = 0; i < n; i++) {
      if (!active[i]) continue;
      final row = i * n;
      for (var j = i + 1; j < n; j++) {
        if (!active[j]) continue;
        final d = dist[row + j];
        if (d < bestD) {
          bestD = d;
          bestI = i;
          bestJ = j;
        }
      }
    }

    if (bestI < 0 || bestD > cutDistance) break;

    final sizeI = sizes[bestI];
    final sizeJ = sizes[bestJ];
    final total = sizeI + sizeJ;

    // UPGMA update: d(I U J, k) = (|I|*d(I, k) + |J|*d(J, k)) / (|I| + |J|).
    for (var k = 0; k < n; k++) {
      if (!active[k] || k == bestI || k == bestJ) continue;
      final newD = (sizeI * dist[bestI * n + k] + sizeJ * dist[bestJ * n + k]) / total;
      dist[bestI * n + k] = newD;
      dist[k * n + bestI] = newD;
    }

    groups[bestI].addAll(groups[bestJ]);
    groups[bestJ].clear();
    sizes[bestI] = total;
    active[bestJ] = false;
    remaining--;
  }

  final out = <List<int>>[];
  for (var i = 0; i < n; i++) {
    if (active[i]) {
      out.add(groups[i]);
    }
  }
  return out;
}

/// Picks up to 3 representative playback sample clips (start, middle, end).
List<SpeakerSampleClip> _pickSampleClips(List<SpeakerUnit> sortedUnits) {
  if (sortedUnits.isEmpty) return const [];
  SpeakerSampleClip makeClip(String label, SpeakerUnit u) {
    final end = u.end > u.start + 4.0 ? u.start + 4.0 : u.end;
    return SpeakerSampleClip(label: label, start: u.start, end: end);
  }

  if (sortedUnits.length == 1) {
    return [makeClip('Sample', sortedUnits.first)];
  }
  if (sortedUnits.length == 2) {
    return [
      makeClip('Start', sortedUnits.first),
      makeClip('End', sortedUnits.last),
    ];
  }
  return [
    makeClip('Start', sortedUnits.first),
    makeClip('Middle', sortedUnits[sortedUnits.length ~/ 2]),
    makeClip('End', sortedUnits.last),
  ];
}
