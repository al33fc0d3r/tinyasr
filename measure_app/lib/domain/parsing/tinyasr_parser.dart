import 'dart:convert';

import '../models/transcript_models.dart';

/// Parses the JSON array returned by `tinyasr_file_next`, e.g.
/// `[{"text":"ഹലോ","start":0.52,"end":0.91},{"text":"world","start":0.95,"end":1.20,"join":true}]`.
List<AsrWord> parseTinyAsrWordsJson(String rawJson) {
  final trimmed = rawJson.trim();
  if (trimmed.isEmpty) return const [];
  final decoded = jsonDecode(trimmed);
  if (decoded is! List<dynamic>) {
    throw const FormatException('Expected a JSON array of words from tinyasr');
  }
  final words = <AsrWord>[];
  for (final item in decoded) {
    if (item is! Map<String, dynamic>) {
      throw FormatException('Expected word object in tinyasr output, got: $item');
    }
    words.add(AsrWord.fromJson(item));
  }
  return words;
}
