import 'dart:async';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show
        RenderAbstractViewport,
        RenderSliverMultiBoxAdaptor,
        ScrollCacheExtent,
        ScrollDirection;
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/device_class.dart';
import '../data/library_repository.dart';
import '../data/load_token.dart';
import '../data/media_info.dart';
import '../data/media_trailer.dart';
import '../data/series_watch_progress.dart';
import '../data/source_hint_parser.dart';
import '../data/supporter_access.dart';
import '../data/wikimedia_client.dart';
import '../downloads/vod_options.dart';
import '../downloads/vod_downloads.dart';
import '../player/episode_navigation.dart' show orderPlaybackEpisodes;
import '../sources/source.dart';
import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../widgets/favorite_controls.dart';
import '../widgets/focusable_card.dart';
import '../widgets/image_utils.dart';
import '../widgets/routed_focus_node.dart';
import '../widgets/source_error_view.dart';
import '../widgets/supporter_gate.dart';
import '../data/app_database.dart' show PlaybackPosition;
import 'category_sidebar_row.dart';
import 'library_home_view.dart' show HomeRefreshBadge;
import 'media_tab_controller.dart' show ContinueWatchingEntry;

/// `1:23:45` / `12:34` style label for a resume position.
String playbackPositionLabel(Duration position) {
  final hours = position.inHours;
  final minutes = position.inMinutes % 60;
  final seconds = position.inSeconds % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  return hours > 0
      ? '$hours:${two(minutes)}:${two(seconds)}'
      : '$minutes:${two(seconds)}';
}

/// Grid density for poster catalogues.
///
/// Short viewports need smaller posters so a TV can show more than one shelf.
/// The same height-aware ladder is used by the catalogue and category rails.
@immutable
class MediaGridMetrics {
  /// [MediaGridTile]'s own inner padding, each side.
  static const double tilePadding = 6;

  /// Border width [FocusableCard] reserves on each side.
  ///
  /// Taken from the widget itself rather than restated, because the number has
  /// to match exactly: it used to be 1 here while a focused card drew 2, on the
  /// reasoning that "the `Expanded` poster absorbs it" — true while the poster
  /// was flexible, false the moment it became a fixed [posterAspectRatio], and
  /// the focused tile overflowed by ~1.6 px. The card now reserves
  /// [kFocusableCardBorderWidth] in *every* state (the ring moved to a
  /// `foregroundDecoration`, so focus no longer resizes the poster and no
  /// longer re-decodes it), which is what makes one shared constant correct.
  static const double tileBorder = kFocusableCardBorderWidth;

  /// Gap between a tile's poster and its text block.
  static const double posterTextGap = 6;

  /// Posters are 2:3 — the shape TMDB and every provider panel ships, so a
  /// tile at this ratio crops nothing.
  static const double posterAspectRatio = 2 / 3;

  final int columns;
  final double spacing;
  final EdgeInsets padding;

  const MediaGridMetrics._({
    required this.columns,
    required this.spacing,
    required this.padding,
  });

  /// [viewport] is the **window** ([MediaQuery.sizeOf]), never a
  /// `LayoutBuilder`'s post-`SafeArea` constraints — see theme.dart's
  /// breakpoint note and docs/tv-navigation.md. [availableWidth] accounts for
  /// the category sidebar when choosing how many posters fit in the body.
  factory MediaGridMetrics.forSize(Size viewport, {double? availableWidth}) {
    final targetWidth = math.min(
      kMediaPosterTargetWidth,
      (viewport.height * 0.22).clamp(104.0, kMediaPosterTargetWidth),
    );
    final columns = ((availableWidth ?? viewport.width) / targetWidth)
        .round()
        .clamp(2, 20);
    // A dense viewport (TV render targets at 960x540, phones, small windows)
    // gets tighter gutters so the extra pixels go to the artwork. This is the
    // only thing left of the old `compact` platform fork.
    final dense = viewport.shortestSide < 1000;
    return MediaGridMetrics._(
      columns: columns,
      spacing: dense ? 6 : 8,
      padding: dense
          ? const EdgeInsets.fromLTRB(10, 4, 10, 12)
          : const EdgeInsets.fromLTRB(16, 6, 16, 20),
    );
  }

  double get crossAxisSpacing => spacing;

  /// [FocusableCard] pads itself vertically, so a naive
  /// `mainAxisSpacing == spacing` produced a `spacing + 8` vertical gutter
  /// against a `spacing` horizontal one — visibly lopsided. Subtract it back
  /// out so both gutters measure [spacing].
  double get mainAxisSpacing =>
      math.max(0.0, spacing - kFocusableCardVerticalPadding * 2);

  /// Width of one tile when the grid is laid out in [availableWidth] — the
  /// same arithmetic `SliverGridDelegateWithFixedCrossAxisCount` does, needed
  /// here because [childAspectRatio] depends on the absolute tile width.
  double tileWidth(double availableWidth) =>
      (availableWidth - padding.horizontal - crossAxisSpacing * (columns - 1)) /
      columns;

  /// Cell aspect that leaves the poster exactly [posterAspectRatio] once
  /// [textBudget] logical pixels are reserved for the title/year/hint block.
  ///
  /// The tile used to be `Expanded(poster)` over a text block that varied by
  /// up to ~58 px (1 vs 2 title lines, optional year, optional source hints),
  /// so `Expanded` handed every poster a different remainder and the box
  /// aspect ranged 0.70–0.92. With `memCacheWidth`-only decoding restoring real
  /// `BoxFit.cover` cropping, that showed up as neighbouring tiles cropping the
  /// *same* poster differently. Reserving the budget (rather than letting it
  /// float) also keeps a large accessibility text scale from eating the poster:
  /// the tile grows taller instead.
  double childAspectRatio({
    required double tileWidth,
    required double textBudget,
  }) {
    final posterWidth = tileWidth - (tilePadding + tileBorder) * 2;
    if (posterWidth <= 0) return 0.64;
    final tileHeight =
        posterWidth / posterAspectRatio +
        posterTextGap +
        textBudget +
        (tilePadding + tileBorder) * 2 +
        kFocusableCardVerticalPadding * 2;
    return (tileWidth / tileHeight).clamp(0.2, 2.0);
  }
}

/// Vertical space a grid tile reserves under its poster: two title lines, a
/// year line, and one row of source-hint chips, at the current text scale.
///
/// Deliberately reserves the *maximum* a tile can render rather than measuring
/// each item: the reservation has to be identical for every cell (the grid has
/// one `childAspectRatio`), and probing `sourceHintLabels` across the visible
/// list to find out whether any tile needs the chip row would re-run its regex
/// pass on every build. Text scaling is intentionally not overridden anywhere
/// in this app, so the budget is derived from `MediaQuery.textScalerOf`.
double mediaTileTextBudget(BuildContext context, {bool compact = false}) {
  final scaler = MediaQuery.textScalerOf(context);
  final titleStyle = Theme.of(context).textTheme.titleSmall;
  // 1.35 stands in for an unset `TextStyle.height` (the font's own metrics);
  // erring high only leaves slack at the bottom of the fixed text box, while
  // erring low would clip.
  final titleLine =
      scaler.scale(titleStyle?.fontSize ?? 14) * (titleStyle?.height ?? 1.35);
  if (compact) return titleLine * 2;
  final yearLine = scaler.scale(12) * 1.35;
  final hintRow =
      scaler.scale(10) * 1.35 +
      4 + // chip vertical padding
      2 + // chip border
      5; // gap above the chip row
  return titleLine * 2 + yearLine + hintRow;
}

KeyEventResult _focusTabsOnLeft(KeyEvent event, VoidCallback? onFocusTabs) {
  if (onFocusTabs == null ||
      event.logicalKey != LogicalKeyboardKey.arrowLeft ||
      event is KeyUpEvent) {
    return KeyEventResult.ignored;
  }
  if (event is KeyDownEvent) onFocusTabs();
  return KeyEventResult.handled;
}

// Isolate directional traversal without letting a newly loaded catalogue steal
// focus from the categories, toolbar or a dialog in the enclosing route.
class _MediaFocusScopeNode extends FocusScopeNode {
  @override
  void autofocus(FocusNode node) {
    if (hasFocus || enclosingScope?.focusedChild == null) super.autofocus(node);
  }
}

class _MediaFocusScope extends StatefulWidget {
  final MediaTabView view;
  final FocusOnKeyEventCallback onKeyEvent;

  const _MediaFocusScope({required this.view, required this.onKeyEvent});

  @override
  State<_MediaFocusScope> createState() => _MediaFocusScopeState();
}

class _MediaFocusScopeState extends State<_MediaFocusScope> {
  final _node = _MediaFocusScopeNode();
  final _policy = ReadingOrderTraversalPolicy(
    requestFocusCallback: _requestFocus,
  );
  Animation<double>? _coveredByRoute;
  final _catalogue = GlobalKey();
  final _preview = ValueNotifier<({int index, String id, MediaItem? details})?>(
    null,
  );
  Timer? _focusDelay;
  Timer? _windowDelay;
  bool _windowActive = false;
  bool _scrolling = false;
  bool _active = false;
  (String?, int, int?)? _requestedPage;
  bool _manualPage = false;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_focusChanged);
  }

  void _focusChanged() {
    _focusDelay?.cancel();
    _focusDelay = null;
    final target = FocusManager.instance.primaryFocus?.context;
    if (!_active || !_node.hasFocus || target == null || !target.mounted) {
      return;
    }
    final tile = target.findAncestorWidgetOfExactType<MediaGridTile>();
    final row = target.findAncestorWidgetOfExactType<MediaListTile>();
    final position = tile?.position ?? row?.position;
    if (position == null) return;
    if (tile?.resumeEntry case final entry?) {
      if (isTelevision) {
        _focusDelay = Timer(const Duration(milliseconds: 300), () {
          _preview.value = (index: -1, id: entry.item.id, details: null);
        });
      }
      return;
    }
    if (isTelevision && tile?.scrollOnFocus == false) {
      _revealFocusedPoster();
    }
    _queueWindow();
    final id = (tile?.item ?? row!.item).id;
    final index = position - 1;
    _focusDelay = Timer(const Duration(milliseconds: 300), () async {
      final view = widget.view;
      if (index >= view.visible.length || view.visible[index].id != id) return;
      final base = view.visible[index];
      if (_preview.value?.id != id || _preview.value?.index != index) {
        _preview.value = (index: index, id: id, details: null);
      }
      final load = view.previewFocused;
      if (load == null || !(view.isPreviewAllowed?.call(base) ?? true)) return;
      final request = _focusDelay;
      final item = await load(base);
      if (!mounted ||
          request != _focusDelay ||
          identical(base, item) ||
          item.id != id ||
          item.kind != base.kind ||
          index >= widget.view.visible.length ||
          widget.view.visible[index].id != id) {
        return;
      }
      _preview.value = (index: index, id: id, details: item);
    });
  }

  bool _requestNextPage() {
    final view = widget.view;
    final page = view.snapshot;
    if (!isTelevision ||
        !_active ||
        page == null ||
        !page.hasMore ||
        view.loading ||
        view.error != null ||
        view.showingSearch ||
        view.loadingMore ||
        _manualPage) {
      return false;
    }
    final cursor = (page.categoryId, page.loadedPages, page.nextCatalogOffset);
    if (_requestedPage == cursor) return false;
    _requestedPage = cursor;
    view.onLoadMore();
    return true;
  }

  void _queueWindow() {
    _windowDelay?.cancel();
    if (widget.view.browseWindow == null &&
        !(isTelevision && widget.view.snapshot?.hasMore == true)) {
      return;
    }
    if (!_active) {
      if (_windowActive) widget.view.browseWindow?.call(const [], 0, 1);
      _windowActive = false;
      return;
    }
    final delay = _scrolling ? (isLowRamDevice ? 380 : 300) : 150;
    _windowDelay = Timer(Duration(milliseconds: delay), () {
      _scrolling = false;
      final view = widget.view;
      final sliver = _catalogue.currentContext?.findRenderObject();
      if (view.visible.isEmpty ||
          view.loading ||
          view.error != null) {
        _windowActive = false;
        view.browseWindow?.call(const [], 0, 1);
        return;
      }
      var first = -1;
      var last = -1;
      if (sliver is RenderSliverMultiBoxAdaptor && sliver.geometry != null) {
        final start = sliver.constraints.scrollOffset;
        final end = start + sliver.geometry!.paintExtent;
        for (
          var child = sliver.firstChild;
          child != null;
          child = sliver.childAfter(child)
        ) {
          final top = sliver.childScrollOffset(child)!;
          if (top >= end) break;
          if (top + child.size.height <= start) continue;
          last = sliver.indexOf(child);
          if (first < 0) first = last;
        }
      }
      final grid = _catalogue.currentWidget;
      final columns = grid is SliverGrid
          ? (grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount)
                .crossAxisCount
          : 1;
      if (last >= 0 &&
          last + 1 + columns >= view.visible.length &&
          _requestNextPage()) {
        return;
      }
      _windowActive = view.browseWindow != null;
      view.browseWindow?.call(
        view.visible,
        math.max(0, first),
        columns,
        visibleCount: first < 0 ? 1 : last - first + 1,
      );
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _active = TickerMode.valuesOf(context).enabled &&
        ModalRoute.isCurrentOf(context) != false;
    if (!_active) {
      _focusDelay?.cancel();
      _focusDelay = null;
    }
    _queueWindow();
    final animation = ModalRoute.of(context)?.secondaryAnimation;
    if (identical(animation, _coveredByRoute)) return;
    _coveredByRoute?.removeStatusListener(_onCoverStatus);
    _coveredByRoute = animation;
    animation?.addStatusListener(_onCoverStatus);
  }

  void _onCoverStatus(AnimationStatus status) {
    // Focus can return before the covering player's reverse transition ends.
    if (status == AnimationStatus.dismissed) _revealFocusedPoster();
  }

  @override
  void didUpdateWidget(covariant _MediaFocusScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.view.loading ||
        widget.view.snapshot == null ||
        widget.view.kind != oldWidget.view.kind ||
        widget.view.snapshot?.categoryId !=
            oldWidget.view.snapshot?.categoryId) {
      _requestedPage = null;
      _manualPage = false;
    } else if (oldWidget.view.loadingMore && !widget.view.loadingMore) {
      // Avoid repeatedly fetching pages that add no visible titles.
      _manualPage = widget.view.visible.length <= oldWidget.view.visible.length;
    }
    final railChanged =
        widget.view._showsContinueWatching !=
        oldWidget.view._showsContinueWatching;
    if (widget.view.visible != oldWidget.view.visible ||
        widget.view.loading != oldWidget.view.loading ||
        railChanged) {
      _queueWindow();
    }
    if (railChanged ||
        widget.view.lastPlayedId != oldWidget.view.lastPlayedId) {
      _revealFocusedPoster();
    }
  }

  void _revealFocusedPoster() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final focus = FocusManager.instance.primaryFocus;
      final target = focus?.context;
      if (!mounted ||
          focus == null ||
          target == null ||
          !target.mounted ||
          !focus.ancestors.contains(_node)) {
        return;
      }
      final position = Scrollable.maybeOf(
        target,
        axis: Axis.vertical,
      )?.position;
      final render = target.findRenderObject();
      if (position == null || render == null) return;
      final tile = target.findAncestorWidgetOfExactType<MediaGridTile>();
      final grid = _catalogue.currentWidget;
      if (isTelevision &&
          grid is SliverGrid &&
          tile != null &&
          !tile.scrollOnFocus &&
          tile.resumeEntry == null) {
        final columns =
            (grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount)
                .crossAxisCount;
        // Fetch ahead during repeats without starting the metadata work early.
        if (tile.position + 2 * columns > widget.view.visible.length) {
          _requestNextPage();
        }
        final firstRow = tile.position <= columns;
        // Avoid starting a scroll on entry when the heading is already visible.
        if (firstRow &&
            !widget.view._showsContinueWatching &&
            position.pixels == 0) {
          return;
        }
        position.ensureVisible(
          render,
          alignment: firstRow ? .9 : .5,
        );
        return;
      }
      for (final policy in [
        ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      ]) {
        position.ensureVisible(render, alignmentPolicy: policy);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  static void _requestFocus(
    FocusNode node, {
    ScrollPositionAlignmentPolicy? alignmentPolicy,
    double? alignment,
    Duration? duration,
    Curve? curve,
  }) {
    // Shelves reveal their heading and posters together. The default callback
    // would first jump both scroll axes to the poster, before that reveal runs.
    final rail = node.context?.findAncestorStateOfType<_MediaPosterRailState>();
    if (rail != null) {
      node.requestFocus();
      rail._reveal(node.context!, true, focusNode: node);
      return;
    }
    if (isTelevision &&
        node.context?.findAncestorWidgetOfExactType<MediaGridTile>()?.scrollOnFocus == false) {
      node.requestFocus();
      return;
    }
    FocusTraversalPolicy.defaultTraversalRequestFocusCallback(
      node,
      alignmentPolicy: alignmentPolicy,
      alignment: alignment,
      duration: duration,
      curve: curve,
    );
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_focusChanged);
    _focusDelay?.cancel();
    _windowDelay?.cancel();
    final clear = widget.view.browseWindow;
    if (clear != null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => clear(const [], 0, 1),
      );
    }
    _preview.dispose();
    _coveredByRoute?.removeStatusListener(_onCoverStatus);
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FocusScope(
    node: _node,
    skipTraversal: true,
    onKeyEvent: widget.onKeyEvent,
    child: FocusTraversalGroup(
      policy: _policy,
      child: NotificationListener<Notification>(
        onNotification: (event) {
          if (event is ScrollUpdateNotification && isTelevision) _scrolling = true;
          if (event is ScrollUpdateNotification && _windowActive) {
            _windowActive = false;
            widget.view.browseWindow?.call(const [], 0, 1);
          }
          if (event is ScrollUpdateNotification ||
              event is ScrollMetricsNotification) {
            _queueWindow();
          }
          return false;
        },
        child: widget.view._buildContent(context, this),
      ),
    ),
  );
}

/// The movies/series browsing body: the grid/list of [MediaItem]s with paging,
/// error/empty states, and D-pad focus. Extracted from `ChannelListScreen`'s
/// State as a widget with an explicit input contract so it rebuilds
/// independently of the rest of the (large) screen and so the media state can
/// later move behind a controller without touching this view. Live TV keeps its
/// own body; this handles [ContentKind.movie]/[ContentKind.series] only.
class MediaTabView extends StatelessWidget {
  static MediaItem? featuredItem(FocusNode? focus) =>
      focus?.context?.findAncestorWidgetOfExactType<_FeaturedMedia>()?.item;

  // The screen replaces its filtered list after catalog, metadata or permission
  // changes. Weak keys reuse the projection on ordinary rebuilds without
  // retaining catalogs after their source/tab is disposed.
  static final _categoryPreviewCache =
      Expando<Map<String, List<MediaItem>>>('media.categoryPreviews');
  static const _categoryPreviewLimit = 14;

  final ContentKind kind;

  /// Filtered items to show (favorites/hidden/search already applied by the
  /// parent), and the underlying snapshot (drives "load more" / paging).
  final List<MediaItem> visible;
  final int? totalTitles;
  final MediaLibrarySnapshot? snapshot;

  final bool loading;
  final bool loadingMore;
  final String? error;

  /// True when a live search query (>= 2 chars) is active — hides "load more"
  /// since search returns a flat, non-paged result set.
  final bool showingSearch;

  /// True when a category filter is active. Combined with [showingSearch] to
  /// pick the empty-state wording below: a genuinely unfiltered-empty source
  /// ("this provider returned nothing") reads very differently from a
  /// filtered-empty one ("nothing matches"). Defaults to false — category
  /// filtering lives in `ChannelListScreen`, which this view does not own;
  /// wire this through from the caller alongside the category selector.
  final bool categoryFilterActive;
  final List<MediaCategory> categories;
  final Future<List<MediaItem>> Function(MediaCategory)? loadCategory;
  final ValueChanged<MediaCategory>? onExpandCategory;

  /// Id of the last-played item in this kind, autofocused on return when still
  /// visible (else the first item is).
  final String? lastPlayedId;

  final ScrollController scrollController;
  final FocusNode? firstFocusNode;

  /// Moves to the content-kind tabs from the left edge of a browsing row.
  final VoidCallback? onFocusTabs;

  /// Up at the top of the catalogue returns to the section toolbar.
  final VoidCallback? onFocusToolbar;

  final bool Function(String id) isFavorite;
  final ValueChanged<MediaItem> onOpenMedia;
  final Future<MediaItem> Function(MediaItem)? previewFocused;
  final bool Function(MediaItem)? isPreviewAllowed;
  final void Function(List<MediaItem>, int, int, {int? visibleCount})?
  browseWindow;
  final VoidCallback onLoadMore;
  final VoidCallback onRetry;

  /// In-progress items (saved playback positions) shown as a horizontal
  /// "Continue watching" rail above the grid; [onResume] plays one, resuming.
  final List<ContinueWatchingEntry> continueWatching;
  final ValueChanged<MediaItem> onResume;

  const MediaTabView({
    super.key,
    required this.kind,
    required this.visible,
    this.totalTitles,
    required this.snapshot,
    required this.loading,
    required this.loadingMore,
    required this.error,
    required this.showingSearch,
    this.categoryFilterActive = false,
    this.categories = const [],
    this.loadCategory,
    this.onExpandCategory,
    required this.lastPlayedId,
    required this.scrollController,
    required this.firstFocusNode,
    this.onFocusTabs,
    this.onFocusToolbar,
    required this.isFavorite,
    required this.onOpenMedia,
    this.previewFocused,
    this.isPreviewAllowed,
    this.browseWindow,
    required this.onLoadMore,
    required this.onRetry,
    this.continueWatching = const [],
    required this.onResume,
  });

  Map<String, List<MediaItem>>? _completeCategoryPreviews() {
    final catalog = snapshot;
    if (catalog == null ||
        catalog.kind != kind ||
        catalog.categoryId != null ||
        catalog.parentId != null ||
        catalog.hasMore) {
      return null;
    }
    final cached = _categoryPreviewCache[visible];
    if (cached != null) return cached;
    final previews = <String, List<MediaItem>>{};
    for (final item in visible) {
      final categoryId = item.categoryId;
      if (categoryId == null) continue;
      final items = previews.putIfAbsent(categoryId, () => <MediaItem>[]);
      if (items.length < _categoryPreviewLimit) items.add(item);
    }
    _categoryPreviewCache[visible] = previews;
    return previews;
  }

  bool get _showsContinueWatching =>
      !showingSearch && !categoryFilterActive && continueWatching.isNotEmpty;

  // A background tile refresh can arrive after the richer provider details.
  MediaItem _featuredItem(MediaItem current, MediaItem? details) {
    if (details == null || !(isPreviewAllowed?.call(details) ?? true)) {
      return current;
    }
    final tileMetadata = current.extra['metadata'];
    final detailMetadata = details.extra['metadata'];
    return current.copyWith(
      categoryId: details.categoryId,
      poster: details.poster,
      backdrop: details.backdrop,
      year: details.year,
      rating: details.rating,
      description: details.description,
      durationSeconds: details.durationSeconds,
      extra: {
        ...current.extra,
        ...details.extra,
        if (tileMetadata is Map && detailMetadata is Map)
          'metadata': {...tileMetadata, ...detailMetadata},
      },
    );
  }

  @override
  Widget build(BuildContext context) => _MediaFocusScope(
    onKeyEvent: (_, event) {
      if (isTelevision &&
          (event.logicalKey == LogicalKeyboardKey.mediaPlay ||
              event.logicalKey == LogicalKeyboardKey.mediaPlayPause)) {
        final target = FocusManager.instance.primaryFocus?.context;
        final item =
            target?.findAncestorWidgetOfExactType<MediaGridTile>()?.item ??
            target?.findAncestorWidgetOfExactType<MediaListTile>()?.item;
        if (item != null && item.kind != ContentKind.series) {
          if (event is KeyDownEvent) onResume(item);
          return KeyEventResult.handled;
        }
      }
      final direction = switch (event.logicalKey) {
        LogicalKeyboardKey.arrowUp => TraversalDirection.up,
        LogicalKeyboardKey.arrowDown => TraversalDirection.down,
        LogicalKeyboardKey.arrowLeft => TraversalDirection.left,
        LogicalKeyboardKey.arrowRight => TraversalDirection.right,
        _ => null,
      };
      if (direction == null) return KeyEventResult.ignored;
      if (event is KeyUpEvent) return KeyEventResult.handled;
      if (isTelevision && event is KeyDownEvent) dismissCategoryPreview(context);
      final moved =
          FocusManager.instance.primaryFocus?.focusInDirection(direction) ??
          false;
      if (!moved && event is KeyDownEvent) {
        if (direction == TraversalDirection.up) {
          (onFocusToolbar ?? onFocusTabs)?.call();
        } else if (direction == TraversalDirection.left) {
          onFocusTabs?.call();
        }
      }
      return KeyEventResult.handled;
    },
    view: this,
  );

  Widget _buildContent(BuildContext context, _MediaFocusScopeState scope) {
    // The rail rides in the *same* scroll view as the grid/list below (as a
    // leading sliver) rather than sitting above it in a fixed-height Column.
    // A fixed height there could exceed the whole available viewport on a
    // short screen (phone landscape, mainly) — Column+Expanded overflows in
    // that case, which broke the rail's own horizontal drag along with it.
    // As a sliver it just contributes to the (already scrollable) content
    // and never forces an overflow.
    final showRail = _showsContinueWatching;
    final hasLastVisible =
        !(isTelevision && showRail) &&
        lastPlayedId != null &&
        visible.any((media) => media.id == lastPlayedId);
    final appendFailed =
        isTelevision &&
        scope._requestedPage != null &&
        !showingSearch &&
        error != null &&
        visible.isNotEmpty &&
        snapshot?.hasMore == true;
    final focusContinue =
        showRail &&
        (loading ||
            (error != null && !appendFailed) ||
            visible.isEmpty ||
            isTelevision);
    final railSliver = showRail
        ? SliverToBoxAdapter(
            child: _MediaPosterRail(
              title: _supporterResumeLabel(
                isTelevision ? tr('Recently watched') : tr('Continue watching'),
              ),
              items: [for (final entry in continueWatching) entry.item],
              resumeEntries: {
                for (final entry in continueWatching) entry.item.id: entry,
              },
              isFavorite: isFavorite,
              onOpen: onResume,
              onFocusTabs: onFocusTabs,
              firstFocusNode: focusContinue ? firstFocusNode : null,
              focusedId: focusContinue ? continueWatching.first.item.id : null,
            ),
          )
        : null;

    if (loading || (error != null && !appendFailed) || visible.isEmpty) {
      final status = _statusBody(context);
      if (railSliver == null) return status;
      return CustomScrollView(
        slivers: [
          railSliver,
          SliverFillRemaining(hasScrollBody: false, child: status),
        ],
      );
    }

    final showLoadMore =
        !showingSearch && (loadingMore || snapshot?.hasMore == true);
    // Two-dimensional, and measured against the **window** rather than this
    // body's own (SafeArea-shrunk) constraints — see theme.dart's breakpoint
    // note. Height matters as much as width: with a width-only rule an iPad in
    // portrait got the grid and in landscape the list, flipping layout on every
    // rotation; a 900x400 landscape phone has room for list rows but not for a
    // poster grid.
    final windowSize = MediaQuery.sizeOf(context);
    final useGrid = usesMediaGrid(windowSize);
    final textBudget = mediaTileTextBudget(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final discovery = !showingSearch && !categoryFilterActive;
        final showCategories =
            discovery && categories.isNotEmpty && loadCategory != null;
        final categoryPreviews = showCategories
            ? _completeCategoryPreviews()
            : null;
        final showFeatured = discovery ||
            (isTelevision && !showingSearch && constraints.maxHeight >= 365);
        final categorySliver = showCategories
            ? SliverList.builder(
                itemCount: categories.length,
                itemBuilder: (context, i) => _MediaCategoryRail(
                  key: ValueKey(categories[i].id),
                  category: categories[i],
                  load: loadCategory!,
                  previewItems: categoryPreviews == null
                      ? null
                      : categoryPreviews[categories[i].id] ?? const [],
                  isFavorite: isFavorite,
                  onOpen: onOpenMedia,
                  onExpand: () => onExpandCategory?.call(categories[i]),
                  onFocusTabs: onFocusTabs,
                ),
              )
            : null;
        final browseCount = visible.length;
        final titleCount = totalTitles ?? browseCount;
        final browseLoadMore =
            showLoadMore &&
            !showCategories &&
            (!isTelevision || appendFailed || scope._manualPage);
        // Keep the banner visible on entry; returning from playback restores
        // the last-played catalogue item when it is still present.
        final focusFeatured = !isTelevision && discovery && !hasLastVisible;
        FocusNode? focusNodeFor(int i) => focusFeatured || focusContinue
            ? null
            : hasLastVisible
            ? (visible[i].id == lastPlayedId ? firstFocusNode : null)
            : (i == 0 ? firstFocusNode : null);
        bool autofocusFor(int i) =>
            !focusFeatured &&
            !focusContinue &&
            (hasLastVisible ? visible[i].id == lastPlayedId : i == 0);
        final pin =
            showFeatured &&
            isTelevision &&
            constraints.maxWidth >= 450 &&
            constraints.maxHeight >= 365 &&
            MediaQuery.textScalerOf(context).scale(14) <= 16;
        final featured = ValueListenableBuilder(
          valueListenable: scope._preview,
          builder: (context, selection, _) {
            var item = visible.first;
            ContinueWatchingEntry? resume;
            if (showRail && selection?.index == -1) {
              resume = continueWatching
                  .where((e) => e.item.id == selection!.id)
                  .firstOrNull;
            } else if (selection == null && focusContinue) {
              resume = continueWatching.first;
            } else if (selection != null &&
                selection.index >= 0 &&
                selection.index < visible.length) {
              final current = visible[selection.index];
              if (current.id == selection.id) {
                item = _featuredItem(current, selection.details);
              }
            }
            item = resume?.item ?? item;
            resume ??= continueWatching
                .where(
                  (entry) =>
                      entry.item.id == item.id && entry.item.kind == item.kind,
                )
                .firstOrNull;
            return _FeaturedMedia(
              item: item,
              resume: resume,
              focusNode: focusFeatured ? firstFocusNode : null,
              autofocus: focusFeatured,
              onFocusTabs: onFocusTabs,
              onOpen: () => onOpenMedia(item),
              onPlay: kind == ContentKind.movie ? () => onResume(item) : null,
            );
          },
        );
        final featuredSliver = showFeatured && !pin
            ? SliverToBoxAdapter(child: featured)
            : null;
        Widget layout(Widget scroll, {double? rowHeight}) => !pin
            ? scroll
            : Column(
                children: [
                  SizedBox(
                    height: rowHeight == null
                        ? (constraints.maxHeight < 560 ? 176 : 266)
                        : constraints.maxHeight - rowHeight,
                    child: RepaintBoundary(child: featured),
                  ),
                  Expanded(
                    // Skip per-poster fades during D-pad repeats on TV.
                    child: MediaQuery(
                      data: MediaQuery.of(context).copyWith(disableAnimations: true),
                      child: scroll,
                    ),
                  ),
                ],
              );
        if (showCategories) {
          return layout(CustomScrollView(
            controller: scrollController,
            scrollCacheExtent: const ScrollCacheExtent.pixels(400),
            slivers: [
              ?featuredSliver,
              ?railSliver,
              SliverToBoxAdapter(
                child: _MediaPosterRail(
                  title: kind == ContentKind.movie
                      ? tr('Browse movies')
                      : tr('Browse series'),
                  items: visible,
                  isFavorite: isFavorite,
                  onOpen: onOpenMedia,
                  onFocusTabs: onFocusTabs,
                  firstFocusNode: focusFeatured || focusContinue ? null : firstFocusNode,
                  focusedId: hasLastVisible ? lastPlayedId : null,
                  loadMore: showLoadMore
                      ? _MediaLoadMoreCard(
                          snapshot: snapshot,
                          loading: loadingMore,
                          onPressed: onLoadMore,
                          scrollOnFocus: false,
                        )
                      : null,
                ),
              ),
              categorySliver!,
            ],
          ));
        }
        final catalogueHeading = SliverToBoxAdapter(
          child: _MediaSectionHeading(
            title: showingSearch
                ? tr('Search results')
                : categoryFilterActive
                ? tr('In this category')
                : isTelevision
                ? (kind == ContentKind.movie
                      ? tr('Recently added movies')
                      : tr('Recently added series'))
                : kind == ContentKind.movie
                ? tr('Browse movies')
                : tr('Browse series'),
            detail: titleCount == 1
                ? tr('{count} title', {'count': titleCount})
                : tr('{count} titles', {'count': titleCount}),
          ),
        );
        if (!useGrid) {
          return layout(CustomScrollView(
            controller: scrollController,
            scrollCacheExtent: const ScrollCacheExtent.pixels(800),
            slivers: [
              ?featuredSliver,
              ?railSliver,
              catalogueHeading,
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                sliver: SliverList.builder(
                  key: scope._catalogue,
                  itemCount: browseCount + (browseLoadMore ? 1 : 0),
                  itemBuilder: (context, i) {
                    if (i == browseCount) {
                      return _MediaLoadMoreTile(
                        snapshot: snapshot,
                        loading: loadingMore,
                        retry: appendFailed,
                        onPressed: onLoadMore,
                        onFocusTabs: onFocusTabs,
                      );
                    }
                    return MediaListTile(
                      item: visible[i],
                      favorite: isFavorite(visible[i].id),
                      position: i + 1,
                      total: titleCount,
                      autofocus: autofocusFor(i),
                      focusNode: focusNodeFor(i),
                      onTap: () => onOpenMedia(visible[i]),
                      onFocusTabs: onFocusTabs,
                    );
                  },
                ),
              ),
              ?categorySliver,
            ],
          ));
        }
        final grid = MediaGridMetrics.forSize(
          windowSize,
          availableWidth: constraints.maxWidth,
        );
        // Deliberately still a fixed-cross-axis-count lattice: Flutter's
        // directional traversal walks a regular grid predictably, and
        // `SliverGridDelegateWithMaxCrossAxisExtent` can't express the
        // per-width `childAspectRatio` the fixed poster/text split needs.
        final tileWidth = grid.tileWidth(constraints.maxWidth);
        final ratio = grid.childAspectRatio(tileWidth: tileWidth, textBudget: textBudget);
        // A D-pad step reveals a whole row. Leave room for the first heading
        // without exposing a strip of the previous or following posters.
        final tileHeight = tileWidth / ratio;
        final rowHeight = pin
            ? (tileHeight + 64).clamp(
                constraints.maxHeight * .42,
                constraints.maxHeight - 108,
              )
            : null;
        final rowGap = rowHeight == null
            ? grid.mainAxisSpacing
            : math.max(12.0, rowHeight - tileHeight + 8);
        return layout(CustomScrollView(
          controller: scrollController,
          scrollCacheExtent: isTelevision
              ? ScrollCacheExtent.pixels(tileHeight + rowGap)
              : const ScrollCacheExtent.pixels(1000),
          slivers: [
            ?featuredSliver,
            if (rowHeight != null && railSliver != null)
              SliverToBoxAdapter(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: rowHeight),
                  child: railSliver.child,
                ),
              )
            else
              ?railSliver,
            catalogueHeading,
            SliverPadding(
              padding: pin ? grid.padding.copyWith(bottom: rowGap / 2) : grid.padding,
              sliver: SliverGrid(
                key: scope._catalogue,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: grid.columns,
                  crossAxisSpacing: grid.crossAxisSpacing,
                  mainAxisSpacing: rowGap,
                  mainAxisExtent: pin ? math.min(tileHeight, rowHeight! - 8) : null,
                  childAspectRatio: ratio,
                ),
                delegate: SliverChildBuilderDelegate((context, i) {
                  if (i == browseCount) {
                    return _MediaLoadMoreCard(
                      snapshot: snapshot,
                      loading: loadingMore,
                      retry: appendFailed,
                      onPressed: onLoadMore,
                      onFocusTabs: i % grid.columns == 0 ? onFocusTabs : null,
                    );
                  }
                  return MediaGridTile(
                    item: visible[i],
                    favorite: isFavorite(visible[i].id),
                    position: i + 1,
                    total: titleCount,
                    autofocus: autofocusFor(i),
                    focusNode: focusNodeFor(i),
                    scrollOnFocus: !pin,
                    textBudget: textBudget,
                    onTap: () => onOpenMedia(visible[i]),
                    onFocusTabs: i % grid.columns == 0 ? onFocusTabs : null,
                  );
                }, childCount: browseCount + (browseLoadMore ? 1 : 0)),
              ),
            ),
            ?categorySliver,
          ],
        ), rowHeight: rowHeight);
      },
    );
  }

  Widget _statusBody(BuildContext context) {
    if (loading) return const Center(child: CircularProgressIndicator());
    if (error != null) {
      final what = kind == ContentKind.movie ? tr('movies') : tr('series');
      return SourceErrorView(
        message: tr('Couldn\'t load {kind}.\n{error}', {
          'kind': what,
          'error': error!,
        }),
        onRetry: onRetry,
      );
    }
    if (!showingSearch && snapshot?.hasMore == true) {
      return _MediaLoadMoreTile(
        snapshot: snapshot,
        loading: loadingMore,
        onPressed: onLoadMore,
        onFocusTabs: onFocusTabs,
      );
    }
    final label = kind == ContentKind.movie ? tr('movies') : tr('series');
    final filtered = showingSearch || categoryFilterActive;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          filtered
              ? tr('No {kind} match', {'kind': label})
              : tr(
                  'This source has no {kind} — try Reload from the toolbar or check the source.',
                  {'kind': label},
                ),
          textAlign: TextAlign.center,
          style: const TextStyle(color: AppColors.textLo),
        ),
      ),
    );
  }
}

class _MediaCategoryRail extends StatefulWidget {
  final MediaCategory category;
  final Future<List<MediaItem>> Function(MediaCategory) load;
  final List<MediaItem>? previewItems;
  final bool Function(String) isFavorite;
  final ValueChanged<MediaItem> onOpen;
  final VoidCallback onExpand;
  final VoidCallback? onFocusTabs;

  const _MediaCategoryRail({
    super.key,
    required this.category,
    required this.load,
    this.previewItems,
    required this.isFavorite,
    required this.onOpen,
    required this.onExpand,
    this.onFocusTabs,
  });

  @override
  State<_MediaCategoryRail> createState() => _MediaCategoryRailState();
}

class _MediaCategoryRailState extends State<_MediaCategoryRail> {
  Future<List<MediaItem>>? _items;

  @override
  void initState() {
    super.initState();
    if (widget.previewItems == null) _items = widget.load(widget.category);
  }

  @override
  void didUpdateWidget(covariant _MediaCategoryRail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.previewItems != null) {
      _items = null;
    } else if (oldWidget.previewItems != null) {
      _items = widget.load(widget.category);
    }
  }

  Widget _rail(List<MediaItem> items, {Widget? status}) => _MediaPosterRail(
    key: ValueKey(
      '${widget.category.kind.name}.category.${widget.category.id}',
    ),
    title: widget.category.title,
    items: items,
    isFavorite: widget.isFavorite,
    onOpen: widget.onOpen,
    onExpand: widget.onExpand,
    onFocusTabs: widget.onFocusTabs,
    status: status,
  );

  Widget _emptyStatus() => Padding(
    padding: const EdgeInsets.all(18),
    child: Text(
      widget.category.kind == ContentKind.movie
          ? tr('No movies in this category')
          : tr('No series in this category'),
      style: const TextStyle(color: AppColors.textLo),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final previewItems = widget.previewItems;
    if (previewItems != null) {
      return _rail(
        previewItems,
        status: previewItems.isEmpty ? _emptyStatus() : null,
      );
    }
    return FutureBuilder<List<MediaItem>>(
      future: _items,
      builder: (context, snapshot) {
        final items =
            snapshot.data?.take(MediaTabView._categoryPreviewLimit).toList() ??
            const <MediaItem>[];
        Widget? status;
        if (snapshot.hasError) {
          status = Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: TextButton.icon(
              onPressed: () => setState(() {
                _items = widget.load(widget.category);
              }),
              icon: const Icon(Icons.refresh),
              label: Text(
                widget.category.kind == ContentKind.movie
                    ? tr('Could not load movies. Retry')
                    : tr('Could not load series. Retry'),
              ),
            ),
          );
        } else if (!snapshot.hasData) {
          status = const Padding(
            padding: EdgeInsets.all(18),
            child: LinearProgressIndicator(),
          );
        } else if (items.isEmpty) {
          status = _emptyStatus();
        }
        return _rail(items, status: status);
      },
    );
  }
}

/// A complete shelf is the vertical reveal target, keeping its category name
/// above the selected poster. Horizontal scrolling reveals only that poster.
class _MediaPosterRail extends StatefulWidget {
  final String title;
  final List<MediaItem> items;
  final bool Function(String) isFavorite;
  final ValueChanged<MediaItem> onOpen;
  final VoidCallback? onExpand;
  final Widget? status;
  final Widget? loadMore;
  final FocusNode? firstFocusNode;
  final String? focusedId;
  final VoidCallback? onFocusTabs;
  final Map<String, ContinueWatchingEntry> resumeEntries;

  const _MediaPosterRail({
    super.key,
    required this.title,
    required this.items,
    required this.isFavorite,
    required this.onOpen,
    this.onExpand,
    this.status,
    this.loadMore,
    this.firstFocusNode,
    this.focusedId,
    this.onFocusTabs,
    this.resumeEntries = const {},
  });

  @override
  State<_MediaPosterRail> createState() => _MediaPosterRailState();
}

class _MediaPosterRailState extends State<_MediaPosterRail> {
  ScrollController? _scrollController;
  double _itemStride = 0;
  Future<void>? _verticalReveal;
  double? _verticalTarget;

  @override
  void didUpdateWidget(covariant _MediaPosterRail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.focusedId == oldWidget.focusedId || widget.focusedId == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final controller = _scrollController;
      if (!mounted || controller == null || !controller.hasClients) return;
      final index = widget.items.indexWhere((item) => item.id == widget.focusedId);
      if (index < 0) return;
      controller.jumpTo((index * _itemStride).clamp(0, controller.position.maxScrollExtent));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.firstFocusNode?.requestFocus();
      });
    });
  }

  @override
  void dispose() {
    _scrollController?.dispose();
    super.dispose();
  }

  void _reveal(BuildContext tileContext, bool focused, {FocusNode? focusNode}) {
    if (!focused) return;
    final tile = tileContext.findRenderObject();
    if (tile != null) {
      // Keep horizontal repeats responsive, including newly materialized cards.
      final position = Scrollable.maybeOf(
        tileContext,
        axis: Axis.horizontal,
      )?.position;
      for (final policy in [
        ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      ]) {
        position?.ensureVisible(tile, alignmentPolicy: policy);
      }
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !tileContext.mounted ||
          !(focusNode?.hasFocus ?? Focus.of(tileContext).hasFocus)) {
        return;
      }
      final tile = tileContext.findRenderObject();
      final shelf = context.findRenderObject();
      if (shelf != null) {
        final position = Scrollable.maybeOf(
          context,
          axis: Axis.vertical,
        )?.position;
        if (position != null) {
          // At large accessibility scales a shelf can exceed the viewport;
          // reveal the card in that case instead of keeping its heading pinned.
          final target = shelf.paintBounds.height > position.viewportDimension
              ? tile ?? shelf
              : shelf;
          final viewport = RenderAbstractViewport.maybeOf(shelf);
          if (viewport == null) return;
          final start = viewport.getOffsetToReveal(target, 0).offset;
          final end = viewport.getOffsetToReveal(target, 1).offset;
          final offset = math
              .min(start, math.max(end, position.pixels))
              .clamp(position.minScrollExtent, position.maxScrollExtent);
          // Moving sideways must not restart a shelf transition in progress.
          if (_verticalReveal != null && _verticalTarget == offset) return;
          final duration = appMotion(context, const Duration(milliseconds: 220));
          if (duration == Duration.zero || offset == position.pixels) {
            position.jumpTo(offset);
          } else {
            final animation = position.animateTo(
              offset,
              duration: duration,
              curve: Curves.easeOutCubic,
            );
            _verticalTarget = offset;
            _verticalReveal = animation;
            animation.whenComplete(() {
              if (identical(_verticalReveal, animation)) _verticalReveal = null;
            });
          }
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final textBudget = mediaTileTextBudget(context, compact: true);
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 8, 18, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  widget.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              if (widget.onExpand != null)
                TextButton.icon(
                  onPressed: widget.onExpand,
                  icon: const Icon(Icons.chevron_right),
                  label: Text(tr('Show all')),
                ),
            ],
          ),
        ),
        if (widget.status != null)
          widget.status!
        else
          LayoutBuilder(
            builder: (context, constraints) {
              final grid = MediaGridMetrics.forSize(
                MediaQuery.sizeOf(context),
                availableWidth: constraints.maxWidth,
              );
              final width = grid.tileWidth(constraints.maxWidth);
              final height =
                  width /
                  grid.childAspectRatio(
                    tileWidth: width,
                    textBudget: textBudget,
                  );
              final focusIndex = widget.items.indexWhere(
                (item) => item.id == widget.focusedId,
              );
              _itemStride = width + grid.spacing;
              final controller = _scrollController ??= ScrollController(
                keepScrollOffset: !isTelevision || widget.resumeEntries.isEmpty,
                initialScrollOffset: math.max(0, focusIndex) * _itemStride,
              );
              return SizedBox(
                height: height,
                child: ListView.separated(
                  key: PageStorageKey('media.shelf.${widget.key ?? widget.title}'),
                  controller: controller,
                  primary: false,
                  scrollDirection: Axis.horizontal,
                  padding: EdgeInsets.symmetric(horizontal: grid.padding.left),
                  scrollCacheExtent: const ScrollCacheExtent.pixels(200),
                  itemCount:
                      widget.items.length + (widget.loadMore == null ? 0 : 1),
                  separatorBuilder: (_, _) => SizedBox(width: grid.spacing),
                  itemBuilder: (context, i) => SizedBox(
                    width: width,
                    child: Focus(
                      canRequestFocus: false,
                      skipTraversal: true,
                      child: Builder(
                        builder: (tileContext) => Focus(
                          canRequestFocus: false,
                          skipTraversal: true,
                          onFocusChange: (focused) =>
                              _reveal(tileContext, focused),
                          child: i == widget.items.length
                              ? widget.loadMore!
                              : MediaGridTile(
                                  item: widget.items[i],
                                  resumeEntry:
                                      widget.resumeEntries[widget.items[i].id],
                                  favorite: widget.isFavorite(
                                    widget.items[i].id,
                                  ),
                                  position: i + 1,
                                  total: widget.items.length,
                                  autofocus:
                                      widget.items[i].id == widget.focusedId,
                                  focusNode:
                                      widget.items[i].id == widget.focusedId
                                      ? widget.firstFocusNode
                                      : null,
                                  textBudget: textBudget,
                                  compact: true,
                                  scrollOnFocus: false,
                                  onTap: () => widget.onOpen(widget.items[i]),
                                  onFocusTabs: i == 0
                                      ? widget.onFocusTabs
                                      : null,
                                ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
      ],
    );
  }
}

class _MediaSectionHeading extends StatelessWidget {
  final String title;
  final String? detail;

  const _MediaSectionHeading({required this.title, this.detail});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 10),
      child: Wrap(
        spacing: 12,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.4,
            ),
          ),
          if (detail != null)
            Text(
              detail!,
              style: const TextStyle(color: AppColors.textLo, fontSize: 12),
            ),
        ],
      ),
    );
  }
}

/// Uses the provider's first title, without implying a popularity ranking.
/// Its content determines its height so larger accessibility text can reflow.
class _FeaturedMedia extends StatefulWidget {
  final MediaItem item;
  final ContinueWatchingEntry? resume;
  final FocusNode? focusNode;
  final bool autofocus;
  final VoidCallback onOpen;
  final VoidCallback? onPlay;
  final VoidCallback? onFocusTabs;

  const _FeaturedMedia({
    required this.item,
    required this.resume,
    required this.focusNode,
    required this.autofocus,
    required this.onOpen,
    required this.onPlay,
    this.onFocusTabs,
  });

  @override
  State<_FeaturedMedia> createState() => _FeaturedMediaState();
}

class _FeaturedMediaState extends State<_FeaturedMedia> {
  late final _primaryNode = RoutedFocusNode('media.featured.primary');
  late final _detailsNode = RoutedFocusNode('media.featured.details');

  void _revealAction(FocusNode node, bool focused) {
    if (!focused) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !node.hasFocus || node.context == null) return;
      Scrollable.ensureVisible(
        node.context!,
        alignment: 0.5,
        duration: appMotion(context, const Duration(milliseconds: 180)),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  void dispose() {
    _primaryNode.dispose();
    _detailsNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final primaryNode = widget.focusNode ?? _primaryNode;
    final art = item.backdrop?.isNotEmpty == true
        ? item.backdrop
        : item.poster?.isNotEmpty == true
        ? item.poster
        : null;
    final info = MediaInfo.fromItem(
      item,
      playbackDuration: widget.resume?.position.duration,
    );
    final duration = _mediaDurationLabel(info.durationSeconds);
    final endTime = isTelevision && item.kind != ContentKind.series
        ? _mediaEndTime(
            context,
            info.durationSeconds,
            resume: widget.resume?.position,
          )
        : null;
    final metadata = item.extra['metadata'];
    final tvmaze = metadata is Map ? metadata['tvmaze'] : null;
    final logo = tvmaze is Map ? tvmaze['logo_url'] : null;
    return Padding(
      padding: isTelevision
          ? EdgeInsets.zero
          : const EdgeInsets.fromLTRB(16, 10, 16, 8),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final pinned = constraints.hasBoundedHeight;
          final short = pinned
              ? constraints.maxHeight < 220
              : MediaQuery.sizeOf(context).height <= 600;
          final shortTv = short && isTelevision;
          final compact = constraints.maxWidth < 680 || short;
          final inset = pinned
              ? (short ? 8.0 : 14.0)
              : short
              ? 14.0
              : compact
              ? 16.0
              : 22.0;
          final fallback = DecoratedBox(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topRight,
                end: Alignment.bottomLeft,
                colors: [Color(0xFF462A36), AppColors.panel, AppColors.ink],
              ),
            ),
            child: Align(
              alignment: const Alignment(0.72, -0.2),
              child: Icon(
                item.kind == ContentKind.movie
                    ? Icons.movie_outlined
                    : Icons.video_library_outlined,
                size: compact ? 130 : 190,
                color: AppColors.textHi.withValues(alpha: 0.06),
              ),
            ),
          );
          return ClipRRect(
            key: const ValueKey('media.featured.banner'),
            borderRadius: isTelevision
                ? BorderRadius.zero
                : BorderRadius.circular(14),
            child: Stack(
              fit: pinned ? StackFit.expand : StackFit.loose,
              children: [
                Positioned.fill(
                  child: art == null
                      ? fallback
                      : _detailsArtwork(
                          item: item,
                          url: art,
                          fallback: fallback,
                          fade: false,
                          alignment: Alignment.centerRight,
                          decodeWidth: math.min(
                            imageCacheSize(context, pinned
                                ? MediaQuery.sizeOf(context).width
                                : constraints.maxWidth),
                            isLowRamDevice ? 768 : 1280,
                          ),
                        ),
                ),
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          AppColors.ink.withValues(alpha: 0.97),
                          AppColors.ink.withValues(alpha: compact ? 0.78 : 0.8),
                          AppColors.ink.withValues(alpha: compact ? 0.5 : 0.08),
                        ],
                        stops: const [0, 0.44, 1],
                      ),
                    ),
                  ),
                ),
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.transparent,
                          AppColors.ink.withValues(alpha: 0.9),
                        ],
                        stops: const [0.5, 1],
                      ),
                    ),
                  ),
                ),
                Container(
                  constraints: BoxConstraints(
                    minHeight: shortTv
                        ? 140
                        : short
                        ? 180
                        : compact
                        ? 210
                        : 240,
                  ),
                  padding: EdgeInsets.all(inset),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: SizedBox(
                      width: math.min(constraints.maxWidth - inset * 2, 600),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (!isTelevision) ...[
                            Row(
                              children: [
                                Container(
                                  width: 3,
                                  height: 15,
                                  color: AppColors.accent,
                                ),
                                const SizedBox(width: 9),
                                Expanded(
                                  child: Text(
                                    tr('FROM YOUR LIBRARY'),
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 2,
                                      color: AppColors.textLo,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            SizedBox(
                              height: pinned
                                  ? 6
                                  : short
                                  ? 10
                                  : 14,
                            ),
                          ],
                          Row(
                            children: [
                              if (logo is String &&
                                  logo.startsWith('https://static.tvmaze.com/'))
                                Padding(
                                  padding: const EdgeInsets.only(right: 10),
                                  child: CachedNetworkImage(
                                    imageUrl: logo,
                                    height: short ? 26 : 36,
                                    width: short ? 80 : 120,
                                    fit: BoxFit.contain,
                                    memCacheWidth: imageCacheSize(
                                      context,
                                      short ? 80 : 120,
                                    ),
                                    errorWidget: (_, _, _) =>
                                        const SizedBox.shrink(),
                                  ),
                                ),
                              Expanded(
                                child: Text(
                                  widget.resume?.displayTitle ?? item.title,
                                  maxLines: pinned ? 1 : 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: isTelevision
                                        ? (short ? 28 : 38)
                                        : short
                                        ? 23
                                        : compact
                                        ? 25
                                        : 32,
                                    height: 1.1,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -1.1,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          SizedBox(
                            height: pinned
                                ? 4
                                : short
                                ? 10
                                : 12,
                          ),
                          Wrap(
                            spacing: 12,
                            runSpacing: pinned ? 2 : 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (!isTelevision)
                                Text(
                                  item.kind == ContentKind.movie
                                      ? tr('MOVIE')
                                      : tr('SERIES'),
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 1,
                                    color: AppColors.accent,
                                  ),
                                ),
                              if (item.year?.isNotEmpty == true)
                                Text(item.year!),
                              if (duration != null) Text(duration),
                              if (endTime != null) Text(endTime),
                              if (_hasRating(item))
                                _RatingBadge(rating: item.rating),
                              if (info.genres.isNotEmpty)
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 180,
                                  ),
                                  child: Text(
                                    info.genres.join(', '),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            ],
                          ),
                          if (pinned ||
                              item.description?.isNotEmpty == true) ...[
                            SizedBox(
                              height: pinned
                                  ? 4
                                  : short
                                  ? 10
                                  : 14,
                            ),
                            SizedBox(
                              height: pinned
                                  ? MediaQuery.textScalerOf(context).scale(14) *
                                        (short ? 1.5 : 3)
                                  : null,
                              child: Text(
                                item.description ?? '',
                                maxLines: short
                                    ? 1
                                    : compact || pinned
                                    ? 2
                                    : 3,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 14,
                                  height: 1.5,
                                  color: Color(0xFFCED2DA),
                                ),
                              ),
                            ),
                          ],
                          SizedBox(
                            height: pinned
                                ? 4
                                : short
                                ? 16
                                : 22,
                          ),
                          if (isTelevision)
                            Wrap(
                              spacing: 12,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                if (widget.resume case final entry?)
                                  if (_continueWatchingSubtitle(entry)
                                      case final label?)
                                    Text(
                                      label,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                _SourceHints(hints: _mediaBadges(item)),
                              ],
                            )
                          else
                            Wrap(
                              spacing: 12,
                              runSpacing: 10,
                              children: [
                                Focus(
                                  canRequestFocus: false,
                                  skipTraversal: true,
                                  onFocusChange: (value) =>
                                      _revealAction(primaryNode, value),
                                  onKeyEvent: (_, event) => _focusTabsOnLeft(
                                    event,
                                    widget.onFocusTabs,
                                  ),
                                  child: FilledButton.icon(
                                    key: const ValueKey(
                                      'media.featured.primary',
                                    ),
                                    focusNode: primaryNode,
                                    autofocus: widget.autofocus,
                                    onPressed: widget.onPlay ?? widget.onOpen,
                                    icon: Icon(
                                      widget.onPlay != null
                                          ? Icons.play_arrow_rounded
                                          : Icons.video_library_outlined,
                                    ),
                                    label: Text(
                                      widget.onPlay != null
                                          ? tr('Play')
                                          : tr('View episodes'),
                                    ),
                                  ),
                                ),
                                if (widget.onPlay != null)
                                  Focus(
                                    canRequestFocus: false,
                                    skipTraversal: true,
                                    onFocusChange: (value) =>
                                        _revealAction(_detailsNode, value),
                                    child: OutlinedButton.icon(
                                      focusNode: _detailsNode,
                                      onPressed: widget.onOpen,
                                      icon: const Icon(
                                        Icons.info_outline_rounded,
                                      ),
                                      label: Text(tr('More info')),
                                    ),
                                  ),
                              ],
                            ),
                          _MetadataAttribution.caption(
                            item,
                            reserveSpace: pinned,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

String? _mediaEndTime(
  BuildContext context,
  int? seconds, {
  PlaybackPosition? resume,
}) {
  if (seconds == null || seconds <= 0) return null;
  final elapsed = _hasResume(resume) ? resume!.position.inSeconds : 0;
  if (elapsed >= seconds) return null;
  final end = DateTime.now().add(Duration(seconds: seconds - elapsed));
  return tr('Ends at {time}', {
    'time': TimeOfDay.fromDateTime(end).format(context),
  });
}

final _formatMarker = RegExp(
  r'\b(4K|UHD|2160P|1080P|FHD|720P|HD|HDR10|HDR|DOLBY VISION|DOLBY ATMOS|ATMOS)\b',
  caseSensitive: false,
);

List<String> _mediaBadges(MediaItem item) {
  final source = [
    providerSourceTitle(item) ?? item.title,
    item.extra['quality'],
    item.extra['resolution'],
    item.extra['video_codec'],
    item.extra['audio_codec'],
  ].whereType<String>().join(' ');
  final badges = <String>{};
  for (final match in _formatMarker.allMatches(source)) {
    final label = match[0]!.toUpperCase();
    badges.add(switch (label) {
      'UHD' || '2160P' => '4K',
      '1080P' => 'FHD',
      '720P' => 'HD',
      'DOLBY VISION' => 'Dolby Vision',
      'ATMOS' || 'DOLBY ATMOS' => 'Dolby Atmos',
      _ => label,
    });
  }
  return [...badges, ...sourceHintLabels(item)];
}

String? _mediaDurationLabel(int? seconds) {
  if (seconds == null || seconds <= 0) return null;
  final minutes = (seconds / 60).ceil();
  if (minutes < 60) return tr('{minutes} min', {'minutes': minutes});
  final hours = minutes ~/ 60;
  final remainder = minutes % 60;
  return remainder == 0
      ? tr('{hours} hr', {'hours': hours})
      : tr('{hours} hr {minutes} min', {'hours': hours, 'minutes': remainder});
}

/// Remaining watch time as `23 min left` / `1 hr 12 min left`, or null when
/// the duration is unknown or the item is effectively finished.
String? _remainingLabel(PlaybackPosition position) {
  if (position.duration <= Duration.zero) return null;
  final remaining = position.duration - position.position;
  if (remaining.inSeconds < 30) return null;
  final minutes = remaining.inMinutes;
  if (minutes < 1) return tr('Less than a min left');
  if (minutes < 60) return tr('{minutes} min left', {'minutes': minutes});
  final hours = minutes ~/ 60;
  final mins = minutes % 60;
  return mins == 0
      ? tr('{hours} hr left', {'hours': hours})
      : tr('{hours} hr {minutes} min left', {'hours': hours, 'minutes': mins});
}

/// `S2 · E5 · 23 min left` style second line — season/episode (episodes
/// only) and remaining time, whichever of the two apply.
String? _continueWatchingSubtitle(ContinueWatchingEntry entry) {
  final item = entry.item;
  final parts = <String>[
    if (item.seasonNumber != null && item.episodeNumber != null)
      tr('S{season} · E{episode}', {
        'season': item.seasonNumber!,
        'episode': item.episodeNumber!,
      }),
    ?_remainingLabel(entry.position),
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

/// Everything the tile knows, for a screen reader: the series, the episode by
/// name, where it sits, and how much is left. The visible tile has room for a
/// series line and one meta line, so the episode title only survives here.
String _continueWatchingSemantics(ContinueWatchingEntry entry) {
  final item = entry.item;
  final parts = <String>[
    entry.displayTitle,
    // Only when it isn't already the line above — a movie would repeat itself.
    if (entry.seriesTitle != null) item.title,
    if (item.seasonNumber != null && item.episodeNumber != null)
      tr('season {season} episode {episode}', {
        'season': item.seasonNumber!,
        'episode': item.episodeNumber!,
      }),
    _episodePlaybackLabel(entry.position),
    ?_remainingLabel(entry.position),
  ];
  return parts.join(', ');
}

final _tmdbArtworkSize = RegExp(r'^w(\d+)(?:_and_h\d+_bestv2)?$');

String _detailsArtworkUrl(MediaItem item, String url, int width) {
  final uri = Uri.tryParse(url);
  if (uri == null) return url;
  if (uri.host == 'static.tvmaze.com' && width > 210) {
    final metadata = item.extra['metadata'];
    final tvmaze = metadata is Map ? metadata['tvmaze'] : null;
    final image = tvmaze is Map ? tvmaze['image'] : null;
    if (image is Map && image['medium'] == url && image['original'] is String) {
      final original = image['original'] as String;
      final originalUri = Uri.tryParse(original);
      if (originalUri != null && originalUri.scheme == 'https' &&
          originalUri.host == uri.host && originalUri.userInfo.isEmpty &&
          !originalUri.hasPort) {
        return original;
      }
    }
    return url;
  }
  if (uri.host != 'image.tmdb.org' ||
      (uri.scheme != 'https' && uri.scheme != 'http') ||
      uri.hasPort ||
      uri.hasQuery ||
      uri.userInfo.isNotEmpty) {
    return url;
  }
  final path = uri.pathSegments;
  if (path.length != 4 || path[0] != 't' || path[1] != 'p' || path[3].isEmpty) {
    return url;
  }
  final presentWidth = int.tryParse(
    _tmdbArtworkSize.firstMatch(path[2])?.group(1) ?? '',
  );
  if (presentWidth == null || presentWidth >= width) return url;
  final requestedWidth = const [185, 300, 500, 780, 1280]
      .firstWhere((size) => size >= width, orElse: () => 1280);
  if (requestedWidth <= presentWidth) return url;
  return uri
      .replace(scheme: 'https', pathSegments: ['t', 'p', 'w$requestedWidth', path[3]])
      .toString();
}

Widget _detailsArtwork({
  required MediaItem item,
  required String url,
  required int decodeWidth,
  required Widget fallback,
  bool fade = true,
  double? width,
  double? height,
  Alignment alignment = Alignment.center,
}) {
  final animate = fade && !isTelevision;
  Widget load(String source) => CachedNetworkImage(
    imageUrl: source,
    fadeInDuration: animate ? const Duration(milliseconds: 500) : Duration.zero,
    fadeOutDuration: animate ? const Duration(milliseconds: 1000) : Duration.zero,
    width: width,
    height: height,
    fit: BoxFit.cover,
    alignment: alignment,
    memCacheWidth: decodeWidth,
    placeholder: (_, _) => fallback,
    errorWidget: (_, failedUrl, error) {
      logImageFailure(error, failedUrl);
      return source == url ? fallback : load(url);
    },
  );
  return load(_detailsArtworkUrl(item, url, decodeWidth));
}

/// A landscape (16:9) artwork tile for episode rows — prefers
/// [MediaItem.backdrop] (a proper cinematic still) and falls back to
/// [MediaItem.poster] (often a video-frame screenshot for episodes), since
/// either is landscape-shaped content, unlike [_Poster]'s portrait crop.
class MediaThumbnail extends StatelessWidget {
  final MediaItem item;
  final double width;
  final double height;
  final bool preferPoster;

  const MediaThumbnail({
    super.key,
    required this.item,
    required this.width,
    required this.height,
    this.preferPoster = false,
  });

  @override
  Widget build(BuildContext context) {
    final fallback = Container(
      width: width,
      height: height,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: AppColors.panelHi,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Icon(
        item.kind == ContentKind.movie
            ? Icons.movie_outlined
            : Icons.tv_outlined,
        color: AppColors.textLo,
      ),
    );
    final backdrop = item.backdrop;
    final poster = item.poster;
    final image = preferPoster && poster != null && poster.isNotEmpty
        ? poster
        : (backdrop != null && backdrop.isNotEmpty)
        ? backdrop
        : (poster != null && poster.isNotEmpty)
        ? poster
        : null;
    if (image == null) return fallback;
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: _detailsArtwork(
        item: item,
        url: image,
        width: width,
        height: height,
        // Width only — see [imageCacheSize]. Passing both dimensions decodes
        // the bitmap pre-distorted to this box's 16:9, which matters most
        // here: when a title has no backdrop this falls back to the *poster*,
        // and squashing 2:3 into 16:9 makes the entry unrecognisable.
        decodeWidth: imageCacheSize(context, width),
        fallback: fallback,
      ),
    );
  }
}

class MediaListTile extends StatelessWidget {
  final MediaItem item;
  final bool favorite;
  final int position;
  final int total;
  final bool autofocus;
  final FocusNode? focusNode;
  final String? debugLabel;
  final VoidCallback onTap;
  final VoidCallback? onFocusTabs;

  const MediaListTile({
    super.key,
    required this.item,
    required this.favorite,
    required this.position,
    required this.total,
    required this.autofocus,
    this.focusNode,
    this.debugLabel,
    required this.onTap,
    this.onFocusTabs,
  });

  @override
  Widget build(BuildContext context) {
    return FocusableCard(
      autofocus: autofocus,
      centerOnFocus: false,
      focusNode: focusNode,
      debugLabel: debugLabel ?? 'media.item.${item.id}',
      onKeyEvent: (_, event) => _focusTabsOnLeft(event, onFocusTabs),
      semanticsLabel: [
        item.title,
        if (item.year != null) item.year!,
        tr('{position} of {total}', {'position': position, 'total': total}),
        if (favorite) tr('Favorite'),
      ].join(', '),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            _Poster(item: item, width: 58, height: 84),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if (item.year != null || _hasRating(item)) ...[
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        if (item.year != null)
                          Flexible(
                            child: Text(
                              item.year!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: AppColors.textLo,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        if (item.year != null && _hasRating(item))
                          const SizedBox(width: 10),
                        _RatingBadge(rating: item.rating),
                      ],
                    ),
                  ],
                  // Parsed once per tile build: the pattern binds the list so
                  // the emptiness test and the widget share one parse.
                  if (sourceHintLabels(item) case final hints
                      when hints.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    _SourceHints(hints: hints),
                  ],
                  if (item.description != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      item.description!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.textLo,
                        fontSize: 13,
                      ),
                    ),
                  ],
                  _MetadataAttribution.caption(item),
                ],
              ),
            ),
            if (favorite) ...[const SizedBox(width: 8), const FavoriteBadge()],
            const SizedBox(width: 8),
            Icon(
              item.kind == ContentKind.movie
                  ? Icons.play_arrow_rounded
                  : Icons.chevron_right_rounded,
              color: AppColors.accent,
            ),
          ],
        ),
      ),
    );
  }
}

class MediaGridTile extends StatelessWidget {
  final MediaItem item;
  final ContinueWatchingEntry? resumeEntry;
  final bool favorite;
  final int position;
  final int total;
  final bool autofocus;
  final FocusNode? focusNode;
  final String? debugLabel;
  final bool compact;
  final bool scrollOnFocus;
  final bool highlighted;

  /// Fixed height reserved for the text under the poster
  /// ([mediaTileTextBudget]) — the same value the grid's `childAspectRatio`
  /// was computed from, so the `Expanded` poster above it lands on
  /// [MediaGridMetrics.posterAspectRatio] in *every* cell instead of varying
  /// with how much text each item happens to carry.
  final double textBudget;

  final VoidCallback? onTap;
  final VoidCallback? onFocusTabs;

  const MediaGridTile({
    super.key,
    required this.item,
    this.resumeEntry,
    required this.favorite,
    required this.position,
    required this.total,
    required this.autofocus,
    this.focusNode,
    this.debugLabel,
    this.compact = false,
    this.scrollOnFocus = true,
    this.highlighted = false,
    required this.textBudget,
    required this.onTap,
    this.onFocusTabs,
  });

  @override
  Widget build(BuildContext context) {
    final resume = resumeEntry;
    final subtitle = resume == null ? null : _continueWatchingSubtitle(resume);
    final watched =
        isTelevision && resume == null && item.extra['watched'] == true;
    final added = isTelevision && resume == null && !watched
        ? item.addedSeconds
        : null;
    final age = added == null
        ? null
        : DateTime.now().millisecondsSinceEpoch ~/ 1000 - added;
    return FocusableCard(
      autofocus: autofocus,
      highlighted: highlighted,
      selected: highlighted ? true : null,
      enabled: onTap != null,
      centerOnFocus: false,
      scrollOnFocus: scrollOnFocus,
      focusNode: focusNode,
      debugLabel:
          debugLabel ??
          (resume == null ? 'media.item.${item.id}' : 'media.continue.${item.id}'),
      onKeyEvent: (_, event) => _focusTabsOnLeft(event, onFocusTabs),
      semanticsLabel: [
        resume == null ? item.title : _continueWatchingSemantics(resume),
        if (item.year != null) item.year!,
        tr('{position} of {total}', {'position': position, 'total': total}),
        if (favorite) tr('Favorite'),
        if (onTap == null) tr('Currently playing'),
      ].join(', '),
      onTap: onTap ?? () {},
      child: Padding(
        padding: const EdgeInsets.all(MediaGridMetrics.tilePadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: SizedBox.expand(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _Poster(
                      item: item,
                      width: double.infinity,
                      height: double.infinity,
                    ),
                    if (resume != null)
                      const Center(
                        child: CircleAvatar(
                          radius: 18,
                          backgroundColor: Colors.black54,
                          child: Icon(
                            Icons.play_arrow_rounded,
                            color: Colors.white,
                            size: 22,
                          ),
                        ),
                      ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: IgnorePointer(
                        child: Container(
                          height: 58,
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Colors.transparent,
                                AppColors.ink.withValues(alpha: 0.8),
                              ],
                            ),
                          ),
                          alignment: Alignment.bottomLeft,
                          padding: const EdgeInsets.all(8),
                          child: _MetadataAttribution.caption(
                            item,
                            posterOnly: true,
                            fallback: isTelevision
                                ? const SizedBox.shrink()
                                : Text(
                                    item.kind == ContentKind.movie
                                        ? tr('MOVIE')
                                        : tr('SERIES'),
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 9,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 1.3,
                                    ),
                                  ),
                          ),
                        ),
                      ),
                    ),
                    if (_hasRating(item))
                      Positioned(
                        top: 6,
                        left: 6,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.ink.withValues(alpha: 0.75),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: _RatingBadge(
                            rating: item.rating,
                            compact: true,
                          ),
                        ),
                      ),
                    if (watched ||
                        (age != null &&
                            age >= 0 &&
                            age < Duration.secondsPerDay * 7))
                      Positioned(
                        top: favorite ? 34 : 6,
                        right: 6,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: watched ? AppColors.ink : AppColors.accent,
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 3,
                            ),
                            child: watched
                                ? Tooltip(
                                    message: tr('Watched'),
                                    child: const Icon(
                                      Icons.check_rounded,
                                      size: 15,
                                    ),
                                  )
                                : Text(
                                    tr('New'),
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 10,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                          ),
                        ),
                      ),
                    if (favorite)
                      Positioned(
                        top: 6,
                        right: 6,
                        child: Container(
                          padding: const EdgeInsets.all(3),
                          decoration: BoxDecoration(
                            color: AppColors.ink.withValues(alpha: 0.75),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: const FavoriteBadge(size: 16),
                        ),
                      ),
                    if (resume != null)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: LinearProgressIndicator(
                          value: resume.position.progress,
                          minHeight: 4,
                          backgroundColor: Colors.white.withValues(alpha: 0.3),
                          color: AppColors.accent,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: MediaGridMetrics.posterTextGap),
            // Fixed-height text block. `OverflowBox` + `ClipRect` rather than a
            // bare `SizedBox`: the budget is an estimate built from font
            // metrics, and a font whose real line height runs a hair taller
            // than the estimate must clip quietly instead of throwing a
            // RenderFlex overflow across every tile in the catalogue.
            SizedBox(
              width: double.infinity,
              height: textBudget,
              child: ClipRect(
                child: OverflowBox(
                  alignment: Alignment.topLeft,
                  minHeight: 0,
                  maxHeight: double.infinity,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        resume?.displayTitle ?? item.title,
                        maxLines: subtitle == null ? 2 : 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      if (subtitle != null)
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: AppColors.textLo,
                            fontSize: 11,
                          ),
                        ),
                      if (!compact && item.year != null)
                        Text(
                          item.year!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: AppColors.textLo,
                            fontSize: 12,
                          ),
                        ),
                      if (!compact)
                        if (sourceHintLabels(item) case final hints
                            when hints.isNotEmpty) ...[
                          const SizedBox(height: 5),
                          _SourceHints(hints: hints, compact: true),
                        ],
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Renders already-parsed hint labels. It deliberately takes the parsed list
/// rather than the `MediaItem`: `sourceHintLabels` is not cheap (regexes + the
/// language alias table) and every call site already has to test the result for
/// emptiness, so parsing here too would double the cost on every tile build.
class _SourceHints extends StatelessWidget {
  final List<String> hints;
  final bool compact;

  const _SourceHints({required this.hints, this.compact = false});

  @override
  Widget build(BuildContext context) {
    if (hints.isEmpty) return const SizedBox.shrink();
    return Wrap(
      spacing: 5,
      runSpacing: 5,
      children: [
        for (final hint in hints.take(compact ? 2 : 4))
          Container(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 5 : 6,
              vertical: compact ? 2 : 3,
            ),
            decoration: BoxDecoration(
              color: AppColors.panelHi,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: AppColors.line),
            ),
            child: Text(
              hint,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: AppColors.textLo,
                fontSize: compact ? 10 : 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
      ],
    );
  }
}

/// Whether an item has a real (non-zero) score worth showing. Many items come
/// back with `rating == 0.0`, which means "unrated", not a literal zero.
bool _hasRating(MediaItem item) => (item.rating ?? 0) > 0;

/// A small `★ 8.5` rating chip, shown when an item carries a non-zero 0–10
/// score (TMDB or MDBList). Renders nothing otherwise.
class _RatingBadge extends StatelessWidget {
  final double? rating;
  final bool compact;

  const _RatingBadge({required this.rating, this.compact = false});

  @override
  Widget build(BuildContext context) {
    final value = rating;
    if (value == null || value <= 0) return const SizedBox.shrink();
    final fontSize = compact ? 11.0 : 12.0;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.star_rounded, size: fontSize + 3, color: AppColors.accent),
        const SizedBox(width: 3),
        Text(
          value.toStringAsFixed(1),
          style: TextStyle(
            color: AppColors.textHi,
            fontSize: fontSize,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
  }
}

class _MediaLoadMoreTile extends StatefulWidget {
  final bool retry;
  final MediaLibrarySnapshot? snapshot;
  final bool loading;
  final VoidCallback onPressed;
  final VoidCallback? onFocusTabs;

  const _MediaLoadMoreTile({
    this.retry = false,
    required this.snapshot,
    required this.loading,
    required this.onPressed,
    this.onFocusTabs,
  });

  @override
  State<_MediaLoadMoreTile> createState() => _MediaLoadMoreTileState();
}

class _MediaLoadMoreTileState extends State<_MediaLoadMoreTile> {
  // Stateful purely to own this node: a plain `FilledButton` focus node
  // carries no route key, so the root Back ladder read `''` from it and fell
  // through to the exit prompt instead of climbing to the tabs.
  late final FocusNode _focusNode = RoutedFocusNode('media.loadMore');

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = widget.snapshot;
    final loading = widget.loading;
    final canLoad = snapshot?.hasMore == true;
    final nextPage = snapshot == null ? null : snapshot.loadedPages + 1;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, event) => _focusTabsOnLeft(event, widget.onFocusTabs),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Center(
          child: FilledButton.icon(
            focusNode: _focusNode,
            onPressed: canLoad && !loading ? widget.onPressed : null,
            icon: loading
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.expand_more_rounded),
            label: Text(
              loading
                  ? tr('Loading')
                  : widget.retry
                  ? tr('Retry')
                  : canLoad
                  ? nextPage == null
                        ? tr('Load more')
                        : tr('Load page {page}', {'page': nextPage})
                  : tr('All loaded'),
            ),
          ),
        ),
      ),
    );
  }
}

class _MediaLoadMoreCard extends StatelessWidget {
  final bool retry;
  final MediaLibrarySnapshot? snapshot;
  final bool loading;
  final VoidCallback onPressed;
  final bool scrollOnFocus;
  final VoidCallback? onFocusTabs;

  const _MediaLoadMoreCard({
    this.retry = false,
    required this.snapshot,
    required this.loading,
    required this.onPressed,
    this.scrollOnFocus = true,
    this.onFocusTabs,
  });

  @override
  Widget build(BuildContext context) {
    final canLoad = snapshot?.hasMore == true;
    final nextPage = snapshot == null ? null : snapshot!.loadedPages + 1;
    return FocusableCard(
      autofocus: false,
      scrollOnFocus: scrollOnFocus,
      onKeyEvent: (_, event) => _focusTabsOnLeft(event, onFocusTabs),
      // Without an explicit label this minted the route key `FocusableCard`,
      // which is non-empty and not `media.`-prefixed — so the root Back ladder
      // matched neither its `media.` rung nor its empty-label recovery, and
      // Back from the end of the grid dropped straight to the exit prompt.
      debugLabel: 'media.loadMore',
      onTap: canLoad && !loading ? onPressed : () {},
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (loading)
              const SizedBox.square(
                dimension: 28,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              Icon(
                canLoad ? Icons.expand_more_rounded : Icons.check_rounded,
                color: canLoad ? AppColors.accent : AppColors.textLo,
                size: 32,
              ),
            const SizedBox(height: 8),
            Text(
              loading
                  ? tr('Loading')
                  : retry
                  ? tr('Retry')
                  : canLoad
                  ? nextPage == null
                        ? tr('Load more')
                        : tr('Load page {page}', {'page': nextPage})
                  : tr('All loaded'),
              style: const TextStyle(color: AppColors.textLo),
            ),
          ],
        ),
      ),
    );
  }
}

class _Poster extends StatelessWidget {
  final MediaItem item;
  final double width;
  final double height;

  const _Poster({
    required this.item,
    required this.width,
    required this.height,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final renderedWidth = width.isFinite && width > 0
            ? width
            : constraints.maxWidth;
        final renderedHeight = height.isFinite && height > 0
            ? height
            : constraints.maxHeight;
        final fallback = Container(
          width: renderedWidth,
          height: renderedHeight,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: AppColors.panelHi,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(
            item.kind == ContentKind.movie
                ? Icons.movie_outlined
                : Icons.tv_outlined,
            color: AppColors.textLo,
          ),
        );
        final backdrop = item.backdrop;
        final poster = item.poster?.isNotEmpty == true ? item.poster : backdrop;
        if (poster == null || poster.isEmpty) return fallback;
        // Sliding the TV sidebar must not change the decoded poster's cache key.
        final target = imageCacheSize(
          context,
          isTelevision && !width.isFinite ? kMediaPosterTargetWidth : renderedWidth,
        );
        final decodeWidth = isLowRamDevice ? math.min(224, target) : target;
        final upgraded = _detailsArtworkUrl(item, poster, decodeWidth);
        Widget load(String source) => CachedNetworkImage(
            imageUrl: source,
            fadeInDuration: isTelevision ? Duration.zero : const Duration(milliseconds: 500),
            fadeOutDuration: isTelevision ? Duration.zero : const Duration(milliseconds: 1000),
            width: renderedWidth,
            height: renderedHeight,
            fit: BoxFit.cover,
            // Width only — see [imageCacheSize]. Decoding to both dimensions
            // selects `ResizeImagePolicy.exact`, which is `BoxFit.fill` at
            // decode time and leaves the `BoxFit.cover` below nothing to crop.
            // The tile's box aspect is fixed now (see
            // [MediaGridMetrics.childAspectRatio]), so the stretch would be
            // uniform rather than per-tile — still wrong, just less obviously.
            memCacheWidth: decodeWidth,
            errorWidget: (_, url, error) {
              logImageFailure(error, url);
              if (source == upgraded && upgraded != poster) return load(poster);
              final original = item.extra['providerPoster'];
              if (source == poster && original is String && original.isNotEmpty &&
                  original != poster && original != upgraded) {
                return load(original);
              }
              if (backdrop != null && backdrop.isNotEmpty &&
                  source != backdrop && backdrop != upgraded && backdrop != poster) {
                return load(backdrop);
              }
              return fallback;
            },
            placeholder: (_, _) => fallback,
          );
        return ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: load(upgraded),
        );
      },
    );
  }
}

class MediaDetailsSheet extends StatefulWidget {
  final LibraryRepository repo;
  final SupporterAccess? supporterAccess;
  final MediaItem item;
  final bool favorite;
  final Future<bool> Function() onToggleFavorite;
  final VoidCallback? onPlay;
  final Future<int?> Function(List<MediaItem>)? onDownload;
  final Future<int?> Function(List<MediaItem>)? onDownloadSeason;
  final VoidCallback? onOpenDownloads;
  final VodDownload? Function()? currentDownload;
  final ValueChanged<MediaItem>? onChanged;
  final Future<({MediaItem item, Future<MediaItem> Function() enrich})>
      Function()? loadProviderDetails;
  final Future<({PlaybackPosition? resume, bool favorite})> Function()?
      loadSavedState;

  /// Plays one episode picked from the series browser. Routed back through the
  /// screen's own play path (rather than pushing a player here) so the
  /// "Continue watching" rail reloads on return, exactly like a movie does.
  final ValueChanged<MediaItem>? onPlayEpisode;
  final ValueChanged<MediaItem>? onPlayEpisodeFromStart;

  const MediaDetailsSheet({
    super.key,
    required this.repo,
    this.supporterAccess,
    required this.item,
    required this.favorite,
    required this.onToggleFavorite,
    required this.onPlay,
    this.onDownload,
    this.onDownloadSeason,
    this.onOpenDownloads,
    this.currentDownload,
    this.onChanged,
    this.loadProviderDetails,
    this.loadSavedState,
    this.onPlayEpisode,
    this.onPlayEpisodeFromStart,
    this.resume,
    this.onPlayFromStart,
  });

  /// Saved resume point for this item, if any — turns the Play button into
  /// a Supporter resume action and surfaces [onPlayFromStart] beside it.
  final PlaybackPosition? resume;
  final VoidCallback? onPlayFromStart;

  static bool usesCinematicDialog(BuildContext context) {
    if (isTelevision) return false;
    final window = MediaQuery.sizeOf(context);
    return window.width >= 1150 &&
        window.height >= 640 &&
        window.aspectRatio >= 1.55 &&
        MediaQuery.textScalerOf(context).scale(14) <= 19;
  }

  @override
  State<MediaDetailsSheet> createState() => _MediaDetailsSheetState();
}

class M3uSeriesBackfillBanner extends StatefulWidget {
  const M3uSeriesBackfillBanner({
    super.key,
    required this.repo,
    required this.onRetryCompleted,
    this.compact = false,
  });

  final LibraryRepository repo;
  final VoidCallback onRetryCompleted;
  final bool compact;

  @override
  State<M3uSeriesBackfillBanner> createState() => _M3uSeriesBackfillBannerState();
}

class _M3uSeriesBackfillBannerState extends State<M3uSeriesBackfillBanner> {
  final _retryFocus = RoutedFocusNode('media.m3u.backfill.retry');
  bool _retrying = false;

  Future<void> _retry() async {
    if (_retrying) return;
    final repo = widget.repo;
    setState(() => _retrying = true);
    try {
      final complete = await repo.backfillM3uSeriesCache(retry: true);
      if (complete && mounted && identical(widget.repo, repo) && _retryFocus.hasFocus) {
        widget.onRetryCompleted();
      }
    } catch (_) {
      // The repository publishes failures using the same banner.
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  @override
  void dispose() {
    _retryFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<M3uSeriesBackfillStatus?>(
      valueListenable: widget.repo.m3uSeriesBackfill,
      builder: (context, status, _) {
        final loading = status == M3uSeriesBackfillStatus.loading;
        final failed = status == M3uSeriesBackfillStatus.failed;
        if (!loading && !failed && !_retrying) return const SizedBox.shrink();
        if (widget.compact && !failed && !_retrying) {
          return HomeRefreshBadge(tr('Loading episodes from the playlist…'));
        }
        if (widget.compact) {
          return Tooltip(
            message: tr('Could not fill in episodes. Saved content is still available.'),
            child: OutlinedButton.icon(
              key: const ValueKey('media.m3u.backfill.retry'),
              focusNode: _retryFocus,
              onPressed: _retry,
              icon: const Icon(Icons.refresh, size: 16),
              label: Text(
                tr('Retry episode download'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          );
        }
        return Semantics(
          liveRegion: true,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                if (loading) ...[
                  const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Text(
                    loading
                        ? tr('Loading episodes from the playlist…')
                        : tr('Could not fill in episodes. Saved content is still available.'),
                    style: const TextStyle(color: AppColors.textLo),
                  ),
                ),
                if (failed || _retrying)
                  OutlinedButton(
                    key: const ValueKey('media.m3u.backfill.retry'),
                    focusNode: _retryFocus,
                    onPressed: _retry,
                    child: Text(tr('Retry episode download')),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _MediaDetailsSheetState extends State<MediaDetailsSheet> {
  late MediaItem _item = widget.item;
  late bool _favorite = widget.favorite;
  bool _changingFavorite = false;
  late PlaybackPosition? _resume = widget.resume;
  bool _loadingSavedState = false;
  bool _loadingProviderDetails = false;
  bool _providerDetailsFailed = false;
  late Future<ExternalMetadata?> _metadataFuture = _loadMetadata();
  late Future<MediaLibrarySnapshot>? _seasonsFuture = _loadSeasonsIfNeeded();
  final _seasonPage = ValueNotifier<MediaLibrarySnapshot?>(null);
  final Map<String, Future<MediaLibrarySnapshot>> _episodeFutures = {};
  bool _refreshingMetadata = false;
  StreamSubscription<MediaItem>? _detailsProgress;
  bool _openingTrailer = false;
  final _scrollController = ScrollController();
  final _playFocusNode = RoutedFocusNode('media.details.play');
  final _downloadFocusNode = RoutedFocusNode('media.details.download');
  final _downloadMessenger = GlobalKey<ScaffoldMessengerState>();
  bool _preparingDownload = false;
  final _browseEpisodesFocusNode = RoutedFocusNode('media.details.episodes');
  final _fromStartFocusNode = RoutedFocusNode('media.details.fromStart');
  final _trailerFocusNode = RoutedFocusNode('media.details.trailer');
  final _favoriteFocusNode = RoutedFocusNode('media.details.favorite');
  final _closeFocusNode = RoutedFocusNode('media.details.close');
  final _focusPolicy = ReadingOrderTraversalPolicy(
    requestFocusCallback: (node, {alignment, alignmentPolicy, duration, curve}) {
      final target = node.context;
      // These rows also reveal direct focus requests from accessibility tools.
      if (target == null ||
          target.findAncestorStateOfType<_MediaInformationEntryState>() != null) {
        node.requestFocus();
        return;
      }
      FocusTraversalPolicy.defaultTraversalRequestFocusCallback(
        node,
        alignment: alignment,
        alignmentPolicy: alignmentPolicy,
        duration: appMotion(target, const Duration(milliseconds: 180)),
        curve: Curves.easeOutCubic,
      );
    },
  );
  final _episodesKey = GlobalKey();
  SeriesWatchProgress? _seriesProgress;
  bool _seriesHistoryReady = false;
  MediaItem? _seriesContinuation;
  bool _seriesComplete = false;
  bool _preparingContinuation = false;
  int _seriesProgressLoad = 0;
  StreamSubscription<void>? _seriesPlaybackChanged;
  StreamSubscription<void>? _seriesPlaybackReplaced;

  @override
  void initState() {
    super.initState();
    if (widget.loadProviderDetails != null) {
      _loadingProviderDetails = true;
      unawaited(_loadProviderDetails());
    }
    if (widget.loadSavedState != null) {
      _loadingSavedState = true;
      unawaited(_loadSavedState());
    }
    if (_item.kind == ContentKind.series) {
      widget.repo.m3uSeriesBackfill.addListener(_onM3uBackfillChanged);
      widget.repo.backfillM3uSeriesCache().ignore();
      unawaited(_loadSeriesProgress(prepareNext: true));
    }
  }

  void _onM3uBackfillChanged() {
    final complete = widget.repo.m3uSeriesBackfill.value ==
        M3uSeriesBackfillStatus.complete;
    setState(() {
      if (complete) {
        _episodeFutures.clear();
        _seasonPage.value = null;
        _seasonsFuture = _loadSeasonsIfNeeded();
      }
    });
    if (complete) unawaited(_loadSeriesProgress(prepareNext: true));
  }

  Future<void> _loadSavedState() async {
    try {
      final saved = await widget.loadSavedState!();
      if (!mounted) return;
      _resume = saved.resume;
      _favorite = saved.favorite;
    } catch (_) {
      // The catalog item can still be played if its saved state is unavailable.
    } finally {
      if (mounted) setState(() => _loadingSavedState = false);
    }
  }

  Future<void> _loadProviderDetails() async {
    try {
      final details = await widget.loadProviderDetails!();
      if (!mounted ||
          details.item.id != widget.item.id ||
          details.item.kind != widget.item.kind) {
        return;
      }
      setState(() {
        _loadingProviderDetails = false;
        _refreshingMetadata = true;
        _item = details.item;
        _metadataFuture = _loadMetadata();
      });
      widget.onChanged?.call(_item);
      await _enrichDetails(details.enrich);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingProviderDetails = false;
        _providerDetailsFailed = true;
        _refreshingMetadata = false;
      });
    }
  }

  Future<void> _enrichDetails(Future<MediaItem> Function() enrich) async {
    final initial = _item;
    _detailsProgress = widget.repo.detailsProgress.listen((item) {
      if (!mounted || item.id != _item.id || item.kind != _item.kind) return;
      setState(() => _item = item);
    });
    try {
      final item = await enrich();
      if (!mounted ||
          identical(item, initial) ||
          item.id != widget.item.id ||
          item.kind != widget.item.kind) {
        return;
      }
      setState(() {
        _item = item;
        _metadataFuture = _loadMetadata();
      });
      widget.onChanged?.call(item);
    } catch (_) {
      // Optional enrichment must leave the provider's details usable.
    } finally {
      _detailsProgress?.cancel();
      _detailsProgress = null;
      if (mounted) setState(() => _refreshingMetadata = false);
    }
  }

  Future<void> _loadSeriesProgress({bool prepareNext = false}) async {
    final load = ++_seriesProgressLoad;
    try {
      await _seasonsFuture;
      if (!mounted || load != _seriesProgressLoad) return;
      final db = widget.repo.db;
      _seriesPlaybackChanged ??= db.playbackPositionsChanged.listen(
        (_) => unawaited(_loadSeriesProgress(prepareNext: true)),
      );
      _seriesPlaybackReplaced ??= db.playbackPositionsReplaced.listen(
        (_) => unawaited(_loadSeriesProgress(prepareNext: true)),
      );
      final sourceId = widget.repo.source.id;
      final episodes = await db.readCachedSeriesEpisodes(
        sourceId, _item.id, onlyIfStarted: true,
      );
      final positions = await db.readEpisodePlaybackPositions(
        sourceId,
        episodes.map((episode) => episode.id).toList(),
      );
      final progress = SeriesWatchProgress.fromEpisodes(episodes, positions);
      if (progress.latestEpisode == null) {
        if (!mounted || load != _seriesProgressLoad) return;
        if (!_seriesHistoryReady || _seriesProgress?.latestEpisode != null) {
          if (_browseEpisodesFocusNode.hasFocus || _fromStartFocusNode.hasFocus) {
            _playFocusNode.requestFocus();
          }
          setState(() {
            _seriesHistoryReady = true;
            _seriesProgress = progress;
            _seriesContinuation = null;
            _seriesComplete = false;
          });
        }
        return;
      }
      final seasons = orderPlaybackEpisodes(
        await db.readMediaItems(
          sourceId,
          ContentKind.season,
          parentId: _item.id,
        ),
      );
      final seasonSync = await db.mediaSyncState(
        sourceId,
        ContentKind.season,
        parentId: _item.id,
      );
      var complete =
          seasonSync != null &&
          seasonSync.loadedPages >= seasonSync.totalPages &&
          episodes.isNotEmpty;
      final completeSeasons = <String>{};
      for (final season in seasons) {
        final sync = await db.mediaSyncState(
          sourceId,
          ContentKind.episode,
          parentId: season.id,
        );
        if (sync != null && sync.loadedPages >= sync.totalPages) {
          completeSeasons.add(season.id);
        } else {
          complete = false;
        }
      }
      var continuation = progress.nextEpisode;
      final latest = progress.latestEpisode;
      // A cached later season must not jump over an unloaded season/page.
      if (latest != null &&
          continuation != null &&
          continuation.parentId != latest.parentId) {
        final from = seasons.indexWhere((s) => s.id == latest.parentId);
        final to = seasons.indexWhere((s) => s.id == continuation!.parentId);
        if (from < 0 ||
            to <= from ||
            seasons
                .sublist(from, to)
                .any((s) => !completeSeasons.contains(s.id))) {
          continuation = null;
        }
      }
      if (!mounted || load != _seriesProgressLoad) return;
      if ((continuation == null && _browseEpisodesFocusNode.hasFocus) ||
          (_fromStartFocusNode.hasFocus &&
              !_hasResume(progress.positions[continuation?.id]))) {
        _playFocusNode.requestFocus();
      }
      final seriesComplete =
          complete && progress.watchedCount == episodes.length;
      final needsPreparation =
          prepareNext &&
          latest != null &&
          continuation == null &&
          !seriesComplete;
      setState(() {
        if (!needsPreparation) _seriesHistoryReady = true;
        _seriesProgress = progress;
        _seriesContinuation = continuation;
        _seriesComplete = seriesComplete;
      });
      if (needsPreparation && !_preparingContinuation) {
        unawaited(
          _prepareSeriesContinuation(progress, seasons).whenComplete(() {
            if (mounted && !_seriesHistoryReady && load == _seriesProgressLoad) {
              setState(() => _seriesHistoryReady = true);
            }
          }),
        );
      }
    } catch (_) {
      // History must never block the existing season browser or playback.
      if (mounted && load == _seriesProgressLoad && !_seriesHistoryReady) {
        setState(() => _seriesHistoryReady = true);
      }
    }
  }

  Future<void> _prepareSeriesContinuation(
    SeriesWatchProgress progress,
    List<MediaItem> seasons,
  ) async {
    if (_preparingContinuation || !mounted) return;
    final latest = progress.latestEpisode;
    final index = seasons.indexWhere((s) => s.id == latest?.parentId);
    if (index < 0) return;
    _preparingContinuation = true;
    try {
      // Prepare only the watched season and its immediate successor. Further
      // provider pages still load on request.
      _clearInheritedLoadToken();
      final page = await widget.repo.loadMedia(
        ContentKind.episode,
        parent: seasons[index],
        enrichChildren: false,
      );
      final current = SeriesWatchProgress.fromEpisodes(
        page.items,
        progress.positions,
      );
      if (mounted &&
          current.nextEpisode == null &&
          !page.hasMore &&
          index + 1 < seasons.length) {
        _clearInheritedLoadToken();
        await widget.repo.loadMedia(
          ContentKind.episode,
          parent: seasons[index + 1],
          enrichChildren: false,
        );
      }
      if (mounted) await _loadSeriesProgress();
    } catch (_) {
      // The cached summary and View episodes remain usable offline.
    } finally {
      _preparingContinuation = false;
    }
  }

  FocusNode? _selectedSeasonFocusNode;

  bool _focusSelectedSeason() {
    final node = _selectedSeasonFocusNode;
    if (node == null || node.context == null || !node.canRequestFocus) {
      return false;
    }
    node.requestFocus();
    _revealControl(node, true);
    return true;
  }

  void _showEpisodes() {
    if (_focusSelectedSeason()) return;
    // Loading, empty and error states have no season focus target. Reveal
    // their section without moving focus to a control outside the viewport.
    final section = _episodesKey.currentContext;
    if (section != null) {
      Scrollable.ensureVisible(
        section,
        duration: appMotion(context, const Duration(milliseconds: 180)),
        curve: Curves.easeOutCubic,
      );
    }
    _closeFocusNode.requestFocus();
  }

  void _revealControl(FocusNode node, bool focused) {
    if (!focused) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = node.context;
      if (!mounted || !node.hasFocus || target == null) return;
      final render = target.findRenderObject();
      final viewport = render == null
          ? null
          : RenderAbstractViewport.maybeOf(render);
      if (render != null && viewport != null && _scrollController.hasClients) {
        final offset = _scrollController.offset;
        if (offset >= viewport.getOffsetToReveal(render, 1).offset &&
            offset <= viewport.getOffsetToReveal(render, 0).offset) {
          return;
        }
      }
      Scrollable.ensureVisible(
        target,
        alignment: 0.5,
        duration: appMotion(context, const Duration(milliseconds: 180)),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  void dispose() {
    if (_item.kind == ContentKind.series) {
      widget.repo.m3uSeriesBackfill.removeListener(_onM3uBackfillChanged);
    }
    _seriesPlaybackChanged?.cancel();
    _seriesPlaybackReplaced?.cancel();
    _detailsProgress?.cancel();
    _scrollController.dispose();
    _playFocusNode.dispose();
    _downloadFocusNode.dispose();
    _seasonPage.dispose();
    _browseEpisodesFocusNode.dispose();
    _fromStartFocusNode.dispose();
    _trailerFocusNode.dispose();
    _favoriteFocusNode.dispose();
    _closeFocusNode.dispose();
    super.dispose();
  }

  /// Clears the repository's cancellation token for the drill-down about to
  /// run, in the synchronous prologue the field's contract requires.
  ///
  /// These loads are the sheet's own, and they are the only `loadMedia` callers
  /// that are not a [MediaTabController]. Every controller path sets
  /// `repo.loadToken` immediately before its own call; the sheet set nothing,
  /// so it inherited whatever was left on the shared repository — and it *is*
  /// shared: the movie and series controllers are built over one
  /// [LibraryRepository] and each cancels only its own token, while
  /// `MediaTabController.dispose` cancels one outright. So a season or episode
  /// fetch could begin already-cancelled, through no act of its own, and
  /// quietly decline to cache its result: a drill-down that re-hit the provider
  /// on every open.
  ///
  /// Null rather than a token of its own, deliberately. A token would only earn
  /// its keep if something could supersede these loads, and nothing can — they
  /// write to their own `(kind, parentId)` cache key, which no other caller
  /// touches, so there is no staler writer to lose a race to.
  void _clearInheritedLoadToken() => widget.repo.loadToken = null;

  Future<MediaLibrarySnapshot>? _loadSeasonsIfNeeded() {
    if (_item.kind != ContentKind.series) return null;
    _clearInheritedLoadToken();
    return widget.repo.loadMedia(ContentKind.season, parent: _item);
  }

  Future<MediaLibrarySnapshot> _episodes(MediaItem season) =>
      _episodeFutures.putIfAbsent(season.id, () {
        _clearInheritedLoadToken();
        final future = widget.repo.loadMedia(ContentKind.episode, parent: season);
        unawaited(future.then<void>(
          (_) {},
          onError: (Object _, StackTrace _) {
            if (identical(_episodeFutures[season.id], future)) {
              _episodeFutures.remove(season.id);
            }
          },
        ));
        return future;
      });

  bool get _hasMetadataProvider => widget.repo.metadataProviders.any(
    (provider) =>
        !provider.ratingsOnly && _supportsVisualMetadata(provider.provider),
  );

  bool get _hasManualMetadataProvider => widget.repo.metadataProviders.any(
    (provider) =>
        !provider.ratingsOnly &&
        provider.provider != WikimediaClient.providerName &&
        _supportsVisualMetadata(provider.provider),
  );

  bool get _hasWikimediaMetadata {
    final metadata = _item.extra['metadata'];
    return metadata is Map && metadata[WikimediaClient.providerName] is Map;
  }

  bool _supportsVisualMetadata(String provider) => switch (provider) {
    'tvmaze' => _item.kind == ContentKind.series,
    WikimediaClient.providerName =>
      _item.kind == ContentKind.movie || _item.kind == ContentKind.series,
    _ => true,
  };

  Future<ExternalMetadata?> _loadMetadata() async {
    ExternalMetadata? latest;
    for (final provider in widget.repo.metadataProviders) {
      if (provider.ratingsOnly || !_supportsVisualMetadata(provider.provider)) {
        continue;
      }
      if (provider.provider == WikimediaClient.providerName &&
          !_hasWikimediaMetadata) {
        continue;
      }
      final metadata = await widget.repo.cachedExternalMetadata(
        _item,
        provider.provider,
      );
      if (metadata != null &&
          (latest == null || metadata.refreshedAt.isAfter(latest.refreshedAt))) {
        latest = metadata;
      }
    }
    return latest;
  }

  Future<void> _refreshMetadata() async {
    if (_loadingProviderDetails ||
        _refreshingMetadata ||
        !_hasManualMetadataProvider) {
      return;
    }
    setState(() => _refreshingMetadata = true);
    try {
      final base = _hasWikimediaMetadata ? widget.item : _item;
      final metadata = await widget.repo.refreshExternalMetadata(base);
      if (!mounted) return;
      setState(() {
        if (metadata != null) {
          _item = widget.repo.mergeExternalMetadata(base, metadata);
          widget.onChanged?.call(_item);
        }
        _metadataFuture = metadata == null
            ? _loadMetadata()
            : Future.value(metadata);
        _refreshingMetadata = false;
      });
      if (metadata == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('No matching metadata found.'))),
        );
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _refreshingMetadata = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            tr('Metadata refresh failed: {error}', {'error': error}),
          ),
        ),
      );
    }
  }

  void _play(MediaItem item) {
    // Keep the series browser beneath the player so Back restores its expanded
    // season, scroll position and focused episode. The screen's play path still
    // resolves playback and reloads "Continue watching" on return.
    widget.onPlayEpisode?.call(item);
  }

  Future<void> _download(MediaItem target, [MediaLibrarySnapshot? page]) async {
    if (_preparingDownload) return;
    _preparingDownload = true;
    final messenger = _downloadMessenger.currentState!;
    String? message;
    var inLibrary = false;
    try {
      final allowed = await requireSupporter(
        context,
        SupporterFeature.vodDownloads,
        access: widget.supporterAccess,
      );
      if (!mounted || !allowed) return;
      messenger
        ..removeCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(tr('Preparing download…')), persist: true),
        );
      var items = [target];
      if (target.kind == ContentKind.episode && page != null) {
        items.addAll(page.items.where(
          (item) => item.id != target.id && alternateEpisode(target, item),
        ));
      }
      if (target.kind == ContentKind.season) {
        var snapshot = page!;
        while (snapshot.hasMore) {
          _clearInheritedLoadToken();
          final next = await widget.repo.loadMoreMediaFromSnapshot(
            snapshot,
            parent: target,
          );
          if (!mounted) return;
          if (next.loadedPages <= snapshot.loadedPages ||
              next.totalPages < snapshot.totalPages) {
            throw StateError('Incomplete season');
          }
          snapshot = next;
        }
        if (snapshot.items.isEmpty ||
            snapshot.items.any(
              (episode) =>
                  episode.kind != ContentKind.episode ||
                  episode.parentId != target.id,
            )) {
          throw StateError('Invalid season');
        }
        items = orderPlaybackEpisodes(
          {for (final episode in snapshot.items) episode.id: episode}.values,
        );
      }
      final handler = target.kind == ContentKind.season
          ? widget.onDownloadSeason ?? widget.onDownload!
          : widget.onDownload!;
      final count = await handler(items);
      if (count != null) {
        inLibrary = true;
        message = count == 0
            ? tr('Already in downloads')
            : tr('Added to downloads: {count}', {'count': count});
      }
    } catch (_) {
      message = tr('Could not add to downloads.');
    } finally {
      _preparingDownload = false;
      if (mounted) {
        messenger.removeCurrentSnackBar();
        if (message != null) {
          messenger.showSnackBar(
            SnackBar(
              persist: false,
              behavior: SnackBarBehavior.floating,
              width: math.min(490, MediaQuery.sizeOf(context).width * .88),
              backgroundColor: AppColors.panelHi,
              content: Row(
                children: [
                  if (inLibrary) ...[
                    const Icon(
                      Icons.download_outlined,
                      color: AppColors.accent,
                    ),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: Text(
                      message,
                      style: const TextStyle(color: AppColors.textHi),
                    ),
                  ),
                ],
              ),
              action: inLibrary && widget.onOpenDownloads != null
                  ? SnackBarAction(
                      label: tr('Show downloads'),
                      textColor: AppColors.accent,
                      onPressed: widget.onOpenDownloads!,
                    )
                  : null,
            ),
          );
        }
      }
    }
  }

  Future<void> _openTrailer() async {
    if (_openingTrailer) return;
    _openingTrailer = true;
    try {
      if (await launchUrl(
        mediaTrailerUri(_item),
        mode: LaunchMode.externalApplication,
      )) {
        return;
      }
    } catch (_) {
      // Some devices have no app that can open web links. Keep the details
      // open and report the same failure without exposing provider URLs.
    } finally {
      _openingTrailer = false;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(tr('Could not open the trailer or YouTube.'))),
    );
  }

  @override
  Widget build(BuildContext context) {
    final window = MediaQuery.sizeOf(context);
    final referencePanel =
        isTelevision || MediaDetailsSheet.usesCinematicDialog(context);
    final fullScreen =
        isTelevision ||
        (!referencePanel && window.width < kMediaSheetTwoColumnMinWidth);
    final short = window.height <= 600;
    final body = LayoutBuilder(
      builder: (context, constraints) {
        final seasonsFuture = _seasonsFuture;
        final info = MediaInfo.fromItem(_item, playbackDuration: _resume?.duration);
        final inset = isTelevision
            ? constraints.maxWidth * 0.045
            : referencePanel
            ? 25.0
            : (constraints.maxWidth < 680 ? 20.0 : 28.0);
        return Stack(
          children: [
            SingleChildScrollView(
              key: const ValueKey('media.details.scroll'),
              controller: _scrollController,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Focus(
                    canRequestFocus: false,
                    onKeyEvent: (header, event) {
                      if (event is KeyDownEvent &&
                          event.logicalKey == LogicalKeyboardKey.arrowDown &&
                          (_playFocusNode.hasFocus ||
                              _downloadFocusNode.hasFocus ||
                              _browseEpisodesFocusNode.hasFocus ||
                              _fromStartFocusNode.hasFocus ||
                              _trailerFocusNode.hasFocus ||
                              _favoriteFocusNode.hasFocus)) {
                        // Larger text can push actions onto another line.
                        if (isTelevision && _selectedSeasonFocusNode != null) {
                          final current =
                              FocusManager.instance.primaryFocus!.rect;
                          if (header.traversalDescendants.any(
                            (node) => node.rect.top > current.bottom,
                          )) {
                            return KeyEventResult.ignored;
                          }
                        }
                        if (_focusSelectedSeason()) {
                          return KeyEventResult.handled;
                        }
                      }
                      return KeyEventResult.ignored;
                    },
                    child: _cinematicHeader(
                      context,
                      info,
                      constraints.maxWidth,
                      short,
                      referencePanel,
                    ),
                  ),
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      inset,
                      referencePanel ? 4 : 14,
                      inset,
                      referencePanel ? 12 : 24,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (seasonsFuture != null) ...[
                          if (!referencePanel) ...[
                            Text(
                              tr('Episodes'),
                              key: _episodesKey,
                              style: Theme.of(context).textTheme.titleLarge
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(height: 6),
                          ],
                          M3uSeriesBackfillBanner(
                            repo: widget.repo,
                            onRetryCompleted: _playFocusNode.requestFocus,
                          ),
                          _SeriesBrowser(
                            key: referencePanel ? _episodesKey : null,
                            referencePanel: referencePanel,
                            repo: widget.repo,
                            seasons: seasonsFuture,
                            onSeasonsChanged: (page) =>
                                _seasonPage.value = page,
                            historyReady: _seriesHistoryReady,
                            preferredEpisode:
                                _seriesContinuation ??
                                _seriesProgress?.latestEpisode,
                            episodesFor: _episodes,
                            artworkFallback: _item,
                            onPlayEpisode: _play,
                            onDownload: widget.onDownload == null
                                ? null
                                : _download,
                            onEpisodesChanged: (episodeIds) {
                              final progress = _seriesProgress;
                              if (episodeIds == null
                                  ? progress?.latestEpisode != null
                                  : episodeIds.any(
                                      (id) => progress?.positions.containsKey(id) != true,
                                    )) {
                                unawaited(
                                  _loadSeriesProgress(prepareNext: true),
                                );
                              }
                            },
                            onSelectedSeasonFocusNode: (node) =>
                                _selectedSeasonFocusNode = node,
                            onExitAfterLastSeason: () {
                              if (mounted) {
                                final moved = FocusScope.of(context)
                                    .focusInDirection(TraversalDirection.down);
                                if (!moved) _closeFocusNode.requestFocus();
                              }
                            },
                          ),
                          SizedBox(height: referencePanel ? 8 : 20),
                        ],
                        if (seasonsFuture != null &&
                            !referencePanel &&
                            _item.description?.isNotEmpty == true) ...[
                          _MediaInformationEntry(
                            key: const ValueKey('media.details.synopsis'),
                            routeKey: 'media.details.synopsis',
                            child: Text(_item.description!),
                          ),
                          const SizedBox(height: 16),
                        ],
                        _MediaInformation(
                          info: info,
                          referencePanel: referencePanel,
                          series: seasonsFuture != null,
                        ),
                        if ((!isTelevision ? sourceHintLabels(_item) : null)
                            case final hints? when hints.isNotEmpty) ...[
                          _SourceHints(hints: hints),
                          const SizedBox(height: 14),
                        ],
                        if (providerSourceTitle(_item)
                            case final sourceTitle?) ...[
                          Text(
                            tr('Source title: {title}', {'title': sourceTitle}),
                            style: const TextStyle(
                              color: AppColors.textLo,
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 14),
                        ],
                        _MetadataStatus(
                          metadata: _metadataFuture,
                          referencePanel: referencePanel,
                          configured: _hasMetadataProvider,
                          refreshing: _loadingProviderDetails || _refreshingMetadata,
                          onRefresh: _hasManualMetadataProvider
                              ? _refreshMetadata
                              : null,
                        ),
                        _MetadataAttribution(item: _item),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Positioned(
              top: referencePanel ? 10 : 14,
              right: referencePanel ? 12 : 14,
              child: IconButton(
                key: const ValueKey('media.details.close'),
                iconSize: referencePanel ? 19 : 24,
                tooltip: tr('Close details'),
                focusNode: _closeFocusNode,
                autofocus: widget.onPlay == null && _seasonsFuture == null,
                onPressed: () => Navigator.of(context).maybePop(),
                style: ButtonStyle(
                  backgroundColor: const WidgetStatePropertyAll(AppColors.ink),
                  foregroundColor: const WidgetStatePropertyAll(Colors.white),
                  side: WidgetStateProperty.resolveWith(
                    (states) => BorderSide(
                      color: states.contains(WidgetState.focused)
                          ? Colors.white
                          : AppColors.line,
                      width: states.contains(WidgetState.focused) ? 2 : 1,
                    ),
                  ),
                  shape: const WidgetStatePropertyAll(CircleBorder()),
                ),
                icon: const Icon(Icons.close_rounded),
              ),
            ),
          ],
        );
      },
    );
    final content = FocusTraversalGroup(
      policy: _focusPolicy,
      child: widget.onDownload == null
          ? body
          : ScaffoldMessenger(
              key: _downloadMessenger,
              child: Scaffold(
                backgroundColor: Colors.transparent,
                // Scaffold's drawer action would swallow Escape in the dialog.
                body: Actions(
                  actions: {
                    DismissIntent: Actions.find<DismissIntent>(context),
                  },
                  child: body,
                ),
              ),
            ),
    );
    if (fullScreen) {
      return Material(
        key: const ValueKey('media.details.fullscreen'),
        color: AppColors.ink,
        child: SafeArea(child: content),
      );
    }
    final inset = referencePanel
        ? EdgeInsets.symmetric(
            horizontal: window.width * 0.026,
            vertical: window.height * 0.02,
          )
        : EdgeInsets.symmetric(
            horizontal: window.width < 1000 ? 24 : 48,
            vertical: short ? 16 : 32,
          );
    final panelWidth = referencePanel
        ? window.width - inset.horizontal
        : 1100.0;
    final panelHeight = math.min(900.0, window.height - inset.vertical);
    return Dialog(
      key: const ValueKey('media.details.dialog'),
      backgroundColor: AppColors.ink,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      insetPadding: inset,
      constraints: BoxConstraints(maxWidth: panelWidth, maxHeight: 900),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: AppColors.line),
      ),
      child: SizedBox(
        key: const ValueKey('media.details.panel'),
        width: panelWidth,
        height: panelHeight,
        child: content,
      ),
    );
  }

  Widget _cinematicHeader(
    BuildContext context,
    MediaInfo info,
    double width,
    bool short,
    bool referencePanel,
  ) {
    final compact = width < 680;
    final series = _item.kind == ContentKind.series;
    final tv = isTelevision;
    final unit = (width / 100).clamp(9.0, 17.0);
    final inset = tv
        ? width * 0.045
        : referencePanel
        ? 25.0
        : (compact ? 22.0 : 32.0);
    final buttonSize = Size(
      64,
      tv ? math.max(38, unit * (series ? 3.74 : 4.25)) : 34,
    );
    final buttonText = tv
        ? TextStyle(
            fontSize: math.max(14, unit * (series ? 1.37 : 1.43)),
            fontWeight: FontWeight.w700,
          )
        : null;
    final buttonShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(tv ? unit * 0.95 : 7),
    );
    final primaryStyle = referencePanel
        ? FilledButton.styleFrom(
            minimumSize: buttonSize,
            textStyle: buttonText,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            backgroundColor: AppColors.accent,
            foregroundColor: AppColors.ink,
            shape: buttonShape,
          ).copyWith(
            side: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.focused)
                  ? const BorderSide(color: Colors.white, width: 2)
                  : BorderSide.none,
            ),
          )
        : null;
    final actionStyle = referencePanel
        ? OutlinedButton.styleFrom(
            minimumSize: buttonSize,
            textStyle: buttonText,
            backgroundColor: tv ? const Color(0x13FFFFFF) : null,
            padding: const EdgeInsets.symmetric(horizontal: 13),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            shape: buttonShape,
          )
        : null;
    final hasBackdrop = _item.backdrop?.isNotEmpty == true;
    final art = hasBackdrop
        ? _item.backdrop
        : _item.poster?.isNotEmpty == true
        ? _item.poster
        : null;
    final duration = _mediaDurationLabel(info.durationSeconds);
    final posterHero = referencePanel && !hasBackdrop && art != null;
    final continuation = _seriesContinuation;
    final continuing = continuation != null && widget.onPlayEpisode != null;
    final continuationPosition = _seriesProgress?.positions[continuation?.id];
    final resumingEpisode = continuing && _hasResume(continuationPosition);
    final resume = _resume;
    final endTime = tv && _item.kind == ContentKind.movie
        ? _mediaEndTime(context, info.durationSeconds, resume: resume)
        : null;
    final badges = tv ? _mediaBadges(_item) : const <String>[];
    final seriesProgress = <Widget>[
      if (_seriesProgress case final progress?
          when progress.latestEpisode != null) ...[
        SizedBox(height: referencePanel ? 4 : 14),
        Container(
          key: const ValueKey('media.details.seriesProgress'),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: AppColors.ink.withValues(alpha: 0.66),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 16,
            runSpacing: 4,
            children: [
              Text(
                tr('Watched episodes: {count}', {
                  'count': progress.watchedCount,
                }),
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              Text(
                tr('Last watched: {episode}', {
                  'episode': _episodeSemanticsLabel(progress.latestEpisode!),
                }),
                style: const TextStyle(color: AppColors.textLo, fontSize: 13),
              ),
              if (_seriesComplete) ...[
                Text(
                  tr('All available episodes watched'),
                  style: const TextStyle(color: AppColors.accent, fontSize: 13),
                ),
              ] else if (continuation != null) ...[
                Text(
                  _hasResume(progress.latestPosition)
                      ? _episodePlaybackLabel(progress.latestPosition!)
                      : tr('Next episode: {episode}', {
                          'episode': _episodeSemanticsLabel(continuation),
                        }),
                  style: const TextStyle(color: AppColors.accent, fontSize: 13),
                ),
              ],
            ],
          ),
        ),
      ],
    ];
    final fromStart = resumingEpisode && widget.onPlayEpisodeFromStart != null
        ? () => widget.onPlayEpisodeFromStart!(continuation)
        : _hasResume(resume)
        ? widget.onPlayFromStart
        : null;
    final fallback = DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: [Color(0xFF462A36), AppColors.panel, AppColors.ink],
        ),
      ),
      child: Align(
        alignment: const Alignment(0.65, -0.15),
        child: Icon(
          _item.kind == ContentKind.series
              ? Icons.video_library_outlined
              : Icons.movie_outlined,
          size: compact ? 140 : 200,
          color: AppColors.textHi.withValues(alpha: 0.06),
        ),
      ),
    );
    final artwork = art == null
        ? fallback
        : _detailsArtwork(
            item: _item,
            url: art,
            alignment: posterHero
                ? const Alignment(0, -0.55)
                : Alignment.centerRight,
            decodeWidth: imageCacheSize(
              context,
              posterHero ? width * 0.54 : width,
            ).clamp(1, tv ? (posterHero ? 780 : 1280) : 8192),
            fallback: fallback,
          );
    return Stack(
      children: [
        Positioned.fill(
          left: posterHero ? width * 0.46 : 0,
          child: posterHero && !tv
              ? ShaderMask(
                  blendMode: BlendMode.dstIn,
                  shaderCallback: (bounds) => const LinearGradient(
                    colors: [Colors.transparent, Colors.white],
                    stops: [0, 0.42],
                  ).createShader(bounds),
                  child: artwork,
                )
              : artwork,
        ),
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: tv
                  ? const LinearGradient(
                      colors: [AppColors.ink, AppColors.ink, Color(0x180B0D12)],
                      stops: [0, 0.46, 0.78],
                    )
                  : LinearGradient(
                      colors: [
                        AppColors.ink.withValues(alpha: 0.85),
                        AppColors.ink.withValues(
                          alpha: referencePanel ? 0.10 : 0.35,
                        ),
                      ],
                    ),
            ),
          ),
        ),
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.transparent, AppColors.ink],
                stops: tv ? const [0.5, 1] : const [0.15, 1],
              ),
            ),
          ),
        ),
        Container(
          constraints: BoxConstraints(
            minHeight: tv
                ? unit * (series ? 17 : 28.2)
                : referencePanel
                ? (series ? 160 : 246)
                : (series ? 212 : (short ? 240 : 320)),
          ),
          padding: EdgeInsets.fromLTRB(
            inset,
            tv
                ? unit * (series ? 2.35 : 3.25)
                : referencePanel
                ? 8
                : 18,
            inset,
            tv
                ? unit * (series ? 0.75 : 2.7)
                : referencePanel
                ? 7
                : (series ? 8 : 20),
          ),
          alignment: referencePanel ? Alignment.topLeft : Alignment.bottomLeft,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!tv) ...[
                Padding(
                  padding: EdgeInsets.only(
                    right: 56,
                    bottom: referencePanel ? 7 : 20,
                  ),
                  child: Text.rich(
                    TextSpan(
                      children: [
                        const TextSpan(
                          text: 'TVBro',
                          style: TextStyle(color: AppColors.accent),
                        ),
                        TextSpan(text: '  /  ${tr('Information')}'),
                      ],
                    ),
                    style: Theme.of(context).textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                Text(
                  _item.kind == ContentKind.series
                      ? tr('SERIES')
                      : _item.kind == ContentKind.episode
                      ? tr('EPISODE')
                      : tr('MOVIE'),
                  style: const TextStyle(
                    color: AppColors.accent,
                    fontSize: 11,
                    letterSpacing: 2,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                SizedBox(height: referencePanel ? 2 : 10),
              ],
              Padding(
                padding: EdgeInsets.only(right: tv ? width * 0.28 : 0),
                child: Text(
                  _item.title,
                  key: const ValueKey('media.details.title'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: tv
                        ? unit *
                              (_item.title.length > 18
                                  ? 3.25
                                  : series
                                  ? 4.08
                                  : 5.15)
                        : referencePanel
                        ? (series ? 34 : 43)
                        : series
                        ? (compact || short ? 28 : 44)
                        : (compact || short ? 28 : 54),
                    height: 1.1,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.8,
                  ),
                ),
              ),
              SizedBox(
                height: tv
                    ? unit
                    : referencePanel
                    ? 4
                    : 12,
              ),
              DefaultTextStyle.merge(
                style: tv
                    ? TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: math.max(14, unit * 1.37),
                      )
                    : null,
                child: Wrap(
                  spacing: 12,
                  runSpacing: referencePanel ? 2 : 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (tv && _hasRating(_item))
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.star_rounded,
                            color: AppColors.accent,
                            size: unit * 1.8,
                          ),
                          Text(_item.rating!.toStringAsFixed(1)),
                        ],
                      ),
                    if (_item.year?.isNotEmpty == true) Text(_item.year!),
                    if (duration != null) Text(duration),
                    if (_seasonsFuture case final seasons? when referencePanel)
                      FutureBuilder<MediaLibrarySnapshot>(
                        future: seasons,
                        builder: (context, snapshot) => ValueListenableBuilder(
                          valueListenable: _seasonPage,
                          builder: (context, page, _) {
                            final current = page ?? snapshot.data;
                            if (current == null) return const SizedBox.shrink();
                            return Text(
                              tr('Seasons: {count}', {
                                'count':
                                    '${current.items.length}${current.hasMore ? '+' : ''}',
                              }),
                            );
                          },
                        ),
                      ),
                    if (!tv && _hasRating(_item))
                      _RatingBadge(rating: _item.rating),
                    if (tv && info.genres.isNotEmpty)
                      Text(
                        info.genres.take(3).join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    for (var i = 0; i < badges.length; i += 4)
                      _SourceHints(hints: badges.sublist(i)),
                  ],
                ),
              ),
              if (_item.description case final synopsis?
                  when synopsis.isNotEmpty)
                Padding(
                  padding: EdgeInsets.only(top: referencePanel ? 5 : 10),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: tv
                          ? width * 0.53
                          : referencePanel
                          ? width * 0.57
                          : 640,
                    ),
                    child: series && !referencePanel
                        ? ExcludeSemantics(
                            child: Text(
                              synopsis,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: AppColors.textLo,
                                height: 1.4,
                              ),
                            ),
                          )
                        : _MediaInformationEntry(
                            key: const ValueKey('media.details.synopsis'),
                            routeKey: 'media.details.synopsis',
                            padding: referencePanel ? EdgeInsets.zero : null,
                            previewLines: referencePanel
                                ? (series ? 1 : 2)
                                : null,
                            child: Text(
                              synopsis,
                              style: TextStyle(
                                color: const Color(0xFFCED2DA),
                                fontSize: tv
                                    ? math.max(14, unit * 1.53)
                                    : referencePanel
                                    ? 13
                                    : 15,
                                height: 1.35,
                              ),
                            ),
                          ),
                  ),
                ),
              if (tv) ...seriesProgress,
              if (endTime != null)
                Padding(
                  padding: EdgeInsets.only(top: unit),
                  child: Wrap(
                    spacing: unit,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (_hasResume(resume) &&
                          resume!.duration > Duration.zero) ...[
                        SizedBox(
                          width: unit * 13,
                          child: LinearProgressIndicator(
                            value: resume.progress,
                            color: AppColors.accent,
                            backgroundColor: AppColors.panelHi,
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                        if (_remainingLabel(resume) case final left?)
                          Text(left),
                      ],
                      Text(
                        endTime,
                        style: const TextStyle(color: AppColors.textLo),
                      ),
                    ],
                  ),
                ),
              SizedBox(
                height: tv
                    ? unit * (series ? 1 : 1.75)
                    : referencePanel
                    ? 8
                    : (series ? 14 : 20),
              ),
              Wrap(
                spacing: 12,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (widget.onPlay != null || _seasonsFuture != null)
                    FilledButton.icon(
                      key: const ValueKey('media.details.play'),
                      focusNode: _playFocusNode,
                      style: tv && widget.onDownload != null
                          ? _downloadStyle(actionStyle)
                          : primaryStyle,
                      autofocus: true,
                      onFocusChange: (value) =>
                          _revealControl(_playFocusNode, value),
                      onPressed: continuing
                          ? () => _play(continuation)
                          : widget.onPlay ?? _showEpisodes,
                      icon: Icon(
                        widget.onPlay == null && !continuing
                            ? Icons.video_library_outlined
                            : Icons.play_arrow_rounded,
                      ),
                      label: Text(
                        resumingEpisode
                            ? _supporterResumeLabel(
                                tr('Resume {episode}', {
                                  'episode': _episodeNumberLabel(continuation),
                                }),
                              )
                            : continuing
                            ? tr('Play {episode}', {
                                'episode': _episodeNumberLabel(continuation),
                              })
                            : widget.onPlay == null
                            ? tr('View episodes')
                            : _hasResume(resume)
                            ? _episodePlaybackLabel(resume!)
                            : tr('Play'),
                      ),
                    ),
                  if (fromStart != null)
                    OutlinedButton.icon(
                      focusNode: _fromStartFocusNode,
                      style: actionStyle,
                      onFocusChange: (value) =>
                          _revealControl(_fromStartFocusNode, value),
                      onPressed: fromStart,
                      icon: const Icon(Icons.replay_rounded),
                      label: Text(tr('Watch from beginning')),
                    ),
                  if (continuing)
                    OutlinedButton.icon(
                      key: const ValueKey('media.details.episodes'),
                      focusNode: _browseEpisodesFocusNode,
                      style: actionStyle,
                      onFocusChange: (value) =>
                          _revealControl(_browseEpisodesFocusNode, value),
                      onPressed: _showEpisodes,
                      icon: const Icon(Icons.video_library_outlined),
                      label: Text(tr('View episodes')),
                    ),
                  if (widget.onDownload != null &&
                      (_item.kind == ContentKind.movie ||
                          _item.kind == ContentKind.episode))
                    OutlinedButton.icon(
                      key: const ValueKey('media.details.download'),
                      focusNode: _downloadFocusNode,
                      style: _downloadStyle(actionStyle),
                      onFocusChange: (value) =>
                          _revealControl(_downloadFocusNode, value),
                      onPressed: () => _download(_item),
                      icon: const Icon(Icons.download_outlined),
                      label: ListenableBuilder(
                        listenable: VodDownloads.instance,
                        builder: (context, _) {
                          final job = widget.currentDownload?.call();
                          if (job == null) return Text(tr('Download'));
                          final percent = job.percent;
                          return Text(
                            job.status == VodStatus.downloading &&
                                    percent != null
                                ? '${job.statusLabel} $percent%'
                                : job.statusLabel,
                          );
                        },
                      ),
                    ),
                  if (_item.kind == ContentKind.movie ||
                      _item.kind == ContentKind.series)
                    OutlinedButton.icon(
                      key: const ValueKey('media.details.trailer'),
                      focusNode: _trailerFocusNode,
                      style: actionStyle,
                      onFocusChange: (value) =>
                          _revealControl(_trailerFocusNode, value),
                      onPressed: _openTrailer,
                      icon: const Icon(Icons.ondemand_video_outlined),
                      label: Text(
                        referencePanel
                            ? tr('Trailer')
                            : mediaTrailerLink(_item) != null
                            ? tr('Watch trailer')
                            : tr('Find trailer on YouTube'),
                      ),
                    ),
                  OutlinedButton.icon(
                    key: const ValueKey('media.details.favorite'),
                    focusNode: _favoriteFocusNode,
                    style: actionStyle,
                    onFocusChange: (value) =>
                        _revealControl(_favoriteFocusNode, value),
                    onPressed: _loadingSavedState ? null : () async {
                      if (_changingFavorite) return;
                      _changingFavorite = true;
                      try {
                        final favorite = await widget.onToggleFavorite();
                        if (mounted) setState(() => _favorite = favorite);
                      } finally {
                        _changingFavorite = false;
                      }
                    },
                    icon: Icon(
                      _favorite
                          ? Icons.star_rounded
                          : Icons.star_outline_rounded,
                      color: _favorite ? AppColors.accent : null,
                    ),
                    label: Text(
                      _favorite
                          ? tr('In favorites')
                          : tr(
                              referencePanel ? 'Favorites' : 'Add to favorites',
                            ),
                    ),
                  ),
                  if (_loadingProviderDetails || _providerDetailsFailed)
                    Semantics(
                      liveRegion: true,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_loadingProviderDetails) ...[
                            const SizedBox.square(
                              dimension: 13,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            const SizedBox(width: 8),
                          ],
                          Flexible(
                            child: Text(
                              _loadingProviderDetails
                                  ? tr('Loading provider details…')
                                  : tr('Could not load provider details.'),
                              style: const TextStyle(
                                color: AppColors.textLo,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
              if (!tv) ...seriesProgress,
            ],
          ),
        ),
      ],
    );
  }
}

ButtonStyle _downloadStyle([ButtonStyle? base]) =>
    (base ?? const ButtonStyle()).copyWith(
      backgroundColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.focused)
            ? AppColors.accent
            : base?.backgroundColor?.resolve(states),
      ),
      foregroundColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.focused)
            ? AppColors.ink
            : AppColors.textHi,
      ),
      side: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.focused)
            ? const BorderSide(color: Colors.white, width: 2)
            : const BorderSide(color: AppColors.line),
      ),
    );

class _MediaInformation extends StatelessWidget {
  final MediaInfo info;
  final bool referencePanel;
  final bool series;

  const _MediaInformation({
    required this.info,
    required this.referencePanel,
    required this.series,
  });

  @override
  Widget build(BuildContext context) {
    final duration = _mediaDurationLabel(info.durationSeconds);
    final rows = <(String, String, String)>[
      if (info.originalTitle case final title?)
        ('originalTitle', tr('Original title'), title),
      if (info.genres.isNotEmpty)
        ('genres', tr('Genres'), info.genres.join(', ')),
      if (info.directors.isNotEmpty)
        ('directors', tr('Director'), info.directors.join(', ')),
      if (info.writers.isNotEmpty)
        ('writers', tr('Screenplay'), info.writers.join(', ')),
      if (info.producers.isNotEmpty)
        ('producers', tr('Producers'), info.producers.join(', ')),
      if (info.awards.isNotEmpty)
        ('awards', tr('Awards won'), info.awards.join(' · ')),
      if (info.creators.isNotEmpty)
        ('creators', tr('Creators'), info.creators.join(', ')),
      if (info.countries.isNotEmpty)
        ('countries', tr('Country'), info.countries.join(', ')),
      if (info.releaseDate case final date?)
        ('releaseDate', tr('Release date'), date),
      if (duration != null) ('duration', tr('Duration'), duration),
    ];
    if (rows.isEmpty && info.cast.isEmpty) return const SizedBox.shrink();
    return Padding(
      key: const ValueKey('media.details.information'),
      padding: EdgeInsets.only(bottom: referencePanel ? 6 : 20),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final tv = isTelevision;
          final unit = (constraints.maxWidth / 91).clamp(9.0, 17.0);
          final wide =
              constraints.maxWidth >= (referencePanel ? 680 : 880) &&
              MediaQuery.textScalerOf(context).scale(15) <= 20;
          final heading = Theme.of(context).textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w700,
            fontSize: tv
                ? unit * 2.02
                : referencePanel
                ? 19
                : null,
          );
          final details = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(tr('More info'), style: heading),
              const SizedBox(height: 8),
              LayoutBuilder(
                builder: (context, constraints) {
                  final columns = wide ? 2 : 1;
                  final width =
                      (constraints.maxWidth - (columns - 1) * 8) / columns;
                  return Wrap(
                    spacing: 8,
                    runSpacing: tv ? unit * 0.65 : 4,
                    children: [
                      for (final (id, label, value) in rows)
                        SizedBox(
                          width: width,
                          child: _MediaInformationEntry(
                            key: ValueKey('media.details.info.$id'),
                            routeKey: 'media.details.info.$id',
                            padding: referencePanel
                                ? const EdgeInsets.symmetric(
                                    vertical: 4,
                                    horizontal: 2,
                                  )
                                : null,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  label,
                                  style: TextStyle(
                                    color: AppColors.textLo,
                                    fontSize: tv
                                        ? math.max(13, unit * 1.23)
                                        : 13,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  value,
                                  style: TextStyle(
                                    color: AppColors.textHi,
                                    fontSize: tv
                                        ? math.max(15, unit * 1.44)
                                        : 15,
                                    fontWeight: tv ? FontWeight.w600 : null,
                                    height: 1.4,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ],
          );
          if (tv) {
            final cast = _tvCast(context, heading, unit);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Divider(color: AppColors.line, height: 2 * unit),
                if (!series &&
                    wide &&
                    rows.isNotEmpty &&
                    info.cast.isNotEmpty &&
                    info.cast.length <= 3)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(flex: 137, child: details),
                      SizedBox(width: unit * 3.1),
                      Expanded(flex: 100, child: cast),
                    ],
                  )
                else ...[
                  if (info.cast.isNotEmpty) cast,
                  if (rows.isNotEmpty) details,
                ],
              ],
            );
          }
          if (info.cast.isEmpty) return details;
          final cast = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(tr('Cast'), style: heading),
              const SizedBox(height: 8),
              LayoutBuilder(
                builder: (context, constraints) {
                  final columns = math.max(
                    1,
                    (constraints.maxWidth / 260).floor(),
                  );
                  final width =
                      (constraints.maxWidth - (columns - 1) * 10) / columns;
                  return Wrap(
                    spacing: 10,
                    runSpacing: 4,
                    children: [
                      for (var index = 0; index < info.cast.length; index++)
                        SizedBox(
                          width: width,
                          child: _MediaInformationEntry(
                            key: ValueKey('media.details.cast.$index'),
                            routeKey: 'media.details.cast.$index',
                            padding: referencePanel ? EdgeInsets.zero : null,
                            child: Row(
                              children: [
                                _castPhoto(context, info.cast[index]),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        info.cast[index].name,
                                        style: const TextStyle(
                                          color: AppColors.textHi,
                                          fontSize: 14,
                                          fontWeight: FontWeight.w600,
                                          height: 1.3,
                                        ),
                                      ),
                                      if (info.cast[index].role
                                          case final role?) ...[
                                        const SizedBox(height: 3),
                                        Text(
                                          role,
                                          style: const TextStyle(
                                            color: AppColors.textLo,
                                            fontSize: 12,
                                            height: 1.3,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ],
          );
          if (rows.isEmpty) return cast;
          if (!wide) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [details, const SizedBox(height: 14), cast],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 3, child: details),
              const SizedBox(width: 24),
              Expanded(flex: 2, child: cast),
            ],
          );
        },
      ),
    );
  }

  Widget _tvCast(BuildContext context, TextStyle? heading, double unit) {
    final scaler = MediaQuery.textScalerOf(context);
    final diameter = unit * 7.32;
    final name = math.max(14.0, unit * 1.32);
    final role = math.max(12.0, unit * 1.19);
    final extent = math.max(unit * 12.5, scaler.scale(name) * 8);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(tr('Cast'), style: heading),
        const SizedBox(height: 8),
        SizedBox(
          height:
              diameter + 30 + 2.6 * (scaler.scale(name) + scaler.scale(role)),
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            itemExtent: extent,
            itemCount: info.cast.length,
            scrollCacheExtent: ScrollCacheExtent.pixels(extent * 2),
            itemBuilder: (context, index) {
              final member = info.cast[index];
              return _MediaInformationEntry(
                key: ValueKey('media.details.cast.$index'),
                routeKey: 'media.details.cast.$index',
                padding: const EdgeInsets.all(4),
                child: Column(
                  children: [
                    _castPhoto(context, member, diameter: diameter),
                    const SizedBox(height: 6),
                    Text(
                      member.name,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: name,
                        fontWeight: FontWeight.w600,
                        height: 1.25,
                      ),
                    ),
                    if (member.role case final character?)
                      Text(
                        character,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: role,
                          color: AppColors.textLo,
                          height: 1.25,
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _castPhoto(
    BuildContext context,
    MediaCastMember member, {
    double? diameter,
  }) {
    final fallback = ColoredBox(
      color: AppColors.panelHi,
      child: Center(
        child: diameter == null
            ? const Icon(Icons.person_outline_rounded, color: AppColors.textLo)
            : FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  member.name
                      .split(' ')
                      .take(2)
                      .map((part) => part.characters.first)
                      .join(),
                  style: TextStyle(
                    color: AppColors.textLo,
                    fontSize: diameter * 0.28,
                  ),
                ),
              ),
      ),
    );
    final photos = [?member.photoUrl, ...member.photoFallbackUrls];
    Widget portrait(int index) {
      if (index >= photos.length) return fallback;
      final url = photos[index];
      return CachedNetworkImage(
        key: ValueKey(url),
        imageUrl: url,
        fit: BoxFit.cover,
        memCacheWidth: imageCacheSize(context, 48),
        placeholder: (_, _) => fallback,
        errorWidget: (_, url, error) {
          logImageFailure(error, url);
          return portrait(index + 1);
        },
      );
    }

    return ExcludeSemantics(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(diameter ?? AppRadius.control),
        child: SizedBox(
          width: diameter ?? 48,
          height: diameter ?? 64,
          child: portrait(0),
        ),
      ),
    );
  }
}

/// Each information row and actor can be revealed and read with a remote.
class _MediaInformationEntry extends StatefulWidget {
  final String routeKey;
  final Widget child;
  final EdgeInsets? padding;
  final int? previewLines;

  const _MediaInformationEntry({
    super.key,
    required this.routeKey,
    required this.child,
    this.padding,
    this.previewLines,
  });

  @override
  State<_MediaInformationEntry> createState() => _MediaInformationEntryState();
}

class _MediaInformationEntryState extends State<_MediaInformationEntry> {
  late final _focusNode = RoutedFocusNode(widget.routeKey);
  bool _focused = false;
  bool _expanded = false;

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  void _focusChanged(bool focused) {
    setState(() {
      _focused = focused;
      if (!focused) _expanded = false;
    });
    if (focused) _revealAfterLayout();
  }

  void _togglePreview() {
    _focusNode.requestFocus();
    setState(() => _expanded = !_expanded);
    _revealAfterLayout();
  }

  void _revealAfterLayout() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_focusNode.hasFocus) return;
      if (_expanded &&
          context.size!.height > Scrollable.of(context).position.viewportDimension) {
        Scrollable.ensureVisible(context);
      } else {
        _revealDetailsRow(context);
      }
    });
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      if (event is KeyDownEvent) _togglePreview();
      return KeyEventResult.handled;
    }
    final down = key == LogicalKeyboardKey.arrowDown;
    if (!_expanded || (!down && key != LogicalKeyboardKey.arrowUp)) {
      return KeyEventResult.ignored;
    }
    final object = context.findRenderObject()!;
    final viewport = RenderAbstractViewport.of(object);
    final position = Scrollable.of(context).position;
    final edge = viewport.getOffsetToReveal(object, down ? 1 : 0).offset;
    final remaining = edge - position.pixels;
    if (down ? remaining <= 0.5 : remaining >= -0.5) {
      return KeyEventResult.ignored;
    }
    final page = position.viewportDimension * 0.85;
    position.jumpTo(position.pixels + remaining.clamp(-page, page));
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: _focusNode,
    onFocusChange: _focusChanged,
    onKeyEvent: widget.previewLines == null ? null : _onKey,
    child: Container(
      margin: const EdgeInsets.only(bottom: 4),
      padding: widget.padding ?? const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: _focused ? AppColors.panelHi : Colors.transparent,
        borderRadius: BorderRadius.circular(AppRadius.control),
        border: Border.all(
          color: _focused ? AppColors.accent : Colors.transparent,
          width: 2,
        ),
      ),
      child: widget.previewLines == null
          ? widget.child
          : GestureDetector(
              onTap: _togglePreview,
              child: DefaultTextStyle.merge(
                maxLines: _expanded ? null : widget.previewLines,
                overflow: _expanded ? TextOverflow.clip : TextOverflow.ellipsis,
                child: widget.child,
              ),
            ),
    ),
  );
}

void _revealDetailsRow(BuildContext context) {
  final object = context.findRenderObject();
  final viewport = object == null ? null : RenderAbstractViewport.maybeOf(object);
  final scrollable = Scrollable.maybeOf(context);
  if (object == null || viewport == null || scrollable == null) return;
  if (scrollable.position.axis == Axis.horizontal) {
    // The actor and its row can be hidden on different axes.
    Scrollable.ensureVisible(
      context,
      alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
    );
    Scrollable.ensureVisible(
      context,
      alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
    );
    return;
  }
  final leading = viewport.getOffsetToReveal(object, 0).offset;
  final trailing = viewport.getOffsetToReveal(object, 1).offset;
  final offset = scrollable.position.pixels;
  if (offset >= trailing - 0.5 && offset <= leading + 0.5) return;
  Scrollable.ensureVisible(
    context,
    alignmentPolicy: offset < trailing
        ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
        : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
    duration: appMotion(context, const Duration(milliseconds: 180)),
    curve: Curves.easeOutCubic,
  );
}

class _MetadataAttribution extends StatelessWidget {
  const _MetadataAttribution({required this.item});

  final MediaItem item;

  static String? _ratingCredit(Map wiki) {
    final source = wiki['rating_source'];
    if (source is! String || source.isEmpty) return null;
    return [
      source,
      if (wiki['rating_date'] case final String date) date,
    ].join(' · ');
  }

  // The full linked credits are available by opening this tile's details.
  static Widget caption(
    MediaItem item, {
    bool posterOnly = false,
    bool reserveSpace = false,
    Widget fallback = const SizedBox.shrink(),
  }) {
    final metadata = item.extra['metadata'];
    final wiki = metadata is Map
        ? metadata[WikimediaClient.providerName]
        : null;
    final parts = [
      if (wiki is Map) ...[
        if (wiki['commons_url'] is String) ...[
          'Commons',
          if (wiki['commons_artist'] case final String artist) artist,
          if (wiki['commons_license'] case final String license) license,
        ],
        if (!posterOnly && wiki['wikipedia_url'] is String)
          'Wikipedia CC BY-SA 4.0',
        ?_ratingCredit(wiki),
      ],
      if (metadata is Map && metadata['tvmaze'] is Map) 'TVmaze CC BY-SA 4.0',
    ];
    if (parts.isEmpty && !reserveSpace) return fallback;
    return Text(
      parts.join(' · '),
      maxLines: posterOnly ? 3 : 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: posterOnly ? 9 : 11, color: AppColors.textLo),
    );
  }

  Uri? _link(Object? value, Set<String> hosts) {
    final url = value is String ? Uri.tryParse(value) : null;
    return url?.scheme == 'https' && hosts.contains(url?.host) ? url : null;
  }

  Widget _sourceLink(Uri url, String label) => TextButton(
    onPressed: () => launchUrl(url, mode: LaunchMode.externalApplication),
    child: Text(label),
  );

  Iterable<Widget> _portraitCredits(Map wiki) sync* {
    final photos = wiki['cast_photos'];
    if (photos is! Map) return;
    final licenses = <Uri, String>{};
    for (final actor in MediaInfo.fromItem(item).cast) {
      final credit = photos[actor.name.toLowerCase()];
      if (credit is! Map ||
          credit['photo_url'] is! String ||
          (actor.photoUrl != credit['photo_url'] &&
              !actor.photoFallbackUrls.contains(credit['photo_url']))) {
        continue;
      }
      final source = _link(credit['commons_url'], const {'commons.wikimedia.org'});
      if (source == null) continue;
      final artist = credit['commons_artist'];
      final license = credit['commons_license'];
      final licenseUrl = _link(
        credit['commons_license_url'],
        const {'creativecommons.org'},
      );
      yield _sourceLink(
        source,
        [
          actor.name,
          if (artist is String) artist,
          if (licenseUrl == null && license is String) license,
        ].join(' · '),
      );
      if (licenseUrl != null && license is String) licenses[licenseUrl] = license;
    }
    for (final entry in licenses.entries) {
      yield _sourceLink(entry.key, entry.value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final metadata = item.extra['metadata'];
    if (metadata is! Map) return const SizedBox.shrink();
    final tvmaze = metadata['tvmaze'];
    final tvmazeId = tvmaze is Map ? int.tryParse('${tvmaze['id']}') : null;
    final wiki = metadata[WikimediaClient.providerName];
    final wikipedia = wiki is Map
        ? _link(wiki['wikipedia_url'], const {'pl.wikipedia.org', 'en.wikipedia.org'})
        : null;
    final commons = wiki is Map
        ? _link(wiki['commons_url'], const {'commons.wikimedia.org'})
        : null;
    final commonsLicense = wiki is Map
        ? _link(wiki['commons_license_url'], const {'creativecommons.org'})
        : null;
    return Wrap(
      spacing: 8,
      children: [
        if (tvmaze is Map) ...[
          TextButton(
            onPressed: () => launchUrl(
              Uri.parse(tvmazeId != null && tvmazeId > 0
                  ? 'https://www.tvmaze.com/${item.kind == ContentKind.episode ? 'episodes' : 'shows'}/$tvmazeId'
                  : 'https://www.tvmaze.com'),
              mode: LaunchMode.externalApplication,
            ),
            child: Text(tr('TVmaze metadata (formatting adapted)')),
          ),
          TextButton(
            onPressed: () => launchUrl(
              Uri.parse('https://creativecommons.org/licenses/by-sa/4.0/'),
              mode: LaunchMode.externalApplication,
            ),
            child: const Text('CC BY-SA 4.0'),
          ),
        ],
        if (wiki is Map && RegExp(r'^Q[1-9]\d*$').hasMatch('${wiki['id']}'))
          _sourceLink(Uri.https('www.wikidata.org', '/wiki/${wiki['id']}'), tr('Wikidata')),
        if (wiki is Map)
          if (_ratingCredit(wiki) case final credit?) Text(credit),
        if (wikipedia != null) ...[
          _sourceLink(wikipedia, tr('Wikipedia (excerpt)')),
          _sourceLink(
            Uri.https('creativecommons.org', '/licenses/by-sa/4.0/'),
            'CC BY-SA 4.0',
          ),
        ],
        if (commons != null && wiki is Map) ...[
          _sourceLink(
            commons,
            wiki['commons_artist'] is String
                ? 'Wikimedia Commons · ${wiki['commons_artist']}'
                : 'Wikimedia Commons',
          ),
          if (wiki['commons_license'] case final String license)
            if (commonsLicense != null)
              _sourceLink(commonsLicense, license)
            else
              Text(license),
        ],
        if (wiki is Map) ..._portraitCredits(wiki),
        if (metadata['tvdb'] is Map)
          TextButton(
            onPressed: () => launchUrl(
              Uri.parse('https://thetvdb.com'),
              mode: LaunchMode.externalApplication,
            ),
            child: Text(tr('Metadata provided by TheTVDB')),
          ),
      ],
    );
  }
}

class _MetadataStatus extends StatelessWidget {
  final bool referencePanel;
  final Future<ExternalMetadata?> metadata;
  final bool configured;
  final bool refreshing;
  final VoidCallback? onRefresh;

  const _MetadataStatus({
    required this.referencePanel,
    required this.metadata,
    required this.configured,
    required this.refreshing,
    required this.onRefresh,
  });

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<ExternalMetadata?>(
      future: metadata,
      builder: (context, snapshot) {
        final value = snapshot.data;
        final loading =
            configured &&
            (refreshing || snapshot.connectionState != ConnectionState.done);
        final label = !configured
            ? tr(
                'Showing IPTV provider details. Add TVDB in Settings → Metadata for more information.',
              )
            : loading
            ? tr('Loading metadata…')
            : snapshot.hasError
            ? tr(
                'Could not load additional metadata. Showing IPTV provider details.',
              )
            : value == null
            ? tr('No additional metadata. Showing IPTV provider details.')
            : '${value.provider.toUpperCase()} · ${_ago(value.refreshedAt)}';
        return Container(
          padding: referencePanel
              ? const EdgeInsets.symmetric(vertical: 5)
              : const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: referencePanel
              ? const BoxDecoration(border: Border(top: BorderSide(color: AppColors.line)))
              : BoxDecoration(
                  color: AppColors.panelHi,
                  borderRadius: BorderRadius.circular(AppRadius.control),
                  border: Border.all(color: AppColors.line),
                ),
          child: Row(
            children: [
              if (loading)
                const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                Icon(
                  snapshot.hasError
                      ? Icons.error_outline
                      : value == null || !configured
                      ? Icons.info_outline
                      : Icons.check_circle_outline,
                  color: value == null || !configured || snapshot.hasError
                      ? AppColors.textLo
                      : AppColors.accent,
                  size: 18,
                ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  style: const TextStyle(color: AppColors.textLo, fontSize: 12),
                ),
              ),
              if (isTelevision && onRefresh != null)
                Flexible(
                  child: OutlinedButton.icon(
                    onPressed: loading ? null : onRefresh,
                    icon: const Icon(Icons.refresh, size: 18),
                    label: Text(tr('Refresh metadata')),
                  ),
                )
              else if (onRefresh != null)
                IconButton(
                  tooltip: tr('Refresh metadata'),
                  visualDensity: VisualDensity.compact,
                  onPressed: loading ? null : onRefresh,
                  icon: const Icon(Icons.refresh, size: 18),
                ),
            ],
          ),
        );
      },
    );
  }

  String _ago(DateTime time) {
    final diff = DateTime.now().difference(time);
    if (diff.inMinutes < 1) return tr('just now');
    if (diff.inMinutes < 60) {
      return tr('{minutes}m ago', {'minutes': diff.inMinutes});
    }
    if (diff.inHours < 24) return tr('{hours}h ago', {'hours': diff.inHours});
    return tr('{days}d ago', {'days': diff.inDays});
  }
}

/// `S2E5, Episode Title` style concise label for an episode's D-pad focus
/// ring (`FocusableCard.semanticsLabel`) — season/episode number first so a
/// screen reader announces position before the (possibly long) title.
String _episodeSemanticsLabel(MediaItem episode) {
  final sxe = episode.seasonNumber != null && episode.episodeNumber != null
      ? tr('S{season}E{episode}', {
          'season': episode.seasonNumber!,
          'episode': episode.episodeNumber!,
        })
      : null;
  return sxe == null ? episode.title : '$sxe, ${episode.title}';
}

String _episodeNumberLabel(MediaItem episode) =>
    episode.seasonNumber != null && episode.episodeNumber != null
    ? tr('S{season}E{episode}', {
        'season': episode.seasonNumber!,
        'episode': episode.episodeNumber!,
      })
    : episode.title;

String _supporterResumeLabel(String label) => '$label · Supporter';

bool _hasResume(PlaybackPosition? position) =>
    position != null && !position.isFinished && position.position > Duration.zero;

String _episodePlaybackLabel(PlaybackPosition position) => position.isFinished
    ? tr('Watched')
    : _supporterResumeLabel(
        tr('Resume from {position}', {
          'position': playbackPositionLabel(position.position),
        }),
      );

class _SeriesBrowser extends StatefulWidget {
  final bool referencePanel;
  final LibraryRepository repo;
  final Future<MediaLibrarySnapshot> seasons;
  final ValueChanged<MediaLibrarySnapshot> onSeasonsChanged;
  final bool historyReady;
  final MediaItem? preferredEpisode;
  final Future<MediaLibrarySnapshot> Function(MediaItem season) episodesFor;
  final MediaItem artworkFallback;
  final ValueChanged<MediaItem> onPlayEpisode;
  final void Function(MediaItem, MediaLibrarySnapshot)? onDownload;
  final ValueChanged<Iterable<String>?> onEpisodesChanged;

  final ValueChanged<FocusNode> onSelectedSeasonFocusNode;
  final VoidCallback onExitAfterLastSeason;

  const _SeriesBrowser({
    super.key,
    required this.referencePanel,
    required this.repo,
    required this.seasons,
    required this.onSeasonsChanged,
    required this.historyReady,
    required this.preferredEpisode,
    required this.episodesFor,
    required this.artworkFallback,
    required this.onPlayEpisode,
    required this.onDownload,
    required this.onEpisodesChanged,
    required this.onSelectedSeasonFocusNode,
    required this.onExitAfterLastSeason,
  });

  @override
  State<_SeriesBrowser> createState() => _SeriesBrowserState();
}

class _SeriesBrowserState extends State<_SeriesBrowser> {
  String? _selectedSeason;
  bool _seasonSelectedManually = false;
  final _seasonFocusNodes = <String, FocusNode>{};
  final _pages = <String, MediaLibrarySnapshot>{};
  final _pagingTokens = <String, LoadToken>{};
  // A page with no new items also needs a manual fallback, without an error.
  final _pageFallbacks = <String, Object?>{};
  final _pageFocusNodes = <String, FocusNode>{};
  final _episodeRailKeys = <String, GlobalKey<_EpisodeRailState>>{};
  bool _focusEpisodeWhenReady = false;
  String? _seasonToReveal;
  String? _revealingSeason;
  FocusNode? _revealFocus;
  ScrollPosition? _outerPosition;

  String _pageKey(MediaItem parent) => '${parent.kind.name}:${parent.id}';

  @override
  void didUpdateWidget(covariant _SeriesBrowser oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(widget.seasons, oldWidget.seasons)) return;
    for (final token in _pagingTokens.values) {
      token.cancel();
    }
    _pagingTokens.clear();
    _pages.clear();
    _pageFallbacks.clear();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final position = Scrollable.maybeOf(context)?.position;
    if (identical(position, _outerPosition)) return;
    _outerPosition?.removeListener(_outerScrolled);
    _outerPosition = position;
    position?.addListener(_outerScrolled);
  }

  void _outerScrolled() {
    if (_outerPosition?.userScrollDirection != ScrollDirection.idle) {
      _cancelReveal();
    }
  }

  void _cancelReveal({bool stopScroll = false}) {
    _seasonToReveal = null;
    if (stopScroll && _revealingSeason != null) {
      final position = _outerPosition;
      position?.jumpTo(position.pixels);
    }
    _revealingSeason = null;
  }

  @override
  void dispose() {
    _outerPosition?.removeListener(_outerScrolled);
    for (final token in _pagingTokens.values) {
      token.cancel();
    }
    for (final node in _seasonFocusNodes.values) {
      node.dispose();
    }
    for (final node in _pageFocusNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _selectSeason(
    MediaItem season, {
    required String? selectedId,
    required bool fromRemote,
    bool toggle = true,
  }) {
    _cancelReveal(stopScroll: true);
    setState(() {
      final collapse =
          toggle &&
          selectedId == season.id &&
          (!fromRemote || _seasonSelectedManually);
      _seasonSelectedManually = true;
      _selectedSeason = collapse ? null : season.id;
      if (selectedId != null && selectedId != _selectedSeason) {
        _pagingTokens.remove('season:$selectedId')?.cancel();
      }
    });
    if (_selectedSeason == null) return;
    _seasonToReveal = season.id;
    _revealFocus = FocusManager.instance.primaryFocus;
    _focusEpisodeWhenReady = fromRemote;
    if (_episodeRailKeys[season.id]?.currentState != null) {
      _revealSeasonEpisodes(season.id);
    }
  }

  void _revealSeasonEpisodes(String id) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _seasonToReveal != id) return;
      final rail = _episodeRailKeys[id]?.currentState;
      if (rail == null || ModalRoute.of(context)?.isCurrent == false) return;
      if (_revealFocus != FocusManager.instance.primaryFocus) {
        _cancelReveal();
        return;
      }
      _seasonToReveal = null;
      if (_focusEpisodeWhenReady) rail._focusNode.requestFocus();
      _revealingSeason = id;
      unawaited(
        Scrollable.ensureVisible(
          rail.context,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
          duration: appMotion(context, const Duration(milliseconds: 180)),
          curve: Curves.easeOutCubic,
        ).whenComplete(() {
          if (mounted && _revealingSeason == id) _revealingSeason = null;
        }),
      );
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Widget _seasonTab(MediaLibrarySnapshot page, int index, String? selectedId) {
    final seasons = page.items;
    final season = seasons[index];
    final selected = selectedId == season.id;
    final number = season.seasonNumber;
    final numberLabel = number == null
        ? null
        : tr('Season {number}', {'number': number});
    final normalizedTitle = season.title.trim().toLowerCase();
    final showsNumber = numberLabel != null &&
        normalizedTitle != numberLabel.toLowerCase() &&
        normalizedTitle != 'season $number';
    final node = _seasonFocusNodes.putIfAbsent(
      season.id,
      () => RoutedFocusNode('media.season.${season.id}'),
    );
    if (selected || (selectedId == null && index == 0)) {
      widget.onSelectedSeasonFocusNode(node);
    }
    return Focus(
      canRequestFocus: false,
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
          return KeyEventResult.ignored;
        }
        final key = event.logicalKey;
        if (key == LogicalKeyboardKey.arrowLeft ||
            key == LogicalKeyboardKey.arrowRight) {
          final next = index + (key == LogicalKeyboardKey.arrowLeft ? -1 : 1);
          if (next >= 0 && next < seasons.length) {
            _focusSeason(seasons[next].id);
          }
          if (isTelevision &&
              key == LogicalKeyboardKey.arrowRight &&
              next >= seasons.length - 1 &&
              page.hasMore &&
              !_showPageControl(page, widget.artworkFallback)) {
            unawaited(_loadMore(page, widget.artworkFallback));
          }
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.arrowDown &&
            selected &&
            _episodeRailKeys[season.id]?.currentState != null) {
          _selectSeason(
            season,
            selectedId: selectedId,
            fromRemote: true,
            toggle: false,
          );
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.select ||
            key == LogicalKeyboardKey.numpadEnter ||
            key == LogicalKeyboardKey.space ||
            key == LogicalKeyboardKey.gameButtonA) {
          if (event is KeyDownEvent) {
            _selectSeason(season, selectedId: selectedId, fromRemote: true);
          }
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Semantics(
        selected: selected,
        label: widget.referencePanel && showsNumber ? season.title : null,
        child: OutlinedButton(
          key: ValueKey('media.season.${season.id}'),
          focusNode: node,
          style: ButtonStyle(
            shape: isTelevision
                ? const WidgetStatePropertyAll(StadiumBorder())
                : null,
            padding: isTelevision
                ? const WidgetStatePropertyAll(
                    EdgeInsets.symmetric(horizontal: 15, vertical: 6),
                  )
                : null,
            backgroundColor: isTelevision
                ? WidgetStatePropertyAll(
                    selected ? AppColors.textHi : AppColors.panelHi,
                  )
                : null,
            minimumSize: widget.referencePanel
                ? const WidgetStatePropertyAll(Size(54, 29))
                : null,
            tapTargetSize: widget.referencePanel
                ? MaterialTapTargetSize.shrinkWrap
                : null,
            foregroundColor: WidgetStatePropertyAll(
              selected
                  ? (isTelevision ? AppColors.ink : AppColors.textHi)
                  : AppColors.textLo,
            ),
            side: WidgetStateProperty.resolveWith(
              (states) => BorderSide(
                color: states.contains(WidgetState.focused)
                    ? (isTelevision ? AppColors.accent : AppColors.textHi)
                    : selected && !widget.referencePanel
                    ? AppColors.accent
                    : Colors.transparent,
                width: 2,
              ),
            ),
          ),
          onPressed: () =>
              _selectSeason(season, selectedId: selectedId, fromRemote: false),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                widget.referencePanel
                    ? (numberLabel ?? season.title)
                    : season.title,
              ),
              if (!widget.referencePanel && showsNumber)
                Text(numberLabel, style: const TextStyle(fontSize: 12)),
              if (widget.referencePanel && !isTelevision)
                Container(
                  width: 58,
                  height: 3,
                  margin: const EdgeInsets.only(top: 2),
                  decoration: BoxDecoration(
                    color: selected ? AppColors.accent : Colors.transparent,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  bool _showPageControl(MediaLibrarySnapshot snapshot, MediaItem parent) =>
      snapshot.hasMore &&
      (!isTelevision ||
          snapshot.items.isEmpty ||
          _pageFallbacks.containsKey(_pageKey(parent)));

  Future<void> _loadMore(
    MediaLibrarySnapshot snapshot,
    MediaItem parent,
  ) async {
    final key = _pageKey(parent);
    if (_pagingTokens.containsKey(key) ||
        (_pages[key]?.loadedPages ?? 0) > snapshot.loadedPages) {
      return;
    }
    final token = LoadToken();
    setState(() {
      if (parent.kind == ContentKind.season) {
        _seasonSelectedManually = true;
        _selectedSeason = parent.id;
      }
      _pagingTokens[key] = token;
    });
    try {
      widget.repo.loadToken = token;
      final loaded = await widget.repo.loadMoreMediaFromSnapshot(
        snapshot,
        parent: parent,
      );
      if (!mounted || !identical(_pagingTokens[key], token)) return;
      setState(() {
        _pages[key] = loaded;
        _pagingTokens.remove(key);
        if (loaded.hasMore && loaded.items.length <= snapshot.items.length) {
          _pageFallbacks[key] = null;
        } else {
          _pageFallbacks.remove(key);
        }
      });
      if (parent.kind == ContentKind.series) widget.onSeasonsChanged(loaded);
      widget.onEpisodesChanged(null);
      if (!_showPageControl(loaded, parent) &&
          _pageFocusNodes[key]?.hasFocus == true) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
          if (parent.kind == ContentKind.series) {
            if (loaded.items.isNotEmpty) {
              _focusSeason(loaded.items.last.id);
            } else {
              widget.onExitAfterLastSeason();
            }
          } else if (isTelevision && loaded.items.isNotEmpty) {
            _episodeRailKeys[parent.id]?.currentState?._focusNode
                .requestFocus();
          } else {
            _focusSeason(parent.id);
          }
        });
      }
    } catch (error) {
      if (!mounted || !identical(_pagingTokens[key], token)) return;
      setState(() {
        _pageFallbacks[key] = error;
        _pagingTokens.remove(key);
      });
    }
  }

  void _focusPage(MediaItem parent) {
    final node = _pageFocusNodes[_pageKey(parent)];
    if (node == null || node.context == null) return;
    node.requestFocus();
    Scrollable.ensureVisible(
      node.context!,
      alignment: 0.5,
      duration: appMotion(context, const Duration(milliseconds: 180)),
      curve: Curves.easeOutCubic,
    );
  }

  Widget _pageControl(
    MediaLibrarySnapshot snapshot,
    MediaItem parent, {
    required VoidCallback onUp,
    required VoidCallback onDown,
  }) {
    final key = _pageKey(parent);
    final loading = _pagingTokens.containsKey(key);
    final error = loading ? null : _pageFallbacks[key];
    final node = _pageFocusNodes.putIfAbsent(
      key,
      () => RoutedFocusNode('media.$key.loadMore'),
    );
    if (isTelevision &&
        parent.kind == ContentKind.series &&
        snapshot.items.isEmpty) {
      widget.onSelectedSeasonFocusNode(node);
    }
    return Column(
      children: [
        if (error != null)
          Text(
            tr(
              parent.kind == ContentKind.series
                  ? 'Could not load seasons: {error}'
                  : 'Could not load episodes: {error}',
              {'error': error},
            ),
            style: const TextStyle(color: AppColors.textLo),
          ),
        Focus(
          onKeyEvent: (_, event) {
            if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
              return KeyEventResult.ignored;
            }
            if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
              onUp();
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
              onDown();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: FilledButton.icon(
            key: ValueKey('media.$key.loadMore'),
            focusNode: node,
            onPressed: () => _loadMore(snapshot, parent),
            icon: loading
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.expand_more_rounded),
            label: Text(
              loading
                  ? tr('Loading')
                  : tr('Load page {page}', {'page': snapshot.loadedPages + 1}),
            ),
          ),
        ),
      ],
    );
  }

  void _focusSeason(String id) {
    if (!mounted) return;
    final node = _seasonFocusNodes[id];
    final target = node?.context;
    if (node == null || target == null || !node.canRequestFocus) return;
    node.requestFocus();
    Scrollable.ensureVisible(
      target,
      alignment: 0.5,
      duration: appMotion(context, const Duration(milliseconds: 180)),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<MediaLibrarySnapshot>(
      future: widget.seasons,
      builder: (context, snapshot) {
        final backfill = widget.repo.m3uSeriesBackfill.value;
        if (snapshot.connectionState != ConnectionState.done &&
            !snapshot.hasData) {
          if (backfill == M3uSeriesBackfillStatus.loading) {
            return const SizedBox.shrink();
          }
          return const Center(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: CircularProgressIndicator(),
            ),
          );
        }
        if (snapshot.hasError) {
          if (backfill == M3uSeriesBackfillStatus.failed ||
              backfill == M3uSeriesBackfillStatus.loading ||
              snapshot.error is LoadCancelledException) {
            return const SizedBox.shrink();
          }
          return Text(
            tr('Could not load seasons: {error}', {'error': snapshot.error!}),
            style: const TextStyle(color: AppColors.textLo),
          );
        }
        final seasonSnapshot =
            _pages[_pageKey(widget.artworkFallback)] ?? snapshot.data!;
        final seasons = seasonSnapshot.items;
        if (seasons.isEmpty) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(tr('Seasons: {count}', {'count': 0})),
              Text(
                tr('No seasons found'),
                style: const TextStyle(color: AppColors.textLo),
              ),
              if (seasonSnapshot.hasMore)
                _pageControl(
                  seasonSnapshot,
                  widget.artworkFallback,
                  onUp: widget.onExitAfterLastSeason,
                  onDown: widget.onExitAfterLastSeason,
                ),
            ],
          );
        }
        final preferredSeasonId = widget.preferredEpisode?.parentId;
        final showMore = _showPageControl(
          seasonSnapshot,
          widget.artworkFallback,
        );
        final selectedId = _seasonSelectedManually
            ? _selectedSeason
            : !widget.historyReady
            ? null
            : seasons
                  .firstWhere(
                    (season) => season.id == preferredSeasonId,
                    orElse: () => seasons.firstWhere(
                      (season) => season.seasonNumber == 1,
                      orElse: () => seasons.first,
                    ),
                  )
                  .id;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!widget.referencePanel) ...[
              Text(
                tr('Seasons: {count}', {'count': seasons.length}),
                style: const TextStyle(color: AppColors.textLo, fontSize: 12),
              ),
              const SizedBox(height: 4),
            ],
            SingleChildScrollView(
              key: const ValueKey('media.season.tabs'),
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (var i = 0; i < seasons.length; i++) ...[
                    if (i > 0) const SizedBox(width: 8),
                    _seasonTab(seasonSnapshot, i, selectedId),
                  ],
                ],
              ),
            ),
            for (final season in seasons)
              if (season.id == selectedId)
                _seasonEpisodes(
                  season,
                  backfill,
                  onExitDown: () {
                    if (showMore) {
                      _focusPage(widget.artworkFallback);
                    } else {
                      widget.onExitAfterLastSeason();
                    }
                  },
                ),
            if (showMore)
              _pageControl(
                seasonSnapshot,
                widget.artworkFallback,
                onUp: () => _focusSeason(seasons.last.id),
                onDown: widget.onExitAfterLastSeason,
              ),
          ],
        );
      },
    );
  }

  Widget _seasonEpisodes(
    MediaItem season,
    M3uSeriesBackfillStatus? backfill, {
    required VoidCallback onExitDown,
  }) {
    return Column(
      key: ValueKey('media.season.episodes.${season.id}'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (season.year case final year? when year.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(year, style: const TextStyle(color: AppColors.textLo)),
          ),
        if (season.description case final synopsis? when synopsis.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: _MediaInformationEntry(
              routeKey: 'media.season.synopsis.${season.id}',
              child: Text(synopsis),
            ),
          ),
        FutureBuilder<MediaLibrarySnapshot>(
          future: widget.episodesFor(season),
          builder: (context, episodeSnapshot) {
            if (episodeSnapshot.connectionState != ConnectionState.done &&
                !episodeSnapshot.hasData) {
              return const Padding(
                padding: EdgeInsets.all(12),
                child: LinearProgressIndicator(minHeight: 2),
              );
            }
            if (episodeSnapshot.hasError) {
              if (backfill == M3uSeriesBackfillStatus.failed ||
                  backfill == M3uSeriesBackfillStatus.loading ||
                  episodeSnapshot.error is LoadCancelledException) {
                return const SizedBox.shrink();
              }
              return Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  tr('Could not load episodes: {error}', {
                    'error': episodeSnapshot.error!,
                  }),
                  style: const TextStyle(color: AppColors.textLo),
                ),
              );
            }
            final page = _pages[_pageKey(season)] ?? episodeSnapshot.data!;
            final episodes = page.items;
            final showMore = _showPageControl(page, season);

            if (episodes.isEmpty) {
              return Align(
                alignment: Alignment.centerLeft,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(tr('Episodes: {count}', {'count': 0})),
                    Text(
                      tr('No episodes found'),
                      style: const TextStyle(color: AppColors.textLo),
                    ),
                    if (page.hasMore)
                      _pageControl(
                        page,
                        season,
                        onUp: () => _focusSeason(season.id),
                        onDown: onExitDown,
                      ),
                  ],
                ),
              );
            }
            return Column(
              children: [
                _EpisodeRail(
                  key: _episodeRailKeys.putIfAbsent(
                    season.id,
                    () => GlobalKey<_EpisodeRailState>(),
                  ),
                  referencePanel: widget.referencePanel,
                  season: season,
                  repo: widget.repo,
                  episodes: episodes,
                  onLoadMore: page.hasMore && !showMore
                      ? () => _loadMore(page, season)
                      : null,
                  preferredEpisodeId: widget.preferredEpisode?.id,
                  artworkFallback:
                      season.poster?.isNotEmpty == true ||
                          season.backdrop?.isNotEmpty == true
                      ? season
                      : widget.artworkFallback,
                  onPlayEpisode: widget.onPlayEpisode,
                  onDownload: widget.onDownload == null
                      ? null
                      : (item) => widget.onDownload!(item, page),
                  onPlaybackLoaded: widget.onEpisodesChanged,
                  onReady: () => _revealSeasonEpisodes(season.id),
                  onExitUp: () => _focusSeason(season.id),
                  onExitDown: () {
                    if (showMore) {
                      _focusPage(season);
                    } else {
                      onExitDown();
                    }
                  },
                ),
                if (showMore)
                  _pageControl(
                    page,
                    season,
                    onUp: () => _episodeRailKeys[season.id]
                        ?.currentState
                        ?._focusNode
                        .requestFocus(),
                    onDown: onExitDown,
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _EpisodeCardContent extends StatelessWidget {
  final double? posterHeight;
  final MediaItem episode;
  final MediaItem artworkFallback;
  final double imageWidth;
  final PlaybackPosition? playback;
  final bool focused;

  const _EpisodeCardContent({
    required this.episode,
    required this.artworkFallback,
    required this.imageWidth,
    this.posterHeight,
    this.playback,
    required this.focused,
  });

  @override
  Widget build(BuildContext context) {
    final hasArtwork =
        episode.poster?.isNotEmpty == true ||
        episode.backdrop?.isNotEmpty == true;
    final duration =
        episodeClockDuration(episode.extra) ?? episode.durationSeconds;
    final title = episode.episodeNumber == null
        ? episode.title
        : '${episode.episodeNumber}. ${episode.title}';
    if (posterHeight case final height?) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.control),
        child: Stack(
          children: [
            MediaThumbnail(
              item: hasArtwork ? episode : artworkFallback,
              width: imageWidth,
              height: height,
              preferPoster: hasArtwork,
            ),
            const Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.center,
                    end: Alignment.bottomCenter,
                    colors: [Colors.transparent, Color(0xE70B1015)],
                  ),
                ),
              ),
            ),
            if (focused && playback == null)
              const Center(
                child: Icon(Icons.play_arrow_rounded, color: Colors.white),
              ),
            Positioned(
              left: 10,
              right: 10,
              bottom: 9,
              child: Row(
                children: [
                  Flexible(
                    fit: isTelevision ? FlexFit.tight : FlexFit.loose,
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (duration != null && duration > 0) ...[
                    const SizedBox(width: 8),
                    Text(
                      '${isTelevision ? '' : '· '}${_mediaDurationLabel(duration)}',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: isTelevision ? 12 : null,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (playback != null)
              Positioned(
                top: 6,
                right: 7,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.black87,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 3,
                    ),
                    child: Text(
                      _episodePlaybackLabel(playback!),
                      style: TextStyle(
                        fontSize: isTelevision ? 12 : 10,
                        color: Colors.white,
                        fontWeight: isTelevision ? FontWeight.w600 : null,
                      ),
                    ),
                  ),
                ),
              ),
            if (playback case final position?)
              Positioned(
                left: 10,
                right: 10,
                bottom: 4,
                child: LinearProgressIndicator(
                  value: position.isFinished ? 1 : position.progress,
                  minHeight: 3,
                  color: AppColors.accent,
                  backgroundColor: Colors.white38,
                ),
              ),
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Stack(
          children: [
            MediaThumbnail(
              item: hasArtwork ? episode : artworkFallback,
              width: imageWidth,
              height: imageWidth * 9 / 16,
              preferPoster: hasArtwork,
            ),
            if (focused)
              const Positioned.fill(
                child: Center(
                  child: CircleAvatar(
                    backgroundColor: Colors.black54,
                    child: Icon(Icons.play_arrow_rounded, color: Colors.white),
                  ),
                ),
              ),
            if (duration != null && duration > 0)
              Positioned(
                right: 8,
                bottom: 10,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black87,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    playbackPositionLabel(Duration(seconds: duration)),
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ),
            if (playback case final position?)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: LinearProgressIndicator(
                  value: position.isFinished ? 1 : position.progress,
                  minHeight: 4,
                  color: AppColors.accent,
                  backgroundColor: Colors.black54,
                ),
              ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodyLarge
                    ?.copyWith(fontWeight: FontWeight.w600),
              ),
              if (playback case final position?) ...[
                const SizedBox(height: 6),
                Text(
                  _episodePlaybackLabel(position),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: AppColors.accent, fontSize: 12),
                ),
              ],
              if (episode.description?.isNotEmpty == true) ...[
                const SizedBox(height: 6),
                Text(
                  episode.description!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: AppColors.textLo, fontSize: 12),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// Each season has a lazy horizontal rail. The cursor's focus node
/// stays mounted while cards enter/leave the viewport and while a player route
/// covers the details, so D-pad navigation never depends on an off-screen row.
class _EpisodeRail extends StatefulWidget {
  final bool referencePanel;
  final MediaItem season;
  String get seasonId => season.id;
  final LibraryRepository repo;
  final List<MediaItem> episodes;
  final String? preferredEpisodeId;
  final MediaItem artworkFallback;
  final ValueChanged<MediaItem> onPlayEpisode;
  final ValueChanged<MediaItem>? onDownload;
  final ValueChanged<Iterable<String>> onPlaybackLoaded;
  final VoidCallback onExitUp;
  final VoidCallback onExitDown;
  final VoidCallback onReady;
  final VoidCallback? onLoadMore;

  const _EpisodeRail({
    super.key,
    required this.referencePanel,
    required this.season,
    required this.repo,
    required this.episodes,
    required this.preferredEpisodeId,
    required this.artworkFallback,
    required this.onPlayEpisode,
    required this.onDownload,
    required this.onPlaybackLoaded,
    required this.onExitUp,
    required this.onExitDown,
    required this.onReady,
    required this.onLoadMore,
  });

  @override
  State<_EpisodeRail> createState() => _EpisodeRailState();
}

class _EpisodeRailState extends State<_EpisodeRail> {
  final _scrollController = ScrollController(keepScrollOffset: false);
  late final _focusNode = RoutedFocusNode(
    'media.episode.list.${widget.seasonId}',
  );
  final _episodeDownload = RoutedFocusNode('media.episode.download');
  final _seasonDownload = RoutedFocusNode('media.season.download');
  late int _selectedIndex = math.max(0, _preferredEpisodeIndex);
  int get _preferredEpisodeIndex => widget.preferredEpisodeId == null
      ? -1
      : widget.episodes.indexWhere(
          (episode) => episode.id == widget.preferredEpisodeId,
        );
  static const _spacing = 12.0;
  double _itemExtent = 0;
  double _textHeight = 0;
  bool _coveredByRoute = false;
  bool _cursorMoved = false;
  Map<String, PlaybackPosition> _playback = const {};
  List<MediaItem>? _readEpisodes;
  StreamSubscription<void>? _playbackChanged;
  StreamSubscription<void>? _playbackReplaced;
  int _playbackLoad = 0;

  @override
  void initState() {
    super.initState();
    _playbackChanged = widget.repo.db.playbackPositionsChanged.listen(
      (_) => _loadPlayback(),
    );
    _playbackReplaced = widget.repo.db.playbackPositionsReplaced.listen(
      (_) => _loadPlayback(),
    );
    unawaited(_loadPlayback());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onReady();
    });
  }

  Future<void> _loadPlayback({bool append = false}) async {
    final load = ++_playbackLoad;
    final previous = _readEpisodes;
    final episodes = widget.episodes;
    var start = 0;
    if (!append) {
      _readEpisodes = null;
    } else if (previous != null && previous.length < episodes.length) {
      // Repeated provider IDs can reorder the list instead of extending it.
      while (start < previous.length &&
          previous[start].id == episodes[start].id) {
        start++;
      }
      if (start != previous.length) start = 0;
    }
    try {
      final positions = await widget.repo.db.readEpisodePlaybackPositions(
        widget.repo.source.id,
        episodes.skip(start).map((episode) => episode.id).toList(),
      );
      if (!mounted || load != _playbackLoad) return;
      setState(() {
        _readEpisodes = episodes;
        _playback = start == 0 ? positions : {..._playback, ...positions};
      });
      widget.onPlaybackLoaded(positions.keys);
    } catch (_) {
      // A failed history read must not prevent browsing or playing episodes.
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final inherited = DefaultTextStyle.of(context).style;
    final scaler = MediaQuery.textScalerOf(context);
    double lineHeight(TextStyle style) {
      final painter = TextPainter(
        text: TextSpan(text: 'Ag', style: inherited.merge(style)),
        textDirection: Directionality.of(context),
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      final height = painter.height;
      painter.dispose();
      return height;
    }

    final titleHeight = lineHeight(
      Theme.of(context).textTheme.bodyLarge ?? const TextStyle(fontSize: 16),
    );
    final descriptionHeight = lineHeight(const TextStyle(fontSize: 12));
    // Reserve two title and description lines even when the text is shorter.
    _textHeight =
        kFocusableCardVerticalPadding * 2 +
        kFocusableCardBorderWidth * 2 +
        24 +
        titleHeight * 2 +
        descriptionHeight * 3 +
        6;
  }

  @override
  void didUpdateWidget(_EpisodeRail oldWidget) {
    super.didUpdateWidget(oldWidget);
    final episodesChanged = !identical(oldWidget.episodes, widget.episodes);
    if (episodesChanged) unawaited(_loadPlayback(append: true));
    final preferenceChanged =
        oldWidget.preferredEpisodeId != widget.preferredEpisodeId;
    if (!episodesChanged && !preferenceChanged) return;
    final preferred = _cursorMoved ? -1 : _preferredEpisodeIndex;
    if (preferred >= 0 &&
        (preferenceChanged ||
            !oldWidget.episodes.any(
              (item) => item.id == widget.preferredEpisodeId,
            ))) {
      _selectedIndex = preferred;
    } else {
      _selectedIndex = _selectedIndex.clamp(0, widget.episodes.length - 1);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _revealSelected(animate: false);
    });
  }

  @override
  void dispose() {
    unawaited(_playbackChanged?.cancel());
    unawaited(_playbackReplaced?.cancel());
    _focusNode.dispose();
    _episodeDownload.dispose();
    _seasonDownload.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _revealSelected({required bool animate}) {
    if (!mounted || !_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (!position.hasContentDimensions || !position.hasViewportDimension) {
      return;
    }
    final start = _selectedIndex * _itemExtent;
    final end = start + _itemExtent - _spacing;
    var target = position.pixels;
    if (start < target) {
      target = start;
    } else if (end > target + position.viewportDimension) {
      target = end - position.viewportDimension;
    }
    target = target.clamp(position.minScrollExtent, position.maxScrollExtent);
    if (target == position.pixels) return;
    final duration = appMotion(context, const Duration(milliseconds: 120));
    if (!animate || duration == Duration.zero) {
      _scrollController.jumpTo(target);
    } else {
      _scrollController.animateTo(
        target,
        duration: duration,
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _focusChanged(bool focused) {
    if (!mounted) return;
    setState(() {});
    if (!focused) {
      _coveredByRoute = ModalRoute.of(context)?.isCurrent == false;
      return;
    }
    if (_coveredByRoute) {
      _coveredByRoute = false;
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_focusNode.hasFocus) return;
      _revealSelected(animate: false);
      // This context is outside the inner ListView. Reveal its finite region
      // in the details' outer scroll before navigating within the season. A
      // player route returning focus must not recenter an already visible list.
      _revealDetailsRow(context);
    });
  }

  void _activate(int index) {
    if (!mounted) return;
    setState(() => _selectedIndex = index);
    _focusNode.requestFocus();
    // Pointer activation must record the season's focus before playback
    // pushes a new route, just as an OK press already focused on the list does.
    FocusManager.instance.applyFocusChangesIfNeeded();
    widget.onPlayEpisode(widget.episodes[index]);
  }

  void _move(int delta, {bool animate = true}) {
    final next = (_selectedIndex + delta).clamp(0, widget.episodes.length - 1);
    _cursorMoved = isTelevision;
    if (next != _selectedIndex) setState(() => _selectedIndex = next);
    _focusNode.requestFocus();
    _revealSelected(animate: animate);
    if (delta > 0 && _selectedIndex >= widget.episodes.length - 2) {
      widget.onLoadMore?.call();
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (widget.onDownload != null) {
      if (key == LogicalKeyboardKey.arrowDown && !_seasonDownload.hasFocus) {
        (_episodeDownload.hasFocus ? _seasonDownload : _episodeDownload)
            .requestFocus();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowUp && !_focusNode.hasPrimaryFocus) {
        (_seasonDownload.hasFocus ? _episodeDownload : _focusNode)
            .requestFocus();
        return KeyEventResult.handled;
      }
      if (!_focusNode.hasPrimaryFocus && key != LogicalKeyboardKey.arrowDown) {
        return KeyEventResult.ignored;
      }
    }
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight) {
      _move(
        key == LogicalKeyboardKey.arrowRight ? 1 : -1,
        animate: event is! KeyRepeatEvent,
      );
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      widget.onExitUp();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      widget.onExitDown();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.gameButtonA) {
      if (event is KeyDownEvent) _activate(_selectedIndex);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  String get _caption {
    final episode = widget.episodes[_selectedIndex];
    final position = _playback[episode.id];
    return [
      if (episode.seasonNumber != null && episode.episodeNumber != null)
        _episodeNumberLabel(episode),
      episode.title,
      if (_hasResume(position)) ?_remainingLabel(position!),
    ].join(' · ');
  }

  String get _heading {
    final number = widget.season.seasonNumber;
    final label = number == null
        ? widget.season.title
        : tr('Season {number}', {'number': number});
    return "${tr('Episodes')} · $label";
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: _focusNode,
    onFocusChange: _focusChanged,
    onKeyEvent: _onKey,
    child: LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.maxWidth;
        final tv = isTelevision;
        final cardWidth = math.min(
          available,
          tv && available >= 600
              ? (available - _spacing * 2) / 3
              : available >= 650
              ? ((available - _spacing * 3) / 3).clamp(200.0, 330.0)
              : (available * 0.72).clamp(180.0, 240.0),
        );
        final imageWidth = cardWidth - kFocusableCardBorderWidth * 2;
        final posterHeight = widget.referencePanel ? imageWidth / 2.64 : null;
        final extent = cardWidth + _spacing;
        if (_itemExtent != extent) {
          _itemExtent = extent;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _revealSelected(animate: false);
          });
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Focus(
              descendantsAreFocusable: false,
              canRequestFocus: false,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      tv
                          ? _heading
                          : tr('Episodes: {count}', {
                              'count': widget.episodes.length,
                            }),
                      style: tv
                          ? const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            )
                          : const TextStyle(
                              color: AppColors.textLo,
                              fontSize: 12,
                            ),
                    ),
                  ),
                  Text(
                    '${_selectedIndex + 1} / ${widget.episodes.length}',
                    style: TextStyle(
                      color: AppColors.textLo,
                      fontSize: tv ? 14 : 12,
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    key: ValueKey('media.episodes.${widget.seasonId}.previous'),
                    tooltip: tr('Previous episode'),
                    onPressed: _selectedIndex > 0 ? () => _move(-1) : null,
                    icon: const Icon(Icons.chevron_left_rounded),
                  ),
                  IconButton(
                    key: ValueKey('media.episodes.${widget.seasonId}.next'),
                    tooltip: tr('Next episode'),
                    onPressed:
                        _selectedIndex < widget.episodes.length - 1 ||
                            widget.onLoadMore != null
                        ? () => _move(1)
                        : null,
                    icon: const Icon(Icons.chevron_right_rounded),
                  ),
                ],
              ),
            ),
            SizedBox(
              height: posterHeight == null
                  ? imageWidth * 9 / 16 + _textHeight
                  : posterHeight +
                        2 *
                            (kFocusableCardVerticalPadding +
                                kFocusableCardBorderWidth),
              child: ListView.builder(
                key: ValueKey('media.episodes.${widget.seasonId}.list'),
                controller: _scrollController,
                primary: false,
                scrollDirection: Axis.horizontal,
                itemExtent: _itemExtent,
                scrollCacheExtent: ScrollCacheExtent.pixels(_itemExtent * 2),
                itemCount: widget.episodes.length,
                itemBuilder: (context, index) {
                  final episode = widget.episodes[index];
                  final playback = _playback[episode.id];
                  final selected = index == _selectedIndex;
                  final highlighted = selected && _focusNode.hasPrimaryFocus;
                  final card = Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: kFocusableCardVerticalPadding,
                    ).copyWith(right: _spacing),
                    child: Semantics(
                      button: true,
                      selected: selected,
                      label: [
                        _episodeSemanticsLabel(episode),
                        if (playback != null) _episodePlaybackLabel(playback),
                        if (episode.description case final description?
                            when widget.referencePanel)
                          description,
                      ].join(', '),
                      onTap: () => _activate(index),
                      child: ExcludeSemantics(
                        child: Container(
                          padding: const EdgeInsets.all(
                            kFocusableCardBorderWidth,
                          ),
                          decoration: BoxDecoration(
                            color: highlighted
                                ? Color.alphaBlend(
                                    AppColors.accent.withValues(alpha: 0.22),
                                    AppColors.panel,
                                  )
                                : AppColors.panel,
                            borderRadius: BorderRadius.circular(
                              AppRadius.control,
                            ),
                          ),
                          foregroundDecoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(
                              AppRadius.control,
                            ),
                            border: Border.all(
                              color: highlighted
                                  ? (widget.referencePanel && !tv
                                        ? Colors.white
                                        : AppColors.accent)
                                  : tv && selected
                                  ? AppColors.textLo
                                  : AppColors.line,
                              width: highlighted ? (tv ? 3 : 2) : 1,
                            ),
                          ),
                          child: Material(
                            type: MaterialType.transparency,
                            child: InkWell(
                              canRequestFocus: false,
                              borderRadius: BorderRadius.circular(
                                AppRadius.control,
                              ),
                              onTap: () => _activate(index),
                              child: _EpisodeCardContent(
                                episode: episode,
                                artworkFallback: widget.artworkFallback,
                                imageWidth: imageWidth,
                                posterHeight: posterHeight,
                                playback: playback,
                                focused: highlighted,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                  if (widget.onDownload == null || tv) return card;
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      card,
                      Positioned(
                        left: 6,
                        top: kFocusableCardVerticalPadding + 6,
                        child: ExcludeFocus(
                          excluding: !selected,
                          child: IconButton(
                            focusNode: selected ? _episodeDownload : null,
                            style: IconButton.styleFrom(
                              foregroundColor: Colors.white,
                              backgroundColor: Colors.black87,
                              focusColor: AppColors.accentFill,
                            ),
                            tooltip: tr('Download {episode}', {
                              'episode': _episodeNumberLabel(episode),
                            }),
                            onPressed: () => widget.onDownload!(episode),
                            icon: const Icon(Icons.download_outlined),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
            if (tv)
              Text(
                _caption,
                style: const TextStyle(color: AppColors.textLo, height: 1.4),
              ),
            if (widget.onDownload != null && tv)
              OutlinedButton.icon(
                focusNode: _episodeDownload,
                style: _downloadStyle(),
                onPressed: () =>
                    widget.onDownload!(widget.episodes[_selectedIndex]),
                icon: const Icon(Icons.download_outlined),
                label: Text(tr('Download episode')),
              ),
            if (widget.onDownload != null)
              OutlinedButton.icon(
                focusNode: _seasonDownload,
                style: _downloadStyle(),
                onPressed: () => widget.onDownload!(widget.season),
                icon: const Icon(Icons.download_outlined),
                label: Text(tr('Download season')),
              ),
          ],
        );
      },
    ),
  );
}
