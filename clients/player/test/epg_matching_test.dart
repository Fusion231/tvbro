import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/sources/epg_matching.dart';
import 'package:iptvs/sources/source.dart';

Channel _ch(
  String id,
  String name, {
  String? tvgId,
  String? categoryId,
  String? logo,
}) => Channel(
  id: id,
  name: name,
  categoryId: categoryId,
  logo: logo,
  extra: tvgId == null ? const {} : {'tvgId': tvgId},
);

void main() {
  group('normalizeChannelName', () {
    test('folds case, punctuation and spacing', () {
      expect(normalizeChannelName('Digi Sport 1'), 'digisport1');
      expect(normalizeChannelName('digi-sport_1'), 'digisport1');
      expect(normalizeChannelName('  DIGI   SPORT 1  '), 'digisport1');
    });

    test('folds diacritics, including the Romanian comma-below forms', () {
      expect(normalizeChannelName('Știri'), normalizeChannelName('Stiri'));
      // U+0219 (comma below) vs U+015F (cedilla) are distinct code points that
      // a playlist and a guide routinely disagree on.
      expect(normalizeChannelName('Şansa'), normalizeChannelName('Șansa'));
      expect(normalizeChannelName('Télé'), 'tele');
    });

    test('drops quality markers as whole words only', () {
      expect(
        normalizeChannelName('Eurosport 1 HD'),
        normalizeChannelName('Eurosport 1'),
      );
      expect(
        normalizeChannelName('Film Now FHD'),
        normalizeChannelName('Film Now SD'),
      );
      expect(normalizeChannelName('Film Now Full HD'), 'filmnow');
      // "hd" inside a name is part of the name.
      expect(normalizeChannelName('HDNet'), 'hdnet');
      expect(normalizeChannelName('Sharjah'), 'sharjah');
    });

    test('strips a leading country tag only with an explicit separator', () {
      expect(normalizeChannelName('RO: Digi Sport 1'), 'digisport1');
      expect(normalizeChannelName('UK | Sky Sports'), 'skysports');
      expect(normalizeChannelName('|FR| TF1'), 'tf1');
      // No separator: the first word is part of the name.
      expect(normalizeChannelName('Film Now'), 'filmnow');
      expect(normalizeChannelName('BBC One'), 'bbcone');
    });

    test('keeps parenthesised disambiguators', () {
      expect(
        normalizeChannelName('HBO (RO)'),
        isNot(normalizeChannelName('HBO (HU)')),
      );
    });

    test('returns empty when nothing identifying survives', () {
      expect(normalizeChannelName('---'), '');
      expect(normalizeChannelName('HD'), '');
      expect(normalizeChannelName(''), '');
    });
  });

  group('buildTvgIdIndex variant matching', () {
    test('rejects reused IDs and repairs a mislabeled HD sibling', () {
      final index = buildTvgIdIndex([
        _ch('news', 'PL| Polsat News HD', tvgId: 'PolsatNews.pl'),
        _ch('hd', 'PL| Polsat News Polityka HD', tvgId: 'PolsatNews.pl'),
        _ch('fhd', 'PL| Polsat News Polityka FHD', tvgId: 'Polsat.News.pl'),
        _ch('tvc', 'PL| TVC', tvgId: 'Love Nature 4K'),
        _ch('nature', 'PL| Love Nature 4K+', tvgId: 'Love Nature 4K'),
        _ch('zero', 'ES| Sport', tvgId: '0'),
        _ch('other', 'PT| News', tvgId: '0'),
        for (var i = 0; i <= kMaxNameMatchGroup; i++)
          _ch('gr$i', 'GR| Channel $i', tvgId: '01TV.fr'),
        _ch('cy', 'CY| Extra Cyprus', tvgId: '01TV.fr'),
        _ch('tnt', 'MXC| TNT Series', tvgId: 'mx.TNT Series'),
        _ch('wrong', 'MXC| Warner', tvgId: 'mx.TNT Series'),
      ]);
      expect(index, {
        'PolsatNews.pl': ['news'],
        'Polsat.News.pl': ['fhd', 'hd'],
        'Love Nature 4K': ['nature'],
        'mx.TNT Series': ['tnt'],
      });
    });

    test('separates numbered feeds and preserves packaging variants', () {
      final index = buildTvgIdIndex([
        _ch('one', 'AR| Saudia Sport 1 HD', tvgId: 'SaudiSport2.sa'),
        _ch('two', 'AR| Saudia Sport 2 HD', tvgId: 'SaudiSport2.sa'),
        _ch('rs1', 'RS| Eurosport 1 HD', tvgId: 'Eurosport.rs'),
        _ch('rs2', 'RS| Eurosport 2 HD', tvgId: 'Eurosport.rs'),
        _ch('hd', 'PL| Eurosport 1 HD', tvgId: 'Eurosport'),
        _ch('uhd', 'PL| Eurosport UHD', tvgId: 'Eurosport'),
        _ch('pl', 'PL-VIP| Nickelodeon RAW', tvgId: 'Nickelodeon'),
        _ch('bg', 'BG| Nickelodeon', tvgId: 'Nickelodeon'),
        _ch('pl-tv', 'PL| TVN', tvgId: 'TVN.pl'),
        _ch('cl-tv', 'CHL| TVN', tvgId: 'TVN.pl'),
        _ch('raw-tv', 'PLAY+| TVN ᴿᴬᵂ', tvgId: 'TVN.pl'),
        _ch('s1', 'RO| Sport 1', tvgId: '901'),
        _ch('s2', 'RO| Sport 2', tvgId: '901'),
      ]);
      expect(index, {
        'SaudiSport2.sa': ['two'],
        'Eurosport': ['hd', 'uhd'],
        'TVN.pl': ['pl-tv', 'raw-tv'],
        '901': ['s1', 's2'],
      });
    });

    test('shares one Polish ID across RAW, plain, NA and 4K only', () {
      final channels = [
        _ch('raw', 'PL-VIP| TVP Seriale RAW', tvgId: 'TVPSeriale.pl'),
        _ch('plain', 'PL| TVP Seriale', categoryId: 'serials'),
        _ch('na', 'PL| TVP Seriale (NA)'),
        _ch('4k', 'PL| TVP Seriale 4K'),
        _ch('plus', 'PL| TVP Seriale+ HD'),
        _ch('bg', 'BG| TVP Seriale HD'),
        const Channel(
          id: 'named',
          name: 'PL| TVP Seriale FHD',
          extra: {'tvgName': 'An explicit guide name'},
        ),
      ];
      final index = buildTvgIdIndex(channels);
      providerVariants(channels, index);
      expect(index, {'TVPSeriale.pl': ['raw', 'plain', 'na', '4k']});
    });

    test(
      'preserves independent IDs and skips ambiguous variants',
      () {
        final index = buildTvgIdIndex([
          _ch('hd', 'PL: Sport 1 HD', tvgId: 'sport.pl'),
          _ch('fhd', 'PL: Sport 1 FHD'),
          _ch('4k', 'PL: Sport 1 4K', tvgId: 'sport.4k'),
        ]);

        expect(index, {
          'sport.pl': ['hd'],
          'sport.4k': ['4k'],
        });
      },
    );

    test('does not use a same-name stream from another region or group', () {
      final index = buildTvgIdIndex([
        _ch('hd', 'PL: Sport 1 HD', tvgId: 'sport.pl', categoryId: 'sports'),
        _ch('fhd', 'PL: Sport 1 FHD', categoryId: 'sports'),
        _ch('uk', 'UK: Sport 1 FHD', categoryId: 'sports'),
        _ch('other', 'PL: Sport 1 FHD', categoryId: 'other'),
      ]);

      expect(index, {'sport.pl': ['hd', 'fhd']});
    });

    test('preserves explicit guide IDs and fills whitespace-only IDs', () {
      final index = buildTvgIdIndex([
        _ch('hd', 'News HD', tvgId: ' guide '),
        _ch('fhd', 'News Full HD', tvgId: ' '),
      ]);

      expect(index, {' guide ': ['hd', 'fhd']});
    });
  });

  group('buildChannelNameIndex', () {
    test('groups HD/SD variants of one channel under one key', () {
      final index = buildChannelNameIndex([
        _ch('a', 'Digi Sport 1 HD'),
        _ch('b', 'Digi Sport 1 SD'),
        _ch('c', 'Pro TV'),
      ]);
      expect(index['digisport1'], ['a', 'b']);
      expect(index['protv'], ['c']);
    });

    test('skips channels whose name normalises to nothing', () {
      expect(buildChannelNameIndex([_ch('a', '***')]), isEmpty);
    });

    test('a public guide can serve a corroborated RAW variant', () {
      Channel variant(
        String id,
        String name, {
        String? tvgId = 'sport.pl',
        String logo = 'station',
      }) => _ch(id, name, tvgId: tvgId, logo: logo);

      final channels = [
        variant('hd', 'PL| Stadium Sport 3 HD'),
        variant('fhd', 'PL| Stadium Sport 3 FHD'),
        variant('raw', 'PL-VIP| Stadium Sport PPV3 RAW'),
        variant('region', 'UK-VIP| Stadium Sport PPV3 RAW'),
        variant('different-number', 'PL-VIP| Stadium Sport PPV4 RAW'),
        variant('different-station', 'PL-VIP| Stadium News 3 RAW'),
        variant('different-logo', 'PL-VIP| Stadium Sport 3 RAW', logo: 'other'),
        variant('different-id', 'PL-VIP| Stadium Sport 3 RAW', tvgId: 'other.pl'),
        variant('no-id', 'PL-VIP| Stadium Sport 3 RAW', tvgId: null),
        variant('foreign', 'PL| Stadium Sport 3 HD (NA)'),
      ];
      final resolver = XmltvChannelResolver(
        tvgIdToChannelIds: buildTvgIdIndex(channels),
        nameToChannelIds: buildChannelNameIndex(channels),
      );
      resolver.declareChannel('Stadium.Sport.3.pl', ['Stadium Sport 3']);
      expect(resolver.resolve('Stadium.Sport.3.pl'), ['hd', 'fhd', 'raw']);
    });
  });

  group('XmltvChannelResolver', () {
    test('regional guide names cannot cross borders via a bare alias', () {
      final r = XmltvChannelResolver(
        tvgIdToChannelIds: const {},
        nameToChannelIds: buildChannelNameIndex([
          _ch('pl', 'PL| TVN FHD'),
          _ch('cl', 'CHL| TVN HD'),
          _ch('film', 'PL| Tele 5'),
          _ch('sport', 'PL| TV6'),
          _ch('se', 'SWE| TV6'),
        ]),
      );
      r.declareChannel('chile', ['CHL| TVN', 'TVN']);
      r.declareChannel('de', ['DE| Tele 5', 'Tele 5']);
      r.declareChannel('unknown', ['TV 6']);
      expect(r.resolve('chile'), ['cl']);
      expect(r.resolve('de'), isEmpty);
      expect(r.resolve('unknown'), isEmpty);
    });

    test('an exact tvg-id serves every variant, including RAW', () {
      final channels = [
        _ch('raw', 'Guide One RAW', tvgId: 'guide.one'),
        _ch('hd', 'Guide One HD', tvgId: 'guide.one'),
        _ch('fhd', 'Guide One FHD', tvgId: 'guide.one'),
      ];
      final r = XmltvChannelResolver(
        tvgIdToChannelIds: buildTvgIdIndex(channels),
      );
      r.declareChannel('guide.one', const ['Provider name']);
      expect(r.resolve('guide.one'), ['raw', 'hd', 'fhd']);
    });

    test('the name-match cap does not drop explicit tvg-id variants', () {
      final channels = [
        for (var i = 0; i <= kMaxNameMatchGroup; i++)
          _ch('variant$i', 'Guide One HD', tvgId: 'guide.one'),
      ];
      final r = XmltvChannelResolver(
        tvgIdToChannelIds: buildTvgIdIndex(channels),
        nameToChannelIds: buildChannelNameIndex(channels),
      );
      r.declareChannel('other', const ['Guide One']);
      r.declareChannel('guide.one', const ['Provider name']);
      expect(r.resolve('guide.one'), channels.map((channel) => channel.id));
      expect(r.resolve('other'), isEmpty);
    });

    test('an undeclared exact group excludes only name-claimed variants', () {
      final channels = [
        _ch('hd', 'Guide One HD', tvgId: 'guide.one'),
        _ch('raw', 'Guide One RAW', tvgId: 'guide.one'),
      ];
      final r = XmltvChannelResolver(
        tvgIdToChannelIds: buildTvgIdIndex(channels),
        nameToChannelIds: buildChannelNameIndex(channels),
      );
      r.declareChannel('named', const ['Guide One']);
      expect(r.resolve('named'), ['hd']);
      expect(r.resolve('guide.one'), ['raw']);
    });

    test('a guide that declares nothing is pure tvg-id matching', () {
      final channels = [_ch('a', 'Pro TV', tvgId: 'protv.ro')];
      final r = XmltvChannelResolver(
        tvgIdToChannelIds: buildTvgIdIndex(channels),
        nameToChannelIds: buildChannelNameIndex(channels),
      );
      expect(r.resolve('protv.ro'), ['a']);
      expect(r.resolve('unknown.id'), isEmpty);
    });

    test('an exact id claims its channel', () {
      final channels = [_ch('a', 'Pro TV', tvgId: 'protv.ro')];
      final r = XmltvChannelResolver(
        tvgIdToChannelIds: buildTvgIdIndex(channels),
        nameToChannelIds: buildChannelNameIndex(channels),
      );
      r.declareChannel('protv.ro', const ['Pro TV']);
      expect(r.resolve('protv.ro'), ['a']);
    });

    test('a name claims a channel whose tvg-id the guide does not carry', () {
      // The case the whole feature exists for: the playlist's tvg-ids are
      // provider-specific junk, the third-party guide numbers channels its own
      // way, and only the names line up.
      final channels = [_ch('a', 'RO: Pro TV HD', tvgId: 'provider-8821')];
      final r = XmltvChannelResolver(
        tvgIdToChannelIds: buildTvgIdIndex(channels),
        nameToChannelIds: buildChannelNameIndex(channels),
      );
      r.declareChannel('ProTV.ro', const ['Pro TV']);
      expect(r.resolve('ProTV.ro'), ['a']);
    });

    test('one guide channel feeds every HD/SD variant of our channel', () {
      final channels = [
        _ch('a', 'Digi Sport 1 HD'),
        _ch('b', 'Digi Sport 1 SD'),
      ];
      final r = XmltvChannelResolver(
        tvgIdToChannelIds: buildTvgIdIndex(channels),
        nameToChannelIds: buildChannelNameIndex(channels),
      );
      r.declareChannel('digisport1', const ['Digi Sport 1']);
      expect(r.resolve('digisport1'), ['a', 'b']);
    });

    test('an exact id beats a name match declared earlier in the document', () {
      final channels = [_ch('a', 'Pro TV', tvgId: 'protv.ro')];
      final r = XmltvChannelResolver(
        tvgIdToChannelIds: buildTvgIdIndex(channels),
        nameToChannelIds: buildChannelNameIndex(channels),
      );
      // The name-matching candidate is declared FIRST; the exact one second.
      // Document order must not decide this.
      r.declareChannel('some-other-id', const ['Pro TV']);
      r.declareChannel('protv.ro', const ['Pro TV Romania']);
      expect(r.resolve('protv.ro'), ['a']);
      expect(r.resolve('some-other-id'), isEmpty);
    });

    test('a regional guide backed by an exact sibling wins over a name alias', () {
      final channels = [
        _ch('hd', 'PL| Stadium Sport 1 HD', tvgId: 'StadiumSport1.pl'),
        _ch('fhd', 'PL| Stadium Sport 1 FHD', tvgId: 'StadiumSports1.pl'),
        _ch('uhd', 'PL| Stadium Sport 1 4K', tvgId: 'Stadium Sport 1'),
      ];
      final r = XmltvChannelResolver(
        tvgIdToChannelIds: buildTvgIdIndex(channels),
        nameToChannelIds: buildPrimaryEpgNameIndex(channels),
      );
      r.declareChannel('Stadium Sport 1', const ['PL| Stadium Sport 1 4K']);
      r.declareChannel('StadiumSport1.pl', const ['PL| Stadium Sport 1 HD']);
      expect(r.resolve('StadiumSport1.pl'), ['hd', 'fhd']);
      expect(r.resolve('Stadium Sport 1'), ['uhd']);
    });

    test('a regional ID agreeing with the name resolves an alias tie', () {
      final channels = [
        _ch('hd', 'PL| Stadium Sport 1 HD'),
        _ch('fhd', 'PL| Stadium Sport 1 FHD'),
      ];
      final r = XmltvChannelResolver(
        tvgIdToChannelIds: buildTvgIdIndex(channels),
        nameToChannelIds: buildPrimaryEpgNameIndex(channels),
      );
      r.declareChannel('StadiumSport1.pl', const ['PL-VIP| Stadium Sport 1 RAW']);
      r.declareChannel('Stadium Sport 1', const ['PL| Stadium Sport 1 HD (NA)']);
      expect(r.resolve('StadiumSport1.pl'), ['hd', 'fhd']);
      expect(r.resolve('Stadium Sport 1'), isEmpty);
    });

    test('two guide channels contesting one name give it to neither', () {
      final channels = [_ch('a', 'Sport 1')];
      final r = XmltvChannelResolver(
        tvgIdToChannelIds: buildTvgIdIndex(channels),
        nameToChannelIds: buildChannelNameIndex(channels),
      );
      r.declareChannel('sport1.de', const ['Sport 1']);
      r.declareChannel('sport1.pl', const ['Sport 1']);
      expect(r.resolve('sport1.de'), isEmpty);
      expect(r.resolve('sport1.pl'), isEmpty);
    });

    test('a third claimant cannot pick up a contested channel', () {
      final channels = [_ch('a', 'Sport 1')];
      final r = XmltvChannelResolver(
        tvgIdToChannelIds: buildTvgIdIndex(channels),
        nameToChannelIds: buildChannelNameIndex(channels),
      );
      r.declareChannel('sport1.de', const ['Sport 1']);
      r.declareChannel('sport1.pl', const ['Sport 1']);
      r.declareChannel('sport1.at', const ['Sport 1']);
      expect(r.resolve('sport1.de'), isEmpty);
      expect(r.resolve('sport1.pl'), isEmpty);
      expect(r.resolve('sport1.at'), isEmpty);
    });

    test('one station guide covers quality variants even when declared twice', () {
      final channels = [
        _ch('hd', 'PL| Stadium Sport HD', tvgId: 'old-stadium-hd'),
        _ch('fhd', 'PL| Stadium Sport FHD', tvgId: 'old-stadium-fhd'),
        _ch('exact', 'PL| Stadium Sport HD', tvgId: 'Stadium.Sport.HD.pl'),
      ];
      final r = XmltvChannelResolver(
        tvgIdToChannelIds: buildTvgIdIndex(channels),
        nameToChannelIds: buildChannelNameIndex(channels),
      );
      r.declareChannel('Stadium.Sport.HD.pl', const ['Stadium Sport HD']);
      r.declareChannel('Stadium.Sport.pl', const ['Stadium Sport']);
      expect(r.resolve('Stadium.Sport.pl'), unorderedEquals(['hd', 'fhd']));
      expect(r.resolve('Stadium.Sport.HD.pl'), ['exact']);
    });

    test('equivalent quality IDs do not conceal a different regional match', () {
      final r = XmltvChannelResolver(
        tvgIdToChannelIds: const {},
        nameToChannelIds: buildChannelNameIndex([_ch('a', 'Stadium Sport')]),
      );
      r.declareChannel('Stadium.Sport.HD.pl', const ['Stadium Sport HD']);
      r.declareChannel('Stadium.Sport.pl', const ['Stadium Sport']);
      r.declareChannel('Stadium.Sport.de', const ['Stadium Sport']);
      expect(r.resolve('Stadium.Sport.HD.pl'), isEmpty);
      expect(r.resolve('Stadium.Sport.pl'), isEmpty);
      expect(r.resolve('Stadium.Sport.de'), isEmpty);
    });

    test('an undeclared exact id cannot take a name-claimed channel', () {
      // Our channel carries tvg-id "x". The guide declares "y" by name (which
      // claims it) and never declares "x", but emits a programme on "x".
      // Honouring that would put two overlapping schedules on one channel.
      final channels = [_ch('a', 'Pro TV', tvgId: 'x')];
      final r = XmltvChannelResolver(
        tvgIdToChannelIds: buildTvgIdIndex(channels),
        nameToChannelIds: buildChannelNameIndex(channels),
      );
      r.declareChannel('y', const ['Pro TV']);
      expect(r.resolve('y'), ['a']);
      expect(r.resolve('x'), isEmpty);
    });

    test('multiple display names all count', () {
      final channels = [_ch('a', 'TVR 1')];
      final r = XmltvChannelResolver(
        tvgIdToChannelIds: buildTvgIdIndex(channels),
        nameToChannelIds: buildChannelNameIndex(channels),
      );
      r.declareChannel('tvr.one', const ['Televiziunea Romana 1', 'TVR1']);
      expect(r.resolve('tvr.one'), ['a']);
    });

    test('name matching is off when no name index is supplied', () {
      final channels = [_ch('a', 'Pro TV', tvgId: 'x')];
      final r = XmltvChannelResolver(
        tvgIdToChannelIds: buildTvgIdIndex(channels),
      );
      r.declareChannel('y', const ['Pro TV']);
      expect(r.resolve('y'), isEmpty);
      expect(r.resolve('x'), ['a']);
    });

    test('declarations after the freeze are ignored', () {
      final channels = [_ch('a', 'Pro TV')];
      final r = XmltvChannelResolver(
        tvgIdToChannelIds: buildTvgIdIndex(channels),
        nameToChannelIds: buildChannelNameIndex(channels),
      );
      expect(r.isFrozen, isFalse);
      expect(r.resolve('anything'), isEmpty);
      expect(r.isFrozen, isTrue);
      r.declareChannel('protv', const ['Pro TV']);
      expect(r.resolve('protv'), isEmpty);
    });

    test('resolve memoises the undeclared-id answer', () {
      final channels = [_ch('a', 'Pro TV', tvgId: 'x')];
      final r = XmltvChannelResolver(
        tvgIdToChannelIds: buildTvgIdIndex(channels),
      );
      expect(identical(r.resolve('x'), r.resolve('x')), isTrue);
    });
  });

  group('quality tokens do not eat channel identities', () {
    test('"WWE Raw" stays distinct from "WWE"', () {
      // 'raw' is a real part of a channel name, unlike hd/fhd/backup. Stripping
      // it collapsed the two, so one guide entry would paint WWE's schedule
      // onto WWE Raw.
      expect(
        normalizeChannelName('WWE Raw'),
        isNot(normalizeChannelName('WWE')),
      );
      expect(
        normalizeChannelName('WWE Raw HD'),
        normalizeChannelName('WWE Raw'),
      );
    });

    test('a backup feed still folds onto its channel', () {
      expect(
        normalizeChannelName('Sky Sports Backup'),
        normalizeChannelName('Sky Sports'),
      );
    });
  });

  group('epgNameIndexFor', () {
    final channels = [_ch('a', 'Pro TV'), _ch('b', 'Digi Sport 1')];

    test('is empty with no user-added guides', () {
      // Name matching is for user-added guides only: a provider's own guide
      // stays on exact tvg-id matching, so an install that adds no guide sees
      // no behaviour change and pays no index-building cost.
      expect(epgNameIndexFor(channels, extraCount: 0), isEmpty);
      expect(epgNameIndexFor(channels, extraCount: -1), isEmpty);
    });

    test('builds the index once there is a user-added guide', () {
      final index = epgNameIndexFor(channels, extraCount: 1);
      expect(index['protv'], ['a']);
      expect(index['digisport1'], ['b']);
    });
  });
}
