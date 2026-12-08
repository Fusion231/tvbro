import 'package:flutter/material.dart';

import '../data/import_progress.dart';
import '../l10n/app_localizations.dart';
import '../sources/source.dart';
import '../theme.dart';
import 'app_appearance.dart';

/// First-source preparation: null is loading, true saved, and false failed.
class LibraryPreloadProgress extends StatelessWidget {
  final Map<ContentKind, bool?> stages;
  final ImportProgressStage? work;
  final int? playlistEntries;
  final bool connecting;
  final bool sharedPlaylist;
  final bool includeEpg;
  final bool? epgReady;
  final String? epgMessage;
  final String? error;
  final VoidCallback? onEditSource;
  final VoidCallback? onRetry;
  final VoidCallback? onReloadProfile;

  const LibraryPreloadProgress({
    super.key,
    required this.stages,
    this.work,
    this.playlistEntries,
    this.connecting = false,
    this.sharedPlaylist = false,
    this.includeEpg = false,
    this.epgReady,
    this.epgMessage,
    this.error,
    this.onEditSource,
    this.onRetry,
    this.onReloadProfile,
  });

  static const _kinds = [
    ContentKind.live,
    ContentKind.movie,
    ContentKind.series,
  ];

  @override
  Widget build(BuildContext context) {
    final kinds = sharedPlaylist ? const [ContentKind.live] : _kinds;
    final completed =
        kinds.where((kind) => stages[kind] != null).length +
        (includeEpg && epgReady != null ? 1 : 0);
    final total = kinds.length + (includeEpg ? 1 : 0);
    final finished = completed == total;
    final loadingPlaylist = sharedPlaylist && stages[ContentKind.live] == null;
    final showIndeterminate =
        loadingPlaylist && !MediaQuery.disableAnimationsOf(context);
    final failed =
        kinds.any((kind) => stages[kind] == false) ||
        (includeEpg && epgReady == false);
    final activeWork = !finished && error == null ? work : null;
    final subtitle = error == null
        ? switch (activeWork) {
            ImportProgressStage.waiting => 'Waiting for the source…',
            ImportProgressStage.downloading => 'Downloading data…',
            ImportProgressStage.processing => 'Processing data…',
            ImportProgressStage.saving => 'Saving the library…',
            null => 'Saving your content now for faster browsing later.',
          }
        : 'Review the error below and try again.';
    final compact = MediaQuery.sizeOf(context).width < 520;
    return SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: EdgeInsets.all(compact ? 20 : 32),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: compact ? 52 : 72,
                    height: compact ? 52 : 72,
                    decoration: BoxDecoration(
                      color: error == null
                          ? AppAppearance.raised
                          : AppAppearance.focusFill,
                      borderRadius: BorderRadius.circular(AppAppearance.radius),
                      border: Border.all(color: AppAppearance.line),
                    ),
                    child:
                        connecting && !MediaQuery.disableAnimationsOf(context)
                        ? const Padding(
                            padding: EdgeInsets.all(14),
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: AppColors.accent,
                            ),
                          )
                        : Icon(
                            error != null
                                ? Icons.link_off_rounded
                                : finished && !failed
                                ? Icons.video_library_rounded
                                : Icons.downloading_rounded,
                            size: compact ? 30 : 38,
                            color: AppColors.accent,
                          ),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  tr('Preparing your library'),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: compact ? 24 : 30,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (error == null || !sharedPlaylist || onRetry != null) ...[
                  const SizedBox(height: 8),
                  Semantics(
                    liveRegion: activeWork != null,
                    child: Text(
                      tr(subtitle),
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: AppColors.textLo),
                    ),
                  ),
                ],
                const SizedBox(height: 24),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    connecting
                        ? tr('Checking source connection…')
                        : error != null
                        ? tr(
                            completed > 0
                                ? 'Could not finish loading the library'
                                : 'Could not connect to the source',
                          )
                        : loadingPlaylist
                        ? playlistEntries == null
                              ? tr('Loading the playlist…')
                              : tr('Playlist entries processed: {count}', {
                                  'count': playlistEntries!,
                                })
                        : tr('Finished {done} of {total}', {
                            'done': completed,
                            'total': total,
                          }),
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: AppColors.textLo),
                  ),
                ),
                const SizedBox(height: 8),
                if (error == null)
                  TweenAnimationBuilder<double>(
                    tween: Tween(end: completed / total),
                    duration: appMotion(
                      context,
                      const Duration(milliseconds: 300),
                    ),
                    builder: (context, value, child) => LinearProgressIndicator(
                      value: showIndeterminate ? null : value,
                      minHeight: 6,
                      borderRadius: BorderRadius.circular(3),
                      color: AppColors.accent,
                      backgroundColor: AppAppearance.raised,
                    ),
                  ),
                if (error != null) ...[
                  Text(
                    tr(error!),
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: AppColors.warning),
                  ),
                  const SizedBox(height: 12),
                ],
                const SizedBox(height: 20),
                if (!sharedPlaylist || error == null)
                  for (final kind in kinds) ...[
                    _stage(context, kind),
                    const SizedBox(height: 8),
                  ],
                if (includeEpg) ...[
                  _stage(context, null),
                  const SizedBox(height: 8),
                ],
                const SizedBox(height: 20),
                if (error != null) ...[
                  if (onReloadProfile != null) ...[
                    Text(
                      tr(
                        'Changed the source in the panel? Download the updated profile and try again.',
                      ),
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: AppColors.textLo),
                    ),
                    const SizedBox(height: 8),
                    _scrollOnFocus(
                      FilledButton.icon(
                        autofocus: true,
                        onPressed: onReloadProfile,
                        icon: const Icon(Icons.cloud_download_outlined),
                        label: Text(tr('Download again from panel')),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  if (onEditSource != null)
                    _scrollOnFocus(
                      onReloadProfile == null
                          ? FilledButton.icon(
                              autofocus: true,
                              onPressed: onEditSource,
                              icon: const Icon(Icons.edit_outlined),
                              label: Text(tr('Back and edit source')),
                            )
                          : OutlinedButton.icon(
                              onPressed: onEditSource,
                              icon: const Icon(Icons.edit_outlined),
                              label: Text(tr('Back and edit source')),
                            ),
                    ),
                  if (onRetry != null) ...[
                    const SizedBox(height: 8),
                    _scrollOnFocus(
                      OutlinedButton.icon(
                        onPressed: onRetry,
                        icon: const Icon(Icons.refresh_rounded),
                        label: Text(tr('Try again')),
                      ),
                    ),
                  ],
                ] else
                  Text(
                    tr(
                      finished
                          ? failed
                                ? 'Unavailable content can be retried after setup.'
                                : 'Your library is ready.'
                          : 'The app will open when loading is finished.',
                    ),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: AppColors.textLo,
                      fontSize: 13,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _scrollOnFocus(Widget child) => Builder(
    builder: (context) => Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) {
        if (!focused) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted) {
            Scrollable.ensureVisible(context, alignment: 1);
          }
        });
      },
      child: child,
    ),
  );

  Widget _stage(BuildContext context, ContentKind? kind) {
    final state = kind == null ? epgReady : stages[kind];
    final waiting = connecting || error != null;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final (title, loading, icon) = switch (kind) {
      null => (
        'Program guide (EPG)',
        'Downloading and saving the program guide…',
        Icons.calendar_view_week_rounded,
      ),
      ContentKind.live when sharedPlaylist => (
        'M3U playlist',
        'Downloading and saving the M3U playlist…',
        Icons.video_library_outlined,
      ),
      ContentKind.live => (
        'TV channels',
        'Loading channels and categories…',
        Icons.live_tv_rounded,
      ),
      ContentKind.movie => (
        'Movies',
        'Loading movies and categories…',
        Icons.movie_outlined,
      ),
      _ => (
        'Series',
        'Loading series and categories…',
        Icons.video_library_outlined,
      ),
    };
    final status = kind == null && epgMessage != null
        ? epgMessage!
        : state == null
        ? waiting
              ? 'Waiting for connection'
              : loading
        : state
        ? 'Saved on this device'
        : 'Could not load. Retry after setup.';
    final indicator = state == null
        ? reduceMotion || waiting
              ? Icon(
                  Icons.hourglass_top_rounded,
                  color: waiting ? AppColors.textLo : AppColors.accent,
                )
              : const SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: AppColors.accent,
                  ),
                )
        : Icon(
            state ? Icons.check_circle_rounded : Icons.refresh_rounded,
            color: state ? AppColors.success : AppColors.warning,
          );
    return Semantics(
      container: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: AppColors.panel,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.line),
        ),
        child: Row(
          children: [
            ExcludeSemantics(child: Icon(icon, color: AppColors.textLo)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    tr(title),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    tr(status),
                    style: const TextStyle(
                      color: AppColors.textLo,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            ExcludeSemantics(
              child: SizedBox.square(
                dimension: 24,
                child: AnimatedSwitcher(
                  duration: appMotion(
                    context,
                    const Duration(milliseconds: 220),
                  ),
                  transitionBuilder: (child, animation) => FadeTransition(
                    opacity: animation,
                    child: ScaleTransition(scale: animation, child: child),
                  ),
                  child: Center(key: ValueKey(state), child: indicator),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
