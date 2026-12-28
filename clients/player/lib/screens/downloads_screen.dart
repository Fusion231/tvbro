import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/supporter_access.dart';
import '../downloads/vod_downloads.dart';
import '../downloads/vod_platform.dart' show formatVodBytes;
import '../l10n/app_localizations.dart';
import '../player/player_screen.dart';
import '../sources/source.dart' show MediaItem;
import '../theme.dart';
import '../widgets/focusable_card.dart';
import '../widgets/supporter_gate.dart';
import 'media_tab_view.dart' show MediaThumbnail, playbackPositionLabel;

class DownloadCompleteNotice extends StatefulWidget {
  const DownloadCompleteNotice(this.completions, {super.key});

  final Stream<VodDownload> completions;

  @override
  State<DownloadCompleteNotice> createState() => _DownloadCompleteNoticeState();
}

class _DownloadCompleteNoticeState extends State<DownloadCompleteNotice> {
  late final StreamSubscription<VodDownload> _subscription;
  Timer? _timer;
  VodDownload? _job;
  bool _visible = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = ModalRoute.isCurrentOf(context) == true;
    if (!_visible) {
      _timer?.cancel();
      _job = null;
    }
  }

  @override
  void initState() {
    super.initState();
    _subscription = widget.completions.listen((job) {
      if (!_visible ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }
      _timer?.cancel();
      setState(() => _job = job);
      _timer = Timer(
        const Duration(seconds: 4),
        () => setState(() => _job = null),
      );
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    unawaited(_subscription.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final job = _job;
    if (job == null) return const SizedBox.shrink();
    return Positioned(
      bottom: 20,
      right: 20,
      left: 20,
      child: IgnorePointer(
        child: Align(
          alignment: Alignment.bottomRight,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 380),
            decoration: BoxDecoration(
              color: AppColors.panelHi,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Semantics(
              liveRegion: true,
              child: ListTile(
                leading: const Icon(Icons.done, color: AppColors.success),
                title: Text(tr('Download complete')),
                subtitle: Text(
                  '${job.title}  ·  ${job.amount}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class DownloadsScreen extends StatefulWidget {
  const DownloadsScreen({super.key, this.service});

  final VodDownloads? service;

  @override
  State<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends State<DownloadsScreen> {
  late final _service = widget.service ?? VodDownloads.instance;
  final _artwork = <VodDownload, Future<MediaItem?>>{};
  final _positions = <VodDownload, Future<Duration?>>{};
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_service.refreshSpace());
  }

  Future<void> _run(
    Future<void> Function() action, {
    bool playing = false,
    bool needsPremium = false,
  }) async {
    if (_busy) return;
    _busy = true;
    try {
      if (needsPremium) {
        final allowed = await requireSupporter(
          context,
          SupporterFeature.vodDownloads,
          access: _service.supporterAccess,
        );
        if (!mounted || !allowed) return;
      }
      await action();
    } catch (_) {
      if (!mounted) return;
      final message = playing
          ? tr('Could not play this download.')
          : tr('Could not update downloads.');
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    } finally {
      _busy = false;
    }
  }

  Future<void> _play(VodDownload download, String title) async {
    final state = await _service.watchState(download);
    if (!mounted) return;
    var resume = state.resume;
    if (resume != null && resume.position > Duration.zero) {
      final access = await requireSupporterFeature(
        context,
        SupporterFeature.vodResume,
        access: _service.supporterAccess,
        freeActionLabel: tr('Watch from beginning'),
        resumeTitle: title,
        resumePosition: resume.position,
        resumeDuration: resume.duration,
      );
      if (!mounted || access == SupporterGateResult.cancelled) return;
      if (access == SupporterGateResult.free) resume = null;
    }
    final playback = await _service.playback(download);
    try {
      if (!mounted) return;
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => PlayerScreen(
            title: title,
            sourceName: tr('Saved on this device'),
            stream: playback.stream,
            playback: PlaybackContext(
              db: state.db,
              sourceId: state.sourceId,
              kind: download.item.kind,
              itemId: download.item.id,
              resumeFrom: resume?.position,
            ),
          ),
        ),
      );
    } finally {
      await playback.close();
      _service.notifyPlaybackEnded(download);
      if (mounted) {
        setState(() {
          _positions.remove(download);
        });
      }
    }
  }

  Future<void> _delete(VodDownload download, String title) async {
    final previous = FocusManager.instance.primaryFocus;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(tr('Delete download?')),
        content: Text(
          tr('Delete “{title}” from this device? This cannot be undone.', {
            'title': title,
          }),
        ),
        actions: [
          FilledButton(
            autofocus: true,
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.accent,
              foregroundColor: AppColors.ink,
            ),
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr('Cancel')),
          ),
          OutlinedButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr('Delete')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    // The row may be reused for another file. Leave its delete button first.
    if (previous != null && previous.context?.mounted == true) {
      previous.focusInDirection(TraversalDirection.left);
    }
    await _service.delete(download);
    _artwork.remove(download);
    _positions.remove(download);
  }

  @override
  Widget build(BuildContext context) =>
      ListenableBuilder(listenable: _service, builder: _library);

  Widget _library(BuildContext context, Widget? child) {
    final items = _service.items;
    final free = _service.availableBytes;
    final size = MediaQuery.sizeOf(context);
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final wide = isWideLayout(size) && size.width >= 800 * scale;
    final space = Text(
      tr('Free space: {size}', {
        'size': free == null ? tr('Unavailable') : formatVodBytes(free),
      }),
      style: TextStyle(color: AppColors.textLo, fontSize: wide ? 16 : 14),
    );
    final wifi = SwitchListTile(
      autofocus: items.isEmpty,
      title: Text(tr('Wi-Fi only')),
      subtitle: wide ? null : space,
      activeThumbColor: Colors.white,
      activeTrackColor: AppColors.accent,
      value: _service.wifiOnly,
      onChanged: (value) =>
          _run(() => _service.setWifiOnly(value), needsPremium: true),
    );
    final inset = wide ? size.width * .024 : 12.0;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          tr('Downloads'),
          style: Theme.of(context).textTheme.titleLarge,
        ),
        actions: wide
            ? [
                space,
                SizedBox(width: 264 * scale, child: wifi),
                SizedBox(width: inset),
              ]
            : null,
      ),
      body: SafeArea(
        top: false,
        child: CustomScrollView(
          slivers: [
            if (!wide) SliverToBoxAdapter(child: wifi),
            if (items.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.download_outlined, size: 56),
                      const SizedBox(height: 16),
                      Text(
                        tr('No downloads yet'),
                        style: Theme.of(context).textTheme.titleLarge,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 10),
                      Text(
                        tr('Select a movie or episode and choose “Download”.'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: AppColors.textLo),
                      ),
                    ],
                  ),
                ),
              )
            else
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: inset, vertical: 8),
                sliver: SliverList.builder(
                  itemCount: items.length,
                  itemBuilder: (context, index) {
                    final job = items[index];
                    return FutureBuilder<Duration?>(
                      future: job.status == VodStatus.ready
                          ? _positions[job] ??= _service
                                .watchState(job)
                                .then((state) => state.resume?.position)
                          : null,
                      builder: (context, snapshot) => _row(
                        context,
                        job,
                        index == 0 && size.width >= 600,
                        wide,
                        snapshot.connectionState == ConnectionState.done
                            ? snapshot.data
                            : null,
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _row(
    BuildContext context,
    VodDownload download,
    bool autofocus,
    bool wide,
    Duration? position,
  ) {
    final item = download.item;
    final title = download.title;
    final indicator = switch (download.status) {
      VodStatus.queued => const Icon(Icons.schedule_outlined),
      VodStatus.waitingForWifi => const Icon(
        Icons.wifi_off,
        color: AppColors.warning,
      ),
      VodStatus.ready => const Icon(Icons.done, color: AppColors.success),
      VodStatus.failed => const Icon(
        Icons.error_outline,
        color: AppColors.warning,
      ),
      _ => null,
    };
    final ready = download.status == VodStatus.ready;
    final (label, icon, action) = switch (download.status) {
      VodStatus.ready => (
        position != null && position > Duration.zero
            ? tr('Resume from {position}', {
                'position': playbackPositionLabel(position),
              })
            : tr('Play'),
        Icons.play_arrow,
        () => _play(download, title),
      ),
      VodStatus.paused => (
        tr('Resume'),
        Icons.download,
        () => _service.resume(download),
      ),
      VodStatus.failed => (
        tr('Retry'),
        Icons.refresh,
        () => _service.resume(download),
      ),
      _ => (tr('Pause'), Icons.pause, () => _service.pause(download)),
    };
    final progress = ready ? null : download.progress;
    final showProgress =
        progress != null || download.status == VodStatus.downloading;
    final text = Theme.of(context).textTheme;
    final screen = MediaQuery.sizeOf(context);
    final largeText = MediaQuery.textScalerOf(context).scale(16) > 20;
    // Fit four 16:9 thumbnails below the toolbar on standard TV screens.
    final width = wide
        ? ((screen.shortestSide - kToolbarHeight - 16) / 4 - 34).clamp(
                72.0,
                180.0,
              ) *
              16 /
              9
        : (screen.width * .27).clamp(72.0, 144.0);
    Widget thumbnail(MediaItem media) =>
        MediaThumbnail(item: media, width: width, height: width * 9 / 16);
    final statusStyle = TextStyle(
      fontSize: wide ? 17 : 14,
      color: AppColors.textLo,
    );
    final details = Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: wide ? text.titleLarge : text.titleMedium,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ?indicator,
              Text(download.statusLabel, style: statusStyle),
              if (progress != null || download.bytes > 0)
                Text(
                  progress == null
                      ? download.amount
                      : '${download.amount}   ·   ${download.percent}%',
                  style: statusStyle,
                ),
            ],
          ),
          if (download.error case final error? when error != 'Download failed')
            Text(
              tr(error),
              style: text.bodySmall?.copyWith(color: AppColors.warning),
            ),
          if (wide && showProgress) ...[
            const SizedBox(height: 8),
            _bar(download, progress),
          ],
        ],
      ),
    );
    final controls = Row(
      children: [
        Icon(icon, color: AppColors.textHi),
        const SizedBox(width: 8),
        Expanded(child: Text(label, style: text.titleMedium)),
        const SizedBox(height: 36, child: VerticalDivider(width: 24)),
        IconButton(
          tooltip: tr('Delete download'),
          onPressed: () => _run(() => _delete(download, title)),
          icon: const Icon(Icons.delete_outline, color: AppColors.textHi),
        ),
      ],
    );
    return Tooltip(
      message: label,
      child: FocusableCard(
        autofocus: autofocus,
        // Directional traversal skips controls inside the focused rectangle.
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.arrowRight) {
            final delete = FocusManager
                .instance
                .primaryFocus
                ?.traversalDescendants
                .firstOrNull;
            if (delete != null) {
              delete.requestFocus();
              return KeyEventResult.handled;
            }
          }
          return KeyEventResult.ignored;
        },
        onTap: () => _run(
          action,
          playing: ready,
          needsPremium:
              download.status == VodStatus.paused ||
              download.status == VodStatus.failed,
        ),
        child: Padding(
          padding: EdgeInsets.fromLTRB(10, 10, 6, wide ? 10 : 2),
          child: Column(
            children: [
              Row(
                children: [
                  if (wide || !largeText) ...[
                    if (item.backdrop?.isNotEmpty == true ||
                        item.poster?.isNotEmpty == true)
                      thumbnail(item)
                    else
                      FutureBuilder<MediaItem?>(
                        key: ObjectKey(download),
                        future: _artwork[download] ??= _service.artworkFor(
                          download,
                        ),
                        builder: (_, snapshot) =>
                            thumbnail(snapshot.data ?? item),
                      ),
                    SizedBox(width: wide ? 18 : 10),
                  ],
                  details,
                  if (wide) ...[
                    const SizedBox(width: 20),
                    SizedBox(width: 220, child: controls),
                  ],
                ],
              ),
              if (!wide) ...[
                if (showProgress)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: _bar(download, progress),
                  ),
                const SizedBox(height: 10),
                const Divider(),
                controls,
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _bar(VodDownload download, double? progress) =>
      LinearProgressIndicator(
        value: progress,
        borderRadius: BorderRadius.circular(4),
        color: download.status == VodStatus.downloading
            ? AppColors.accent
            : AppColors.textLo,
      );
}
