import 'package:iptvs/data/supporter_access.dart';

class DownloadAccess extends SupporterAccess {
  DownloadAccess({this.active = true}) : super(configured: true);

  bool active;

  @override
  Future<bool> allows(SupporterFeature feature) async =>
      active &&
      (feature == SupporterFeature.vodDownloads ||
          feature == SupporterFeature.vodResume);

  @override
  Future<bool> refresh(SupporterFeature feature) => allows(feature);
}
