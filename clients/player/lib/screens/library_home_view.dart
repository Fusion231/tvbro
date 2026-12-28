import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/device_class.dart';
import '../data/supporter_access.dart';
import '../data/supporter_status.dart';
import '../l10n/app_localizations.dart';
import '../sources/source.dart';
import '../theme.dart';
import '../widgets/app_appearance.dart';
import '../widgets/app_logo.dart';
import '../widgets/focusable_card.dart';
import '../widgets/supporter_trial_prompt.dart';

double homeTileGap(double width) => (width * .013).clamp(8.0, 26.0);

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
    final inBar = context.findAncestorWidgetOfExactType<AppBar>() != null;
    if (!network && !premium && !inBar) continue;
    final bounds = node.rect;
    if (bounds.isEmpty || bounds.center.dy >= origin.center.dy) continue;
    if (!inBar) {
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
  final VoidCallback? onDownloadsSelected;
  final FocusNode? downloadsFocusNode;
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
    this.onDownloadsSelected,
    this.downloadsFocusNode,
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
        final inset = constraints.maxWidth * .038;
        final gap = isTelevision ? homeTileGap(size.width) : 12.0;
        final padding = isTelevision
            ? EdgeInsets.fromLTRB(
                inset,
                constraints.maxHeight < 380
                    ? 16
                    : (size.width * .024).clamp(30, 48),
                inset,
                (constraints.maxHeight * 0.035).clamp(10.0, 28.0),
              )
            : EdgeInsets.all(wide && size.width >= 900 ? 36 : 16);
        final tileHeight = isTelevision
            ? (size.width * .128).clamp(
                64.0,
                (constraints.maxHeight * .27).clamp(64.0, 250.0),
              )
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
          if (onDownloadsSelected case final openDownloads?)
            _tile(
              id: 'downloads',
              onTap: openDownloads,
              focusNode: downloadsFocusNode,
              autofocus: false,
              label: tr('Downloads'),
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
                                fontSize: isTelevision
                                    ? (size.width * .0266).clamp(23, 52)
                                    : wide && size.width >= 900
                                    ? 32
                                    : 23,
                                letterSpacing: isTelevision ? -.6 : null,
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
                      SizedBox(height: isTelevision ? gap : 16),
                      FocusTraversalGroup(
                        child: wide
                            ? Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  for (final (index, tile)
                                      in tiles.indexed) ...[
                                    if (index > 0) SizedBox(width: gap),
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
                        SizedBox(
                          height: isTelevision
                              ? (shortTv ? 1.2 : 2.3) * gap
                              : 24,
                        ),
                        recentlyWatched!,
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        if (isTelevision) {
          final nodes = [
            focusNodes[ContentKind.live],
            focusNodes[ContentKind.movie],
            focusNodes[ContentKind.series],
            favoritesFocusNode,
            if (onMultiViewSelected != null) multiViewFocusNode,
            if (onDownloadsSelected != null) downloadsFocusNode,
          ];
          // Keep the content out of the backdrop rebuild as focus moves.
          return ListenableBuilder(
            listenable: Listenable.merge(nodes),
            child: content,
            builder: (context, child) {
              final colors = [
                const Color(0x48942238),
                const Color(0x48395FBD),
                const Color(0x486341C6),
                const Color(0x48B93776),
                if (onMultiViewSelected != null) const Color(0x483D5499),
                if (onDownloadsSelected != null) const Color(0x48139399),
              ];
              final index = nodes.indexWhere((node) => node?.hasFocus == true);
              return DecoratedBox(
                decoration: BoxDecoration(
                  gradient: index < 0
                      ? null
                      : RadialGradient(
                          center: AlignmentDirectional(
                            ((index + .5) * 2 / nodes.length - 1) * .94,
                            -.36,
                          ),
                          radius: .72,
                          colors: [colors[index], colors[index].withAlpha(0)],
                        ),
                ),
                child: child,
              );
            },
          );
        }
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
    final title = Text(
      label,
      style: TextStyle(
        color: AppColors.textHi,
        fontSize: isTelevision
            ? (height * .145).clamp(15, 36)
            : wide
            ? 23
            : 20,
        fontWeight: FontWeight.w700,
      ),
    );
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
              if (id == 'downloads')
                DecoratedBox(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.bottomLeft,
                      end: Alignment.topRight,
                      colors: [Color(0xFF142958), Color(0xFF139399)],
                    ),
                  ),
                  child: Align(
                    alignment: wide
                        ? const Alignment(0, -.4)
                        : const AlignmentDirectional(.84, 0),
                    child: Icon(
                      Icons.download_for_offline_outlined,
                      size: wide ? height * .48 : 46,
                      color: Colors.white70,
                    ),
                  ),
                )
              else
                Image.asset(
                  'assets/home/$id.jpg',
                  fit: BoxFit.cover,
                  alignment: isTelevision
                      ? const Alignment(.54, 0)
                      : Alignment.centerRight,
                  excludeFromSemantics: true,
                ),
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: isTelevision
                      ? const LinearGradient(
                          begin: Alignment.bottomCenter,
                          end: Alignment(0, -.12),
                          colors: [Color(0xCF060811), Color(0x00060811)],
                        )
                      : const LinearGradient(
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
                padding: EdgeInsets.all(
                  isTelevision ? (height * .1).clamp(8, 24) : 14,
                ),
                child: Align(
                  alignment: wide
                      ? AlignmentDirectional.bottomStart
                      : AlignmentDirectional.centerStart,
                  child: isTelevision
                      ? Row(
                          children: [
                            Expanded(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: AlignmentDirectional.centerStart,
                                child: title,
                              ),
                            ),
                            if (focusNode != null)
                              ListenableBuilder(
                                listenable: focusNode,
                                builder: (context, _) => SizedBox.square(
                                  dimension: (height * .14).clamp(14, 34),
                                  child: focusNode.hasFocus
                                      ? const FittedBox(
                                          child: Icon(
                                            Icons.arrow_forward_rounded,
                                            color: AppColors.textHi,
                                          ),
                                        )
                                      : null,
                                ),
                              ),
                          ],
                        )
                      : FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: AlignmentDirectional.centerStart,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              title,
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

class TvHomeBrand extends StatefulWidget {
  const TvHomeBrand({super.key, required this.access});

  final SupporterAccess access;

  @override
  State<TvHomeBrand> createState() => _TvHomeBrandState();
}

class _TvHomeBrandState extends State<TvHomeBrand> {
  // Resolve once per Home visit, independently of refresh and focus changes.
  late final _status = widget.access.status();

  @override
  Widget build(BuildContext context) {
    final height = (MediaQuery.sizeOf(context).width * .031).clamp(26.0, 60.0);
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        children: [
          AppLogo(height: height),
          FutureBuilder<SupporterStatus>(
            future: _status,
            builder: (context, snapshot) {
              if (snapshot.data?.isActiveAt(DateTime.now()) != true) {
                return const SizedBox.shrink();
              }
              const gold = Color(0xFFFFE0A2);
              return Container(
                margin: EdgeInsetsDirectional.only(start: height * .35),
                padding: EdgeInsets.symmetric(
                  horizontal: height * .22,
                  vertical: 3,
                ),
                decoration: BoxDecoration(
                  color: const Color(0x0EFFCA5A),
                  border: Border.all(color: const Color(0x59E8C06C)),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.workspace_premium_rounded,
                      color: gold,
                      size: height * .5,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      'Premium',
                      semanticsLabel: tr('Supporter active'),
                      style: TextStyle(
                        fontSize: height * .38,
                        fontWeight: FontWeight.w600,
                        color: gold,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ],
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
