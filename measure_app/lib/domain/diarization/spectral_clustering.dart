import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import '../models/run_models.dart';
import '../models/transcript_models.dart';
import 'clustering.dart';
import 'vector_math.dart';

/// Sparse symmetric graph Laplacian `L = D - B` (off-diagonal entries of `B`).
class _SparseLaplacian {
  _SparseLaplacian(this.n, this.rowPtr, this.colIdx, this.val, this.diag)
      : shift = _computeShift(diag);

  final int n;
  final Int32List rowPtr;
  final Int32List colIdx;
  final Float32List val;
  final Float64List diag;
  final double shift;

  static double _computeShift(Float64List diag) {
    var maxD = 0.0;
    for (var i = 0; i < diag.length; i++) {
      if (diag[i] > maxD) maxD = diag[i];
    }
    // Gershgorin bound for symmetric L = D - B (B >= 0): lambda_max(L) <= 2 * max(D[i]).
    return 2.0 * maxD + 1e-6;
  }

  /// Computes `y = (shift * I - L) * x = (shift - diag[i]) * x[i] + sum_j B[i,j] * x[j]`.
  void mulShifted(Float64List x, Float64List y) {
    for (var i = 0; i < n; i++) {
      var sum = (shift - diag[i]) * x[i];
      final start = rowPtr[i];
      final end = rowPtr[i + 1];
      for (var k = start; k < end; k++) {
        sum += val[k] * x[colIdx[k]];
      }
      y[i] = sum;
    }
  }
}

int? _readVmRssKbSafe() {
  try {
    final lines = File('/proc/self/status').readAsLinesSync();
    for (final line in lines) {
      if (line.startsWith('VmRSS:')) {
        final parts = line.trim().split(RegExp(r'\s+'));
        if (parts.length >= 2) return int.tryParse(parts[1]);
      }
    }
  } catch (_) {
  }
  return null;
}

/// Exact symmetric Jacobi eigensolver for small dense `m × m` row-major matrices.
///
/// Returns `(eigenvalues, eigenvectors)` sorted ascending when [descending] is false,
/// or descending when [descending] is true. Each eigenvector is a `Float64List` of length `m`.
(Float64List, List<Float64List>) jacobiSymmetricEigen(
  Float64List matrixRowMajor,
  int m, {
  bool descending = false,
  int maxSweeps = 60,
}) {
  if (m <= 0) return (Float64List(0), const []);
  final a = Float64List.fromList(matrixRowMajor);
  final v = List<Float64List>.generate(m, (i) {
    final col = Float64List(m);
    col[i] = 1.0;
    return col;
  });

  for (var sweep = 0; sweep < maxSweeps; sweep++) {
    var maxOff = 0.0;
    for (var p = 0; p < m - 1; p++) {
      final pRow = p * m;
      for (var q = p + 1; q < m; q++) {
        final apq = a[pRow + q];
        final absApq = apq.abs();
        if (absApq > maxOff) maxOff = absApq;
        if (absApq <= 1e-13) continue;

        final app = a[pRow + p];
        final aqq = a[q * m + q];
        final tau = (aqq - app) / (2.0 * apq);
        final t = tau >= 0
            ? 1.0 / (tau + math.sqrt(1.0 + tau * tau))
            : -1.0 / (-tau + math.sqrt(1.0 + tau * tau));
        final c = 1.0 / math.sqrt(1.0 + t * t);
        final s = t * c;

        a[pRow + p] = app - t * apq;
        a[q * m + q] = aqq + t * apq;
        a[pRow + q] = 0.0;
        a[q * m + p] = 0.0;

        for (var k = 0; k < m; k++) {
          if (k == p || k == q) continue;
          final akp = a[k * m + p];
          final akq = a[k * m + q];
          final nkp = c * akp - s * akq;
          final nkq = s * akp + c * akq;
          a[k * m + p] = nkp;
          a[pRow + k] = nkp;
          a[k * m + q] = nkq;
          a[q * m + k] = nkq;
        }

        final vp = v[p];
        final vq = v[q];
        for (var k = 0; k < m; k++) {
          final vkp = vp[k];
          final vkq = vq[k];
          vp[k] = c * vkp - s * vkq;
          vq[k] = s * vkp + c * vkq;
        }
      }
    }
    if (maxOff <= 1e-12) break;
  }

  final order = List<int>.generate(m, (i) => i)
    ..sort(
      (i, j) => descending
          ? a[j * m + j].compareTo(a[i * m + i])
          : a[i * m + i].compareTo(a[j * m + j]),
    );
  final evals = Float64List(m);
  final evecs = List<Float64List>.generate(m, (i) {
    evals[i] = a[order[i] * m + order[i]];
    return v[order[i]];
  });
  return (evals, evecs);
}

double _dot64(Float64List a, Float64List b) {
  var s = 0.0;
  for (var i = 0; i < a.length; i++) {
    s += a[i] * b[i];
  }
  return s;
}

void _orthonormalizeBlock(
  List<Float64List> prev,
  List<Float64List> block,
  math.Random rng,
) {
  final n = block.first.length;
  // Two-pass Modified Gram-Schmidt for numerical stability.
  for (var pass = 0; pass < 2; pass++) {
    for (var j = 0; j < block.length; j++) {
      final vj = block[j];
      for (var i = 0; i < prev.length; i++) {
        final qi = prev[i];
        final h = _dot64(qi, vj);
        if (h != 0.0) {
          for (var r = 0; r < n; r++) {
            vj[r] -= h * qi[r];
          }
        }
      }
      for (var i = 0; i < j; i++) {
        final qi = block[i];
        final h = _dot64(qi, vj);
        if (h != 0.0) {
          for (var r = 0; r < n; r++) {
            vj[r] -= h * qi[r];
          }
        }
      }
      var normSq = _dot64(vj, vj);
      if (normSq < 1e-20) {
        for (var r = 0; r < n; r++) {
          vj[r] = rng.nextDouble() - 0.5;
        }
        for (var i = 0; i < prev.length; i++) {
          final qi = prev[i];
          final h = _dot64(qi, vj);
          for (var r = 0; r < n; r++) {
            vj[r] -= h * qi[r];
          }
        }
        for (var i = 0; i < j; i++) {
          final qi = block[i];
          final h = _dot64(qi, vj);
          for (var r = 0; r < n; r++) {
            vj[r] -= h * qi[r];
          }
        }
        normSq = _dot64(vj, vj);
      }
      final inv = 1.0 / math.sqrt(normSq);
      for (var r = 0; r < n; r++) {
        vj[r] *= inv;
      }
    }
  }
}

List<List<int>> _connectedComponents(_SparseLaplacian lap) {
  final n = lap.n;
  final visited = Uint8List(n);
  final comps = <List<int>>[];
  final queue = Int32List(n);
  for (var i = 0; i < n; i++) {
    if (visited[i] != 0) continue;
    visited[i] = 1;
    var head = 0;
    var tail = 0;
    queue[tail++] = i;
    while (head < tail) {
      final u = queue[head++];
      final s = lap.rowPtr[u];
      final e = lap.rowPtr[u + 1];
      for (var k = s; k < e; k++) {
        final v = lap.colIdx[k];
        if (visited[v] == 0) {
          visited[v] = 1;
          queue[tail++] = v;
        }
      }
    }
    comps.add(List<int>.generate(tail, (idx) => queue[idx]));
  }
  comps.sort((a, b) => b.length.compareTo(a.length));
  return comps;
}

/// Computes the [nev] smallest eigenvalues and eigenvectors of a sparse symmetric
/// graph Laplacian `L = D - B`.
///
/// Uses exact dense Jacobi when `n <= 128`, and Thick-Restart Block Lanczos on
/// `M = shift * I - L` (seeded with connected-component constant vectors so
/// multi-component graphs recover exact zero-eigenvalue multiplicity) for larger `n`.
(Float64List, List<Float64List>) _smallestEigenpairs(
  _SparseLaplacian lap,
  int nev, {
  int maxRestarts = 3,
}) {
  final n = lap.n;
  final effNev = math.min(n, nev);
  if (n <= 128) {
    final dense = Float64List(n * n);
    for (var i = 0; i < n; i++) {
      final rowOff = i * n;
      dense[rowOff + i] = lap.diag[i];
      final s = lap.rowPtr[i];
      final e = lap.rowPtr[i + 1];
      for (var k = s; k < e; k++) {
        dense[rowOff + lap.colIdx[k]] = -lap.val[k];
      }
    }
    final (evals, evecs) = jacobiSymmetricEigen(dense, n, descending: false);
    final clipped = Float64List(effNev);
    for (var i = 0; i < effNev; i++) {
      clipped[i] = evals[i] < 0.0 ? 0.0 : evals[i];
    }
    return (clipped, evecs.sublist(0, effNev));
  }

  final comps = _connectedComponents(lap);
  final rng = math.Random(1337);
  final b = math.min(n, effNev);
  final maxDim = math.min(n, b * 3);

  // Seed with largest connected-component indicator vectors first.
  final q0 = <Float64List>[];
  for (var c = 0; c < comps.length && q0.length < b; c++) {
    final v = Float64List(n);
    final inv = 1.0 / math.sqrt(comps[c].length);
    for (final idx in comps[c]) {
      v[idx] = inv;
    }
    q0.add(v);
  }
  while (q0.length < b) {
    final v = Float64List(n);
    for (var i = 0; i < n; i++) {
      v[i] = rng.nextDouble() - 0.5;
    }
    q0.add(v);
  }
  _orthonormalizeBlock(const [], q0, rng);
  var q = q0;

  var bestEvals = Float64List(effNev);
  var bestEvecs = q;

  for (var restart = 0; restart < maxRestarts; restart++) {
    final basis = <Float64List>[...q];
    final aq = <Float64List>[];

    while (basis.length < maxDim) {
      final start = aq.length;
      final end = basis.length;
      for (var i = start; i < end; i++) {
        final y = Float64List(n);
        lap.mulShifted(basis[i], y);
        aq.add(y);
      }
      if (basis.length >= maxDim) break;
      final take = math.min(b, maxDim - basis.length);
      final nextBlock = List<Float64List>.generate(
        take,
        (i) => Float64List.fromList(aq[start + i]),
      );
      _orthonormalizeBlock(basis, nextBlock, rng);
      basis.addAll(nextBlock);
    }

    while (aq.length < basis.length) {
      final y = Float64List(n);
      lap.mulShifted(basis[aq.length], y);
      aq.add(y);
    }

    final m = basis.length;
    final h = Float64List(m * m);
    for (var i = 0; i < m; i++) {
      for (var j = i; j < m; j++) {
        final hij = _dot64(basis[i], aq[j]);
        h[i * m + j] = hij;
        h[j * m + i] = hij;
      }
    }

    final (mu, evecs) = jacobiSymmetricEigen(h, m, descending: true);
    final ritz = List<Float64List>.generate(effNev, (k) {
      final yk = evecs[k];
      final out = Float64List(n);
      for (var j = 0; j < m; j++) {
        final cj = yk[j];
        final bj = basis[j];
        for (var r = 0; r < n; r++) {
          out[r] += cj * bj[r];
        }
      }
      return out;
    });
    final evalsL = Float64List(effNev);
    for (var k = 0; k < effNev; k++) {
      final lam = lap.shift - mu[k];
      evalsL[k] = lam < 0.0 ? 0.0 : lam;
    }
    bestEvals = evalsL;
    bestEvecs = ritz;
    q = ritz;

    var maxRes = 0.0;
    final tmp = Float64List(n);
    for (var k = 0; k < effNev; k++) {
      lap.mulShifted(ritz[k], tmp);
      final target = mu[k];
      var r2 = 0.0;
      for (var r = 0; r < n; r++) {
        final d = tmp[r] - target * ritz[k][r];
        r2 += d * d;
      }
      final res = math.sqrt(r2);
      if (res > maxRes) maxRes = res;
    }
    if (maxRes < 1e-3 * lap.shift) break;
  }

  return (bestEvals, bestEvecs);
}

void _partialSortDesc(
  Int32List idx,
  Float32List aff,
  int rowOff,
  int left,
  int right,
  int k,
) {
  while (left < right) {
    final mid = (left + right) >> 1;
    final pivotVal = aff[rowOff + idx[mid]];
    var tmp = idx[mid];
    idx[mid] = idx[right];
    idx[right] = tmp;
    var store = left;
    for (var i = left; i < right; i++) {
      if (aff[rowOff + idx[i]] > pivotVal) {
        tmp = idx[i];
        idx[i] = idx[store];
        idx[store] = tmp;
        store++;
      }
    }
    tmp = idx[store];
    idx[store] = idx[right];
    idx[right] = tmp;
    if (store == k) return;
    if (store < k) {
      left = store + 1;
    } else {
      right = store - 1;
    }
  }
}

void _sortPrefixDesc(
  Int32List idx,
  Float32List aff,
  int rowOff,
  int left,
  int right,
) {
  if (left >= right) return;
  final mid = (left + right) >> 1;
  final pivotVal = aff[rowOff + idx[mid]];
  var i = left;
  var j = right;
  while (i <= j) {
    while (aff[rowOff + idx[i]] > pivotVal) {
      i++;
    }
    while (aff[rowOff + idx[j]] < pivotVal) {
      j--;
    }
    if (i <= j) {
      final t = idx[i];
      idx[i] = idx[j];
      idx[j] = t;
      i++;
      j--;
    }
  }
  if (left < j) _sortPrefixDesc(idx, aff, rowOff, left, j);
  if (i < right) _sortPrefixDesc(idx, aff, rowOff, i, right);
}

Int32List _precomputeTopNeighbors(Float32List aff, int n, int pMax) {
  final effMax = math.min(pMax, n);
  final out = Int32List(n * effMax);
  final idx = Int32List(n);
  for (var i = 0; i < n; i++) {
    for (var j = 0; j < n; j++) {
      idx[j] = j;
    }
    final rowOff = i * n;
    if (effMax < n) {
      _partialSortDesc(idx, aff, rowOff, 0, n - 1, effMax - 1);
    }
    _sortPrefixDesc(idx, aff, rowOff, 0, effMax - 1);
    final dstOff = i * effMax;
    for (var t = 0; t < effMax; t++) {
      out[dstOff + t] = idx[t];
    }
  }
  return out;
}

_SparseLaplacian _buildLaplacianFromTopNbrs(
  Int32List topNbrs,
  int n,
  int pMax,
  int p,
  Uint8List seen,
) {
  final effP = math.min(p, pMax);
  seen.fillRange(0, seen.length, 0);
  for (var i = 0; i < n; i++) {
    final rowOff = i * n;
    final nbrOff = i * pMax;
    for (var t = 0; t < effP; t++) {
      final j = topNbrs[nbrOff + t];
      seen[rowOff + j] += 1;
      seen[j * n + i] += 1;
    }
  }
  var nnz = 0;
  for (var i = 0; i < n; i++) {
    final rowOff = i * n;
    for (var j = 0; j < n; j++) {
      if (i != j && seen[rowOff + j] != 0) nnz++;
    }
  }
  final rowPtr = Int32List(n + 1);
  final diag = Float64List(n);
  final colIdx = Int32List(nnz);
  final val = Float32List(nnz);
  var ptr = 0;
  for (var i = 0; i < n; i++) {
    rowPtr[i] = ptr;
    final rowOff = i * n;
    var deg = 0.0;
    for (var j = 0; j < n; j++) {
      if (i == j) continue;
      final cnt = seen[rowOff + j];
      if (cnt != 0) {
        final w = cnt == 2 ? 1.0 : 0.5;
        colIdx[ptr] = j;
        val[ptr] = w;
        deg += w;
        ptr++;
      }
    }
    diag[i] = deg;
  }
  rowPtr[n] = ptr;
  return _SparseLaplacian(n, rowPtr, colIdx, val, diag);
}

/// Deterministic k-means++ over `n` rows of dimension `k` stored column-wise
/// in [evecs] (`evecs[col][row]`), running [restarts] times with fixed seed.
List<int> _kmeansPlusPlus(
  List<Float64List> evecs,
  int n,
  int k, {
  int seed = 42,
  int restarts = 8,
  int maxIter = 80,
}) {
  if (k <= 1 || n <= 1) return List<int>.filled(n, 0);
  final rng = math.Random(seed);
  final effK = math.min(k, n);
  var bestLabels = List<int>.filled(n, 0);
  var bestInertia = double.infinity;

  double distSq(int row, Float64List center) {
    var s = 0.0;
    for (var d = 0; d < effK; d++) {
      final diff = evecs[d][row] - center[d];
      s += diff * diff;
    }
    return s;
  }

  for (var r = 0; r < restarts; r++) {
    final centers = List<Float64List>.generate(effK, (_) => Float64List(effK));
    final first = rng.nextInt(n);
    for (var d = 0; d < effK; d++) {
      centers[0][d] = evecs[d][first];
    }

    final minD2 = Float64List(n);
    for (var c = 1; c < effK; c++) {
      var sumD2 = 0.0;
      for (var i = 0; i < n; i++) {
        var best = double.infinity;
        for (var j = 0; j < c; j++) {
          final dd = distSq(i, centers[j]);
          if (dd < best) best = dd;
        }
        minD2[i] = best;
        sumD2 += best;
      }
      int chosen;
      if (sumD2 <= 1e-18) {
        chosen = rng.nextInt(n);
      } else {
        final target = rng.nextDouble() * sumD2;
        var acc = 0.0;
        chosen = n - 1;
        for (var i = 0; i < n; i++) {
          acc += minD2[i];
          if (acc >= target) {
            chosen = i;
            break;
          }
        }
      }
      for (var d = 0; d < effK; d++) {
        centers[c][d] = evecs[d][chosen];
      }
    }

    final labels = List<int>.filled(n, -1);
    final counts = Int32List(effK);
    final sums = List<Float64List>.generate(effK, (_) => Float64List(effK));
    var inertia = double.infinity;

    for (var iter = 0; iter < maxIter; iter++) {
      var changed = false;
      inertia = 0.0;
      for (var i = 0; i < n; i++) {
        var bestC = 0;
        var bestD = double.infinity;
        for (var c = 0; c < effK; c++) {
          final dd = distSq(i, centers[c]);
          if (dd < bestD) {
            bestD = dd;
            bestC = c;
          }
        }
        if (labels[i] != bestC) {
          labels[i] = bestC;
          changed = true;
        }
        inertia += bestD;
      }
      if (!changed && iter > 0) break;

      counts.fillRange(0, effK, 0);
      for (var c = 0; c < effK; c++) {
        sums[c].fillRange(0, effK, 0.0);
      }
      for (var i = 0; i < n; i++) {
        final c = labels[i];
        counts[c]++;
        for (var d = 0; d < effK; d++) {
          sums[c][d] += evecs[d][i];
        }
      }
      for (var c = 0; c < effK; c++) {
        if (counts[c] == 0) {
          // Re-seed empty cluster to the point farthest from its current center.
          var farIdx = 0;
          var farD = -1.0;
          for (var i = 0; i < n; i++) {
            final dd = distSq(i, centers[labels[i]]);
            if (dd > farD) {
              farD = dd;
              farIdx = i;
            }
          }
          for (var d = 0; d < effK; d++) {
            centers[c][d] = evecs[d][farIdx];
          }
          changed = true;
        } else {
          final inv = 1.0 / counts[c];
          for (var d = 0; d < effK; d++) {
            centers[c][d] = sums[c][d] * inv;
          }
        }
      }
    }

    if (inertia < bestInertia) {
      bestInertia = inertia;
      bestLabels = labels;
    }
  }

  return bestLabels;
}

/// Runs NME-SC spectral clustering (Park et al. 2019) directly on L2-normalised
/// CAM++ VAD window embeddings (without merging windows into units).
///
/// - When [exactSpeakers] is null (`Auto`), runs the `p`-sweep eigengap count
///   selector followed by the single-voice centroid merge guard (`cos > 0.75`).
/// - When [exactSpeakers] is provided (`N >= 1`), skips the `p`-sweep and merge
///   guard, using `p = max(3, floor(n_s * 0.05))`.
ClusteringOutput clusterWindowsSpectral(
  List<WindowEmbedding> windows, {
  int? exactSpeakers,
  int sampleCap = 2000,
  double mergeGuardCosine = 0.75,
}) {
  final sw = Stopwatch()..start();
  final rssBefore = _readVmRssKbSafe();

  if (windows.isEmpty) {
    sw.stop();
    return ClusteringOutput(
      unitSpeakers: const {},
      speakers: const [],
      segments: const [],
      stats: ClusteringStats(
        method: 'spectral',
        threshold: 0.0,
        centering: false,
        maxK: exactSpeakers,
        exactSpeakers: exactSpeakers,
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
        totalWindows: 0,
        sampledWindows: 0,
        samplingStep: 1,
        kmax: 1,
        kBeforeMergeGuard: 0,
        kAfterMergeGuard: 0,
        extraMemoryKb: 0,
      ),
    );
  }

  final n = windows.length;
  final dim = windows.first.embedding.length;
  final normEmbs =
      windows.map((w) => l2NormalizeF32(w.embedding)).toList(growable: false);

  // Step 1: Uniform stride sampling if n > sampleCap (bounds affinity to 16 MB).
  final samplingStep = n > sampleCap ? (n + sampleCap - 1) ~/ sampleCap : 1;
  final sampledIndices = <int>[
    for (var i = 0; i < n; i += samplingStep) i,
  ];
  final ns = sampledIndices.length;
  final kmax = math.max(1, math.min(16, ns ~/ 4));

  List<int> sampledLabels;
  int? chosenP;
  int kBeforeGuard;
  int kAfterGuard;
  final merges = <ClusterMergeRecord>[];

  final isSingleAuto = exactSpeakers == null && (ns <= 1 || kmax == 1);
  final isSingleExact = exactSpeakers != null && exactSpeakers <= 1;

  if (isSingleAuto || isSingleExact || ns <= 1) {
    sampledLabels = List<int>.filled(ns, 0);
    chosenP = null;
    kBeforeGuard = 1;
    kAfterGuard = 1;
  } else {
    // Step 2: Affinity matrix A = S · S^T (Float32, diagonal = 1.0).
    final aff = Float32List(ns * ns);
    for (var i = 0; i < ns; i++) {
      final ei = normEmbs[sampledIndices[i]];
      final rowI = i * ns;
      aff[rowI + i] = 1.0;
      for (var j = i + 1; j < ns; j++) {
        final ej = normEmbs[sampledIndices[j]];
        var d0 = 0.0;
        var d1 = 0.0;
        var d2 = 0.0;
        var d3 = 0.0;
        var d = 0;
        for (; d + 3 < dim; d += 4) {
          d0 += ei[d] * ej[d];
          d1 += ei[d + 1] * ej[d + 1];
          d2 += ei[d + 2] * ej[d + 2];
          d3 += ei[d + 3] * ej[d + 3];
        }
        var sum = d0 + d1 + d2 + d3;
        for (; d < dim; d++) {
          sum += ei[d] * ej[d];
        }
        aff[rowI + j] = sum;
        aff[j * ns + i] = sum;
      }
    }

    final seen = Uint8List(ns * ns);

    if (exactSpeakers != null) {
      // Exact N mode: skip p-sweep and merge guard.
      final targetK = math.min(exactSpeakers, ns);
      final p = math.min(ns, math.max(3, (ns * 0.05).floor()));
      final topNbrs = _precomputeTopNeighbors(aff, ns, p);
      final lap = _buildLaplacianFromTopNbrs(topNbrs, ns, p, p, seen);
      final (_, evecs) = _smallestEigenpairs(lap, targetK);
      chosenP = p;
      sampledLabels = _kmeansPlusPlus(evecs, ns, targetK);
      kBeforeGuard = targetK;
      kAfterGuard = targetK;
    } else {
      // Step 3: Automatic NME-SC p-sweep (12 evenly spaced f in [0.01, 0.30]).
      final pValues = <int>[];
      for (var i = 0; i < 12; i++) {
        final f = 0.01 + (0.30 - 0.01) * i / 11.0;
        final p = math.min(ns, math.max(3, (ns * f).floor()));
        if (pValues.isEmpty || pValues.last != p) {
          pValues.add(p);
        }
      }
      final pMax = pValues.last;
      final topNbrs = _precomputeTopNeighbors(aff, ns, pMax);
      final numEigs = math.min(ns, kmax + 1);
      final numGaps = math.min(kmax, numEigs - 1);

      var bestR = double.infinity;
      var bestP = pValues.first;
      var bestK = 1;
      List<Float64List> bestEvecs = const [];

      for (final p in pValues) {
        // Because normalised gaps are <= 1.0, r_p = p / max(gap) >= p always.
        if (p >= bestR) break;

        final lap = _buildLaplacianFromTopNbrs(topNbrs, ns, pMax, p, seen);
        final (evals, evecs) = _smallestEigenpairs(lap, numEigs);
        final maxEig = evals[numEigs - 1];
        if (maxEig <= 1e-12) continue;

        var bestGap = -1.0;
        var bestGapIdx = 0;
        for (var i = 0; i < numGaps; i++) {
          final gap = (evals[i + 1] - evals[i]) / maxEig;
          if (gap > bestGap) {
            bestGap = gap;
            bestGapIdx = i;
          }
        }
        final kp = bestGapIdx + 1;
        final rp = bestGap > 1e-12 ? p / bestGap : double.infinity;
        if (rp < bestR) {
          bestR = rp;
          bestP = p;
          bestK = kp;
          bestEvecs = evecs;
        }
      }

      chosenP = bestP;
      if (bestK <= 1 || bestEvecs.isEmpty) {
        sampledLabels = List<int>.filled(ns, 0);
        kBeforeGuard = 1;
        kAfterGuard = 1;
      } else {
        // Step 4: k-means++ on the n_s x k eigenvector matrix.
        sampledLabels = _kmeansPlusPlus(
          bestEvecs.sublist(0, bestK),
          ns,
          bestK,
        );
        final uniqueIds = sampledLabels.toSet().toList()..sort();
        final idMap = <int, int>{
          for (var i = 0; i < uniqueIds.length; i++) uniqueIds[i]: i,
        };
        sampledLabels = [for (final lbl in sampledLabels) idMap[lbl]!];
        kBeforeGuard = uniqueIds.length;

        // Step 5: Single-voice centroid merge guard (cos > 0.75).
        final clusters = <List<int>>[
          for (var c = 0; c < kBeforeGuard; c++) [],
        ];
        for (var i = 0; i < ns; i++) {
          clusters[sampledLabels[i]].add(sampledIndices[i]);
        }

        Float32List centroidFor(List<int> memberWinIndices) {
          final mean = meanVector(
            memberWinIndices.map((idx) => normEmbs[idx]).toList(growable: false),
          );
          return l2NormalizeF32(mean);
        }

        while (clusters.length > 1) {
          final centroids =
              clusters.map(centroidFor).toList(growable: false);
          var bestI = -1;
          var bestJ = -1;
          var bestSim = -double.infinity;
          for (var i = 0; i < centroids.length; i++) {
            for (var j = i + 1; j < centroids.length; j++) {
              final sim = dotProduct(centroids[i], centroids[j]);
              if (sim > bestSim) {
                bestSim = sim;
                bestI = i;
                bestJ = j;
              }
            }
          }
          if (bestI < 0 || bestSim <= mergeGuardCosine) break;
          clusters[bestI].addAll(clusters[bestJ]);
          clusters.removeAt(bestJ);
          merges.add(
            ClusterMergeRecord(
              clusterA: bestI,
              clusterB: bestJ,
              similarity: bestSim,
            ),
          );
        }

        sampledLabels = List<int>.filled(ns, 0);
        final winToSamplePos = <int, int>{
          for (var i = 0; i < ns; i++) sampledIndices[i]: i,
        };
        for (var c = 0; c < clusters.length; c++) {
          for (final winIdx in clusters[c]) {
            final pos = winToSamplePos[winIdx];
            if (pos != null) sampledLabels[pos] = c;
          }
        }
        kAfterGuard = clusters.length;
      }
    }
  }

  // Step 6: Build final L2-normalised centroids from sampled windows and assign EVERY window.
  final uniqueFinal = sampledLabels.toSet().toList()..sort();
  final remap = <int, int>{
    for (var i = 0; i < uniqueFinal.length; i++) uniqueFinal[i]: i,
  };
  final clusterCount = uniqueFinal.length;
  final sampledByCluster = List<List<Float32List>>.generate(clusterCount, (_) => []);
  for (var i = 0; i < ns; i++) {
    final c = remap[sampledLabels[i]]!;
    sampledByCluster[c].add(normEmbs[sampledIndices[i]]);
  }
  final centroids = sampledByCluster
      .map((vecs) => l2NormalizeF32(meanVector(vecs)))
      .toList(growable: false);

  final allLabels = List<int>.filled(n, 0);
  if (clusterCount > 1) {
    for (var i = 0; i < n; i++) {
      final e = normEmbs[i];
      var bestC = 0;
      var bestDot = -double.infinity;
      for (var c = 0; c < clusterCount; c++) {
        final d = dotProduct(e, centroids[c]);
        if (d > bestDot) {
          bestDot = d;
          bestC = c;
        }
      }
      allLabels[i] = bestC;
    }
  }

  // Step 7: Build timeline using central 0.75 s hop region; first/last extend to VAD segment edges.
  final bySegment = <int, List<int>>{};
  for (var i = 0; i < n; i++) {
    bySegment.putIfAbsent(windows[i].segmentIndex, () => []).add(i);
  }
  final segKeys = bySegment.keys.toList()..sort();

  final rawSpans = <SpeakerSegment>[];
  final winCountBySpk = List<int>.filled(clusterCount, 0);
  final speechBySpk = List<double>.filled(clusterCount, 0.0);

  for (final segKey in segKeys) {
    final idxs = bySegment[segKey]!
      ..sort((a, b) => windows[a].start.compareTo(windows[b].start));
    final m = idxs.length;
    final segStart = windows[idxs.first].start;
    final segEnd = windows[idxs.last].end;

    final segSpans = <SpeakerSegment>[];
    for (var j = 0; j < m; j++) {
      final winIdx = idxs[j];
      final w = windows[winIdx];
      final spk = allLabels[winIdx];
      double spanStart;
      double spanEnd;
      if (m == 1) {
        spanStart = segStart;
        spanEnd = segEnd;
      } else {
        spanStart = j == 0
            ? segStart
            : 0.25 * (windows[idxs[j - 1]].start + windows[idxs[j - 1]].end + w.start + w.end);
        spanEnd = j == m - 1
            ? segEnd
            : 0.25 * (w.start + w.end + windows[idxs[j + 1]].start + windows[idxs[j + 1]].end);
      }
      winCountBySpk[spk]++;
      final dur = (spanEnd - spanStart).clamp(0.0, double.infinity);
      speechBySpk[spk] += dur;
      if (segSpans.isNotEmpty && segSpans.last.speaker == spk) {
        final prev = segSpans.removeLast();
        segSpans.add(SpeakerSegment(start: prev.start, end: spanEnd, speaker: spk));
      } else {
        segSpans.add(SpeakerSegment(start: spanStart, end: spanEnd, speaker: spk));
      }
    }
    rawSpans.addAll(segSpans);
  }

  // Order final speakers by total speech time descending (Speaker 1 = most speech).
  final spkOrder = List<int>.generate(clusterCount, (i) => i)
    ..sort((a, b) {
      final cmp = speechBySpk[b].compareTo(speechBySpk[a]);
      return cmp != 0 ? cmp : winCountBySpk[b].compareTo(winCountBySpk[a]);
    });
  final finalIdMap = <int, int>{
    for (var i = 0; i < spkOrder.length; i++) spkOrder[i]: i,
  };

  final totalSpeech = speechBySpk.fold<double>(0.0, (a, b) => a + b);
  final segments = rawSpans
      .map(
        (s) => SpeakerSegment(
          start: s.start,
          end: s.end,
          speaker: finalIdMap[s.speaker]!,
        ),
      )
      .toList()
    ..sort((a, b) => a.start.compareTo(b.start));

  final unitSpeakers = <int, int>{
    for (var i = 0; i < n; i++) i: finalIdMap[allLabels[i]]!,
  };

  final speakers = <SpeakerInfo>[];
  for (var newId = 0; newId < spkOrder.length; newId++) {
    final oldId = spkOrder[newId];
    final spkSegs = segments.where((s) => s.speaker == newId).toList(growable: false);
    final samples = _pickSampleClipsFromSegments(spkSegs);
    final dur = speechBySpk[oldId];
    speakers.add(
      SpeakerInfo(
        id: newId,
        label: 'Speaker ${newId + 1}',
        totalSpeechSec: dur,
        sharePct: totalSpeech > 0 ? (dur / totalSpeech) * 100.0 : 0.0,
        unitCount: winCountBySpk[oldId],
        samples: samples,
      ),
    );
  }

  sw.stop();
  final rssAfter = _readVmRssKbSafe();
  final extraMemKb =
      (rssBefore != null && rssAfter != null && rssAfter > rssBefore)
          ? rssAfter - rssBefore
          : 0;

  return ClusteringOutput(
    unitSpeakers: unitSpeakers,
    speakers: speakers,
    segments: segments,
    stats: ClusteringStats(
      method: 'spectral',
      threshold: 0.0,
      centering: false,
      maxK: exactSpeakers,
      exactSpeakers: exactSpeakers,
      totalUnits: n,
      bigUnits: n,
      smallUnits: 0,
      subClustersBeforeGlobalMerge: kBeforeGuard,
      clustersBeforeCleanup: kBeforeGuard,
      clustersAfterCleanup: kAfterGuard,
      clustersFinal: speakers.length,
      capApplied: false,
      forcedMerges: merges.length,
      wallSec: sw.elapsedMicroseconds / 1e6,
      totalWindows: n,
      sampledWindows: ns,
      samplingStep: samplingStep,
      chosenP: chosenP,
      kmax: kmax,
      kBeforeMergeGuard: kBeforeGuard,
      kAfterMergeGuard: kAfterGuard,
      merges: merges,
      extraMemoryKb: extraMemKb,
    ),
  );
}

List<SpeakerSampleClip> _pickSampleClipsFromSegments(List<SpeakerSegment> sortedSegs) {
  if (sortedSegs.isEmpty) return const [];
  SpeakerSampleClip makeClip(String label, SpeakerSegment s) {
    final end = s.end > s.start + 4.0 ? s.start + 4.0 : s.end;
    return SpeakerSampleClip(label: label, start: s.start, end: end);
  }

  if (sortedSegs.length == 1) return [makeClip('Sample', sortedSegs.first)];
  if (sortedSegs.length == 2) {
    return [makeClip('Start', sortedSegs.first), makeClip('End', sortedSegs.last)];
  }
  return [
    makeClip('Start', sortedSegs.first),
    makeClip('Middle', sortedSegs[sortedSegs.length ~/ 2]),
    makeClip('End', sortedSegs.last),
  ];
}
