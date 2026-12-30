import 'package:material_ui/material_ui.dart';

import '../../../domain/models/app_settings.dart';
import '../../app_controller.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _probing = false;

  Future<void> _runStereoProbe() async {
    if (_probing) return;
    setState(() => _probing = true);
    try {
      final results = await widget.controller.probeStereoSources(durationMs: 1500);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Stereo source probe (1.5 s each)'),
          content: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final r in results) _buildProbeRow(r),
                const SizedBox(height: 8),
                const Text(
                  'All results were logged to app_events.jsonl (included in log export zip).',
                  style: TextStyle(fontSize: 11, color: Colors.black54),
                ),
              ],
            ),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Close'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Stereo probe failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _probing = false);
    }
  }

  Widget _buildProbeRow(Map<String, dynamic> r) {
    final src = r['source'] ?? '?';
    if (r['supported'] != true) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Text('$src: unsupported (${r["error"] ?? "unknown"})',
            style: const TextStyle(fontSize: 12, color: Colors.red)),
      );
    }
    final ch = r['actualChannels'];
    final stats = r['channelStats'] as Map<Object?, Object?>?;
    if (stats == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Text('$src: ch=$ch (mono only)', style: const TextStyle(fontSize: 12)),
      );
    }
    final corr = stats['correlation'];
    final corrStr = corr is num ? corr.toStringAsFixed(4) : 'n/a';
    final ident = ((stats['identicalFraction'] as num? ?? 0) * 100).toStringAsFixed(1);
    final dup = stats['duplicatedMono'] == true;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Text(
        '$src: ch=$ch · ${dup ? "DUPLICATED MONO" : "REAL STEREO"} · corr=$corrStr · identical=$ident%',
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: dup ? Colors.deepOrange : Colors.green.shade800,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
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
                  DropdownMenuItem(value: 'VOICE_COMMUNICATION', child: Text('VOICE_COMMUNICATION')),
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
              OutlinedButton.icon(
                icon: _probing
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.hearing),
                label: Text(
                  _probing
                      ? 'Probing sources (~7.5 s)...'
                      : 'Probe stereo sources (incl. CAMCORDER)',
                ),
                onPressed: _probing ? null : _runStereoProbe,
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
              DropdownButtonFormField<String>(
                initialValue: s.englishFallback,
                decoration: const InputDecoration(
                  labelText: 'English fallback',
                  helperText: 'Auto runs EN per segment (>=1.5s) when ML gives too few words.',
                  border: OutlineInputBorder(),
                ),
                items: const [
                  DropdownMenuItem(value: 'auto', child: Text('auto (recommended)')),
                  DropdownMenuItem(value: 'off', child: Text('off (continuous ML only)')),
                  DropdownMenuItem(value: 'always_both', child: Text('always both (measure full cost)')),
                ],
                onChanged: (v) {
                  if (v != null) {
                    controller.updateSettings(s.copyWith(englishFallback: v));
                  }
                },
              ),
              const SizedBox(height: 12),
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
              const SizedBox(height: 8),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text(
                  'Advanced ASR & debug settings',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                ),
                children: [
                  const SizedBox(height: 4),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Fallback trigger: ML < ${s.fallbackMinWordsPerSec.toStringAsFixed(2)} words/s',
                    ),
                  ),
                  Slider(
                    min: 0.1,
                    max: 2.0,
                    divisions: 19,
                    value: s.fallbackMinWordsPerSec.clamp(0.1, 2.0),
                    label: s.fallbackMinWordsPerSec.toStringAsFixed(2),
                    onChanged: (v) => controller.updateSettings(
                      s.copyWith(
                        fallbackMinWordsPerSec: double.parse(v.toStringAsFixed(2)),
                      ),
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Keep EN if >= ${s.fallbackMinWordRatio.toStringAsFixed(2)}× ML words',
                    ),
                  ),
                  Slider(
                    min: 1.0,
                    max: 3.0,
                    divisions: 20,
                    value: s.fallbackMinWordRatio.clamp(1.0, 3.0),
                    label: s.fallbackMinWordRatio.toStringAsFixed(2),
                    onChanged: (v) => controller.updateSettings(
                      s.copyWith(
                        fallbackMinWordRatio: double.parse(v.toStringAsFixed(2)),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    initialValue: s.tinyAsrKernel,
                    decoration: const InputDecoration(
                      labelText: 'ASR SIMD kernel override (debug)',
                      helperText: 'Cached per process; restart app after changing.',
                      border: OutlineInputBorder(),
                    ),
                    items: const [
                      DropdownMenuItem(value: 'auto', child: Text('auto (default)')),
                      DropdownMenuItem(value: 'f32', child: Text('f32 (reference fallback)')),
                      DropdownMenuItem(value: 'scalar', child: Text('scalar')),
                      DropdownMenuItem(value: 'neon', child: Text('neon')),
                      DropdownMenuItem(value: 'dot', child: Text('dot (dotprod)')),
                      DropdownMenuItem(value: 'i8mm', child: Text('i8mm')),
                    ],
                    onChanged: (v) {
                      if (v != null) {
                        controller.updateSettings(s.copyWith(tinyAsrKernel: v));
                      }
                    },
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Dump tinyasr float32 input (debug)'),
                    subtitle: const Text(
                      'Writes exact float32 samples pushed to tinyasr_file_push to '
                      'tinyasr_pushed_f32.raw. Never included in log export zips.',
                    ),
                    value: s.dumpTinyAsrInput,
                    onChanged: (v) => controller.updateSettings(
                      s.copyWith(dumpTinyAsrInput: v),
                    ),
                  ),
                ],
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
              DropdownButtonFormField<String>(
                key: ValueKey('clustering_${s.clusteringMethod}'),
                initialValue: s.clusteringMethod,
                decoration: const InputDecoration(
                  labelText: 'Clustering method',
                  helperText:
                      'Spectral (NME-SC on VAD windows) automatically counts speakers.',
                  border: OutlineInputBorder(),
                ),
                items: const [
                  DropdownMenuItem(
                    value: 'spectral',
                    child: Text('auto (spectral)'),
                  ),
                  DropdownMenuItem(
                    value: 'legacy',
                    child: Text('legacy (threshold)'),
                  ),
                ],
                onChanged: (v) {
                  if (v != null) {
                    controller.updateSettings(s.copyWith(clusteringMethod: v));
                  }
                },
              ),
              if (s.clusteringMethod == 'spectral') ...[
                const SizedBox(height: 12),
                DropdownButtonFormField<int>(
                  key: ValueKey('speakers_${s.exactSpeakers ?? 0}'),
                  initialValue: s.exactSpeakers ?? 0,
                  decoration: const InputDecoration(
                    labelText: 'Speakers',
                    helperText:
                        'Auto picks the speaker count with NME-SC and the 0.75 merge guard. '
                        'Exact N skips auto-counting and the merge guard.',
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    const DropdownMenuItem(value: 0, child: Text('Auto')),
                    for (var k = 1; k <= 16; k++)
                      DropdownMenuItem(value: k, child: Text('Exact $k')),
                  ],
                  onChanged: (v) {
                    if (v == null) return;
                    if (v == 0) {
                      controller.updateSettings(
                        s.copyWith(clearExactSpeakers: true),
                      );
                    } else {
                      controller.updateSettings(s.copyWith(exactSpeakers: v));
                    }
                  },
                ),
              ] else ...[
                const SizedBox(height: 16),
                Text(
                  'Clustering threshold t: ${s.clusterThreshold.toStringAsFixed(2)}',
                ),
                Slider(
                  min: 0.25,
                  max: 1.00,
                  divisions: 15,
                  value: s.clusterThreshold.clamp(0.25, 1.00),
                  label: s.clusterThreshold.toStringAsFixed(2),
                  onChanged: (v) => controller.updateSettings(
                    s.copyWith(
                      clusterThreshold: double.parse(v.toStringAsFixed(2)),
                    ),
                  ),
                ),
                SwitchListTile(
                  title: const Text('Centring (default off)'),
                  subtitle: const Text(
                    'l2norm(e - mean(e)). Helps 3–12 speakers, can split 1 speaker.',
                  ),
                  value: s.centering,
                  onChanged: (v) =>
                      controller.updateSettings(s.copyWith(centering: v)),
                ),
              ],
              const Divider(height: 28),
              const Text(
                'Log Export',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
              SwitchListTile(
                title: const Text('Include transcript text in log exports'),
                subtitle: const Text('Audio and float32 dumps are never included in log export zips.'),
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
