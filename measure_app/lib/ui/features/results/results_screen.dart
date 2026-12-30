import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../../domain/diarization/attribution.dart';
import '../../../domain/models/run_models.dart';
import '../../../domain/models/transcript_models.dart';
import '../../app_controller.dart';
import '../../core/theme_colors.dart';

class ResultsScreen extends StatefulWidget {
  const ResultsScreen({
    super.key,
    required this.controller,
    required this.initialRun,
  });

  final AppController controller;
  final RunResult initialRun;

  @override
  State<ResultsScreen> createState() => _ResultsScreenState();
}

class _ResultsScreenState extends State<ResultsScreen> {
  late RunResult _run;
  int? _speakerFilter;
  bool _bySpeakerView = false;
  late String _clusteringMethod;
  int? _exactSpeakers;
  late double _threshold;
  late bool _centering;
  late TextEditingController _maxKController;
  bool _reclustering = false;
  bool _includeTranscriptExport = true;

  @override
  void initState() {
    super.initState();
    _run = widget.initialRun;
    final hasWinCache = widget.controller.hasWindowEmbeddingsCache(_run);
    final rawMethod = _run.clusteringStats?.method ?? _run.settings.clusteringMethod;
    _clusteringMethod =
        (rawMethod == 'spectral' && hasWinCache) ? 'spectral' : 'legacy';
    _exactSpeakers = _run.settings.exactSpeakers;
    _threshold = _run.settings.clusterThreshold.clamp(0.25, 1.00);
    _centering = _run.settings.centering;
    _maxKController = TextEditingController(
      text: _run.settings.maxK?.toString() ?? '',
    );
    _includeTranscriptExport = widget.controller.settings.includeTranscriptInLogs;
  }

  @override
  void dispose() {
    _maxKController.dispose();
    super.dispose();
  }

  int? _parsedMaxK() {
    final raw = _maxKController.text.trim();
    if (raw.isEmpty) return null;
    final val = int.tryParse(raw);
    return (val != null && val >= 1) ? val : null;
  }

  Future<void> _applyRecluster({
    String? clusteringMethod,
    int? exactSpeakers,
    bool updateExactSpeakers = false,
    double? threshold,
    bool? centering,
    bool updateMaxK = false,
  }) async {
    if (!_run.hasEmbeddingsCache || _reclustering) return;
    final nextMethod = clusteringMethod ?? _clusteringMethod;
    if (nextMethod == 'spectral' &&
        !widget.controller.hasWindowEmbeddingsCache(_run)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Raw window embeddings are not cached for this older run; staying on legacy clustering.',
          ),
        ),
      );
      return;
    }
    final nextExact = updateExactSpeakers ? exactSpeakers : _exactSpeakers;
    final nextT = threshold ?? _threshold;
    final nextCenter = centering ?? _centering;
    final nextMaxK = updateMaxK ? _parsedMaxK() : _run.settings.maxK;
    setState(() {
      _clusteringMethod = nextMethod;
      _exactSpeakers = nextExact;
      _threshold = nextT;
      _centering = nextCenter;
      _reclustering = true;
    });
    try {
      final updated = await widget.controller.reclusterRun(
        _run,
        clusteringMethod: nextMethod,
        exactSpeakers: nextExact,
        threshold: nextT,
        centering: nextCenter,
        maxK: nextMaxK,
      );
      if (mounted) {
        setState(() {
          _run = updated;
          _clusteringMethod =
              updated.clusteringStats?.method ?? nextMethod;
          if (_speakerFilter != null &&
              !updated.speakers.any((s) => s.id == _speakerFilter)) {
            _speakerFilter = null;
          }
        });
      }
    } finally {
      if (mounted) {
        setState(() => _reclustering = false);
      }
    }
  }

  List<TranscriptTurn> _buildTurns() {
    final labels = <int, String>{
      for (final s in _run.speakers) s.id: s.label,
    };
    return buildTranscriptTurns(_run.words, labels);
  }

  Future<void> _copyText(List<TranscriptTurn> turns) async {
    final text = formatTurnsPlainText(turns);
    await widget.controller.copyTranscriptText(text);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Transcript copied to clipboard')),
      );
    }
  }

  Future<void> _confirmShareRecording() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Share meeting recording?'),
        content: const Text(
          'This shares the raw WAV audio file (stereo if recorded in stereo), '
          'which contains meeting voices. Continue?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Share WAV'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await widget.controller.shareRecording(_run);
    }
  }

  Future<void> _confirmDeleteRun() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete this run?'),
        content: const Text('Deletes the audio recording, logs, and results for this run.'),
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
    if (ok == true && mounted) {
      await widget.controller.deleteRun(_run.runId);
      if (mounted) Navigator.pop(context);
    }
  }

  String _formatRunHeader() {
    final parsed = DateTime.tryParse(_run.createdAtIso)?.toLocal();
    if (parsed != null) {
      String two(int n) => n.toString().padLeft(2, '0');
      return '${parsed.year}-${two(parsed.month)}-${two(parsed.day)} '
          '${two(parsed.hour)}:${two(parsed.minute)} · ${formatDurationSec(_run.audioDurationSec)}';
    }
    return '${_run.runId} · ${formatDurationSec(_run.audioDurationSec)}';
  }

  Future<void> _confirmRerunAsr() async {
    final c = widget.controller;
    if (c.isProcessing || c.isRecording) return;
    final s = c.settings;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Re-run ASR on this recording?'),
        content: Text(
          'Re-transcribes the stored audio with your current ASR settings and saves a new linked run:\n\n'
          '• English fallback: ${s.englishFallback}\n'
          '• Thresholds: ${s.fallbackMinWordsPerSec.toStringAsFixed(2)} w/s, ${s.fallbackMinWordRatio.toStringAsFixed(2)}×\n'
          '• Beam: ${s.asrBeam}, Threads: ${s.asrThreads == 0 ? "auto" : s.asrThreads}\n\n'
          'Speaker clusters and cached VAD segments are reused.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Re-run ASR'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      try {
        final rerunFuture = c.rerunAsr(_run);
        if (mounted) {
          Navigator.of(context).pop();
        }
        await rerunFuture;
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Re-run ASR failed: $e')),
          );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final turns = _buildTurns();
        return DefaultTabController(
          length: 2,
          child: Scaffold(
            appBar: AppBar(
              title: Text(
                _formatRunHeader(),
                style: const TextStyle(fontSize: 16),
              ),
              actions: [
                if (widget.controller.activePlayId != null)
                  IconButton(
                    tooltip: 'Stop playback',
                    icon: const Icon(Icons.stop_circle_outlined),
                    onPressed: widget.controller.stopPlayback,
                  ),
              ],
              bottom: const TabBar(
                tabs: [
                  Tab(text: 'Transcript'),
                  Tab(text: 'Measurements & Logs'),
                ],
              ),
            ),
            body: TabBarView(
              children: [
                _buildTranscriptTab(turns),
                _buildMeasurementsTab(),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildTranscriptTab(List<TranscriptTurn> allTurns) {
    final filteredTurns = _speakerFilter == null
        ? allTurns
        : allTurns.where((t) => t.speaker == _speakerFilter).toList();

    return Column(
      children: [
        if (_run.hasEmbeddingsCache) _buildReclusterControls(),
        if (_run.speakers.isNotEmpty) _buildSpeakerStrip(),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            children: [
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('Conversation')),
                  ButtonSegment(value: true, label: Text('By speaker')),
                ],
                selected: {_bySpeakerView},
                onSelectionChanged: (sel) {
                  setState(() => _bySpeakerView = sel.first);
                },
              ),
              const Spacer(),
              IconButton(
                tooltip: 'Copy plain text',
                icon: const Icon(Icons.copy),
                onPressed: filteredTurns.isEmpty ? null : () => _copyText(filteredTurns),
              ),
              IconButton(
                tooltip: 'Share plain text',
                icon: const Icon(Icons.share),
                onPressed: filteredTurns.isEmpty
                    ? null
                    : () => widget.controller.shareTranscriptText(
                          formatTurnsPlainText(filteredTurns),
                        ),
              ),
            ],
          ),
        ),
        if (_speakerFilter != null && !_bySpeakerView)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                Text(
                  'Filtered: Speaker ${_speakerFilter! + 1} (${filteredTurns.length} turns)',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: speakerColor(_speakerFilter!),
                  ),
                ),
                TextButton(
                  onPressed: () => setState(() => _speakerFilter = null),
                  child: const Text('Clear'),
                ),
              ],
            ),
          ),
        Expanded(
          child: _bySpeakerView
              ? _buildBySpeakerList(allTurns)
              : _buildConversationList(filteredTurns),
        ),
      ],
    );
  }

  Widget _buildReclusterControls() {
    final stats = _run.clusteringStats;
    final hasWinCache = widget.controller.hasWindowEmbeddingsCache(_run);
    final isExact = _exactSpeakers != null;

    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 6,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '${_run.speakers.length} speaker${_run.speakers.length == 1 ? "" : "s"}',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    if (_reclustering) ...[
                      const SizedBox(width: 8),
                      const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ],
                  ],
                ),
                SegmentedButton<String>(
                  style: const ButtonStyle(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  segments: [
                    ButtonSegment(
                      value: 'spectral',
                      label: const Text('Auto (spectral)', style: TextStyle(fontSize: 11)),
                      enabled: hasWinCache,
                    ),
                    const ButtonSegment(
                      value: 'legacy',
                      label: Text('Legacy', style: TextStyle(fontSize: 11)),
                    ),
                  ],
                  selected: {_clusteringMethod},
                  onSelectionChanged: _reclustering
                      ? null
                      : (sel) => _applyRecluster(clusteringMethod: sel.first),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (_clusteringMethod == 'spectral') ...[
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const Text('Speakers:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                  SegmentedButton<bool>(
                    style: const ButtonStyle(
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    segments: const [
                      ButtonSegment(value: false, label: Text('Auto', style: TextStyle(fontSize: 12))),
                      ButtonSegment(value: true, label: Text('Exact N', style: TextStyle(fontSize: 12))),
                    ],
                    selected: {isExact},
                    onSelectionChanged: _reclustering
                        ? null
                        : (sel) {
                            final wantExact = sel.first;
                            _applyRecluster(
                              exactSpeakers: wantExact
                                  ? (_exactSpeakers ?? _run.speakers.length.clamp(1, 16))
                                  : null,
                              updateExactSpeakers: true,
                            );
                          },
                  ),
                  if (isExact)
                    DropdownButton<int>(
                      isDense: true,
                      value: _exactSpeakers!.clamp(1, 16),
                      items: [
                        for (var k = 1; k <= 16; k++)
                          DropdownMenuItem(value: k, child: Text('$k')),
                      ],
                      onChanged: _reclustering
                          ? null
                          : (v) {
                              if (v != null) {
                                _applyRecluster(
                                  exactSpeakers: v,
                                  updateExactSpeakers: true,
                                );
                              }
                            },
                    ),
                ],
              ),
              if (stats != null && stats.method == 'spectral')
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    'win=${stats.totalWindows} sampled=${stats.sampledWindows}'
                    '${stats.samplingStep > 1 ? " (step ${stats.samplingStep})" : ""}'
                    ' · p=${stats.chosenP ?? "-"} · k=${stats.kBeforeMergeGuard ?? "-"}→${stats.kAfterMergeGuard ?? stats.clustersFinal}'
                    '${stats.merges.isNotEmpty ? " (${stats.merges.length} guard merge)" : ""}'
                    ' · ${stats.wallSec.toStringAsFixed(2)}s',
                    style: const TextStyle(fontSize: 11, color: Colors.black54),
                  ),
                ),
            ] else ...[
              Row(
                children: [
                  Text(
                    't = ${_threshold.toStringAsFixed(2)}',
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
                  ),
                  const Spacer(),
                  const Text('Center', style: TextStyle(fontSize: 12)),
                  Switch(
                    value: _centering,
                    onChanged: (v) => _applyRecluster(centering: v),
                  ),
                ],
              ),
              Slider(
                min: 0.25,
                max: 1.00,
                divisions: 15,
                value: _threshold.clamp(0.25, 1.00),
                label: _threshold.toStringAsFixed(2),
                onChanged: (v) {
                  setState(() => _threshold = double.parse(v.toStringAsFixed(2)));
                },
                onChangeEnd: (v) => _applyRecluster(
                  threshold: double.parse(v.toStringAsFixed(2)),
                ),
              ),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _maxKController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Max speakers (legacy optional)',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      onSubmitted: (_) => _applyRecluster(updateMaxK: true),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.tonal(
                    onPressed: _reclustering
                        ? null
                        : () => _applyRecluster(updateMaxK: true),
                    child: const Text('Apply'),
                  ),
                ],
              ),
              if (stats != null && stats.capApplied)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'Cap applied: ${stats.forcedMerges} forced merge(s).',
                    style: const TextStyle(fontSize: 12, color: Colors.deepOrange),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildSpeakerStrip() {
    return SizedBox(
      height: 82,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        itemCount: _run.speakers.length,
        itemBuilder: (context, idx) {
          final spk = _run.speakers[idx];
          final color = speakerColor(spk.id);
          final selected = _speakerFilter == spk.id;
          return Container(
            margin: const EdgeInsets.symmetric(horizontal: 4),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: selected ? color.withValues(alpha: 0.16) : Colors.grey.shade100,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: selected ? color : Colors.grey.shade300,
                width: selected ? 2 : 1,
              ),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                InkWell(
                  onTap: () {
                    setState(() {
                      _speakerFilter = selected ? null : spk.id;
                    });
                  },
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircleAvatar(radius: 5, backgroundColor: color),
                      const SizedBox(width: 6),
                      Text(
                        '${spk.label} · ${formatDurationSec(spk.totalSpeechSec)} (${spk.sharePct.toStringAsFixed(0)}%)',
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var c = 0; c < spk.samples.length; c++)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: _samplePlayButton(spk, spk.samples[c], c),
                      ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _samplePlayButton(SpeakerInfo spk, SpeakerSampleClip clip, int idx) {
    final playId = 'sample_${spk.id}_$idx';
    final playing = widget.controller.activePlayId == playId;
    return InkWell(
      onTap: () => widget.controller.playRange(
        wavPath: _run.playbackWavPath,
        startSec: clip.start,
        endSec: clip.end,
        playId: playId,
      ),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: playing ? speakerColor(spk.id) : Colors.white,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: speakerColor(spk.id)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              playing ? Icons.stop : Icons.play_arrow,
              size: 12,
              color: playing ? Colors.white : speakerColor(spk.id),
            ),
            Text(
              clip.label,
              style: TextStyle(
                fontSize: 10,
                color: playing ? Colors.white : speakerColor(spk.id),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _modelTagChip(String? tag) {
    if (tag == null || tag.isEmpty) return const SizedBox.shrink();
    final (bg, fg) = switch (tag) {
      'EN' => (const Color(0xFFE3F2FD), const Color(0xFF0D47A1)),
      'ML+EN' => (const Color(0xFFFFF3E0), const Color(0xFFE65100)),
      _ => (const Color(0xFFE8F5E9), const Color(0xFF1B5E20)),
    };
    return Container(
      margin: const EdgeInsets.only(left: 6),
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: fg.withValues(alpha: 0.4)),
      ),
      child: Text(
        tag,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: fg,
        ),
      ),
    );
  }

  Widget _buildConversationList(List<TranscriptTurn> turns) {
    if (turns.isEmpty) {
      return Center(
        child: Text(
          _run.errorMessage ??
              (_run.settings.runAsr
                  ? 'No transcript turns produced.'
                  : 'ASR was disabled for this run (speakers only).'),
          textAlign: TextAlign.center,
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      itemCount: turns.length,
      itemBuilder: (context, idx) {
        final t = turns[idx];
        final playId = 'turn_${idx}_${t.start.toStringAsFixed(2)}';
        final isPlaying = widget.controller.activePlayId == playId;
        final color = speakerColor(t.speaker);
        return InkWell(
          onTap: () => widget.controller.playRange(
            wavPath: _run.playbackWavPath,
            startSec: t.start,
            endSec: t.end,
            playId: playId,
          ),
          child: Container(
            margin: const EdgeInsets.symmetric(vertical: 4),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: isPlaying ? color.withValues(alpha: 0.14) : Colors.white,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: isPlaying ? color : Colors.grey.shade300,
                width: isPlaying ? 2 : 1,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: color,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        t.label,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      formatTimestampMmSs(t.start),
                      style: const TextStyle(fontSize: 12, color: Colors.black54),
                    ),
                    _modelTagChip(t.modelTag),
                    const Spacer(),
                    Icon(
                      isPlaying ? Icons.volume_up : Icons.play_arrow,
                      size: 16,
                      color: color,
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(t.text, style: const TextStyle(fontSize: 15, height: 1.35)),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildBySpeakerList(List<TranscriptTurn> allTurns) {
    if (_run.speakers.isEmpty) {
      return const Center(child: Text('No speakers detected.'));
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      itemCount: _run.speakers.length,
      itemBuilder: (context, idx) {
        final spk = _run.speakers[idx];
        final color = speakerColor(spk.id);
        final spkTurns = allTurns.where((t) => t.speaker == spk.id).toList();
        return Card(
          margin: const EdgeInsets.symmetric(vertical: 4),
          child: ExpansionTile(
            initiallyExpanded: idx == 0,
            leading: CircleAvatar(backgroundColor: color, radius: 10),
            title: Text(
              '${spk.label}  ·  ${formatDurationSec(spk.totalSpeechSec)} (${spk.sharePct.toStringAsFixed(1)}%)',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            subtitle: Text('${spkTurns.length} turn(s) · ${spk.unitCount} unit(s)'),
            children: [
              for (var i = 0; i < spkTurns.length; i++)
                _buildCompactSpeakerTurn(spkTurns[i], color, 'spk_${spk.id}_$i'),
            ],
          ),
        );
      },
    );
  }

  Widget _buildCompactSpeakerTurn(TranscriptTurn t, Color color, String playId) {
    final isPlaying = widget.controller.activePlayId == playId;
    return ListTile(
      dense: true,
      selected: isPlaying,
      selectedTileColor: color.withValues(alpha: 0.14),
      leading: Text(
        formatTimestampMmSs(t.start),
        style: TextStyle(fontSize: 12, color: color, fontWeight: FontWeight.w600),
      ),
      title: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(t.text),
          _modelTagChip(t.modelTag),
        ],
      ),
      trailing: Icon(isPlaying ? Icons.stop : Icons.play_arrow, color: color, size: 18),
      onTap: () => widget.controller.playRange(
        wavPath: _run.playbackWavPath,
        startSec: t.start,
        endSec: t.end,
        playId: playId,
      ),
    );
  }

  Widget _buildMeasurementsTab() {
    final logLines = widget.controller.readRunLogTail(_run.runId, 200);
    final dev = _run.deviceInfo;
    final inp = _run.inputInfo;
    final channelStats = inp['channelStats'] as Map<String, dynamic>?;
    final cs = _run.clusteringStats;
    final asr = _run.asrSummary;
    final hasAudio = File(_run.playbackWavPath).existsSync();
    final canRerun = hasAudio &&
        !widget.controller.isProcessing &&
        !widget.controller.isRecording;

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              icon: const Icon(Icons.replay),
              label: const Text('Re-run ASR'),
              onPressed: canRerun ? _confirmRerunAsr : null,
            ),
            FilledButton.tonalIcon(
              icon: const Icon(Icons.archive_outlined),
              label: const Text('Export logs zip'),
              onPressed: () => widget.controller.exportLogsZip(
                includeTranscript: _includeTranscriptExport,
              ),
            ),
            OutlinedButton.icon(
              icon: const Icon(Icons.data_object),
              label: const Text('Share JSON'),
              onPressed: () => widget.controller.shareRunJson(
                _run,
                includeTranscript: _includeTranscriptExport,
              ),
            ),
            OutlinedButton.icon(
              icon: const Icon(Icons.list_alt),
              label: const Text('Share RTTM'),
              onPressed: () => widget.controller.shareRunRttm(_run),
            ),
            OutlinedButton.icon(
              icon: const Icon(Icons.audio_file),
              label: const Text('Share recording'),
              onPressed: hasAudio ? _confirmShareRecording : null,
            ),
            if (widget.controller.hasFloatDump(_run.runId))
              OutlinedButton.icon(
                icon: const Icon(Icons.bug_report_outlined),
                label: const Text('Share float32 dump'),
                onPressed: () async {
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: const Text('Share tinyasr float32 dump?'),
                      content: const Text(
                        'This shares tinyasr_pushed_f32.raw containing the raw mono '
                        'float32 meeting audio pushed to tinyasr. Continue?',
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx, false),
                          child: const Text('Cancel'),
                        ),
                        FilledButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          child: const Text('Share .raw'),
                        ),
                      ],
                    ),
                  );
                  if (ok == true) {
                    await widget.controller.shareFloatDump(_run);
                  }
                },
              ),
            TextButton.icon(
              icon: const Icon(Icons.delete_outline, color: Colors.red),
              label: const Text('Delete run', style: TextStyle(color: Colors.red)),
              onPressed: _confirmDeleteRun,
            ),
          ],
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Include transcript text in exports'),
          value: _includeTranscriptExport,
          onChanged: (v) => setState(() => _includeTranscriptExport = v),
        ),
        const Divider(),
        _kv('Run ID', _run.runId),
        if (_run.parentRunId != null) _kv('Re-run of', _run.parentRunId!),
        _kv('Status', _run.status.name),
        if (_run.errorMessage != null) _kv('Error', _run.errorMessage!),
        _kv('App / Commit / Build', '${_run.appVersion} / ${_run.gitCommit} / ${_run.buildType}'),
        _kv('Audio duration', '${_run.audioDurationSec.toStringAsFixed(2)} s'),
        _kv('Total wall time', '${_run.totalWallSec.toStringAsFixed(2)} s'),
        _kv('Total RTF', _run.totalRtf.toStringAsFixed(3)),
        _kv('Peak VmHWM', '${formatKbMb(_run.peakVmHwmKb)} (reset=${_run.hwmResetOk ?? "n/a"})'),
        _kv('Max VmRSS', formatKbMb(_run.maxVmRssKb)),
        _kv('Battery', '${_run.batteryStartPct ?? "?"}% → ${_run.batteryEndPct ?? "?"}%'),
        _kv('Thermal', '${_run.thermalStart ?? "?"} → ${_run.thermalEnd ?? "?"}'),
        _kv(
          'Counts',
          'VAD=${_run.vadSegmentCount}  win=${_run.windowCount}  units=${_run.unitCount}  words=${_run.wordCount}  spk=${_run.speakers.length}',
        ),
        if (cs != null && cs.method == 'spectral') ...[
          _kv(
            'Clustering',
            'spectral · exact=${cs.exactSpeakers ?? "auto"} · '
                'win=${cs.totalWindows} sampled=${cs.sampledWindows} (step=${cs.samplingStep})',
          ),
          _kv(
            'Spectral stats',
            'p=${cs.chosenP ?? "-"} · kmax=${cs.kmax ?? "-"} · '
                'k=${cs.kBeforeMergeGuard ?? "-"}→${cs.kAfterMergeGuard ?? cs.clustersFinal} · '
                'merges=${cs.merges.length} · mem=${formatKbMb(cs.extraMemoryKb)} · '
                'wall=${cs.wallSec.toStringAsFixed(2)}s',
          ),
          for (final m in cs.merges)
            Text(
              '  guard merge: (${m.clusterA}, ${m.clusterB}) cos=${m.similarity.toStringAsFixed(4)}',
              style: const TextStyle(fontFamily: 'monospace', fontSize: 10),
            ),
        ] else if (cs != null)
          _kv(
            'Clustering',
            'legacy · t=${cs.threshold.toStringAsFixed(2)} center=${cs.centering} maxK=${cs.maxK ?? "-"} '
                'pre=${cs.clustersBeforeCleanup} post=${cs.clustersAfterCleanup} final=${cs.clustersFinal} '
                'cap=${cs.capApplied} merges=${cs.forcedMerges}',
          ),
        if (asr != null) ...[
          const Divider(),
          const Text('ASR English Fallback', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          _kv(
            'Mode / EN loaded',
            '${asr.setting} · enLoaded=${asr.enModelLoaded} · >=${asr.minWordsPerSec} w/s · >=${asr.minWordRatio}×',
          ),
          _kv(
            'Segments',
            'total=${asr.segmentCount} · ml=${asr.segmentsKeptMl} · en=${asr.segmentsKeptEn} · '
                'fbRan=${asr.segmentsFallbackRan} · extra=${asr.extraAsrWallSec.toStringAsFixed(2)}s',
          ),
          for (final seg in asr.segments)
            Text(
              '#${seg.index} ${seg.start.toStringAsFixed(1)}–${seg.end.toStringAsFixed(1)}s (${seg.duration.toStringAsFixed(1)}s) '
              'ml=${seg.mlWords}(${seg.mlWallSec.toStringAsFixed(2)}s) '
              '${seg.enRan ? "en=${seg.enWords}(${seg.enWallSec?.toStringAsFixed(2)}s)" : "en=skip"} '
              '→ ${seg.choice.toUpperCase()} (${seg.reason})',
              style: const TextStyle(fontFamily: 'monospace', fontSize: 10),
            ),
        ],
        if (_run.modelMemory.isNotEmpty) ...[
          const Divider(),
          const Text('Model Memory Breakdown', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          for (final m in _run.modelMemory)
            Text(
              '${m.model.padRight(11)} ΔRSS=${formatKbMb(m.deltaRssKb)}  '
              'after=${formatKbMb(m.rssAfterKb)}  HWM=${formatKbMb(m.hwmAfterKb)}  '
              'freed=${formatKbMb(m.rssAfterFreeKb)}  load=${m.loadWallSec?.toStringAsFixed(2) ?? "?"}s',
              style: const TextStyle(fontFamily: 'monospace', fontSize: 10),
            ),
        ],
        const Divider(),
        const Text('Stage Timings', style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 6),
        for (final st in _run.stageTimings)
          Text(
            '${st.stage.padRight(12)} ${st.wallSec.toStringAsFixed(2).padLeft(7)}s  '
            'RTF=${st.rtf.toStringAsFixed(3)}  HWM=${formatKbMb(st.vmHwmKb)}  '
            'bat=${st.batteryStartPct ?? "?"}→${st.batteryEndPct ?? "?"}%  '
            'therm=${st.thermalStart ?? "?"}→${st.thermalEnd ?? "?"}',
            style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
          ),
        const Divider(),
        const Text('Device & Audio Input', style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 4),
        _kv('Device', '${dev["manufacturer"] ?? ""} ${dev["model"] ?? ""} (Android ${dev["androidVersion"] ?? "?"})'),
        _kv('CPU / RAM', '${dev["cpuCoreCount"] ?? "?"} cores · ${dev["totalRamBytes"] == null ? "?" : "${((dev["totalRamBytes"] as num) / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB"}'),
        _kv('Input', 'src=${inp["source"]} container=${inp["container"]} codec=${inp["codec"]} ${inp["sampleRate"]}Hz ch=${inp["channels"]}'),
        if (inp['actualSource'] != null)
          _kv('Mic source', 'req=${inp["requestedSource"]} actual=${inp["actualSource"]} unprocessedSupported=${inp["unprocessedSupported"]}'),
        if (channelStats != null)
          _kv(
            'Stereo check (first 10s)',
            '${channelStats["duplicatedMono"] == true ? "DUPLICATED MONO" : "REAL STEREO"} · '
                'corr=${channelStats["correlation"] is num ? (channelStats["correlation"] as num).toStringAsFixed(4) : "n/a"} · '
                'distinct=${channelStats["channelsDistinct"]} · '
                'identical=${((channelStats["identicalFraction"] as num? ?? 0) * 100).toStringAsFixed(1)}%',
          ),
        const Divider(),
        Text(
          'Run Log (last ${logLines.length} lines)',
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 6),
        Container(
          height: 300,
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: const Color(0xFF1E1E1E),
            borderRadius: BorderRadius.circular(6),
          ),
          child: SingleChildScrollView(
            child: SelectableText(
              logLines.join('\n'),
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 10,
                color: Color(0xFFD4D4D4),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _kv(String key, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 140,
            child: Text(key, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12)),
          ),
          Expanded(child: Text(value, style: const TextStyle(fontSize: 12))),
        ],
      ),
    );
  }
}
