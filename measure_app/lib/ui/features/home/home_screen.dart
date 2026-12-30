import 'package:material_ui/material_ui.dart';

import '../../../domain/models/run_models.dart';
import '../../app_controller.dart';
import '../../core/theme_colors.dart';
import '../processing/processing_screen.dart';
import '../results/results_screen.dart';
import '../settings/settings_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  bool _openingPending = false;
  bool _processingScreenOpen = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChange);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChange);
    super.dispose();
  }

  void _openProcessingScreen() {
    if (_processingScreenOpen || !mounted) return;
    _processingScreenOpen = true;
    Navigator.of(context)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => ProcessingScreen(controller: widget.controller),
          ),
        )
        .whenComplete(() => _processingScreenOpen = false);
  }

  void _onControllerChange() {
    final pending = widget.controller.consumePendingOpenResult();
    if (pending != null && mounted && !_openingPending) {
      _openingPending = true;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        final nav = Navigator.of(context);
        if (_processingScreenOpen) {
          _processingScreenOpen = false;
          nav.pop();
        }
        await nav.push(
          MaterialPageRoute<void>(
            builder: (_) => ResultsScreen(
              controller: widget.controller,
              initialRun: pending,
            ),
          ),
        );
        _openingPending = false;
      });
    }
  }

  Future<void> _onRecordPressed() async {
    final c = widget.controller;
    if (c.isRecording) {
      final procFuture = c.stopRecordingAndProcess();
      _openProcessingScreen();
      await procFuture;
    } else {
      final err = await c.startRecording();
      if (err != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
      }
    }
  }

  Future<void> _onImportPressed() async {
    final c = widget.controller;
    final runFuture = c.importAndProcess();
    // Wait briefly so if user cancels picker we don't flash ProcessingScreen.
    Future<void>.delayed(const Duration(milliseconds: 250), () {
      if (mounted && c.isProcessing) {
        _openProcessingScreen();
      }
    });
    await runFuture;
  }

  Future<void> _showExportDialog() async {
    var includeTranscript = widget.controller.settings.includeTranscriptInLogs;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: const Text('Export logs (.zip)'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Includes all run logs (including interrupted runs), result JSONs, '
                'RTTM files, logcat dump, and summary.txt. Audio is NEVER included.',
              ),
              const SizedBox(height: 12),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Include transcript text'),
                value: includeTranscript,
                onChanged: (v) => setState(() => includeTranscript = v),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Export ZIP'),
            ),
          ],
        ),
      ),
    );
    if (confirmed == true) {
      await widget.controller.exportLogsZip(includeTranscript: includeTranscript);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final c = widget.controller;
        if (!c.isInitialized) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }

        final s = c.settings;
        final dev = c.deviceInfo;
        final unprocessed = dev['unprocessedSupported'] as bool? ?? false;
        final effectiveSource = s.resolveAudioSource(unprocessedSupported: unprocessed);

        return Scaffold(
          appBar: AppBar(
            title: const Text('ASR Measure'),
            actions: [
              IconButton(
                tooltip: 'Export logs',
                icon: const Icon(Icons.archive_outlined),
                onPressed: c.runs.isEmpty ? null : _showExportDialog,
              ),
              IconButton(
                tooltip: 'Settings',
                icon: const Icon(Icons.settings),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => SettingsScreen(controller: c),
                  ),
                ),
              ),
            ],
          ),
          body: Column(
            children: [
              if (c.modelStatusText != null)
                MaterialBanner(
                  content: Text(c.modelStatusText!),
                  actions: const [SizedBox.shrink()],
                ),
              if (c.initError != null)
                MaterialBanner(
                  content: Text('Init error: ${c.initError}'),
                  actions: const [SizedBox.shrink()],
                ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          '${dev["manufacturer"] ?? ""} ${dev["model"] ?? "Android"} · '
                          'Android ${dev["androidVersion"] ?? "?"} · '
                          '${dev["cpuCoreCount"] ?? "?"} cores',
                          style: const TextStyle(fontSize: 12, color: Colors.black54),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Source: $effectiveSource (${s.stereo ? "stereo" : "mono"}) · '
                          'beam=${s.asrBeam} · thr=${s.asrThreads == 0 ? "auto" : s.asrThreads} · '
                          'VAD=${s.vadThreshold.toStringAsFixed(2)} · '
                          '${s.clusteringMethod == "spectral" ? "cl=spectral(${s.exactSpeakers ?? "auto"})" : "cl=legacy(t=${s.clusterThreshold.toStringAsFixed(2)})"}',
                          style: const TextStyle(fontSize: 12, color: Colors.black87),
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            for (final src in const [
                              ('UNPROCESSED', 'UNPROCESSED'),
                              ('VOICE_RECOGNITION', 'VOICE_REC'),
                              ('MIC', 'MIC'),
                              ('VOICE_COMMUNICATION', 'VOICE_COMM'),
                              ('CAMCORDER', 'CAMCORDER'),
                            ])
                              ChoiceChip(
                                visualDensity: VisualDensity.compact,
                                label: Text(src.$2, style: const TextStyle(fontSize: 10)),
                                selected: s.audioSource == src.$1 ||
                                    (s.audioSource == 'AUTO' &&
                                        effectiveSource == src.$1),
                                onSelected: (c.isRecording || c.isProcessing)
                                    ? null
                                    : (_) => c.updateSettings(
                                          s.copyWith(audioSource: src.$1),
                                        ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        if (c.isRecording)
                          Center(
                            child: Text(
                              formatDurationSec(c.recordingDurationSec),
                              style: const TextStyle(
                                fontSize: 36,
                                fontWeight: FontWeight.bold,
                                color: Colors.red,
                              ),
                            ),
                          ),
                        const SizedBox(height: 12),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: c.isRecording ? Colors.red : null,
                            minimumSize: const Size.fromHeight(48),
                          ),
                          icon: Icon(c.isRecording ? Icons.stop : Icons.mic),
                          label: Text(
                            c.isRecording ? 'Stop & Process' : 'Record Meeting',
                          ),
                          onPressed: c.isProcessing ? null : _onRecordPressed,
                        ),
                        const SizedBox(height: 10),
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size.fromHeight(44),
                          ),
                          icon: const Icon(Icons.upload_file),
                          label: const Text('Import Audio File'),
                          onPressed: (c.isRecording || c.isProcessing) ? null : _onImportPressed,
                        ),
                        if (c.isProcessing)
                          Padding(
                            padding: const EdgeInsets.only(top: 10),
                            child: TextButton.icon(
                              icon: const Icon(Icons.hourglass_top),
                              label: Text(
                                'Processing (${c.currentStage}) — View progress',
                              ),
                              onPressed: () => Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) => ProcessingScreen(controller: c),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Past Runs',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                  ),
                ),
              ),
              Expanded(
                child: c.runs.isEmpty
                    ? const Center(
                        child: Text('No runs yet. Record or import an audio clip.'),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        itemCount: c.runs.length,
                        itemBuilder: (context, idx) => _buildRunTile(c.runs[idx]),
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildRunTile(RunResult run) {
    final badgeColor = switch (run.status) {
      RunStatus.completed => Colors.green,
      RunStatus.failed => Colors.red,
      RunStatus.interrupted => Colors.orange,
      RunStatus.running => Colors.blue,
    };
    final micSource = run.sourceType == 'recorded'
        ? (run.inputInfo['actualSource'] ?? run.inputInfo['requestedSource'] ?? 'recorded')
        : 'imported';
    final rerunTag = run.parentRunId != null ? ' · Re-run' : '';
    final fbTag = run.asrSummary != null
        ? ' · fb:${run.asrSummary!.setting}(ml=${run.asrSummary!.segmentsKeptMl}/en=${run.asrSummary!.segmentsKeptEn})'
        : '';
    final memTag = run.maxVmRssKb != null
        ? 'hwm ${formatKbMb(run.peakVmHwmKb)} · rss ${formatKbMb(run.maxVmRssKb)}'
        : 'peak ${formatKbMb(run.peakVmHwmKb)}';

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: ListTile(
        leading: Icon(
          run.sourceType == 'recorded' ? Icons.mic : Icons.audio_file,
          color: badgeColor,
        ),
        title: Text(
          '${run.runId} · ${formatDurationSec(run.audioDurationSec)}$rerunTag',
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
        subtitle: Text(
          '${run.status.name.toUpperCase()} · $micSource · ${run.speakers.length} spk · '
          '${run.wordCount} words$fbTag · RTF ${run.totalRtf.toStringAsFixed(2)} · '
          '$memTag',
          style: const TextStyle(fontSize: 11),
        ),
        trailing: IconButton(
          icon: const Icon(Icons.delete_outline, size: 20),
          onPressed: () => _confirmDelete(run),
        ),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => ResultsScreen(
              controller: widget.controller,
              initialRun: run,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _confirmDelete(RunResult run) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete run?'),
        content: Text('Delete ${run.runId} including audio and logs?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await widget.controller.deleteRun(run.runId);
    }
  }
}
