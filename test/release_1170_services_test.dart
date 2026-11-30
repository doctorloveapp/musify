import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:musify/services/common_services.dart';
import 'package:musify/services/data_manager.dart';
import 'package:musify/services/playlists_manager.dart';
import 'package:musify/services/recommendation_service.dart';
import 'package:musify/services/settings_manager.dart';
import 'package:musify/services/song_album_service.dart';
import 'package:musify/services/static_lyrics_service.dart';
import 'package:musify/utilities/sponsor_segments.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

Video video(int id, {bool live = false, int seconds = 180}) => Video(
  VideoId('v${id.toString().padLeft(10, '0')}'),
  'Title',
  'Artist',
  ChannelId('UC0000000000000000000000'),
  null,
  null,
  null,
  '',
  Duration(seconds: seconds),
  ThumbnailSet('v${id.toString().padLeft(10, '0')}'),
  [],
  Engagement(0, null, null),
  live,
);
Map<String, dynamic> online(int id) => {
  'ytid': video(id).id.value,
  'title': 'Track $id',
};
Map<String, dynamic> albumResponse(String id, {String album = 'MPREb_test'}) =>
    {
      'contents': [
        {
          'playlistPanelVideoRenderer': {
            'videoId': id,
            'longBylineText': {
              'runs': [
                {
                  'navigationEndpoint': {
                    'browseEndpoint': {'browseId': album},
                  },
                },
              ],
            },
          },
        },
      ],
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('musify_1170_');
    Hive.init(root.path);
    for (final name in [
      'user',
      'settings',
      'userNoBackup',
      'cache',
      'localLibrary',
    ]) {
      await Hive.openBox(name);
    }
  });
  tearDownAll(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });
  setUp(() {
    lastFetchedLyrics = null;
    lyrics.value = null;
    userLikedSongsList.value = [];
    userOfflineSongs.value = [];
  });

  test('recent seeds are unique, online and ordered by recency', () {
    final songs = [
      {'ytid': 'local:42'},
      ...List.generate(30, online),
      online(1),
    ];
    final seeds = recommendationSeeds(songs, random: Random(1));
    expect(seeds.length, 5);
    final ids = seeds
        .map((s) => int.parse(s['ytid'].toString().substring(1)))
        .toList();
    expect(ids.every((id) => id < 20), isTrue);
    expect(ids, orderedEquals([...ids]..sort()));
    expect(ids.toSet().length, 5);
  });
  test(
    'recommendations reject seed, duplicate, live and long candidates',
    () async {
      final result = await collectRecommendations(
        [online(1)],
        relatedFor: (_) async => [
          video(1),
          video(2, live: true),
          video(3, seconds: 4000),
          video(4),
          video(4),
        ],
      );
      expect(result.map((s) => s['ytid']), [video(4).id.value]);
    },
  );
  test('slow/failed seeds return partial results; late completion cannot mutate them', () async {
    final late = Completer<Iterable<Video>>();
    final result = await collectRecommendations(
      [online(1), online(2)],
      budget: const Duration(milliseconds: 15),
      relatedFor: (id) =>
          id == online(1)['ytid'] ? late.future : Future.value([video(3)]),
    );
    expect(result.map((s) => s['ytid']), [video(3).id.value]);
    late.complete([video(5)]);
    await Future<void>.delayed(Duration.zero);
    expect(result.length, 1);
  });
  test(
    'incomplete custom playlists do not discard valid mixed recommendations',
    () async {
      externalRecommendations.value = false;
      globalSongs = [online(1)];
      userRecentlyPlayed.value = [];
      userCustomPlaylists.value = [
        {'ytid': 'p1'},
        {'ytid': 'p2', 'list': null},
        {'ytid': 'p3', 'list': 'invalid'},
        {
          'ytid': 'p4',
          'list': [
            online(1),
            {'ytid': 'local:42', 'source': 'local-device'},
          ],
        },
      ];
      final result = await getRecommendedSongs();
      expect(result.map((s) => s['ytid']).toSet(), {
        online(1)['ytid'],
        'local:42',
      });
    },
  );
  test(
    'like token cleanup works on success, early return, local and errors',
    () async {
      final local = {'ytid': 'local:42', 'source': 'local-device'};
      await updateSongLikeStatus('local:42', true, songData: local);
      await updateSongLikeStatus('local:42', true, songData: local);
      expect(pendingSongLikeUpdateCount, 0);
      expect(userLikedSongsList.value.length, 1);
      await updateSongLikeStatus(
        'broken',
        true,
        resolveSong: (_, _) => throw StateError('fixture'),
      );
      expect(pendingSongLikeUpdateCount, 0);
    },
  );
  test('old like completion cannot override or clear newest token', () async {
    final first = Completer<Map?>(), last = Completer<Map?>();
    final a = updateSongLikeStatus(
      'same',
      true,
      resolveSong: (_, _) => first.future,
    );
    await updateSongLikeStatus('same', false);
    final b = updateSongLikeStatus(
      'same',
      true,
      resolveSong: (_, _) => last.future,
    );
    first.complete({'ytid': 'same', 'title': 'old'});
    await a;
    expect(pendingSongLikeUpdateCount, 1);
    last.complete({'ytid': 'same', 'title': 'new'});
    await b;
    expect(userLikedSongsList.value.single['title'], 'new');
    expect(pendingSongLikeUpdateCount, 0);
  });
  test('SponsorBlock rounds, sorts, merges and discards invalid ranges', () {
    final data = [
      {
        'segment': [5.1, 10.1],
      },
      {
        'segment': [1.5, 6.2],
      },
      {
        'segment': [11, 12],
      },
      {
        'segment': [7, 8],
      },
      {
        'segment': [20, 19],
      },
    ];
    expect(normalizeSponsorSegments(data), [
      {'start': 1, 'end': 12},
    ]);
    expect(data.first['segment'], [5.1, 10.1]);
    expect(normalizeSponsorSegments([]), isEmpty);
  });
  test('SponsorBlock malformed response is not a confirmed empty result', () {
    for (final bad in [
      null,
      {},
      [
        {'segment': null},
      ],
      [
        {
          'segment': [1, 'x'],
        },
      ],
      [
        {
          'segment': [1, double.nan],
        },
      ],
    ]) {
      expect(() => normalizeSponsorSegments(bad), throwsFormatException);
    }
  });
  test('SponsorBlock only confirmed 404/200 empty are cacheable misses', () {
    expect(decodeSponsorSegments(404, 'Not Found'), isEmpty);
    expect(decodeSponsorSegments(200, '[]'), isEmpty);
    expect(() => decodeSponsorSegments(500, 'Not Found'), throwsStateError);
    expect(() => decodeSponsorSegments(200, 'invalid'), throwsFormatException);
  });
  test('static cache is bounded and re-fetches evicted oldest entry', () async {
    var calls = 0;
    final service = StaticLyricsService(
      lookup: (_, _) async {
        calls++;
        return 'text';
      },
    );
    for (var n = 0; n < 51; n++) {
      await service.fetch('artist', '$n');
    }
    await service.fetch('artist', '0');
    expect(calls, 52);
  });
  test('offline ID cache updates without losing playable local tracks', () {
    final local = {
      'ytid': 'local:42',
      'source': 'local-device',
      'localUri': 'content://audio/42',
    };
    expect(isPlaylistFullyOffline([local]), isTrue);
    expect(isPlaylistFullyOffline([local, online(1)]), isFalse);
    userOfflineSongs.value = [online(1)];
    expect(isPlaylistFullyOffline([local, online(1)]), isTrue);
    expect(
      isPlaylistFullyOffline([
        {...local, 'missing': true},
      ]),
      isFalse,
    );
    userOfflineSongs.value = [];
    expect(isPlaylistFullyOffline([local, online(1)]), isFalse);
    expect(isPlaylistFullyOffline([]), isFalse);
  });
  test(
    'static cache shares requests, remembers misses and expires them',
    () async {
      var now = DateTime(2026, 11, 30);
      var calls = 0;
      final service = StaticLyricsService(
        now: () => now,
        lookup: (_, _) async {
          calls++;
          return null;
        },
      );
      await Future.wait([
        service.fetch('artist', 'none'),
        service.fetch('artist', 'none'),
      ]);
      await service.fetch('artist', 'none');
      expect(calls, 1);
      now = now.add(const Duration(minutes: 5, seconds: 1));
      await service.fetch('artist', 'none');
      expect(calls, 2);
    },
  );
  test(
    'static cache retries exceptions instead of caching a provider failure',
    () async {
      var calls = 0;
      final service = StaticLyricsService(
        lookup: (_, _) {
          calls++;
          throw StateError('fixture');
        },
      );
      await service.fetch('artist', 'song');
      await service.fetch('artist', 'song');
      expect(calls, 2);
    },
  );
  test('static A -> B -> cached A ignores the late B answer', () async {
    final pendingB = Completer<String?>();
    final service = StaticLyricsService(
      lookup: (_, title) => title == 'A'
          ? Future.value('A\n\nsecond stanza\n© source')
          : pendingB.future,
    );
    await getSongLyrics('artist', 'A', service: service);
    final b = getSongLyrics('artist', 'B', service: service);
    await getSongLyrics('artist', 'A', service: service);
    pendingB.complete('wrong B');
    expect(await b, isNull);
    expect(lyrics.value, 'A\n\nsecond stanza\n© source');
  });
  test('static A -> B rejects an uncached late A result', () async {
    final a = Completer<String?>();
    final service = StaticLyricsService(
      lookup: (_, title) => title == 'A' ? a.future : Future.value('B'),
    );
    final stale = getSongLyrics('artist', 'A', service: service);
    await getSongLyrics('artist', 'B', service: service);
    a.complete('A');
    expect(await stale, isNull);
    expect(lyrics.value, 'B');
  });
  test(
    'album direct metadata skips network; bare local and live never look up',
    () async {
      final service = SongAlbumService(
        lookup: (_) => throw StateError('must not fetch'),
      );
      expect(
        await service.resolve({...online(1), 'albumId': 'MPREb_direct'}),
        'MPREb_direct',
      );
      expect(
        await service.resolve({'ytid': 'local:42', 'albumId': 'MPREb_direct'}),
        isNull,
      );
      expect(await service.resolve({...online(1), 'isLive': true}), isNull);
    },
  );
  test(
    'album lookup shares requests and ignores unrelated recommendations',
    () async {
      var calls = 0;
      final pending = Completer<Map<String, dynamic>>();
      final service = SongAlbumService(
        lookup: (_) {
          calls++;
          return pending.future;
        },
      );
      final a = service.resolve(online(1)), b = service.resolve(online(1));
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);
      pending.complete(albumResponse(video(1).id.value));
      expect(await a, 'MPREb_test');
      expect(await b, 'MPREb_test');
      expect(
        SongAlbumService.parseAlbum(
          albumResponse(video(2).id.value),
          video(1).id.value,
        ),
        isNull,
      );
    },
  );
  test(
    'album misses are bounded cached; malformed IDs are not references',
    () async {
      var calls = 0;
      final service = SongAlbumService(
        lookup: (_) async {
          calls++;
          return {};
        },
      );
      expect(await service.resolve(online(1)), isNull);
      expect(await service.resolve(online(1)), isNull);
      expect(calls, 1);
      for (final invalid in [
        42,
        'local:1',
        'https://evil.example/MPREb_a',
        '../x',
        'PLrandom',
      ]) {
        expect(SongAlbumService.validAlbumId(invalid), isNull);
      }
    },
  );
  test('album load is coalesced and a failure can be retried', () async {
    final service = SongAlbumService();
    var calls = 0;
    Future<Map<String, dynamic>?> loader(String _) async {
      calls++;
      throw StateError('fixture');
    }

    await expectLater(service.loadAlbum('MPREb_a', loader), throwsStateError);
    await expectLater(service.loadAlbum('MPREb_a', loader), throwsStateError);
    expect(calls, 2);
    final pending = Completer<Map<String, dynamic>?>();
    final one = service.loadAlbum('MPREb_a', (_) {
      calls++;
      return pending.future;
    });
    final two = service.loadAlbum(
      'MPREb_a',
      (_) => throw StateError('duplicate'),
    );
    pending.complete({'ytid': 'MPREb_a'});
    expect(await one, await two);
  });
  test('cache startup integration remains present without touching permanent boxes', () async {
    final main = await File('lib/main.dart').readAsString();
    expect(
      RegExp(r'scheduleStartupCacheCleanup\(\)').allMatches(main).length,
      1,
    );
    for (final name in ['user', 'settings', 'userNoBackup', 'localLibrary']) {
      await addOrUpdateData(name, 'protected', ['local:42', 'keep-order']);
    }
    await addOrUpdateData('cache', 'fresh', 'keep');
    await cleanupOldCacheEntries(now: DateTime.now());
    for (final name in ['user', 'settings', 'userNoBackup', 'localLibrary']) {
      expect(Hive.box(name).get('protected'), ['local:42', 'keep-order']);
    }
    expect(await getData('cache', 'fresh'), 'keep');
  });
}
