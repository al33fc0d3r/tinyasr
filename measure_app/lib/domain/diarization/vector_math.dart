import 'dart:math' as math;
import 'dart:typed_data';

/// Returns a new L2-normalised copy of [v] (zeros if norm is 0).
Float32List l2Normalize(List<double> v) {
  double sumSq = 0.0;
  for (var i = 0; i < v.length; i++) {
    sumSq += v[i] * v[i];
  }
  final norm = math.sqrt(sumSq);
  final out = Float32List(v.length);
  if (norm <= 1e-12) return out;
  final inv = 1.0 / norm;
  for (var i = 0; i < v.length; i++) {
    out[i] = v[i] * inv;
  }
  return out;
}

/// Returns a new L2-normalised copy of a [Float32List] (zeros if norm is 0).
Float32List l2NormalizeF32(Float32List v) {
  double sumSq = 0.0;
  for (var i = 0; i < v.length; i++) {
    final x = v[i];
    sumSq += x * x;
  }
  final norm = math.sqrt(sumSq);
  final out = Float32List(v.length);
  if (norm <= 1e-12) return out;
  final inv = 1.0 / norm;
  for (var i = 0; i < v.length; i++) {
    out[i] = v[i] * inv;
  }
  return out;
}

double dotProduct(Float32List a, Float32List b) {
  final n = a.length;
  double sum = 0.0;
  for (var i = 0; i < n; i++) {
    sum += a[i] * b[i];
  }
  return sum;
}

double cosineSimilarity(Float32List a, Float32List b) {
  final n = a.length;
  double dot = 0.0;
  double na = 0.0;
  double nb = 0.0;
  for (var i = 0; i < n; i++) {
    final x = a[i];
    final y = b[i];
    dot += x * y;
    na += x * x;
    nb += y * y;
  }
  final denom = math.sqrt(na * nb);
  if (denom <= 1e-12) return 0.0;
  return (dot / denom).clamp(-1.0, 1.0);
}

double cosineDistance(Float32List a, Float32List b) {
  return (1.0 - cosineSimilarity(a, b)).clamp(0.0, 2.0);
}

/// Returns the unweighted mean vector across [vectors] (not normalised).
Float32List meanVector(List<Float32List> vectors) {
  if (vectors.isEmpty) return Float32List(0);
  final dim = vectors.first.length;
  final acc = Float64List(dim);
  for (final v in vectors) {
    for (var i = 0; i < dim; i++) {
      acc[i] += v[i];
    }
  }
  final inv = 1.0 / vectors.length;
  final out = Float32List(dim);
  for (var i = 0; i < dim; i++) {
    out[i] = acc[i] * inv;
  }
  return out;
}

/// Applies optional speaker-embedding centring: `l2norm(e - mean(all))`.
List<Float32List> centerEmbeddings(List<Float32List> embeddings) {
  if (embeddings.isEmpty) return const [];
  final mean = meanVector(embeddings);
  final dim = mean.length;
  return embeddings.map((e) {
    final shifted = Float32List(dim);
    for (var i = 0; i < dim; i++) {
      shifted[i] = e[i] - mean[i];
    }
    return l2NormalizeF32(shifted);
  }).toList(growable: false);
}
