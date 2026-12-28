import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../l10n/app_localizations.dart';
import '../sources/source.dart';
import '../theme.dart';
import '../widgets/app_appearance.dart';
import 'player_overlay.dart';
import 'seek_controller.dart';

/// Compact controls for one already-open MultiView player session.
///
/// Commands go straight to [player]; this widget never resolves or opens a
/// provider stream. [scopeFocus] lets the parent identify the active pane,
/// while [entryFocus] is the play/pause button the parent focuses on entry.
class MultiViewPaneControls extends StatefulWidget {
  const MultiViewPaneControls({
    super.key,
    required this.player,
    required this.isLive,
    this.now,
    this.next,
    required this.entryFocus,
    required this.scopeFocus,
    this.onInteraction,
    this.onShowEpisodes,
    this.onPreviousEpisode,
    this.onNextEpisode,
    this.onCycleAspect,
    this.aspectLabel,
  });

  final Player player;
  final bool isLive;
  final Programme? now;
  final Programme? next;
  final FocusNode entryFocus;
  final FocusNode scopeFocus;
  final VoidCallback? onInteraction;
  final VoidCallback? onShowEpisodes;
  final VoidCallback? onPreviousEpisode;
  final VoidCallback? onNextEpisode;
  final VoidCallback? onCycleAspect;
  final String? aspectLabel;

  @override
  State<MultiViewPaneControls> createState() => _MultiViewPaneControlsState();
}

class _MultiViewPaneControlsState extends State<MultiViewPaneControls> {
  final Map<String, FocusNode> _focusNodes = {};
  late EmbeddedControls _controls;
  late PlaybackSeekController _seeks;
  StreamSubscription<Duration>? _positionSubscription;
  Timer? _epgTimer;

  @override
  void initState() {
    super.initState();
    _bindPlayer();
    _updateEpgTimer();
  }

  @override
  void didUpdateWidget(MultiViewPaneControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.player, oldWidget.player)) {
      _unbindPlayer();
      _bindPlayer();
    }
    if (widget.isLive != oldWidget.isLive || widget.now != oldWidget.now) {
      _updateEpgTimer();
    }
  }

  void _bindPlayer() {
    final controls = _controls = PlayerBackedEmbeddedControls(widget.player);
    _seeks = PlaybackSeekController(
      position: () => controls.state.position,
      duration: () => controls.state.duration,
      seek: controls.seek,
    );
    _positionSubscription = controls.stream.position.listen(_seeks.confirm);
  }

  void _unbindPlayer() {
    _seeks.dispose();
    unawaited(_positionSubscription?.cancel());
    _positionSubscription = null;
  }

  void _updateEpgTimer() {
    if (widget.isLive && widget.now != null) {
      _epgTimer ??= Timer.periodic(const Duration(seconds: 30), (_) {
        if (mounted) setState(() {});
      });
    } else {
      _epgTimer?.cancel();
      _epgTimer = null;
    }
  }

  @override
  void dispose() {
    _epgTimer?.cancel();
    _unbindPlayer();
    for (final node in _focusNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  FocusNode _focusNode(String id) =>
      _focusNodes.putIfAbsent(id, () => FocusNode(debugLabel: 'MultiView $id'));

  void _seekBy(Duration delta) {
    _seeks.relative(delta);
    if (mounted) setState(() {});
  }

  Widget _control({
    required String id,
    required String label,
    required IconData icon,
    required VoidCallback onPressed,
    FocusNode? focusNode,
    bool primary = false,
  }) {
    final node = focusNode ?? _focusNode(id);
    return Focus(
      canRequestFocus: false,
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
          return KeyEventResult.ignored;
        }
        final focused = FocusManager.instance.primaryFocus;
        if (event.logicalKey == LogicalKeyboardKey.arrowLeft &&
            focused != null) {
          widget.onInteraction?.call();
          focused.previousFocus();
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowRight &&
            focused != null) {
          widget.onInteraction?.call();
          focused.nextFocus();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: FocusableActionDetector(
        key: ValueKey('multiview-$id'),
        focusNode: node,
        onFocusChange: (_) {
          if (mounted) setState(() {});
        },
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onInteraction?.call();
              onPressed();
              return null;
            },
          ),
        },
        child: Semantics(
          label: label,
          button: true,
          onTap: onPressed,
          excludeSemantics: true,
          child: Tooltip(
            message: label,
            child: Material(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(8),
              child: InkWell(
                canRequestFocus: false,
                borderRadius: BorderRadius.circular(8),
                onTap: onPressed,
                child: Container(
                  width: primary ? 46 : 38,
                  height: primary ? 42 : 36,
                  decoration: BoxDecoration(
                    color: node.hasFocus
                        ? AppAppearance.focusFill
                        : AppAppearance.surface.withValues(alpha: 0.88),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: node.hasFocus ? AppColors.accent : AppColors.line,
                      width: node.hasFocus ? 1.5 : 1,
                    ),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    icon,
                    size: primary ? 24 : 20,
                    color: AppColors.textHi,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _menu<T>({
    required BuildContext context,
    required String id,
    required String label,
    required IconData icon,
    required List<(String, T)> items,
    required ValueChanged<T> onSelected,
    int selectedIndex = 0,
  }) {
    final focusNode = _focusNode(id);
    return MenuAnchor(
      crossAxisUnconstrained: false,
      reservedPadding:
          MediaQuery.paddingOf(context) +
          MediaQuery.viewInsetsOf(context) +
          const EdgeInsets.all(8),
      useRootOverlay: true,
      childFocusNode: focusNode,
      onClose: () {
        if (mounted && focusNode.context != null) focusNode.requestFocus();
      },
      menuChildren: [
        for (final (index, item) in items.indexed)
          MenuItemButton(
            autofocus: index == (selectedIndex < 0 ? 0 : selectedIndex),
            onPressed: () => onSelected(item.$2),
            child: Text(item.$1),
          ),
      ],
      builder: (context, controller, child) => _control(
        id: id,
        label: label,
        icon: icon,
        focusNode: focusNode,
        onPressed: () =>
            controller.isOpen ? controller.close() : controller.open(),
      ),
    );
  }

  Widget _playPause() => StreamBuilder<bool>(
    stream: _controls.stream.playing,
    initialData: _controls.state.playing,
    builder: (context, snapshot) {
      final playing = snapshot.data ?? false;
      return _control(
        id: 'play-pause',
        label: tr(playing ? 'Pause' : 'Play'),
        icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
        primary: true,
        focusNode: widget.entryFocus,
        onPressed: () =>
            unawaited(playing ? widget.player.pause() : widget.player.play()),
      );
    },
  );

  Widget _transport() => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (!widget.isLive) ...[
        _control(
          id: 'rewind-10',
          label: tr('Back 10 seconds'),
          icon: Icons.replay_10_rounded,
          onPressed: () => _seekBy(const Duration(seconds: -10)),
        ),
        const SizedBox(width: 6),
      ],
      _playPause(),
      if (!widget.isLive) ...[
        const SizedBox(width: 6),
        _control(
          id: 'forward-10',
          label: tr('Forward 10 seconds'),
          icon: Icons.forward_10_rounded,
          onPressed: () => _seekBy(const Duration(seconds: 10)),
        ),
      ],
    ],
  );

  Widget _timeline() => StreamBuilder<Duration>(
    stream: _controls.stream.duration,
    initialData: _controls.state.duration,
    builder: (context, durationSnapshot) => StreamBuilder<Duration>(
      stream: _controls.stream.position,
      initialData: _controls.state.position,
      builder: (context, positionSnapshot) {
        final duration = durationSnapshot.data ?? _controls.state.duration;
        final position =
            _seeks.pendingTarget ??
            positionSnapshot.data ??
            _controls.state.position;
        final maximum = duration.inMilliseconds > 0
            ? duration.inMilliseconds.toDouble()
            : 1.0;
        final value = position.inMilliseconds
            .clamp(0, maximum.toInt())
            .toDouble();
        return Row(
          children: [
            Text(
              _duration(position),
              style: const TextStyle(color: AppColors.textLo, fontSize: 11),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 3,
                  activeTrackColor: AppColors.accent,
                  inactiveTrackColor: AppColors.line,
                  thumbColor: AppColors.accent,
                  overlayShape: const RoundSliderOverlayShape(
                    overlayRadius: 12,
                  ),
                ),
                child: playerTimeline(
                  focusNode: _focusNode('timeline'),
                  skipTraversal: true,
                  onSeekBy: _seekBy,
                  child: Slider(
                    value: value,
                    max: maximum,
                    semanticFormatterCallback: (value) =>
                        _duration(Duration(milliseconds: value.round())),
                    onChanged: duration <= Duration.zero
                        ? null
                        : (value) {
                            _seeks.absolute(
                              Duration(milliseconds: value.round()),
                            );
                            setState(() {});
                          },
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              _duration(duration),
              style: const TextStyle(color: AppColors.textLo, fontSize: 11),
            ),
          ],
        );
      },
    ),
  );

  Widget _epg() {
    final now = widget.now;
    if (now == null) return const SizedBox.shrink();
    final total = now.stop.difference(now.start).inSeconds;
    final elapsed = DateTime.now().difference(now.start).inSeconds;
    final progress = total <= 0 ? 0.0 : (elapsed / total).clamp(0.0, 1.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                now.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AppColors.textHi,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              _programmeRange(now),
              style: const TextStyle(color: AppColors.textLo, fontSize: 10),
            ),
          ],
        ),
        const SizedBox(height: 3),
        ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: LinearProgressIndicator(value: progress, minHeight: 3),
        ),
        if (widget.next case final next?) ...[
          const SizedBox(height: 3),
          Text(
            '${tr('Next')} · ${_programmeRange(next)} · ${next.title}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: AppColors.textLo, fontSize: 10),
          ),
        ],
      ],
    );
  }

  Widget _episodeControls() => Wrap(
    spacing: 4,
    runSpacing: 4,
    alignment: WrapAlignment.center,
    children: [
      if (widget.onPreviousEpisode case final onPrevious?)
        _control(
          id: 'previous-episode',
          label: tr('Previous episode'),
          icon: Icons.skip_previous_rounded,
          onPressed: onPrevious,
        ),
      if (widget.onShowEpisodes case final onShow?)
        _control(
          id: 'show-episodes',
          label: tr('Episodes'),
          icon: Icons.video_library_outlined,
          onPressed: onShow,
        ),
      if (widget.onNextEpisode case final onNext?)
        _control(
          id: 'next-episode',
          label: tr('Next episode'),
          icon: Icons.skip_next_rounded,
          onPressed: onNext,
        ),
    ],
  );

  Widget _trackControls({required bool showSpeed}) => StreamBuilder<Tracks>(
    stream: _controls.stream.tracks,
    initialData: _controls.state.tracks,
    builder: (context, snapshot) {
      final tracks = snapshot.data ?? _controls.state.tracks;
      final audio = tracks.audio
          .where((track) => track.id != 'auto' && track.id != 'no')
          .toList(growable: false);
      final subtitles = tracks.subtitle;
      final hasSubtitles = subtitles.any(
        (track) => track.id != 'auto' && track.id != 'no',
      );
      final controls = <Widget>[
        if (audio.isNotEmpty)
          _menu<AudioTrack>(
            context: context,
            id: 'audio-tracks',
            selectedIndex: audio.indexWhere(
              (track) => track.id == _controls.state.track.audio.id,
            ),
            label: tr('Audio track'),
            icon: Icons.audiotrack_rounded,
            items: [for (final track in audio) (_audioLabel(track), track)],
            onSelected: (track) => unawaited(_controls.setAudioTrack(track)),
          ),
        if (hasSubtitles)
          _menu<SubtitleTrack>(
            context: context,
            id: 'subtitle-tracks',
            label: tr('Subtitles'),
            icon: Icons.subtitles_rounded,
            items: [
              for (final track in subtitles) (_subtitleLabel(track), track),
            ],
            onSelected: (track) => unawaited(_controls.setSubtitleTrack(track)),
          ),
        if (showSpeed)
          _menu<double>(
            context: context,
            id: 'playback-speed',
            label: tr('Playback speed'),
            icon: Icons.speed_rounded,
            items: [
              for (final rate in const [0.5, 0.75, 1.0, 1.25, 1.5, 2.0])
                (rate == 1 ? tr('Normal (1.0×)') : '$rate×', rate),
            ],
            onSelected: (rate) => unawaited(_controls.setRate(rate)),
          ),
        if (widget.onCycleAspect != null && widget.aspectLabel != null)
          _menu<String>(
            context: context,
            id: 'playback-settings',
            label: tr('Playback settings'),
            icon: Icons.more_horiz_rounded,
            items: [
              (
                tr('Aspect ratio, {aspect}', {'aspect': widget.aspectLabel!}),
                'aspect',
              ),
            ],
            onSelected: (_) => widget.onCycleAspect?.call(),
          ),
      ];
      if (controls.isEmpty) return const SizedBox.shrink();
      return Wrap(
        spacing: 4,
        runSpacing: 4,
        alignment: WrapAlignment.center,
        children: controls,
      );
    },
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final showSpeed = !widget.isLive && constraints.maxWidth >= 360;
      return Focus(
        focusNode: widget.scopeFocus,
        canRequestFocus: false,
        onKeyEvent: (_, event) {
          if (widget.isLive || event is! KeyDownEvent) {
            return KeyEventResult.ignored;
          }
          final timeline = _focusNode('timeline');
          if (event.logicalKey == LogicalKeyboardKey.arrowDown &&
              widget.entryFocus.hasPrimaryFocus &&
              timeline.canRequestFocus) {
            timeline.requestFocus();
            return KeyEventResult.handled;
          }
          if (event.logicalKey == LogicalKeyboardKey.arrowUp &&
              timeline.hasPrimaryFocus) {
            widget.entryFocus.requestFocus();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: FocusTraversalGroup(
          policy: ReadingOrderTraversalPolicy(),
          child: Material(
            color: AppAppearance.surface.withValues(alpha: 0.92),
            borderRadius: BorderRadius.circular(AppRadius.tile),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.isLive && widget.now != null) ...[
                    _epg(),
                    const SizedBox(height: 5),
                  ],
                  _transport(),
                  if (!widget.isLive) ...[
                    const SizedBox(height: 1),
                    _timeline(),
                  ],
                  if (widget.onPreviousEpisode != null ||
                      widget.onShowEpisodes != null ||
                      widget.onNextEpisode != null) ...[
                    const SizedBox(height: 5),
                    _episodeControls(),
                  ],
                  const SizedBox(height: 4),
                  _trackControls(showSpeed: showSpeed),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

String _audioLabel(AudioTrack track) => [
  track.language?.toUpperCase(),
  track.title,
  track.codec?.toUpperCase(),
  track.channels,
].whereType<String>().where((value) => value.isNotEmpty).join(' · ');

String _subtitleLabel(SubtitleTrack track) {
  if (track.id == 'auto') return tr('Auto');
  if (track.id == 'no') return tr('Off');
  return track.title?.trim().isNotEmpty == true
      ? track.title!
      : (track.language?.toUpperCase() ??
            tr('Subtitle {number}', {'number': track.id}));
}

String _programmeRange(Programme programme) =>
    '${_hm(programme.start)} – ${_hm(programme.stop)}';

String _hm(DateTime time) =>
    '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';

String _duration(Duration value) {
  final hours = value.inHours;
  final minutes = value.inMinutes.remainder(60).toString().padLeft(2, '0');
  final seconds = value.inSeconds.remainder(60).toString().padLeft(2, '0');
  return hours > 0 ? '$hours:$minutes:$seconds' : '${value.inMinutes}:$seconds';
}
