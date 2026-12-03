import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'app_appearance.dart';
import '../data/cloud_config.dart';
import '../data/distribution_channel.dart';
import '../data/supporter_access.dart';
import '../l10n/app_localizations.dart';

enum SupporterGateResult { allowed, free, cancelled }

Future<SupporterGateResult> requireSupporterFeature(
  BuildContext context,
  SupporterFeature feature, {
  SupporterAccess? access,
  String? freeActionLabel,
  String? resumeTitle,
  Duration? resumePosition,
  Duration? resumeDuration,
}) async {
  final service = access ?? SupporterAccess.instance;
  if (await service.allows(feature)) return SupporterGateResult.allowed;
  if (!context.mounted) return SupporterGateResult.cancelled;
  return await showDialog<SupporterGateResult>(
        context: context,
        builder: (_) => _SupporterGate(
          feature: feature,
          access: service,
          freeActionLabel: freeActionLabel,
          resumeTitle: resumeTitle,
          resumePosition: resumePosition,
          resumeDuration: resumeDuration,
        ),
      ) ??
      SupporterGateResult.cancelled;
}

Future<bool> requireSupporter(
  BuildContext context,
  SupporterFeature feature, {
  SupporterAccess? access,
}) async =>
    await requireSupporterFeature(context, feature, access: access) ==
    SupporterGateResult.allowed;

class _SupporterGate extends StatefulWidget {
  const _SupporterGate({
    required this.feature,
    required this.access,
    this.freeActionLabel,
    this.resumeTitle,
    this.resumePosition,
    this.resumeDuration,
  });
  final SupporterFeature feature;
  final SupporterAccess access;
  final String? freeActionLabel;
  final String? resumeTitle;
  final Duration? resumePosition;
  final Duration? resumeDuration;

  @override
  State<_SupporterGate> createState() => _SupporterGateState();
}

class _SupporterGateState extends State<_SupporterGate> {
  bool get _consumptionOnly => DistributionConfig.channel.isConsumptionOnly;
  bool get _multiView => widget.feature == SupporterFeature.multiView;

  bool _checking = false;
  bool _showAccount = false;
  String? _message;
  final _refreshFocus = FocusNode();
  final _resumeFocus = FocusNode();
  final _backFocus = FocusNode();
  final _scope = FocusScopeNode(
    directionalTraversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
  );

  @override
  void dispose() {
    _refreshFocus.dispose();
    _resumeFocus.dispose();
    _backFocus.dispose();
    _scope.dispose();
    super.dispose();
  }

  Uri? get _panel {
    if (!widget.access.isConfigured) return null;
    final uri = Uri.tryParse(CloudConfig.supporterPanelUrl);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return null;
    }
    final language = AppLanguageController.instance.language.code;
    if (_consumptionOnly) return Uri.parse(CloudConfig.accountPanelUrl(language));
    return uri.replace(
      queryParameters: {...uri.queryParameters, 'billing': 'plans', 'lang': language},
    );
  }

  Uri? get _accountPanel {
    if (!widget.access.isConfigured) return null;
    final language = AppLanguageController.instance.language.code;
    final uri = Uri.tryParse(CloudConfig.accountPanelUrl(language));
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return null;
    }
    return uri;
  }

  Future<void> _refresh() async {
    if (_checking) return;
    setState(() {
      _checking = true;
      _message = null;
    });
    try {
      final allowed = await widget.access.refresh(widget.feature);
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      if (allowed) {
        Navigator.of(context).pop(SupporterGateResult.allowed);
        return;
      }
      _message = _consumptionOnly
          ? tr(
              'Assign an existing Supporter place to this device in the panel, then refresh access.',
            )
          : tr('Enable Supporter for this device in the panel under Devices.');
    } catch (_) {
      if (!mounted) return;
      _message = tr(
        'Could not check access. Check your connection and try again.',
      );
    }
    setState(() => _checking = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_checking) _refreshFocus.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) =>
      AppAppearance(child: Builder(builder: _buildScreen));

  Widget _buildScreen(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final title = widget.resumeTitle?.trim();
    final resumePrompt =
        widget.freeActionLabel != null &&
        title != null &&
        title.isNotEmpty &&
        widget.resumePosition != null;
    final panel = _panel;
    return FocusScope(
      node: _scope,
      child: Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 538,
            maxHeight: MediaQuery.sizeOf(context).height - 40,
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: const RadialGradient(
                center: Alignment(0.9, -1),
                radius: 1.65,
                colors: [
                  Color(0xFF482135),
                  Color(0xFF251B2F),
                  Color(0xFF161A28),
                ],
                stops: [0, 0.42, 1],
              ),
              border: Border.all(color: const Color(0xFF533B51)),
              borderRadius: BorderRadius.circular(22),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x60100A25),
                  offset: Offset(0, 16),
                  blurRadius: 34,
                ),
              ],
            ),
            child: Stack(
              children: [
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: SingleChildScrollView(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(28, 30, 28, 12),
                          child: _showAccount
                              ? _accountContent(
                                  context,
                                  colors,
                                  text,
                                  _accountPanel,
                                )
                              : _offerContent(
                                  context,
                                  colors,
                                  text,
                                  panel,
                                  title,
                                  resumePrompt,
                                ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(28, 0, 28, 12),
                      child: _showAccount
                          ? _accountActions(context, _accountPanel)
                          : _offerActions(
                              context,
                              colors,
                              panel,
                              resumePrompt || _multiView,
                            ),
                    ),
                  ],
                ),
                Positioned(
                  top: 5,
                  right: 5,
                  child: IconButton(
                    tooltip: tr('Close'),
                    onPressed: () =>
                        Navigator.of(context)
                            .pop(SupporterGateResult.cancelled),
                    icon: const Icon(Icons.close_rounded),
                    color: const Color(0xFFFBF8FB),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _offerContent(
    BuildContext context,
    ColorScheme colors,
    TextTheme text,
    Uri? panel,
    String? title,
    bool resumePrompt,
  ) {
    final foreground = const Color(0xFFFBF8FB);
    final secondary = const Color(0xFFE2D9E6);
    final position = widget.resumePosition;
    final duration = widget.resumeDuration;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(right: 36),
          child: Text(
            'TVBro Supporter',
            style: text.titleMedium?.copyWith(
              color: const Color(0xFFFFB8CA),
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(height: 16),
        Text(
          resumePrompt
              ? tr('Resume from {position}', {
                  'position': _formatPlaybackTime(position!),
                })
              : tr(_multiView ? 'Two live channels' : 'Supporter features'),
          style: text.headlineSmall?.copyWith(
            color: foreground,
            fontSize: 32,
            height: 1.08,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.8,
          ),
        ),
        if (resumePrompt) ...[
          const SizedBox(height: 6),
          Text(
            tr('Continue watching “{title}”.', {'title': title!}),
            style: text.bodyLarge?.copyWith(color: secondary, height: 1.45),
          ),
          if (duration != null && duration > Duration.zero) ...[
            const SizedBox(height: 16),
            _playbackProgress(context, position!, duration),
          ],
        ],
        const SizedBox(height: 16),
        if (_multiView)
          Text(
            tr('Add a second channel and choose which one to listen to.'),
            style: text.bodyMedium?.copyWith(color: secondary, height: 1.45),
          ),
        if (_consumptionOnly)
          Text(
            tr(
              'This feature requires existing Supporter access. Pair your account and assign an existing place to this device, then refresh access.',
            ),
            style: text.bodyMedium?.copyWith(color: secondary, height: 1.45),
          )
        else if (resumePrompt)
          Text(
            tr(
              'Supporter also includes profile and favorites sync and recurring recordings on supported devices.',
            ),
            style: text.bodyMedium?.copyWith(color: secondary, height: 1.45),
          )
        else if (!_multiView) ...[
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: const Color(0x33292136),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0x555B475D)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr('5 devices · PLN 24.99/year'),
                  style: text.titleMedium?.copyWith(color: foreground),
                ),
                const SizedBox(height: 2),
                Text(
                  tr('Plus applicable tax'),
                  style: text.bodySmall?.copyWith(color: secondary),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          if (favoritesRequireSupporter)
            _benefit(
              Icons.star_outline_rounded,
              'Favorites',
              SupporterFeature.favorites,
            ),
          _benefit(
            Icons.event_repeat_rounded,
            'Recurring recordings',
            SupporterFeature.recurringRecordings,
          ),
          _benefit(
            Icons.sync_rounded,
            'Settings and favorites sync',
            SupporterFeature.automaticFavorites,
          ),
          _benefit(
            Icons.play_circle_outline_rounded,
            'Movie and series resume',
            SupporterFeature.vodResume,
          ),
        ],
        if ((resumePrompt || _multiView) && !_consumptionOnly) ...[
          const SizedBox(height: 12),
          Container(height: 1, color: const Color(0xFF5B475D)),
          const SizedBox(height: 12),
          Text(
            tr('5 devices · PLN 24.99/year'),
            style: text.titleMedium?.copyWith(
              color: foreground,
              fontSize: 20,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            tr('Plus applicable tax'),
            style: text.bodySmall?.copyWith(color: secondary),
          ),
        ],
        if (!resumePrompt && !_multiView) ...[
          const SizedBox(height: 12),
          Text(
            tr('Watching stays free.'),
            style: text.bodySmall?.copyWith(color: secondary),
          ),
        ],
        if (panel == null || _message != null) ...[
          const SizedBox(height: 12),
          _feedback(
            colors,
            text,
            _message ??
                tr(
                  _consumptionOnly
                      ? 'Account connection is not configured in this build.'
                      : 'Subscriptions are not configured in this build.',
                ),
          ),
        ],
      ],
    );
  }

  Widget _accountContent(
    BuildContext context,
    ColorScheme colors,
    TextTheme text,
    Uri? panel,
  ) {
    final foreground = const Color(0xFFFBF8FB);
    final secondary = const Color(0xFFE2D9E6);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 270),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 36),
            child: Text(
              'TVBro Supporter',
              style: text.titleMedium?.copyWith(
                color: const Color(0xFFFFB8CA),
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(height: 22),
          Text(
            tr('Check Supporter access'),
            style: text.headlineSmall?.copyWith(
              color: foreground,
              fontSize: 30,
              height: 1.08,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.7,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            tr(
              _multiView
                  ? 'Check whether this device has an active Supporter place.'
                  : 'If you activated Supporter on this device, check access and return to the movie.',
            ),
            style: text.bodyMedium?.copyWith(color: secondary, height: 1.45),
          ),
          if (panel == null || _message != null) ...[
            const SizedBox(height: 14),
            _feedback(
              colors,
              text,
              _message ??
                  tr(
                    _consumptionOnly
                        ? 'Account connection is not configured in this build.'
                        : 'Subscriptions are not configured in this build.',
                  ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _offerActions(
    BuildContext context,
    ColorScheme colors,
    Uri? panel,
    bool contextualOffer,
  ) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      const SizedBox(height: 4),
      if (contextualOffer) ...[
        _resumeActions(context, panel),
        const SizedBox(height: 4),
        TextButton(
          onPressed: _enterAccount,
          style: _buttonStyle(foreground: const Color(0xFFEFDEED)),
          child: Text(
            tr('I already have Supporter'),
            style: const TextStyle(decoration: TextDecoration.underline),
          ),
        ),
      ] else
        _standardActions(context, colors, panel),
    ],
  );

  Widget _accountActions(BuildContext context, Uri? panel) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      _responsiveActions([
        FilledButton.icon(
          autofocus: true,
          focusNode: _refreshFocus,
          onPressed: _checking ? null : _refresh,
          icon: _checking
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Color(0xFF24121B),
                  ),
                )
              : const Icon(Icons.refresh_rounded, size: 20),
          label: Text(tr(_checking ? 'Checking…' : 'Check access')),
          style: _buttonStyle(
            fill: const Color(0xFFFF819F),
            foreground: const Color(0xFF24121B),
          ),
        ),
        if (panel != null)
          OutlinedButton(
            onPressed: () => _openPanel(panel),
            style: _buttonStyle(
              fill: const Color(0xFF292636),
              foreground: const Color(0xFFFBF8FB),
              border: const Color(0xFF786981),
            ),
            child: Text(tr('Manage existing access')),
          ),
      ]),
      const SizedBox(height: 8),
      TextButton(
        focusNode: _backFocus,
        onPressed: _returnToOptions,
        style: _buttonStyle(foreground: const Color(0xFFEFDEED)),
        child: Text(
          tr('Back to options'),
          style: const TextStyle(decoration: TextDecoration.underline),
        ),
      ),
    ],
  );

  Widget _playbackProgress(
    BuildContext context,
    Duration position,
    Duration duration,
  ) {
    final elapsed = _formatPlaybackTime(position);
    final total = _formatPlaybackTime(duration);
    final progress = (position.inMilliseconds / duration.inMilliseconds).clamp(
      0.0,
      1.0,
    );
    return Semantics(
      label: tr('Saved position: {position} of {total}', {
        'position': elapsed,
        'total': total,
      }),
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 7,
                color: const Color(0xFFFF819F),
                backgroundColor: const Color(0xFF574253),
              ),
            ),
            const SizedBox(height: 7),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  elapsed,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: const Color(0xFFFFB8CA),
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                Text(
                  total,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: const Color(0xFFE2D9E6),
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _resumeActions(BuildContext context, Uri? panel) {
    final foreground = const Color(0xFFFBF8FB);
    final actions = <Widget>[
      if (panel != null && !_consumptionOnly)
        FilledButton(
          onPressed: () => _openPanel(panel),
          style: _buttonStyle(
            fill: const Color(0xFFFF819F),
            foreground: const Color(0xFF24121B),
          ),
          child: Text(tr('See offer')),
        ),
      if (widget.freeActionLabel case final label?)
        OutlinedButton(
          autofocus: true,
          focusNode: _resumeFocus,
          onPressed: () => Navigator.of(context).pop(SupporterGateResult.free),
          style: _buttonStyle(
            fill: const Color(0xFF292636),
            foreground: foreground,
            border: const Color(0xFF786981),
          ),
          child: Text(tr(label)),
        ),
    ];
    return _responsiveActions(actions);
  }

  Widget _standardActions(
    BuildContext context,
    ColorScheme colors,
    Uri? panel,
  ) {
    final actions = <Widget>[
      TextButton(
        autofocus: widget.freeActionLabel != null,
        onPressed: () => Navigator.of(context).pop(SupporterGateResult.free),
        style: _buttonStyle(foreground: const Color(0xFFEFDEED)),
        child: Text(tr(widget.freeActionLabel ?? 'Not now')),
      ),
      if (panel != null)
        OutlinedButton(
          onPressed: () => _openPanel(panel),
          style: _buttonStyle(
            fill: const Color(0xFF292636),
            foreground: const Color(0xFFFBF8FB),
            border: const Color(0xFF786981),
          ),
          child: Text(
            tr(_consumptionOnly ? 'Manage existing access' : 'Open panel'),
          ),
        ),
      FilledButton.icon(
        autofocus: widget.freeActionLabel == null,
        focusNode: _refreshFocus,
        onPressed: _checking ? null : _refresh,
        icon: _checking
            ? const SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Color(0xFF24121B),
                ),
              )
            : const Icon(Icons.refresh_rounded, size: 20),
        label: Text(tr(_checking ? 'Checking…' : 'Refresh access')),
        style: _buttonStyle(
          fill: const Color(0xFFFF819F),
          foreground: const Color(0xFF24121B),
        ),
      ),
    ];
    return _responsiveActions(actions);
  }

  Widget _responsiveActions(List<Widget> actions) => LayoutBuilder(
    builder: (context, constraints) {
      if (constraints.maxWidth < 440) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < actions.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              actions[i],
            ],
          ],
        );
      }
      return Row(
        children: [
          for (var i = 0; i < actions.length; i++) ...[
            if (i > 0) const SizedBox(width: 10),
            Expanded(child: actions[i]),
          ],
        ],
      );
    },
  );

  Widget _feedback(ColorScheme colors, TextTheme text, String message) =>
      Semantics(
        liveRegion: true,
        child: Text(
          message,
          style: text.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
        ),
      );

  ButtonStyle _buttonStyle({
    Color? fill,
    required Color foreground,
    Color border = Colors.transparent,
  }) => ButtonStyle(
    minimumSize: const WidgetStatePropertyAll(Size.fromHeight(48)),
    padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 12)),
    foregroundColor: WidgetStatePropertyAll(foreground),
    backgroundColor: WidgetStateProperty.resolveWith((states) {
      if (fill == null) return Colors.transparent;
      return states.contains(WidgetState.disabled)
          ? fill.withValues(alpha: 0.65)
          : fill;
    }),
    side: WidgetStateProperty.resolveWith((states) {
      final focused = states.contains(WidgetState.focused);
      return BorderSide(
        color: focused ? Colors.white : border,
        width: focused ? 2 : 1,
      );
    }),
    shape: WidgetStatePropertyAll(
      RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    ),
  );

  void _enterAccount() {
    setState(() {
      _showAccount = true;
      _message = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refreshFocus.requestFocus();
    });
  }

  void _returnToOptions() {
    setState(() {
      _showAccount = false;
      _message = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.freeActionLabel != null) {
        _resumeFocus.requestFocus();
      } else {
        _refreshFocus.requestFocus();
      }
    });
  }

  Future<void> _openPanel(Uri panel) async {
    await launchUrl(panel, mode: LaunchMode.externalApplication);
  }

  String _formatPlaybackTime(Duration duration) {
    final hours = duration.inHours;
    final minutes = duration.inMinutes.remainder(60);
    final seconds = duration.inSeconds.remainder(60);
    if (hours > 0) {
      return '$hours:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
    }
    return '${duration.inMinutes}:${seconds.toString().padLeft(2, '0')}';
  }

  Widget _benefit(IconData icon, String label, SupporterFeature feature) {
    final colors = Theme.of(context).colorScheme;
    final selected = widget.feature == feature;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          Icon(
            icon,
            size: 22,
            color: selected ? colors.primary : colors.onSurfaceVariant,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              tr(label),
              style: TextStyle(
                fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
