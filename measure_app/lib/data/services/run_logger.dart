import 'dart:convert';
import 'dart:io';

/// Append-only JSONL run logger that flushes after every line so logs survive
/// crashes, OOM kills, and Android process termination.
class RunLogger {
  RunLogger(this.file, {Stopwatch? clock})
      : _clock = clock ?? (Stopwatch()..start()) {
    file.parent.createSync(recursive: true);
  }

  final File file;
  final Stopwatch _clock;
  final List<String> _recentLines = <String>[];
  static const int _maxInMemoryLines = 250;

  void log(
    String event, {
    String level = 'INFO',
    Map<String, dynamic> fields = const <String, dynamic>{},
  }) {
    final entry = <String, dynamic>{
      'ts_ms': DateTime.now().millisecondsSinceEpoch,
      'mono_ms': _clock.elapsedMilliseconds,
      'level': level,
      'event': event,
      'fields': fields,
    };
    final line = jsonEncode(entry);
    // Flush synchronously on every write so OOM/SIGKILL preserves up to the last event.
    file.writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
    _recentLines.add(line);
    if (_recentLines.length > _maxInMemoryLines) {
      _recentLines.removeAt(0);
    }
  }

  void warn(String event, [Map<String, dynamic> fields = const {}]) =>
      log(event, level: 'WARN', fields: fields);

  void error(
    String event, {
    Object? err,
    StackTrace? stackTrace,
    Map<String, dynamic> fields = const {},
  }) {
    log(
      event,
      level: 'ERROR',
      fields: <String, dynamic>{
        ...fields,
        if (err != null) 'error': err.toString(),
        if (stackTrace != null) 'stack': stackTrace.toString(),
      },
    );
  }

  /// Returns up to the last [limit] lines from the in-memory tail buffer.
  List<String> recentTail([int limit = 200]) {
    if (_recentLines.length <= limit) return List<String>.from(_recentLines);
    return _recentLines.sublist(_recentLines.length - limit);
  }

  /// Reads the last [limit] non-empty lines from any JSONL log file on disk.
  static List<String> readTailFromFile(File file, [int limit = 200]) {
    if (!file.existsSync()) return const [];
    final lines = file.readAsLinesSync().where((l) => l.trim().isNotEmpty).toList();
    if (lines.length <= limit) return lines;
    return lines.sublist(lines.length - limit);
  }

  /// Returns true if the JSONL log contains a `run_end` event.
  static bool hasRunEndEvent(File file) {
    if (!file.existsSync()) return false;
    try {
      for (final line in file.readAsLinesSync()) {
        if (line.trim().isEmpty) continue;
        final obj = jsonDecode(line);
        if (obj is Map<String, dynamic> && obj['event'] == 'run_end') {
          return true;
        }
      }
    } catch (_) {
      return false;
    }
    return false;
  }

  /// Optionally redacts transcript words inside a JSONL string for log export.
  static String maybeRedactTranscript(String rawJsonl, {required bool includeTranscript}) {
    if (includeTranscript) return rawJsonl;
    final out = StringBuffer();
    for (final line in rawJsonl.split('\n')) {
      if (line.trim().isEmpty) continue;
      try {
        final map = jsonDecode(line);
        if (map is Map<String, dynamic>) {
          final fields = map['fields'];
          if (fields is Map<String, dynamic>) {
            fields.remove('text');
            fields.remove('sampleText');
            fields.remove('words');
          }
          out.writeln(jsonEncode(map));
          continue;
        }
      } catch (_) {
      }
      out.writeln(line);
    }
    return out.toString();
  }
}
