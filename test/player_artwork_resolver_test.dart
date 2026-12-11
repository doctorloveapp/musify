import 'dart:async';
import 'dart:convert';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:musify/services/player_artwork_resolver.dart';

const track = MediaItem(
  id: 'abcdefghijk',
  title: 'Sing A Song (Official Video)',
  artist: 'Zucchero - Topic',
  duration: Duration(seconds: 240),
);
final appleUri = Uri.parse(
  'https://is1-ssl.mzstatic.com/image/thumb/Music/1200x1200bb.jpg',
);
final musicUri = Uri.parse(
  'https://lh3.googleusercontent.com/album=w1200-h1200-l90-rj',
);
PlayerArtworkCandidate candidate(
  Uri uri, {
  String title = 'Sing A Song',
  String artist = 'Zucchero',
  double seconds = 240,
}) => PlayerArtworkCandidate(
  title: title,
  artist: artist,
  url: uri,
  seconds: seconds,
);

void main() {
  PlayerArtworkResolver resolver({
    PlayerArtworkLookup? apple,
    PlayerArtworkLookup? youtube,
    PlayerArtworkLookup? deezer,
    PlayerArtworkLookup? spotify,
    Map<String, Map>? disk,
    DateTime Function()? now,
    Duration timeout = const Duration(milliseconds: 100),
  }) => PlayerArtworkResolver(
    apple: apple ?? (_) async => [],
    youtube: youtube ?? (_) async => [],
    deezer: deezer ?? (_) async => [],
    spotify: spotify ?? (_) async => [],
    read: (key) async => disk?[key],
    write: (key, value) async {
      disk?[key] = value;
    },
    now: now,
    timeout: timeout,
  );

  test('public Apple request needs no auth and requests 1200px discographic artwork', () async {
    final client = MockClient((request) async {
      expect(request.url.host, 'itunes.apple.com');
      expect(request.url.queryParameters['media'], 'music');
      expect(request.url.queryParameters['entity'], 'song');
      expect(request.url.queryParameters['term'], isNot(contains('Official')));
      expect(
        request.headers.keys.map((k) => k.toLowerCase()),
        isNot(contains('authorization')),
      );
      expect(
        request.headers.keys.map((k) => k.toLowerCase()),
        isNot(contains('cookie')),
      );
      return http.Response(
        jsonEncode({
          'results': [
            {
              'trackName': 'Sing A Song',
              'artistName': 'Zucchero',
              'trackTimeMillis': 240000,
              'artworkUrl100': 'https://is1-ssl.mzstatic.com/image/thumb/Music/100x100bb.jpg',
            },
          ],
        }),
        200,
      );
    });
    final list = await PlayerArtworkResolver.fetchApple(track, client: client);
    expect(list.single.url, appleUri);
    expect(PlayerArtworkResolver.matches(track, list.single), true);
    client.close();
  });

  test('Apple and Music start together, matching Apple takes priority and calls coalesce', () async {
    final gate = Completer<List<PlayerArtworkCandidate>>();
    var appleCalls = 0, musicCalls = 0;
    final service = resolver(
      apple: (_) {
        appleCalls++;
        return gate.future;
      },
      youtube: (_) async {
        musicCalls++;
        return [candidate(musicUri)];
      },
    );
    final first = service.resolve(track);
    final second = service.resolve(track);
    await Future<void>.delayed(Duration.zero);
    expect([appleCalls, musicCalls], [1, 1]);
    gate.complete([
      candidate(appleUri, artist: 'Different Artist'),
      candidate(appleUri),
    ]);
    expect(await first, appleUri);
    expect(await second, appleUri);
    expect(await service.resolve(track), appleUri);
    expect([appleCalls, musicCalls], [1, 1]);
  });

  test('bad Apple match falls through to Music, then null preserves original cover', () async {
    final service = resolver(
      apple: (_) async => [candidate(appleUri, title: 'Wrong Song')],
      youtube: (_) async => [candidate(musicUri)],
    );
    expect(await service.resolve(track), musicUri);
    expect(
      await resolver(apple: (_) async => throw StateError('offline'))
          .resolve(track),
      null,
    );
  });

  test('title/artist/version stay strict while album labels and video lengths may differ', () {
    expect(
      PlayerArtworkResolver.matches(
        track,
        candidate(appleUri, title: 'Sing A Song Live'),
      ),
      false,
    );
    expect(
      PlayerArtworkResolver.matches(
        track,
        candidate(appleUri, title: 'Sing A Song Acoustic'),
      ),
      false,
    );
    expect(
      PlayerArtworkResolver.matches(
        track,
        candidate(appleUri, title: 'Sing A Song Remastered'),
      ),
      false,
    );
    expect(
      PlayerArtworkResolver.matches(track, candidate(appleUri, seconds: 300)),
      true,
    );
    expect(
      PlayerArtworkResolver.matches(
        track.copyWith(album: 'Original album'),
        PlayerArtworkCandidate(
          title: 'Sing A Song',
          artist: 'Zucchero',
          album: 'Compilation',
          url: appleUri,
        ),
      ),
      true,
    );
    expect(
      PlayerArtworkResolver.validCover(
        Uri.parse('https://untrusted.example/cover.jpg'),
      ),
      false,
    );
    expect(
      PlayerArtworkResolver.validCover(
        Uri.parse('http://is1-ssl.mzstatic.com/cover.jpg'),
      ),
      false,
    );
  });

  test('local/custom/downloaded/radio/live and offline do not query remote providers', () async {
    var calls = 0;
    final service = resolver(
      apple: (_) async {
        calls++;
        return [];
      },
      youtube: (_) async {
        calls++;
        return [];
      },
    );
    for (final item in [
      track.copyWith(id: 'local:external:7'),
      track.copyWith(artUri: Uri.file('/custom-cover.jpg')),
      track.copyWith(extras: {'customArtwork': true}),
      track.copyWith(extras: {'isRadio': true}),
      track.copyWith(extras: {'isLive': true}),
    ]) {
      expect(await service.resolve(item), null);
    }
    expect(await service.resolve(track, online: false), null);
    expect(calls, 0);
  });

  test('bounded timeout ignores late completions and queues all requests without dropping rows', () async {
    var calls = 0;
    final gate = Completer<List<PlayerArtworkCandidate>>();
    final service = resolver(
      timeout: const Duration(milliseconds: 15),
      apple: (_) {
        calls++;
        return gate.future;
      },
    );
    final requests = [
      for (var i = 0; i < 6; i++)
        service.resolve(track.copyWith(id: 'track-$i')),
    ];
    await Future<void>.delayed(Duration.zero);
    expect(calls, 2);
    expect(await Future.wait(requests), everyElement(isNull));
    expect(calls, 6);
    gate.complete([candidate(appleUri)]);
    expect(await service.resolve(track.copyWith(id: 'track-0')), null);
  });

  test('disk cache persists successes for 30 days and misses expire after 5 minutes', () async {
    final disk = <String, Map>{};
    var now = DateTime(2026, 12, 9), calls = 0;
    final first = resolver(
      disk: disk,
      now: () => now,
      apple: (_) async => [candidate(appleUri)],
    );
    expect(await first.resolve(track), appleUri);
    final second = resolver(
      disk: disk,
      now: () => now,
      apple: (_) async {
        calls++;
        return [];
      },
    );
    expect(await second.resolve(track), appleUri);
    expect(calls, 0);
    now = now.add(const Duration(days: 31));
    expect(await second.resolve(track), null);
    expect(calls, 1);
    expect(await second.resolve(track), null);
    expect(calls, 1);
    now = now.add(const Duration(minutes: 6));
    await second.resolve(track);
    expect(calls, 2);
  });

  test('visible rows coalesce with player metadata, queued work cancels and player gets priority', () async {
    final calls = <String>[];
    final gates = <String, Completer<List<PlayerArtworkCandidate>>>{};
    final service = resolver(
      apple: (item) {
        calls.add(item.id);
        return (gates[item.id] ??= Completer<List<PlayerArtworkCandidate>>())
            .future;
      },
      timeout: const Duration(seconds: 2),
    );
    final first = service.requestThumbnail(track.copyWith(id: 'first'));
    final second = service.requestThumbnail(track.copyWith(id: 'second'));
    final stale = service.requestThumbnail(track.copyWith(id: 'stale'));
    final next = service.requestThumbnail(track.copyWith(id: 'next'));
    final playing = service.requestThumbnail(track.copyWith(id: 'playing'));
    await Future<void>.delayed(Duration.zero);
    expect(calls, ['first', 'second']);
    stale.cancel();
    final player = service.resolve(
      track.copyWith(
        id: 'playing',
        album: 'Enriched',
        duration: const Duration(seconds: 250),
      ),
    );
    gates['first']!.complete([candidate(appleUri)]);
    expect(await first.result, appleUri);
    await Future<void>.delayed(Duration.zero);
    expect(calls, ['first', 'second', 'playing']);
    gates['playing']!.complete([candidate(appleUri)]);
    expect(await player, appleUri);
    expect(await playing.result, appleUri);
    gates['second']!.complete([candidate(appleUri)]);
    expect(await second.result, appleUri);
    await Future<void>.delayed(Duration.zero);
    gates['next']!.complete([candidate(appleUri)]);
    expect(await next.result, appleUri);
    expect(await stale.result, isNull);
    expect(calls, isNot(contains('stale')));
    expect(calls.where((id) => id == 'playing').length, 1);
    expect(service.peekArtwork(track.copyWith(id: 'playing')), appleUri);
  });

  test('new session and enriched player reuse the row selection and its negative cache', () async {
    for (final found in [false, true]) {
      final disk = <String, Map>{};
      var calls = 0;
      final service = resolver(
        disk: disk,
        apple: (_) async {
          calls++;
          return found ? [candidate(appleUri)] : [];
        },
      );
      expect(
        await service.requestThumbnail(track).result,
        found ? appleUri : null,
      );
      final enriched = track.copyWith(
        album: 'Player album',
        duration: const Duration(seconds: 260),
      );
      expect(await service.resolve(enriched), found ? appleUri : null);
      expect(calls, 1);
      final fresh = resolver(
        disk: disk,
        apple: (_) async {
          calls++;
          return [];
        },
      );
      expect(await fresh.resolve(enriched), found ? appleUri : null);
      expect(calls, 1);
    }
  });

  test(
    'same title different identities and editions never share cache keys',
    () {
      expect(
        PlayerArtworkResolver.keyFor(track),
        isNot(PlayerArtworkResolver.keyFor(track.copyWith(id: 'different-id'))),
      );
      expect(
        PlayerArtworkResolver.keyFor(track),
        isNot(
          PlayerArtworkResolver.keyFor(track.copyWith(album: 'Other album')),
        ),
      );
      expect(
        PlayerArtworkResolver.keyFor(track),
        isNot(
          PlayerArtworkResolver.keyFor(
            track.copyWith(title: 'Sing A Song Live'),
          ),
        ),
      );
    },
  );
}
