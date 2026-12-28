import 'package:iptvs/data/supporter_access.dart';

class FavoritesAccess extends SupporterAccess {
  @override
  Future<bool> allows(SupporterFeature feature) async =>
      feature == SupporterFeature.favorites;
}
