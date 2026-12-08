import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import 'app_appearance.dart';

typedef SupporterTrialAction = Future<bool> Function(
  BuildContext context, {
  required bool manuallyRequested,
});
typedef SupporterHomeOffer = ({
  SupporterTrialAction open,
  bool showAutomatically,
});

/// A Home-only entry point. Merely loading Home while offline or ineligible
/// does not use the installation's one automatic prompt.
class SupporterTrialPrompt extends StatefulWidget {
  const SupporterTrialPrompt({super.key, required this.loadOffer});

  final Future<SupporterHomeOffer?> Function() loadOffer;

  @override
  State<SupporterTrialPrompt> createState() => _SupporterTrialPromptState();
}

class _SupporterTrialPromptState extends State<SupporterTrialPrompt>
    with WidgetsBindingObserver {
  static const _storage = FlutterSecureStorage();
  static const _shownKey = 'supporter_trial_intro_shown';

  SupporterHomeOffer? _offer;
  bool _checking = false;
  bool _opening = false;
  bool _shown = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_load());
  }

  Future<void> _load() async {
    if (_checking || _opening) return;
    _checking = true;
    try {
      final offer = await widget.loadOffer();
      if (!mounted) return;
      setState(() => _offer = offer);
      if (offer?.showAutomatically != true || _shown) return;
      _shown = await _storage.read(key: _shownKey) == '1';
      if (!mounted || _shown || _opening) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            !_shown &&
            _offer?.showAutomatically == true &&
            ModalRoute.isCurrentOf(context) == true &&
            WidgetsBinding.instance.lifecycleState ==
                AppLifecycleState.resumed) {
          unawaited(_open());
        }
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    } catch (_) {
      // Keep the last known manual entry without scheduling a new popup.
    } finally {
      _checking = false;
    }
  }

  Future<void> _open({bool manuallyRequested = false}) async {
    var offer = _offer;
    if (offer == null || _opening) return;
    _opening = true;
    var opened = false;
    try {
      if (manuallyRequested) {
        try {
          offer = await widget.loadOffer();
        } catch (_) {
          return;
        }
        if (!mounted) return;
        setState(() => _offer = offer);
      }
      if (offer == null || ModalRoute.isCurrentOf(context) != true) return;
      final firstShow = !_shown;
      _shown = true;
      opened = true;
      final result = offer.open(context, manuallyRequested: manuallyRequested);
      if (firstShow) {
        try {
          await _storage.write(key: _shownKey, value: '1');
        } catch (_) {
          // Keep the offer dismissible if the local store is unavailable.
        }
      }
      if (await result && mounted) setState(() => _offer = null);
    } finally {
      _opening = false;
      if (opened && mounted) unawaited(_load());
    }
  }

  @override
  Widget build(BuildContext context) => _offer == null
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton(
              style: OutlinedButton.styleFrom(
                backgroundColor: AppAppearance.focusFill,
                foregroundColor: AppColors.textHi,
                minimumSize: const Size(0, 48),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
              ),
              onPressed: () => _open(manuallyRequested: true),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.auto_awesome, color: AppColors.accent),
                  const SizedBox(width: 10),
                  Flexible(child: Text(tr('Try TVBro Premium'))),
                  const SizedBox(width: 8),
                  const Icon(Icons.arrow_forward_rounded, size: 19),
                ],
              ),
            ),
          ),
        );
}
