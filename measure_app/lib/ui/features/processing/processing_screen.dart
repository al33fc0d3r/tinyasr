import 'package:material_ui/material_ui.dart';

import '../../app_controller.dart';
import '../../core/theme_colors.dart';

class ProcessingScreen extends StatelessWidget {
  const ProcessingScreen({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final pct = (controller.currentStageProgress * 100).round().clamp(0, 100);
        final stageLabel = controller.currentStage.isEmpty
            ? 'Preparing'
            : controller.currentStage.toUpperCase();
        final tail = controller.liveLogTail.length > 18
            ? controller.liveLogTail.sublist(controller.liveLogTail.length - 18)
            : controller.liveLogTail;

        return Scaffold(
          appBar: AppBar(title: const Text('Processing Meeting')),
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Stage: $stageLabel ($pct%)',
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                LinearProgressIndicator(
                  value: controller.currentStageProgress > 0
                      ? controller.currentStageProgress
                      : null,
                  minHeight: 10,
                ),
                const SizedBox(height: 8),
                Text(controller.progressMessage),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    Chip(label: Text('VAD segments: ${controller.liveVadSegments}')),
                    Chip(
                      label: Text(
                        'Windows: ${controller.liveWindowsDone}/${controller.liveWindowsTotal}',
                      ),
                    ),
                    Chip(label: Text('Words: ${controller.liveWordsCount}')),
                    Chip(label: Text('VmRSS: ${formatKbMb(controller.liveVmRssKb)}')),
                  ],
                ),
                const SizedBox(height: 16),
                const Text(
                  'Runs sequentially off the UI thread. Safe to turn off screen (foreground service active).',
                  style: TextStyle(fontSize: 12, color: Colors.black54),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Recent log events',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 6),
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1E1E1E),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: ListView.builder(
                      reverse: true,
                      itemCount: tail.length,
                      itemBuilder: (context, idx) {
                        final line = tail[tail.length - 1 - idx];
                        return Text(
                          line,
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 10,
                            color: Color(0xFFD4D4D4),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
