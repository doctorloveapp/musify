import 'dart:async';
import 'dart:convert';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/services/lyrics/lyrics_query.dart';
import 'package:musify/services/lyrics_manager.dart';
import 'package:musify/services/player_artwork_resolver.dart';
import 'package:musify/widgets/cached_song_artwork.dart';

void main() {
  const song = MediaItem(id: 'niente', title: 'Niente', artist: 'Ultimo');
  final cover = Uri.parse('https://is1-ssl.mzstatic.com/solo.jpg');

  testWidgets('row reads cache only and follows player cover publication', (
    tester,
  ) async {
    var calls = 0;
    final disk = <String, Map>{};
    final resolver = PlayerArtworkResolver(
      read: (k) async => disk[k],
      write: (k, v) async {
        disk[k] = v;
      },
      apple: (_) async {
        calls++;
        return [
          PlayerArtworkCandidate(title: 'Niente', artist: 'Ultimo', url: cover),
        ];
      },
      deezer: (_) async => [],
      spotify: (_) async => [],
      youtube: (_) async => [],
    );
    Widget row(MediaItem item) => MaterialApp(
      home: CachedSongArtwork(
        metadata: item,
        resolver: resolver,
        builder: (_, uri) => Text(uri?.toString() ?? 'original'),
      ),
    );
    await tester.pumpWidget(row(song));
    await tester.pumpAndSettle();
    expect(calls, 0);
    expect(find.text('original'), findsOneWidget);
    await resolver.resolve(song);
    await tester.pumpAndSettle();
    expect(find.text(cover.toString()), findsOneWidget);
    expect(calls, 1);
    // Same identity, different list metadata: selection survives recreation.
    final fresh = PlayerArtworkResolver(
      read: (k) async => disk[k],
      write: (_, __) async {},
    );
    expect(await fresh.cachedArtwork(song.copyWith(album: 'Solo')), cover);
    await tester.pumpWidget(row(song.copyWith(id: 'other')));
    await tester.pumpAndSettle();
    expect(find.text('original'), findsOneWidget);
    expect(calls, 1);
    await tester.pumpWidget(const SizedBox());
  });

  test('late disk read cannot undo a new player cover', () async {
    final oldRead = Completer<Map?>();
    var reads = 0;
    final resolver = PlayerArtworkResolver(
      read: (_) {
        reads++;
        return reads == 1 ? oldRead.future : Future.value(null);
      },
      write: (_, __) async {},
      apple: (_) async => [
        PlayerArtworkCandidate(title: 'Niente', artist: 'Ultimo', url: cover),
      ],
      deezer: (_) async => [],
      spotify: (_) async => [],
      youtube: (_) async => [],
    );
    final row = resolver.cachedArtwork(song);
    expect(await resolver.resolve(song), cover);
    oldRead.complete({
      'at': DateTime.now().millisecondsSinceEpoch,
      'url': 'https://is1-ssl.mzstatic.com/old.jpg',
    });
    expect(await row, cover);
    expect(await resolver.cachedArtwork(song.copyWith(id: 'local:42')), isNull);
    expect(
      await resolver.cachedArtwork(
        song.copyWith(artUri: Uri.file('custom.jpg')),
      ),
      isNull,
    );
  });

  test(
    'lyrics exclude wrong artist and recording even at identical duration',
    () {
      const track = TrackInfo(
        title: 'Niente',
        artist: 'Ultimo',
        duration: Duration(seconds: 238),
      );
      Map<String, dynamic> record(
        String title,
        String artist,
        double duration,
      ) => {
        'trackName': title,
        'artistName': artist,
        'duration': duration,
        'syncedLyrics': '[00:01.00]test',
      };
      expect(
        selectBestLrclibMatch([
          record('Niente (Live)', 'Ultimo', 238),
          record('Niente (Home piano session)', 'Ultimo', 238),
          record('Niente', 'Another Artist', 238),
        ], track),
        isNull,
      );
      final valid = record('Niente', 'Ultimo', 239);
      expect(
        selectBestLrclibMatch([record('Niente', 'Ultimo', 280), valid], track),
        same(valid),
      );
      final karaoke = buildSearchVariants(
        const TrackInfo(
          title: 'Niente (Karaoke Official Video)',
          artist: 'Ultimo',
        ),
      ).first;
      expect(selectBestLrclibMatch([valid], karaoke), isNull);
      expect(
        selectBestLrclibMatch([
          record('Live Forever', 'Oasis', 300),
        ], const TrackInfo(title: 'Live Forever', artist: 'Oasis')),
        isNotNull,
      );
    },
  );

  test(
    'LRCLIB exact uses album/duration, rejects wrong recording and falls back',
    () async {
      LyricsManager.clearCache();
      final paths = <String>[];
      final client = MockClient((r) async {
        paths.add(r.url.path);
        if (r.url.path == '/api/get') {
          expect(r.url.queryParameters['album_name'], 'Solo');
          expect(r.url.queryParameters['duration'], '238');
          return http.Response(
            jsonEncode({
              'trackName': 'Niente (Live)',
              'artistName': 'Ultimo',
              'duration': 238,
              'syncedLyrics': '[00:01]wrong',
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode([
            {
              'trackName': 'Niente',
              'artistName': 'Ultimo',
              'duration': 238,
              'syncedLyrics': '[00:05]correct',
            },
          ]),
          200,
        );
      });
      final result = await LyricsManager(client: client).fetchLyricsResult(
        const TrackInfo(
          title: 'Niente',
          artist: 'Ultimo',
          album: 'Solo',
          duration: Duration(seconds: 238),
        ),
      );
      expect(result!.synced!.first.start, const Duration(seconds: 5));
      expect(paths, ['/api/get', '/api/search']);
    },
  );
}
