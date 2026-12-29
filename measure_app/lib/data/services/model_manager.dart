import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

class ModelPaths {
  const ModelPaths({
    required this.asrModelPath,
    required this.vadModelPath,
    required this.campplusModelPath,
  });

  final String asrModelPath;
  final String vadModelPath;
  final String campplusModelPath;
}

/// Extracts and gunzips bundled model assets into the app files directory on first run.
class ModelManager {
  ModelManager(this._modelsDir);

  final Directory _modelsDir;

  static const _asrAsset = 'assets/models/ta-te-kn-ml.tzf.gz';
  static const _vadAsset = 'assets/models/silero_vad.onnx.gz';
  static const _campplusAsset =
      'assets/models/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx';

  Future<ModelPaths> ensureModelsExtracted({
    void Function(String status)? onStatus,
  }) async {
    await _modelsDir.create(recursive: true);

    final asrOut = File(p.join(_modelsDir.path, 'ta-te-kn-ml.tzf'));
    final vadOut = File(p.join(_modelsDir.path, 'silero_vad.onnx'));
    final camOut = File(
      p.join(
        _modelsDir.path,
        '3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx',
      ),
    );

    if (!asrOut.existsSync() || asrOut.lengthSync() < 1024 * 1024) {
      onStatus?.call('Extracting Malayalam ASR model...');
      await _extractGzipAsset(_asrAsset, asrOut);
    }
    if (!vadOut.existsSync() || vadOut.lengthSync() < 100 * 1024) {
      onStatus?.call('Extracting Silero VAD model...');
      await _extractGzipAsset(_vadAsset, vadOut);
    }
    if (!camOut.existsSync() || camOut.lengthSync() < 1024 * 1024) {
      onStatus?.call('Extracting CAM++ speaker model...');
      await _copyRawAsset(_campplusAsset, camOut);
    }

    return ModelPaths(
      asrModelPath: asrOut.path,
      vadModelPath: vadOut.path,
      campplusModelPath: camOut.path,
    );
  }

  Future<void> _extractGzipAsset(String assetKey, File dest) async {
    final data = await rootBundle.load(assetKey);
    final compressed = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    final tmp = File('${dest.path}.part');
    if (tmp.existsSync()) tmp.deleteSync();
    final outSink = tmp.openWrite();
    try {
      await Stream<List<int>>.value(compressed)
          .transform(gzip.decoder)
          .pipe(outSink);
    } catch (_) {
      await outSink.close();
      if (tmp.existsSync()) tmp.deleteSync();
      rethrow;
    }
    if (dest.existsSync()) dest.deleteSync();
    await tmp.rename(dest.path);
  }

  Future<void> _copyRawAsset(String assetKey, File dest) async {
    final data = await rootBundle.load(assetKey);
    final bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    final tmp = File('${dest.path}.part');
    await tmp.writeAsBytes(bytes, flush: true);
    if (dest.existsSync()) dest.deleteSync();
    await tmp.rename(dest.path);
  }
}
