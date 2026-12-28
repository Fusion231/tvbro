import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../app_brand.dart';
import '../data/device_class.dart';
import '../data/supporter_access.dart';
import '../l10n/app_localizations.dart';
import '../theme.dart';
import 'app_appearance.dart';

enum PremiumBenefit {
  cloud(Icons.cloud_sync_outlined, 'Cloud sync'),
  resume(Icons.play_circle_outline, 'Resume movies and series'),
  downloads(Icons.download_outlined, 'Download movies and series'),
  favorites(Icons.star_border_rounded, 'Save favorite channels'),
  recordings(Icons.event_repeat_rounded, 'Schedule recurring recordings'),
  multiView(Icons.splitscreen_rounded, 'Watch two channels at once'),
  support(Icons.favorite_border_rounded, 'Support the project');

  const PremiumBenefit(this.icon, this.label);
  final IconData icon;
  final String label;
}

typedef PremiumResume = ({String title, Duration position, Duration? duration});

class PremiumOfferDialog extends StatefulWidget {
  const PremiumOfferDialog({
    super.key,
    required this.onClose,
    required this.actions,
    required this.showSplitScreen,
    this.showTrial = false,
    this.showTrialForNewSubscribers = false,
    this.initialBenefit = PremiumBenefit.cloud,
    this.resume,
    this.details,
    this.purchaseTerms,
    this.wideActions,
  });

  final VoidCallback onClose;
  final Widget actions;
  final bool showSplitScreen;
  final bool showTrial;
  final bool showTrialForNewSubscribers;
  final PremiumBenefit initialBenefit;
  final PremiumResume? resume;
  final Widget? details;
  final Widget? purchaseTerms;
  final Widget? wideActions;

  static const accent = Color(0xFFFF819F);
  static const wideSurface = Color(0xFF101A29);
  static const wideShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(15)),
    side: BorderSide(color: AppAppearance.line),
  );

  static final primaryStyle = FilledButton.styleFrom(
    backgroundColor: accent,
    foregroundColor: const Color(0xFF24121B),
    minimumSize: const Size(0, 48),
  );

  @override
  State<PremiumOfferDialog> createState() => _PremiumOfferDialogState();
}

class _PremiumOfferDialogState extends State<PremiumOfferDialog>
    with WidgetsBindingObserver {
  static const _interval = Duration(seconds: 5);
  late PremiumBenefit _selected;
  Timer? _timer;
  bool _allowRotation = false;

  List<PremiumBenefit> get _benefits => [
    for (final benefit in PremiumBenefit.values)
      if ((benefit != PremiumBenefit.downloads || widget.initialBenefit == PremiumBenefit.downloads) &&
          (benefit != PremiumBenefit.multiView || widget.showSplitScreen) &&
          (benefit != PremiumBenefit.favorites || favoritesRequireSupporter))
        benefit,
  ];

  @override
  void initState() {
    super.initState();
    _selected = widget.initialBenefit;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _allowRotation =
        ModalRoute.isCurrentOf(context) == true &&
        !MediaQuery.disableAnimationsOf(context) &&
        !MediaQuery.accessibleNavigationOf(context);
    _restartRotation();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      _restartRotation();

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  void _restartRotation() {
    _timer?.cancel();
    if (!_allowRotation ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    _timer = Timer.periodic(_interval, (_) {
      final benefits = _benefits;
      final next = (benefits.indexOf(_selected) + 1) % benefits.length;
      setState(() => _selected = benefits[next]);
    });
  }

  Widget _featureButton(PremiumBenefit benefit) {
    final selected = benefit == _selected;
    return Semantics(
      selected: selected,
      child: OutlinedButton(
        style: ButtonStyle(
          // Use the same focus outline for selected and unselected buttons.
          side: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.focused)) {
              return const BorderSide(color: Colors.white, width: 2);
            }
            return BorderSide(
              color: selected ? const Color(0xFF704451) : Colors.transparent,
            );
          }),
          backgroundColor: WidgetStatePropertyAll(
            selected ? const Color(0xFF35273A) : Colors.transparent,
          ),
          foregroundColor: const WidgetStatePropertyAll(AppColors.textHi),
          minimumSize: const WidgetStatePropertyAll(Size(0, 44)),
          padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          ),
        ),
        onPressed: () {
          setState(() => _selected = benefit);
          _restartRotation();
        },
        child: Row(
          children: [
            Icon(benefit.icon, size: 19, color: PremiumOfferDialog.accent),
            const SizedBox(width: 8),
            Expanded(child: Text(tr(benefit.label))),
            const Icon(Icons.chevron_right_rounded, size: 17),
          ],
        ),
      ),
    );
  }

  bool get _largeScreen =>
      isTelevision || defaultTargetPlatform == TargetPlatform.windows;

  @override
  Widget build(BuildContext context) => Dialog(
    constraints: BoxConstraints(
      maxWidth: defaultTargetPlatform == TargetPlatform.windows ? 760 : 860,
    ),
    insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
    backgroundColor: _largeScreen ? PremiumOfferDialog.wideSurface : null,
    shape: _largeScreen ? PremiumOfferDialog.wideShape : null,
    child: Padding(
      padding: _largeScreen
          ? const EdgeInsets.fromLTRB(19, 12, 19, 15)
          : const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 566;
          final preview = _BenefitPreview(
            benefit: _benefits.contains(_selected)
                ? _selected
                : _benefits.first,
            resume: widget.resume,
            wide: wide,
            showHeading: wide && _largeScreen,
          );
          final buttons = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final benefit in _benefits) _featureButton(benefit),
            ],
          );
          final terms = widget.purchaseTerms;
          final footer = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Divider(height: 12),
              if (wide && widget.showTrialForNewSubscribers)
                const SizedBox(height: 8),
              if (wide && (terms != null || widget.wideActions != null))
                Row(
                  children: [
                    Expanded(child: terms ?? const SizedBox.shrink()),
                    const SizedBox(width: 14),
                    if (widget.wideActions case final wideActions?)
                      Expanded(flex: 2, child: wideActions)
                    else
                      SizedBox(width: 220, child: widget.actions),
                  ],
                )
              else ...[
                if (terms != null) ...[terms, const SizedBox(height: 6)],
                widget.actions,
              ],
            ],
          );
          final pinActions =
              constraints.maxHeight >= (!wide && terms != null ? 440 : 260) &&
              MediaQuery.textScalerOf(context).scale(14) <= 23;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PremiumOfferHeader(
                showTrial: widget.showTrial,
                showTrialForNewSubscribers: widget.showTrialForNewSubscribers,
                onClose: widget.onClose,
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.only(top: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (wide)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(flex: 7, child: preview),
                            const SizedBox(width: 16),
                            Expanded(flex: 6, child: buttons),
                          ],
                        )
                      else ...[
                        preview,
                        const SizedBox(height: 8),
                        buttons,
                      ],
                      if (widget.details case final details?) ...[
                        const SizedBox(height: 10),
                        details,
                      ],
                      if (!pinActions) footer,
                    ],
                  ),
                ),
              ),
              if (pinActions) footer,
            ],
          );
        },
      ),
    ),
  );
}

class PremiumOfferSecondaryActions extends StatelessWidget {
  const PremiumOfferSecondaryActions({
    super.key,
    required this.onRefresh,
    required this.onClose,
  });

  final VoidCallback? onRefresh;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => IntrinsicHeight(
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: OutlinedButton(
            onPressed: onRefresh,
            child: Text(tr('Refresh access'), textAlign: TextAlign.center),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: OutlinedButton(
            onPressed: onClose,
            child: Text(tr('Close'), textAlign: TextAlign.center),
          ),
        ),
      ],
    ),
  );
}

class PremiumOfferHeader extends StatelessWidget {
  const PremiumOfferHeader({
    super.key,
    required this.showTrial,
    required this.onClose,
    this.showTrialForNewSubscribers = false,
  });

  final bool showTrial;
  final bool showTrialForNewSubscribers;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'TVBro Premium',
                style: text.titleLarge?.copyWith(fontWeight: FontWeight.w800),
              ),
              if (showTrial || showTrialForNewSubscribers)
                Text(
                  tr(
                    showTrial
                        ? '7-day free trial'
                        : '7-day free trial for new subscribers',
                  ),
                  style: text.titleSmall?.copyWith(
                    color: const Color(0xFFFFB6C8),
                  ),
                ),
            ],
          ),
        ),
        IconButton(
          tooltip: tr('Close'),
          onPressed: onClose,
          icon: const Icon(Icons.close),
        ),
      ],
    );
  }
}

class _BenefitPreview extends StatelessWidget {
  const _BenefitPreview({
    required this.benefit,
    required this.resume,
    required this.wide,
    required this.showHeading,
  });

  final PremiumBenefit benefit;
  final PremiumResume? resume;
  final bool wide;
  final bool showHeading;

  static const _pink = PremiumOfferDialog.accent;
  static const _dark = Color(0xFF0F1725);

  String get _heading => switch (benefit) {
    PremiumBenefit.cloud => 'Your progress in the cloud',
    PremiumBenefit.resume => 'Pick up where you left off',
    PremiumBenefit.favorites => 'Keep favorite channels handy',
    _ => benefit.label,
  };

  String get _caption => switch (benefit) {
    PremiumBenefit.cloud =>
      'Your progress follows you to another device on the same profile.',
    PremiumBenefit.downloads => 'Saved on this device',
    PremiumBenefit.resume => 'Playback starts from your saved position.',
    PremiumBenefit.favorites => 'Star a channel to find it in Favorites.',
    PremiumBenefit.recordings => 'Set the schedule once. TVBro records the program on the days you choose.',
    PremiumBenefit.multiView =>
      'Watch two broadcasts at once and choose which one you hear.',
    PremiumBenefit.support =>
      'Your subscription supports new features and updates.',
  };

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final preview = switch (benefit) {
      PremiumBenefit.cloud => _cloud(),
      PremiumBenefit.downloads => _picture(
        'episode',
        const Center(child: Icon(Icons.download_outlined, size: 48)),
      ),
      PremiumBenefit.resume => _resume(),
      PremiumBenefit.favorites => _favorites(),
      PremiumBenefit.recordings => _recordings(context),
      PremiumBenefit.multiView => _multiView(),
      PremiumBenefit.support => _support(),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (benefit == PremiumBenefit.resume && resume != null)
          Text(
            tr('Resume from {position}', {
              'position': _playbackTime(resume!.position),
            }),
            style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w800),
          )
        else if (showHeading)
          Text(
            tr(_heading),
            style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w800),
          ),
        const SizedBox(height: 4),
        Container(
          height:
              (wide ? 174 : 142) +
              (MediaQuery.textScalerOf(context).scale(14) - 14).clamp(0, 40),
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: _dark,
            border: Border.all(color: AppAppearance.line),
            borderRadius: BorderRadius.circular(9),
          ),
          child: preview,
        ),
        const SizedBox(height: 6),
        Text(
          tr(_caption),
          style: text.bodySmall?.copyWith(color: AppColors.textLo),
        ),
      ],
    );
  }

  Widget _cloud() => Padding(
    padding: const EdgeInsets.all(10),
    child: Row(
      children: [
        Expanded(
          child: _device(Icons.smartphone, 'Phone', 'Paused', portrait: true),
        ),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 7),
          child: Icon(Icons.cloud_done_outlined, color: _pink),
        ),
        Expanded(
          child: _device(
            isTelevision ? Icons.tv_rounded : Icons.desktop_windows_outlined,
            isTelevision || defaultTargetPlatform != TargetPlatform.windows
                ? 'TV'
                : 'Computer',
            'Ready to resume',
          ),
        ),
      ],
    ),
  );

  Widget _device(
    IconData icon,
    String name,
    String status, {
    bool portrait = false,
  }) {
    final label = Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(icon, size: 14, color: _pink),
        const SizedBox(width: 3),
        Flexible(child: _small(tr(name))),
      ],
    );
    final screen = ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: _picture(
        'episode',
        Align(
          alignment: Alignment.bottomLeft,
          child: Padding(
            padding: const EdgeInsets.all(5),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _small('24:10'),
                const SizedBox(height: 3),
                _progress(.55),
              ],
            ),
          ),
        ),
      ),
    );
    return Column(
      children: [
        if (!showHeading) ...[label, const SizedBox(height: 4)],
        Expanded(
          child: showHeading
              ? Center(
                  child: AspectRatio(
                    aspectRatio: portrait ? 9 / 16 : 16 / 9,
                    child: Container(
                      padding: const EdgeInsets.all(2),
                      decoration: BoxDecoration(
                        color: AppAppearance.line,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: screen,
                    ),
                  ),
                )
              : screen,
        ),
        const SizedBox(height: 4),
        if (showHeading) label else _small(tr(status)),
      ],
    );
  }

  Widget _resume() {
    final value = resume;
    final position =
        value?.position ?? const Duration(minutes: 24, seconds: 10);
    final duration = value?.duration;
    final elapsed = _playbackTime(position);
    final total = duration == null ? null : _playbackTime(duration);
    final progress = duration != null && duration > Duration.zero
        ? (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0)
        : .55;
    return _picture(
      'episode',
      Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (value == null)
                _small(tr('Episode {number}', {'number': 3}))
              else
                _small(
                  tr('Continue watching “{title}”.', {'title': value.title}),
                ),
              const SizedBox(height: 4),
              Semantics(
                label: total == null
                    ? tr('Resume from {position}', {'position': elapsed})
                    : tr('Saved position: {position} of {total}', {
                        'position': elapsed,
                        'total': total,
                      }),
                child: ExcludeSemantics(child: _progress(progress)),
              ),
              const SizedBox(height: 4),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [_small(elapsed), if (total != null) _small(total)],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _favorites() => Padding(
    padding: const EdgeInsets.all(8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _small(tr('Favorites')),
        for (final (asset, name) in [
          ('news', tr('Evening News')),
          ('football', tr('Football')),
          ('tennis', tr('Tennis')),
        ])
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                children: [
                  SizedBox(
                    width: 38,
                    child: Image.asset(
                      'assets/premium/$asset.jpg',
                      width: 38,
                      height: 24,
                      fit: BoxFit.cover,
                      excludeFromSemantics: true,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(child: _small(name)),
                  const Icon(Icons.star_rounded, size: 16, color: _pink),
                ],
              ),
            ),
          ),
      ],
    ),
  );

  Widget _recordings(BuildContext context) {
    final weekdays = MaterialLocalizations.of(context).narrowWeekdays;
    return Padding(
      padding: const EdgeInsets.all(8),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.event_available, color: _pink, size: 17),
              const SizedBox(width: 5),
              Flexible(child: _small(tr('Program scheduled'))),
            ],
          ),
          _small(tr('Evening News')),
          _small('20:00–20:30'),
          const SizedBox(height: 7),
          _small(tr('Repeat weekly')),
          Row(
            children: [
              for (var index = 0; index < 7; index++)
                Expanded(
                  child: Container(
                    alignment: Alignment.center,
                    margin: const EdgeInsets.only(top: 4, right: 3),
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(4),
                      color: index == 0 || index == 2 || index == 4
                          ? const Color(0xFF6D3B4D)
                          : AppAppearance.raised,
                    ),
                    child: _small(weekdays[(index + 1) % 7]),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _multiView() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Padding(
        padding: EdgeInsets.symmetric(horizontal: 7, vertical: 4),
        child: Row(
          children: [
            Icon(Icons.grid_view_rounded, size: 14, color: _pink),
            SizedBox(width: 4),
            Text('MultiView'),
          ],
        ),
      ),
      Expanded(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: _picture(
                'football',
                const Align(
                  alignment: Alignment.bottomRight,
                  child: Padding(
                    padding: EdgeInsets.all(6),
                    child: Icon(Icons.volume_off_rounded, size: 16),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 3),
            Expanded(
              child: _picture(
                'tennis',
                const Align(
                  alignment: Alignment.bottomRight,
                  child: Padding(
                    padding: EdgeInsets.all(6),
                    child: Icon(
                      Icons.volume_up_rounded,
                      size: 16,
                      color: _pink,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ],
  );

  Widget _support() => DecoratedBox(
    decoration: const BoxDecoration(
      gradient: RadialGradient(colors: [Color(0xFF42273C), _dark]),
    ),
    child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Image.asset(AppBrand.logoAsset, height: 46, excludeFromSemantics: true),
        const SizedBox(height: 8),
        _small(tr('New features and app updates')),
      ],
    ),
  );

  Widget _picture(String asset, Widget child) => Stack(
    fit: StackFit.expand,
    children: [
      Image.asset(
        'assets/premium/$asset.jpg',
        fit: BoxFit.cover,
        excludeFromSemantics: true,
      ),
      const DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.transparent, Color(0xDD0A101D)],
          ),
        ),
      ),
      child,
    ],
  );

  Widget _small(String text) => Text(
    text,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: const TextStyle(fontSize: 12, color: AppColors.textHi),
  );

  Widget _progress(double value) => LinearProgressIndicator(
    value: value,
    minHeight: 4,
    borderRadius: BorderRadius.circular(3),
    color: _pink,
    backgroundColor: const Color(0xFF574253),
  );

  String _playbackTime(Duration duration) {
    final hours = duration.inHours;
    final minutes = duration.inMinutes.remainder(60);
    final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
    return hours > 0
        ? '$hours:${minutes.toString().padLeft(2, '0')}:$seconds'
        : '${duration.inMinutes}:$seconds';
  }
}
