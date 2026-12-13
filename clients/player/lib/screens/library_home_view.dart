import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/device_class.dart';
import '../l10n/app_localizations.dart';
import '../sources/source.dart';
import '../theme.dart';
import '../widgets/app_appearance.dart';
import '../widgets/focusable_card.dart';
import '../widgets/supporter_trial_prompt.dart';

KeyEventResult _moveHomeFocusUp(FocusNode _, KeyEvent event) {
  if (!isTelevision ||
      event is KeyUpEvent ||
      event.logicalKey != LogicalKeyboardKey.arrowUp) {
    return KeyEventResult.ignored;
  }
  final focused = FocusManager.instance.primaryFocus;
  final scope = focused?.nearestScope;
  if (focused == null || scope == null) return KeyEventResult.ignored;

  // Flutter prefers targets in the same scroll view, even on the opposite side.
  final origin = focused.rect;
  FocusNode? alignedDestination;
  FocusNode? destination;
  var distance = double.infinity;
  for (final node in scope.traversalDescendants) {
    final context = node.context;
    if (node == focused || context == null) continue;
    final network =
        context.findAncestorWidgetOfExactType<HomeNetworkStatus>() != null;
    final premium =
        context.findAncestorWidgetOfExactType<SupporterTrialPrompt>() != null;
    if (!network &&
        !premium &&
        context.findAncestorWidgetOfExactType<AppBar>() == null) {
      continue;
    }
    final bounds = node.rect;
    if (bounds.isEmpty || bounds.center.dy >= origin.center.dy) continue;
    if (network || premium) {
      if (bounds.left < origin.right &&
          bounds.right > origin.left &&
          (alignedDestination == null ||
              bounds.center.dy > alignedDestination.rect.center.dy)) {
        alignedDestination = node;
      }
    } else {
      final horizontalDistance = (bounds.center.dx - origin.center.dx).abs();
      if (horizontalDistance < distance) {
        destination = node;
        distance = horizontalDistance;
      }
    }
  }
  destination = alignedDestination ?? destination;
  if (destination == null) return KeyEventResult.ignored;
  FocusTraversalPolicy.defaultTraversalRequestFocusCallback(
    destination,
    alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
  );
  return KeyEventResult.handled;
}

class LibraryHomeView extends StatelessWidget {
  final ValueChanged<ContentKind> onSelected;
  final Map<ContentKind, FocusNode> focusNodes;
  final ContentKind autofocusKind;
  final VoidCallback onFavoritesSelected;
  final FocusNode favoritesFocusNode;
  final bool autofocusFavorites;
  final VoidCallback? onMultiViewSelected;
  final FocusNode? multiViewFocusNode;
  final HomeNetworkStatus? networkStatus;
  final Widget? header;
  final Widget? status;
  final Widget? recentlyWatched;

  const LibraryHomeView({
    super.key,
    required this.onSelected,
    required this.focusNodes,
    required this.onFavoritesSelected,
    required this.favoritesFocusNode,
    this.autofocusKind = ContentKind.live,
    this.autofocusFavorites = false,
    this.onMultiViewSelected,
    this.multiViewFocusNode,
    this.networkStatus,
    this.header,
    this.status,
    this.recentlyWatched,
  });

  @override
  Widget build(BuildContext context) {
    final body = LayoutBuilder(
      builder: (context, constraints) {
        final size = MediaQuery.sizeOf(context);
        final wide = isWideLayout(size) || size.width >= 700;
        final shortTv = isTelevision && constraints.maxHeight < 500;
        final padding = isTelevision
            ? EdgeInsets.fromLTRB(
                12,
                constraints.maxHeight < 380 ? 16 : 30,
                12,
                (constraints.maxHeight * 0.035).clamp(10.0, 28.0),
              )
            : EdgeInsets.all(wide && size.width >= 900 ? 36 : 16);
        final tileHeight = isTelevision
            ? (constraints.maxHeight * 0.24).clamp(72.0, 166.0)
            : constraints.maxHeight < 380
            ? 106.0
            : 166.0;
        final tiles = [
          _tile(
            id: 'live',
            onTap: () => onSelected(ContentKind.live),
            focusNode: focusNodes[ContentKind.live],
            autofocus: !autofocusFavorites && autofocusKind == ContentKind.live,
            label: tr('TV'),
            wide: wide,
            height: tileHeight,
          ),
          _tile(
            id: 'movie',
            onTap: () => onSelected(ContentKind.movie),
            focusNode: focusNodes[ContentKind.movie],
            autofocus:
                !autofocusFavorites && autofocusKind == ContentKind.movie,
            label: tr('Movies'),
            wide: wide,
            height: tileHeight,
          ),
          _tile(
            id: 'series',
            onTap: () => onSelected(ContentKind.series),
            focusNode: focusNodes[ContentKind.series],
            autofocus:
                !autofocusFavorites && autofocusKind == ContentKind.series,
            label: tr('Series'),
            wide: wide,
            height: tileHeight,
          ),
          _tile(
            id: 'favorites',
            onTap: onFavoritesSelected,
            focusNode: favoritesFocusNode,
            autofocus: autofocusFavorites,
            label: tr('Favorites'),
            wide: wide,
            height: tileHeight,
          ),
          if (onMultiViewSelected case final openMultiView?)
            _tile(
              id: 'multiview',
              onTap: openMultiView,
              focusNode: multiViewFocusNode,
              autofocus: false,
              label: tr('MultiView'),
              wide: wide,
              height: tileHeight,
            ),
        ];

        final content = SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Padding(
              padding: padding,
              child: Align(
                alignment: isTelevision ? Alignment.topCenter : Alignment.center,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: isTelevision ? double.infinity : 1440,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ?header,
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              tr('What would you like to watch?'),
                              maxLines: wide ? 1 : null,
                              overflow: wide ? TextOverflow.ellipsis : null,
                              style: TextStyle(
                                color: AppColors.textHi,
                                fontSize: wide && size.width >= 900 && !shortTv
                                    ? 32
                                    : 23,
                                fontWeight: FontWeight.w600,
                                height: 1.2,
                              ),
                            ),
                          ),
                          if (wide && status != null)
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: constraints.maxWidth * 0.30,
                                maxHeight: 26,
                              ),
                              child: status,
                            ),
                          ?networkStatus,
                        ],
                      ),
                      SizedBox(height: shortTv ? 10 : 16),
                      FocusTraversalGroup(
                        child: wide
                            ? Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  for (final (index, tile)
                                      in tiles.indexed) ...[
                                    if (index > 0) const SizedBox(width: 12),
                                    Expanded(child: tile),
                                  ],
                                ],
                              )
                            : Column(
                                children: [
                                  for (final (index, tile)
                                      in tiles.indexed) ...[
                                    if (index > 0) const SizedBox(height: 12),
                                    tile,
                                  ],
                                ],
                              ),
                      ),
                      if (recentlyWatched != null) ...[
                        SizedBox(height: shortTv ? 12 : 24),
                        recentlyWatched!,
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        if (wide || status == null) return content;
        return Stack(
          children: [
            content,
            PositionedDirectional(
              bottom: 8,
              start: 8,
              end: 8,
              child: Center(child: status),
            ),
          ],
        );
      },
    );
    return AppAppearance(
      child: isTelevision
          ? body
          : DecoratedBox(decoration: AppAppearance.backdrop, child: body),
    );
  }

  Widget _tile({
    required String id,
    required VoidCallback onTap,
    required FocusNode? focusNode,
    required bool autofocus,
    required String label,
    required bool wide,
    required double height,
  }) {
    return FocusableCard(
      key: ValueKey('home-$id'),
      focusNode: focusNode,
      autofocus: autofocus,
      semanticsLabel: label,
      onTap: onTap,
      onKeyEvent: _moveHomeFocusUp,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppAppearance.radius),
        child: SizedBox(
          height: wide ? height : 76,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Image.asset(
                'assets/home/$id.jpg',
                fit: BoxFit.cover,
                alignment: Alignment.centerRight,
                excludeFromSemantics: true,
              ),
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      Color(0xCC090E19),
                      Color(0x55090E19),
                      Colors.transparent,
                    ],
                    stops: [0, 0.48, 1],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(14),
                child: Align(
                  alignment: wide
                      ? AlignmentDirectional.bottomStart
                      : AlignmentDirectional.centerStart,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerStart,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          label,
                          style: TextStyle(
                            color: AppColors.textHi,
                            fontSize: wide ? 23 : 20,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(width: 8),
                        const Icon(
                          Icons.arrow_forward_rounded,
                          color: AppColors.textHi,
                          size: 20,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class HomeRefreshBadge extends StatelessWidget {
  const HomeRefreshBadge(this.message, {super.key});

  final String message;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Semantics(
      liveRegion: true,
      child: Container(
        key: const ValueKey('home-refresh-status'),
        constraints: const BoxConstraints(maxWidth: 232),
        height: 26,
        padding: const EdgeInsets.symmetric(horizontal: 9),
        decoration: BoxDecoration(
          color: AppAppearance.surface,
          border: Border.all(color: AppAppearance.line),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox.square(
              dimension: 12,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: AppColors.accent,
              ),
            ),
            const SizedBox(width: 7),
            Flexible(
              child: Text(
                message,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: AppColors.textHi),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class HomeNetworkStatus extends StatelessWidget {
  const HomeNetworkStatus({super.key});

  static final _status = const EventChannel('iptvs/network_status')
      .receiveBroadcastStream()
      .distinct();

  Future<void> _openSettings(BuildContext context) async {
    try {
      final opened = await const MethodChannel('iptvs/device')
          .invokeMethod<bool>('openNetworkSettings');
      if (opened == true) return;
    } on PlatformException {
      // Some TV firmware does not expose its network settings to apps.
    } on MissingPluginException {
      // The home widget can also run without an Android host in previews.
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            tr('Open network settings from the Android home screen.'),
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: _status,
    builder: (context, snapshot) {
      final (label, icon) = switch (snapshot.data) {
        'wifi' => ('Wi-Fi', Icons.wifi),
        'ethernet' => ('Ethernet', Icons.lan_outlined),
        'online' => (tr('Online'), Icons.language),
        'offline' => (tr('No internet'), Icons.wifi_off),
        _ => (null, null),
      };
      if (label == null) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsetsDirectional.only(start: 12),
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: _moveHomeFocusUp,
          child: Tooltip(
            message: tr('Network settings'),
            child: TextButton.icon(
              onPressed: () => _openSettings(context),
              style: AppTheme.textButtonTheme.style!.copyWith(
                padding: const WidgetStatePropertyAll(
                  EdgeInsets.symmetric(horizontal: 10),
                ),
              ),
              icon: Icon(
                icon,
                size: 16,
                color: snapshot.data == 'offline'
                    ? AppColors.warning
                    : AppColors.success,
              ),
              label: Text(label, style: const TextStyle(fontSize: 12)),
            ),
          ),
        ),
      );
    },
  );
}
