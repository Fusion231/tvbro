import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';
import '../sources/source.dart';
import '../theme.dart';
import 'live_controller.dart';
import '../widgets/tv_text_field.dart';
import 'live_tab_view.dart';

class MultiViewSourceTabs extends StatefulWidget {
  const MultiViewSourceTabs({
    super.key,
    required this.active,
    required this.onSelected,
    this.tvFocus,
    this.moviesFocus,
    this.seriesFocus,
  });

  final ContentKind active;
  final ValueChanged<ContentKind> onSelected;
  final FocusNode? tvFocus;
  final FocusNode? moviesFocus;
  final FocusNode? seriesFocus;

  @override
  State<MultiViewSourceTabs> createState() => _MultiViewSourceTabsState();
}

class _MultiViewSourceTabsState extends State<MultiViewSourceTabs> {
  final _tvFocus = FocusNode(debugLabel: 'multiview.source-tv');
  final _moviesFocus = FocusNode(debugLabel: 'multiview.source-movies');
  final _seriesFocus = FocusNode(debugLabel: 'multiview.source-series');

  List<FocusNode> get _focusNodes => [
    widget.tvFocus ?? _tvFocus,
    widget.moviesFocus ?? _moviesFocus,
    widget.seriesFocus ?? _seriesFocus,
  ];

  @override
  void dispose() {
    _tvFocus.dispose();
    _moviesFocus.dispose();
    _seriesFocus.dispose();
    super.dispose();
  }

  KeyEventResult _handleKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final nodes = _focusNodes;
    final focused = nodes.indexWhere((node) => node.hasPrimaryFocus);
    if (focused == -1) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft && focused > 0) {
      nodes[focused - 1].requestFocus();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight &&
        focused + 1 < nodes.length) {
      nodes[focused + 1].requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final tabs = [
      (
        kind: ContentKind.live,
        label: tr('TV'),
        icon: Icons.live_tv_outlined,
        focus: widget.tvFocus ?? _tvFocus,
        key: 'multiview-picker-tv',
      ),
      (
        kind: ContentKind.movie,
        label: tr('Movies'),
        icon: Icons.movie_outlined,
        focus: widget.moviesFocus ?? _moviesFocus,
        key: 'multiview-picker-movies',
      ),
      (
        kind: ContentKind.series,
        label: tr('Series'),
        icon: Icons.video_library_outlined,
        focus: widget.seriesFocus ?? _seriesFocus,
        key: 'multiview-picker-series',
      ),
    ];

    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _handleKey,
      child: Row(
        children: [
          for (final tab in tabs)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: MergeSemantics(
                  child: Semantics(
                    button: true,
                    label: tab.label,
                    selected: widget.active == tab.kind,
                    onTap: () => widget.onSelected(tab.kind),
                    child: ExcludeSemantics(
                      child: SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          key: ValueKey(tab.key),
                          focusNode: tab.focus,
                          onPressed: () => widget.onSelected(tab.kind),
                          icon: Icon(tab.icon, size: 18),
                          label: Text(
                            tab.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          style: ButtonStyle(
                            backgroundColor: WidgetStatePropertyAll(
                              widget.active == tab.kind
                                  ? AppColors.accent.withValues(alpha: 0.12)
                                  : AppColors.panel,
                            ),
                            foregroundColor: WidgetStatePropertyAll(
                              widget.active == tab.kind
                                  ? AppColors.textHi
                                  : AppColors.textLo,
                            ),
                            side: WidgetStateBorderSide.resolveWith(
                              (states) => states.contains(WidgetState.focused)
                                  ? const BorderSide(
                                      color: AppColors.textHi,
                                      width: 2,
                                    )
                                  : BorderSide(
                                      color: widget.active == tab.kind
                                          ? AppColors.accent
                                          : AppColors.line,
                                      width: widget.active == tab.kind ? 2 : 1,
                                    ),
                            ),
                            padding: const WidgetStatePropertyAll(
                              EdgeInsets.symmetric(horizontal: 8, vertical: 12),
                            ),
                            minimumSize: const WidgetStatePropertyAll(
                              Size(0, 48),
                            ),
                            shape: const WidgetStatePropertyAll(
                              RoundedRectangleBorder(
                                borderRadius: BorderRadius.all(
                                  Radius.circular(12),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Keeps one remote focus target while rows are recycled below it.
class MultiViewCategoryList extends StatefulWidget {
  const MultiViewCategoryList({
    super.key,
    required this.categories,
    required this.selectedId,
    required this.focusNode,
    required this.rowKeyPrefix,
    required this.onSelect,
    required this.onFocusAbove,
  });

  final List<Category> categories;
  final String? selectedId;
  final FocusNode focusNode;
  final String rowKeyPrefix;
  final ValueChanged<String> onSelect;
  final VoidCallback onFocusAbove;

  @override
  State<MultiViewCategoryList> createState() => _MultiViewCategoryListState();
}

class _MultiViewCategoryListState extends State<MultiViewCategoryList> {
  static const _extent = 56.0;
  late int _cursor;
  late final ScrollController _scroll;
  bool _revealPending = false;

  @override
  void initState() {
    super.initState();
    _cursor = _activeIndex();
    _scroll = ScrollController(initialScrollOffset: _cursor * _extent);
  }

  int _activeIndex() {
    final selected = widget.categories.indexWhere(
      (item) => item.id == widget.selectedId,
    );
    return selected < 0 ? 0 : selected;
  }

  @override
  void didUpdateWidget(covariant MultiViewCategoryList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(widget.categories, oldWidget.categories)) return;
    final previous = oldWidget.categories.elementAtOrNull(_cursor)?.id;
    final index = widget.categories.indexWhere((item) => item.id == previous);
    _cursor = index < 0 ? 0 : index;
    _scheduleReveal();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _scheduleReveal() {
    if (_revealPending) return;
    _revealPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealPending = false;
      if (!mounted || !_scroll.hasClients) return;
      revealMultiViewRow(
        _scroll.position,
        _cursor * _extent,
        (_cursor + 1) * _extent,
      );
    });
  }

  KeyEventResult _handleKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent)
      return KeyEventResult.ignored;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowLeft:
        widget.onFocusAbove();
      case LogicalKeyboardKey.arrowUp:
        if (_cursor == 0) {
          widget.onFocusAbove();
        } else {
          setState(() => _cursor--);
          _scheduleReveal();
        }
      case LogicalKeyboardKey.arrowDown:
        if (_cursor + 1 < widget.categories.length) {
          setState(() => _cursor++);
          _scheduleReveal();
        }
      case LogicalKeyboardKey.enter:
      case LogicalKeyboardKey.numpadEnter:
      case LogicalKeyboardKey.select:
      case LogicalKeyboardKey.gameButtonA:
      case LogicalKeyboardKey.space:
        if (event is KeyDownEvent && _cursor < widget.categories.length) {
          widget.onSelect(widget.categories[_cursor].id);
        }
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: widget.focusNode,
    onFocusChange: (focused) {
      if (!mounted) return;
      setState(() {
        if (focused) _cursor = _activeIndex();
      });
      if (focused) _scheduleReveal();
    },
    onKeyEvent: _handleKey,
    child: ListView.builder(
      controller: _scroll,
      itemExtent: _extent,
      itemCount: widget.categories.length,
      itemBuilder: (_, index) {
        final category = widget.categories[index];
        final selected = category.id == widget.selectedId;
        final highlighted =
            index == _cursor && widget.focusNode.hasPrimaryFocus;
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Semantics(
            selected: selected,
            focused: highlighted,
            child: ExcludeFocus(
              child: OutlinedButton(
                key: ValueKey('${widget.rowKeyPrefix}${category.id}'),
                onPressed: () => widget.onSelect(category.id),
                style: OutlinedButton.styleFrom(
                  alignment: AlignmentDirectional.centerStart,
                  backgroundColor: selected
                      ? AppColors.accent.withValues(alpha: 0.12)
                      : AppColors.panel,
                  foregroundColor: AppColors.textHi,
                  side: BorderSide(
                    color: highlighted
                        ? AppColors.textHi
                        : selected
                        ? AppColors.accent
                        : AppColors.line,
                    width: highlighted ? 2 : 1,
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      selected ? Icons.check_rounded : Icons.folder_outlined,
                      size: 20,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        category.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
}

void revealMultiViewRow(
  ScrollPosition position,
  double top,
  double bottom, {
  double? maxOffset,
}) {
  final target = top < position.pixels
      ? top
      : bottom > position.pixels + position.viewportDimension
      ? bottom - position.viewportDimension
      : position.pixels;
  final offset = target
      .clamp(0.0, maxOffset ?? position.maxScrollExtent)
      .toDouble();
  if (offset != position.pixels) position.jumpTo(offset);
}

class MultiViewChannelPicker extends StatefulWidget {
  const MultiViewChannelPicker({
    super.key,
    required this.title,
    required this.channels,
    required this.categories,
    required this.favoriteIds,
    required this.now,
    required this.next,
    required this.categoryChannelIds,
    required this.playingChannelIds,
    required this.bottomSheet,
    this.guide,
    this.initialCategoryId,
    this.initialChannelId,
    this.initialFavoritesOnly = false,
    this.onPickMedia,
    this.onChoose,
    this.onDismiss,
    this.catalogLoading = false,
    this.catalogFailed = false,
  });

  final String title;
  final List<Channel> channels;
  final List<Category> categories;
  final Set<String> favoriteIds;
  final LiveController? guide;
  final Map<String, Programme> now;
  final Map<String, Programme> next;
  final Map<String, Set<String>> categoryChannelIds;
  final Set<String> playingChannelIds;
  final bool bottomSheet;
  final String? initialCategoryId;
  final String? initialChannelId;
  final bool initialFavoritesOnly;
  final FutureOr<void> Function(ContentKind)? onPickMedia;
  final ValueChanged<Channel>? onChoose;
  final VoidCallback? onDismiss;
  final bool catalogLoading;
  final bool catalogFailed;

  @override
  State<MultiViewChannelPicker> createState() => _MultiViewChannelPickerState();
}

class _MultiViewChannelPickerState extends State<MultiViewChannelPicker> {
  static const _channelPadding = EdgeInsets.fromLTRB(8, 2, 8, 12);
  final _search = TextEditingController();
  final _listFocus = FocusNode(debugLabel: 'multiview.channel-picker-list');
  final _closeFocus = FocusNode();
  final _searchFocus = FocusNode();
  final _tvFocus = FocusNode(debugLabel: 'multiview.picker-source-tv');
  final _moviesFocus = FocusNode();
  final _seriesFocus = FocusNode();
  final _activeCategoryFocus = FocusNode();
  final _favoritesFocus = FocusNode();
  final _categoryToggleFocus = FocusNode();
  final _categoryListFocus = FocusNode();
  final _scrollController = ScrollController();
  List<Channel> _visibleChannels = const [];
  List<int> _guideRowsBefore = const [0];
  String? _categoryId;
  bool _favoritesOnly = false;
  bool _categoriesExpanded = false;
  int _selectedIndex = 0;
  bool _closing = false;
  bool _revealPending = false;

  @override
  void initState() {
    super.initState();
    _favoritesOnly =
        widget.initialFavoritesOnly && widget.favoriteIds.isNotEmpty;
    _categoryId = _defaultCategoryId();
    _filterChannels(preferredId: widget.initialChannelId);
  }

  @override
  void didUpdateWidget(covariant MultiViewChannelPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.channels, widget.channels) ||
        !identical(oldWidget.categories, widget.categories) ||
        !identical(oldWidget.now, widget.now) ||
        !identical(oldWidget.categoryChannelIds, widget.categoryChannelIds) ||
        !identical(oldWidget.favoriteIds, widget.favoriteIds) ||
        !identical(oldWidget.playingChannelIds, widget.playingChannelIds)) {
      final previous = _visibleChannels.elementAtOrNull(_selectedIndex)?.id;
      if (!widget.categories.any((item) => item.id == _categoryId)) {
        _categoryId = _defaultCategoryId();
      }
      if (widget.categories.isEmpty) _categoriesExpanded = false;
      if (oldWidget.catalogLoading && widget.initialFavoritesOnly) {
        _favoritesOnly = widget.favoriteIds.isNotEmpty;
      }
      _filterChannels(preferredId: previous ?? widget.initialChannelId);
      _revealSelection();
    }
  }

  @override
  void dispose() {
    _search.dispose();
    _listFocus.dispose();
    _closeFocus.dispose();
    _searchFocus.dispose();
    _tvFocus.dispose();
    _moviesFocus.dispose();
    _seriesFocus.dispose();
    _activeCategoryFocus.dispose();
    _favoritesFocus.dispose();
    _categoryToggleFocus.dispose();
    _categoryListFocus.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  String? _defaultCategoryId() {
    final initial = widget.initialCategoryId;
    if (widget.categories.any((item) => item.id == initial)) return initial;
    final channelId = widget.initialChannelId;
    if (channelId != null) {
      final anchor = widget.channels
          .where((channel) => channel.id == channelId)
          .firstOrNull;
      for (final category in widget.categories) {
        if (widget.categoryChannelIds[category.id]?.contains(channelId) ??
            category.id == anchor?.categoryId)
          return category.id;
      }
    }
    return widget.categories.firstOrNull?.id;
  }

  void _filterChannels({String? preferredId}) {
    final query = _search.text.trim().toLowerCase();
    final groupMembers = widget.categoryChannelIds[_categoryId];
    _visibleChannels = widget.channels
        .where((channel) {
          final inFilter = _favoritesOnly
              ? widget.favoriteIds.contains(channel.id)
              : _categoryId == null ||
                    (groupMembers?.contains(channel.id) ??
                        channel.categoryId == _categoryId);
          return inFilter &&
              (query.isEmpty || channel.name.toLowerCase().contains(query));
        })
        .toList(growable: false);
    var guideCount = 0;
    _guideRowsBefore = [0];
    for (final channel in _visibleChannels) {
      if (widget.guide != null || widget.now.containsKey(channel.id)) guideCount++;
      _guideRowsBefore.add(guideCount);
    }
    _selectedIndex = preferredId == null
        ? -1
        : _visibleChannels.indexWhere((channel) => channel.id == preferredId);
    if (_selectedIndex < 0) {
      final first = _visibleChannels.indexWhere(
        (channel) => !widget.playingChannelIds.contains(channel.id),
      );
      _selectedIndex = first < 0 ? 0 : first;
    }
  }

  void _setCategory({String? id, bool favorites = false}) {
    final target = id ?? _categoryId;
    final wasExpanded = _categoriesExpanded;
    if (_categoryId == target && _favoritesOnly == favorites) {
      if (wasExpanded) {
        setState(() => _categoriesExpanded = false);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _listFocus.requestFocus();
        });
      }
      return;
    }
    setState(() {
      _categoryId = target;
      _favoritesOnly = favorites;
      _categoriesExpanded = false;
      _filterChannels();
    });
    if (wasExpanded) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _resetScroll();
        _listFocus.requestFocus();
      });
    } else {
      _resetScroll();
    }
  }

  void _onSearchChanged(String _) {
    setState(_filterChannels);
    _resetScroll();
  }

  void _resetScroll() {
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
  }

  KeyEventResult _handlePickerKey(FocusNode _, KeyEvent event) {
    final key = event.logicalKey;
    // Android also sends a platform Back action to the Navigator.
    if (key == LogicalKeyboardKey.escape ||
        (key == LogicalKeyboardKey.goBack &&
            defaultTargetPlatform != TargetPlatform.android)) {
      if (event is KeyUpEvent) {
        if (_categoriesExpanded) {
          _closeCategories();
        } else {
          _close();
        }
      }
      return KeyEventResult.handled;
    }
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final filters = [
      _activeCategoryFocus,
      _favoritesFocus,
      if (widget.categories.isNotEmpty) _categoryToggleFocus,
    ];
    final chip = filters.indexWhere((node) => node.hasPrimaryFocus);
    if (_tvFocus.hasPrimaryFocus ||
        _moviesFocus.hasPrimaryFocus ||
        _seriesFocus.hasPrimaryFocus) {
      switch (key) {
        case LogicalKeyboardKey.arrowLeft:
          if (_seriesFocus.hasPrimaryFocus) {
            _moviesFocus.requestFocus();
          } else if (_moviesFocus.hasPrimaryFocus) {
            _tvFocus.requestFocus();
          }
        case LogicalKeyboardKey.arrowRight:
          if (_tvFocus.hasPrimaryFocus) {
            _moviesFocus.requestFocus();
          } else if (_moviesFocus.hasPrimaryFocus) {
            _seriesFocus.requestFocus();
          }
        case LogicalKeyboardKey.arrowUp:
          _closeFocus.requestFocus();
        case LogicalKeyboardKey.arrowDown:
          _searchFocus.requestFocus();
        default:
          return KeyEventResult.ignored;
      }
    } else if (chip != -1) {
      switch (key) {
        case LogicalKeyboardKey.arrowLeft:
          if (chip > 0) filters[chip - 1].requestFocus();
        case LogicalKeyboardKey.arrowRight:
          if (chip + 1 < filters.length) filters[chip + 1].requestFocus();
        case LogicalKeyboardKey.arrowUp:
          _searchFocus.requestFocus();
        case LogicalKeyboardKey.arrowDown:
          (_categoriesExpanded ? _categoryListFocus : _listFocus)
              .requestFocus();
        default:
          return KeyEventResult.ignored;
      }
    } else if (_searchFocus.hasPrimaryFocus) {
      switch (key) {
        case LogicalKeyboardKey.arrowUp:
          (_moviesFocus.parent != null ? _moviesFocus : _closeFocus)
              .requestFocus();
        case LogicalKeyboardKey.arrowDown:
          if (!_focusCurrentCategory()) _listFocus.requestFocus();
        default:
          return KeyEventResult.ignored;
      }
    } else if (_closeFocus.hasPrimaryFocus &&
        key == LogicalKeyboardKey.arrowDown) {
      (_moviesFocus.parent != null ? _moviesFocus : _searchFocus)
          .requestFocus();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Category? get _selectedCategory {
    for (final category in widget.categories) {
      if (category.id == _categoryId) return category;
    }
    return null;
  }

  void _toggleCategories() {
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
    setState(() => _categoriesExpanded = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_categoriesExpanded) _categoryToggleFocus.requestFocus();
    });
  }

  bool _focusCurrentCategory() {
    final focus = _favoritesOnly ? _favoritesFocus : _activeCategoryFocus;
    if (focus.parent == null) return false;
    focus.requestFocus();
    return true;
  }

  void _onListFocusChanged(bool focused) {
    if (!mounted) return;
    setState(() {});
    if (!focused) return;
    _revealSelection();
  }

  KeyEventResult _handleListKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      _moveSelection(1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      if (!_moveSelection(-1) && !_focusCurrentCategory()) {
        _searchFocus.requestFocus();
      }
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      if (!_focusCurrentCategory()) _searchFocus.requestFocus();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      if (_moviesFocus.parent != null) _moviesFocus.requestFocus();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter ||
        event.logicalKey == LogicalKeyboardKey.select ||
        event.logicalKey == LogicalKeyboardKey.gameButtonA ||
        event.logicalKey == LogicalKeyboardKey.space) {
      final channels = _visibleChannels;
      if (event is KeyDownEvent && _selectedIndex < channels.length) {
        _choose(channels[_selectedIndex]);
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  bool _moveSelection(int direction) {
    final channels = _visibleChannels;
    var index = _selectedIndex;
    while (true) {
      index += direction;
      if (index < 0 || index >= channels.length) return false;
      if (widget.playingChannelIds.contains(channels[index].id)) continue;
      setState(() => _selectedIndex = index);
      _revealSelection();
      return true;
    }
  }

  void _revealSelection() {
    if (_revealPending) return;
    _revealPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealPending = false;
      final index = _selectedIndex;
      final total = _visibleChannels.length;
      if (!mounted ||
          !_listFocus.hasPrimaryFocus ||
          !_scrollController.hasClients ||
          index >= total)
        return;
      final media = MediaQuery.of(context);
      final metrics = LiveLayoutMetrics.forSize(
        media.size,
        textScale: media.textScaler.scale(1),
      );
      final position = _scrollController.position;
      final plain = metrics.channelRowExtent(false);
      final extra = metrics.channelRowExtent(true) - plain;
      double rowTop(int row) =>
          _channelPadding.top +
          row * (plain + 1) +
          _guideRowsBefore[row] * extra;
      final maximum =
          (rowTop(total) -
                  1 +
                  _channelPadding.bottom -
                  position.viewportDimension)
              .clamp(0.0, double.infinity)
              .toDouble();
      revealMultiViewRow(
        position,
        rowTop(index),
        rowTop(index + 1) - 1,
        maxOffset: maximum,
      );
    });
  }

  void _choose(Channel channel) {
    if (_closing || widget.playingChannelIds.contains(channel.id)) return;
    _closing = true;
    if (widget.onChoose case final choose?) {
      choose(channel);
    } else {
      Navigator.of(context).pop(channel);
    }
  }

  Future<void> _pickMedia(ContentKind kind) async {
    final pick = widget.onPickMedia;
    if (_closing || pick == null) return;
    _closing = true;
    try {
      await pick(kind);
    } finally {
      if (mounted) _closing = false;
    }
  }

  void _close() {
    if (_closing) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    _closing = true;
    if (widget.onDismiss case final dismiss?) {
      dismiss();
    } else {
      Navigator.of(context).pop<Channel>();
    }
  }

  Widget _categoryChip({
    required Key key,
    required FocusNode focusNode,
    required String label,
    required bool selected,
    required VoidCallback onSelected,
  }) => ChoiceChip(
    key: key,
    focusNode: focusNode,
    label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
    selected: selected,
    side: WidgetStateBorderSide.resolveWith(
      (states) => states.contains(WidgetState.focused)
          ? const BorderSide(color: AppColors.textHi, width: 2)
          : BorderSide(color: selected ? AppColors.accent : AppColors.line),
    ),
    onSelected: (_) => onSelected(),
  );

  Widget _categoryToggle() {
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
              key: const ValueKey('multiview-category-toggle'),
              focusNode: _categoryToggleFocus,
              onPressed: _toggleCategories,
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
                minimumSize: const WidgetStatePropertyAll(Size(0, 48)),
                padding: const WidgetStatePropertyAll(
                  EdgeInsets.symmetric(horizontal: 14),
                ),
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

  Widget _categoryList() => MultiViewCategoryList(
    key: const ValueKey('multiview-category-list'),
    categories: widget.categories,
    selectedId: _categoryId,
    focusNode: _categoryListFocus,
    rowKeyPrefix: 'multiview-category-',
    onSelect: (id) => _setCategory(id: id),
    onFocusAbove: _categoryToggleFocus.requestFocus,
  );

  final _guideRows = <String>{};

  void _requestGuide(LiveController guide, String id) {
    if (_guideRows.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        final ids = _guideRows.toList();
        _guideRows.clear();
        if (await guide.ensureEpgForChannels(ids) && mounted) {
          setState(() {});
        }
      });
    }
    _guideRows.add(id);
  }

  Widget _channelList(LiveLayoutMetrics metrics) {
    if (widget.catalogLoading) {
      return Center(
        child: CircularProgressIndicator(semanticsLabel: tr('Loading')),
      );
    }
    if (widget.catalogFailed) {
      return Center(child: Text(tr('Could not load channels.')));
    }
    final channels = _visibleChannels;
    if (channels.isEmpty) {
      return Center(child: Text(tr('No matching channels')));
    }
    return ListView.separated(
      controller: _scrollController,
      padding: _channelPadding,
      itemCount: channels.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final channel = channels[index];
        final playing = widget.playingChannelIds.contains(channel.id);
        final guide = widget.guide;
        if (guide != null) _requestGuide(guide, channel.id);
        final epg = guide?.epgForChannel(channel.id);
        final current = epg?.now ?? widget.now[channel.id];
        return KeyedSubtree(
          key: ValueKey('multiview-channel-${channel.id}'),
          child: SizedBox(
            height: metrics.channelRowExtent(guide != null || current != null),
            child: LiveChannelRow(
              channel: channel,
              now: current,
              next: epg?.next ?? widget.next[channel.id],
              favorite: widget.favoriteIds.contains(channel.id),
              enabled: !playing,
              position: index + 1,
              total: channels.length,
              metrics: metrics,
              cursor: index == _selectedIndex,
              listFocused: _listFocus.hasPrimaryFocus,
              showChannelNumber: true,
              onTap: () => _choose(channel),
              stateLabel: playing ? tr('Currently playing') : null,
              trailing: playing
                  ? _playingMarker()
                  : const Icon(Icons.play_arrow_rounded),
            ),
          ),
        );
      },
    );
  }

  Widget _playingMarker() => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Tooltip(
        message: tr('Currently playing'),
        child: const Icon(
          Icons.check_rounded,
          color: AppColors.accent,
          size: 20,
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final metrics = LiveLayoutMetrics.forSize(
      media.size,
      textScale: media.textScaler.scale(1),
    );
    final compactIme =
        media.viewInsets.bottom > 0 &&
        media.size.height - media.viewInsets.bottom < 280;
    return PopScope<void>(
      canPop: !_categoriesExpanded,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _categoriesExpanded) _closeCategories();
      },
      child: Focus(
        canRequestFocus: false,
        onKeyEvent: _handlePickerKey,
        child: Material(
          color: AppColors.panel,
          shape: widget.bottomSheet
              ? const RoundedRectangleBorder(
                  borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
                )
              : null,
          clipBehavior: Clip.antiAlias,
          child: SafeArea(
            top: !widget.bottomSheet,
            left: !widget.bottomSheet,
            right: !widget.bottomSheet,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.bottomSheet && !compactIme)
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        margin: const EdgeInsets.only(bottom: 12),
                        decoration: BoxDecoration(
                          color: AppColors.textLo.withValues(alpha: 0.6),
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          widget.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleLarge
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                      ),
                      IconButton(
                        key: const ValueKey('multiview-picker-close'),
                        focusNode: _closeFocus,
                        tooltip: tr('Close picker'),
                        onPressed: _close,
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  if (widget.onPickMedia != null && !compactIme)
                    MultiViewSourceTabs(
                      active: ContentKind.live,
                      onSelected: (kind) {
                        if (kind != ContentKind.live)
                          unawaited(_pickMedia(kind));
                      },
                      tvFocus: _tvFocus,
                      moviesFocus: _moviesFocus,
                      seriesFocus: _seriesFocus,
                    ),
                  TvTextField(
                    key: const ValueKey('multiview-channel-search'),
                    controller: _search,
                    cellFocusNode: _searchFocus,
                    textInputAction: TextInputAction.search,
                    prefixIcon: const Icon(Icons.search),
                    hintText: tr('Search channels'),
                    onChanged: _onSearchChanged,
                    onSubmitted: (_) => _listFocus.requestFocus(),
                  ),
                  if (!compactIme) ...[
                    const SizedBox(height: 10),
                    Row(
                      mainAxisAlignment: widget.categories.isEmpty
                          ? MainAxisAlignment.start
                          : MainAxisAlignment.spaceBetween,
                      children: [
                        Flexible(
                          flex: 4,
                          child: _categoryChip(
                            key: const ValueKey('multiview-category-active'),
                            focusNode: _activeCategoryFocus,
                            label: _selectedCategory?.title ?? tr('TV'),
                            selected: !_favoritesOnly,
                            onSelected: () => _setCategory(),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          flex: 3,
                          child: _categoryChip(
                            key: const ValueKey('multiview-category-favorites'),
                            focusNode: _favoritesFocus,
                            label: tr('Favorites'),
                            selected: _favoritesOnly,
                            onSelected: () => _setCategory(favorites: true),
                          ),
                        ),
                        if (widget.categories.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          Flexible(flex: 4, child: _categoryToggle()),
                        ],
                      ],
                    ),
                  ],
                  const Divider(height: 16),
                  Expanded(
                    child: _categoriesExpanded
                        ? _categoryList()
                        : Focus(
                            focusNode: _listFocus,
                            autofocus: true,
                            onFocusChange: _onListFocusChanged,
                            onKeyEvent: _handleListKey,
                            child: _channelList(metrics),
                          ),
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
