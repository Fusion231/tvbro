import 'dart:async';

import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../widgets/app_appearance.dart';
import '../dvr/dvr_service.dart';
import '../l10n/app_localizations.dart';
import '../dvr/dvr_scheduler.dart';
import '../player/player_screen.dart';
import '../theme.dart';

/// Device-local recordings and the current bounded timeshift session.
///
/// The service can be injected in widget tests; production uses its singleton.
class RecordingsScreen extends StatefulWidget {
  const RecordingsScreen({super.key, this.service, this.scheduler});

  final DvrService? service;
  final DvrScheduler? scheduler;

  @override
  State<RecordingsScreen> createState() => _RecordingsScreenState();
}

class _RecordingsScreenState extends State<RecordingsScreen> {
  late final DvrService _service = widget.service ?? DvrService.instance;
  late final DvrScheduler? _scheduler =
      widget.scheduler ??
      (widget.service == null ? DvrScheduler.instance : null);
  List<DvrSchedule> get _schedules => _scheduler?.schedules ?? const [];
  int get _itemCount => _schedules.length + _service.recordings.length;
  List<(String, List<Object>)> get _sections {
    final schedules = _schedules;
    return <(String, List<Object>)>[
      (
        'Scheduled recordings',
        schedules.where((item) => item.isPending).toList(),
      ),
      ('Saved recordings', _service.recordings),
      ('Schedule history', schedules.where((item) => !item.isPending).toList()),
    ].where((section) => section.$2.isNotEmpty).toList();
  }

  final ScrollController _listController = ScrollController();
  final FocusNode _listFocusNode = FocusNode(debugLabel: 'recordings.list');
  final GlobalKey _headerKey = GlobalKey(debugLabel: 'recordings.header');
  Timer? _clock;
  String? _initializationError;
  bool _loading = true;
  bool _working = false;
  int _selectedIndex = 0;
  bool _deleteColumn = false;
  double _rowExtent = 120;
  double _sectionExtent = 48;

  @override
  void initState() {
    super.initState();
    _service.addListener(_onServiceChanged);
    _scheduler?.addListener(_onServiceChanged);
    unawaited(_initialize());
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _service.activeRecording != null) setState(() {});
    });
  }

  @override
  void dispose() {
    _service.removeListener(_onServiceChanged);
    _scheduler?.removeListener(_onServiceChanged);
    _clock?.cancel();
    _listController.dispose();
    _listFocusNode.dispose();
    super.dispose();
  }

  Future<void> _initialize() async {
    try {
      await _service.ensureInitialized();
      await _scheduler?.ensureInitialized();
      if (!mounted) return;
      setState(() {
        _initializationError = null;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _initializationError = tr('Local recording storage could not be opened.');
        _loading = false;
      });
    }
  }

  void _onServiceChanged() {
    if (!mounted) return;
    setState(() {
      final count = _itemCount;
      if (count == 0) {
        _selectedIndex = 0;
        _deleteColumn = false;
      } else if (_selectedIndex >= count) {
        _selectedIndex = count - 1;
      }
    });
  }

  String _errorMessage(Object error) => error is DvrException
      ? tr(error.message)
      : tr('The recording could not be changed. Check local storage and try again.');

  void _showError(Object error) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(_errorMessage(error))));
  }

  Future<void> _runOperation(Future<void> Function() operation) async {
    if (_working) return;
    setState(() => _working = true);
    try {
      await operation();
    } catch (error) {
      _showError(error);
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _playRecording(DvrRecording recording) async {
    if (!_canPlay(recording)) return;
    await _runOperation(() async {
      final stream = await _service.recordingPlayback(recording);
      if (!mounted) return;
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => PlayerScreen(
            title: recording.programmeTitle?.trim().isNotEmpty == true
                ? recording.programmeTitle!.trim()
                : recording.channelName,
            sourceName: tr('On-device recording'),
            stream: stream,
          ),
        ),
      );
    });
  }

  Future<void> _stopRecording(DvrRecording recording) =>
      _runOperation(() => _service.stopRecording(recording.id));

  Future<void> _cancelSchedule(DvrSchedule schedule) =>
      _runOperation(() => _scheduler!.cancelSchedule(schedule.id));

  Future<void> _removeSchedule(DvrSchedule schedule) =>
      _runOperation(() => _scheduler!.removeSchedule(schedule.id));

  Future<void> _stopTimeshift() {
    final session = _service.activeSession;
    if (session == null) return Future<void>.value();
    return _runOperation(() => _service.stopTimeshift(session: session));
  }

  Future<void> _confirmDelete(DvrRecording recording) async {
    if (recording.status == DvrRecordingStatus.recording || _working) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(tr('Delete recording?')),
        content: Text(
          tr('Delete “{title}” from this device? This cannot be undone.', {
            'title': _displayTitle(recording),
          }),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(tr('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(tr('Delete')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _runOperation(() => _service.deleteRecording(recording.id));
  }

  bool _canPlay(DvrRecording recording) =>
      recording.hasMedia && recording.status != DvrRecordingStatus.recording;

  String _displayTitle(DvrRecording recording) {
    final programme = recording.programmeTitle?.trim();
    if (programme != null && programme.isNotEmpty) return programme;
    return recording.channelName;
  }

  KeyEventResult _onListKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final entries = _sections.expand((section) => section.$2).toList();
    if (entries.isEmpty) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown) {
      _select(_selectedIndex + 1, entries.length);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _select(_selectedIndex - 1, entries.length);
      return KeyEventResult.handled;
    }
    final entry = entries[_selectedIndex.clamp(0, entries.length - 1)];
    if (key == LogicalKeyboardKey.arrowRight) {
      final canDelete = entry is DvrSchedule
          ? !entry.isPending
          : (entry as DvrRecording).status != DvrRecordingStatus.recording;
      if (canDelete) {
        setState(() => _deleteColumn = true);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      setState(() => _deleteColumn = false);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.space) {
      if (entry is DvrSchedule) {
        if (entry.isPending) {
          unawaited(_cancelSchedule(entry));
        } else if (_deleteColumn) {
          unawaited(_removeSchedule(entry));
        }
        return KeyEventResult.handled;
      }
      final recording = entry as DvrRecording;
      if (_deleteColumn) {
        unawaited(_confirmDelete(recording));
      } else if (recording.status == DvrRecordingStatus.recording) {
        unawaited(_stopRecording(recording));
      } else if (_canPlay(recording)) {
        unawaited(_playRecording(recording));
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _select(int index, int count) {
    final next = index.clamp(0, count - 1).toInt();
    if (next != _selectedIndex) {
      setState(() {
        _selectedIndex = next;
        _deleteColumn = false;
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_listController.hasClients) return;
      final header = _headerKey.currentContext?.findRenderObject();
      final headerExtent = header is RenderBox ? header.size.height : 0.0;
      var top = headerExtent + next * _rowExtent;
      var end = 0;
      for (final section in _sections) {
        top += _sectionExtent;
        end += section.$2.length;
        if (next < end) break;
      }
      final position = _listController.position;
      final offset = position.pixels;
      final bottom = top + _rowExtent;
      final target = top < offset
          ? top
          : bottom > offset + position.viewportDimension
          ? bottom - position.viewportDimension
          : offset;
      if (target == offset) return;
      _listController.animateTo(
        target.clamp(0.0, position.maxScrollExtent).toDouble(),
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  Widget build(BuildContext context) =>
      AppAppearance(child: Builder(builder: _buildScreen));

  Widget _buildScreen(BuildContext context) {
    final textScale = (MediaQuery.textScalerOf(context).scale(16) / 16).clamp(
      1.0,
      2.0,
    );
    _rowExtent = 112 * textScale;
    _sectionExtent = 48 * textScale;
    if (_loading) {
      return Scaffold(
        appBar: AppBar(title: Text(tr('Recordings'))),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    if (_initializationError != null) {
      return Scaffold(
        appBar: AppBar(title: Text(tr('Recordings'))),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.folder_off_outlined, size: 48),
                const SizedBox(height: 16),
                Text(
                  tr('Local recording storage is unavailable.'),
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                Text(
                  _initializationError!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: AppColors.textLo),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Recordings')),
        actions: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.sizeOf(context).width * 0.48,
                ),
                child: Text(
                  tr('Saved on this device'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: Theme.of(context).textTheme.labelMedium
                      ?.copyWith(color: AppColors.textLo),
                ),
              ),
            ),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1120),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final wide = constraints.maxWidth >= 860 && textScale <= 1.3;
                  final storage = _StorageSummary(
                    service: _service,
                    hasPending: _schedules.any(
                      (schedule) => schedule.isPending,
                    ),
                  );
                  final list = _buildList(
                    context,
                    storage: wide ? null : storage,
                    showActionLabels:
                        constraints.maxWidth >= 540 && textScale <= 1.3,
                  );
                  if (!wide) return list;
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: list),
                      const SizedBox(width: 20),
                      SizedBox(
                        width: 310,
                        child: SingleChildScrollView(
                          primary: false,
                          padding: const EdgeInsets.only(top: 32, bottom: 16),
                          child: storage,
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildList(
    BuildContext context, {
    required Widget? storage,
    required bool showActionLabels,
  }) {
    final activeSession = _service.activeSession;
    final sections = _sections;
    final slivers = <Widget>[
      SliverToBoxAdapter(
        child: Column(
          key: _headerKey,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (storage != null && sections.isEmpty) storage,
            if (_service.notificationSuppressed &&
                _service.activeRecording != null)
              const _NotificationNotice(),
            if (activeSession != null)
              _TimeshiftCard(
                session: activeSession,
                working: _working,
                onStop: _stopTimeshift,
              ),
          ],
        ),
      ),
    ];
    var offset = 0;
    for (final (label, items) in sections) {
      final firstIndex = offset;
      offset += items.length;
      slivers.addAll([
        SliverToBoxAdapter(
          child: SizedBox(
            height: _sectionExtent,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Semantics(
                header: true,
                child: Text(
                  tr(label),
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
            ),
          ),
        ),
        SliverFixedExtentList(
          itemExtent: _rowExtent,
          delegate: SliverChildBuilderDelegate(
            (context, index) =>
                _buildRow(items[index], firstIndex + index, showActionLabels),
            childCount: items.length,
          ),
        ),
      ]);
    }
    if (sections.isEmpty) {
      slivers.add(
        const SliverFillRemaining(
          hasScrollBody: false,
          child: _EmptyRecordings(),
        ),
      );
    } else if (storage != null) {
      slivers.add(
        SliverPadding(
          padding: const EdgeInsets.only(top: 16),
          sliver: SliverToBoxAdapter(child: storage),
        ),
      );
    }
    slivers.add(const SliverToBoxAdapter(child: SizedBox(height: 16)));

    return Focus(
      focusNode: _listFocusNode,
      autofocus: true,
      onKeyEvent: _onListKey,
      onFocusChange: (_) {
        if (mounted) setState(() {});
      },
      child: CustomScrollView(controller: _listController, slivers: slivers),
    );
  }

  Widget _buildRow(Object item, int index, bool showActionLabels) {
    final selected = _listFocusNode.hasFocus && index == _selectedIndex;

    void select() {
      setState(() {
        _selectedIndex = index;
        _deleteColumn = false;
      });
      _listFocusNode.requestFocus();
    }

    if (item is DvrSchedule) {
      return _ScheduleRow(
        schedule: item,
        selected: selected,
        deleteColumn: _deleteColumn,
        working: _working,
        showActionLabels: showActionLabels,
        onSelect: select,
        onCancel: () => unawaited(_cancelSchedule(item)),
        onRemove: () => unawaited(_removeSchedule(item)),
      );
    }
    final recording = item as DvrRecording;
    return _RecordingRow(
      recording: recording,
      selected: selected,
      deleteColumn: _deleteColumn,
      working: _working,
      canPlay: _canPlay(recording),
      title: _displayTitle(recording),
      showActionLabels: showActionLabels,
      onSelect: () {
        select();
        if (_canPlay(recording)) {
          unawaited(_playRecording(recording));
        } else if (recording.status == DvrRecordingStatus.recording) {
          unawaited(_stopRecording(recording));
        }
      },
      onPlay: () => unawaited(_playRecording(recording)),
      onStop: () => unawaited(_stopRecording(recording)),
      onDelete: () => unawaited(_confirmDelete(recording)),
    );
  }
}

class _StorageSummary extends StatelessWidget {
  const _StorageSummary({required this.service, required this.hasPending});

  final DvrService service;
  final bool hasPending;

  @override
  Widget build(BuildContext context) {
    final quota = service.recordingQuotaBytes;
    final used = service.recordingBytes;
    final ratio = quota <= 0 ? 0.0 : (used / quota).clamp(0.0, 1.0).toDouble();
    final theme = Theme.of(context).textTheme;
    final secondary = theme.bodySmall?.copyWith(color: AppColors.textLo);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppAppearance.surface,
        borderRadius: BorderRadius.circular(AppAppearance.radius),
        border: Border.all(color: AppAppearance.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const _EntryIcon(Icons.storage_outlined),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(tr('Recording storage'), style: theme.titleMedium),
                    Text(
                      tr('{used} of {quota}', {
                        'used': _formatBytes(used),
                        'quota': _formatBytes(quota),
                      }),
                      style: secondary,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          LinearProgressIndicator(
            value: ratio,
            borderRadius: BorderRadius.circular(4),
          ),
          const SizedBox(height: 12),
          const Divider(),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.info_outline, size: 18, color: AppColors.textLo),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  tr(
                    'Multiple streams on the same account may cause buffering or interrupt recording.',
                  ),
                  style: secondary,
                ),
              ),
            ],
          ),
          if (hasPending) ...[
            const SizedBox(height: 10),
            Text(
              tr(
                Platform.isIOS
                    ? 'On iOS, scheduled starts and ongoing captures may be interrupted if TVBro is backgrounded or suspended. Keep TVBro open in the foreground; missed starts and partial recordings are checked after reopening.'
                    : 'Scheduled recording requires TVBro to remain running and the device awake. Missed starts are reported here after restart.',
              ),
              style: secondary,
            ),
          ],
          const SizedBox(height: 10),
          Text(
            tr(
              'Timeshift keeps up to {duration} or {size} in temporary local storage.',
              {
                'duration': _formatDuration(service.settings.maxBufferDuration),
                'size': _formatBytes(service.settings.maxBufferBytes),
              },
            ),
            style: secondary,
          ),
          const SizedBox(height: 6),
          Text(
            tr(
              'Recordings start and stop at complete stream segments; the first or last few seconds may differ from the button time.',
            ),
            style: secondary,
          ),
        ],
      ),
    );
  }
}

class _NotificationNotice extends StatelessWidget {
  const _NotificationNotice();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppAppearance.surface,
        borderRadius: BorderRadius.circular(AppAppearance.radius),
        border: Border.all(color: AppAppearance.line),
      ),
      child: Row(
        children: [
          Icon(Icons.notifications_off_outlined, color: AppColors.textLo),
          SizedBox(width: 10),
          Expanded(
            child: Text(
              tr('Android did not show the recording notification. You can stop the active recording here.'),
            ),
          ),
        ],
      ),
    ),
  );
}

class _TimeshiftCard extends StatelessWidget {
  const _TimeshiftCard({
    required this.session,
    required this.working,
    required this.onStop,
  });

  final DvrSession session;
  final bool working;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final snapshot = session.snapshot;
    final state = snapshot.reconnecting
        ? tr('Reconnecting')
        : switch (snapshot.state) {
            DvrCaptureState.starting => tr('Starting'),
            DvrCaptureState.buffering => tr('Buffering'),
            DvrCaptureState.stopped => tr('Stopped'),
            DvrCaptureState.failed => tr('Unavailable'),
          };
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: AppAppearance.surface,
          borderRadius: BorderRadius.circular(AppAppearance.radius),
          border: Border.all(color: AppAppearance.line),
        ),
        child: Row(
          children: [
            const Icon(Icons.history_rounded, color: AppColors.accent),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('${tr('Timeshift')} · ${session.channelName}'),
                  const SizedBox(height: 3),
                  Text(
                    tr('{state} · {duration} buffered · {size}', {
                      'state': state,
                      'duration': _formatDuration(snapshot.bufferedDuration),
                      'size': _formatBytes(snapshot.bytes),
                    }),
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(color: AppColors.textLo),
                  ),
                  if (snapshot.error != null)
                    Text(
                      tr('The temporary buffer could not continue.'),
                      style: TextStyle(color: AppColors.danger, fontSize: 12),
                    ),
                ],
              ),
            ),
            TextButton.icon(
              onPressed: working ? null : onStop,
              icon: const Icon(Icons.stop_circle_outlined),
              label: Text(tr('Stop timeshift')),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyRecordings extends StatelessWidget {
  const _EmptyRecordings();

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.video_library_outlined,
            size: 48,
            color: AppColors.textLo,
          ),
          const SizedBox(height: 12),
          Text(
            tr('No recordings yet'),
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 6),
          Text(
            tr('Recordings are saved on this device and stay here after you leave the player.'),
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.textLo),
          ),
        ],
      ),
    ),
  );
}

class _RecordingRow extends StatelessWidget {
  const _RecordingRow({
    required this.recording,
    required this.selected,
    required this.deleteColumn,
    required this.working,
    required this.canPlay,
    required this.title,
    required this.showActionLabels,
    required this.onSelect,
    required this.onPlay,
    required this.onStop,
    required this.onDelete,
  });

  final DvrRecording recording;
  final bool selected;
  final bool deleteColumn;
  final bool working;
  final bool canPlay;
  final String title;
  final bool showActionLabels;
  final VoidCallback onSelect;
  final VoidCallback onPlay;
  final VoidCallback onStop;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final recordingNow = recording.status == DvrRecordingStatus.recording;
    final failed = recording.status == DvrRecordingStatus.failed;
    final duration = recordingNow
        ? DateTime.now().difference(recording.startedAt)
        : recording.duration;
    final status = switch (recording.status) {
      DvrRecordingStatus.recording => tr('RECORDING'),
      DvrRecordingStatus.completed =>
        !recording.hasMedia
            ? tr('NO MEDIA')
            : recording.hasGaps
            ? tr('SAVED · GAPS')
            : null,
      DvrRecordingStatus.interrupted =>
        recording.hasMedia
            ? tr('INTERRUPTED · PARTIAL')
            : tr('INTERRUPTED · NO MEDIA'),
      DvrRecordingStatus.failed =>
        recording.hasMedia ? tr('FAILED · PARTIAL') : tr('FAILED'),
    };
    final icon = switch (recording.status) {
      DvrRecordingStatus.recording => Icons.fiber_manual_record,
      DvrRecordingStatus.completed => Icons.adjust,
      DvrRecordingStatus.interrupted => Icons.warning_amber_rounded,
      DvrRecordingStatus.failed => Icons.error_outline,
    };
    final details = failed && recording.error != null
        ? '$status · ${tr(recording.error!)}'
        : status;

    return _LibraryRow(
      icon: icon,
      title: title,
      metadata: [
        recording.channelName,
        _libraryDate(context, recording.startedAt.toLocal()),
        _formatDuration(duration),
        _formatBytes(recording.bytes),
      ].join(' · '),
      details: details,
      detailColor: failed ? AppColors.danger : AppColors.textLo,
      selected: selected,
      onSelect: onSelect,
      actions: [
        _RowAction(
          icon: recordingNow ? Icons.stop_circle_outlined : Icons.play_arrow,
          label: recordingNow ? tr('Stop recording') : tr('Play recording'),
          text: showActionLabels && !recordingNow ? tr('Play') : null,
          selected: selected && !deleteColumn,
          primary: !recordingNow,
          enabled: !working && (recordingNow || canPlay),
          onPressed: recordingNow ? onStop : onPlay,
        ),
        if (!recordingNow)
          _RowAction(
            icon: Icons.delete_outline,
            label: tr('Delete recording'),
            selected: selected && deleteColumn,
            enabled: !working,
            onPressed: onDelete,
          ),
      ],
    );
  }
}

class _ScheduleRow extends StatelessWidget {
  const _ScheduleRow({
    required this.schedule,
    required this.selected,
    required this.deleteColumn,
    required this.working,
    required this.showActionLabels,
    required this.onSelect,
    required this.onCancel,
    required this.onRemove,
  });

  final DvrSchedule schedule;
  final bool selected;
  final bool deleteColumn;
  final bool working;
  final bool showActionLabels;
  final VoidCallback onSelect;
  final VoidCallback onCancel;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final status = switch (schedule.status) {
      DvrScheduleStatus.scheduled => null,
      DvrScheduleStatus.starting => tr('STARTING'),
      DvrScheduleStatus.recording => tr('RECORDING'),
      DvrScheduleStatus.completed => tr('COMPLETED'),
      DvrScheduleStatus.interrupted => tr('INTERRUPTED'),
      DvrScheduleStatus.missed => tr('MISSED'),
      DvrScheduleStatus.failed => tr('FAILED'),
      DvrScheduleStatus.cancelled => tr('CANCELLED'),
      DvrScheduleStatus.conflict => tr('CONFLICT'),
    };
    final details = [
      ?status,
      if (schedule.error case final error?)
        tr(error)
      else if (schedule.startedLate)
        tr('Started late; the beginning may be missing.')
      else if (schedule.startPadding != Duration.zero ||
          schedule.endPadding != Duration.zero ||
          schedule.isRecurring)
        tr('Padding: {before} min before · {after} min after{repeat}', {
          'before': schedule.startPadding.inMinutes,
          'after': schedule.endPadding.inMinutes,
          'repeat': schedule.isRecurring ? tr(' · Repeats weekly') : '',
        }),
    ];
    return _LibraryRow(
      icon: schedule.isActive
          ? Icons.fiber_manual_record
          : Icons.event_outlined,
      title: schedule.title,
      metadata:
          '${schedule.channelName} · ${_scheduleWindow(context, schedule)}',
      details: details.isEmpty ? null : details.join(' · '),
      detailColor: schedule.error == null ? AppColors.textLo : AppColors.danger,
      selected: selected,
      onSelect: onSelect,
      actions: [
        if (schedule.isPending)
          _RowAction(
            icon: schedule.isActive
                ? Icons.stop_circle_outlined
                : Icons.cancel_outlined,
            label: schedule.isActive
                ? tr('Stop scheduled recording')
                : tr('Cancel schedule'),
            text: showActionLabels && !schedule.isActive ? tr('Cancel') : null,
            selected: selected,
            enabled: !working,
            onPressed: onCancel,
          )
        else
          _RowAction(
            icon: Icons.delete_outline,
            label: tr('Remove schedule history'),
            selected: selected && deleteColumn,
            enabled: !working,
            onPressed: onRemove,
          ),
      ],
    );
  }
}

class _LibraryRow extends StatelessWidget {
  const _LibraryRow({
    required this.icon,
    required this.title,
    required this.metadata,
    required this.details,
    required this.detailColor,
    required this.selected,
    required this.onSelect,
    required this.actions,
  });

  final IconData icon;
  final String title;
  final String metadata;
  final String? details;
  final Color detailColor;
  final bool selected;
  final VoidCallback onSelect;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        color: selected ? AppAppearance.raised : AppAppearance.surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppAppearance.radius),
          side: BorderSide(
            color: selected ? AppColors.accent : AppAppearance.line,
            width: selected ? 2 : 1,
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: InkWell(
                canRequestFocus: false,
                onTap: onSelect,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                  child: Row(
                    children: [
                      _EntryIcon(icon),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: text.titleMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              metadata,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: text.bodySmall?.copyWith(
                                color: AppColors.textLo,
                              ),
                            ),
                            if (details case final label?)
                              Text(
                                label,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: text.labelSmall?.copyWith(
                                  color: detailColor,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            for (final action in actions)
              Padding(padding: const EdgeInsets.only(right: 8), child: action),
          ],
        ),
      ),
    );
  }
}

class _EntryIcon extends StatelessWidget {
  const _EntryIcon(this.icon);

  final IconData icon;

  @override
  Widget build(BuildContext context) => Container(
    width: 44,
    height: 44,
    decoration: BoxDecoration(
      color: AppAppearance.raised,
      borderRadius: BorderRadius.circular(8),
    ),
    child: Icon(icon, size: 23, color: AppColors.textHi),
  );
}

class _RowAction extends StatelessWidget {
  const _RowAction({
    required this.icon,
    required this.label,
    required this.selected,
    required this.enabled,
    required this.onPressed,
    this.text,
    this.primary = false,
  });

  final IconData icon;
  final String label;
  final String? text;
  final bool primary;
  final bool selected;
  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final filled = selected && primary && enabled;
    final foreground = enabled ? Colors.white : AppColors.textLo;
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: label,
        onTap: enabled ? onPressed : null,
        excludeSemantics: true,
        child: Material(
          color: filled ? AppColors.accentFill : Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
            side: BorderSide(
              color: selected && !filled
                  ? AppColors.accent
                  : AppAppearance.line,
              width: selected && !filled ? 2 : 1,
            ),
          ),
          child: InkWell(
            canRequestFocus: false,
            borderRadius: BorderRadius.circular(8),
            onTap: enabled ? onPressed : null,
            child: Container(
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              padding: EdgeInsets.symmetric(horizontal: text == null ? 8 : 12),
              alignment: Alignment.center,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (text == null || primary)
                    Icon(icon, size: 20, color: foreground),
                  if (text case final label?) ...[
                    if (primary) const SizedBox(width: 6),
                    Text(label, style: TextStyle(color: foreground)),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _formatBytes(int bytes) {
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
}

String _formatDuration(Duration value) {
  final seconds = value.inSeconds.clamp(0, 999999999).toInt();
  final hours = seconds ~/ 3600;
  final minutes = (seconds % 3600) ~/ 60;
  final remaining = seconds % 60;
  String two(int number) => number.toString().padLeft(2, '0');
  if (hours > 0) return '$hours:${two(minutes)}:${two(remaining)}';
  return '${two(minutes)}:${two(remaining)}';
}

String _libraryDate(BuildContext context, DateTime local) {
  final today = DateTime.now();
  if (DateUtils.isSameDay(today, local)) return tr('Today');
  final locale = MaterialLocalizations.of(context);
  return today.year == local.year
      ? locale.formatShortMonthDay(local)
      : locale.formatShortDate(local);
}

String _scheduleWindow(BuildContext context, DvrSchedule schedule) {
  final start = schedule.startsAt.toLocal();
  final end = schedule.endsAt.toLocal();
  final locale = MaterialLocalizations.of(context);
  final use24Hours = MediaQuery.alwaysUse24HourFormatOf(context);
  final startTime = locale.formatTimeOfDay(
    TimeOfDay.fromDateTime(start),
    alwaysUse24HourFormat: use24Hours,
  );
  final endTime = locale.formatTimeOfDay(
    TimeOfDay.fromDateTime(end),
    alwaysUse24HourFormat: use24Hours,
  );
  final first = '${_libraryDate(context, start)}, $startTime';
  if (DateUtils.isSameDay(start, end)) return '$first–$endTime';
  return '$first – ${_libraryDate(context, end)}, $endTime';
}
