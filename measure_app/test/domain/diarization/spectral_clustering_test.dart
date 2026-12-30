import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:measure_app/data/services/run_storage.dart';
import 'package:measure_app/domain/diarization/spectral_clustering.dart';
import 'package:measure_app/domain/diarization/vector_math.dart';
import 'package:measure_app/domain/models/app_settings.dart';
import 'package:measure_app/domain/models/run_models.dart';
import 'package:measure_app/domain/models/transcript_models.dart';

double _gauss(math.Random rng) {
  final u1 = rng.nextDouble().clamp(1e-12, 1.0);
  final u2 = rng.nextDouble();
  return math.sqrt(-2.0 * math.log(u1)) * math.cos(2.0 * math.pi * u2);
}

List<Float32List> _randomUnitPrototypes(
  math.Random rng,
  int count,
  int dim, {
  double maxPairCos = 0.35,
}) {
  final protos = <Float32List>[];
  while (protos.length < count) {
    final v = Float32List(dim);
    for (var d = 0; d < dim; d++) {
      v[d] = _gauss(rng);
    }
    final u = l2NormalizeF32(v);
    var ok = true;
    for (final p in protos) {
      if (dotProduct(u, p).abs() > maxPairCos) {
        ok = false;
        break;
      }
    }
    if (ok) protos.add(u);
  }
  return protos;
}

List<WindowEmbedding> _makeWindowEmbeddings({
  required math.Random rng,
  required List<Float32List> protos,
  required List<int> trueSpeakers,
  double noiseStd = 0.04,
  int segmentIndex = 0,
  double startOffset = 0.0,
}) {
  final dim = protos.first.length;
  final out = <WindowEmbedding>[];
  for (var i = 0; i < trueSpeakers.length; i++) {
    final p = protos[trueSpeakers[i]];
    final v = Float32List(dim);
    for (var d = 0; d < dim; d++) {
      v[d] = p[d] + noiseStd * _gauss(rng);
    }
    final s = startOffset + i * 0.75;
    out.add(
      WindowEmbedding(
        segmentIndex: segmentIndex,
        start: s,
        end: s + 1.5,
        embedding: l2NormalizeF32(v),
      ),
    );
  }
  return out;
}

bool _labelsMatchUpToPermutation(List<int> truth, Map<int, int> predicted) {
  if (predicted.length != truth.length) return false;
  final tToP = <int, int>{};
  final pToT = <int, int>{};
  for (var i = 0; i < truth.length; i++) {
    final t = truth[i];
    final p = predicted[i]!;
    if (tToP.containsKey(t) && tToP[t] != p) return false;
    if (pToT.containsKey(p) && pToT[p] != t) return false;
    tToP[t] = p;
    pToT[p] = t;
  }
  return true;
}

void main() {
  group('jacobiSymmetricEigen', () {
    test('solves known 3x3 symmetric matrix accurately', () {
      // A = [[4, 1, -2], [1, 2, 0], [-2, 0, 3]]
      final a = Float64List.fromList([
        4, 1, -2,
        1, 2, 0,
        -2, 0, 3,
      ]);
      final (evals, evecs) = jacobiSymmetricEigen(a, 3);
      expect(evals.length, 3);
      expect(evals[0], lessThanOrEqualTo(evals[1]));
      expect(evals[1], lessThanOrEqualTo(evals[2]));

      // Trace = 9, det = 4*6 - 1*3 - 2*4 = 13 -> check sum & product.
      expect(evals[0] + evals[1] + evals[2], closeTo(9.0, 1e-10));
      expect(evals[0] * evals[1] * evals[2], closeTo(13.0, 1e-10));

      // Verify A*v = lambda*v and orthonormality.
      for (var k = 0; k < 3; k++) {
        final v = evecs[k];
        final lam = evals[k];
        for (var i = 0; i < 3; i++) {
          var av = 0.0;
          for (var j = 0; j < 3; j++) {
            av += a[i * 3 + j] * v[j];
          }
          expect(av, closeTo(lam * v[i], 1e-10));
        }
        for (var m = 0; m < 3; m++) {
          var d = 0.0;
          for (var i = 0; i < 3; i++) {
            d += evecs[k][i] * evecs[m][i];
          }
          expect(d, closeTo(k == m ? 1.0 : 0.0, 1e-10));
        }
      }
    });

    test('solves 2x2 graph Laplacian with exact zero and 2 eigenvalues', () {
      // L = [[1, -1], [-1, 1]] -> eigenvalues 0, 2
      final lap = Float64List.fromList([1, -1, -1, 1]);
      final (evals, evecs) = jacobiSymmetricEigen(lap, 2);
      expect(evals[0], closeTo(0.0, 1e-12));
      expect(evals[1], closeTo(2.0, 1e-12));
      expect(evecs[0][0].abs(), closeTo(math.sqrt(0.5), 1e-10));
      expect(evecs[0][1].abs(), closeTo(math.sqrt(0.5), 1e-10));
    });
  });

  group('clusterWindowsSpectral', () {
    test('2 speakers alternating rapidly (25 windows) -> 2 exact labels', () {
      final rng = math.Random(101);
      final protos = _randomUnitPrototypes(rng, 2, 192);
      final truth = List<int>.generate(25, (i) => i % 2);
      final windows = _makeWindowEmbeddings(
        rng: rng,
        protos: protos,
        trueSpeakers: truth,
        noiseStd: 0.04,
      );

      final out = clusterWindowsSpectral(windows);
      expect(out.stats.method, 'spectral');
      expect(out.stats.totalWindows, 25);
      expect(out.stats.sampledWindows, 25);
      expect(out.stats.samplingStep, 1);
      expect(out.stats.kmax, 6); // floor(25/4) = 6
      expect(out.speakers.length, 2);
      expect(_labelsMatchUpToPermutation(truth, out.unitSpeakers), isTrue);
    });

    test('1 noisy speaker (40 windows) -> 1 via merge guard', () {
      final rng = math.Random(202);
      final base = _randomUnitPrototypes(rng, 2, 192, maxPairCos: 0.1);
      final p0 = base[0];
      final ortho = base[1];
      // Construct a slightly shifted sub-mode of the same voice with cos ~ 0.87
      // (matching the reviewer's measured single-voice split similarity).
      final p1 = Float32List(192);
      final alpha = 0.87;
      final beta = math.sqrt(1.0 - alpha * alpha);
      for (var d = 0; d < 192; d++) {
        p1[d] = alpha * p0[d] + beta * ortho[d];
      }
      final truth = <int>[
        ...List<int>.filled(20, 0),
        ...List<int>.filled(20, 1),
      ];
      final windows = _makeWindowEmbeddings(
        rng: rng,
        protos: [p0, l2NormalizeF32(p1)],
        trueSpeakers: truth,
        noiseStd: 0.015,
      );

      final autoOut = clusterWindowsSpectral(windows);
      expect(autoOut.stats.kBeforeMergeGuard, greaterThanOrEqualTo(2));
      expect(autoOut.stats.kAfterMergeGuard, 1);
      expect(autoOut.stats.merges, isNotEmpty);
      expect(autoOut.stats.merges.first.similarity, greaterThan(0.75));
      expect(autoOut.speakers.length, 1);

      // Force split with exact N=2 on the exact same windows to prove
      // exact mode NEVER applies the merge guard.
      final exactTwo = clusterWindowsSpectral(windows, exactSpeakers: 2);
      expect(exactTwo.speakers.length, 2);
      expect(exactTwo.stats.kBeforeMergeGuard, 2);
      expect(exactTwo.stats.kAfterMergeGuard, 2);
      expect(exactTwo.stats.merges, isEmpty);
    });

    test('3 speakers with 10% minority speaker -> 3', () {
      final rng = math.Random(303);
      final protos = _randomUnitPrototypes(rng, 3, 192);
      // 50 windows: 25 (50%), 20 (40%), 5 (10%).
      final truth = <int>[
        ...List<int>.filled(25, 0),
        ...List<int>.filled(20, 1),
        ...List<int>.filled(5, 2),
      ];
      final windows = _makeWindowEmbeddings(
        rng: rng,
        protos: protos,
        trueSpeakers: truth,
        noiseStd: 0.04,
      );

      final out = clusterWindowsSpectral(windows);
      expect(out.speakers.length, 3);
      expect(_labelsMatchUpToPermutation(truth, out.unitSpeakers), isTrue);
    });

    test('4 speakers with 10% minority speaker -> 4', () {
      final rng = math.Random(404);
      final protos = _randomUnitPrototypes(rng, 4, 192);
      // 60 windows: 24 (40%), 18 (30%), 12 (20%), 6 (10%).
      final truth = <int>[
        ...List<int>.filled(24, 0),
        ...List<int>.filled(18, 1),
        ...List<int>.filled(12, 2),
        ...List<int>.filled(6, 3),
      ];
      final windows = _makeWindowEmbeddings(
        rng: rng,
        protos: protos,
        trueSpeakers: truth,
        noiseStd: 0.04,
      );

      final out = clusterWindowsSpectral(windows);
      expect(out.speakers.length, 4);
      expect(_labelsMatchUpToPermutation(truth, out.unitSpeakers), isTrue);
    });

    test('6000 windows, 5 speakers uses stride sampling and labels all windows', () {
      final rng = math.Random(505);
      final protos = _randomUnitPrototypes(rng, 5, 192);
      final truth = List<int>.generate(6000, (i) => i % 5);
      final windows = _makeWindowEmbeddings(
        rng: rng,
        protos: protos,
        trueSpeakers: truth,
        noiseStd: 0.04,
      );

      final out = clusterWindowsSpectral(windows);
      // ignore: avoid_print
      print(
        'BENCH 6000w (sampled=${out.stats.sampledWindows}, step=${out.stats.samplingStep}, '
        'p=${out.stats.chosenP}, k=${out.stats.clustersFinal}): '
        'wall=${out.stats.wallSec.toStringAsFixed(3)}s, '
        'extraMemKb=${out.stats.extraMemoryKb}',
      );
      expect(out.stats.totalWindows, 6000);
      expect(out.stats.sampledWindows, lessThanOrEqualTo(2000));
      expect(out.stats.samplingStep, 3);
      expect(out.unitSpeakers.length, 6000);
      expect(out.speakers.length, 5);
      expect(_labelsMatchUpToPermutation(truth, out.unitSpeakers), isTrue);
    });

    test('2000 windows worst-case noisy p-sweep reports wall time and memory', () {
      final rng = math.Random(606);
      final protos = _randomUnitPrototypes(rng, 5, 192);
      final truth = List<int>.generate(2000, (i) => i % 5);
      // Heavy noise (std=0.14 in 192-d) weakens eigengaps so more/all p values run.
      final windows = _makeWindowEmbeddings(
        rng: rng,
        protos: protos,
        trueSpeakers: truth,
        noiseStd: 0.14,
      );

      final out = clusterWindowsSpectral(windows);
      // ignore: avoid_print
      print(
        'BENCH 2000w heavy-noise (sampled=${out.stats.sampledWindows}, '
        'p=${out.stats.chosenP}, kBefore=${out.stats.kBeforeMergeGuard}, '
        'kAfter=${out.stats.kAfterMergeGuard}): '
        'wall=${out.stats.wallSec.toStringAsFixed(3)}s, '
        'extraMemKb=${out.stats.extraMemoryKb}',
      );
      expect(out.stats.totalWindows, 2000);
      expect(out.stats.sampledWindows, 2000);
      expect(out.unitSpeakers.length, 2000);
      expect(out.speakers.length, greaterThanOrEqualTo(1));
    });

    test('exact N mode yields N=3 and N=2 on 3 speakers and skips merge guard', () {
      final rng = math.Random(707);
      final protos = _randomUnitPrototypes(rng, 3, 192);
      final truth = List<int>.generate(36, (i) => i % 3);
      final windows = _makeWindowEmbeddings(
        rng: rng,
        protos: protos,
        trueSpeakers: truth,
        noiseStd: 0.03,
      );

      final out3 = clusterWindowsSpectral(windows, exactSpeakers: 3);
      expect(out3.speakers.length, 3);
      expect(out3.stats.exactSpeakers, 3);
      expect(_labelsMatchUpToPermutation(truth, out3.unitSpeakers), isTrue);

      final out2 = clusterWindowsSpectral(windows, exactSpeakers: 2);
      expect(out2.speakers.length, 2);
      expect(out2.stats.exactSpeakers, 2);
      expect(out2.stats.merges, isEmpty);
    });

    test('is deterministic across repeated calls', () {
      final rng = math.Random(808);
      final protos = _randomUnitPrototypes(rng, 3, 192);
      final truth = List<int>.generate(30, (i) => i % 3);
      final windows = _makeWindowEmbeddings(
        rng: rng,
        protos: protos,
        trueSpeakers: truth,
        noiseStd: 0.04,
      );

      final a = clusterWindowsSpectral(windows);
      final b = clusterWindowsSpectral(windows);
      expect(b.unitSpeakers, equals(a.unitSpeakers));
      expect(b.stats.chosenP, a.stats.chosenP);
      expect(b.stats.kBeforeMergeGuard, a.stats.kBeforeMergeGuard);
      expect(b.stats.kAfterMergeGuard, a.stats.kAfterMergeGuard);
      expect(b.stats.clustersFinal, a.stats.clustersFinal);
    });

    test('timeline uses central 0.75 s hop region and extends edges to segment ends', () {
      final e0 = Float32List(8)..[0] = 1.0;
      final e1 = Float32List(8)..[1] = 1.0;
      final windows = [
        WindowEmbedding(segmentIndex: 0, start: 0.0, end: 1.5, embedding: e0),
        WindowEmbedding(segmentIndex: 0, start: 0.75, end: 2.25, embedding: e1),
        WindowEmbedding(segmentIndex: 0, start: 1.5, end: 3.0, embedding: e0),
      ];

      final out = clusterWindowsSpectral(windows, exactSpeakers: 2);
      expect(out.segments.length, 3);
      expect(out.segments[0].start, closeTo(0.0, 1e-9));
      expect(out.segments[0].end, closeTo(1.125, 1e-9));
      expect(out.segments[1].start, closeTo(1.125, 1e-9));
      expect(out.segments[1].end, closeTo(1.875, 1e-9));
      expect(out.segments[2].start, closeTo(1.875, 1e-9));
      expect(out.segments[2].end, closeTo(3.0, 1e-9));
      expect(out.segments[0].speaker, out.segments[2].speaker);
      expect(out.segments[0].speaker, isNot(out.segments[1].speaker));
    });
  });

  group('serialization and windows cache', () {
    test('AppSettings, ClusteringStats, AsrFallbackSummary, and RunResult round-trip new fields', () {
      const settings = AppSettings(
        clusteringMethod: 'spectral',
        exactSpeakers: 4,
      );
      final s2 = AppSettings.fromJson(settings.toJson());
      expect(s2.clusteringMethod, 'spectral');
      expect(s2.exactSpeakers, 4);

      const cleared = AppSettings(exactSpeakers: 4);
      expect(cleared.copyWith(clearExactSpeakers: true).exactSpeakers, isNull);

      const stats = ClusteringStats(
        method: 'spectral',
        threshold: 0.0,
        centering: false,
        maxK: 4,
        exactSpeakers: 4,
        totalUnits: 100,
        bigUnits: 100,
        smallUnits: 0,
        subClustersBeforeGlobalMerge: 5,
        clustersBeforeCleanup: 5,
        clustersAfterCleanup: 4,
        clustersFinal: 4,
        capApplied: false,
        forcedMerges: 1,
        wallSec: 0.1234,
        totalWindows: 100,
        sampledWindows: 100,
        samplingStep: 1,
        chosenP: 5,
        kmax: 16,
        kBeforeMergeGuard: 5,
        kAfterMergeGuard: 4,
        merges: [ClusterMergeRecord(clusterA: 1, clusterB: 3, similarity: 0.8123)],
        extraMemoryKb: 2048,
      );
      final st2 = ClusteringStats.fromJson(stats.toJson());
      expect(st2.method, 'spectral');
      expect(st2.exactSpeakers, 4);
      expect(st2.totalWindows, 100);
      expect(st2.chosenP, 5);
      expect(st2.kmax, 16);
      expect(st2.kBeforeMergeGuard, 5);
      expect(st2.kAfterMergeGuard, 4);
      expect(st2.merges.length, 1);
      expect(st2.merges.first.clusterA, 1);
      expect(st2.merges.first.clusterB, 3);
      expect(st2.merges.first.similarity, closeTo(0.8123, 1e-4));
      expect(st2.extraMemoryKb, 2048);

      const fb = AsrFallbackSummary(
        setting: 'auto',
        minWordsPerSec: 0.7,
        minWordRatio: 1.5,
        segmentCount: 2,
        segmentsKeptMl: 2,
        segmentsKeptEn: 0,
        segmentsFallbackRan: 0,
        extraAsrWallSec: 0.0,
        enModelLoaded: false,
      );
      expect(AsrFallbackSummary.fromJson(fb.toJson()).enModelLoaded, isFalse);

      final run = RunResult(
        runId: '20261230_000000_000',
        createdAtIso: '2026-12-30T00:00:00Z',
        status: RunStatus.completed,
        sourceType: 'recorded',
        audioPath: '/tmp/a.wav',
        playbackWavPath: '/tmp/a.wav',
        audioDurationSec: 23.0,
        appVersion: '0.4.0+4',
        gitCommit: 'abc',
        buildType: 'release',
        settings: settings,
        deviceInfo: const {},
        inputInfo: const {'actualSource': 'UNPROCESSED'},
        stageTimings: const [],
        totalWallSec: 4.5,
        totalRtf: 0.2,
        peakVmHwmKb: 220000,
        maxVmRssKb: 205000,
        hwmResetOk: true,
        memoryTimeline: const [],
        clusteringStats: stats,
        asrSummary: fb,
      );
      final r2 = RunResult.fromJson(
        run.toJson(),
        audioPath: run.audioPath,
        playbackWavPath: run.playbackWavPath,
      );
      expect(r2.maxVmRssKb, 205000);
      expect(r2.hwmResetOk, isTrue);
      final line = r2.toSummaryLine();
      expect(line, contains('cl=spectral(p=5,k=5->4)'));
      expect(line, contains('exact=4'));
      expect(line, contains('enLoad=false'));
      expect(line, contains('hwm='));
      expect(line, contains('maxRss='));
      expect(line, contains('reset=true'));
    });

    test('RunStorage saves and reloads windows cache and flags hasEmbeddingsCache', () async {
      final tmp = await Directory.systemTemp.createTemp('windows_cache_test_');
      try {
        final storage = RunStorage(tmp);
        const runId = '20261230_010203_004';
        final windows = [
          WindowEmbedding(
            segmentIndex: 0,
            start: 0.0,
            end: 1.5,
            embedding: Float32List.fromList([0.5, 0.5, -0.5, 0.5]),
          ),
          WindowEmbedding(
            segmentIndex: 1,
            start: 2.0,
            end: 3.5,
            embedding: Float32List.fromList([1.0, 0.0, 0.0, 0.0]),
          ),
        ];
        await storage.saveWindowsCache(runId, windows);
        expect(storage.hasWindowsCache(runId), isTrue);

        final loaded = await storage.loadWindowsCache(runId);
        expect(loaded, isNotNull);
        expect(loaded!.length, 2);
        expect(loaded[0].segmentIndex, 0);
        expect(loaded[1].start, 2.0);
        expect(loaded[0].embedding[2], closeTo(-0.5, 1e-6));

        final run = RunResult(
          runId: runId,
          createdAtIso: '2026-12-30T01:02:03Z',
          status: RunStatus.completed,
          sourceType: 'recorded',
          audioPath: '',
          playbackWavPath: '',
          audioDurationSec: 4.0,
          appVersion: '0.4.0+4',
          gitCommit: 'dev',
          buildType: 'debug',
          settings: const AppSettings(),
          deviceInfo: const {},
          inputInfo: const {},
          stageTimings: const [],
          totalWallSec: 1.0,
          totalRtf: 0.25,
          peakVmHwmKb: 100000,
          memoryTimeline: const [],
        );
        await storage.saveRunResult(run);
        final all = await storage.loadAllRuns();
        expect(all.single.hasEmbeddingsCache, isTrue);
      } finally {
        await tmp.delete(recursive: true);
      }
    });
  });
}
