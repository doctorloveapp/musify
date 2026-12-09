import 'dart:convert';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:musify/services/player_artwork_resolver.dart';

const track = MediaItem(
  id: 'oWcNS4q-V0E',
  title: 'Niente',
  artist: 'Ultimo',
  duration: Duration(seconds: 238),
);

void main() {
  test(
    'reuse saved artwork while reconsidering old negative cache entries',
    () async {
      final url = Uri.parse('https://is1-ssl.mzstatic.com/saved.jpg');
      for (final positive in [false, true]) {
        var lookups = 0;
        final now = DateTime(2026, 12, 9);
        final key = PlayerArtworkResolver.keyFor(track);
        final disk = <String, Map>{
          key.replaceFirst('_v2_', '_v1_'): {
            'url': positive ? url.toString() : null,
            'at': now.millisecondsSinceEpoch,
          },
        };
        final service = PlayerArtworkResolver(
          apple: (_) async {
            lookups++;
            return [
              PlayerArtworkCandidate(
                title: 'Niente',
                artist: 'Ultimo',
                url: url,
              ),
            ];
          },
          deezer: (_) async => [],
          spotify: (_) async => [],
          youtube: (_) async => [],
          now: () => now,
          read: (k) async => disk[k],
          write: (k, v) async {
            disk[k] = v;
          },
        );
        expect(await service.resolve(track), url);
        expect(lookups, positive ? 0 : 1);
      }
    },
  );
  test('Niente/Ultimo: reject piano result and select Deezer Solo cover without auth', () async {
    final client = MockClient((request) async {
      expect(
        request.headers.keys.map((k) => k.toLowerCase()),
        isNot(contains('authorization')),
      );
      expect(
        request.headers.keys.map((k) => k.toLowerCase()),
        isNot(contains('cookie')),
      );
      if (request.url.host == 'itunes.apple.com') {
        return http.Response(
          jsonEncode({
            'results': [
              {
                'trackName': 'Niente (Home piano session)',
                'artistName': 'Ultimo',
                'collectionName': 'Solo: Home piano session',
                'trackTimeMillis': 223450,
                'artworkUrl100':
                    'https://is1-ssl.mzstatic.com/image/piano/100x100bb.jpg',
              },
            ],
          }),
          200,
        );
      }
      expect(request.url.host, 'api.deezer.com');
      return http.Response(
        jsonEncode({
          'data': [
            {
              'title': 'Niente',
              'artist': {'name': 'Ultimo'},
              'duration': 238,
              'album': {
                'title': 'Solo',
                'cover_xl': 'https://cdn-images.dzcdn.net/images/cover/solo/1000x1000.jpg',
              },
            },
          ],
        }),
        200,
      );
    });
    final service = PlayerArtworkResolver(
      apple: (t) => PlayerArtworkResolver.fetchApple(t, client: client),
      deezer: (t) => PlayerArtworkResolver.fetchDeezer(t, client: client),
      spotify: (_) async => [],
      youtube: (_) async => [],
      read: (_) async => null,
      write: (_, __) async {},
    );
    expect(
      await service.resolve(track),
      Uri.parse('https://cdn-images.dzcdn.net/images/cover/solo/1000x1000.jpg'),
    );
    expect(
      PlayerArtworkResolver.keyFor(track),
      startsWith('player_album_art_v2_'),
    );
    client.close();
  });

  test('Music searches by title/artist without album ID and preserves canonical artwork', () async {
    final client = MockClient((request) async {
      expect(request.method, 'POST');
      expect(request.url.path, '/youtubei/v1/search');
      final body = jsonDecode(request.body) as Map;
      expect(body['query'], 'Niente Ultimo');
      expect(body['params'], 'EgWKAQIIAWoMEA4QChADEAQQCRAF');
      return http.Response(
        jsonEncode({
          'contents': {
            'musicResponsiveListItemRenderer': {
              'flexColumns': [
                {
                  'musicResponsiveListItemFlexColumnRenderer': {
                    'text': {
                      'runs': [
                        {'text': 'Niente'},
                      ],
                    },
                  },
                },
                {
                  'musicResponsiveListItemFlexColumnRenderer': {
                    'text': {
                      'runs': [
                        {'text': 'Ultimo \u2022 Solo'},
                      ],
                    },
                  },
                },
              ],
              'thumbnail': {
                'musicThumbnailRenderer': {
                  'thumbnail': {
                    'thumbnails': [
                      {
                        'url': 'https://lh3.googleusercontent.com/cover=w120-h120-l90-rj',
                      },
                    ],
                  },
                },
              },
            },
          },
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    final list = await PlayerArtworkResolver.fetchYouTube(
      track,
      client: client,
    );
    expect(
      list.single.url.toString(),
      'https://lh3.googleusercontent.com/cover=w1200-h1200-l90-rj',
    );
    expect(PlayerArtworkResolver.matches(track, list.single), true);
    client.close();
  });

  test('credited artists match without accepting an unrelated namesake', () {
    final url = Uri.parse('https://is1-ssl.mzstatic.com/cover.jpg');
    PlayerArtworkCandidate cover(String artist) =>
        PlayerArtworkCandidate(title: 'Niente', artist: artist, url: url);
    expect(PlayerArtworkResolver.matches(track, cover('Ultimo & Guest')), true);
    expect(
      PlayerArtworkResolver.matches(track, cover('Another Ultimo')),
      false,
    );
    expect(
      PlayerArtworkResolver.matches(
        track.copyWith(artist: 'Badshah'),
        cover('Vicky Badshah'),
      ),
      false,
    );
    expect(
      PlayerArtworkResolver.matches(
        track.copyWith(title: 'Niente (Live)'),
        cover('Ultimo'),
      ),
      false,
    );
    expect(
      PlayerArtworkResolver.matches(
        track.copyWith(title: 'Niente (Acoustic)'),
        cover('Ultimo'),
      ),
      false,
    );
  });

  test(
    'Spotify uses public oEmbed only when an explicit track ID exists',
    () async {
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        expect(request.url.host, 'open.spotify.com');
        expect(request.url.path, '/oembed');
        expect(
          request.headers.keys.map((k) => k.toLowerCase()),
          isNot(contains('authorization')),
        );
        return http.Response(
          jsonEncode({
            'thumbnail_url': 'https://i.scdn.co/image/ab67616d00001e02cover',
          }),
          200,
        );
      });
      expect(
        await PlayerArtworkResolver.fetchSpotify(track, client: client),
        isEmpty,
      );
      expect(calls, 0);
      final list = await PlayerArtworkResolver.fetchSpotify(
        track.copyWith(extras: {'spotifyId': '1234567890123456789012'}),
        client: client,
      );
      expect(
        list.single.url.toString(),
        'https://i.scdn.co/image/ab67616d0000b273cover',
      );
      expect(calls, 1);
      client.close();
    },
  );

  test(
    'cleaned retry can recover a match without changing artist or recording',
    () async {
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        return http.Response(
          jsonEncode({
            'results': calls == 1
                ? []
                : [
                    {
                      'trackName': 'Niente',
                      'artistName': 'Ultimo',
                      'artworkUrl60':
                          'https://is1-ssl.mzstatic.com/60x60bb.jpg',
                    },
                  ],
          }),
          200,
        );
      });
      final list = await PlayerArtworkResolver.fetchApple(
        track.copyWith(title: 'Niente feat. Guest'),
        client: client,
      );
      expect(calls, 2);
      expect(list.single.url.toString(), contains('1200x1200bb.jpg'));
      expect(PlayerArtworkResolver.matches(track, list.single), true);
      client.close();
    },
  );
}
