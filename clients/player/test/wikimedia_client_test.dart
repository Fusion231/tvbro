import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/wikimedia_client.dart';
import 'package:iptvs/sources/source.dart';

import 'support/metadata_http.dart';

const _movie = MediaItem(
  id: 'iptv-item',
  title: 'PL 4K - Wąwóz (2025)',
  kind: ContentKind.movie,
);

Map<String, Object> _claim(Object value) => {
  'mainsnak': {
    'datavalue': {'value': value},
  },
};

Map<String, Object> _film(String id, String year, {String type = 'Q11424'}) => {
  'id': id,
  'labels': {
    'pl': {'value': 'Wąwóz'},
  },
  'claims': {
    'P31': [
      _claim({'id': type}),
    ],
    'P577': [
      _claim({'time': '+$year-02-14T00:00:00Z', 'precision': 11}),
    ],
    'P345': [_claim('tt13654226')],
    'P3383': [_claim('Fixture poster.jpg')],
    'P2047': [
      _claim({
        'amount': '+127',
        'unit': 'http://www.wikidata.org/entity/Q7727',
      }),
    ],
    'P161': [
      _claim({'id': 'Q88'}),
    ],
  },
  'sitelinks': {
    'enwiki': {'title': 'The Gorge (film)'},
  },
};

MetadataReply _article() => const MetadataReply({
  'query': {
    'pages': [
      {'title': 'The Gorge (film)', 'extract': 'A reusable synopsis.'},
    ],
  },
});

MetadataReply _poster(String license, {String restrictions = ''}) =>
    MetadataReply({
      'query': {
        'pages': [
          {
            'title': 'File:Fixture poster.jpg',
            'imageinfo': [
              {
                'thumburl': 'https://thumb.wikimedia.org/poster.jpg',
                'extmetadata': {
                  'License': {'value': license},
                  'LicenseShortName': {'value': 'CC BY-SA 4.0'},
                  'LicenseUrl': {
                    'value': 'https://creativecommons.org/licenses/by-sa/4.0/',
                  },
                  'Artist': {'value': 'Poster artist'},
                  'Restrictions': {'value': restrictions},
                },
              },
            ],
          },
        ],
      },
    });

Map<String, Object> _score(String score, String source, String date) => {
  ..._claim(score),
  'qualifiers': {
    'P447': [
      {'datavalue': {'value': {'id': source}}},
    ],
    'P585': [
      {'datavalue': {'value': {'time': '+${date}T00:00:00Z', 'precision': 11}}},
    ],
  },
};

void main() {
  test('bulk previews match by external ID, not response order, and share extracts', () async {
    final http = MetadataHttp((uri) {
      if (uri.host == 'en.wikipedia.org') {
        return const MetadataReply({'query': {'pages': [
          {'title': 'Second', 'extract': 'Plot B'},
          {'title': 'First', 'extract': 'Plot A'},
        ]}});
      }
      if (uri.queryParameters['action'] == 'query') {
        return const MetadataReply({'query': {'search': [{'title':'Q2'}, {'title':'Q1'}]}});
      }
      Map film(String id, String imdb, String title) {
        final row = _film(id, '2025');
        (row['claims'] as Map)['P345'] = [_claim(imdb)];
        row['sitelinks'] = {'enwiki': {'title': title}};
        return row;
      }
      return MetadataReply({'entities': {
        'Q2': film('Q2', 'tt2222222', 'Second'),
        'Q1': film('Q1', 'tt1111111', 'First'),
      }});
    });
    final client = WikimediaClient(http: http, requestInterval: Duration.zero);
    addTearDown(client.close);
    final items = [
      for (final id in ['tt1111111', 'tt2222222'])
        MediaItem(id: id, title: 'Film', kind: ContentKind.movie, providerId: id),
    ];
    final rows = await client.previewBatch(items);
    expect(rows['tt1111111']?.overview, 'Plot A');
    expect(rows['tt2222222']?.overview, 'Plot B');
    expect(http.urls, hasLength(3));
    expect(http.urls.first.queryParameters['srsearch'], 'haswbstatement:P345=tt1111111|P345=tt2222222');
    expect(http.urls[1].queryParameters['ids'], 'Q2|Q1');
    expect(http.urls.last.queryParameters['titles']!.split('|'), unorderedEquals(['First','Second']));
    expect(http.urls.last.queryParameters['exlimit'], '2');
  });

  test('movie synopsis arrives before artwork and credits', () async {
    final events = <String>[];
    final http = MetadataHttp((uri) {
      if (uri.host == 'en.wikipedia.org') return _article();
      if (uri.host == 'commons.wikimedia.org') {
        events.add('poster');
        return _poster('cc-by-sa-4.0');
      }
      if (uri.queryParameters['action'] == 'wbsearchentities') {
        return const MetadataReply({'search': [{'id': 'Q1'}]});
      }
      return MetadataReply({'entities': {'Q1': _film('Q1', '2025')}});
    });
    final client = WikimediaClient(http: http, requestInterval: Duration.zero);
    addTearDown(client.close);
    final result = await client.search(_movie, onSynopsis: (synopsis) {
      expect(synopsis.payload['wikipedia_url'], startsWith('https://en.wikipedia.org/wiki/'));
      events.add(synopsis.overview!);
    });
    expect(events, ['A reusable synopsis.', 'poster']);
    expect(result?.overview, events.first);
    expect(result?.payload['film_credits_checked'], isTrue);
  });

  test('Polish release tags are removed and transient errors retry once', () async {
    var attempts = 0;
    final http = MetadataHttp((uri) {
      if (uri.queryParameters['action'] == 'wbsearchentities') {
        if (++attempts == 1) return const MetadataReply({'error': {'code': 'readonly'}});
        return const MetadataReply({'search': [{'id': 'Q1'}]});
      }
      if (uri.host == 'en.wikipedia.org') return _article();
      return MetadataReply({'entities': {'Q1': _film('Q1', '2025')}});
    });
    final client = WikimediaClient(language: 'pl', http: http, requestInterval: Duration.zero);
    addTearDown(client.close);
    final result = await client.searchPreview(
      _movie.copyWith(title: 'PL - Wąwóz (2025) Polski'),
    );
    expect(http.urls.first.queryParameters['search'], 'Wąwóz');
    expect(attempts, 2);
    expect(result?.overview, 'A reusable synopsis.');
  });

  test('a busy Wikidata search is retried once even if still overloaded', () async {
    final http = MetadataHttp((_) => const MetadataReply({
      'error': {'code': 'cirrussearch-too-busy-error'},
    }));
    final client = WikimediaClient(http: http, requestInterval: Duration.zero);
    addTearDown(client.close);
    await expectLater(client.searchPreview(_movie), throwsStateError);
    expect(http.urls, hasLength(2));
  });

  test('permanent Wikimedia errors are not retried', () async {
    final http = MetadataHttp((_) => const MetadataReply({'error': {'code': 'badvalue'}}));
    final client = WikimediaClient(http: http, requestInterval: Duration.zero);
    addTearDown(client.close);
    await expectLater(client.searchPreview(_movie), throwsStateError);
    expect(http.urls, hasLength(1));
  });

  test('movie preview loads licensed art and dated ratings without credits', () async {
    final film = _film('Q1', '2025');
    final claims = film['claims'] as Map;
    claims['P444'] = [
      _score('8.3/10', 'Q37312', '2025-01-21'),
      _score('8.1/10', 'Q37312', '2025-01-11'),
      _score('9.9/10', 'Q999', '2025-03-01'),
      _score('99/10', 'Q37312', '2025-04-25'),
      {..._score('1/10', 'Q37312', '2025-05-01'), 'rank': 'deprecated'},
    ];
    claims['P136'] = [_claim({'id': 'Q11'})];
    final http = MetadataHttp((uri) {
      if (uri.host == 'en.wikipedia.org') return _article();
      if (uri.host == 'commons.wikimedia.org') return _poster('cc-by-sa-4.0');
      if (uri.queryParameters['action'] == 'wbsearchentities') {
        return const MetadataReply({'search': [{'id': 'Q1'}]});
      }
      if (uri.queryParameters['ids'] == 'Q1') {
        return MetadataReply({'entities': {'Q1': film}});
      }
      return const MetadataReply({'entities': {
        'Q11': {'labels': {'en': {'value': 'Drama'}}},
      }});
    });
    final client = WikimediaClient(http: http, requestInterval: Duration.zero);
    addTearDown(client.close);
    final preview = await client.searchPreview(_movie);
    expect(preview?.rating, 8.3);
    expect(preview?.payload['rating_source'], 'IMDb');
    expect(preview?.payload['rating_date'], '2025-01-21');
    expect(preview?.poster, 'https://thumb.wikimedia.org/poster.jpg');
    expect(preview?.overview, 'A reusable synopsis.');
    expect(preview?.year, '2025');
    expect(preview?.payload['runtime'], 127);
    expect(preview?.payload['genres'], ['Drama']);
    expect(preview?.payload['film_credits_checked'], isNull);
    expect(http.urls.any((uri) => uri.toString().contains('Q88')), isFalse);
    final details = await client.search(_movie, cachedPreview: preview);
    expect(details?.rating, 8.3);
    expect(details?.overview, preview?.overview);
    expect(details?.poster, preview?.poster);
    expect(details?.payload['commons_artist'], preview?.payload['commons_artist']);
    expect(http.urls.where((uri) => uri.host == 'en.wikipedia.org'), hasLength(1));
    expect(http.urls.where((uri) => uri.host == 'commons.wikimedia.org'), hasLength(1));
    expect(details?.payload['film_credits_checked'], isTrue);
    expect(http.urls.where((uri) => uri.queryParameters['ids'] == 'Q1'), hasLength(1));
  });

  test('localized preview verifies a linked series despite an English title', () async {
    const item = MediaItem(
      id: 's', kind: ContentKind.series, title: 'English title',
      description: 'English synopsis',
      extra: {'metadata': {'tvmaze': {'id': 42, 'overview': 'English synopsis'}}},
    );
    final http = MetadataHttp((uri) {
      if (uri.host == 'pl.wikipedia.org') {
        return const MetadataReply({
          'query': {'pages': [{'title': 'Serial', 'extract': 'Polski opis.'}]},
        });
      }
      if (uri.queryParameters['srsearch'] == 'haswbstatement:P8600=42') {
        return const MetadataReply({'query': {'search': [{'title': 'Q1'}]}});
      }
      if (uri.queryParameters['ids'] != 'Q1') return const MetadataReply({});
      return MetadataReply({'entities': {'Q1': {
        'claims': {
          'P31': [_claim({'id': 'Q5398426'})],
          'P8600': [_claim('42')],
          'P444': [_score('75/100', 'Q150248', '2025-06-02')],
        },
        'sitelinks': {'plwiki': {'title': 'Serial'}},
      }}});
    });
    final client = WikimediaClient(language: 'pl', http: http, requestInterval: Duration.zero);
    addTearDown(client.close);
    final preview = await client.searchPreview(item);
    expect(preview?.overview, 'Polski opis.');
    expect(preview?.rating, 7.5);
    expect(http.urls, hasLength(3));
  });

  test('series lookup reuses the matched work for localized previews', () async {
    const item = MediaItem(id: '1', title: 'Plotkara', kind: ContentKind.series);
    final http = MetadataHttp((uri) {
      if (uri.host == 'pl.wikipedia.org') {
        return const MetadataReply({
          'query': {'pages': [{'title': 'Plotkara', 'extract': 'Polski opis.'}]},
        });
      }
      if (uri.queryParameters['action'] == 'wbsearchentities') {
        return const MetadataReply({'search': [{'id': 'Q1'}]});
      }
      return MetadataReply({'entities': {'Q1': {
        'labels': {'pl': {'value': 'Plotkara'}},
        'claims': {
          'P31': [_claim({'id': 'Q5398426'})],
          'P8600': [_claim('42')],
          'P444': [_score('75/100', 'Q150248', '2025-06-02')],
        },
        'sitelinks': {'plwiki': {'title': 'Plotkara'}},
      }}});
    });
    final client = WikimediaClient(language: 'pl', http: http, requestInterval: Duration.zero);
    addTearDown(client.close);
    expect(await client.tvmazeId(_movie), isNull);
    expect(await client.tvmazeId(item), '42');
    final preview = await client.searchPreview(item.copyWith(
      title: 'Gossip Girl',
      year: '2007',
      extra: {'metadata': {'tvmaze': {'id': 42}}},
    ));
    expect(preview?.overview, 'Polski opis.');
    expect(preview?.rating, 7.5);
    expect(preview?.payload['rating_source'], 'Metacritic');
    expect(preview?.payload['tvmaze_id'], '42');
    expect(http.urls, hasLength(3));
  });

  test('does not send credentials embedded in movie titles', () async {
    final http = MetadataHttp((_) => const MetadataReply({}));
    final client = WikimediaClient(http: http, requestInterval: Duration.zero);
    addTearDown(client.close);
    await client.searchPreview(_movie.copyWith(title: 'Film (2024)?token=secret'));
    expect(http.urls, isEmpty);
  });

  test('matches a Polish series title and retrieves its Polish synopsis', () async {
    final show = {
      'claims': {
        'P31': [_claim({'id': 'Q5398426'})],
      },
      'labels': {'pl': {'value': 'Plotkara'}, 'en': {'value': 'Gossip Girl'}},
      'sitelinks': {
        'plwiki': {'title': 'Plotkara (serial telewizyjny 2007)'},
        'enwiki': {'title': 'Gossip Girl'},
      },
    };
    final http = MetadataHttp((uri) {
      if (uri.host == 'pl.wikipedia.org') {
        return const MetadataReply({
          'query': {'pages': [{'title': 'Plotkara (serial telewizyjny 2007)', 'extract': 'Polski opis serialu.'}]},
        });
      }
      if (uri.queryParameters['action'] == 'wbsearchentities') {
        return const MetadataReply({'search': [{'id': 'Q199853'}]});
      }
      return MetadataReply({'entities': {'Q199853': show}});
    });
    final client = WikimediaClient(language: 'pl', http: http, requestInterval: Duration.zero);
    addTearDown(client.close);
    final metadata = await client.search(const MediaItem(
      id: 'm3u-series',
      title: 'PL - Plotkara',
      kind: ContentKind.series,
    ));
    expect(metadata?.overview, 'Polski opis serialu.');
    expect(metadata?.payload['wikipedia_url'], contains('https://pl.wikipedia.org/'));
  });

  test('returns film writers, producers and wins without nominations', () async {
    final film = _film('Q1', '2025');
    final claims = film['claims'] as Map;
    claims['P58'] = [_claim({'id': 'Q11'})];
    claims['P162'] = [_claim({'id': 'Q12'})];
    claims['P166'] = [_claim({'id': 'Q13'})];
    claims['P1411'] = [_claim({'id': 'Q14'})];
    final http = MetadataHttp((uri) {
      if (uri.host == 'en.wikipedia.org') return _article();
      if (uri.host == 'commons.wikimedia.org') return _poster('cc-by-sa-4.0');
      final query = uri.queryParameters;
      if (query['action'] == 'wbsearchentities') {
        return const MetadataReply({'search': [{'id': 'Q1'}]});
      }
      if (query['ids'] == 'Q1') return MetadataReply({'entities': {'Q1': film}});
      return const MetadataReply({'entities': {
        'Q11': {'labels': {'pl': {'value': 'Scenarzystka'}}},
        'Q12': {'labels': {'pl': {'value': 'Producent'}}},
        'Q13': {'labels': {'pl': {'value': 'Złoty Lew'}}},
        'Q14': {'labels': {'pl': {'value': 'Oscar'}}},
      }});
    });
    final client = WikimediaClient(language: 'pl', http: http, requestInterval: Duration.zero);
    addTearDown(client.close);
    final metadata = await client.search(_movie);
    expect(metadata?.payload['writers'], ['Scenarzystka']);
    expect(metadata?.payload['producers'], ['Producent']);
    expect(metadata?.payload['awards_won'], ['Złoty Lew']);
  });

  test(
    'looks up a cleaned title and rejects an unrelated entity and remake',
    () async {
      final http = MetadataHttp((uri) {
        if (uri.host == 'en.wikipedia.org') return _article();
        if (uri.host == 'commons.wikimedia.org') return _poster('cc-by-sa-4.0');
        if (uri.queryParameters['action'] == 'wbsearchentities') {
          expect(uri.queryParameters['search'], 'Wąwóz');
          return const MetadataReply({
            'search': [
              {'id': 'Q1'},
              {'id': 'Q2'},
              {'id': 'Q3'},
            ],
          });
        }
        if (uri.queryParameters['ids'] == 'Q88') {
          return const MetadataReply({
            'entities': {
              'Q88': {
                'labels': {
                  'en': {'value': 'Actor Name'},
                },
              },
            },
          });
        }
        return MetadataReply({
          'entities': {
            'Q1': _film('Q1', '2025', type: 'Q5'),
            'Q2': _film('Q2', '1980'),
            'Q3': _film('Q3', '2025'),
          },
        });
      });
      final client = WikimediaClient(
        language: 'pl',
        http: http,
        requestInterval: Duration.zero,
      );
      addTearDown(client.close);
      final info = await client.search(_movie);
      expect(info?.providerKey, 'Q3');
      expect(info?.overview, 'A reusable synopsis.');
      expect(info?.year, '2025');
      expect(info?.poster, 'https://thumb.wikimedia.org/poster.jpg');
      expect(info?.payload['runtime'], 127);
      expect(info?.payload['cast'], ['Actor Name']);
      expect(
        info?.payload['wikipedia_url'],
        'https://en.wikipedia.org/wiki/The_Gorge_(film)',
      );
      expect(info?.payload['commons_artist'], 'Poster artist');
      expect(client.matchesCache(_movie, info!), isTrue);
      expect(
        client.matchesCache(
          _movie.copyWith(title: 'A different film (2025)'),
          info,
        ),
        isFalse,
      );
      expect(client.matchesCache(_movie.copyWith(year: '2026'), info), isFalse);
      expect(
        http.headers.every(
          (header) => header.value(HttpHeaders.authorizationHeader) == null,
        ),
        isTrue,
      );
      expect(
        http.headers.first.value(HttpHeaders.userAgentHeader),
        contains('tvbro.online'),
      );
    },
  );

  test(
    'matches the IMDb ID from IPTV details without sending provider secrets',
    () async {
      final http = MetadataHttp((uri) {
        if (uri.host == 'en.wikipedia.org') return _article();
        if (uri.queryParameters['list'] == 'search') {
          expect(
            uri.queryParameters['srsearch'],
            'haswbstatement:P345=tt13654226',
          );
          return const MetadataReply({
            'query': {
              'search': [
                {'title': 'Q3'},
              ],
            },
          });
        }
        final film = _film('Q3', '2025');
        film['labels'] = {
          'en': {'value': 'The Gorge'},
        };
        expect(uri.queryParameters['ids'], 'Q3');
        return MetadataReply({
          'entities': {'Q3': film},
        });
      });
      final client = WikimediaClient(
        language: 'pl',
        http: http,
        requestInterval: Duration.zero,
      );
      addTearDown(client.close);
      final info = await client.search(
        _movie.copyWith(
          poster: 'https://iptv.example/poster.jpg',
          extra: {
            'cast': [
              {
                'name': 'Provider Actor',
                'photo_url': 'https://iptv.example/actor.jpg',
              },
            ],
            'details': {
              'info': {'imdb_id': 'tt13654226', 'password': 'fixture-secret'},
            },
          },
        ),
      );
      expect(info?.overview, 'A reusable synopsis.');
      expect(info?.poster, isNull);
      expect(info?.payload['cast'], isNull);
      expect(http.urls, hasLength(3));
      expect(
        http.urls.any((uri) => uri.toString().contains('fixture-secret')),
        isFalse,
      );
    },
  );

  test('leaves ambiguous titles unmatched', () async {
    final http = MetadataHttp(
      (uri) => uri.queryParameters['action'] == 'wbsearchentities'
          ? const MetadataReply({
              'search': [
                {'id': 'Q1'},
                {'id': 'Q2'},
              ],
            })
          : MetadataReply({
              'entities': {
                'Q1': _film('Q1', '2025'),
                'Q2': _film('Q2', '2025'),
              },
            }),
    );
    final client = WikimediaClient(http: http, requestInterval: Duration.zero);
    addTearDown(client.close);
    expect(await client.search(_movie), isNull);
    expect(http.urls, hasLength(2));
  });

  test('requires a year when IPTV provides only a title', () async {
    final http = MetadataHttp(
      (_) => throw StateError('Unexpected network call'),
    );
    final client = WikimediaClient(http: http);
    addTearDown(client.close);
    expect(await client.search(_movie.copyWith(title: 'Wąwóz')), isNull);
    expect(http.urls, isEmpty);
  });

  test(
    'hydrates missing IPTV cast portraits with licensed Commons files',
    () async {
      final http = MetadataHttp((uri) {
        if (uri.host == 'commons.wikimedia.org') {
          expect(uri.queryParameters['titles'], 'File:Actor photo.jpg');
          final reply = _poster('cc-by-sa-4.0');
          final page = ((reply.body as Map)['query'] as Map)['pages'][0] as Map;
          page['title'] = 'File:Actor photo.jpg';
          return reply;
        }
        if (uri.queryParameters['action'] == 'wbsearchentities') {
          return const MetadataReply({
            'search': [
              {'id': 'Q3'},
            ],
          });
        }
        if (uri.queryParameters['ids'] == 'Q88') {
          return MetadataReply({
            'entities': {
              'Q88': {
                'labels': {
                  'en': {'value': 'Actor Legal Name'},
                },
                'aliases': {
                  'en': [{'value': 'Actor Name'}],
                },
                'claims': {
                  'P18': [_claim('Actor photo.jpg')],
                },
              },
            },
          });
        }
        return MetadataReply({
          'entities': {'Q3': _film('Q3', '2025')},
        });
      });
      final client = WikimediaClient(
        http: http,
        requestInterval: Duration.zero,
      );
      addTearDown(client.close);
      final item = _movie.copyWith(
        description: 'IPTV plot',
        poster: 'https://iptv.example/poster.jpg',
        year: '2025',
        durationSeconds: 200,
        extra: {
          'cast': 'Actor Name, IPTV Other Actor',
          'director': 'Director',
          'genres': 'Drama',
        },
      );
      final metadata = await client.search(item);
      expect(metadata?.payload['cast'], isNull);
      expect(
        metadata?.payload['cast_photos']['actor name'],
        containsPair('photo_url', 'https://thumb.wikimedia.org/poster.jpg'),
      );
      expect(
        metadata?.payload['cast_photos']['actor name']['commons_artist'],
        'Poster artist',
      );
      expect(metadata?.payload['cast_photos']['iptv other actor'], isNull);
    },
  );

  for (final (license, restrictions) in [
    ('fair-use', ''),
    ('cc-by-sa-4.0', 'restricted'),
  ]) {
    test(
      'does not display Commons images with $license $restrictions',
      () async {
        final http = MetadataHttp((uri) {
          if (uri.host == 'en.wikipedia.org') return _article();
          if (uri.host == 'commons.wikimedia.org') {
            return _poster(license, restrictions: restrictions);
          }
          if (uri.queryParameters['action'] == 'wbsearchentities') {
            return const MetadataReply({
              'search': [
                {'id': 'Q3'},
              ],
            });
          }
          return MetadataReply({
            'entities': {'Q3': _film('Q3', '2025')},
          });
        });
        final client = WikimediaClient(
          http: http,
          requestInterval: Duration.zero,
        );
        addTearDown(client.close);
        final info = await client.search(
          _movie.copyWith(extra: {'cast': 'IPTV Actor'}),
        );
        expect(info?.overview, 'A reusable synopsis.');
        expect(info?.poster, isNull);
        expect(info?.payload['commons_url'], isNull);
      },
    );
  }
}
