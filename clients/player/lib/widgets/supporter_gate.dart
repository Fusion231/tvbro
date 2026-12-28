import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'app_appearance.dart';
import '../data/cloud_config.dart';
import '../data/cloud_sync.dart';
import '../data/device_class.dart';
import '../data/distribution_channel.dart';
import '../data/supporter_access.dart';
import '../l10n/app_localizations.dart';
import '../screens/cloud_sync_screen.dart';
import 'google_play_supporter.dart';
import 'pairing_qr.dart';
import 'premium_offer.dart';
import 'stripe_supporter_trial.dart';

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
  bool get _playPurchase =>
      widget.access.isConfigured && canOpenGooglePlaySupporter;

  bool _checking = false;
  bool _loadingAccount = false;
  bool _opening = false;
  bool _offerAccount = false;
  String? _message;
  Uri? _destination;
  bool _accountView = false;
  GooglePlaySupporterTrialOffer? _playTrial;
  SupporterStatus? _stripeTrial;
  final _refreshFocus = FocusNode();
  final _buyFocus = FocusNode();
  final _scope = FocusScopeNode(
    directionalTraversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
  );

  @override
  void initState() {
    super.initState();
    if (widget.access.isConfigured && CloudConfig.isConfigured) {
      unawaited(_loadTrial());
    }
  }

  @override
  void dispose() {
    _refreshFocus.dispose();
    _buyFocus.dispose();
    _scope.dispose();
    super.dispose();
  }

  Uri? get _plans {
    if (!widget.access.isConfigured || _consumptionOnly) return null;
    final value = CloudConfig.supporterPanelUrl;
    if (!isConfiguredPanelUrl(value)) return null;
    return Uri.parse(value).replace(
      queryParameters: {
        'billing': 'plans',
        'lang': AppLanguageController.instance.language.code,
      },
    );
  }

  bool get _busy => _checking || _loadingAccount || _opening;
  bool get _trialAvailable => _playTrial != null || _stripeTrial != null;
  bool get _wideWebOffer =>
      !_playPurchase &&
      _plans != null &&
      (isTelevision || defaultTargetPlatform == TargetPlatform.windows);

  bool get _showSplitScreen =>
      defaultTargetPlatform == TargetPlatform.android ||
      (defaultTargetPlatform == TargetPlatform.windows && !isTelevision);

  PremiumBenefit get _initialBenefit => switch (widget.feature) {
    SupporterFeature.vodDownloads => PremiumBenefit.downloads,
    SupporterFeature.vodResume => PremiumBenefit.resume,
    SupporterFeature.favorites ||
    SupporterFeature.automaticFavorites => PremiumBenefit.favorites,
    SupporterFeature.recurringRecordings => PremiumBenefit.recordings,
    SupporterFeature.multiView => PremiumBenefit.multiView,
  };

  PremiumResume? get _resume {
    final title = widget.resumeTitle?.trim();
    final position = widget.resumePosition;
    if (title == null || title.isEmpty || position == null) return null;
    return (title: title, position: position, duration: widget.resumeDuration);
  }

  Future<void> _loadTrial() async {
    try {
      final sync = widget.access.cloudSync;
      final device = sync.deviceId;
      if (!sync.hasSession || device == null) return;
      final status = await sync.supporterStatus().timeout(
        const Duration(seconds: 8),
      );
      if (!mounted ||
          sync.deviceId != device ||
          ModalRoute.isCurrentOf(context) != true ||
          _destination != null) {
        return;
      }
      if (status.isActiveAt(DateTime.now())) {
        Navigator.of(context).pop(SupporterGateResult.allowed);
        return;
      }
      if (status.deviceLimit > 0) return;
      if (_playPurchase) {
        final offer = await loadGooglePlaySupporterTrial();
        if (mounted &&
            sync.deviceId == device &&
            ModalRoute.isCurrentOf(context) == true &&
            _destination == null &&
            offer != null) {
          setState(() => _playTrial = offer);
        }
      } else if (status.stripeTrialAvailable &&
          stripeSupporterTrialLink(
                CloudConfig.supporterPanelUrl,
                DistributionConfig.channel,
              ) !=
              null) {
        setState(() => _stripeTrial = status);
      }
    } catch (_) {
      // The purchase and account paths remain available when eligibility is unknown.
    }
  }

  Future<void> _refresh() async {
    if (_busy) return;
    setState(() {
      _checking = true;
      _offerAccount = false;
      _message = null;
    });
    try {
      final allowed = await widget.access.refresh(widget.feature);
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      if (allowed) {
        Navigator.of(context).pop(SupporterGateResult.allowed);
        return;
      }
      _offerAccount = widget.access.isConfigured && !_accountView;
      _message = _consumptionOnly
          ? 'Assign an existing Supporter place to this device in the panel, then refresh access.'
          : 'Enable Supporter for this device in the panel under Devices.';
    } catch (_) {
      if (!mounted) return;
      _message = 'Could not check access. Check your connection and try again.';
    } finally {
      if (mounted) setState(() => _checking = false);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_busy) _refreshFocus.requestFocus();
    });
  }

  Future<void> _buy() async {
    if (_busy) return;
    setState(() {
      _checking = true;
      _message = null;
    });
    late final SupporterStatus status;
    late final bool alreadyPaired;
    late final CloudSync sync;
    try {
      sync = widget.access.cloudSync;
      alreadyPaired = await sync.isPaired();
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      if (!alreadyPaired &&
          !await CloudSyncScreen.ensureEmailConnected(context, sync)) {
        return;
      }
      status = await sync.supporterStatus().timeout(const Duration(seconds: 8));
    } catch (_) {
      _message = 'Could not check access. Check your connection and try again.';
      return;
    } finally {
      if (mounted) setState(() => _checking = false);
    }
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
    if (status.isActiveAt(DateTime.now())) {
      await _refresh();
      return;
    }
    if (status.deviceLimit > 0) {
      setState(() {
        _offerAccount = true;
        _message = 'Assign an existing Supporter place to this device in the panel, then refresh access.';
      });
      return;
    }
    final stripeTrial = !_playPurchase && status.stripeTrialAvailable
        ? status
        : null;
    final stripeLink = stripeTrial != null || _wideWebOffer
        ? stripeSupporterTrialLink(
            CloudConfig.supporterPanelUrl,
            DistributionConfig.channel,
          )
        : null;
    if (_playTrial case final offer?) {
      final purchased = await showGooglePlaySupporterTrial(
        context,
        offer: offer,
        showSplitScreen: _showSplitScreen,
        initialBenefit: _initialBenefit,
        resume: _resume,
        onTrialUnavailable: () {
          if (mounted) setState(() => _playTrial = null);
        },
      );
      if (purchased && mounted) await _refresh();
      return;
    }
    if ((stripeLink ?? _plans) case final link? when !_playPurchase) {
      final purchased = await showStripeSupporterTrial(
        context,
        link: link,
        showSplitScreen: _showSplitScreen,
        annualNetMinor: stripeTrial?.stripeTrialAnnualNetMinor,
        currency: stripeTrial?.stripeTrialCurrency,
        refreshAccess: () => widget.access.refresh(widget.feature),
        initialBenefit: _initialBenefit,
        resume: _resume,
        startAtCheckout: alreadyPaired,
        showTrial: stripeTrial != null,
      );
      if (purchased && mounted && ModalRoute.isCurrentOf(context) == true) {
        Navigator.of(context).pop(SupporterGateResult.allowed);
      }
      return;
    }
    if (_playPurchase) {
      final purchased = await showGooglePlaySupporter(
        context,
        onPairAccount: () async {
          await CloudSyncScreen.ensureEmailConnected(context, sync);
        },
      );
      if (purchased && mounted) await _refresh();
    }
  }

  Future<void> _showAccount() async {
    if (_busy) return;
    final language = AppLanguageController.instance.language.code;
    final panel = CloudConfig.accountPanelUrl(language);
    if (!isConfiguredPanelUrl(CloudConfig.panelUrl)) return;
    setState(() {
      _loadingAccount = true;
      _message = null;
    });
    String? code;
    String? message;
    try {
      final sync = widget.access.cloudSync;
      if (!await sync.isPaired()) {
        code = (await sync.requestPairingCode()).code;
      }
    } catch (_) {
      message = 'Could not check access. Check your connection and try again.';
    } finally {
      if (mounted) setState(() => _loadingAccount = false);
    }
    if (mounted) {
      _showDestination(
        Uri.parse(pairingPanelLink(panel, code ?? '')),
        account: true,
        message: message,
      );
    }
  }

  void _showDestination(Uri link, {required bool account, String? message}) {
    setState(() {
      _destination = link;
      _accountView = account;
      _message = message;
      _offerAccount = false;
    });
  }

  void _returnToOffer() {
    setState(() {
      _destination = null;
      _accountView = false;
      _message = null;
      _offerAccount = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        (_plans != null || _playPurchase ? _buyFocus : _refreshFocus)
            .requestFocus();
      }
    });
  }

  Future<void> _openBrowser(Uri link) async {
    if (_busy) return;
    setState(() {
      _opening = true;
      _message = null;
    });
    var opened = false;
    try {
      opened = await launchUrl(link, mode: LaunchMode.externalApplication);
      if (!opened &&
          defaultTargetPlatform == TargetPlatform.android &&
          await supportsLaunchMode(LaunchMode.inAppBrowserView)) {
        opened = await launchUrl(link, mode: LaunchMode.inAppBrowserView);
      }
    } catch (_) {
      // The URL and QR remain usable when the platform can't launch a browser.
    }
    if (!mounted) return;
    setState(() {
      _opening = false;
      if (!opened) {
        _message = 'Could not open the browser. Scan the code or enter the address on your phone.';
      }
    });
  }

  @override
  Widget build(BuildContext context) =>
      AppAppearance(child: Builder(builder: _buildScreen));

  Widget _buildScreen(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final destination = _destination;
    if (destination == null) {
      return FocusScope(
        node: _scope,
        child: PremiumOfferDialog(
          onClose: () => Navigator.pop(context, SupporterGateResult.cancelled),
          showSplitScreen: _showSplitScreen,
          showTrial: _trialAvailable,
          showTrialForNewSubscribers: _wideWebOffer,
          initialBenefit: _initialBenefit,
          resume: _resume,
          actions: _offerActions(),
          wideActions: _wideWebOffer ? _wideOfferActions() : null,
          purchaseTerms: _wideWebOffer && _stripeTrial != null
              ? Text(
                  stripeSupporterTrialTerms(
                    _stripeTrial?.stripeTrialAnnualNetMinor,
                    _stripeTrial?.stripeTrialCurrency,
                  ),
                  style: text.bodySmall,
                )
              : null,
          details: _offerDetails(text),
        ),
      );
    }
    return FocusScope(
      node: _scope,
      child: Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(20),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 780,
            maxHeight: MediaQuery.sizeOf(context).height - 40,
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color(0xFF482135),
                  Color(0xFF251B2F),
                  Color(0xFF161A28),
                ],
              ),
              border: Border.all(color: const Color(0xFF786981)),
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
                          padding: const EdgeInsets.fromLTRB(28, 29, 28, 12),
                          child: _destinationContent(text, destination),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(28, 0, 28, 15),
                      child: _refreshButton(autofocus: false),
                    ),
                  ],
                ),
                PositionedDirectional(
                  top: 5,
                  end: 5,
                  child: IconButton(
                    tooltip: tr('Back to options'),
                    onPressed: _returnToOffer,
                    icon: const Icon(Icons.arrow_back_rounded),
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

  TextStyle? _titleStyle(TextTheme text) => text.headlineSmall?.copyWith(
    color: const Color(0xFFFBF8FB),
    fontSize: 30,
    fontWeight: FontWeight.w700,
    height: 1.12,
  );

  TextStyle? _bodyStyle(TextTheme text) =>
      text.bodyMedium?.copyWith(color: const Color(0xFFE2D9E6));

  Widget _offerDetails(TextTheme text) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (widget.feature == SupporterFeature.vodDownloads)
        Text(tr('Download with Premium'), style: _bodyStyle(text)),
      if (widget.feature == SupporterFeature.vodResume && _resume != null)
        Text(
          tr('TVBro Premium is required to resume.'),
          style: _bodyStyle(text),
        ),
      if (!_playPurchase && _consumptionOnly) ...[
        const SizedBox(height: 8),
        Text(
          tr(
            'This feature requires existing Supporter access. Pair your account and assign an existing place to this device, then refresh access.',
          ),
          style: _bodyStyle(text),
        ),
      ],
      if (_message != null || !widget.access.isConfigured)
        _feedback(
          text,
          _message ??
              (_consumptionOnly
                  ? 'Account connection is not configured in this build.'
                  : 'Subscriptions are not configured in this build.'),
        ),
    ],
  );

  Widget _destinationContent(TextTheme text, Uri link) {
    final account = _accountView;
    final pairing = account && link.queryParameters.containsKey('code');
    final browser = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!account)
          Text(
            tr('Choose a plan in the TVBro panel.'),
            style: _bodyStyle(text),
          ),
        if (pairing)
          Text(
            tr('Scan the code or enter it under Devices in the panel.'),
            style: _bodyStyle(text),
          ),
        const SizedBox(height: 12),
        FilledButton(
          autofocus: true,
          onPressed: _busy ? null : () => _openBrowser(link),
          style: _buttonStyle(
            fill: const Color(0xFFFF819F),
            foreground: const Color(0xFF24121B),
          ),
          child: Text(tr('Open in browser')),
        ),
        if (_message != null) _feedback(text, _message!),
        if (_offerAccount)
          TextButton(
            onPressed: _busy ? null : _showAccount,
            child: Text(tr('Manage existing access')),
          ),
      ],
    );
    final qr = Column(
      children: [
        Text(
          tr('Scan with your phone'),
          textAlign: TextAlign.center,
          style: text.titleMedium?.copyWith(color: const Color(0xFFFBF8FB)),
        ),
        const SizedBox(height: 8),
        PairingQrView(
          link: link.toString(),
          showCaption: false,
          semanticsLabel: pairing
              ? null
              : tr(
                  account
                      ? 'Open panel'
                      : 'QR code for the TVBro Premium plans',
                ),
        ),
        const SizedBox(height: 8),
        SelectableText(
          link.authority + (link.path == '/' ? '' : link.path),
          textAlign: TextAlign.center,
          style: text.titleSmall?.copyWith(color: const Color(0xFFFFB8CA)),
        ),
        if (pairing)
          SelectableText(
            link.queryParameters['code']!,
            style: text.titleMedium?.copyWith(color: const Color(0xFFFBF8FB)),
          ),
      ],
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.only(end: 24),
          child: Text(
            tr(
              account
                  ? (pairing ? 'Pair this device' : 'Manage existing access')
                  : 'Buy TVBro Premium',
            ),
            style: _titleStyle(text),
          ),
        ),
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, constraints) => constraints.maxWidth < 480
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [browser, const SizedBox(height: 14), qr],
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: browser),
                    const SizedBox(width: 24),
                    SizedBox(width: 222, child: qr),
                  ],
                ),
        ),
        if (!account) ...[
          const SizedBox(height: 10),
          Text(
            tr('Already have access?'),
            textAlign: TextAlign.center,
            style: _bodyStyle(text),
          ),
        ],
      ],
    );
  }

  Widget _offerActions() {
    final canBuy = _plans != null || _playPurchase;
    final focusBuy = canBuy && (isTelevision || widget.freeActionLabel == null);
    final mobileTrial =
        _trialAvailable &&
        defaultTargetPlatform == TargetPlatform.android &&
        !isTelevision;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Divider(color: Color(0xFF786981)),
        _responsiveActions([
          if (canBuy) _purchaseButton(autofocus: focusBuy),
          if (!mobileTrial)
            _refreshButton(
              autofocus: !canBuy && widget.freeActionLabel == null,
            ),
        ]),
        if (mobileTrial) ...[
          const SizedBox(height: 8),
          PremiumOfferSecondaryActions(
            onRefresh: _busy ? null : _refresh,
            onClose: () =>
                Navigator.pop(context, SupporterGateResult.cancelled),
          ),
        ],
        if (canBuy) ...[
          const SizedBox(height: 5),
          Text(
            tr('Already have Supporter?'),
            style: const TextStyle(color: Color(0xFFE2D9E6)),
          ),
        ],
        if ((_offerAccount || _consumptionOnly && !canBuy) &&
            widget.access.isConfigured)
          TextButton(
            onPressed: _busy ? null : _showAccount,
            child: Text(tr('Manage existing access')),
          ),
        if (widget.freeActionLabel case final label?)
          TextButton(
            autofocus: !focusBuy,
            onPressed: () => Navigator.pop(context, SupporterGateResult.free),
            style: _buttonStyle(foreground: const Color(0xFFEFDEED)),
            child: Text(tr(label)),
          ),
      ],
    );
  }

  Widget _wideOfferActions() => Column(
    crossAxisAlignment: CrossAxisAlignment.end,
    children: [
      OverflowBar(
        alignment: MainAxisAlignment.end,
        spacing: 8,
        overflowSpacing: 4,
        children: [
          OutlinedButton(
            onPressed: () =>
                Navigator.pop(context, SupporterGateResult.cancelled),
            child: Text(tr('Not now')),
          ),
          _purchaseButton(
            autofocus: isTelevision || widget.freeActionLabel == null,
          ),
        ],
      ),
      if (widget.freeActionLabel case final label?)
        TextButton(
          onPressed: () => Navigator.pop(context, SupporterGateResult.free),
          child: Text(tr(label)),
        ),
    ],
  );

  Widget _purchaseButton({required bool autofocus}) => FilledButton(
    autofocus: autofocus,
    focusNode: _buyFocus,
    onPressed: _busy ? null : _buy,
    style: PremiumOfferDialog.primaryStyle,
    child: Text(
      tr(
        _trialAvailable
            ? 'Start free trial'
            : _playPurchase
            ? 'Buy with Google Play'
            : _wideWebOffer
            ? 'Try TVBro Premium'
            : 'Buy',
      ),
    ),
  );

  Widget _refreshButton({required bool autofocus}) => OutlinedButton(
    autofocus: autofocus,
    focusNode: _refreshFocus,
    onPressed: _busy ? null : _refresh,
    style: _buttonStyle(
      fill: const Color(0xFF292636),
      foreground: const Color(0xFFFBF8FB),
      border: const Color(0xFF786981),
    ),
    child: Text(
      tr(_checking || _loadingAccount ? 'Checking…' : 'Refresh access'),
    ),
  );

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

  Widget _feedback(TextTheme text, String message) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: Semantics(
      liveRegion: true,
      child: Text(tr(message), style: _bodyStyle(text)),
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
}
