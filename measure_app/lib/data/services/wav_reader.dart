import 'dart:io';
import 'dart:typed_data';

class WavHeaderInfo {
  const WavHeaderInfo({
    required this.sampleRate,
    required this.channels,
    required this.bitsPerSample,
    required this.audioFormat,
    required this.dataOffset,
    required this.dataSizeBytes,
  });

  final int sampleRate;
  final int channels;
  final int bitsPerSample;
  final int audioFormat;
  final int dataOffset;
  final int dataSizeBytes;

  int get blockAlign => channels * (bitsPerSample ~/ 8);
  int get totalFrames => blockAlign > 0 ? dataSizeBytes ~/ blockAlign : 0;
  double get durationSec => sampleRate > 0 ? totalFrames / sampleRate : 0.0;
}

/// Streaming PCM16 WAV reader that never holds an entire recording in memory.
/// Supports mono and stereo PCM16 WAV files and downmixes stereo to mono mean.
class StreamingWavReader {
  StreamingWavReader._(this._raf, this.header);

  final RandomAccessFile _raf;
  final WavHeaderInfo header;

  static StreamingWavReader openSync(String path) {
    final file = File(path);
    final raf = file.openSync(mode: FileMode.read);
    try {
      final header = _parseHeader(raf, file.lengthSync());
      raf.setPositionSync(header.dataOffset);
      return StreamingWavReader._(raf, header);
    } catch (_) {
      raf.closeSync();
      rethrow;
    }
  }

  static WavHeaderInfo readHeaderSync(String path) {
    final reader = openSync(path);
    try {
      return reader.header;
    } finally {
      reader.closeSync();
    }
  }

  static WavHeaderInfo _parseHeader(RandomAccessFile raf, int fileLen) {
    final riff = raf.readSync(12);
    if (riff.length < 12) {
      throw const FormatException('WAV file too short');
    }
    final riffTag = String.fromCharCodes(riff.sublist(0, 4));
    final waveTag = String.fromCharCodes(riff.sublist(8, 12));
    if (riffTag != 'RIFF' || waveTag != 'WAVE') {
      throw FormatException('Invalid WAV header: $riffTag/$waveTag');
    }

    int audioFormat = 1;
    int channels = 1;
    int sampleRate = 16000;
    int bitsPerSample = 16;
    int? dataOffset;
    int? dataSize;

    while (raf.positionSync() + 8 <= fileLen) {
      final ch = raf.readSync(8);
      if (ch.length < 8) break;
      final id = String.fromCharCodes(ch.sublist(0, 4));
      final bd = ByteData.sublistView(ch);
      final size = bd.getUint32(4, Endian.little);
      if (id == 'fmt ') {
        final fmt = raf.readSync(size);
        if (fmt.length < 16) {
          throw const FormatException('Truncated WAV fmt chunk');
        }
        final fbd = ByteData.sublistView(fmt);
        audioFormat = fbd.getUint16(0, Endian.little);
        channels = fbd.getUint16(2, Endian.little);
        sampleRate = fbd.getUint32(4, Endian.little);
        bitsPerSample = fbd.getUint16(14, Endian.little);
        if (size.isOdd) {
          raf.setPositionSync(raf.positionSync() + 1);
        }
      } else if (id == 'data') {
        dataOffset = raf.positionSync();
        final maxAvailable = (fileLen - dataOffset).clamp(0, fileLen);
        dataSize = size > 0 && size <= maxAvailable ? size : maxAvailable;
        break;
      } else {
        final nextPos = raf.positionSync() + size + (size.isOdd ? 1 : 0);
        raf.setPositionSync(nextPos);
      }
    }

    if (dataOffset == null || dataSize == null) {
      throw const FormatException('WAV file missing data chunk');
    }
    if (audioFormat != 1 || bitsPerSample != 16) {
      throw FormatException(
        'StreamingWavReader requires PCM16 (format=1, bits=16), got format=$audioFormat bits=$bitsPerSample',
      );
    }
    if (channels <= 0 || sampleRate <= 0) {
      throw FormatException('Invalid WAV channels=$channels rate=$sampleRate');
    }
    return WavHeaderInfo(
      sampleRate: sampleRate,
      channels: channels,
      bitsPerSample: bitsPerSample,
      audioFormat: audioFormat,
      dataOffset: dataOffset,
      dataSizeBytes: dataSize,
    );
  }

  /// Reads up to [maxFrames] frames starting at [startFrame], returning mono
  /// float32 samples in `[-1.0, 1.0]` (channel mean when stereo/multichannel).
  Float32List readMonoChunkSync(int startFrame, int maxFrames) {
    final total = header.totalFrames;
    if (startFrame >= total || maxFrames <= 0) return Float32List(0);
    final frames = (startFrame + maxFrames <= total)
        ? maxFrames
        : (total - startFrame);
    final blockAlign = header.blockAlign;
    final byteOffset = header.dataOffset + startFrame * blockAlign;
    final byteCount = frames * blockAlign;

    rafSetPosSafe(byteOffset);
    final raw = _raf.readSync(byteCount);
    final actualFrames = raw.length ~/ blockAlign;
    final out = Float32List(actualFrames);
    final bd = ByteData.sublistView(raw);
    final ch = header.channels;

    if (ch == 1) {
      for (var i = 0; i < actualFrames; i++) {
        out[i] = bd.getInt16(i * 2, Endian.little) / 32768.0;
      }
    } else {
      final invCh = 1.0 / (ch * 32768.0);
      for (var i = 0; i < actualFrames; i++) {
        var sum = 0;
        final base = i * blockAlign;
        for (var c = 0; c < ch; c++) {
          sum += bd.getInt16(base + c * 2, Endian.little);
        }
        out[i] = sum * invCh;
      }
    }
    return out;
  }

  void rafSetPosSafe(int pos) {
    if (_raf.positionSync() != pos) {
      _raf.setPositionSync(pos);
    }
  }

  void closeSync() {
    _raf.closeSync();
  }
}
