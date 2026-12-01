import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:musify/services/radio_artwork_service.dart';
import 'package:musify/services/song_radio_service.dart';

import 'song_radio_service_test.dart' show Catalog, track;

void main() {
  final hashes = [0, -1, 0xAAAAAAAAAAAAAAAA, 0x5555555555555555];
  VerifiedRadioArtwork image(int n) =>
      VerifiedRadioArtwork(Uint8List.fromList([n]), hashes[n], [100, 100, 100]);

  test(
    'visually identical covers at different URLs rejected, last track used',
    () async {
      final service = RadioArtworkService(
        load: (url) async {
          final n = int.parse(Uri.parse(url).pathSegments.single);
          if (n == 48) return null;
          return image(
            n < 46
                ? 0
                : n == 46
                ? 1
                : n == 47
                ? 2
                : 3,
          );
        },
      );
      final songs = [
        for (var i = 0; i < 50; i++) {'image': 'https://covers.test/$i'},
      ];
      final selected = await service.select(songs, random: Random(4));
      expect(selected, hasLength(4));
      expect(selected.map((s) => s.png.single).toSet(), {0, 1, 2, 3});
    },
  );
  test(
    'failed max resolution falls back to loaded alternate, no icon entries',
    () async {
      final service = RadioArtworkService(
        load: (url) async {
          if (url.contains('broken')) throw StateError('404');
          return image(int.parse(Uri.parse(url).pathSegments.single));
        },
      );
      final selected = await service.select([
        for (var i = 0; i < 4; i++)
          {
            'highResImage': 'https://covers.test/broken$i',
            'lowResImage': 'https://covers.test/$i',
          },
      ]);
      expect(selected, hasLength(4));
      expect(selected.every((s) => s.png.isNotEmpty), isTrue);
    },
  );
  test('only verified unique covers if source cannot supply four', () async {
    final service = RadioArtworkService(load: (_) async => image(0));
    expect(
      await service.select([
        for (var i = 0; i < 50; i++) {'image': 'https://covers.test/$i'},
      ]),
      hasLength(1),
    );
  });
  test(
    'adaptive second L2 group reaches 50 without changing rank rules',
    () async {
      final catalog = Catalog();
      var expansion = 0;
      catalog.onRelated = (song, _) async {
        if (song['ytid'] == track(0)['ytid'])
          return [for (var i = 1; i <= 12; i++) track(i)];
        expansion++;
        return expansion <= 3
            ? [for (var i = 13; i <= 30; i++) track(i)]
            : [for (var i = 31; i <= 65; i++) track(i)];
      };
      final result = await SongRadioService(catalog)
          .generate(track(0), RadioRequest());
      expect(result!.songs, hasLength(50));
      expect(catalog.calls, hasLength(7));
      expect(result.songs.map((s) => s['ytid']).toSet(), hasLength(50));
      expect(RadioRequest().budget, const Duration(seconds: 12));
    },
  );
}
