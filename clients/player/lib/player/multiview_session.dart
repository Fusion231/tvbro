import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../data/diagnostics_log.dart';
import '../sources/source.dart';

typedef MultiViewSavedPane = ({
  ContentKind kind,
  String id,
  int aspect,
  Duration? resumeFrom,
});

class MultiViewSavedSession {
  const MultiViewSavedSession({
    required this.panes,
    required this.equalLayout,
    required this.audioSlot,
  });

  final List<MultiViewSavedPane?> panes;
  final bool equalLayout;
  final int? audioSlot;

  static MultiViewSavedPane? _readPane(Object? raw) {
    if (raw is! Map ||
        raw['id'] is! String ||
        (raw['id'] as String).isEmpty ||
        (raw['id'] as String).contains('://')) {
      return null;
    }
    final kind = switch (raw['kind']) {
      'live' => ContentKind.live,
      'movie' => ContentKind.movie,
      'episode' => ContentKind.episode,
      _ => null,
    };
    if (kind == null) return null;
    final aspect = raw['aspect'];
    final position = raw['positionMs'];
    return (
      kind: kind,
      id: raw['id'] as String,
      aspect: aspect is int && aspect >= 0 && aspect <= 2 ? aspect : 0,
      resumeFrom: kind != ContentKind.live && position is int && position > 0
          ? Duration(milliseconds: position)
          : null,
    );
  }
}

/// A device-local session. The source catalog owns all provider locators.
class MultiViewSessionStore {
  MultiViewSessionStore(String? profileId, String sourceId)
    : _key =
          'multiview_v1_${base64Url.encode(utf8.encode(jsonEncode([profileId, sourceId])))}';

  static const _storage = FlutterSecureStorage();
  final String _key;

  Future<({MultiViewSavedSession? session, bool autoRestore})> read() async {
    try {
      final raw = await _storage.read(key: _key);
      final decoded = raw == null ? null : jsonDecode(raw);
      if (decoded is Map && decoded['panes'] is List) {
        final rows = decoded['panes'] as List;
        final panes = List.generate(
          2,
          (slot) => slot < rows.length
              ? MultiViewSavedSession._readPane(rows[slot])
              : null,
        );
        final audioSlot = decoded['audioSlot'];
        return (
          session: panes.any((pane) => pane != null)
              ? MultiViewSavedSession(
                  panes: panes,
                  equalLayout: decoded['equalLayout'] != false,
                  audioSlot:
                      audioSlot is int && (audioSlot == 0 || audioSlot == 1)
                      ? audioSlot
                      : null,
                )
              : null,
          autoRestore: decoded['autoRestore'] == true,
        );
      }
    } catch (_) {
      DiagnosticsLog.instance.add(
        'multiview',
        'Could not read the last session',
      );
    }
    return (session: null, autoRestore: false);
  }

  Future<bool> write(
    MultiViewSavedSession session, {
    required bool autoRestore,
  }) async {
    try {
      await _storage.write(
        key: _key,
        value: jsonEncode({
          'autoRestore': autoRestore,
          'equalLayout': session.equalLayout,
          'audioSlot': session.audioSlot,
          'panes': [
            for (final pane in session.panes)
              if (pane != null && !pane.id.contains('://'))
                {
                  'kind': pane.kind.name,
                  'id': pane.id,
                  'aspect': pane.aspect,
                  'positionMs': pane.resumeFrom?.inMilliseconds,
                }
              else
                null,
          ],
        }),
      );
      return true;
    } catch (_) {
      DiagnosticsLog.instance.add(
        'multiview',
        'Could not save the last session',
      );
      return false;
    }
  }
}
