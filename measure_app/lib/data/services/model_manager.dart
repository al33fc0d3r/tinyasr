import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

class ModelPaths {
  const ModelPaths({
    required this.asrModelPath,
    required this.enAsrModelPath,
    required this.vadModelPath,
    required this.campplusModelPath,
  });

  final String asrModelPath;
  final String enAsrModelPath;
  final String vadModelPath;
  final String campplusModelPath;
}

/// Extracts bundled model assets into the app files directory on first run.
///
/// Models are decompressed during `scripts/fetch_models.sh` (and re-compressed
/// by APK ZIP DEFLATE) because Android AAPT2 strips `.gz` extensions and
/// transparently inflates gzipped assets inside the APK. If gzip bytes are ever
/// encountered (magic `1F 8B`), this helper still decompresses them cleanly.
class ModelManager {
  ModelManager(this._modelsDir);

  final Directory _modelsDir;

  static const _asrAsset = 'assets/models/ta-te-kn-ml.tzf';
  static const _enAsrAsset = 'assets/models/en-ru-uk.tzf';
  static const _vadAsset = 'assets/models/silero_vad.onnx';
  static const _campplusAsset =
      'assets/models/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx';

  Future<ModelPaths> ensureModelsExtracted({
    void Function(String status)? onStatus,
  }) async {
    await _modelsDir.create(recursive: true);

    final asrOut = File(p.join(_modelsDir.path, 'ta-te-kn-ml.tzf'));
    final enAsrOut = File(p.join(_modelsDir.path, 'en-ru-uk.tzf'));
    final vadOut = File(p.join(_modelsDir.path, 'silero_vad.onnx'));
    final camOut = File(
      p.join(
        _modelsDir.path,
        '3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx',
      ),
    );

    if (!asrOut.existsSync() || asrOut.lengthSync() < 1024 * 1024) {
      onStatus?.call('Extracting Malayalam ASR model...');
      await _extractAsset(_asrAsset, asrOut);
    }
    if (!enAsrOut.existsSync() || enAsrOut.lengthSync() < 1024 * 1024) {
      onStatus?.call('Extracting English ASR model...');
      await _extractAsset(_enAsrAsset, enAsrOut);
    }
    if (!vadOut.existsSync() || vadOut.lengthSync() < 100 * 1024) {
      onStatus?.call('Extracting Silero VAD model...');
      await _extractAsset(_vadAsset, vadOut);
    }
    if (!camOut.existsSync() || camOut.lengthSync() < 1024 * 1024) {
      onStatus?.call('Extracting CAM++ speaker model...');
      await _extractAsset(_campplusAsset, camOut);
    }

    return ModelPaths(
      asrModelPath: asrOut.path,
      enAsrModelPath: enAsrOut.path,
      vadModelPath: vadOut.path,
      campplusModelPath: camOut.path,
    );
  }

  Future<void> _extractAsset(String assetKey, File dest) async {
    final data = await rootBundle.load(assetKey);
    try {
      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      final isGzip = bytes.length >= 2 && bytes[0] == 0x1F && bytes[1] == 0x8B;
      final tmp = File('${dest.path}.part');
      if (tmp.existsSync()) tmp.deleteSync();
      if (isGzip) {
        final outSink = tmp.openWrite();
        try {
          await Stream<List<int>>.value(bytes)
              .transform(gzip.decoder)
              .pipe(outSink);
        } catch (_) {
          await outSink.close();
          if (tmp.existsSync()) tmp.deleteSync();
          rethrow;
        }
      } else {
        await tmp.writeAsBytes(bytes, flush: true);
      }
      if (dest.existsSync()) dest.deleteSync();
      await tmp.rename(dest.path);
    } finally {
      rootBundle.evict(assetKey);
    }
  }
}
