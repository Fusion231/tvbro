import 'package:flutter/material.dart';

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
