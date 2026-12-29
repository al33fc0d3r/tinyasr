import 'package:material_ui/material_ui.dart';

import '../../../domain/models/app_settings.dart';
import '../../app_controller.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final s = controller.settings;
        final unprocessedSupported =
            controller.deviceInfo['unprocessedSupported'] as bool? ?? false;

        return Scaffold(
          appBar: AppBar(title: const Text('Settings')),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              const Text(
                'Recording',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                initialValue: s.audioSource,
                decoration: InputDecoration(
                  labelText: 'Audio source',
                  helperText: unprocessedSupported
                      ? 'Device reports UNPROCESSED is supported.'
                      : 'Device reports UNPROCESSED unsupported (AUTO uses VOICE_RECOGNITION).',
                  border: const OutlineInputBorder(),
                ),
                items: const [
                  DropdownMenuItem(value: 'AUTO', child: Text('AUTO (UNPROCESSED → VOICE_RECOGNITION)')),
                  DropdownMenuItem(value: 'UNPROCESSED', child: Text('UNPROCESSED')),
                  DropdownMenuItem(value: 'VOICE_RECOGNITION', child: Text('VOICE_RECOGNITION')),
                  DropdownMenuItem(value: 'MIC', child: Text('MIC')),
                  DropdownMenuItem(value: 'CAMCORDER', child: Text('CAMCORDER')),
                ],
                onChanged: (v) {
                  if (v != null) {
                    controller.updateSettings(s.copyWith(audioSource: v));
                  }
                },
              ),
              SwitchListTile(
                title: const Text('Stereo recording'),
                subtitle: const Text(
                  'Request CHANNEL_IN_STEREO; keep stereo WAV, process mono mean.',
                ),
                value: s.stereo,
                onChanged: (v) => controller.updateSettings(s.copyWith(stereo: v)),
              ),
              const Divider(height: 28),
              const Text(
                'Stages',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
              SwitchListTile(
                title: const Text('Run transcription (tinyasr)'),
                value: s.runAsr,
                onChanged: (v) {
                  if (!v && !s.runSpeakers) return;
                  controller.updateSettings(s.copyWith(runAsr: v));
                },
              ),
              SwitchListTile(
                title: const Text('Run speaker diarization (CAM++)'),
                value: s.runSpeakers,
                onChanged: (v) {
                  if (!v && !s.runAsr) return;
                  controller.updateSettings(s.copyWith(runSpeakers: v));
                },
              ),
              const Divider(height: 28),
              const Text(
                'ASR (tinyasr)',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<int>(
                initialValue: s.asrBeam,
                decoration: const InputDecoration(
                  labelText: 'Beam width',
                  helperText: 'Keep 1 by default (beam 4 dropped speech in tests).',
                  border: OutlineInputBorder(),
                ),
                items: const [
                  DropdownMenuItem(value: 1, child: Text('1 (greedy, recommended)')),
                  DropdownMenuItem(value: 2, child: Text('2')),
                  DropdownMenuItem(value: 4, child: Text('4 (default in tinyasr; re-test bug)')),
                ],
                onChanged: (v) {
                  if (v != null) {
                    controller.updateSettings(s.copyWith(asrBeam: v));
                  }
                },
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<int>(
                initialValue: s.asrThreads,
                decoration: const InputDecoration(
                  labelText: 'ASR threads',
                  helperText: 'Auto pins worker thread to big cores and uses that count.',
                  border: OutlineInputBorder(),
                ),
                items: const [
                  DropdownMenuItem(value: 0, child: Text('Auto (big core count)')),
                  DropdownMenuItem(value: 1, child: Text('1')),
                  DropdownMenuItem(value: 2, child: Text('2')),
                  DropdownMenuItem(value: 4, child: Text('4')),
                  DropdownMenuItem(value: 6, child: Text('6')),
                  DropdownMenuItem(value: 8, child: Text('8')),
                ],
                onChanged: (v) {
                  if (v != null) {
                    controller.updateSettings(s.copyWith(asrThreads: v));
                  }
                },
              ),
              const Divider(height: 28),
              const Text(
                'Speaker Pipeline (Silero VAD + CAM++)',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              Text('VAD threshold: ${s.vadThreshold.toStringAsFixed(2)}'),
              Slider(
                min: 0.20,
                max: 0.85,
                divisions: 13,
                value: s.vadThreshold.clamp(0.20, 0.85),
                label: s.vadThreshold.toStringAsFixed(2),
                onChanged: (v) => controller.updateSettings(
                  s.copyWith(vadThreshold: double.parse(v.toStringAsFixed(2))),
                ),
              ),
              const Text(
                'Lower values (e.g. 0.30) catch quieter far-field speech.',
                style: TextStyle(fontSize: 12, color: Colors.black54),
              ),
              const SizedBox(height: 16),
              Text('Clustering threshold t: ${s.clusterThreshold.toStringAsFixed(2)}'),
              Slider(
                min: 0.25,
                max: 1.00,
                divisions: 15,
                value: s.clusterThreshold.clamp(0.25, 1.00),
                label: s.clusterThreshold.toStringAsFixed(2),
                onChanged: (v) => controller.updateSettings(
                  s.copyWith(clusterThreshold: double.parse(v.toStringAsFixed(2))),
                ),
              ),
              SwitchListTile(
                title: const Text('Centring (default off)'),
                subtitle: const Text(
                  'l2norm(e - mean(e)). Helps 3–12 speakers, can split 1 speaker.',
                ),
                value: s.centering,
                onChanged: (v) => controller.updateSettings(s.copyWith(centering: v)),
              ),
              const Divider(height: 28),
              const Text(
                'Log Export',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
              SwitchListTile(
                title: const Text('Include transcript text in log exports'),
                subtitle: const Text('Audio is never included in log export zips.'),
                value: s.includeTranscriptInLogs,
                onChanged: (v) => controller.updateSettings(
                  s.copyWith(includeTranscriptInLogs: v),
                ),
              ),
              const SizedBox(height: 16),
              OutlinedButton(
                onPressed: () => controller.updateSettings(const AppSettings()),
                child: const Text('Reset defaults'),
              ),
            ],
          ),
        );
      },
    );
  }
}
