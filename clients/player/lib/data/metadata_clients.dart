import 'mdblist_client.dart';
import 'metadata_config.dart';
import 'metadata_provider.dart';
import 'tvdb_client.dart';
import 'tvmaze_client.dart';
import 'wikimedia_client.dart';

/// TVmaze and Wikimedia are available on every account tier without credentials.
List<MetadataProvider> buildMetadataProviders(
  MetadataConfig config, {
  String language = 'eng',
}) {
  return [
    if (config.hasTvdb)
      TvdbClient(
        apiKey: config.tvdbApiKey,
        pin: config.tvdbPin,
        language: language,
      ),
    TvmazeClient(),
    WikimediaClient(language: language == 'pol' ? 'pl' : language),
    if (config.hasMdblist) MdblistClient(apiKey: config.mdblistApiKey),
  ];
}
