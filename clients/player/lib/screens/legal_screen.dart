import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../widgets/app_appearance.dart';
import '../l10n/app_localizations.dart';
import '../app_brand.dart';
import '../data/app_links.dart';
import '../data/cloud_config.dart';
import '../data/distribution_channel.dart';
import '../data/local_setup.dart';
import '../data/update_service.dart' show appVersion;
import '../theme.dart';
import '../widgets/focusable_card.dart';

/// Help & about — links to support and gives users control over QR statistics.
class LegalScreen extends StatelessWidget {
  const LegalScreen({super.key});

  Future<void> _open(BuildContext context, String value) async {
    final opened = await launchUrl(
      Uri.parse(value),
      mode: LaunchMode.externalApplication,
    );
    if (!opened && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('Could not open the web page.'))),
      );
    }
  }

  @override
  Widget build(BuildContext context) =>
      AppAppearance(child: Builder(builder: _buildScreen));

  Widget _buildScreen(BuildContext context) {
    final support = AppLinks.support;
    final website = AppLinks.website;
    final repository = AppLinks.repository;
    final privacyPolicy = AppLinks.privacyPolicy;
    final deleteCloudAccount = AppLinks.deleteCloudAccount;
    return Scaffold(
      appBar: AppBar(title: Text(tr('Help & about'))),
      // Edge-to-edge (targetSdk 35+): the AppBar consumes the top inset, but the
      // body would otherwise run under the gesture/3-button bar — which in
      // landscape sits on the *side*, hiding the cards' trailing link icons.
      body: SafeArea(
        top: false,
        // Capped and centred: this screen is entirely running prose, which is
        // unreadable stretched across a maximised desktop window.
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: kSettingsMaxContentWidth,
            ),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text(
                  tr(
                    '{app} is a private IPTV player. '
                    'Connect the IPTV sources you already have access to: '
                    'Stalker portal, Xtream account, or M3U playlist, or try the '
                    'built-in Demo. The TVBro project and contributor resources '
                    'are linked below.',
                    {'app': AppBrand.name},
                  ),
                  style: TextStyle(color: AppColors.textLo),
                ),
                const SizedBox(height: 16),
                if (support != null)
                  _LinkCard(
                    // A D-pad user entering this screen should land on a visible focus
                    // ring immediately, not on an unfocused scaffold.
                    autofocus: true,
                    icon: Icons.help_outline,
                    title: tr('Support'),
                    subtitle: tr('Troubleshooting and contact information'),
                    onTap: () => _open(context, support),
                  ),
                // Above the repository link on purpose: someone opening this
                // screen for help wants the guides, not the source.
                if (website != null)
                  _LinkCard(
                    autofocus: support == null,
                    icon: Icons.menu_book_outlined,
                    title: tr('Knowledge base'),
                    subtitle: tr(
                      'Guides for setup, pairing, and the TV remote',
                    ),
                    onTap: () => _open(context, website),
                  ),
                if (repository != null)
                  _LinkCard(
                    autofocus: support == null && website == null,
                    icon: Icons.code,
                    title: tr('Source code & contributors'),
                    subtitle: tr(
                      DistributionConfig.channel.isConsumptionOnly
                          ? 'TVBro source code and license'
                          : 'TVBro project, contributors and license on GitHub',
                    ),
                    onTap: () => _open(context, repository),
                  ),
                if (privacyPolicy != null)
                  _LinkCard(
                    icon: Icons.privacy_tip_outlined,
                    title: tr('Privacy policy'),
                    subtitle: tr('What the app stores and sends'),
                    onTap: () => _open(context, privacyPolicy),
                  ),
                if (deleteCloudAccount != null)
                  _LinkCard(
                    icon: Icons.delete_outline,
                    title: tr('Delete cloud account'),
                    subtitle: tr(
                      'Permanently remove an optional panel account and its cloud data',
                    ),
                    onTap: () => _open(context, deleteCloudAccount),
                  ),
                if (CloudConfig.supportsLocalSetup) const _QrSetupStatsTile(),
                const SizedBox(height: 20),
                const _VersionLine(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _QrSetupStatsTile extends StatefulWidget {
  const _QrSetupStatsTile();

  @override
  State<_QrSetupStatsTile> createState() => _QrSetupStatsTileState();
}

class _QrSetupStatsTileState extends State<_QrSetupStatsTile> {
  static const _stats = LocalSetupStats();
  bool? _enabled;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    final id = await _stats.installationId();
    if (mounted) setState(() => _enabled = id != null);
  }

  Future<void> _update(bool enabled) async {
    if (_saving) return;
    _saving = true;
    try {
      await _stats.setEnabled(enabled);
      if (mounted) setState(() => _enabled = enabled);
    } on Exception {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              tr('Could not update QR setup statistics. Try again.'),
            ),
          ),
        );
      }
    } finally {
      _saving = false;
    }
  }

  @override
  Widget build(BuildContext context) => SwitchListTile(
    title: Text(tr('Share QR setup statistics')),
    subtitle: Text(
      tr(
        'Send a random installation ID when starting QR setup to help count devices using it.',
      ),
    ),
    value: _enabled ?? false,
    onChanged: _enabled == null ? null : _update,
  );
}

/// A single D-pad-navigable link row (FocusableCard so the OK-ring convention
/// and "OK to activate" behaviour match the rest of the TV-facing UI).
class _LinkCard extends StatelessWidget {
  const _LinkCard({
    this.autofocus = false,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final bool autofocus;
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return FocusableCard(
      autofocus: autofocus,
      onTap: onTap,
      scrollOnFocus: false,
      semanticsLabel: tr('{title}. {subtitle}. Opens in your browser.', {
        'title': title,
        'subtitle': subtitle,
      }),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Icon(icon, size: 22, color: AppColors.textLo),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      color: AppColors.textLo,
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            const Icon(Icons.open_in_new, size: 18, color: AppColors.textLo),
          ],
        ),
      ),
    );
  }
}

/// App version, read from package metadata. Useful in support requests; nothing
/// is sent anywhere.
class _VersionLine extends StatelessWidget {
  const _VersionLine();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<String>(
      future: appVersion(),
      builder: (context, snapshot) {
        final version = snapshot.data;
        return Text(
          version == null
              ? tr('{app} · Based on iptvs by GCHOfficial · GPLv3', {
                  'app': AppBrand.name,
                })
              : tr('{app} {version} · Based on iptvs by GCHOfficial · GPLv3', {
                  'app': AppBrand.name,
                  'version': version,
                }),
          style: const TextStyle(color: AppColors.textLo, fontSize: 12),
        );
      },
    );
  }
}
