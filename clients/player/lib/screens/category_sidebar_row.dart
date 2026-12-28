import 'package:flutter/material.dart';

import '../data/device_class.dart';
import '../l10n/app_localizations.dart';
import '../theme.dart';
import 'media_tab_controller.dart';

final _taggedCategory = RegExp(
  r'^\s*(?:\|([A-Z0-9]{2,5})\||([A-Z0-9]{2,5})\||\[([A-Z0-9]{2,5})\])\s*(\S.*)$',
  dotAll: true,
);

({String title, String? tag}) categorySidebarLabel(String label) {
  // Display only explicit short prefixes. Category IDs and source titles stay intact.
  final match = _taggedCategory.firstMatch(label);
  return (
    title: match?.group(4) ?? label,
    tag: match?.group(1) ?? match?.group(2) ?? match?.group(3),
  );
}

double mediaSidebarWidth(double width) => (width * .20).clamp(184.0, 220.0);

void dismissCategoryPreview(BuildContext context) =>
    context.findAncestorStateOfType<_SlidingCategoriesState>()?._dismissPreview();

Widget categorySidebarLayout({
  required Widget sidebar,
  required double gap,
  required Widget content,
  required int visit,
  required VoidCallback onOpen,
  double? liveWidth,
}) {
  if (!isTelevision) {
    return Row(
      children: [sidebar, SizedBox(width: gap), Expanded(child: content)],
    );
  }
  return _SlidingCategories(sidebar, content, onOpen, visit, liveWidth);
}

class _SlidingCategories extends StatefulWidget {
  const _SlidingCategories(
    this.sidebar, this.content, this.onOpen, this.visit, this.liveWidth,
  );

  final double? liveWidth;
  final int visit;
  final Widget sidebar;
  final VoidCallback onOpen;
  final Widget content;

  @override
  State<_SlidingCategories> createState() => _SlidingCategoriesState();
}

class _SlidingCategoriesState extends State<_SlidingCategories> {
  bool _open = false;
  bool _preview = true;

  @override
  void didUpdateWidget(_SlidingCategories oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visit != oldWidget.visit) _preview = true;
  }

  void _dismissPreview() {
    if (_preview) setState(() => _preview = false);
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      // The guide must fit beside the preview. Poster rows keep their columns.
      if (widget.liveWidth case final width?)
        Padding(
          padding: EdgeInsets.only(left: _preview ? width : 24),
          child: widget.content,
        )
      else
        ClipRect(
          child: Transform.translate(
            offset: Offset(
              _preview ? mediaSidebarWidth(MediaQuery.sizeOf(context).width) - 24 : 0,
              0,
            ),
            child: Padding(padding: const EdgeInsets.only(left: 24), child: widget.content),
          ),
        ),
      Positioned.fill(
        child: _open
            ? const IgnorePointer(
                child: ColoredBox(
                  key: ValueKey('media.category.scrim'),
                  color: Color(0x88000000),
                ),
              )
            : const SizedBox.shrink(),
      ),
      Positioned(
        top: 0,
        bottom: 0,
        left: 0,
        width: 24,
        child: Semantics(
          label: tr('Categories'),
          button: true,
          child: GestureDetector(
            key: const ValueKey('media.category.handle'),
            onTap: widget.onOpen,
            behavior: HitTestBehavior.opaque,
            child: const DecoratedBox(
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(color: AppColors.accent, width: 2),
                ),
              ),
              child: Icon(Icons.chevron_right_rounded, size: 20),
            ),
          ),
        ),
      ),
      Positioned(
        top: 0,
        bottom: 0,
        left: 0,
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: _open || _preview ? 1 : 0),
          duration: isLowRamDevice
              ? Duration.zero
              : appMotion(context, const Duration(milliseconds: 180)),
          curve: Curves.easeOutCubic,
          builder: (_, progress, child) => ClipRect(
            child: Align(
              alignment: Alignment.centerRight,
              widthFactor: progress,
              child: Offstage(offstage: progress == 0, child: child),
            ),
          ),
          child: Focus(
            canRequestFocus: false,
            onFocusChange: (focused) {
              if (!mounted || _open == focused) return;
              setState(() {
                _open = focused;
                _preview = false;
              });
            },
            child: ExcludeFocusTraversal(
              excluding: !_open,
              child: ColoredBox(color: AppColors.panel, child: widget.sidebar),
            ),
          ),
        ),
      ),
    ],
  );
}

class CategorySidebarRow extends StatelessWidget {
  final String? id;
  final String label;
  final String? semanticsLabel;
  final bool selected;
  final bool focused;
  final VoidCallback onTap;

  const CategorySidebarRow({
    super.key,
    required this.id,
    required this.label,
    this.semanticsLabel,
    required this.selected,
    required this.focused,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final icon = switch (id) {
      null => Icons.grid_view_rounded,
      kFavoritesCategoryId ||
      kAllSourcesFavoritesCategoryId => Icons.favorite_border,
      _ => null,
    };
    final (:title, :tag) = icon == null
        ? categorySidebarLabel(label)
        : (title: label, tag: null);
    const radius = BorderRadius.all(Radius.circular(AppRadius.control));
    return Semantics(
      label: semanticsLabel ?? label,
      button: true,
      selected: selected,
      onTap: onTap,
      excludeSemantics: true,
      child: AnimatedContainer(
        duration: appMotion(context, const Duration(milliseconds: 120)),
        decoration: BoxDecoration(
          color: selected
              ? AppColors.accent.withValues(alpha: 0.18)
              : focused
              ? AppColors.panelHi
              : Colors.transparent,
          borderRadius: radius,
          border: Border.all(
            color: focused ? AppColors.textHi : Colors.transparent,
            width: 2,
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            canRequestFocus: false,
            borderRadius: radius,
            onTap: onTap,
            child: Tooltip(
              message: label,
              excludeFromSemantics: true,
              child: Stack(
                children: [
                  if (selected)
                    const PositionedDirectional(
                      start: 0,
                      top: 4,
                      bottom: 4,
                      width: 3,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: AppColors.accent,
                          borderRadius: BorderRadius.all(Radius.circular(2)),
                        ),
                      ),
                    ),
                  ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 40),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Row(
                        children: [
                          if (icon != null) ...[
                            Icon(
                              icon,
                              size: 16,
                              color: selected
                                  ? AppColors.accent
                                  : AppColors.textLo,
                            ),
                            const SizedBox(width: 8),
                          ],
                          Expanded(
                            child: LayoutBuilder(
                              builder: (context, constraints) => Text(
                                title,
                                maxLines:
                                    constraints.maxHeight >=
                                        MediaQuery.textScalerOf(context)
                                                .scale(13) *
                                            2.4
                                    ? 2
                                    : 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: selected || focused
                                      ? AppColors.textHi
                                      : AppColors.textLo,
                                  fontSize: 13,
                                  height: 1.15,
                                  fontWeight: selected
                                      ? FontWeight.w700
                                      : FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                          if (tag != null) ...[
                            const SizedBox(width: 8),
                            Text(
                              tag,
                              style: const TextStyle(
                                color: AppColors.textLo,
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ],
                      ),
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
