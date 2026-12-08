import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/cloud_config.dart';
import '../data/cloud_sync.dart';
import '../data/local_playlist_management.dart';
import '../data/local_profile_store.dart';
import '../data/local_setup.dart';
import '../data/source_store.dart';
import '../l10n/app_localizations.dart';
import '../sources/source_config.dart';
import '../theme.dart';
import '../widgets/app_appearance.dart';
import '../widgets/app_logo.dart';
import '../widgets/local_setup_panel.dart';
import '../widgets/pairing_qr.dart';
import 'cloud_sync_screen.dart';

typedef _PlaylistEditor = ({
  String? profileId,
  List<SourceConfig> sources,
  LocalSetupPlaylists? playlists,
});

class AccountScreen extends StatefulWidget {
  const AccountScreen({
    super.key,
    required this.store,
    required this.sync,
    required this.onCloudSettings,
    this.onSourcesChanged,
  });

  final SourceStore store;
  final CloudSync sync;
  final Future<void> Function() onCloudSettings;
  final VoidCallback? onSourcesChanged;

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  List<SourceConfig> _sources = const [];
  _PlaylistEditor? _editing;
  bool _paired = false;
  bool _loading = true;
  bool _opening = false;
  String? _browserProfileId;
  final _editFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    _readSources();
    _readAccount();
    _readBrowserAccess();
  }

  @override
  void dispose() {
    _editFocus.dispose();
    super.dispose();
  }

  Future<void> _readSources() async {
    try {
      final sources = await _eligibleSources();
      if (mounted) setState(() => _sources = sources);
    } catch (_) {
      if (mounted) _showMessage('Could not load playlists.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _readAccount() async {
    try {
      final paired = await widget.sync.isPaired();
      if (mounted) setState(() => _paired = paired);
    } catch (_) {
      // Editing remains available offline. The account action retries the check.
    }
  }

  Future<void> _readBrowserAccess() async {
    try {
      final profileId = await const LocalProfileStore().activeId();
      final connection = profileId == null
          ? null
          : await const LocalPlaylistManagement().read(profileId);
      if (mounted) {
        setState(() => _browserProfileId = connection == null ? null : profileId);
      }
    } on Exception {
      // The one-time editor remains available when device storage is unavailable.
    }
  }

  Future<void> _disconnectBrowser(String profileId) async {
    if (_opening) return;
    setState(() => _opening = true);
    try {
      if (await const LocalProfileStore().activeId() != profileId) return;
      await const LocalPlaylistManagement().revoke(profileId);
      if (mounted) setState(() => _browserProfileId = null);
    } on Exception {
      if (mounted) _showMessage('Could not disconnect the browser.');
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<List<SourceConfig>> _eligibleSources() async =>
      (await widget.store.list())
          .where((s) => localSetupFields.containsKey(s.kind))
          .toList();

  Future<void> _openEditor() async {
    if (_opening) return;
    _opening = true;
    try {
      const profiles = LocalProfileStore();
      final profileId = await profiles.activeId();
      final sources = await _eligibleSources();
      if (profileId != await profiles.activeId() || !mounted) return;
      setState(() => _sources = sources);
      if (sources.isEmpty) return;

      final playlists = LocalSetupPlaylists.tryCreate(sources);
      // shortcut: the relay caps snapshots at 128 KiB, use one QR per selected playlist if needed.
      final selected = playlists == null ? await _chooseSource(sources) : null;
      if (playlists == null && selected == null) return;
      if (profileId != await profiles.activeId() || !mounted) return;
      setState(() {
        _editing = (
          profileId: profileId,
          sources: selected == null ? sources : [selected],
          playlists: playlists,
        );
      });
    } on Exception {
      if (mounted) _showMessage('Could not load playlists.');
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<SourceConfig?> _chooseSource(List<SourceConfig> sources) async =>
      sources.length == 1
      ? sources.single
      : showDialog<SourceConfig>(
          context: context,
          builder: (context) => SimpleDialog(
            title: Text(tr('Choose a playlist')),
            children: [
              for (final (index, source) in sources.indexed)
                ListTile(
                  autofocus: index == 0,
                  title: Text(
                    source.label.isEmpty ? tr('Unnamed source') : source.label,
                  ),
                  onTap: () => Navigator.pop(context, source),
                ),
            ],
          ),
        );

  void _closeEditor() {
    setState(() => _editing = null);
    _editFocus.requestFocus();
  }

  Future<bool> _editorIsCurrent(_PlaylistEditor editor) async {
    final activeId = await const LocalProfileStore().activeId();
    return mounted && _editing == editor && activeId == editor.profileId;
  }

  Future<bool> _save(_PlaylistEditor editor, SourceConfig updated) async {
    final original = editor.sources
        .where((s) => s.id == updated.id)
        .firstOrNull;
    if (original == null ||
        !await widget.store.saveIfUnchanged(
          original,
          updated,
          stillCurrent: () => _editorIsCurrent(editor),
        )) {
      if (mounted) {
        _showMessage('This playlist changed. Reopen the editor and try again.');
      }
      throw StateError('Playlist changed');
    }
    widget.onSourcesChanged?.call();
    await _readSources();
    return true;
  }

  void _showMessage(String message) =>
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(tr(message))));

  Future<void> _openAccount() async {
    if (_opening) return;
    setState(() {
      _opening = true;
      _editing = null;
    });
    try {
      if (await widget.sync.isPaired()) {
        if (!mounted) return;
        setState(() => _paired = true);
        await _showPanel();
      } else {
        if (!mounted) return;
        final linked = await Navigator.of(context).push<bool>(
          MaterialPageRoute(
            builder: (_) => CloudSyncScreen.connectEmail(sync: widget.sync),
          ),
        );
        if (mounted && linked == true) setState(() => _paired = true);
      }
    } catch (_) {
      if (mounted) {
        _showMessage(
          'Could not check access. Check your connection and try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _showPanel() {
    final url = Uri.parse(
      CloudConfig.accountPanelUrl(AppLanguageController.instance.language.code),
    );
    return showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('Open panel')),
        content: PairingQrView(
          link: url.toString(),
          semanticsLabel: tr('Open panel'),
        ),
        actions: [
          FilledButton(
            autofocus: true,
            onPressed: () async {
              var opened = false;
              try {
                opened = await launchUrl(
                  url,
                  mode: LaunchMode.externalApplication,
                );
              } catch (_) {}
              if (!opened && mounted) {
                _showMessage(
                  'Could not open the browser. Scan the code or enter the address on your phone.',
                );
              }
            },
            child: Text(tr('Open in browser')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('Close')),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AppAppearance(
    child: PopScope(
      canPop: _editing == null,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && _editing != null) _closeEditor();
      },
      child: Builder(builder: _screen),
    ),
  );

  Widget _screen(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(tr('TVBro account')),
      actions: const [
        Padding(
          padding: EdgeInsetsDirectional.only(end: 18),
          child: AppLogo(height: 32),
        ),
      ],
    ),
    body: SafeArea(
      child: _loading
          ? const Center(child: CircularProgressIndicator())
          : LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= 700;
                final editing = _editing;
                final playlist = editing == null
                    ? _cardButton(
                        focusNode: _editFocus,
                        autofocus: _sources.isNotEmpty,
                        enabled: _sources.isNotEmpty,
                        onPressed: _openEditor,
                        icon: Icons.send_to_mobile_rounded,
                        title: 'Edit playlist in browser',
                        description: _sources.isEmpty
                            ? 'No playlist to edit'
                            : 'Connect a phone or computer without email.',
                      )
                    : LocalSetupCard(
                        child: LocalSetupPanel(
                          existing: editing.playlists == null
                              ? editing.sources.single
                              : null,
                          playlists: editing.playlists,
                          store: widget.store,
                          validateManagedEdits: true,
                          canShare: () => _editorIsCurrent(editing),
                          onSave: (updated) => _save(editing, updated),
                          onSaved: () {
                            _closeEditor();
                            _readBrowserAccess();
                            _showMessage('Playlist received');
                          },
                        ),
                      );
                final account = _cardButton(
                  autofocus: _sources.isEmpty,
                  enabled: !_opening,
                  onPressed: _openAccount,
                  icon: _paired
                      ? Icons.mark_email_read_outlined
                      : Icons.mail_outline_rounded,
                  title: _paired
                      ? 'Email account connected'
                      : 'Connect email account',
                  description: _paired
                      ? 'Open panel'
                      : 'Sign in to TVBro to use cloud and Premium.',
                );
                final cards = wide
                    ? Row(
                        crossAxisAlignment: editing == null
                            ? CrossAxisAlignment.stretch
                            : CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            flex: editing == null ? 1 : 2,
                            child: playlist,
                          ),
                          const SizedBox(width: 16),
                          Expanded(child: account),
                        ],
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          playlist,
                          const SizedBox(height: 14),
                          account,
                        ],
                      );
                return SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1180),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (editing == null) ...[
                            Text(
                              tr('This profile is local'),
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                            const SizedBox(height: 20),
                          ],
                          if (wide && editing == null)
                            IntrinsicHeight(child: cards)
                          else
                            cards,
                          if (_browserProfileId case final String profileId when editing == null) ...[
                            const SizedBox(height: 14),
                            Align(
                              alignment: AlignmentDirectional.centerEnd,
                              child: OutlinedButton.icon(
                                onPressed: _opening
                                    ? null
                                    : () => _disconnectBrowser(profileId),
                                icon: const Icon(Icons.link_off_rounded),
                                label: Text(tr('Disconnect browser')),
                              ),
                            ),
                          ],
                          if (_paired) ...[
                            const SizedBox(height: 14),
                            Align(
                              alignment: AlignmentDirectional.centerEnd,
                              child: OutlinedButton.icon(
                                onPressed: _opening
                                    ? null
                                    : () async {
                                        if (_editing != null) _closeEditor();
                                        await widget.onCloudSettings();
                                        if (mounted) {
                                          widget.onSourcesChanged?.call();
                                          Navigator.of(this.context).pop();
                                        }
                                      },
                                icon: const Icon(Icons.cloud_outlined),
                                label: Text(tr('Cloud profile transfers')),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
    ),
  );

  Widget _cardButton({
    FocusNode? focusNode,
    required bool autofocus,
    required bool enabled,
    required VoidCallback onPressed,
    required IconData icon,
    required String title,
    required String description,
  }) => OutlinedButton(
    focusNode: focusNode,
    autofocus: autofocus,
    onPressed: enabled ? onPressed : null,
    style:
        OutlinedButton.styleFrom(
          padding: const EdgeInsets.all(20),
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
            child: Icon(icon, size: 31),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: Text(
                tr(title),
                style: const TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const Icon(Icons.chevron_right_rounded),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          tr(description),
          style: const TextStyle(fontSize: 16, color: AppColors.textLo),
        ),
      ],
    ),
  );
}
