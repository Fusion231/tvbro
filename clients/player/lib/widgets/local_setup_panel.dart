import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, mapEquals;
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/cloud_config.dart';
import '../data/cloud_crypto.dart';
import '../data/device_class.dart';
import '../data/local_playlist_management.dart';
import '../data/local_profile_store.dart';
import '../data/local_setup.dart';
import '../data/source_store.dart';
import '../l10n/app_localizations.dart';
import '../sources/source_config.dart';
import '../theme.dart';
import 'app_appearance.dart';
import 'pairing_qr.dart';

/// A temporary QR claims the device for a browser without signing into email.
class LocalSetupPanel extends StatefulWidget {
  const LocalSetupPanel({
    super.key,
    this.existing,
    this.playlists,
    this.store,
    this.canShare,
    required this.onSave,
    this.onSaved,
    this.autoStart = true,
    this.renewCode = true,
    this.createsLocalProfile = false,
    this.validateManagedEdits = false,
    this.phoneLayout = false,
  }) : assert(existing == null || playlists == null);

  final SourceConfig? existing;
  final LocalSetupPlaylists? playlists;
  final SourceStore? store;
  final Future<bool> Function()? canShare;
  final Future<bool> Function(SourceConfig) onSave;
  final VoidCallback? onSaved;
  final bool autoStart;
  final bool renewCode;
  final bool createsLocalProfile;
  final bool validateManagedEdits;
  final bool phoneLayout;

  bool get _isEdit => existing != null || playlists != null;

  @override
  State<LocalSetupPanel> createState() => _LocalSetupPanelState();
}

class _LocalSetupPanelState extends State<LocalSetupPanel>
    with WidgetsBindingObserver {
  LocalSetupApi? _api;
  Map<String, Object?>? _authorization;
  Uri? _link;
  String? _code;
  List<int>? _shared;
  bool _saving = false;
  String? _message;
  Completer<void>? _foreground;
  LocalPlaylistCredentials? _management;
  String? _profileId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.autoStart &&
        (Platform.isAndroid ||
            Platform.isIOS ||
            defaultTargetPlatform == TargetPlatform.windows) &&
        CloudConfig.supportsLocalSetup) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_start());
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _releaseForegroundWait();
  }

  void _releaseForegroundWait() {
    _foreground?.complete();
    _foreground = null;
  }

  bool _current(LocalSetupApi api) => mounted && identical(_api, api);

  void _cancel() {
    final api = _api;
    final authorization = _authorization;
    _api = null;
    _releaseForegroundWait();
    _authorization = null;
    _link = null;
    _code = null;
    _shared = null;
    api?.close();
    if (authorization != null) unawaited(_endSession(authorization));
  }

  Future<void> _endSession(Map<String, Object?> authorization) async {
    final api = LocalSetupApi(CloudConfig.url);
    try {
      await api.post('cancel', authorization);
    } on Exception {
      // The server also expires sessions if the device went offline.
    } finally {
      api.close();
    }
  }

  Future<void> _start() async {
    if (_api != null || !CloudConfig.supportsLocalSetup) return;
    final api = LocalSetupApi(CloudConfig.url);
    setState(() {
      _api = api;
      _message = 'Preparing connection…';
    });
    try {
      final canShare = widget.canShare;
      if (canShare != null && !await canShare()) {
        throw StateError('Editor closed');
      }
      final keys = generateP256KeyPair();
      final publicKey = base64.encode(keys.publicKey);
      final installationId = await const LocalSetupStats().installationId();
      LocalPlaylistCredentials? management;
      if (widget.store != null) {
        try {
          final profileId = await const LocalProfileStore().activeId();
          if (profileId != null || widget.createsLocalProfile) {
            management = _profileId == profileId ? _management : null;
            if (profileId != null) {
              management ??= await const LocalPlaylistManagement().read(
                profileId,
              );
            }
            management ??= LocalPlaylistCredentials.generate();
            _profileId = profileId;
            _management = management;
          }
        } on Exception {
          // A storage failure should leave the one-time setup available.
        }
      }
      if (!_current(api)) return;
      final session = await api.post('create', {
        'mode': widget._isEdit ? 'edit' : 'add',
        'publicKey': publicKey,
        'installationId': ?installationId,
        'managementToken': ?management?.token,
      });
      final id = session['id'] as String;
      final authorization = {
        'id': id,
        'token': session['deviceToken'] as String,
      };
      if (!_current(api)) {
        unawaited(_endSession(authorization));
        return;
      }
      final language = AppLanguageController.instance.language.code;
      setState(() {
        _authorization = authorization;
        _link = localSetupLink(
          CloudConfig.panelUrl,
          id: id,
          invite: session['invite'] as String,
          publicKey: publicKey,
          language: language,
        );
        _code = session['code'] as String;
        _message = 'Waiting for a connection';
      });
      await _watch(
        api,
        authorization,
        keys,
        session['revision'] as int,
        DateTime.parse(session['expiresAt'] as String),
      );
    } catch (error) {
      if (!_current(api)) return;
      final expired = error is LocalSetupException && error.status == 410;
      final renew = expired && _link != null && widget.renewCode;
      _cancel();
      setState(
        () => _message = expired
            ? 'The code expired'
            : 'Browser setup is unavailable',
      );
      if (renew) unawaited(_start());
    }
  }

  Future<void> _watch(
    LocalSetupApi api,
    Map<String, Object?> auth,
    EcKeyPair keys,
    int revision,
    DateTime expiresAt,
  ) async {
    var unchanged = 0;
    while (_current(api)) {
      if (DateTime.now().isAfter(expiresAt)) {
        throw const LocalSetupException(410);
      }
      final Map<String, Object?> frame;
      try {
        frame = await api.post('device', {...auth, 'revision': revision});
      } on Exception catch (error) {
        if (error is! SocketException &&
            error is! HttpException &&
            error is! TimeoutException &&
            !(error is LocalSetupException &&
                (error.status == 429 || error.status >= 500))) {
          rethrow;
        }
        await Future<void>.delayed(Duration(milliseconds: (500 << unchanged)));
        if (unchanged < 4) unchanged++;
        continue;
      }
      if (!_current(api)) return;
      final next = frame['revision'] as int;
      if (frame['expiresAt'] case final String expiry) {
        expiresAt = DateTime.parse(expiry);
      }
      if (next == revision) {
        await Future<void>.delayed(Duration(milliseconds: (250 << unchanged)));
        if (unchanged < 4) unchanged++;
        continue;
      }
      unchanged = 0;
      revision = next;
      final status = frame['status'];
      if (frame['browserPublicKey'] case final String key) {
        _shared ??= ecdhSharedX(keys.privateKey, b64Decode(key));
      }
      if (status == 'submitted') {
        final lifecycle = WidgetsBinding.instance.lifecycleState;
        if (isMobileDevice &&
            lifecycle != null &&
            lifecycle != AppLifecycleState.resumed) {
          await (_foreground ??= Completer<void>()).future;
          if (!_current(api)) return;
          if (DateTime.now().isAfter(expiresAt)) {
            throw const LocalSetupException(410);
          }
        }
        final reopened = await _saveSubmission(api, auth, frame);
        if (reopened == null) return;
        revision = reopened;
        continue;
      }
      if (status == 'cancelled' ||
          status == 'rejected' ||
          status == 'acknowledged') {
        return;
      }
      if (status == 'joined') {
        setState(() => _message = 'Browser connected');
        final existing = widget.existing;
        final data =
            widget.playlists?.snapshot ??
            (existing == null ? null : localSetupSnapshot(existing));
        final management = frame['managed'] == true ? _management : null;
        if (data != null || management != null) {
          final snapshot = await sealLocalSetup(
            {
              ...?data,
              if (management != null) 'management': {'key': management.key},
            },
            _shared!,
            auth['id'] as String,
            'snapshot',
          );
          final canShare = widget.canShare;
          if (canShare != null && !await canShare()) {
            throw StateError('Editor closed');
          }
          if (management != null &&
              await const LocalProfileStore().activeId() != _profileId) {
            throw StateError('Profile changed');
          }
          if (!_current(api)) return;
          final approved = await api.post('approve', {
            ...auth,
            'snapshot': snapshot,
          });
          final profileId = _profileId;
          if (management != null && profileId != null && _current(api)) {
            try {
              await const LocalPlaylistManagement().save(profileId, management);
            } on Exception {
              // The one-time editor can still save when secure storage is unavailable.
            }
          }
          if (approved['expiresAt'] case final String expiry) {
            expiresAt = DateTime.parse(expiry);
          }
        }
      }
    }
  }

  Future<int?> _saveSubmission(
    LocalSetupApi api,
    Map<String, Object?> auth,
    Map<String, Object?> frame,
  ) async {
    var saved = false;
    var retry = false;
    String? savedSourceId;
    final management = frame['managed'] == true ? _management : null;
    setState(() {
      _saving = true;
      if (isMobileDevice) _message = 'Loading your library…';
    });
    try {
      final id = auth['id'] as String;
      final data = await openLocalSetup(
        (frame['payload'] as Map).cast<String, Object?>(),
        _shared!,
        id,
        'submit',
      );
      if (!_current(api)) return null;
      final playlists = widget.playlists;
      if (playlists == null && data.containsKey('sourceRef')) {
        throw const FormatException('Unknown playlist');
      }
      final original = playlists?.sourceFor(data) ?? widget.existing;
      final source = localSetupSource(data, id: id, existing: original);
      if (management != null &&
          await const LocalProfileStore().activeId() != _profileId) {
        throw StateError('Profile changed');
      }
      if (!_current(api)) return null;
      final checkProvider =
          management != null &&
          widget.validateManagedEdits &&
          original != null &&
          !mapEquals(original.fields, source.fields);
      final valid =
          !checkProvider ||
          await LocalPlaylistManagement.providerHasContent(source);
      if (!_current(api)) return null;
      if (valid) saved = await widget.onSave(source);
      if (saved) savedSourceId = source.id;
      retry = !saved && frame['retryable'] == true;
    } catch (_) {
      // Neither provider details nor decryption errors are sent over the relay.
    }
    if (!_current(api)) return null;
    Map<String, String>? managedSnapshot;
    if (savedSourceId != null && management != null && widget.store != null) {
      try {
        const profiles = LocalProfileStore();
        final activeProfileId = await profiles.activeId();
        if (activeProfileId != null &&
            (_profileId == null || _profileId == activeProfileId)) {
          final roster = await widget.store!.list();
          if (await profiles.activeId() != activeProfileId || !_current(api)) {
            return null;
          }
          final scoped = await const LocalPlaylistManagement().addSource(
            activeProfileId,
            management,
            savedSourceId,
          );
          managedSnapshot = await scoped.snapshot(roster);
        }
      } catch (_) {
        // The local save succeeded even if the browser copy is unavailable.
      }
    }
    if (!_current(api)) return null;
    final receipt = await _acknowledge({
      ...auth,
      'ok': saved,
      'revision': frame['revision'],
      if (retry) 'retry': true,
      'managedSnapshot': ?managedSnapshot,
    });
    if (!_current(api)) return null;
    if (retry && receipt?['retrying'] == true) {
      setState(() {
        _saving = false;
        if (isMobileDevice) _message = 'Could not save the playlist';
      });
      return receipt!['revision'] as int;
    }
    if (receipt != null) _authorization = null;
    _cancel();
    setState(() {
      _saving = false;
      _message = saved ? 'Playlist received' : 'Could not save the playlist';
    });
    if (saved) {
      widget.onSaved?.call();
    } else {
      unawaited(_start());
    }
    return null;
  }

  static Future<Map<String, Object?>?> _acknowledge(
    Map<String, Object?> body,
  ) async {
    final api = LocalSetupApi(CloudConfig.url);
    try {
      return await api.post('ack', body);
    } on Exception {
      try {
        return await api.post('ack', body);
      } on Exception {
        // A lost acknowledgement must not cause another local write.
        return null;
      }
    } finally {
      api.close();
    }
  }

  Future<void> _openSetupLink(Uri link) async {
    try {
      if (await launchUrl(link, mode: LaunchMode.externalApplication)) return;
    } on Exception {
      // The visible address and QR still work if there is no browser.
    }
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(tr('Could not open the web page.'))));
  }

  @override
  Widget build(BuildContext context) {
    final link = _link;
    final code = _code;
    final connected = _message == 'Browser connected';
    final statusColor = connected ? AppColors.success : AppColors.textLo;
    final canOpenLink =
        isMobileDevice || defaultTargetPlatform == TargetPlatform.windows;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!widget.phoneLayout) ...[
          Text(
            tr(widget._isEdit ? 'Edit playlist in browser' : 'Add by phone'),
            style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 16),
        ],
        if (link != null && code != null) ...[
          LayoutBuilder(
            builder: (context, constraints) {
              final bar = PairingQrView(
                link: link.toString(),
                showCaption: false,
                maximumSide: constraints.maxWidth >= 374 ? 148 : 164,
                semanticsLabel: tr('QR code for playlist setup'),
              );
              final address = Text(
                '${link.authority}${link.path}',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                  decoration: canOpenLink ? TextDecoration.underline : null,
                ),
              );
              final instructions = Column(
                crossAxisAlignment: widget.phoneLayout
                    ? CrossAxisAlignment.center
                    : CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    tr(
                      widget.phoneLayout
                          ? 'Scan with another device or go to'
                          : 'Scan the QR code or go to',
                    ),
                    textAlign: widget.phoneLayout ? TextAlign.center : null,
                  ),
                  if (canOpenLink)
                    TextButton(
                      onPressed: () => _openSetupLink(link),
                      style: TextButton.styleFrom(padding: EdgeInsets.zero),
                      child: address,
                    )
                  else
                    address,
                  const SizedBox(height: 4),
                  Text(
                    '${code.substring(0, 4)} ${code.substring(4)}',
                    style: const TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Text(
                    tr('Code valid for 10 minutes'),
                    style: TextStyle(color: AppColors.textLo),
                  ),
                ],
              );
              if (widget.phoneLayout) {
                return SizedBox(
                  width: double.infinity,
                  child: Column(
                    children: [bar, const SizedBox(height: 16), instructions],
                  ),
                );
              }
              return constraints.maxWidth >= 374
                  ? Row(
                      children: [
                        bar,
                        const SizedBox(width: 14),
                        Expanded(child: instructions),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [bar, const SizedBox(height: 12), instructions],
                    );
            },
          ),
          const SizedBox(height: 12),
        ],
        if (_message case final String message)
          Semantics(
            liveRegion: true,
            child: Row(
              children: [
                if (isMobileDevice && _saving)
                  const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  Icon(
                    connected
                        ? Icons.check_circle_outline
                        : Icons.circle_outlined,
                    color: statusColor,
                    size: 16,
                  ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    tr(message),
                    style: TextStyle(color: statusColor),
                  ),
                ),
              ],
            ),
          ),
        if (!_saving && _api == null && CloudConfig.supportsLocalSetup) ...[
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: _start,
            child: Text(tr('Show connection code')),
          ),
        ],
      ],
    );
  }
}

class LocalSetupCard extends StatelessWidget {
  const LocalSetupCard({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(20),
    decoration: BoxDecoration(
      color: AppAppearance.raised,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: AppColors.textLo.withValues(alpha: .28)),
    ),
    child: child,
  );
}
