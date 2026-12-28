import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/downloads/vod_options.dart';
import 'package:iptvs/sources/source.dart';

void main() {
  const first = MediaItem(
    id: 'a',
    title: 'Flight S01E01',
    kind: ContentKind.episode,
    parentId: 's',
    episodeNumber: 1,
  );
  final second = first.copyWith(
    id: 'b',
    title: 'Flight S01E02',
    episodeNumber: 2,
  );

  test(
    'shows measured dimensions and does not extrapolate a partial season',
    () {
      final size = (width: 1280, height: 534, bytes: 1889581050);
      final single = VodOption.estimate([first], {first: size});
      expect(single.quality, contains('1280 × 534'));
      expect(single.bytes, size.bytes);
      final partial = VodOption.estimate([first, second], {first: size});
      expect(partial.knownCount, 1);
      expect(partial.bytes, size.bytes);
      expect(partial.quality, isNot(single.quality));
    },
  );

  test('uses available episode metadata when no probe is possible', () {
    final item = first.copyWith(
      extra: {
        'info': {
          'video': {'width': '1920', 'height': 1080},
          'file_size': '9000000',
        },
      },
    );
    final option = VodOption.estimate([item], {});
    expect(option.quality, contains('1920 × 1080'));
    expect(option.bytes, 9000000);
  });

  test('an actual second edition is a choice, not another episode', () {
    final ultra = first.copyWith(id: 'c', title: 'Flight S01E01 4K');
    final versions = seasonVersions([first, ultra, second]);
    expect(versions, [
      [first, second],
      [ultra, second],
    ]);
    final bonus = first.copyWith(id: 'd', title: 'Behind the scenes');
    expect(seasonVersions([first, bonus, second]), [
      [first, bonus, second],
    ]);
  });

  test('episode dimensions distinguish editions and a saved version covers the episode', () {
    MediaItem version(String id, int width, int height) => first.copyWith(
      id: id,
      extra: {
        'info': {
          'video': {'width': width, 'height': height},
        },
      },
    );
    final hd = version('hd', 1280, 720);
    final full = version('full', 1920, 1080);
    final all = [hd, full, second];
    expect(seasonVersions(all), [
      [hd, second],
      [full, second],
    ]);
    expect(seasonVersions(all, remaining: {full, second}), [
      [second],
    ]);
    expect(seasonVersions(all, remaining: {full}), isEmpty);
  });
}
