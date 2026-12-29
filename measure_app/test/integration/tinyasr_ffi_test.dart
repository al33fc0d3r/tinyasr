import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:measure_app/data/services/run_logger.dart';
import 'package:measure_app/data/services/tinyasr_runner.dart';
import 'package:path/path.dart' as p;

/// Builds a stereo PCM16 WAV from a mono PCM16 WAV by duplicating each frame
/// across both channels (matching what phones returning duplicated mono produce).
void _writeStereoDuplicateWav(String monoPath, String stereoPath) {
  final raw = File(monoPath).readAsBytesSync();
  final bd = ByteData.sublistView(raw);
  // Find data chunk in mono wav (simple scan for 'data').
  var off = 12;
  var dataOffset = 44;
  var dataLen = 0;
  var sampleRate = 16000;
  while (off + 8 <= raw.length) {
    final id = String.fromCharCodes(raw.sublist(off, off + 4));
    final size = bd.getUint32(off + 4, Endian.little);
    if (id == 'fmt ') {
      sampleRate = bd.getUint32(off + 8 + 4, Endian.little);
    } else if (id == 'data') {
      dataOffset = off + 8;
      dataLen = size;
      break;
    }
    off += 8 + size + (size.isOdd ? 1 : 0);
  }
  final frames = dataLen ~/ 2;
  final outDataLen = frames * 4;
  final out = ByteData(44 + outDataLen);
  void ascii(int pos, String s) {
    for (var i = 0; i < s.length; i++) {
      out.setUint8(pos + i, s.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  out.setUint32(4, 36 + outDataLen, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  out.setUint32(16, 16, Endian.little);
  out.setUint16(20, 1, Endian.little);
  out.setUint16(22, 2, Endian.little); // stereo
  out.setUint32(24, sampleRate, Endian.little);
  out.setUint32(28, sampleRate * 4, Endian.little);
  out.setUint16(32, 4, Endian.little);
  out.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  out.setUint32(40, outDataLen, Endian.little);
  for (var i = 0; i < frames; i++) {
    final s = bd.getInt16(dataOffset + i * 2, Endian.little);
    out.setInt16(44 + i * 4, s, Endian.little);
    out.setInt16(44 + i * 4 + 2, s, Endian.little);
  }
  File(stereoPath).writeAsBytesSync(out.buffer.asUint8List());
}

void main() {
  final libPath = Platform.environment['TINYASR_TEST_LIB'] ??
      p.normalize('native/tinyasr_ffi/target/release/libtinyasr_ffi.so');
  final asrModelPath = Platform.environment['TINYASR_TEST_MODEL'] ??
      p.normalize('test_models/en-es-it-pt.tzf');
  final vadModelPath = Platform.environment['TINYASR_TEST_VAD'] ??
      p.normalize('assets/models/silero_vad.onnx');
  final wavPath = p.normalize('test/fixtures/jfk.wav');

  final ready = File(libPath).existsSync() &&
      File(asrModelPath).existsSync() &&
      File(vadModelPath).existsSync() &&
      File(wavPath).existsSync();

  test(
    'transcribeWavWithTinyAsr transcribes mono and stereo WAV with beam=1 and threads=4, dumps exact float32 buffer, and logs first tinyasr_file_next verbatim',
    () {
      final tmpDir = Directory.systemTemp.createTempSync('tinyasr_int_test_');
      try {
        final stereoWav = p.join(tmpDir.path, 'jfk_stereo.wav');
        _writeStereoDuplicateWav(wavPath, stereoWav);

        final dumpMono = p.join(tmpDir.path, 'mono_pushed_f32.raw');
        final logMono = RunLogger(File(p.join(tmpDir.path, 'mono.jsonl')));
        final resMono = transcribeWavWithTinyAsr(
          libraryPath: libPath,
          asrModelPath: asrModelPath,
          vadModelPath: vadModelPath,
          wavPath: wavPath,
          lang: 'en',
          beam: 1,
          requestedThreads: 1,
          pinBigCores: false,
          dumpFloatOutputPath: dumpMono,
          logger: logMono,
        );

        expect(resMono.sampleRate, equals(16000));
        expect(resMono.channels, equals(1));
        expect(resMono.words.length, greaterThanOrEqualTo(15));
        expect(resMono.firstNextVerbatim, isNotNull);
        expect(resMono.firstNextVerbatim, contains('"text"'));
        expect(resMono.dumpedBytes, equals(resMono.totalSamplesPushed * 4));
        expect(File(dumpMono).lengthSync(), equals(resMono.dumpedBytes));
        expect(resMono.chunkStats.every((s) => s.nonFiniteCount == 0), isTrue);
        expect(resMono.chunkStats.first.minVal, greaterThanOrEqualTo(-1.0));
        expect(resMono.chunkStats.first.maxVal, lessThanOrEqualTo(1.0));

        // Verify stereo duplicate with 4 threads matches mono word count closely.
        final dumpStereo = p.join(tmpDir.path, 'stereo_pushed_f32.raw');
        final logStereo = RunLogger(File(p.join(tmpDir.path, 'stereo.jsonl')));
        final resStereo = transcribeWavWithTinyAsr(
          libraryPath: libPath,
          asrModelPath: asrModelPath,
          vadModelPath: vadModelPath,
          wavPath: stereoWav,
          lang: 'en',
          beam: 1,
          requestedThreads: 4,
          pinBigCores: false,
          dumpFloatOutputPath: dumpStereo,
          logger: logStereo,
        );

        expect(resStereo.channels, equals(2));
        expect(resStereo.totalSamplesPushed, equals(resMono.totalSamplesPushed));
        expect(resStereo.words.length, greaterThanOrEqualTo(15));
        expect(
          resStereo.words.map((w) => w.text).join(' '),
          equals(resMono.words.map((w) => w.text).join(' ')),
        );
        expect(
          File(dumpStereo).readAsBytesSync(),
          equals(File(dumpMono).readAsBytesSync()),
        );
        expect(
          logStereo.recentTail().any((l) => l.contains('tinyasr_first_next_verbatim')),
          isTrue,
        );
      } finally {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      }
    },
    skip: ready
        ? false
        : 'Set TINYASR_TEST_LIB, TINYASR_TEST_MODEL, TINYASR_TEST_VAD (or build host libtinyasr_ffi.so).',
  );
}
