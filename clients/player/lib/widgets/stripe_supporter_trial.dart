import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/cloud_config.dart';
import '../data/device_class.dart';
import '../data/distribution_channel.dart';
import '../l10n/app_localizations.dart';
import '../theme.dart';
import 'app_appearance.dart';
import 'pairing_qr.dart';
import 'premium_offer.dart';

Uri? stripeSupporterTrialLink(String panel, DistributionChannel channel) {
  if (!channel.allowsExternalPurchases || !isConfiguredPanelUrl(panel)) {
    return null;
  }
  final uri = Uri.parse(panel);
  final official =
      uri.host == 'tvbro.online' &&
      ['', '/', '/panel', '/panel/'].contains(uri.path);
  return uri.replace(
    path: official ? '/panel/' : uri.path,
    queryParameters: {
      'trial': '1',
      'lang': AppLanguageController.instance.language.code,
    },
  );
}

String stripeSupporterTrialTerms(int? amount, String? currency) {
  final polish = AppLanguageController.instance.language == AppLanguage.polish;
  final free = tr('7 days for {price}', {'price': polish ? '0 zł' : 'PLN 0'});
  if (amount == null || currency != 'PLN') return '$free.';
  final value = (amount / 100).toStringAsFixed(2);
  final price = polish ? '${value.replaceFirst('.', ',')} zł' : 'PLN $value';
  final annual = tr('After 7 days, from {price} net per year for 5 devices.', {
    'price': price,
  });
  return '$free. $annual';
}

Future<bool> showStripeSupporterTrial(
  BuildContext context, {
  required Uri link,
  required bool showSplitScreen,
  required Future<bool> Function() refreshAccess,
  int? annualNetMinor,
  String? currency,
  PremiumBenefit initialBenefit = PremiumBenefit.cloud,
  PremiumResume? resume,
  bool startAtCheckout = false,
  bool showTrial = true,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AppAppearance(
        child: _StripeSupporterTrial(
          link: link,
          annualNetMinor: annualNetMinor,
          currency: currency,
          showSplitScreen: showSplitScreen,
          refreshAccess: refreshAccess,
          initialBenefit: initialBenefit,
          resume: resume,
          startAtCheckout: startAtCheckout,
          showTrial: showTrial,
        ),
      ),
    ) ??
    false;

class _StripeSupporterTrial extends StatefulWidget {
  const _StripeSupporterTrial({
    required this.link,
    required this.annualNetMinor,
    required this.currency,
    required this.showSplitScreen,
    required this.refreshAccess,
    required this.initialBenefit,
    required this.resume,
    required this.startAtCheckout,
    required this.showTrial,
  });

  final Uri link;
  final int? annualNetMinor;
  final String? currency;
  final bool showSplitScreen;
  final Future<bool> Function() refreshAccess;
  final PremiumBenefit initialBenefit;
  final PremiumResume? resume;
  final bool startAtCheckout;
  final bool showTrial;

  @override
  State<_StripeSupporterTrial> createState() => _StripeSupporterTrialState();
}

class _StripeSupporterTrialState extends State<_StripeSupporterTrial> {
  bool _busy = false;
  late bool _checkoutOptions;
  String? _message;

  bool get _showCheckoutFirst =>
      isTelevision || defaultTargetPlatform == TargetPlatform.windows;

  @override
  void initState() {
    super.initState();
    _checkoutOptions = widget.startAtCheckout;
    if (widget.startAtCheckout && widget.showTrial && !_showCheckoutFirst) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ModalRoute.isCurrentOf(context) == true) _openBrowser();
      });
    }
  }

  String get _trialTerms =>
      stripeSupporterTrialTerms(widget.annualNetMinor, widget.currency);

  void _startTrial() {
    if (_showCheckoutFirst) {
      setState(() {
        _checkoutOptions = true;
        _message = null;
      });
    } else {
      _openBrowser();
    }
  }

  void _backToOffer() {
    if (widget.startAtCheckout) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      _checkoutOptions = false;
      _message = null;
    });
  }

  Future<void> _openBrowser() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    var opened = false;
    try {
      opened = await launchUrl(
        widget.link,
        mode: LaunchMode.externalApplication,
      );
      if (!opened &&
          defaultTargetPlatform == TargetPlatform.android &&
          await supportsLaunchMode(LaunchMode.inAppBrowserView)) {
        opened = await launchUrl(
          widget.link,
          mode: LaunchMode.inAppBrowserView,
        );
      }
    } catch (_) {
      // The payment page remains accessible through the phone QR and web address.
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (!opened) {
        _checkoutOptions = true;
        _message = 'Could not open the browser. Scan the code or enter the address on your phone.';
      }
    });
  }

  Future<void> _refresh() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final active = await widget.refreshAccess();
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      if (active) {
        Navigator.of(context).pop(true);
        return;
      }
      _message = 'Assign an existing Supporter place to this device in the panel, then refresh access.';
    } catch (_) {
      _message = 'Could not check access. Check your connection and try again.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_checkoutOptions) return _buildCheckoutOptions(context);
    void close() => Navigator.pop(context);
    final start = FilledButton(
      autofocus: isTelevision,
      style: PremiumOfferDialog.primaryStyle,
      onPressed: _busy ? null : _startTrial,
      child: Text(
        tr(widget.showTrial ? 'Start free trial' : 'Try TVBro Premium'),
      ),
    );
    final dismiss = OutlinedButton(
      onPressed: close,
      child: Text(tr('Not now')),
    );
    return PremiumOfferDialog(
      onClose: close,
      showSplitScreen: widget.showSplitScreen,
      showTrial: widget.showTrial,
      showTrialForNewSubscribers: _showCheckoutFirst,
      initialBenefit: widget.initialBenefit,
      resume: widget.resume,
      purchaseTerms: widget.showTrial ? Text(_trialTerms) : null,
      actions: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_message case final message?)
            Semantics(liveRegion: true, child: Text(tr(message))),
          start,
          if (_showCheckoutFirst) ...[
            dismiss,
            _refreshButton(),
          ] else
            PremiumOfferSecondaryActions(
              onRefresh: _busy ? null : _refresh,
              onClose: close,
            ),
        ],
      ),
      wideActions: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (_message case final message?)
            Semantics(liveRegion: true, child: Text(tr(message))),
          OverflowBar(
            alignment: MainAxisAlignment.end,
            spacing: 8,
            overflowSpacing: 4,
            children: [dismiss, start],
          ),
        ],
      ),
    );
  }

  Widget _refreshButton() => TextButton(
    onPressed: _busy ? null : _refresh,
    child: Text(tr('Refresh access')),
  );

  Widget _buildCheckoutOptions(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final open = FilledButton.icon(
      autofocus: isTelevision,
      style: PremiumOfferDialog.primaryStyle,
      onPressed: _busy ? null : _openBrowser,
      icon: const Icon(Icons.open_in_new_rounded),
      label: Text(
        tr(_showCheckoutFirst ? 'Continue to payment' : 'Open in browser'),
      ),
    );
    final browser = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          tr(_showCheckoutFirst ? 'Finish on the website' : 'Complete in Stripe'),
          style: text.headlineSmall,
        ),
        const SizedBox(height: 8),
        Text(
          tr(
            'Scan the code with your phone or open the payment page in a browser.',
          ),
        ),
        const SizedBox(height: 14),
        if (widget.showTrial) Text(_trialTerms, style: text.bodySmall),
        if (!_showCheckoutFirst) ...[
          const SizedBox(height: 4),
          Text(
            tr(
              'Stripe shows the total including applicable tax before you confirm.',
            ),
            style: text.bodySmall,
          ),
        ],
        const SizedBox(height: 14),
        if (isTelevision)
          Focus(
            canRequestFocus: false,
            // Holding OK on the offer must not also open the browser.
            onKeyEvent: (_, event) =>
                event is KeyRepeatEvent &&
                    const [
                      LogicalKeyboardKey.select,
                      LogicalKeyboardKey.enter,
                      LogicalKeyboardKey.numpadEnter,
                      LogicalKeyboardKey.space,
                      LogicalKeyboardKey.gameButtonA,
                    ].contains(event.logicalKey)
                ? KeyEventResult.handled
                : KeyEventResult.ignored,
            child: open,
          )
        else
          open,
      ],
    );
    final qr = Column(
      children: [
        Text(
          tr('Scan with your phone'),
          style: text.titleMedium,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 8),
        PairingQrView(
          link: widget.link.toString(),
          showCaption: false,
          semanticsLabel: tr('Scan with your phone'),
          maximumSide: _showCheckoutFirst ? 232 : PairingQrView.maxSide,
        ),
        const SizedBox(height: 6),
        SelectableText(
          widget.link.toString().replaceFirst('https://', ''),
          textAlign: TextAlign.center,
          style: text.bodySmall?.copyWith(color: AppColors.textLo),
        ),
      ],
    );
    return PopScope(
      canPop: widget.startAtCheckout,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_busy) _backToOffer();
      },
      child: Dialog(
        constraints: const BoxConstraints(maxWidth: 860),
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        backgroundColor: _showCheckoutFirst
            ? PremiumOfferDialog.wideSurface
            : AppColors.panel,
        shape: _showCheckoutFirst ? PremiumOfferDialog.wideShape : null,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              PremiumOfferHeader(
                showTrial: widget.showTrial,
                showTrialForNewSubscribers: _showCheckoutFirst,
                onClose: () => Navigator.pop(context),
              ),
              const SizedBox(height: 12),
              LayoutBuilder(
                builder: (context, constraints) => constraints.maxWidth < 566
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [browser, const SizedBox(height: 16), qr],
                      )
                    : IntrinsicHeight(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              child: Align(
                                alignment: AlignmentDirectional.topStart,
                                child: browser,
                              ),
                            ),
                            if (_showCheckoutFirst)
                              const VerticalDivider(
                                width: 32,
                                color: AppColors.line,
                              )
                            else
                              const SizedBox(width: 24),
                            SizedBox(
                              width: _showCheckoutFirst ? 256 : 232,
                              child: qr,
                            ),
                          ],
                        ),
                      ),
              ),
              if (_message case final message?)
                Semantics(liveRegion: true, child: Text(tr(message))),
              const Divider(height: 20),
              if (_showCheckoutFirst) const SizedBox(height: 8),
              OverflowBar(
                alignment: MainAxisAlignment.end,
                spacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: _busy ? null : _backToOffer,
                    child: Text(tr('Back to the offer')),
                  ),
                  OutlinedButton(
                    onPressed: _busy ? null : _refresh,
                    child: Text(tr('Refresh access')),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
