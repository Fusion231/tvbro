import 'package:flutter/material.dart';

import '../app_brand.dart';
import '../data/cloud_config.dart';
import '../data/device_class.dart';
import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../widgets/app_appearance.dart';
import '../widgets/app_logo.dart';
import '../widgets/boot_autostart_setting.dart';

enum ProfileSetupChoice { addSource, cloud, demo }

class FirstProfileSetup extends StatelessWidget {
  const FirstProfileSetup({
    super.key,
    required this.cloudAvailable,
    required this.onChoose,
    required this.onSkip,
  });

  final bool cloudAvailable;
  final ValueChanged<ProfileSetupChoice> onChoose;
  final VoidCallback onSkip;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final wide = constraints.maxWidth >= (isTelevision ? 560 : 680);
      final compact = constraints.maxHeight < 640;
      final local = _card(
        choice: ProfileSetupChoice.addSource,
        icon: Icons.tv_rounded,
        title: tr(isTelevision ? 'On this TV' : 'On this device'),
        description: tr(
          isTelevision
              ? CloudConfig.supportsLocalSetup
                    ? 'Add a playlist with the remote or your phone. No sign-in needed.'
                    : 'Add a profile and playlist using your remote.'
              : 'Add a profile and playlist on this device.',
        ),
        compact: compact,
      );
      final cloud = _card(
        choice: ProfileSetupChoice.cloud,
        icon: Icons.cloud_outlined,
        title: tr('In the cloud'),
        description: tr(
          'Set up your profile in the panel on your phone or computer.',
        ),
        compact: compact,
      );
      return SingleChildScrollView(
        padding: EdgeInsets.symmetric(
          horizontal: wide && !compact ? 40 : 20,
          vertical: compact ? 16 : 32,
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: cloudAvailable ? 1240 : 640),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: AppLogo(),
                ),
                SizedBox(height: compact ? 12 : 32),
                Text(
                  tr('Where do you want to set up your profile?'),
                  style: TextStyle(
                    fontSize: wide ? 38 : 28,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                SizedBox(height: compact ? 16 : 28),
                if (!cloudAvailable)
                  local
                else if (wide)
                  IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(child: local),
                        const SizedBox(width: 20),
                        Expanded(child: cloud),
                      ],
                    ),
                  )
                else ...[
                  local,
                  const SizedBox(height: 12),
                  cloud,
                ],
                const SizedBox(height: 8),
                OverflowBar(
                  spacing: 8,
                  children: [
                    TextButton(
                      onPressed: () => onChoose(ProfileSetupChoice.demo),
                      child: Text(tr('Try Demo streams')),
                    ),
                    TextButton(onPressed: onSkip, child: Text(tr('Skip'))),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    },
  );

  Widget _card({
    required ProfileSetupChoice choice,
    required IconData icon,
    required String title,
    required String description,
    required bool compact,
  }) => OutlinedButton(
    autofocus: choice == ProfileSetupChoice.addSource,
    onPressed: () => onChoose(choice),
    style:
        OutlinedButton.styleFrom(
          padding: EdgeInsets.all(compact ? 16 : 24),
          foregroundColor: AppColors.textHi,
          alignment: AlignmentDirectional.topStart,
        ).copyWith(
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.focused)
                ? AppAppearance.raised
                : AppAppearance.surface,
          ),
          side: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.focused)
                ? const BorderSide(color: AppColors.accent, width: 3)
                : const BorderSide(color: AppAppearance.line),
          ),
        ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            color: AppAppearance.background,
            borderRadius: BorderRadius.circular(AppAppearance.radius),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Icon(icon, size: compact ? 28 : 40),
          ),
        ),
        SizedBox(height: compact ? 10 : 20),
        Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  fontSize: compact ? 22 : 28,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(width: 8),
            const Icon(Icons.chevron_right_rounded, color: AppColors.textLo),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          description,
          style: TextStyle(
            fontSize: compact ? 15 : 18,
            color: AppColors.textLo,
          ),
        ),
      ],
    ),
  );
}

/// Shared first-source choices for a new profile and its empty HomeShell.
class ProfileSetupChoices extends StatelessWidget {
  final String? profileName;
  final bool? cloudAvailable;
  final ValueChanged<ProfileSetupChoice> onChoose;

  const ProfileSetupChoices({
    super.key,
    this.profileName,
    this.cloudAvailable,
    required this.onChoose,
  });

  @override
  Widget build(BuildContext context) {
    final name = profileName?.trim();
    return SetupContent(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            name == null || name.isEmpty
                ? tr('Choose how to get started')
                : tr('Set up {name}', {'name': name}),
            style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          Text(
            tr(
              'Connect your IPTV source, or explore {app} with '
              'sample channels and library content.',
              {'app': AppBrand.name},
            ),
            style: const TextStyle(color: AppColors.textLo),
          ),
          const SizedBox(height: 28),
          FocusTraversalGroup(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SetupAction(
                  primary: true,
                  autofocus: true,
                  onPressed: () => onChoose(ProfileSetupChoice.addSource),
                  icon: Icons.add_link_rounded,
                  title: tr('Add an IPTV source'),
                  subtitle: tr('M3U playlist, Xtream Codes, or Stalker portal'),
                ),
                const SizedBox(height: 12),
                if (cloudAvailable ?? CloudConfig.isConfigured) ...[
                  FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      backgroundColor: AppAppearance.surface,
                      foregroundColor: AppColors.textHi,
                      minimumSize: const Size.fromHeight(64),
                    ),
                    onPressed: () => onChoose(ProfileSetupChoice.cloud),
                    icon: const Icon(Icons.cloud_download_outlined),
                    label: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(tr('Download from cloud')),
                        Text(
                          tr(
                            'Sign in and restore your saved profile, playlists, and settings.',
                          ),
                          style: const TextStyle(fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                SetupAction(
                  onPressed: () => onChoose(ProfileSetupChoice.demo),
                  icon: Icons.play_circle_outline_rounded,
                  title: tr('Try Demo streams'),
                  subtitle: tr('Sample channels, movies, and series'),
                ),
              ],
            ),
          ),
          const BootAutostartSetting(),
        ],
      ),
    );
  }
}

class SetupAction extends StatelessWidget {
  const SetupAction({
    super.key,
    required this.onPressed,
    required this.icon,
    required this.title,
    this.subtitle,
    this.primary = false,
    this.autofocus = false,
  });

  final VoidCallback onPressed;
  final IconData icon;
  final String title;
  final String? subtitle;
  final bool primary;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final label = Row(
      children: [
        Icon(icon),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title),
              if (subtitle case final detail?)
                Text(detail, style: const TextStyle(fontSize: 12)),
            ],
          ),
        ),
        const SizedBox(width: 8),
        const Icon(Icons.chevron_right_rounded),
      ],
    );
    const size = Size.fromHeight(52);
    const padding = EdgeInsets.symmetric(horizontal: 14, vertical: 10);
    return primary
        ? FilledButton(
            autofocus: autofocus,
            onPressed: onPressed,
            style: FilledButton.styleFrom(minimumSize: size, padding: padding),
            child: label,
          )
        : OutlinedButton(
            autofocus: autofocus,
            onPressed: onPressed,
            style: OutlinedButton.styleFrom(minimumSize: size, padding: padding),
            child: label,
          );
  }
}

/// Setup forms stay in one reading column on touch and sit beside artwork on TV.
class SetupContent extends StatelessWidget {
  const SetupContent({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => AppAppearance(
    child: DecoratedBox(
      decoration: AppAppearance.backdrop,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 800;
          final short = constraints.maxHeight < 500;
          final artwork = ClipRRect(
            borderRadius: BorderRadius.circular(AppAppearance.radius),
            child: Image.asset(
              'assets/home/live.jpg',
              width: wide ? double.infinity : 220,
              height: short ? constraints.maxHeight * .6 : null,
              fit: BoxFit.contain,
              excludeFromSemantics: true,
            ),
          );
          return Align(
            alignment: short ? Alignment.topCenter : Alignment.center,
            child: Scrollbar(
              thumbVisibility: isTelevision,
              child: SingleChildScrollView(
                primary: true,
                padding: EdgeInsets.all(
                  short
                      ? 16
                      : wide
                      ? 36
                      : 20,
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: wide ? 1120 : 480),
                  child: wide
                      ? Row(
                          children: [
                            Expanded(child: child),
                            const SizedBox(width: 40),
                            Expanded(child: artwork),
                          ],
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (!(short && isTelevision)) ...[
                              Center(child: artwork),
                              const SizedBox(height: 24),
                            ],
                            child,
                          ],
                        ),
                ),
              ),
            ),
          );
        },
      ),
    ),
  );
}

/// First-run setup route. Backing out returns `null` and leaves the profile
/// without a source, so it can still be set up from Home later.
class ProfileSetupScreen extends StatelessWidget {
  final String? profileName;
  final bool? cloudAvailable;

  const ProfileSetupScreen({super.key, this.profileName, this.cloudAvailable});

  @override
  Widget build(BuildContext context) => AppAppearance(
    child: Scaffold(
      appBar: AppBar(title: Text(tr('Get started'))),
      body: SafeArea(
        top: false,
        child: ProfileSetupChoices(
          profileName: profileName,
          cloudAvailable: cloudAvailable,
          onChoose: (choice) => Navigator.of(context).pop(choice),
        ),
      ),
    ),
  );
}
