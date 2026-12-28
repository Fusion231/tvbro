import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/media_info.dart';
import 'package:iptvs/data/metadata_clients.dart';
import 'package:iptvs/data/metadata_config.dart';
import 'package:iptvs/data/tvmaze_client.dart';
import 'package:iptvs/data/provider_request_gate.dart';
import 'package:iptvs/sources/source.dart';

import 'support/metadata_http.dart';

const series = MediaItem(
  id: 'iptv-1',
  title: 'PL | Test Show [HD]',
  kind: ContentKind.series,
  year: '2024',
);
const show = {
  'id': 42,
  'name': 'Test Show',
  'premiered': '2024-01-02',
  'summary': '<p>A <b>rich</b> synopsis &amp; &#243; &#x142;.</p>',
  'image': {'medium': 'https://images.test/show.jpg'},
  'averageRuntime': 45,
  'genres': ['Drama'],
  'rating': {'average': 8.2},
  '_embedded': {
    'cast': [
      {
        'person': {
          'name': 'Actor',
          'image': {'medium': 'https://images.test/actor.jpg'},
        },
        'character': {'name': 'Lead'},
      },
    ],
  },
};

void main() {
  test('Polish language tags do not become part of the series title', () async {
    final http = MetadataHttp((_) => const MetadataReply([]));
    final client = TvmazeClient(http: http, requestInterval: Duration.zero);
    addTearDown(client.close);
    await client.search(series.copyWith(title: 'PL - Test Show [Lektor PL] Dubbing PL'));
    expect(http.urls.single.queryParameters['q'], 'Test Show');
  });

  test('preview skips credits and details reuse its TVmaze ID', () async {
    final http = MetadataHttp((uri) => switch (uri.path) {
      '/search/shows' => const MetadataReply([{'show': show}]),
      '/shows/42' => const MetadataReply(show),
      _ => throw StateError('Unexpected URL: $uri'),
    });
    final client = TvmazeClient(http: http, requestInterval: Duration.zero);
    addTearDown(client.close);
    final preview = await client.searchPreview(series);
    expect(http.urls.single.path, '/search/shows');
    expect(preview?.rating, 8.2);
    expect(preview?.payload, isNot(contains('credits')));
    final details = await client.search(series.copyWith(extra: {
      'metadata': {'tvmaze': preview!.payload},
    }));
    expect(http.urls.map((uri) => uri.path), ['/search/shows', '/shows/42']);
    expect(details?.payload['credits']['cast'].single['name'], 'Actor');
    expect(details?.payload['images_checked'], isTrue);
  });

  test('a linked ID loads only secure show artwork in the cast request', () async {
    Map image(String type, String url, {bool main = false}) => {
      'type': type,
      'main': main,
      'resolutions': {'original': {'url': url}},
    };
    final http = MetadataHttp((uri) => MetadataReply({
      ...show,
      'image': null,
      '_embedded': {
        'cast': [],
        'images': [
          image('poster', 'https://images.test/poster.jpg'),
          image('background', 'https://images.test/secondary.jpg'),
          image('background', 'https://images.test/main.jpg', main: true),
          image('typography', 'http://images.test/unsafe.png', main: true),
          image('typography', 'https://images.test/logo.png'),
        ],
      },
    }));
    final client = TvmazeClient(http: http, requestInterval: Duration.zero);
    addTearDown(client.close);
    final metadata = await client.search(series.copyWith(extra: {'tvmaze_id': '42'}));
    expect(http.urls.single.path, '/shows/42');
    expect(metadata?.poster, 'https://images.test/poster.jpg');
    expect(metadata?.backdrop, 'https://images.test/main.jpg');
    expect(metadata?.payload['logo_url'], 'https://images.test/logo.png');
    expect(metadata?.payload['images_checked'], isTrue);
  });

  test('never searches a provider URL or credentials as a title', () async {
    final http = MetadataHttp((_) => const MetadataReply([]));
    final client = TvmazeClient(http: http, requestInterval: Duration.zero);
    addTearDown(client.close);
    for (final title in ['https://host.tv/u/p/42', 'Show?token=secret']) {
      expect(await client.search(series.copyWith(title: title)), isNull);
    }
    expect(http.urls, isEmpty);
  });

  test('episode details retain the air date and crew if guest cast fails', () async {
    final http = MetadataHttp((uri) => switch (uri.path) {
      '/shows/42/episodebynumber' => const MetadataReply({
        'id': 44, 'season': 1, 'number': 2, 'airdate': '2025-02-14',
      }),
      '/episodes/44/guestcast' => const MetadataReply({}, status: 503),
      '/episodes/44/guestcrew' => const MetadataReply([
        {'type': 'Writer', 'person': {'name': 'Writer Name'}},
      ]),
      _ => throw StateError('Unexpected URL: $uri'),
    });
    final client = TvmazeClient(http: http, requestInterval: Duration.zero);
    addTearDown(client.close);
    final metadata = await client.episodeDetails('42', 1, 2);
    expect(http.urls.first.queryParameters, {'season': '1', 'number': '2'});
    expect(metadata?.payload['airdate'], '2025-02-14');
    expect(metadata?.payload.containsKey('guest_cast'), isFalse);
    expect(metadata?.payload['episode_crew'], [{'name': 'Writer Name', 'job': 'Writer'}]);
  });

  test(
    'every user gets public series and movie metadata without credentials',
    () {
      final providers = buildMetadataProviders(const MetadataConfig());
      addTearDown(() {
        for (final provider in providers) {
          provider.close();
        }
      });
      expect(providers.map((p) => p.provider), ['tvmaze', 'wikimedia']);
      expect(providers.map((p) => p.authMode), ['public', 'public']);
    },
  );

  test(
    'a legacy TMDB key cannot activate TMDB alongside the other providers',
    () {
      final providers = buildMetadataProviders(
        const MetadataConfig(
          provider: 'tvdb',
          tvdbApiKey: 'tvdb-key',
          tmdbApiKey: 'tmdb-key',
          mdblistApiKey: 'ratings-key',
        ),
      );
      addTearDown(() {
        for (final provider in providers) {
          provider.close();
        }
      });
      expect(providers.map((p) => p.provider), [
        'tvdb',
        'tvmaze',
        'wikimedia',
        'mdblist',
      ]);
    },
  );

  test(
    'keyless lookup maps plain text, cast, runtime and attribution',
    () async {
      final http = MetadataHttp(
        (uri) => uri.path == '/search/shows'
            ? const MetadataReply([
                {'show': show},
              ])
            : const MetadataReply(show),
      );
      final client = TvmazeClient(http: http, requestInterval: Duration.zero);
      addTearDown(client.close);
      final metadata = await client.search(series);
      expect(http.urls.first.queryParameters, {'q': 'Test Show'});
      expect(http.urls.last.queryParametersAll, {
        'embed[]': ['cast', 'images'],
      });
      expect(
        http.headers.every(
          (h) => h.value(HttpHeaders.authorizationHeader) == null,
        ),
        isTrue,
      );
      expect(metadata?.overview, 'A rich synopsis & ó ł.');
      expect(
        metadata?.payload['license_url'],
        'https://creativecommons.org/licenses/by-sa/4.0/',
      );
      expect(
        metadata?.payload['attribution_url'],
        'https://www.tvmaze.com/shows/42',
      );
      final info = MediaInfo.fromItem(
        series.copyWith(
          extra: {
            'metadata': {'tvmaze': metadata!.payload},
          },
        ),
      );
      expect(info.cast.single.name, 'Actor');
      expect(info.cast.single.role, 'Lead');
      expect(info.durationSeconds, 2700);
      expect(info.genres, ['Drama']);
    },
  );

  test('movies and unrelated search matches are not enriched', () async {
    final http = MetadataHttp(
      (_) => const MetadataReply([
        {
          'show': {
            'id': 9,
            'name': 'Unrelated show',
            'premiered': '2024-01-02',
          },
        },
      ]),
    );
    final client = TvmazeClient(http: http, requestInterval: Duration.zero);
    addTearDown(client.close);
    expect(
      await client.search(
        const MediaItem(id: 'movie', title: 'Movie', kind: ContentKind.movie),
      ),
      isNull,
    );
    expect(http.urls, isEmpty);
    expect(await client.search(series), isNull);
    expect(http.urls, hasLength(1));
  });

  test('TVmaze never uses an unrelated provider ID as its own', () async {
    final http = MetadataHttp((_) => const MetadataReply([]));
    final client = TvmazeClient(http: http, requestInterval: Duration.zero);
    addTearDown(client.close);
    await client.search(series.copyWith(providerId: '98765'));
    expect(http.urls.single.path, '/search/shows');
  });

  test('optional details failure retains the matched synopsis', () async {
    final http = MetadataHttp(
      (uri) => uri.path == '/search/shows'
          ? const MetadataReply([
              {'show': show},
            ])
          : const MetadataReply({}, status: 503),
    );
    final client = TvmazeClient(http: http, requestInterval: Duration.zero);
    addTearDown(client.close);
    expect((await client.search(series))?.overview, 'A rich synopsis & ó ł.');
  });

  test(
    'Retry-After pauses matching across clients without sending another request',
    () async {
      var calls = 0;
      var now = DateTime.utc(2026, 12, 2);
      final gate = ProviderRequestGate(
        minimumStartGap: Duration.zero,
        now: () => now,
      );
      final http = MetadataHttp(
        (_) => ++calls == 1
            ? const MetadataReply({}, status: 429, headers: {'retry-after': '600'})
            : const MetadataReply([]),
      );
      final client = TvmazeClient(
        http: http,
        requestInterval: Duration.zero,
        requestGate: gate,
      );
      final other = TvmazeClient(http: http, requestGate: gate);
      addTearDown(client.close);
      addTearDown(other.close);
      final blocked = throwsA(isA<ProviderRequestBlocked>());
      await expectLater(client.search(series), blocked);
      now = now.add(const Duration(seconds: 599));
      await expectLater(other.search(series), blocked);
      expect(calls, 1);
      now = now.add(const Duration(seconds: 1));
      expect(await other.search(series), isNull);
      expect(calls, 2);
    },
  );

  test('concurrent lookups are paced and closing cancels queued work', () {
    fakeAsync((time) {
      final http = MetadataHttp((_) => const MetadataReply([]));
      final client = TvmazeClient(
        http: http,
        requestGate: ProviderRequestGate(minimumStartGap: Duration.zero),
      );
      client.search(series);
      client.search(series);
      Object? failure;
      client.search(series).catchError((Object error) {
        failure = error;
        return null;
      });
      time.flushMicrotasks();
      expect(http.urls, hasLength(1));
      time.elapse(const Duration(milliseconds: 550));
      expect(http.urls, hasLength(2));
      client.close();
      time.elapse(const Duration(milliseconds: 550));
      expect(http.urls, hasLength(2));
      expect(failure, isA<StateError>());
    });
  });
}
