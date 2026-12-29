import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:measure_app/domain/diarization/clustering.dart';
import 'package:measure_app/domain/diarization/vector_math.dart';
import 'package:measure_app/domain/models/transcript_models.dart';

const int _dim = 512;

/// Generates deterministic orthogonal-ish basis vectors in 512-dim space.
List<Float32List> _makeSpeakerPrototypes(int count, {int seed = 42}) {
  final rng = math.Random(seed);
  final protos = <Float32List>[];
  for (var s = 0; s < count; s++) {
    final v = Float32List(_dim);
    // Give each speaker a strongly distinct block plus light random energy so
    // pairwise cosine similarities stay near 0 (distance ~1.0).
    final blockStart = (s * 32) % _dim;
    for (var i = 0; i < 32; i++) {
      v[(blockStart + i) % _dim] = 1.0 + 0.05 * (rng.nextDouble() - 0.5);
    }
    for (var i = 0; i < _dim; i++) {
      v[i] += 0.02 * (rng.nextDouble() - 0.5);
    }
    protos.add(l2NormalizeF32(v));
  }
  return protos;
}

/// Returns a noisy copy of [base] at small cosine distance (~0.02 - 0.12).
Float32List _jitter(Float32List base, math.Random rng, double noiseScale) {
  final out = Float32List(base.length);
  for (var i = 0; i < base.length; i++) {
    out[i] = base[i] + noiseScale * (rng.nextDouble() * 2.0 - 1.0);
  }
  return l2NormalizeF32(out);
}

void main() {
  group('clusterUnits', () {
    test('3 well-separated speakers give 3 clusters', () {
      final rng = math.Random(1);
      final protos = _makeSpeakerPrototypes(3);
      final units = <SpeakerUnit>[];
      var id = 0;
      for (var spk = 0; spk < 3; spk++) {
        for (var k = 0; k < 6; k++) {
          final start = (spk * 30 + k * 4).toDouble();
          units.add(
            SpeakerUnit(
              id: id++,
              segmentIndex: id,
              start: start,
              end: start + 2.5,
              embedding: _jitter(protos[spk], rng, 0.015),
            ),
          );
        }
      }

      final res = clusterUnits(units, threshold: 0.35, centering: false);
      expect(res.speakers.length, equals(3));
      // Every true speaker's units should share one cluster ID.
      for (var spk = 0; spk < 3; spk++) {
        final assigned = <int>{};
        for (var k = 0; k < 6; k++) {
          assigned.add(res.unitSpeakers[spk * 6 + k]!);
        }
        expect(assigned.length, equals(1));
      }
    });

    test('1 speaker over 10 minutes gives 1 cluster with centring off', () {
      final rng = math.Random(7);
      final proto = _makeSpeakerPrototypes(1).first;
      final units = <SpeakerUnit>[];
      // 10 minutes = 600 s across multiple 300 s chunks.
      for (var i = 0; i < 60; i++) {
        final start = i * 10.0;
        units.add(
          SpeakerUnit(
            id: i,
            segmentIndex: i,
            start: start,
            end: start + 3.0,
            embedding: _jitter(proto, rng, 0.018),
          ),
        );
      }

      final res = clusterUnits(units, threshold: 0.35, centering: false);
      expect(res.speakers.length, equals(1));
      expect(res.unitSpeakers.values.toSet(), equals({0}));
    });

    test('12 speakers across several 300 s chunks give 12 clusters', () {
      final rng = math.Random(12);
      final protos = _makeSpeakerPrototypes(12, seed: 99);
      final units = <SpeakerUnit>[];
      var id = 0;
      for (var spk = 0; spk < 12; spk++) {
        // Place each speaker in multiple 300 s chunks (0..900 s).
        for (var chunk = 0; chunk < 3; chunk++) {
          for (var rep = 0; rep < 2; rep++) {
            final start = chunk * 300.0 + spk * 12.0 + rep * 3.0;
            units.add(
              SpeakerUnit(
                id: id++,
                segmentIndex: id,
                start: start,
                end: start + 2.0, // 6 * 2s = 12s >= 8s per speaker
                embedding: _jitter(protos[spk], rng, 0.01),
              ),
            );
          }
        }
      }

      final res = clusterUnits(units, threshold: 0.35, centering: false);
      expect(res.speakers.length, equals(12));
      for (var spk = 0; spk < 12; spk++) {
        final assigned = <int>{};
        for (var j = 0; j < 6; j++) {
          assigned.add(res.unitSpeakers[spk * 6 + j]!);
        }
        expect(assigned.length, equals(1));
      }
    });

    test('cluster under 8 s is dissolved into its nearest neighbour', () {
      final rng = math.Random(3);
      final protos = _makeSpeakerPrototypes(3);
      // Make prototype 2 closer to prototype 1 than prototype 0, yet at cosine
      // distance ~0.45 (> threshold 0.35) so it remains a separate cluster
      // until the < 8 s clean-up stage dissolves it.
      final closerTo1 = Float32List(_dim);
      for (var i = 0; i < _dim; i++) {
        closerTo1[i] = 0.55 * protos[1][i] + 0.835 * protos[2][i];
      }
      final smallProto = l2NormalizeF32(closerTo1);

      final units = <SpeakerUnit>[];
      var id = 0;
      // Speaker 0: 12 s (>= 8 s)
      for (var i = 0; i < 4; i++) {
        units.add(SpeakerUnit(
          id: id++,
          segmentIndex: id,
          start: i * 4.0,
          end: i * 4.0 + 3.0,
          embedding: _jitter(protos[0], rng, 0.005),
        ));
      }
      // Speaker 1: 12 s (>= 8 s)
      for (var i = 0; i < 4; i++) {
        units.add(SpeakerUnit(
          id: id++,
          segmentIndex: id,
          start: 20 + i * 4.0,
          end: 20 + i * 4.0 + 3.0,
          embedding: _jitter(protos[1], rng, 0.005),
        ));
      }
      // Speaker 2: only 5 s (< 8 s), closer to speaker 1.
      final smallUnitIds = <int>[];
      for (var i = 0; i < 2; i++) {
        smallUnitIds.add(id);
        units.add(SpeakerUnit(
          id: id++,
          segmentIndex: id,
          start: 50 + i * 4.0,
          end: 50 + i * 4.0 + 2.5,
          embedding: _jitter(smallProto, rng, 0.005),
        ));
      }

      final res = clusterUnits(units, threshold: 0.35, centering: false);
      expect(res.stats.clustersBeforeCleanup, equals(3));
      expect(res.stats.clustersAfterCleanup, equals(2));
      expect(res.speakers.length, equals(2));
      final spk1Assigned = res.unitSpeakers[4]!;
      for (final uid in smallUnitIds) {
        expect(res.unitSpeakers[uid], equals(spk1Assigned));
      }
    });

    test('units under 1 s are assigned rather than clustered', () {
      final rng = math.Random(5);
      final protos = _makeSpeakerPrototypes(2);
      final units = <SpeakerUnit>[];
      var id = 0;
      for (var spk = 0; spk < 2; spk++) {
        for (var i = 0; i < 5; i++) {
          units.add(SpeakerUnit(
            id: id++,
            segmentIndex: id,
            start: spk * 30.0 + i * 4.0,
            end: spk * 30.0 + i * 4.0 + 2.5, // big unit
            embedding: _jitter(protos[spk], rng, 0.005),
          ));
        }
      }
      // Add a distinct speaker with only 0.8 s units (total 12 s if clustered,
      // but each unit < 1.0 s so it must NOT form its own cluster).
      final tinyProto = Float32List(_dim);
      for (var i = 0; i < _dim; i++) {
        tinyProto[i] = 0.75 * protos[0][i] + 0.66 * protos[1][i];
      }
      final smallNorm = l2NormalizeF32(tinyProto);
      final smallIds = <int>[];
      for (var i = 0; i < 15; i++) {
        smallIds.add(id);
        units.add(SpeakerUnit(
          id: id++,
          segmentIndex: id,
          start: 100.0 + i * 2.0,
          end: 100.0 + i * 2.0 + 0.8,
          embedding: _jitter(smallNorm, rng, 0.005),
        ));
      }

      final res = clusterUnits(units, threshold: 0.35, centering: false);
      expect(res.stats.bigUnits, equals(10));
      expect(res.stats.smallUnits, equals(15));
      expect(res.stats.clustersBeforeCleanup, equals(2));
      expect(res.speakers.length, equals(2));
      for (final sid in smallIds) {
        expect(res.unitSpeakers[sid], anyOf(0, 1));
      }
    });

    test('maxK=3 on 5 synthetic speakers gives 3 clusters', () {
      final rng = math.Random(15);
      final protos = _makeSpeakerPrototypes(5);
      final units = <SpeakerUnit>[];
      var id = 0;
      for (var spk = 0; spk < 5; spk++) {
        for (var i = 0; i < 4; i++) {
          units.add(SpeakerUnit(
            id: id++,
            segmentIndex: id,
            start: spk * 20.0 + i * 4.0,
            end: spk * 20.0 + i * 4.0 + 3.0,
            embedding: _jitter(protos[spk], rng, 0.005),
          ));
        }
      }

      final res = clusterUnits(units, threshold: 0.35, maxK: 3);
      expect(res.speakers.length, equals(3));
      expect(res.stats.capApplied, isTrue);
      expect(res.stats.forcedMerges, equals(2));
    });

    test('maxK=8 on 3 synthetic speakers still gives 3 clusters (never splits)', () {
      final rng = math.Random(18);
      final protos = _makeSpeakerPrototypes(3);
      final units = <SpeakerUnit>[];
      var id = 0;
      for (var spk = 0; spk < 3; spk++) {
        for (var i = 0; i < 4; i++) {
          units.add(SpeakerUnit(
            id: id++,
            segmentIndex: id,
            start: spk * 20.0 + i * 4.0,
            end: spk * 20.0 + i * 4.0 + 3.0,
            embedding: _jitter(protos[spk], rng, 0.005),
          ));
        }
      }

      final res = clusterUnits(units, threshold: 0.35, maxK: 8);
      expect(res.speakers.length, equals(3));
      expect(res.stats.capApplied, isFalse);
      expect(res.stats.forcedMerges, equals(0));
    });
  });
}
