import 'package:material_ui/material_ui.dart';

const List<Color> kSpeakerColors = <Color>[
  Color(0xFF1565C0), // Blue 800
  Color(0xFFC62828), // Red 800
  Color(0xFF2E7D32), // Green 800
  Color(0xFFEF6C00), // Orange 800
  Color(0xFF6A1B9A), // Purple 800
  Color(0xFF00838F), // Cyan 800
  Color(0xFFAD1457), // Pink 800
  Color(0xFF4E342E), // Brown 800
  Color(0xFF558B2F), // Light Green 800
  Color(0xFF283593), // Indigo 800
  Color(0xFF9E9D24), // Lime 800
  Color(0xFF37474F), // Blue Grey 800
];

Color speakerColor(int speakerId) {
  if (speakerId < 0) return const Color(0xFF757575);
  return kSpeakerColors[speakerId % kSpeakerColors.length];
}

String formatDurationSec(double sec) {
  if (!sec.isFinite || sec <= 0) return '00:00';
  final total = sec.round();
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  final mm = m.toString().padLeft(2, '0');
  final ss = s.toString().padLeft(2, '0');
  return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
}

String formatKbMb(int? kb) {
  if (kb == null || kb < 0) return 'n/a';
  return '${(kb / 1024.0).toStringAsFixed(1)} MB';
}
