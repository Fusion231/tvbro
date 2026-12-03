import 'dart:async' show unawaited;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';

import '../data/library_repository.dart';
import '../data/net.dart' show sourceLoadErrorMessage;
import '../l10n/app_localizations.dart';
import '../sources/source.dart';
import '../theme.dart';
import '../widgets/focusable_card.dart';
import '../widgets/tv_text_field.dart';
import 'media_tab_view.dart'
    show MediaGridMetrics, MediaGridTile, MediaThumbnail, mediaTileTextBudget;
import 'multiview_channel_picker.dart'
    show MultiViewCategoryList, MultiViewSourceTabs, revealMultiViewRow;

/// Returns the selected movie or episode. The caller resolves it at play time.
Future<MediaItem?> showMultiViewMediaPicker(
  BuildContext context, {
  required ContentKind kind,
  required LibraryRepository repo,
  required bool Function(MediaItem) allowsItem,
  required Set<String> hiddenCategories,
  Set<String> Function(ContentKind kind)? hiddenCategoriesForKind,
  Set<(ContentKind, String)> playingItems = const {},
  void Function(MediaItem selected, List<MediaItem> episodes)?
  onEpisodeSelected,
}) {
  assert(kind == ContentKind.movie || kind == ContentKind.series);
  return Navigator.of(context).push(
    MaterialPageRoute<MediaItem>(
      builder: (_) => _MediaPicker(
        kind: kind,
        repo: repo,
        allowsItem: allowsItem,
        hiddenCategories: hiddenCategories,
        hiddenCategoriesForKind: hiddenCategoriesForKind,
        playingItems: playingItems,
        onEpisodeSelected: onEpisodeSelected,
      ),
    ),
  );
}

class _MediaPicker extends StatefulWidget {
  const _MediaPicker({
    required this.kind,
    required this.repo,
    required this.allowsItem,
    required this.hiddenCategories,
    this.hiddenCategoriesForKind,
    required this.playingItems,
    this.onEpisodeSelected,
  });

  final ContentKind kind;
  final LibraryRepository repo;
  final bool Function(MediaItem) allowsItem;
  final Set<String> hiddenCategories;
  final Set<String> Function(ContentKind kind)? hiddenCategoriesForKind;
  final Set<(ContentKind, String)> playingItems;
  final void Function(MediaItem selected, List<MediaItem> episodes)?
  onEpisodeSelected;

  @override
  State<_MediaPicker> createState() => _MediaPickerState();
}

class _MediaPickerState extends State<_MediaPicker> {
  static const _cachePageSize = 80;

  late ContentKind _kind;
  final _search = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'multiview.media-picker-search');
  final _tvFocus = FocusNode(debugLabel: 'multiview.media-picker-tv-tab');
  final _moviesFocus = FocusNode(
    debugLabel: 'multiview.media-picker-movies-tab',
  );
  final _seriesFocus = FocusNode(
    debugLabel: 'multiview.media-picker-series-tab',
  );
  final _activeCategoryFocus = FocusNode(
    debugLabel: 'multiview.media-picker-active-category',
  );
  final _favoritesFocus = FocusNode(
    debugLabel: 'multiview.media-picker-favorites',
  );
  final _categoryFocus = FocusNode(
    debugLabel: 'multiview.media-picker-category',
  );
  final _categoryListFocus = FocusNode();
  final _gridFocus = FocusNode(debugLabel: 'multiview.media-picker-grid');
  final _episodeFocus = FocusNode(
    debugLabel: 'multiview.media-picker-episodes',
  );
  final _seriesBackFocus = FocusNode(
    debugLabel: 'multiview.media-picker-series-back',
  );
  final _seasonFocus = FocusNode(debugLabel: 'multiview.media-picker-season');
  final _scroll = ScrollController();
  final _episodeScroll = ScrollController();

  List<MediaCategory> _categories = const [];
  List<MediaItem> _items = const [];
  List<MediaItem> _visible = const [];
  Set<String> _favoriteIds = const {};
  String? _categoryId;
  String? _error;
  bool _favoritesOnly = false;
  bool _categoriesExpanded = false;
  bool? _cachedCatalog;
  int _page = 0;
  int _selected = 0;
  bool _hasMore = false;
  bool _loading = false;
  bool _opening = false;
  int _rootGeneration = 0;

  MediaItem? _series;
  int _episodeRequestGeneration = 0;
  List<MediaItem> _seasons = const [];
  MediaLibrarySnapshot? _seasonSnapshot;
  bool _seasonHasMore = false;
  MediaItem? _season;
  MediaItem? _episodeParent;
  List<MediaItem> _episodes = const [];
  List<MediaItem> _visibleEpisodes = const [];
  MediaLibrarySnapshot? _episodeSnapshot;
  String? _seasonError;
  String? _episodeError;
  bool _episodeLoading = false;
  bool _episodeHasMore = false;
  int _episodeSelected = 0;
  double _rootScrollOffset = 0;
  int _gridColumns = 2;
  double _gridExtent = 220;
  double _gridSpacing = 0;
  double _gridTopPadding = 0;
  double _episodeExtent = 112;
  bool _rootRevealPending = false;
  bool _episodeRevealPending = false;

  @override
  void initState() {
    super.initState();
    _kind = widget.kind;
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    _tvFocus.dispose();
    _moviesFocus.dispose();
    _seriesFocus.dispose();
    _activeCategoryFocus.dispose();
    _favoritesFocus.dispose();
    _categoryFocus.dispose();
    _categoryListFocus.dispose();
    _gridFocus.dispose();
    _episodeFocus.dispose();
    _seriesBackFocus.dispose();
    _seasonFocus.dispose();
    _scroll.dispose();
    _episodeScroll.dispose();
    super.dispose();
  }

  Set<String> get _hiddenCategories =>
      widget.hiddenCategoriesForKind?.call(_kind) ?? widget.hiddenCategories;

  bool _allowed(MediaItem item) =>
      (_series != null || !_hiddenCategories.contains(item.categoryId)) &&
      widget.allowsItem(item);

  bool _playing(MediaItem item) =>
      widget.playingItems.contains((item.kind, item.id));

  void _filter({required bool reset}) {
    final query = _search.text.trim().toLowerCase();
    _visible = _items
        .where(
          (item) =>
              item.kind == _kind &&
              _allowed(item) &&
              item.title.toLowerCase().contains(query) &&
              (!_favoritesOnly || _favoriteIds.contains(item.id)),
        )
        .toList(growable: false);
    final count = _visible.length + (_hasAction ? 1 : 0);
    _selected = reset ? 0 : _selected.clamp(0, count).toInt();
    while (_selected < _visible.length && _playing(_visible[_selected])) {
      _selected++;
    }
    if (_selected == count && count > 0) {
      final last = _visible.lastIndexWhere((item) => !_playing(item));
      _selected = last < 0 ? count - 1 : last;
    }
  }

  Future<void> _load() async {
    if (_loading || _series != null) return;
    final generation = ++_rootGeneration;
    setState(() {
      _error = null;
      _loading = true;
    });
    final repo = widget.repo;
    final source = repo.source;
    final kind = _kind;
    final nextPage = _page + 1;
    var categories = _categories;
    var categoryId = _categoryId;
    try {
      final favoriteIds = await repo.db.readFavoriteIds(source.id, kind);
      if (!mounted || generation != _rootGeneration) return;
      late final List<MediaItem> items;
      late final int page;
      late final bool hasMore;
      if (_favoritesOnly) {
        final ids = favoriteIds.toList()..sort();
        final start = (nextPage - 1) * _cachePageSize;
        final pageIds = ids.skip(start).take(_cachePageSize).toList();
        final cached = await repo.db.readMediaItemsByIds(
          source.id,
          kind,
          pageIds,
        );
        if (!mounted || generation != _rootGeneration) return;
        final cachedById = {for (final item in cached) item.id: item};
        final itemsById = {for (final item in _items) item.id: item};
        for (final id in pageIds) {
          if (cachedById[id] case final item?) itemsById[id] = item;
        }
        items = itemsById.values.toList(growable: false);
        page = nextPage;
        hasMore = ids.length > nextPage * _cachePageSize;
      } else {
        if (_cachedCatalog == null) {
          final syncedAt = await repo.db.lastCatalogSynced(source.id, kind);
          if (!mounted || generation != _rootGeneration) return;
          _cachedCatalog = syncedAt != null;
        }
        if (!_cachedCatalog!) {
          await source.connect();
          if (!mounted || generation != _rootGeneration) return;
        }
        if (_page == 0 && categories.isEmpty) {
          final available = _cachedCatalog!
              ? await repo.db.readMediaCategories(source.id, kind)
              : await source.mediaCategories(kind);
          if (!mounted || generation != _rootGeneration) return;
          final hidden = _hiddenCategories;
          categories = available
              .where((category) => !hidden.contains(category.id))
              .toList(growable: false);
        }
        categoryId ??= categories.firstOrNull?.id;
        if (_cachedCatalog!) {
          final limit = nextPage * _cachePageSize;
          final cached = await repo.db.readMediaItems(
            source.id,
            kind,
            categoryId: categoryId,
            limit: limit + 1,
          );
          items = cached.take(limit).toList(growable: false);
          page = nextPage;
          hasMore = cached.length > limit;
        } else {
          final fetched = await source.mediaItemsPage(
            kind,
            categoryId: categoryId,
            page: nextPage,
          );
          if (!mounted || generation != _rootGeneration) return;
          items = {
            for (final item in _items) item.id: item,
            for (final item in fetched.items) item.id: item,
          }.values.toList(growable: false);
          page = fetched.page;
          hasMore = fetched.hasMore && page >= nextPage;
        }
      }
      if (!mounted || generation != _rootGeneration) return;
      final enriched = repo.canEnrichMetadata
          ? await repo.mergeCachedMediaMetadata(items)
          : items;
      if (!mounted || generation != _rootGeneration) return;
      setState(() {
        _favoriteIds = favoriteIds;
        _categories = categories;
        _categoryId = categoryId;
        _items = enriched;
        _hasMore = hasMore;
        _page = page;
        _loading = false;
        _filter(reset: nextPage == 1);
      });
    } catch (error) {
      if (!mounted || generation != _rootGeneration) return;
      setState(() {
        _error = sourceLoadErrorMessage(error);
        _categories = categories;
        _categoryId = categoryId;
        _loading = false;
      });
    }
    _revealRootSelection();
  }

  void _setFilter({String? categoryId, bool favorites = false}) {
    if (_loading) return;
    final target = categoryId ?? _categoryId;
    if (_categoryId == target && _favoritesOnly == favorites) {
      _closeCategories();
      return;
    }
    setState(() {
      _categoryId = target;
      _favoritesOnly = favorites;
      _categoriesExpanded = false;
      _page = 0;
      _items = const [];
      _hasMore = false;
      _filter(reset: true);
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _gridFocus.requestFocus();
    });
    _load();
  }

  void _toggleCategories() {
    if (_loading || _categories.isEmpty) return;
    if (_categoriesExpanded) {
      _closeCategories();
      return;
    }
    setState(() => _categoriesExpanded = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _categoriesExpanded) _categoryListFocus.requestFocus();
    });
  }

  void _closeCategories() {
    if (!_categoriesExpanded) return;
    setState(() => _categoriesExpanded = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _categoryFocus.requestFocus();
    });
  }

  bool get _hasAction => _hasMore || _error != null;

  bool _moveGrid(int step, int columns, {required bool horizontal}) {
    final count = _visible.length + (_hasAction ? 1 : 0);
    final start = _selected;
    final row = start ~/ columns;
    for (var index = start + step; index >= 0 && index < count; index += step) {
      if (horizontal && index ~/ columns != row) return false;
      if (index < _visible.length && _playing(_visible[index])) continue;
      setState(() => _selected = index);
      _revealRootSelection();
      return true;
    }
    return false;
  }

  KeyEventResult _handleGridKey(FocusNode _, KeyEvent event, int columns) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        if (!_moveGrid(columns, columns, horizontal: false)) {
          return KeyEventResult.ignored;
        }
      case LogicalKeyboardKey.arrowUp:
        if (!_moveGrid(-columns, columns, horizontal: false)) {
          _focusFilters();
        }
      case LogicalKeyboardKey.arrowRight:
        if (!_moveGrid(1, columns, horizontal: true)) {
          return KeyEventResult.ignored;
        }
      case LogicalKeyboardKey.arrowLeft:
        if (!_moveGrid(-1, columns, horizontal: true)) {
          return KeyEventResult.ignored;
        }
      case LogicalKeyboardKey.enter:
      case LogicalKeyboardKey.numpadEnter:
      case LogicalKeyboardKey.select:
      case LogicalKeyboardKey.gameButtonA:
      case LogicalKeyboardKey.space:
        if (event is KeyDownEvent) _activate(_selected);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  void _activate(int index) {
    if (index < _visible.length) {
      _choose(_visible[index]);
    } else if (_hasAction) {
      _load();
    }
  }

  bool get _current => mounted && ModalRoute.of(context)?.isCurrent == true;

  void _choose(MediaItem item) {
    if (_opening || !_current || !_allowed(item) || _playing(item)) return;
    if (item.kind == ContentKind.movie) {
      _opening = true;
      Navigator.of(context).pop(item);
    } else if (item.kind == ContentKind.series) {
      _openSeries(item);
    }
  }

  void _openSeries(MediaItem series) {
    if (_series != null || _opening) return;
    _rootScrollOffset = _scroll.hasClients ? _scroll.offset : 0;
    final request = ++_episodeRequestGeneration;
    setState(() {
      _series = series;
      _seasons = const [];
      _seasonSnapshot = null;
      _seasonHasMore = false;
      _seasonError = null;
      _season = null;
      _episodes = const [];
      _visibleEpisodes = const [];
      _episodeParent = null;
      _episodeSnapshot = null;
      _episodeError = null;
      _episodeHasMore = false;
      _episodeSelected = 0;
    });
    _loadSeasons(series, request);
  }

  bool _episodeRequestIsCurrent(MediaItem series, int request) =>
      mounted &&
      identical(_series, series) &&
      request == _episodeRequestGeneration;

  Future<void> _loadSeasons(MediaItem series, int request) async {
    setState(() {
      _episodeLoading = true;
      _seasonError = null;
      _episodeError = null;
    });
    try {
      widget.repo.loadToken = null;
      final snapshot = await widget.repo.loadMedia(
        ContentKind.season,
        parent: series,
        enrichChildren: false,
      );
      if (!_episodeRequestIsCurrent(series, request)) return;
      final seasonEntries = snapshot.items
          .where((item) => item.kind == ContentKind.season)
          .toList();
      final seasons = seasonEntries.where(_allowed).toList();
      seasons.sort((a, b) {
        final aNumber = a.seasonNumber;
        final bNumber = b.seasonNumber;
        if (aNumber == null) return bNumber == null ? 0 : 1;
        if (bNumber == null) return -1;
        return aNumber.compareTo(bNumber);
      });
      if (seasonEntries.isEmpty && !snapshot.hasMore) {
        final direct = await widget.repo.loadMedia(
          ContentKind.episode,
          parent: series,
          enrichChildren: false,
        );
        if (!_episodeRequestIsCurrent(series, request)) return;
        setState(() {
          _episodeParent = series;
          _episodeSnapshot = direct;
          _episodes = direct.items
              .where(
                (item) => item.kind == ContentKind.episode && _allowed(item),
              )
              .toList(growable: false);
          _episodeHasMore = direct.hasMore;
          _episodeLoading = false;
          _filterEpisodes(reset: true);
        });
        _episodeFocus.requestFocus();
        _revealEpisodeSelection();
        return;
      }
      if (seasonEntries.isEmpty) {
        setState(() {
          _seasonSnapshot = snapshot;
          _seasonHasMore = snapshot.hasMore;
          _seasons = const [];
          _season = null;
          _episodeLoading = false;
        });
        _episodeFocus.requestFocus();
        return;
      }
      if (seasons.isEmpty) {
        setState(() {
          _seasons = const [];
          _seasonSnapshot = snapshot;
          _seasonHasMore = snapshot.hasMore;
          _episodeLoading = false;
        });
        _episodeFocus.requestFocus();
        return;
      }
      setState(() {
        _seasons = seasons;
        _seasonSnapshot = snapshot;
        _seasonHasMore = snapshot.hasMore;
        _seasonError = null;
        _season = seasons.first;
        _episodeLoading = false;
      });
      _loadEpisodes(seasons.first, request);
    } catch (error) {
      if (!_episodeRequestIsCurrent(series, request)) return;
      setState(() {
        _seasonError = sourceLoadErrorMessage(error);
        _episodeLoading = false;
      });
    }
    _episodeFocus.requestFocus();
  }

  Future<void> _loadMoreSeasons() async {
    final series = _series;
    final snapshot = _seasonSnapshot;
    final request = _episodeRequestGeneration;
    if (_episodeLoading ||
        !_seasonHasMore ||
        series == null ||
        snapshot == null) {
      return;
    }
    setState(() {
      _episodeLoading = true;
      _seasonError = null;
    });
    try {
      widget.repo.loadToken = null;
      final next = await widget.repo.loadMoreMediaFromSnapshot(
        snapshot,
        parent: series,
      );
      if (!_episodeRequestIsCurrent(series, request)) return;
      final seasons =
          next.items
              .where(
                (item) => item.kind == ContentKind.season && _allowed(item),
              )
              .toList()
            ..sort((a, b) {
              final aNumber = a.seasonNumber;
              final bNumber = b.seasonNumber;
              if (aNumber == null) return bNumber == null ? 0 : 1;
              if (bNumber == null) return -1;
              return aNumber.compareTo(bNumber);
            });
      setState(() {
        _seasonSnapshot = next;
        _seasons = seasons;
        _seasonHasMore = next.hasMore;
        _seasonError = null;
        _episodeLoading = false;
      });
    } catch (error) {
      if (!_episodeRequestIsCurrent(series, request)) return;
      setState(() {
        _seasonError = sourceLoadErrorMessage(error);
        _episodeLoading = false;
      });
    }
  }

  void _selectSeason(MediaItem season) {
    if (_episodeLoading || season.id == _season?.id) return;
    final series = _series;
    if (series == null) return;
    final request = ++_episodeRequestGeneration;
    setState(() {
      _season = season;
      _episodes = const [];
      _episodeSnapshot = null;
      _episodeHasMore = false;
      _episodeSelected = 0;
      _seasonError = null;
      _episodeError = null;
    });
    if (_episodeScroll.hasClients) _episodeScroll.jumpTo(0);
    _loadEpisodes(season, request);
  }

  Future<void> _loadEpisodes(MediaItem parent, int request) async {
    final series = _series;
    if (series == null) return;
    setState(() {
      _episodeLoading = true;
      _episodeError = null;
      _episodeParent = parent;
    });
    try {
      widget.repo.loadToken = null;
      final snapshot = await widget.repo.loadMedia(
        ContentKind.episode,
        parent: parent,
        enrichChildren: false,
      );
      if (!_episodeRequestIsCurrent(series, request) ||
          _episodeParent?.id != parent.id) {
        return;
      }
      setState(() {
        _episodeSnapshot = snapshot;
        _episodes = snapshot.items
            .where((item) => item.kind == ContentKind.episode && _allowed(item))
            .toList(growable: false);
        _episodeHasMore = snapshot.hasMore;
        _episodeLoading = false;
        _filterEpisodes(reset: true);
      });
      _revealEpisodeSelection();
    } catch (error) {
      if (!_episodeRequestIsCurrent(series, request) ||
          _episodeParent?.id != parent.id) {
        return;
      }
      setState(() {
        _episodeError = sourceLoadErrorMessage(error);
        _episodeLoading = false;
      });
    }
    _episodeFocus.requestFocus();
  }

  void _filterEpisodes({required bool reset}) {
    _visibleEpisodes = _episodes.where(_allowed).toList(growable: false);
    final count = _visibleEpisodes.length + (_episodeHasAction ? 1 : 0);
    _episodeSelected = reset ? 0 : _episodeSelected.clamp(0, count).toInt();
    while (_episodeSelected < _visibleEpisodes.length &&
        _playing(_visibleEpisodes[_episodeSelected])) {
      _episodeSelected++;
    }
    if (_episodeSelected == count && count > 0) {
      final last = _visibleEpisodes.lastIndexWhere((item) => !_playing(item));
      _episodeSelected = last < 0 ? count - 1 : last;
    }
  }

  Future<void> _loadMoreEpisodes() async {
    final snapshot = _episodeSnapshot;
    final parent = _episodeParent;
    final series = _series;
    final request = _episodeRequestGeneration;
    if (_episodeLoading || parent == null || series == null) {
      return;
    }
    if (_episodeError != null) {
      if (snapshot != null) _loadEpisodes(parent, request);
      return;
    }
    if (!_episodeHasMore || snapshot == null) return;
    setState(() {
      _episodeLoading = true;
      _episodeError = null;
    });
    try {
      widget.repo.loadToken = null;
      final next = await widget.repo.loadMoreMediaFromSnapshot(
        snapshot,
        parent: parent,
      );
      if (!_episodeRequestIsCurrent(series, request) ||
          _episodeParent?.id != parent.id) {
        return;
      }
      setState(() {
        _episodeSnapshot = next;
        _episodes = next.items
            .where((item) => item.kind == ContentKind.episode && _allowed(item))
            .toList(growable: false);
        _episodeHasMore = next.hasMore;
        _episodeLoading = false;
        _filterEpisodes(reset: false);
      });
      _revealEpisodeSelection();
    } catch (error) {
      if (!_episodeRequestIsCurrent(series, request)) return;
      setState(() {
        _episodeError = sourceLoadErrorMessage(error);
        _episodeLoading = false;
      });
    }
  }

  bool get _episodeHasAction =>
      _episodeHasMore || (_episodeError != null && _episodeSnapshot != null);

  void _retrySeriesEpisodeLoad() {
    final series = _series;
    final parent = _episodeParent;
    if (series == null) return;
    final request = ++_episodeRequestGeneration;
    if (_seasonError != null || parent == null) {
      _loadSeasons(series, request);
    } else {
      _loadEpisodes(parent, request);
    }
  }

  bool _moveEpisode(int step) {
    final count = _visibleEpisodes.length + (_episodeHasAction ? 1 : 0);
    for (
      var index = _episodeSelected + step;
      index >= 0 && index < count;
      index += step
    ) {
      if (index < _visibleEpisodes.length &&
          _playing(_visibleEpisodes[index])) {
        continue;
      }
      setState(() => _episodeSelected = index);
      _revealEpisodeSelection();
      return true;
    }
    return false;
  }

  KeyEventResult _handleEpisodeKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        if (!_moveEpisode(1)) return KeyEventResult.ignored;
      case LogicalKeyboardKey.arrowUp:
        if (!_moveEpisode(-1)) {
          _seasons.isNotEmpty
              ? _seasonFocus.requestFocus()
              : _seriesBackFocus.requestFocus();
        }
      case LogicalKeyboardKey.enter:
      case LogicalKeyboardKey.numpadEnter:
      case LogicalKeyboardKey.select:
      case LogicalKeyboardKey.gameButtonA:
      case LogicalKeyboardKey.space:
        if (event is KeyDownEvent) _activateEpisode(_episodeSelected);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  void _activateEpisode(int index) {
    if (index < _visibleEpisodes.length) {
      final item = _visibleEpisodes[index];
      if (!_current || !_allowed(item) || _playing(item)) return;
      _opening = true;
      widget.onEpisodeSelected?.call(item, List.unmodifiable(_episodes));
      Navigator.of(context).pop(item);
    } else if (_episodeHasAction) {
      _loadMoreEpisodes();
    }
  }

  void _selectKind(ContentKind kind) {
    if (kind == ContentKind.live) {
      if (_current) Navigator.of(context).pop();
      return;
    }
    if (kind == _kind) {
      if (_series != null) _backToRoot();
      return;
    }
    _rootGeneration++;
    _episodeRequestGeneration++;
    _search.clear();
    setState(() {
      _kind = kind;
      _series = null;
      _seasons = const [];
      _seasonSnapshot = null;
      _seasonHasMore = false;
      _seasonError = null;
      _season = null;
      _episodeParent = null;
      _episodes = const [];
      _visibleEpisodes = const [];
      _episodeSnapshot = null;
      _episodeError = null;
      _categories = const [];
      _items = const [];
      _visible = const [];
      _favoriteIds = const {};
      _categoryId = null;
      _favoritesOnly = false;
      _categoriesExpanded = false;
      _error = null;
      _cachedCatalog = null;
      _page = 0;
      _selected = 0;
      _hasMore = false;
      _loading = false;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _load();
  }

  void _back() {
    if (_categoriesExpanded) {
      _closeCategories();
      return;
    }
    if (_series != null) {
      _backToRoot();
    } else if (_current) {
      Navigator.of(context).pop();
    }
  }

  void _backToRoot() {
    _episodeRequestGeneration++;
    setState(() {
      _series = null;
      _seasons = const [];
      _seasonSnapshot = null;
      _seasonHasMore = false;
      _seasonError = null;
      _season = null;
      _episodeParent = null;
      _episodes = const [];
      _visibleEpisodes = const [];
      _episodeSnapshot = null;
      _episodeError = null;
      _episodeLoading = false;
      _episodeHasMore = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _gridFocus.requestFocus();
      if (_scroll.hasClients) {
        _scroll.jumpTo(
          _rootScrollOffset.clamp(0, _scroll.position.maxScrollExtent),
        );
      }
    });
  }

  KeyEventResult _handlePickerKey(FocusNode _, KeyEvent event) {
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape ||
        (key == LogicalKeyboardKey.goBack &&
            defaultTargetPlatform != TargetPlatform.android)) {
      if (event is KeyUpEvent) _back();
      return KeyEventResult.handled;
    }
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final activeTab = _kind == ContentKind.movie ? _moviesFocus : _seriesFocus;
    final tabFocused =
        _tvFocus.hasFocus || _moviesFocus.hasFocus || _seriesFocus.hasFocus;
    if (tabFocused && key == LogicalKeyboardKey.arrowDown) {
      (_series != null ? _seriesBackFocus : _searchFocus).requestFocus();
      return KeyEventResult.handled;
    }
    if (_series != null) {
      if ((_seriesBackFocus.hasFocus || _seasonFocus.hasFocus) &&
          key == LogicalKeyboardKey.arrowUp) {
        activeTab.requestFocus();
        return KeyEventResult.handled;
      }
      if (_seriesBackFocus.hasFocus && key == LogicalKeyboardKey.arrowRight) {
        if (_seasons.isNotEmpty) _seasonFocus.requestFocus();
        return KeyEventResult.handled;
      }
      if (_seasonFocus.hasFocus && key == LogicalKeyboardKey.arrowLeft) {
        _seriesBackFocus.requestFocus();
        return KeyEventResult.handled;
      }
      if ((_seriesBackFocus.hasFocus || _seasonFocus.hasFocus) &&
          key == LogicalKeyboardKey.arrowDown) {
        _episodeFocus.requestFocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (_searchFocus.hasFocus) {
      if (key == LogicalKeyboardKey.arrowUp) {
        activeTab.requestFocus();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowDown) {
        _focusFilters();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (_activeCategoryFocus.hasFocus ||
        _favoritesFocus.hasFocus ||
        _categoryFocus.hasFocus) {
      final filters = _filterFocusNodes;
      final current = filters.indexWhere((node) => node.hasFocus);
      if (key == LogicalKeyboardKey.arrowLeft && current > 0) {
        filters[current - 1].requestFocus();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowRight && current >= 0) {
        if (current + 1 < filters.length) {
          filters[current + 1].requestFocus();
          return KeyEventResult.handled;
        }
      }
      if (key == LogicalKeyboardKey.arrowUp) {
        _searchFocus.requestFocus();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowDown) {
        (_categoriesExpanded ? _categoryListFocus : _gridFocus).requestFocus();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  List<FocusNode> get _filterFocusNodes => [
    _activeCategoryFocus,
    _favoritesFocus,
    if (_categories.isNotEmpty) _categoryFocus,
  ];

  void _focusFilters() {
    (_favoritesOnly ? _favoritesFocus : _activeCategoryFocus).requestFocus();
  }

  void _revealRootSelection() {
    if (_rootRevealPending) return;
    _rootRevealPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _rootRevealPending = false;
      if (!mounted || !_gridFocus.hasFocus || !_scroll.hasClients) return;
      final row = _selected ~/ _gridColumns;
      final start = _gridTopPadding + row * (_gridExtent + _gridSpacing);
      revealMultiViewRow(_scroll.position, start, start + _gridExtent);
    });
  }

  void _revealEpisodeSelection() {
    if (_episodeRevealPending) return;
    _episodeRevealPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _episodeRevealPending = false;
      if (!mounted || !_episodeFocus.hasFocus || !_episodeScroll.hasClients) {
        return;
      }
      final start = _episodeSelected * _episodeExtent;
      revealMultiViewRow(
        _episodeScroll.position,
        start,
        start + _episodeExtent,
      );
    });
  }

  String get _emptyLabel => tr(
    _favoritesOnly
        ? 'No favorites found'
        : _kind == ContentKind.movie
        ? 'No movies found'
        : 'No series found',
  );

  @override
  Widget build(BuildContext context) {
    return PopScope<MediaItem?>(
      canPop: _series == null && !_categoriesExpanded,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Shortcuts(
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.gameButtonA): ActivateIntent(),
        },
        child: Focus(
          canRequestFocus: false,
          onKeyEvent: _handlePickerKey,
          child: Scaffold(
            appBar: AppBar(title: Text(tr('Choose what to play'))),
            body: SafeArea(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 8, bottom: 12),
                          child: MultiViewSourceTabs(
                            active: _kind,
                            onSelected: _selectKind,
                            tvFocus: _tvFocus,
                            moviesFocus: _moviesFocus,
                            seriesFocus: _seriesFocus,
                          ),
                        ),
                        if (_series == null) ...[
                          TvTextField(
                            controller: _search,
                            cellFocusNode: _searchFocus,
                            prefixIcon: const Icon(Icons.search),
                            hintText: tr(
                              _kind == ContentKind.movie
                                  ? 'Search movies'
                                  : 'Search series',
                            ),
                            onChanged: (_) {
                              setState(() => _filter(reset: true));
                              if (_scroll.hasClients) _scroll.jumpTo(0);
                            },
                          ),
                          const SizedBox(height: 8),
                          Row(
                            mainAxisAlignment: _categories.isEmpty
                                ? MainAxisAlignment.start
                                : MainAxisAlignment.spaceBetween,
                            children: [
                              Flexible(
                                flex: 2,
                                child: ChoiceChip(
                                  focusNode: _activeCategoryFocus,
                                  label: Text(
                                    _categories
                                            .where(
                                              (category) =>
                                                  category.id == _categoryId,
                                            )
                                            .firstOrNull
                                            ?.title ??
                                        tr(
                                          _kind == ContentKind.movie
                                              ? 'Movies'
                                              : 'Series',
                                        ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  selected: !_favoritesOnly,
                                  onSelected: _loading
                                      ? null
                                      : (_) => _setFilter(),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Flexible(
                                flex: 3,
                                child: ChoiceChip(
                                  focusNode: _favoritesFocus,
                                  label: Text(
                                    tr('Favorites'),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  selected: _favoritesOnly,
                                  onSelected: _loading
                                      ? null
                                      : (_) => _setFilter(favorites: true),
                                ),
                              ),
                              if (_categories.isNotEmpty) ...[
                                const SizedBox(width: 8),
                                Flexible(
                                  flex: 4,
                                  child: _buildCategoryToggle(),
                                ),
                              ],
                            ],
                          ),
                          if (_error case final error?)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Text(error),
                            )
                          else if (_visible.isEmpty && !_loading)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Text(_emptyLabel),
                            ),
                          if (_loading)
                            LinearProgressIndicator(
                              semanticsLabel: tr('Loading'),
                            ),
                          const SizedBox(height: 8),
                          Expanded(
                            child: _categoriesExpanded
                                ? _buildCategoryList()
                                : _buildMediaGrid(),
                          ),
                        ] else ...[
                          _buildSeriesHeader(),
                          if ((_seasonError ?? _episodeError) case final error?)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Text(error),
                            ),
                          if (_seasonError != null ||
                              (_episodeError != null &&
                                  _episodeSnapshot == null))
                            Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: TextButton.icon(
                                onPressed: _episodeLoading
                                    ? null
                                    : _retrySeriesEpisodeLoad,
                                icon: const Icon(Icons.refresh),
                                label: Text(tr('Retry')),
                              ),
                            ),
                          if (_seasonError == null &&
                              _episodeError == null &&
                              _visibleEpisodes.isEmpty &&
                              !_episodeLoading)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Text(tr('No episodes found')),
                            ),
                          if (_episodeLoading)
                            LinearProgressIndicator(
                              semanticsLabel: tr('Loading'),
                            ),
                          const SizedBox(height: 8),
                          Expanded(child: _buildEpisodeList()),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMediaGrid() => LayoutBuilder(
    builder: (context, constraints) {
      final grid = MediaGridMetrics.forSize(
        MediaQuery.sizeOf(context),
        availableWidth: constraints.maxWidth,
      );
      final textBudget = mediaTileTextBudget(context);
      final tileWidth = grid.tileWidth(constraints.maxWidth);
      _gridColumns = grid.columns;
      _gridExtent =
          tileWidth /
          grid.childAspectRatio(tileWidth: tileWidth, textBudget: textBudget);
      _gridSpacing = grid.mainAxisSpacing;
      _gridTopPadding = grid.padding.top;
      return Focus(
        autofocus: true,
        focusNode: _gridFocus,
        onFocusChange: (focused) {
          if (mounted) setState(() {});
          if (focused) _revealRootSelection();
        },
        onKeyEvent: (node, event) => _handleGridKey(node, event, grid.columns),
        child: GridView.builder(
          controller: _scroll,
          padding: grid.padding,
          scrollCacheExtent: const ScrollCacheExtent.pixels(0),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: grid.columns,
            crossAxisSpacing: grid.crossAxisSpacing,
            mainAxisSpacing: grid.mainAxisSpacing,
            mainAxisExtent: _gridExtent,
          ),
          itemCount: _visible.length + (_hasAction ? 1 : 0),
          itemBuilder: (_, index) => _buildMediaCard(index, textBudget),
        ),
      );
    },
  );

  Widget _buildCategoryToggle() {
    final label = tr('Categories');
    return MergeSemantics(
      child: Semantics(
        button: true,
        expanded: _categoriesExpanded,
        label: label,
        onTap: _toggleCategories,
        child: ExcludeSemantics(
          child: SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              key: const ValueKey('multiview-media-category'),
              focusNode: _categoryFocus,
              onPressed: _loading ? null : _toggleCategories,
              icon: Icon(
                _categoriesExpanded ? Icons.expand_less : Icons.expand_more,
              ),
              label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
              style: ButtonStyle(
                alignment: AlignmentDirectional.centerStart,
                backgroundColor: const WidgetStatePropertyAll(AppColors.panel),
                foregroundColor: const WidgetStatePropertyAll(AppColors.textHi),
                side: WidgetStateBorderSide.resolveWith(
                  (states) => states.contains(WidgetState.focused)
                      ? const BorderSide(color: AppColors.textHi, width: 2)
                      : const BorderSide(color: AppColors.line),
                ),
                padding: const WidgetStatePropertyAll(
                  EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                ),
                minimumSize: const WidgetStatePropertyAll(Size(0, 48)),
                shape: const WidgetStatePropertyAll(
                  RoundedRectangleBorder(
                    borderRadius: BorderRadius.all(Radius.circular(12)),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCategoryList() => MultiViewCategoryList(
    key: const ValueKey('multiview-media-category-list'),
    categories: [
      for (final category in _categories)
        Category(id: category.id, title: category.title),
    ],
    selectedId: _categoryId,
    focusNode: _categoryListFocus,
    rowKeyPrefix: 'multiview-media-category-',
    onSelect: (id) => _setFilter(categoryId: id),
    onFocusAbove: _categoryFocus.requestFocus,
  );

  Widget _buildMediaCard(int index, double textBudget) {
    final item = index < _visible.length ? _visible[index] : null;
    final enabled = item != null ? !_playing(item) : !_loading;
    final highlighted = enabled && _gridFocus.hasFocus && _selected == index;
    void activate() {
      setState(() => _selected = index);
      _gridFocus.requestFocus();
      _activate(index);
    }

    return ExcludeFocus(
      child: item != null
          ? MediaGridTile(
              item: item,
              favorite: _favoriteIds.contains(item.id),
              position: index + 1,
              total: _visible.length,
              autofocus: false,
              highlighted: highlighted,
              textBudget: textBudget,
              onTap: enabled ? activate : null,
            )
          : FocusableCard(
              enabled: enabled,
              highlighted: highlighted,
              selected: highlighted ? true : null,
              onTap: activate,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    _error == null ? Icons.expand_more_rounded : Icons.refresh,
                  ),
                  Text(tr(_error == null ? 'Load more' : 'Retry')),
                ],
              ),
            ),
    );
  }

  Widget _buildSeriesHeader() => Row(
    children: [
      IconButton(
        focusNode: _seriesBackFocus,
        tooltip: tr('Back'),
        onPressed: _backToRoot,
        icon: const Icon(Icons.arrow_back_rounded),
      ),
      Expanded(
        child: Text(
          _series?.title ?? '',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleMedium,
        ),
      ),
      if (_seasons.isNotEmpty || _seasonHasMore || _seasonError != null)
        DropdownButton<String>(
          focusNode: _seasonFocus,
          value: _season?.id,
          focusColor: Colors.transparent,
          isDense: true,
          dropdownColor: AppColors.panelHi,
          borderRadius: BorderRadius.circular(8),
          icon: const Icon(Icons.expand_more),
          items: [
            ..._seasons.map(
              (season) => DropdownMenuItem<String>(
                value: season.id,
                child: Text(
                  season.seasonNumber == null
                      ? season.title
                      : tr('Season {number}', {'number': season.seasonNumber!}),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            if (_seasonHasMore || _seasonError != null)
              DropdownMenuItem<String>(
                value: '__load_more_seasons__',
                child: Text(
                  tr(_seasonError == null ? 'Load more seasons' : 'Retry'),
                ),
              ),
          ],
          onChanged: _episodeLoading
              ? null
              : (id) {
                  if (id == '__load_more_seasons__') {
                    if (_seasonError != null) {
                      _retrySeriesEpisodeLoad();
                    } else {
                      unawaited(_loadMoreSeasons());
                    }
                  } else if (id != null) {
                    final selected = _seasons.where((item) => item.id == id);
                    if (selected.isNotEmpty) _selectSeason(selected.first);
                  }
                },
        ),
    ],
  );

  Widget _buildEpisodeList() => LayoutBuilder(
    builder: (context, constraints) {
      final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
      final extent = math.max(112.0, 110 * textScale);
      _episodeExtent = extent;
      return Focus(
        autofocus: true,
        focusNode: _episodeFocus,
        onFocusChange: (focused) {
          if (mounted) setState(() {});
          if (focused) _revealEpisodeSelection();
        },
        onKeyEvent: _handleEpisodeKey,
        child: ListView.builder(
          controller: _episodeScroll,
          scrollCacheExtent: const ScrollCacheExtent.pixels(0),
          itemExtent: extent,
          itemCount: _visibleEpisodes.length + (_episodeHasAction ? 1 : 0),
          itemBuilder: (_, index) => _buildEpisodeRow(
            index,
            width: constraints.maxWidth,
            textScale: textScale,
          ),
        ),
      );
    },
  );

  Widget _buildEpisodeRow(
    int index, {
    required double width,
    required double textScale,
  }) {
    final item = index < _visibleEpisodes.length
        ? _visibleEpisodes[index]
        : null;
    final enabled = item != null ? !_playing(item) : !_episodeLoading;
    final selected =
        enabled && _episodeFocus.hasFocus && _episodeSelected == index;
    final season = item?.seasonNumber ?? _season?.seasonNumber;
    final episode = item?.episodeNumber;
    final code = season != null && episode != null
        ? 'S${season.toString().padLeft(2, '0')}E${episode.toString().padLeft(2, '0')}'
        : episode == null
        ? null
        : tr('Episode {number}', {'number': episode});
    final duration = item?.durationSeconds;
    final details = [
      if (!enabled && item != null) tr('Currently playing') else code,
      if (duration != null) '${(duration / 60).ceil()} min',
    ].whereType<String>().join(' · ');
    final thumbnailWidth = math.max(76.0, math.min(148.0, width * 0.3));
    final thumbnailHeight = thumbnailWidth * 9 / 16;
    return Semantics(
      selected: selected,
      button: true,
      enabled: enabled,
      child: Material(
        color: selected ? AppColors.panelHi : AppColors.panel,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: selected
              ? const BorderSide(color: AppColors.accent, width: 2)
              : BorderSide(color: AppColors.line),
        ),
        clipBehavior: Clip.antiAlias,
        child: ExcludeFocus(
          child: InkWell(
            onTap: enabled
                ? () {
                    setState(() => _episodeSelected = index);
                    _episodeFocus.requestFocus();
                    _activateEpisode(index);
                  }
                : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              child: Row(
                children: [
                  SizedBox(
                    width: thumbnailWidth,
                    height: thumbnailHeight,
                    child: item == null
                        ? Icon(
                            _episodeError == null
                                ? Icons.add_rounded
                                : Icons.refresh,
                            color: AppColors.textLo,
                          )
                        : MediaThumbnail(
                            item: item,
                            width: thumbnailWidth,
                            height: thumbnailHeight,
                          ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item?.title ??
                              tr(_episodeError != null ? 'Retry' : 'Load more'),
                          maxLines: textScale >= 1.65 ? 3 : 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        if (details.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            details,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: AppColors.textLo,
                              fontSize: 12 * textScale,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    item == null
                        ? Icons.chevron_right_rounded
                        : Icons.play_arrow_rounded,
                    color: enabled ? AppColors.accent : AppColors.textLo,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
