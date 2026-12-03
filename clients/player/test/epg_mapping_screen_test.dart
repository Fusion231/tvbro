import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/app_database.dart';
import 'package:iptvs/data/library_repository.dart';
import 'package:iptvs/screens/epg_mapping_screen.dart';
import 'package:iptvs/sources/demo_source.dart';
import 'package:iptvs/sources/epg_mapping.dart';
import 'package:iptvs/sources/source.dart';

class _MappingRepo extends LibraryRepository {
  final saved = <EpgChannelOverride>[];
  final batches = <List<EpgChannelOverride>>[];
  final Map<String, bool> coverage;
  final DateTime? latestStop;
  @override
  final bool lastEpgRefreshFailed;
  _MappingRepo(
    AppDatabase db, {
    this.coverage = const {},
    this.latestStop,
    this.lastEpgRefreshFailed = false,
  }) : super(source: DemoSource(), db: db);

  @override
  Future<List<EpgGuideChannel>> readEpgGuideChannels() async => const [
    EpgGuideChannel(
      guideId: 'guide',
      guideLabel: 'User guide',
      channelId: 'discovery',
      displayNames: ['Discovery'],
    ),
  ];

  @override
  Future<List<EpgChannelOverride>> readEpgMappings() async => const [];

  @override
  Future<({Map<String, bool> channels, DateTime? latestStop})>
  readEpgCoverage() async => (channels: coverage, latestStop: latestStop);

  @override
  Future<void> setEpgMapping(
    EpgChannelOverride mapping, {
    List<Channel>? channels,
  }) async {
    saved.add(mapping);
  }

  @override
  Future<void> setEpgMappings(
    List<EpgChannelOverride> mappings, {
    List<Channel>? channels,
  }) async {
    batches.add(mappings);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FlutterSecureStorage.setMockInitialValues({});
  late AppDatabase db;
  setUp(() async => db = await AppDatabase.openAt(':memory:'));
  tearDown(() => db.close());

  testWidgets('EPG coverage filters out channels with a current programme', (
    tester,
  ) async {
    final repo = _MappingRepo(
      db,
      coverage: const {'live': true, 'later': false},
      latestStop: DateTime(2026, 10, 22, 12, 30),
      lastEpgRefreshFailed: true,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: EpgMappingScreen(
          repo: repo,
          channels: const [
            Channel(id: 'live', name: 'Current TV'),
            Channel(id: 'later', name: 'Later TV'),
            Channel(id: 'none', name: 'Empty TV'),
          ],
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Current TV'), findsOneWidget);
    expect(find.textContaining('Latest cached programme ends'), findsOneWidget);
    expect(find.text('Last EPG refresh failed.'), findsOneWidget);
    expect(
      find.textContaining('Programmes saved for other times'),
      findsOneWidget,
    );
    expect(find.textContaining('No cached programmes'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('epg.missingOnly')));
    await tester.pump();
    expect(find.text('Current TV'), findsNothing);
    expect(find.text('Later TV'), findsOneWidget);
    expect(find.text('Empty TV'), findsOneWidget);
  });

  testWidgets('choosing a guide candidate requires Save before persisting', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final repo = _MappingRepo(db);
    await tester.pumpWidget(
      MaterialApp(
        home: EpgMappingScreen(
          repo: repo,
          channels: const [
            Channel(id: 'stable', name: 'Discovery HD'),
            Channel(id: 'variant', name: 'Discovery FHD'),
            Channel(id: 'unselected', name: 'Discovery 4K'),
          ],
          initialChannelId: 'stable',
        ),
      ),
    );
    await tester.pump();
    expect(
      repo.saved,
      isEmpty,
      reason: 'opening suggested matches must not save',
    );
    final search = find.descendant(
      of: find.byKey(const ValueKey('epg.guideSearch')),
      matching: find.byType(TextField),
    );
    await tester.tap(find.byKey(const ValueKey('epg.guideSearch')));
    await tester.pump();
    await tester.enterText(search, 'discovery');
    await tester.pump();
    final candidate = find.byKey(
      const ValueKey('epg.candidate.guide.discovery'),
    );
    await tester.ensureVisible(candidate);
    await tester.tap(candidate);
    await tester.pump();
    expect(
      repo.saved,
      isEmpty,
      reason: 'candidate selection must remain a draft',
    );
    final save = find.byKey(const ValueKey('epg.save'));
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pump();
    expect(repo.saved.single.channelId, 'stable');
    expect(repo.saved.single.guideId, 'guide');
    expect(repo.saved.single.guideChannelId, 'discovery');

    final batch = find.byKey(const ValueKey('epg.saveBatch'));
    await tester.ensureVisible(batch);
    await tester.tap(batch);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discovery FHD'));
    await tester.pump();
    expect(repo.batches, isEmpty);
    await tester.tap(find.text('Save for 2 channels'));
    await tester.pumpAndSettle();
    expect(repo.batches.single.map((row) => row.channelId), [
      'stable',
      'variant',
    ]);
    expect(
      repo.batches.single.every((row) => row.guideChannelId == 'discovery'),
      isTrue,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
