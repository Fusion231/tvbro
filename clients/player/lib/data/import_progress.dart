import 'dart:async';

enum ImportProgressStage { waiting, downloading, processing, saving }

final _importProgressKey = Object();

bool get isTrackingImportProgress => Zone.current[_importProgressKey] != null;

/// Reports work within this import and ignores work that outlives it.
Future<T> trackImportProgress<T>(
  Future<T> Function() run,
  void Function(ImportProgressStage) onStage, {
  void Function(int)? onPlaylistEntries,
}) async {
  void Function(ImportProgressStage)? listener = onStage;
  ImportProgressStage? last;
  try {
    return await runZoned(
      run,
      zoneValues: {
        _importProgressKey: (ImportProgressStage stage, int? playlistEntries) {
          if (listener == null) return;
          if (stage != last) {
            last = stage;
            listener?.call(stage);
          }
          if (playlistEntries != null) onPlaylistEntries?.call(playlistEntries);
        },
      },
    );
  } finally {
    listener = null;
  }
}

void reportImportProgress(ImportProgressStage stage, {int? playlistEntries}) {
  final listener =
      Zone.current[_importProgressKey]
          as void Function(ImportProgressStage, int?)?;
  listener?.call(stage, playlistEntries);
}
