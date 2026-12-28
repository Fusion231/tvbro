import 'package:flutter/material.dart';

import '../data/device_class.dart';
import '../data/net.dart' show formatBytes;
import '../data/source_hint_parser.dart' show providerSourceTitle;
import '../downloads/vod_options.dart';
import '../downloads/vod_transfer.dart' show kVodReserveBytes;
import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../widgets/app_appearance.dart';
import '../widgets/focusable_card.dart';

class VodChoiceDialog extends StatefulWidget {
  const VodChoiceDialog({
    super.key,
    required this.title,
    required this.season,
    required this.options,
    required this.freeBytes,
  });

  final String title;
  final bool season;
  final Stream<List<VodOption>> options;
  final int? freeBytes;

  @override
  State<VodChoiceDialog> createState() => _VodChoiceDialogState();
}

class _VodChoiceDialogState extends State<VodChoiceDialog> {
  int? _manual;

  bool _partial(VodOption option) =>
      widget.season && option.knownCount < option.items.length;

  String _details(VodOption option, bool loading) {
    final size = option.bytes;
    return [
      if (widget.season)
        tr('Episodes: {count}', {'count': option.items.length}),
      if (size == null)
        loading ? tr('Checking…') : tr('Size unknown')
      else if (_partial(option))
        tr('At least {size} ({known}/{total})', {
          'size': formatBytes(size),
          'known': option.knownCount,
          'total': option.items.length,
        })
      else
        formatBytes(size),
    ].join(' · ');
  }

  Widget _row(List<VodOption> options, int index, int? selected, bool loading) {
    final option = options[index];
    final quality = option.quality;
    final checked = index == selected;
    final multiple = options.length > 1;
    final item = option.items.first;
    final title = providerSourceTitle(item) ?? item.title;
    final label =
        quality ??
        (multiple
            ? [
                tr('Version {number}', {'number': index + 1}),
                if (title != widget.title && !title.contains('://')) title,
              ].join(' · ')
            : tr('Resolution unknown'));
    final tile = ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      leading: multiple
          ? Icon(
              checked
                  ? Icons.radio_button_checked
                  : Icons.radio_button_unchecked,
              color: checked ? AppColors.accent : AppColors.textLo,
            )
          : null,
      title: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text(_details(option, loading)),
    );
    if (!multiple) return tile;
    return FocusableCard(
      autofocus:
          index == 0 &&
          (isTelevision ||
              FocusManager.instance.highlightMode ==
                  FocusHighlightMode.traditional),
      selected: checked,
      onTap: () => setState(() => _manual = index),
      child: tile,
    );
  }

  @override
  Widget build(BuildContext context) => AppAppearance(
    child: StreamBuilder(
      stream: widget.options,
      builder: (context, snapshot) {
        final options = snapshot.data ?? const <VodOption>[];
        final loading = snapshot.connectionState != ConnectionState.done;
        final selected = options.length == 1 ? 0 : _manual;
        final choice = selected == null
            ? null
            : options.elementAtOrNull(selected);
        final free = widget.freeBytes;
        final tooLarge =
            free != null && free < (choice?.bytes ?? 0) + kVodReserveBytes;
        return AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.all(16),
          titlePadding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
          contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
          actionsPadding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          title: Row(
            children: [
              const Icon(Icons.download_outlined, color: AppColors.accent),
              const SizedBox(width: 12),
              Expanded(child: Text(tr('Download quality'))),
            ],
          ),
          content: SizedBox(
            width: 480,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!widget.title.contains('://'))
                  Text(
                    widget.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                Text(
                  tr('Free space: {size}', {
                    'size': free == null
                        ? tr('Unavailable')
                        : formatBytes(free),
                  }),
                  style: const TextStyle(color: AppColors.textLo),
                ),
                const SizedBox(height: 8),
                if (options.isEmpty)
                  Text(
                    loading
                        ? tr('Checking…')
                        : tr('Could not add to downloads.'),
                  ),
                for (var i = 0; i < options.length; i++)
                  _row(options, i, selected, loading),
                if (tooLarge)
                  Text(
                    tr('Not enough space. Keep {size} free.', {
                      'size': formatBytes(kVodReserveBytes),
                    }),
                    style: const TextStyle(color: AppColors.warning),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(tr('Cancel')),
            ),
            FilledButton(
              autofocus: options.length == 1,
              onPressed: choice == null || tooLarge
                  ? null
                  : () => Navigator.pop(context, choice),
              child: Text(tr('Download')),
            ),
          ],
        );
      },
    ),
  );
}
