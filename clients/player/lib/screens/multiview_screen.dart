import 'dart:math' as math;

import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../data/device_class.dart';
import '../l10n/app_localizations.dart';
import '../player/aspect_mode.dart';
import '../player/multiview_controller.dart';
import '../player/multiview_pane_controls.dart';
import '../player/multiview_session.dart';
import '../sources/source.dart';
import '../theme.dart';
import 'live_controller.dart';
import 'multiview_channel_picker.dart';

typedef MultiViewLiveCatalog = ({
  List<Channel> channels,
  List<Category> categories,
  Set<String> favoriteIds,
  Map<String, Programme> now,
  Map<String, Programme> next,
});

typedef MultiViewRestoredItem = ({MultiViewItem item, List<MediaItem> episodes});

class MultiViewScreen extends StatefulWidget {
  final MultiViewController controller;
  final List<Channel> channels;
  final List<Category> categories;
  final Set<String> favoriteIds;
  final LiveController? guide;
  final Map<String, Programme> now;
  final Map<String, Programme> next;
  final Map<String, Set<String>> categoryChannelIds;
  final String? initialCategoryId;
  final String? initialChannelId;
  final bool initialFavoritesOnly;
  final bool startEmpty;
  final bool openFirstPicker;
  final ({MultiViewItem item, Duration? resumeFrom, StreamInfo? stream})?
  initialPlayback;
  final List<MediaItem> initialEpisodes;
  final MultiViewSavedSession? savedSession;
  final Map<int, MultiViewRestoredItem> restoredItems;
  final Future<void> Function(MultiViewSavedSession session)? onSaveSession;
  final Future<bool> Function()? onAskBeforeRestore;
  final Future<MultiViewLiveCatalog> Function()? loadLiveCatalog;
  final Future<MediaItem?> Function(
    BuildContext context,
    ContentKind kind,
    Set<(ContentKind, String)> playingItems,
    void Function(MediaItem selected, List<MediaItem> episodes)
    onEpisodeSelected,
  )?
  pickMedia;

  const MultiViewScreen({
    super.key,
    required this.controller,
    required this.channels,
    this.categories = const [],
    this.favoriteIds = const {},
    this.now = const {},
    this.next = const {},
    this.categoryChannelIds = const {},
    this.guide,
    this.initialCategoryId,
    this.initialChannelId,
    this.initialFavoritesOnly = false,
    this.startEmpty = false,
    this.openFirstPicker = false,
    this.initialPlayback,
    this.initialEpisodes = const [],
    this.savedSession,
    this.restoredItems = const {},
    this.onSaveSession,
    this.onAskBeforeRestore,
    this.loadLiveCatalog,
    this.pickMedia,
  });

  @override
  State<MultiViewScreen> createState() => _MultiViewScreenState();
}

class _MultiViewScreenState extends State<MultiViewScreen>
    with WidgetsBindingObserver {
  static const _androidSystemUi = MethodChannel('iptvs/device');
  static const _remoteActivation = {
    SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
    SingleActivator(LogicalKeyboardKey.gameButtonA): ActivateIntent(),
  };

  final _panelFocus = List.generate(2, (_) => FocusNode());
  final _soundFocus = List.generate(2, (_) => FocusNode());
  final _paneChangeFocus = List.generate(2, (_) => FocusNode());
  final _backFocus = FocusNode();
  final _layoutFocus = FocusNode();
  final _restorePreferenceFocus = FocusNode();
  final _windowFullscreenFocus = FocusNode();
  final _fullscreenFocus = List.generate(2, (_) => FocusNode());
  final _aspectFocus = List.generate(2, (_) => FocusNode());
  final _transportEntry = List.generate(
    2,
    (slot) => FocusNode(debugLabel: 'multiview.play-$slot'),
  );
  final _transportScope = List.generate(
    2,
    (slot) => FocusNode(debugLabel: 'multiview.transport-$slot'),
  );
  final _lastItems = <int, MultiViewItem>{};
  final _reloadTimers = <int, Timer>{};
  final _paneEpisodes = <int, List<MediaItem>>{};
  final _paneAspect = <int, int>{};
  MultiViewLiveCatalog? _liveCatalog;
  Future<void>? _nativeFullscreenChange;
  Timer? _imeHideTimer;
  Timer? _controlsTimer;
  double _lastViewInsetBottom = 0;
  int _selectedSlot = 0;
  int? _fullscreenSlot;
  int? _openingSlot;
  int? _failedSlot;
  String? _openError;
  bool _pickerOpen = false;
  bool _transitioning = false;
  bool _leaving = false;
  bool _nativeFullscreenActive = false;
  bool _routeDisposed = false;
  bool _equalLayout = true;
  bool _controlsVisible = true;
  late bool _offerAskBeforeRestore = widget.onAskBeforeRestore != null;

  bool get _hasWindowFullscreen => !isTelevision;

  @override
  void initState() {
    super.initState();
    if (widget.initialEpisodes.isNotEmpty) {
      _paneEpisodes[0] = widget.initialEpisodes;
    }
    final saved = widget.restoredItems.isEmpty ? null : widget.savedSession;
    if (saved != null) {
      _equalLayout = saved.equalLayout;
      _selectedSlot = widget.restoredItems.containsKey(saved.audioSlot)
          ? saved.audioSlot!
          : widget.restoredItems.keys.first;
      for (final entry in widget.restoredItems.entries) {
        _paneAspect[entry.key] = saved.panes[entry.key]!.aspect;
        if (entry.value.episodes.isNotEmpty) {
          _paneEpisodes[entry.key] = entry.value.episodes;
        }
      }
    }
    WidgetsBinding.instance.addObserver(this);
    widget.controller.addListener(_scheduleFailedPanes);
    _lastViewInsetBottom = _viewInsetBottom;
    for (var slot = 0; slot < _panelFocus.length; slot++) {
      final item = widget.controller.itemAt(slot);
      if (item != null) _lastItems[slot] = item;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _showControls();
      if (saved != null) {
        unawaited(_restoreSession(saved));
      } else if (widget.initialPlayback case final initial?) {
        unawaited(
          _startItem(
            0,
            initial.item,
            resumeFrom: initial.resumeFrom,
            stream: initial.stream,
          ).then((_) {
            if (mounted &&
                !widget.startEmpty &&
                widget.controller.itemAt(0) != null &&
                widget.controller.itemAt(1) == null) {
              unawaited(_openPicker(1));
            }
          }),
        );
      } else if (widget.openFirstPicker &&
          widget.controller.itemAt(0) == null) {
        unawaited(_openPicker(0));
      } else if (!widget.startEmpty && widget.controller.itemAt(1) == null) {
        unawaited(_openPicker(1));
      } else if (isTelevision) {
        _focusPane(0);
      }
    });
  }

  @override
  void dispose() {
    _routeDisposed = true;
    _imeHideTimer?.cancel();
    _controlsTimer?.cancel();
    widget.controller.removeListener(_scheduleFailedPanes);
    for (final timer in _reloadTimers.values) {
      timer.cancel();
    }
    unawaited(_restoreNativeFullscreenAfterChange());
    WidgetsBinding.instance.removeObserver(this);
    for (final node in [
      ..._panelFocus,
      ..._soundFocus,
      ..._paneChangeFocus,
      ..._fullscreenFocus,
      ..._aspectFocus,
      ..._transportEntry,
      ..._transportScope,
      _backFocus,
      _layoutFocus,
      _restorePreferenceFocus,
      _windowFullscreenFocus,
    ]) {
      node.dispose();
    }
    super.dispose();
  }

  Future<void> _restoreSession(MultiViewSavedSession saved) async {
    // The first player to start owns audio. Open the saved audio pane first.
    for (final slot in [_selectedSlot, 1 - _selectedSlot]) {
      if (!mounted || _leaving) return;
      if (widget.restoredItems[slot] case final restored?) {
        await _startItem(
          slot,
          restored.item,
          resumeFrom: saved.panes[slot]!.resumeFrom,
          automatic: true,
        );
      }
    }
    if (mounted && !_leaving && isTelevision) _focusPane(_selectedSlot);
  }

  Future<void> _askBeforeRestore() async {
    final changed = await widget.onAskBeforeRestore!();
    if (!mounted || !changed) return;
    if (_restorePreferenceFocus.hasFocus) _layoutFocus.requestFocus();
    setState(() => _offerAskBeforeRestore = false);
  }

  double get _viewInsetBottom =>
      WidgetsBinding
          .instance
          .platformDispatcher
          .implicitView
          ?.viewInsets
          .bottom ??
      0;

  @override
  void didChangeMetrics() {
    final insetBottom = _viewInsetBottom;
    final imeClosed = _lastViewInsetBottom > 0 && insetBottom == 0;
    _lastViewInsetBottom = insetBottom;
    if (!imeClosed ||
        !_nativeFullscreenActive ||
        defaultTargetPlatform != TargetPlatform.android ||
        isTelevision) {
      return;
    }
    _imeHideTimer?.cancel();
    _imeHideTimer = Timer(const Duration(milliseconds: 250), () {
      _imeHideTimer = null;
      if (!mounted || _routeDisposed || !_nativeFullscreenActive) return;
      if (_viewInsetBottom == 0 && _nativeFullscreenChange == null) {
        unawaited(_setNativeFullscreen(true));
      }
    });
  }

  Future<void> _toggleNativeFullscreen() async {
    if (_nativeFullscreenChange != null) return;
    final change = _changeNativeFullscreen(!_nativeFullscreenActive);
    _nativeFullscreenChange = change;
    await change;
    _nativeFullscreenChange = null;
  }

  Future<void> _changeNativeFullscreen(bool active) async {
    _imeHideTimer?.cancel();
    try {
      if (await _setNativeFullscreen(active)) {
        if (_routeDisposed) {
          _nativeFullscreenActive = active;
        } else {
          setState(() => _nativeFullscreenActive = active);
        }
      }
    } catch (_) {}
  }

  Future<void> _restoreNativeFullscreenAfterChange() async {
    await _nativeFullscreenChange;
    if (_nativeFullscreenActive) await _changeNativeFullscreen(false);
  }

  Future<bool> _setNativeFullscreen(bool fullscreen) async {
    if (defaultTargetPlatform == TargetPlatform.windows) {
      await (fullscreen
          ? defaultEnterNativeFullscreen()
          : defaultExitNativeFullscreen());
      return true;
    }
    if (defaultTargetPlatform == TargetPlatform.android && !isTelevision) {
      try {
        return await _androidSystemUi.invokeMethod<bool>(
              'setMultiViewFullscreen',
              fullscreen,
            ) ??
            false;
      } catch (_) {
        return false;
      }
    }
    return false;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        widget.controller.itemAt(0) != null &&
        widget.controller.itemAt(1) != null) {
      unawaited(_recheckAccess());
    }
  }

  Future<void> _recheckAccess() async {
    if (!await widget.controller.hasActiveAccess()) {
      _reloadTimers.remove(1)?.cancel();
      try {
        await widget.controller.closeSlot(1);
      } catch (_) {
        if (!mounted) return;
        setState(() {
          _failedSlot = 1;
          _openError = tr('Could not close the other channel. Try again.');
        });
        return;
      }
      if (!mounted) return;
      setState(() {
        _lastItems.remove(1);
        if (_fullscreenSlot == 1) {
          _fullscreenSlot = 0;
          _selectedSlot = 0;
        }
        _failedSlot = 1;
        _openError = tr(
          'MultiView access is no longer available. The first channel is still playing.',
        );
      });
    }
  }

  bool get _busy =>
      _openingSlot != null ||
      widget.controller.opening ||
      _pickerOpen ||
      _transitioning ||
      _leaving;

  void _showControls() {
    if (_routeDisposed) return;
    if (!_controlsVisible) setState(() => _controlsVisible = true);
    _controlsTimer?.cancel();
    _controlsTimer = Timer(const Duration(seconds: 4), () {
      if (_transportScope[_selectedSlot].hasFocus) _focusPane(_selectedSlot);
      setState(() => _controlsVisible = false);
    });
  }

  void _selectPanel(int slot) {
    if (_selectedSlot == slot) return;
    setState(() => _selectedSlot = slot);
  }

  KeyEventResult _handleRootKey(FocusNode _, KeyEvent event) {
    final key = event.logicalKey;
    final controlsWereHidden = !_controlsVisible;
    if (event is KeyDownEvent || event is KeyRepeatEvent) _showControls();
    // Android delivers Back to PopScope even when a remote emits a key event.
    if (key == LogicalKeyboardKey.escape ||
        (key == LogicalKeyboardKey.goBack &&
            defaultTargetPlatform != TargetPlatform.android)) {
      if (event is KeyUpEvent) unawaited(_handleBack());
      return KeyEventResult.handled;
    }

    final focus = FocusManager.instance.primaryFocus;
    if (key == LogicalKeyboardKey.mediaPlayPause ||
        key == LogicalKeyboardKey.mediaPlay ||
        key == LogicalKeyboardKey.mediaPause) {
      final player = widget.controller.playerAt(_selectedSlot);
      if (event is KeyDownEvent && !_busy && player != null) {
        final action = switch (key) {
          LogicalKeyboardKey.mediaPlay => player.play(),
          LogicalKeyboardKey.mediaPause => player.pause(),
          _ => player.playOrPause(),
        };
        unawaited(action.catchError((Object _) {}));
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.gameButtonA ||
        key == LogicalKeyboardKey.space) {
      if (controlsWereHidden || event is KeyRepeatEvent) {
        return KeyEventResult.handled;
      }
      final slot = _panelFocus.indexWhere((node) => node == focus);
      if (slot < 0 || event is! KeyDownEvent) return KeyEventResult.ignored;
      if (_busy) return KeyEventResult.handled;
      if (_lastItems[slot] case final item?
          when widget.controller.errorAt(slot) == MultiViewOpenStatus.ended) {
        unawaited(_startItem(slot, item));
      } else if (_soundFocus[slot].parent != null) {
        _focusTransport(slot);
      } else {
        unawaited(_openPicker(slot));
      }
      return KeyEventResult.handled;
    }

    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (key != LogicalKeyboardKey.arrowUp &&
        key != LogicalKeyboardKey.arrowDown &&
        key != LogicalKeyboardKey.arrowLeft &&
        key != LogicalKeyboardKey.arrowRight) {
      return KeyEventResult.ignored;
    }
    if (!_busy || (isTelevision && !_pickerOpen && !_leaving)) {
      if (_transportScope[_selectedSlot].hasFocus) {
        if (key == LogicalKeyboardKey.arrowUp) {
          _focusPane(_selectedSlot);
        } else if (key == LogicalKeyboardKey.arrowDown) {
          if (_panelsStacked && _fullscreenSlot == null && _selectedSlot == 0) {
            _focusPane(1);
          }
        } else {
          return KeyEventResult.ignored;
        }
      } else {
        _moveFocus(focus, key);
      }
    }
    return KeyEventResult.handled;
  }

  void _focusTransport(int slot) {
    unawaited(_enableAudio(slot));
    final focus = _transportEntry[slot];
    if (focus.parent == null) return;
    if (focus.canRequestFocus) {
      focus.requestFocus();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _selectedSlot == slot) focus.requestFocus();
      });
    }
  }

  bool get _panelsStacked =>
      _equalLayout && MediaQuery.orientationOf(context) == Orientation.portrait;

  void _focusPane(int slot) {
    if (!isTelevision) {
      _panelFocus[slot].requestFocus();
      return;
    }
    final change = _paneChangeFocus[slot];
    (change.parent != null && change.canRequestFocus ? change : _backFocus)
        .requestFocus();
  }

  void _moveTelevisionFocus(FocusNode? focus, LogicalKeyboardKey key) {
    if (key == LogicalKeyboardKey.arrowUp) {
      _backFocus.requestFocus();
      return;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      if (!_equalLayout && _fullscreenSlot == null) {
        if (focus == _layoutFocus || _panelFocus[0].hasFocus) {
          _focusPane(1);
          return;
        }
        if (focus == _backFocus) {
          if (_transportEntry[0].parent != null) {
            _focusTransport(0);
          } else {
            _focusPane(0);
          }
          return;
        }
      }
      if (_transportEntry[_selectedSlot].parent != null) {
        _focusTransport(_selectedSlot);
      } else if (_panelsStacked &&
          _fullscreenSlot == null &&
          _selectedSlot == 0) {
        _focusPane(1);
      } else {
        _focusPane(_selectedSlot);
      }
      return;
    }

    final buttons = [
      _backFocus,
      _layoutFocus,
      _restorePreferenceFocus,
      for (final slot in [0, 1])
        if (_fullscreenSlot == null || _fullscreenSlot == slot) ...[
          _paneChangeFocus[slot],
          _soundFocus[slot],
          _fullscreenFocus[slot],
          _aspectFocus[slot],
        ],
    ].where((node) => node.parent != null && node.canRequestFocus).toList();
    final actualIndex = focus == null ? -1 : buttons.indexOf(focus);
    final index = actualIndex < 0
        ? buttons.indexOf(_paneChangeFocus[_selectedSlot])
        : actualIndex;
    final next = index + (key == LogicalKeyboardKey.arrowLeft ? -1 : 1);
    if (index < 0) {
      _focusPane(_selectedSlot);
    } else if (next >= 0 && next < buttons.length) {
      buttons[next].requestFocus();
    }
  }

  void _moveFocus(FocusNode? focus, LogicalKeyboardKey key) {
    if (isTelevision) {
      _moveTelevisionFocus(focus, key);
      return;
    }
    const up = LogicalKeyboardKey.arrowUp;
    const down = LogicalKeyboardKey.arrowDown;
    const left = LogicalKeyboardKey.arrowLeft;
    const right = LogicalKeyboardKey.arrowRight;
    final panel = _panelFocus[_selectedSlot];
    final stacked = _panelsStacked;
    final split = _fullscreenSlot == null;

    if (focus == panel) {
      switch (key) {
        case up:
          (split && stacked && _selectedSlot == 1 ? _panelFocus[0] : _backFocus)
              .requestFocus();
        case down:
          if (split && stacked && _selectedSlot == 0) {
            _panelFocus[1].requestFocus();
          } else if (_transportEntry[_selectedSlot].parent != null) {
            _transportEntry[_selectedSlot].requestFocus();
          }
        case left:
          if (split && !stacked && _selectedSlot == 1) {
            _panelFocus[0].requestFocus();
          } else if (_soundFocus[_selectedSlot].parent != null) {
            _soundFocus[_selectedSlot].requestFocus();
          } else {
            _paneChangeFocus[_selectedSlot].requestFocus();
          }
        case right:
          if (split && !stacked && _selectedSlot == 0) {
            _panelFocus[1].requestFocus();
          } else {
            _paneChangeFocus[_selectedSlot].requestFocus();
          }
      }
    } else if (focus == _backFocus ||
        focus == _layoutFocus ||
        focus == _restorePreferenceFocus ||
        focus == _windowFullscreenFocus) {
      if (key == down) {
        _focusPane(
          focus == _layoutFocus && split && !_equalLayout ? 1 : _selectedSlot,
        );
      }
      if (key == left || key == right) {
        final buttons = [
          _backFocus,
          if (split) _layoutFocus,
          if (split && _offerAskBeforeRestore) _restorePreferenceFocus,
          if (_hasWindowFullscreen) _windowFullscreenFocus,
        ];
        final next = buttons.indexOf(focus!) + (key == left ? -1 : 1);
        if (next >= 0 && next < buttons.length) buttons[next].requestFocus();
      }
    } else {
      final sound = _soundFocus[_selectedSlot];
      final fullscreen = _fullscreenFocus[_selectedSlot];
      final aspect = _aspectFocus[_selectedSlot];
      final change = _paneChangeFocus[_selectedSlot];
      if (focus == sound && key == right) {
        fullscreen.requestFocus();
      } else if (focus == sound && key == left) {
        change.requestFocus();
      } else if (focus == fullscreen && key == left) {
        sound.requestFocus();
      } else if (focus == fullscreen && key == right) {
        aspect.requestFocus();
      } else if (focus == aspect && key == left) {
        fullscreen.requestFocus();
      } else if (focus == change && key == right && sound.parent != null) {
        sound.requestFocus();
      } else {
        panel.requestFocus();
      }
    }
  }

  void _exitPanelFullscreen() {
    final slot = _fullscreenSlot!;
    setState(() => _fullscreenSlot = null);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusPane(slot);
    });
  }

  Future<void> _handleBack() async {
    if (_leaving ||
        _transitioning ||
        _pickerOpen ||
        _nativeFullscreenChange != null) {
      return;
    }
    if (_transportScope[_selectedSlot].hasFocus) {
      _focusPane(_selectedSlot);
      return;
    }
    if (_fullscreenSlot != null) {
      _exitPanelFullscreen();
      return;
    }
    if (_nativeFullscreenActive) {
      await _toggleNativeFullscreen();
      return;
    }
    final keepSlot = _openingSlot != null
        ? 1 - _openingSlot!
        : widget.controller.itemAt(0) != null
        ? 0
        : 1;
    await _leaveToLive(keepSlot);
  }

  Future<void> _leaveToLive(int keepSlot) async {
    if (_leaving) return;
    setState(() => _leaving = true);
    try {
      final session = widget.onSaveSession == null ? null : _captureSession();
      if (session != null) await widget.onSaveSession!(session);
      if (!mounted) return;
      // The launcher bounds its wait for transport cleanup before restoring preview.
      unawaited(
        widget.controller.closeSlot(1 - keepSlot).catchError((Object _) {}),
      );
      Navigator.of(context).pop<int>(keepSlot);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _leaving = false;
        _openError = tr(
          'Could not close the other channel. Try again or return to MultiView.',
        );
      });
    }
  }

  MultiViewSavedSession? _captureSession() {
    final controller = widget.controller;
    final panes = List<MultiViewSavedPane?>.generate(2, (slot) {
      final item = controller.itemAt(slot);
      if (slot == _openingSlot || item == null || item.id.contains('://')) {
        return null;
      }
      return (
        kind: item.kind,
        id: item.id,
        aspect: _aspectIndex(slot),
        resumeFrom: item.media != null
            ? controller.playerAt(slot)?.state.position
            : null,
      );
    });
    if (panes.every((pane) => pane == null)) return null;
    return MultiViewSavedSession(
      panes: panes,
      equalLayout: _equalLayout,
      audioSlot: controller.audioSlot,
    );
  }

  Future<void> _openPicker(int slot) async {
    if (_busy) return;
    _selectPanel(slot);
    final current = widget.controller.channelAt(slot);
    final other = widget.controller.channelAt(1 - slot);
    final playingChannelIds = {
      if (current != null) current.id,
      if (other != null) other.id,
    };
    if (widget.pickMedia == null &&
        widget.loadLiveCatalog == null &&
        !widget.channels.any(
          (channel) => !playingChannelIds.contains(channel.id),
        )) {
      setState(() {
        _failedSlot = slot;
        _openError = tr('No other channels are available.');
      });
      return;
    }

    final origin = FocusManager.instance.primaryFocus;
    setState(() => _pickerOpen = true);
    MultiViewItem? selected;
    try {
      selected = await _showChannelPicker(slot, playingChannelIds);
    } finally {
      if (mounted) {
        setState(() => _pickerOpen = false);
        _showControls();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
          if (selected == null &&
              origin != null &&
              origin.parent != null &&
              origin.canRequestFocus) {
            origin.requestFocus();
          } else {
            _focusPane(slot);
          }
        });
      }
    }
    if (selected == null || !mounted) return;
    await _startItem(slot, selected);
  }

  Future<MultiViewItem?> _showChannelPicker(
    int slot,
    Set<String> playingChannelIds,
  ) {
    final onRight = slot == 1;
    final current = widget.controller.itemAt(slot);
    final anchor = current?.channel ?? _lastItems[slot]?.channel;
    final fromTv = anchor == null || anchor.id == widget.initialChannelId;
    final title = widget.pickMedia != null
        ? tr('Choose what to play')
        : current == null
        ? tr(slot == 1 ? 'Add second channel' : 'Choose channel')
        : tr(slot == 0 ? 'Change first channel' : 'Change second channel');
    late final catalog = widget.loadLiveCatalog?.call().then((data) {
      _liveCatalog = data;
      return data;
    });
    final pickMedia = widget.pickMedia;
    final drawerNavigator = GlobalKey<NavigatorState>();
    return showGeneralDialog<MultiViewItem>(
      context: context,
      barrierDismissible: true,
      barrierLabel: tr('Close picker'),
      barrierColor: AppColors.ink.withValues(alpha: 0.18),
      transitionDuration: const Duration(milliseconds: 180),
      pageBuilder: (dialogContext, _, _) => LayoutBuilder(
        builder: (_, constraints) {
          final width = constraints.maxWidth;
          final drawerWidth = math.min(width, math.max(380.0, width / 2));
          final outerNavigator = Navigator.of(dialogContext);
          return Align(
            alignment: onRight ? Alignment.centerRight : Alignment.centerLeft,
            child: SizedBox(
              width: drawerWidth,
              height: constraints.maxHeight,
              child: ClipRRect(
                borderRadius: onRight
                    ? const BorderRadius.horizontal(left: Radius.circular(12))
                    : const BorderRadius.horizontal(right: Radius.circular(12)),
                child: NavigatorPopHandler<Object?>(
                  onPopWithResult: (result) =>
                      drawerNavigator.currentState?.maybePop(result),
                  child: Navigator(
                    key: drawerNavigator,
                    onGenerateRoute: (settings) => MaterialPageRoute<void>(
                      settings: settings,
                      builder: (pickerContext) => Padding(
                        padding: EdgeInsets.only(
                          bottom: MediaQuery.viewInsetsOf(pickerContext).bottom,
                        ),
                        child: FutureBuilder<MultiViewLiveCatalog>(
                          future: catalog,
                          builder: (_, snapshot) {
                            final data = snapshot.data;
                            return MultiViewChannelPicker(
                              title: title,
                              channels: data?.channels ?? widget.channels,
                              categories: data?.categories ?? widget.categories,
                              favoriteIds:
                                  data?.favoriteIds ?? widget.favoriteIds,
                              guide: widget.guide,
                              now: data?.now ?? widget.now,
                              next: data?.next ?? widget.next,
                              categoryChannelIds: widget.categoryChannelIds,
                              playingChannelIds: playingChannelIds,
                              initialCategoryId: fromTv
                                  ? widget.initialCategoryId
                                  : anchor.categoryId,
                              initialChannelId:
                                  anchor?.id ?? widget.initialChannelId,
                              initialFavoritesOnly:
                                  fromTv && widget.initialFavoritesOnly,
                              catalogLoading:
                                  snapshot.connectionState ==
                                      ConnectionState.waiting &&
                                  widget.channels.isEmpty,
                              catalogFailed:
                                  snapshot.hasError && widget.channels.isEmpty,
                              onChoose: (channel) => outerNavigator.pop(
                                MultiViewItem.channel(channel),
                              ),
                              onDismiss: () => outerNavigator.pop(),
                              onPickMedia: pickMedia == null
                                  ? null
                                  : (kind) async {
                                      final playing = <(ContentKind, String)>{
                                        for (var index = 0; index < 2; index++)
                                          if (widget.controller
                                                  .itemAt(index)
                                                  ?.media
                                              case final media?)
                                            (media.kind, media.id),
                                      };
                                      List<MediaItem>? episodes;
                                      final media = await pickMedia(
                                        pickerContext,
                                        kind,
                                        playing,
                                        (_, siblings) => episodes = siblings,
                                      );
                                      if (media != null &&
                                          dialogContext.mounted &&
                                          ModalRoute.isCurrentOf(
                                                dialogContext,
                                              ) ==
                                              true) {
                                        _paneEpisodes[slot] =
                                            episodes ?? const [];
                                        outerNavigator.pop(
                                          MultiViewItem.media(media),
                                        );
                                      }
                                    },
                              bottomSheet: false,
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
      transitionBuilder: (context, animation, _, child) => SlideTransition(
        position: animation.drive(
          Tween<Offset>(
            begin: Offset(onRight ? 1 : -1, 0),
            end: Offset.zero,
          ).chain(CurveTween(curve: Curves.easeOutCubic)),
        ),
        child: child,
      ),
    );
  }

  Future<void> _startItem(
    int slot,
    MultiViewItem item, {
    Duration? resumeFrom,
    StreamInfo? stream,
    bool automatic = false,
  }) async {
    if (_busy) return;
    setState(() {
      _reloadTimers.remove(slot)?.cancel();
      if (!automatic) _selectedSlot = slot;
      _openingSlot = slot;
      _failedSlot = slot;
      _lastItems[slot] = item;
      _openError = null;
    });

    MultiViewOpenStatus status;
    try {
      final channel = item.channel;
      final result = await (channel != null
          ? widget.controller.open(slot, channel)
          : widget.controller.openMedia(
              slot,
              item.media!,
              resumeFrom: resumeFrom,
              stream: stream,
            ));
      status = result.status;
    } catch (_) {
      status = MultiViewOpenStatus.failed;
    }
    if (!mounted) return;
    setState(() {
      _openingSlot = null;
      if (status == MultiViewOpenStatus.opened) {
        _lastItems[slot] = widget.controller.itemAt(slot) ?? item;
        _failedSlot = null;
      } else if (status == MultiViewOpenStatus.cancelled) {
        _lastItems.remove(slot);
        _failedSlot = null;
      } else {
        _openError = _messageForStatus(status, isMedia: item.media != null);
      }
    });
    final delay = _reloadDelay(slot, status, automatic: automatic);
    if (delay != null) {
      _scheduleReload(
        slot,
        item,
        delay,
        resumeFrom: widget.controller.resumeAt(slot) ?? resumeFrom,
        stream: stream,
      );
    }
    if (isTelevision && !automatic) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            !_pickerOpen &&
            ModalRoute.isCurrentOf(context) == true) {
          _focusPane(slot);
        }
      });
    }
  }

  void _scheduleFailedPanes() {
    if (_leaving) return;
    for (final entry in _lastItems.entries) {
      final slot = entry.key;
      if (_openingSlot == slot || widget.controller.itemAt(slot) != null) {
        continue;
      }
      final delay = _reloadDelay(
        slot,
        widget.controller.errorAt(slot),
        automatic: true,
      );
      if (delay != null) {
        _scheduleReload(
          slot,
          entry.value,
          delay,
          resumeFrom: widget.controller.resumeAt(slot),
        );
      }
    }
  }

  Duration? _reloadDelay(
    int slot,
    MultiViewOpenStatus? status, {
    required bool automatic,
  }) => switch (status) {
    MultiViewOpenStatus.failed ||
    MultiViewOpenStatus.interrupted ||
    MultiViewOpenStatus.timeout =>
      automatic
          ? MultiViewController.restartCooldown
          : MultiViewController.openCooldown,
    MultiViewOpenStatus.busy ||
    MultiViewOpenStatus.rateLimited => MultiViewController.openCooldown,
    MultiViewOpenStatus.providerRefused =>
      widget.controller.providerRetryAt(slot)?.difference(DateTime.now()),
    _ => null,
  };

  void _scheduleReload(
    int slot,
    MultiViewItem item,
    Duration delay, {
    Duration? resumeFrom,
    StreamInfo? stream,
  }) {
    if (_leaving || _reloadTimers.containsKey(slot)) return;
    final wait = delay < MultiViewController.openCooldown
        ? MultiViewController.openCooldown
        : delay;
    setState(() {
      _reloadTimers[slot] = Timer(wait, () {
        _reloadTimers.remove(slot);
        if (_leaving) return;
        if (_busy) {
          _scheduleReload(
            slot,
            item,
            MultiViewController.openCooldown,
            resumeFrom: resumeFrom,
            stream: stream,
          );
        } else {
          unawaited(
            _startItem(
              slot,
              item,
              resumeFrom: resumeFrom,
              stream: stream,
              automatic: true,
            ),
          );
        }
      });
    });
  }

  String _messageForStatus(
    MultiViewOpenStatus status, {
    required bool isMedia,
  }) => switch (status) {
    MultiViewOpenStatus.opened => '',
    MultiViewOpenStatus.duplicate => tr(
      isMedia
          ? 'This title is already playing.'
          : 'This channel is already playing.',
    ),
    MultiViewOpenStatus.busy ||
    MultiViewOpenStatus.rateLimited => tr('Loading stream…'),
    MultiViewOpenStatus.accessDenied => tr('MultiView access is required.'),
    MultiViewOpenStatus.ended => tr('Playback finished'),
    MultiViewOpenStatus.providerRefused ||
    MultiViewOpenStatus.timeout ||
    MultiViewOpenStatus.interrupted ||
    MultiViewOpenStatus.failed => tr('Unavailable'),
    MultiViewOpenStatus.cancelled => tr('Channel start was cancelled.'),
    MultiViewOpenStatus.closed => tr('MultiView is closed.'),
  };

  Future<void> _chooseEpisode(
    int slot,
    MediaItem current,
    List<MediaItem> episodes,
  ) async {
    if (_busy) return;
    final other = widget.controller.itemAt(1 - slot)?.media;
    final episode = await showDialog<MediaItem>(
      context: context,
      builder: (context) => Shortcuts(
        shortcuts: _remoteActivation,
        child: SimpleDialog(
          title: Text(tr('Episodes')),
          children: [
            for (final item in episodes)
              ListTile(
                autofocus: item.id == current.id,
                enabled: item.id != other?.id,
                selected: item.id == current.id,
                leading: Icon(
                  item.id == current.id ? Icons.check : Icons.play_arrow,
                ),
                title: Text(item.title),
                onTap: () => Navigator.pop(context, item),
              ),
          ],
        ),
      ),
    );
    if (mounted &&
        episode != null &&
        episode.id != current.id &&
        widget.controller.itemAt(slot)?.media?.id == current.id) {
      await _switchEpisode(slot, episode);
    }
  }

  Future<void> _switchEpisode(int slot, MediaItem episode) async {
    await _startItem(slot, MultiViewItem.media(episode));
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _selectedSlot != slot || _busy) return;
      final transport = _transportEntry[slot];
      if (transport.parent == null) {
        _focusPane(slot);
      } else {
        transport.requestFocus();
      }
    });
  }

  Future<void> _enableAudio(int slot) async {
    if (_busy || widget.controller.itemAt(slot) == null) return;
    _selectPanel(slot);
    if (widget.controller.audioSlot == slot) return;
    try {
      await widget.controller.selectAudio(slot);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('Could not change the audio channel.'))),
      );
    }
  }

  Future<void> _enterFullScreen(int slot) async {
    if (_busy || widget.controller.itemAt(slot) == null) return;
    setState(() => _transitioning = true);
    try {
      await widget.controller.selectAudio(slot);
      if (!mounted) return;
      setState(() {
        _fullscreenSlot = slot;
        _selectedSlot = slot;
        _transitioning = false;
        _failedSlot = null;
        _openError = null;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _fullscreenSlot == slot) {
          _fullscreenFocus[slot].requestFocus();
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _transitioning = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('Could not change the audio channel.'))),
      );
    }
  }

  String? _slotError(int slot) {
    if (_failedSlot == slot && _openError != null) return _openError;
    final status = widget.controller.errorAt(slot);
    if (status != null) {
      return _messageForStatus(
        status,
        isMedia: _lastItems[slot]?.media != null,
      );
    }
    return null;
  }

  @override
  Widget build(BuildContext context) => PopScope<int>(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) unawaited(_handleBack());
    },
    child: Shortcuts(
      shortcuts: _remoteActivation,
      child: Focus(
        onKeyEvent: _handleRootKey,
        canRequestFocus: false,
        child: Scaffold(
          backgroundColor: AppColors.ink,
          body: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerHover: (_) => _showControls(),
            onPointerDown: (_) => _showControls(),
            onPointerMove: (_) => _showControls(),
            child: ListenableBuilder(
              listenable: widget.controller,
              builder: (context, _) => LayoutBuilder(
                builder: (context, constraints) {
                  final compactNavigation =
                      constraints.maxWidth < 1120 ||
                      MediaQuery.textScalerOf(context).scale(16) > 20;
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      _buildVideoCanvas(
                        context,
                        constraints.biggest,
                        compactNavigation,
                      ),
                      _navigationBar(compact: compactNavigation),
                      if (_transitioning)
                        Positioned.fill(child: _loadingPanel('Loading')),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _buildVideoCanvas(
    BuildContext context,
    Size size,
    bool compactNavigation,
  ) {
    final fullRect = Offset.zero & size;
    final portrait = size.height > size.width;
    final gap = size.shortestSide < 600 ? 6.0 : 10.0;
    final margin = size.shortestSide < 600 ? 12.0 : 24.0;
    final insetWidth = math.min(
      size.width * 0.32,
      size.height * 0.5 * (16 / 9),
    );
    final insetHeight = insetWidth * (9 / 16);
    final externalInsetControls =
        _fullscreenSlot == null && !_equalLayout && insetHeight < 160;
    final safeInsets = MediaQuery.viewPaddingOf(context);

    Rect rectForSlot(int slot) {
      if (_fullscreenSlot != null) return fullRect;
      if (_equalLayout) {
        if (portrait) {
          final height = (size.height - gap) / 2;
          return Rect.fromLTWH(
            0,
            slot == 0 ? 0 : height + gap,
            size.width,
            height,
          );
        }
        final width = (size.width - gap) / 2;
        return Rect.fromLTWH(
          slot == 0 ? 0 : width + gap,
          0,
          width,
          size.height,
        );
      }
      if (slot == 0) return fullRect;
      return Rect.fromLTWH(
        size.width - margin - insetWidth,
        margin + 52,
        insetWidth,
        insetHeight,
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        for (var slot = 0; slot < 2; slot++)
          AnimatedPositioned.fromRect(
            key: ValueKey('multiview-position-$slot'),
            rect: rectForSlot(slot),
            duration: appMotion(context, const Duration(milliseconds: 180)),
            curve: Curves.easeInOut,
            child: AnimatedOpacity(
              opacity: _fullscreenSlot == null || _fullscreenSlot == slot
                  ? 1
                  : 0,
              duration: appMotion(context, const Duration(milliseconds: 120)),
              child: IgnorePointer(
                ignoring: _fullscreenSlot != null && _fullscreenSlot != slot,
                child: ExcludeSemantics(
                  excluding: _fullscreenSlot != null && _fullscreenSlot != slot,
                  child: ExcludeFocus(
                    excluding:
                        _fullscreenSlot != null && _fullscreenSlot != slot,
                    child: _panel(
                      slot,
                      rectForSlot(slot).width,
                      showControls: slot == 0 || !externalInsetControls,
                      compactNavigation: compactNavigation,
                    ),
                  ),
                ),
              ),
            ),
          ),
        if (externalInsetControls &&
            _slotError(1) == null &&
            _openingSlot != 1 &&
            !widget.controller.openingAt(1))
          if (widget.controller.itemAt(1) case final item?)
            Positioned(
              left: safeInsets.left,
              right: safeInsets.right,
              bottom: safeInsets.bottom,
              child: _paneControls(1, item),
            ),
      ],
    );
  }

  Widget _navigationBar({required bool compact}) {
    final multiView =
        widget.startEmpty ||
        _fullscreenSlot != null ||
        (widget.controller.itemAt(0) != null &&
            widget.controller.itemAt(1) != null);
    return Positioned(
      left: 10,
      right: 10,
      top: 10,
      child: SafeArea(
        bottom: false,
        child: Align(
          alignment: Alignment.centerLeft,
          child: _autoHideActions(
            const ValueKey('multiview-top-actions'),
            DecoratedBox(
              key: const ValueKey('multiview-top-bar'),
              decoration: BoxDecoration(
                color: AppColors.ink.withValues(alpha: 0.82),
                borderRadius: BorderRadius.circular(9),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _navigationButton(
                    id: 'multiview-back',
                    focus: _backFocus,
                    icon: Icons.arrow_back,
                    label: tr(multiView ? 'MultiView' : 'Back'),
                    tooltip: tr(
                      _fullscreenSlot == null ? 'Back' : 'Return to MultiView',
                    ),
                    onPressed: _handleBack,
                    compact: compact,
                  ),
                  if (_fullscreenSlot == null)
                    _navigationButton(
                      id: 'multiview-layout-toggle',
                      focus: _layoutFocus,
                      icon: _equalLayout
                          ? Icons.grid_view
                          : Icons.picture_in_picture_alt,
                      label: tr('Layout'),
                      onPressed: () =>
                          setState(() => _equalLayout = !_equalLayout),
                      compact: compact,
                    ),
                  if (_fullscreenSlot == null && _offerAskBeforeRestore)
                    _navigationButton(
                      id: 'multiview-ask-before-restore',
                      focus: _restorePreferenceFocus,
                      icon: Icons.restore,
                      label: tr('Ask before restoring MultiView'),
                      onPressed: () => unawaited(_askBeforeRestore()),
                      compact: true,
                    ),
                  if (_hasWindowFullscreen)
                    IconButton(
                      key: const ValueKey('multiview-window-fullscreen'),
                      focusNode: _windowFullscreenFocus,
                      tooltip: tr('Full screen'),
                      isSelected: _nativeFullscreenActive,
                      onPressed: _busy ? null : _toggleNativeFullscreen,
                      icon: const Icon(Icons.fullscreen),
                      selectedIcon: const Icon(Icons.fullscreen_exit),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _navigationButton({
    required String id,
    required FocusNode focus,
    required IconData icon,
    required String label,
    required VoidCallback onPressed,
    required bool compact,
    String? tooltip,
  }) {
    final key = ValueKey(id);
    final action = focus == _backFocus ? onPressed : _toolbarAction(onPressed);
    if (compact) {
      return IconButton(
        key: key,
        focusNode: focus,
        tooltip: tooltip ?? label,
        onPressed: action,
        icon: Icon(icon),
      );
    }
    return Tooltip(
      message: tooltip ?? label,
      child: TextButton.icon(
        key: key,
        focusNode: focus,
        style: TextButton.styleFrom(
          foregroundColor: AppColors.textHi,
          minimumSize: const Size(0, 40),
          padding: const EdgeInsets.symmetric(horizontal: 12),
        ),
        onPressed: action,
        icon: Icon(icon),
        label: Text(label),
      ),
    );
  }

  VoidCallback? _toolbarAction(VoidCallback action) {
    if (_busy && !isTelevision) return null;
    return () {
      if (!_busy) action();
    };
  }

  Widget _autoHideActions(Key key, Widget child) => AnimatedOpacity(
    key: key,
    duration: appMotion(context, const Duration(milliseconds: 180)),
    opacity: _controlsVisible ? 1 : 0,
    child: IgnorePointer(
      ignoring: !_controlsVisible,
      child: ExcludeSemantics(excluding: !_controlsVisible, child: child),
    ),
  );

  int _aspectIndex(int slot) => _paneAspect[slot] ?? 0;

  void _cyclePaneAspect(int slot) {
    setState(() {
      // Fit, Fill, and Stretch map directly to the embedded surface.
      _paneAspect[slot] = (_aspectIndex(slot) + 1) % 3;
    });
  }

  Widget _panel(
    int slot,
    double width, {
    required bool showControls,
    required bool compactNavigation,
  }) {
    final activeItem = widget.controller.itemAt(slot);
    final item = activeItem ?? _lastItems[slot];
    final error = _slotError(slot);
    final opening = _openingSlot == slot || widget.controller.openingAt(slot);
    final buffering = widget.controller.bufferingAt(slot);
    final selected = _selectedSlot == slot;
    final audio = widget.controller.audioSlot == slot;
    final fullBleed = _fullscreenSlot != null || (!_equalLayout && slot == 0);
    final portrait = MediaQuery.orientationOf(context) == Orientation.portrait;
    final atBottom =
        _fullscreenSlot != null ||
        (_equalLayout ? !portrait || slot == 1 : slot == 0);
    final hasPlaybackActions = activeItem != null && error == null;
    final aspectButtonWidth = hasPlaybackActions ? 48.0 : 0.0;
    final safeInsets = MediaQuery.viewPaddingOf(context);
    final toolbarRight = math.max(2.0, safeInsets.right + 2).toDouble();
    final navWidth = (compactNavigation
        ? 12 +
              48 *
                  (1 +
                      (_fullscreenSlot == null ? 1 : 0) +
                      (_hasWindowFullscreen ? 1 : 0))
        : 260) + (_fullscreenSlot == null && _offerAskBeforeRestore ? 48 : 0);
    final sharesNavigationRow = slot == 0 || _fullscreenSlot == slot;
    final belowNavigation =
        sharesNavigationRow &&
        width - navWidth - safeInsets.left <
            (hasPlaybackActions ? 198 : 54) + safeInsets.right;
    final aspect = kAspectModes[_aspectIndex(slot)];
    final video = activeItem == null
        ? null
        : widget.controller.videoAt(slot, fit: aspect.fit);
    final progress =
        _reloadTimers.containsKey(slot) ||
            widget.controller.reconnectingAt(slot)
        ? 'Reconnecting…'
        : opening || (error == null && item != null && video == null)
        ? 'Loading stream…'
        : error == null && buffering
        ? 'Buffering…'
        : null;
    final changeKey = ValueKey('multiview-pane-change-$slot');
    final changeLabel = tr(
      widget.startEmpty && item == null ? 'Choose content' : 'Change',
    );
    const changeIcon = Icon(Icons.swap_horiz_rounded);
    final change = _toolbarAction(() => unawaited(_openPicker(slot)));
    final showChangeLabel =
        width -
            (sharesNavigationRow && !belowNavigation
                ? navWidth + safeInsets.left
                : 0) >=
        144 +
            aspectButtonWidth +
            MediaQuery.textScalerOf(context).scale(112) +
            safeInsets.right;

    return SizedBox.expand(
      key: ValueKey('multiview-panel-$slot'),
      child: Focus(
        focusNode: _panelFocus[slot],
        autofocus: !isTelevision && slot == 0,
        canRequestFocus: !isTelevision,
        onFocusChange: (focused) {
          if (!mounted) return;
          setState(() {
            if (focused) _selectedSlot = slot;
          });
        },
        child: Semantics(
          button: true,
          selected: selected,
          label: item?.title ?? tr('Choose what to play'),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              _focusPane(slot);
              _selectPanel(slot);
              if (activeItem == null && !opening) {
                unawaited(_openPicker(slot));
              } else if (error == null) {
                _focusTransport(slot);
              }
            },
            child: ClipRRect(
              borderRadius: BorderRadius.circular(fullBleed ? 0 : 8),
              child: ColoredBox(
                color: AppColors.panel,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (video != null)
                      KeyedSubtree(
                        key: ValueKey('multiview-video-$slot'),
                        child: video,
                      ),
                    if (item == null && !opening) _emptyPanel(slot),
                    if (showControls &&
                        activeItem != null &&
                        error == null &&
                        !opening)
                      Positioned(
                        left: safeInsets.left,
                        right: safeInsets.right,
                        bottom: atBottom ? safeInsets.bottom : 0,
                        child: _paneControls(slot, activeItem),
                      ),
                    if (progress != null)
                      Positioned.fill(child: _loadingPanel(progress))
                    else if (error != null)
                      Positioned.fill(
                        child:
                            widget.controller.errorAt(slot) ==
                                    MultiViewOpenStatus.ended &&
                                item != null
                            ? Center(
                                child: TextButton(
                                  onPressed: _busy
                                      ? null
                                      : () => unawaited(_startItem(slot, item)),
                                  child: Text(tr('Watch from beginning')),
                                ),
                              )
                            : _loadingPanel(error, loading: false),
                      ),
                    Positioned(
                      top: safeInsets.top + (belowNavigation ? 66 : 2),
                      right: toolbarRight,
                      child: _autoHideActions(
                        ValueKey('multiview-pane-actions-$slot'),
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: math.max(0, width - toolbarRight),
                          ),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: AppColors.ink.withValues(alpha: 0.72),
                                borderRadius: BorderRadius.circular(9),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (showChangeLabel)
                                    TextButton.icon(
                                      key: changeKey,
                                      focusNode: _paneChangeFocus[slot],
                                      onPressed: change,
                                      icon: changeIcon,
                                      label: Text(changeLabel),
                                    )
                                  else
                                    IconButton(
                                      key: changeKey,
                                      focusNode: _paneChangeFocus[slot],
                                      tooltip: changeLabel,
                                      onPressed: change,
                                      icon: changeIcon,
                                    ),
                                  if (hasPlaybackActions) ...[
                                    IconButton(
                                      key: ValueKey('multiview-audio-$slot'),
                                      focusNode: _soundFocus[slot],
                                      isSelected: audio,
                                      tooltip: tr(
                                        audio ? 'Sound on' : 'Turn on sound',
                                      ),
                                      onPressed: _toolbarAction(
                                        () => unawaited(_enableAudio(slot)),
                                      ),
                                      icon: Icon(
                                        audio
                                            ? Icons.volume_up
                                            : Icons.volume_off,
                                        color: audio
                                            ? AppColors.accent
                                            : AppColors.textLo,
                                      ),
                                    ),
                                    IconButton(
                                      key: ValueKey(
                                        'multiview-fullscreen-$slot',
                                      ),
                                      focusNode: _fullscreenFocus[slot],
                                      tooltip: tr(
                                        _fullscreenSlot == slot
                                            ? 'Return to MultiView'
                                            : 'Full screen',
                                      ),
                                      onPressed: _toolbarAction(() {
                                        if (_fullscreenSlot == slot) {
                                          _exitPanelFullscreen();
                                        } else {
                                          unawaited(_enterFullScreen(slot));
                                        }
                                      }),
                                      icon: Icon(
                                        _fullscreenSlot == slot
                                            ? Icons.fullscreen_exit
                                            : Icons.fullscreen,
                                      ),
                                    ),
                                    IconButton(
                                      key: ValueKey('multiview-aspect-$slot'),
                                      focusNode: _aspectFocus[slot],
                                      tooltip: tr('Aspect ratio, {aspect}', {
                                        'aspect': tr(aspect.label),
                                      }),
                                      onPressed: _toolbarAction(
                                        () => _cyclePaneAspect(slot),
                                      ),
                                      icon: const Icon(Icons.aspect_ratio),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _emptyPanel(int slot) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          Icons.add_circle_outline,
          size: 34,
          color: _selectedSlot == slot ? AppColors.accent : AppColors.textLo,
        ),
        const SizedBox(height: 8),
        Text(
          tr(
            widget.pickMedia != null
                ? 'Choose what to play'
                : slot == 1
                ? 'Add second channel'
                : 'Choose channel',
          ),
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
      ],
    ),
  );

  Widget _loadingPanel(String label, {bool loading = true}) => IgnorePointer(
    child: Center(
      child: Semantics(
        liveRegion: true,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: AppColors.ink.withValues(alpha: 0.85),
            borderRadius: BorderRadius.circular(9),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (loading) ...[
                  const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 8),
                ],
                Flexible(child: Text(tr(label))),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _paneControls(int slot, MultiViewItem item) {
    final player = widget.controller.playerAt(slot);
    if (player == null) return const SizedBox.shrink();
    final aspectIndex = _aspectIndex(slot);
    final channelId = item.channel?.id;
    final guide = channelId == null ? null : widget.guide?.epgForChannel(channelId);
    final episodes = _paneEpisodes[slot] ?? const <MediaItem>[];
    final media = item.media;
    final episodeIndex = media?.kind == ContentKind.episode
        ? episodes.indexWhere((episode) => episode.id == media!.id)
        : -1;
    final other = widget.controller.itemAt(1 - slot)?.media;
    VoidCallback? episodeAction(int index) {
      if (episodeIndex < 0 || index < 0 || index >= episodes.length) {
        return null;
      }
      final episode = episodes[index];
      if (episode.id == other?.id) return null;
      return () => unawaited(_switchEpisode(slot, episode));
    }

    return ExcludeFocus(
      excluding: !_controlsVisible || _selectedSlot != slot,
      child: AnimatedOpacity(
        key: ValueKey('multiview-transport-$slot'),
        duration: appMotion(context, const Duration(milliseconds: 180)),
        opacity: _controlsVisible && _selectedSlot == slot ? 1 : 0,
        child: IgnorePointer(
          ignoring: !_controlsVisible || _selectedSlot != slot,
          child: ExcludeSemantics(
            excluding: !_controlsVisible || _selectedSlot != slot,
            child: MultiViewPaneControls(
              key: ObjectKey(player),
              player: player,
              isLive: channelId != null,
              now: guide?.now ?? _liveCatalog?.now[channelId] ?? widget.now[channelId],
              next: guide?.next ?? _liveCatalog?.next[channelId] ?? widget.next[channelId],
              scopeFocus: _transportScope[slot],
              entryFocus: _transportEntry[slot],
              onInteraction: _showControls,
              aspectLabel: kAspectModes[aspectIndex].label,
              onCycleAspect: () => _cyclePaneAspect(slot),
              onShowEpisodes: episodeIndex < 0
                  ? null
                  : () => unawaited(_chooseEpisode(slot, media!, episodes)),
              onPreviousEpisode: episodeAction(episodeIndex - 1),
              onNextEpisode: episodeAction(episodeIndex + 1),
            ),
          ),
        ),
      ),
    );
  }
}
