import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import 'app_appearance.dart';
import '../data/cloud_config.dart';
import '../data/device_class.dart';
import '../data/distribution_channel.dart';
import '../data/supporter_access.dart';
import '../l10n/app_localizations.dart';
import 'premium_offer.dart';

const _billing = MethodChannel('iptvs/google_play_supporter');

bool get canOpenGooglePlaySupporter =>
    DistributionConfig.channel == DistributionChannel.googlePlay &&
    defaultTargetPlatform == TargetPlatform.android &&
    CloudConfig.isConfigured;

typedef GooglePlaySupporterTrialPlan = ({
  String id,
  String price,
  int devices,
  String trialPrice,
  String currency,
});
typedef GooglePlaySupporterTrialOffer = ({
  String productId,
  List<GooglePlaySupporterTrialPlan> plans,
});

Future<GooglePlaySupporterTrialOffer?> loadGooglePlaySupporterTrial() async {
  try {
    if (Supabase.instance.client.auth.currentSession == null) return null;
    final status = await _request('status');
    final product = status['product_id'];
    if (status['can_purchase'] != true ||
        status['play_managed'] != false ||
        product is! String ||
        product.trim().isEmpty) {
      return null;
    }

    final details = await _billing
        .invokeListMethod<Map>('trialPlans', {'product': product})
        .timeout(const Duration(seconds: 15));
    final plans = <GooglePlaySupporterTrialPlan>[];
    for (final plan in details ?? const <Map>[]) {
      switch (plan) {
        case {
              'id': final String id,
              'price': final String price,
              'trialPrice': final String trialPrice,
              'currency': final String currency,
            }
            when price.trim().isNotEmpty &&
                trialPrice.trim().isNotEmpty &&
                currency.trim().isNotEmpty:
          final devices = int.tryParse(id.replaceFirst('annual-', '')) ?? 0;
          if (id == 'annual-$devices' &&
              devices >= 5 &&
              devices <= 25 &&
              devices % 5 == 0) {
            plans.add((
              id: id,
              price: price,
              trialPrice: trialPrice,
              currency: currency,
              devices: devices,
            ));
          }
      }
    }
    plans.sort((a, b) => a.devices.compareTo(b.devices));
    return plans.isEmpty ? null : (productId: product, plans: plans);
  } catch (_) {
    return null;
  }
}

Future<bool> showGooglePlaySupporterTrial(
  BuildContext context, {
  required GooglePlaySupporterTrialOffer offer,
  required bool showSplitScreen,
  PremiumBenefit initialBenefit = PremiumBenefit.cloud,
  PremiumResume? resume,
  VoidCallback? onTrialUnavailable,
}) async {
  if (offer.plans.isEmpty) return false;
  final result = await showDialog<_GooglePlaySupporterResult>(
    context: context,
    builder: (_) => _GooglePlaySupporter(
      canPair: false,
      trial: offer,
      showSplitScreen: showSplitScreen,
      initialBenefit: initialBenefit,
      resume: resume,
      onTrialUnavailable: onTrialUnavailable,
    ),
  );
  return result == _GooglePlaySupporterResult.accessRefreshed;
}

Future<Map<String, dynamic>> _request(
  String action, [
  Map<String, String> arguments = const {},
]) async {
  final response = await Supabase.instance.client.functions
      .invoke('google-play-billing', body: {'action': action, ...arguments})
      .timeout(const Duration(seconds: 38));
  return Map<String, dynamic>.from(response.data as Map);
}

Future<bool> showGooglePlaySupporter(
  BuildContext context, {
  Future<bool> Function()? onPairAccount,
}) async {
  Future<_GooglePlaySupporterResult?> options({required bool canPair}) =>
      showDialog<_GooglePlaySupporterResult>(
        context: context,
        builder: (_) => _GooglePlaySupporter(canPair: canPair),
      );

  var result = await options(canPair: onPairAccount != null);
  if (result == _GooglePlaySupporterResult.pairAccount &&
      context.mounted &&
      await onPairAccount!.call() &&
      context.mounted) {
    result = await options(canPair: false);
  }
  return result == _GooglePlaySupporterResult.accessRefreshed;
}

enum _GooglePlaySupporterResult { accessRefreshed, pairAccount }

class _GooglePlaySupporter extends StatefulWidget {
  const _GooglePlaySupporter({
    required this.canPair,
    this.trial,
    this.showSplitScreen = false,
    this.initialBenefit = PremiumBenefit.cloud,
    this.resume,
    this.onTrialUnavailable,
  });

  final bool canPair;
  final GooglePlaySupporterTrialOffer? trial;
  final bool showSplitScreen;
  final PremiumBenefit initialBenefit;
  final PremiumResume? resume;
  final VoidCallback? onTrialUnavailable;

  @override
  State<_GooglePlaySupporter> createState() => _GooglePlaySupporterState();
}

class _GooglePlaySupporterState extends State<_GooglePlaySupporter>
    with WidgetsBindingObserver {
  final List<({String id, String price, int devices})> _plans = [];
  String? _product;
  String? _selected;
  String? _checkout;
  String? _message;
  bool _working = true;
  bool _playManaged = false;
  bool _canPurchase = false;
  bool _pairRequired = false;
  bool _accessRefreshed = false;
  bool _resumeAfterOperation = false;
  MethodCall? _deferredUpdate;

  SupabaseClient get _api => Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _billing.setMethodCallHandler(_updated);
    if (widget.trial case final trial?) {
      _product = trial.productId;
      _selected = trial.plans.first.id;
      _canPurchase = true;
      _working = false;
    } else {
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _billing.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || _product == null) return;
    if (_working) {
      _resumeAfterOperation = true;
    } else {
      unawaited(_restore(quiet: true));
    }
  }

  Future<void> _readStatus() async {
    final status = await _request('status');
    _product = status['product_id'] as String;
    _playManaged = status['play_managed'] == true;
    _canPurchase = status['can_purchase'] == true;
  }

  Future<void> _load() async {
    try {
      if (_api.auth.currentSession == null) {
        _pairRequired = true;
        return;
      }
      await _readStatus();
      if (!_canPurchase) return;
      final details = await _billing
          .invokeListMethod<Map>('plans', {'product': _product})
          .timeout(const Duration(seconds: 15));
      for (final plan in details ?? const <Map>[]) {
        final id = plan['id'] as String;
        final devices = int.tryParse(id.replaceFirst('annual-', '')) ?? 0;
        if (id == 'annual-$devices' &&
            devices >= 5 &&
            devices <= 100 &&
            devices % 5 == 0) {
          _plans.add((
            id: id,
            price: plan['price'] as String,
            devices: devices,
          ));
        }
      }
      _plans.sort((a, b) => a.devices.compareTo(b.devices));
      if (_plans.isEmpty) {
        _message = 'Google Play plans are currently unavailable.';
      } else {
        _selected = _plans.first.id;
      }
    } on FunctionException catch (error) {
      if (error.status == 403) {
        _pairRequired = true;
      } else {
        _message = 'Google Play plans are currently unavailable.';
      }
    } catch (_) {
      _message = 'Google Play plans are currently unavailable.';
    } finally {
      _finished();
    }
  }

  void _finished() {
    if (!mounted) return;
    setState(() => _working = false);
    if (_deferredUpdate case final update?) {
      _deferredUpdate = null;
      unawaited(_updated(update));
      return;
    }
    if (_resumeAfterOperation) {
      _resumeAfterOperation = false;
      unawaited(_restore(quiet: true));
    }
  }

  Future<void> _clearCheckout() async {
    final checkout = _checkout;
    _checkout = null;
    if (checkout != null) await _request('cancel', {'checkout_id': checkout});
  }

  Future<void> _buy() async {
    final trial = widget.trial?.plans.firstWhere(
      (plan) => plan.id == _selected,
    );
    setState(() {
      _working = true;
      _message = null;
    });
    try {
      final reservation = await _request('prepare');
      _checkout = reservation['checkout_id'] as String;
      if (!mounted) {
        await _clearCheckout();
        return;
      }
      final result = await _billing
          .invokeMethod<int>(trial == null ? 'buy' : 'buyTrial', {
            'product': _product,
            'plan': _selected,
            if (trial != null) 'price': trial.price,
            'account': reservation['account_id'],
            'checkout': _checkout,
          })
          .timeout(const Duration(seconds: 15));
      if (result == 0) return;
      await _clearCheckout();
      _message = result == 7
          ? 'Google Play already has a purchase. Restore your purchase below.'
          : 'Google Play could not start the purchase. Try again.';
    } catch (error) {
      _message = 'Google Play could not start the purchase. Try again.';
      // A timed-out platform call can still open the purchase sheet.
      if (error is PlatformException) {
        if (error.code == 'trial_unavailable') {
          _canPurchase = false;
          _message = 'The free trial is currently unavailable.';
          widget.onTrialUnavailable?.call();
        }
        try {
          await _clearCheckout();
        } catch (_) {
          /* Checkout expires on the server. */
        }
      }
    } finally {
      _finished();
    }
  }

  Future<void> _updated(MethodCall call) async {
    if (!mounted || call.method != 'updated' || _product == null) return;
    final event = call.arguments as Map;
    if (_working) {
      _deferredUpdate = call;
      return;
    }
    setState(() => _working = true);
    try {
      switch (event['result']) {
        case 0:
          await _confirm(event['purchases'] as List, quiet: false);
        case 1:
          await _clearCheckout();
          _message = null;
        default:
          await _clearCheckout();
          _message = 'Google Play could not finish the purchase. Restore it if you were charged.';
      }
    } catch (_) {
      _message = 'Google Play could not confirm the purchase. Restore it to try again.';
    } finally {
      _finished();
    }
  }

  Future<void> _restore({bool quiet = false}) async {
    if (_working || _product == null) return;
    setState(() => _working = true);
    try {
      final purchases = await _billing
          .invokeListMethod<Map>('purchases', {'product': _product})
          .timeout(const Duration(seconds: 15));
      await _confirm(purchases ?? const [], quiet: quiet);
    } catch (_) {
      if (!quiet) _message = 'Google Play could not confirm the purchase. Restore it to try again.';
    } finally {
      _finished();
    }
  }

  Future<void> _confirm(List purchases, {required bool quiet}) async {
    var found = false;
    for (final value in purchases.whereType<Map>()) {
      if (!(value['products'] as List).contains(_product)) continue;
      found = true;
      final status = await _request('confirm', {
        'purchase_token': value['token'] as String,
      });
      _checkout = null;
      if (status['state'] == 'pending') {
        _message = 'Google Play is waiting for payment. Access will update after confirmation.';
      } else if ((status['device_limit'] as int? ?? 0) > 0) {
        final access = await SupporterAccess.instance.status(
          reportErrors: true,
        );
        _accessRefreshed = access.isActiveAt(DateTime.now());
        _message = _accessRefreshed
            ? 'TVBro Premium is active on this device.'
            : 'The purchase is linked to your account. Assign this device a place in the panel.';
      } else if (!quiet) {
        _message =
            'There is no active Google Play subscription for this purchase.';
      }
    }
    if (found) await _readStatus();
    if (!found && !quiet) {
      _message = 'No Google Play purchase was found on this account.';
    }
  }

  @override
  Widget build(BuildContext context) => AppAppearance(
    child: Builder(builder: widget.trial == null ? _buildScreen : _buildTrial),
  );

  Widget _buildTrial(BuildContext context) {
    final theme = Theme.of(context);
    final plans = widget.trial!.plans;
    final selected = plans.firstWhere((plan) => plan.id == _selected);
    void close() => Navigator.of(
      context,
    ).pop(_accessRefreshed ? _GooglePlaySupporterResult.accessRefreshed : null);

    return PremiumOfferDialog(
      onClose: close,
      showSplitScreen: widget.showSplitScreen,
      initialBenefit: widget.initialBenefit,
      resume: widget.resume,
      showTrial: _canPurchase,
      purchaseTerms: _canPurchase
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  tr('Number of devices'),
                  style: theme.textTheme.titleSmall,
                ),
                Wrap(
                  spacing: 6,
                  children: [
                    for (final plan in plans)
                      ChoiceChip(
                        label: Text('${plan.devices}'),
                        tooltip: tr('{count} devices', {'count': plan.devices}),
                        selected: selected.id == plan.id,
                        showCheckmark: false,
                        selectedColor: AppAppearance.focusFill,
                        onSelected:
                            _working || _checkout != null || !_canPurchase
                            ? null
                            : (_) => setState(() => _selected = plan.id),
                      ),
                  ],
                ),
                Text(
                  tr(
                    'After 7 days, {price}/year. Renews automatically. Cancel in Google Play before the trial ends to avoid being charged.',
                    {'price': selected.price},
                  ),
                  style: theme.textTheme.bodyMedium,
                ),
              ],
            )
          : null,
      actions: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_message case final message?)
            Semantics(liveRegion: true, child: Text(tr(message))),
          if (_working) const LinearProgressIndicator(),
          if (_canPurchase)
            FilledButton(
              autofocus: isTelevision,
              style: PremiumOfferDialog.primaryStyle,
              onPressed: _working || _checkout != null ? null : _buy,
              child: Text(tr('Start free trial')),
            ),
          if (isTelevision &&
              _message != null &&
              !_accessRefreshed &&
              (_canPurchase || _playManaged))
            TextButton(
              onPressed: _working ? null : _restore,
              child: Text(tr('Restore purchase')),
            ),
          if (isTelevision)
            OutlinedButton(
              onPressed: close,
              child: Text(tr(_accessRefreshed ? 'Close' : 'Not now')),
            )
          else
            PremiumOfferSecondaryActions(
              onRefresh: _working || _accessRefreshed ? null : _restore,
              onClose: close,
            ),
        ],
      ),
    );
  }

  Widget _buildScreen(BuildContext context) {
    final product = _product;
    final theme = Theme.of(context);
    final canBuy = _canPurchase && _selected != null;
    const accent = Color(0xFFFF819F);
    final primaryStyle = FilledButton.styleFrom(
      backgroundColor: accent,
      foregroundColor: const Color(0xFF24121B),
      minimumSize: const Size(0, 48),
    );

    String planLabel(String price, int devices) => tr(
      '{count} devices · {price}/year',
      {'count': devices, 'price': price},
    );

    return AlertDialog(
      constraints: const BoxConstraints(minWidth: 300, maxWidth: 460),
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      scrollable: true,
      title: Row(
        children: [
          const Icon(Icons.star_outline_rounded, color: accent),
          const SizedBox(width: 12),
          Expanded(child: Text(tr('TVBro Premium in Google Play'))),
        ],
      ),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_pairRequired)
            Text(
              tr(
                'Pair this device with your TVBro account before buying TVBro Premium.',
              ),
            ),
          if (_canPurchase && _plans.isNotEmpty) ...[
            if (_plans.length > 1) ...[
              Text(
                tr(
                  'Choose how many devices to include. The subscription renews annually.',
                ),
              ),
              const SizedBox(height: 12),
            ],
            DecoratedBox(
              decoration: BoxDecoration(
                color: AppAppearance.raised,
                border: Border.all(color: accent),
                borderRadius: BorderRadius.circular(AppAppearance.radius),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Row(
                  children: [
                    const Icon(Icons.devices_outlined, color: accent),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _plans.length == 1
                          ? Padding(
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              child: Text(
                                planLabel(
                                  _plans.single.price,
                                  _plans.single.devices,
                                ),
                                style: theme.textTheme.titleMedium,
                              ),
                            )
                          : DropdownButtonHideUnderline(
                              child: DropdownButton<String>(
                                isExpanded: true,
                                value: _selected,
                                dropdownColor: AppAppearance.raised,
                                borderRadius: BorderRadius.circular(
                                  AppAppearance.radius,
                                ),
                                onChanged: _working
                                    ? null
                                    : (value) =>
                                          setState(() => _selected = value),
                                items: [
                                  for (final plan in _plans)
                                    DropdownMenuItem(
                                      value: plan.id,
                                      child: Text(
                                        planLabel(plan.price, plan.devices),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                    ),
                  ],
                ),
              ),
            ),
          ],
          if (product != null && !_canPurchase && !_playManaged)
            Text(
              tr(
                'Your TVBro account already has a subscription or a checkout in progress.',
              ),
            ),
          if (_message case final message?) ...[
            const SizedBox(height: 8),
            Semantics(liveRegion: true, child: Text(tr(message))),
          ],
          if (_working) ...[
            const SizedBox(height: 12),
            const LinearProgressIndicator(),
          ],
        ],
      ),
      actionsPadding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
      actions: [
        SizedBox(
          width: double.infinity,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (canBuy) ...[
                FilledButton.icon(
                  autofocus: isTelevision,
                  style: primaryStyle,
                  onPressed: _working || _checkout != null ? null : _buy,
                  icon: const Icon(Icons.shopping_bag_outlined),
                  label: Text(tr('Buy with Google Play')),
                ),
                const SizedBox(height: 8),
              ],
              if (_pairRequired && widget.canPair)
                FilledButton.icon(
                  autofocus: isTelevision,
                  style: primaryStyle,
                  onPressed: () =>
                      Navigator.of(context)
                          .pop(_GooglePlaySupporterResult.pairAccount),
                  icon: const Icon(Icons.link_outlined),
                  label: Text(tr('Connect email account')),
                ),
              if (_playManaged && product != null) ...[
                OutlinedButton.icon(
                  onPressed: () => launchUrl(
                    Uri.https(
                      'play.google.com',
                      '/store/account/subscriptions',
                      {'sku': product, 'package': 'app.tvbro.player'},
                    ),
                    mode: LaunchMode.externalApplication,
                  ),
                  icon: const Icon(Icons.open_in_new_rounded),
                  label: Text(tr('Manage in Google Play')),
                ),
                const SizedBox(height: 8),
              ],
              if (product != null)
                OutlinedButton.icon(
                  onPressed: _working ? null : _restore,
                  icon: const Icon(Icons.refresh_rounded),
                  label: Text(tr('Restore purchase')),
                ),
              TextButton(
                onPressed: () => Navigator.of(context).pop(
                  _accessRefreshed
                      ? _GooglePlaySupporterResult.accessRefreshed
                      : null,
                ),
                child: Text(tr('Close')),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
