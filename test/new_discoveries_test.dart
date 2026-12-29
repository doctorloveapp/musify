import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musify/services/new_discoveries_catalog.dart';
import 'package:musify/services/new_discoveries_service.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import 'package:youtube_music_explode_dart/youtube_music_explode_dart.dart';

final discoveryNow = DateTime.utc(2026, 12, 3);
Map freshSong(
  int index, {
  String? title,
  String artist = 'Artist',
  int age = 20,
}) => {
  'ytid': 'new${index.toString().padLeft(8, '0')}',
  'title': title ?? 'New song $index',
  'artist': artist,
  'duration': 180,
  'isLive': false,
  'discoveryMusicVerified': true,
  'discoveryPublishedAt': discoveryNow
      .subtract(Duration(days: age))
      .toIso8601String(),
  'discoveryViews': 20000,
  'discoveryAffinity': 1,
};

class FakeDiscoveriesCatalog implements DiscoveriesCatalog {
  FakeDiscoveriesCatalog(this.load);
  final Future<List<Map>> Function(DiscoveryRequest) load;
  int calls = 0;
  @override
  Future<List<Map>> candidates(List<Map> taste, DiscoveryRequest request) {
    calls++;
    return load(request);
  }
}

Video discoveryVideo(
  String id, {
  DateTime? date,
  bool live = false,
  int views = 10000,
  String title = 'New music',
  String artist = 'Artist',
  String channel = 'UC0000000000000000000001',
}) => Video(
  VideoId(id),
  title,
  artist,
  ChannelId(channel),
  date,
  null,
  date,
  '',
  const Duration(minutes: 3),
  ThumbnailSet(id),
  null,
  Engagement(views, null, null),
  live,
);

void main() {
  test(
    'excludes owned IDs and alternate live/remaster/acoustic/cover versions',
    () {
      final library = DiscoveryLibrary([
        freshSong(1, title: 'Artist - My Song (Official Video)'),
        freshSong(2),
        {'ytid': 'local:42', 'title': 'Local Composition', 'artist': 'Singer'},
      ]);
      final variants = [
        freshSong(1, title: 'Different metadata'),
        freshSong(3, title: 'My Song (Live 2026)'),
        freshSong(4, title: 'My Song - 2025 Remaster'),
        freshSong(5, title: 'My Song (Acoustic Version)'),
        freshSong(6, title: 'My Song', artist: 'Cover artist'),
        freshSong(7, title: 'Local Composition (Official Audio)'),
      ];
      expect(selectDiscoveries(variants, library, discoveryNow), isEmpty);
      expect(
        DiscoveryLibrary([
          {'ytid': 'abcdefghijk'},
        ]).complete,
        isFalse,
      );
      final accented = DiscoveryLibrary([freshSong(10, title: 'Sarò così')]);
      expect(
        selectDiscoveries(
          [freshSong(11, title: 'Saro cosi (Live)')],
          accented,
          discoveryNow,
        ),
        isEmpty,
      );
      expect(
        selectDiscoveries([freshSong(9)], library, discoveryNow),
        hasLength(1),
      );
    },
  );
  test(
    'legacy formats and canonical video aliases cannot reenter the list',
    () {
      for (final suffix in [
        'Live 2026',
        'Acoustic Version',
        'Remastered 2026',
        'feat. Ospite',
      ]) {
        final library = DiscoveryLibrary([
          freshSong(1, title: 'Cerchio $suffix'),
        ]);
        expect(library.owns(freshSong(2, title: 'Cerchio')), isTrue);
      }
      final library = DiscoveryLibrary([
        freshSong(1, title: 'Un altro titolo'),
      ]);
      expect(
        library.owns({
          ...freshSong(2, title: 'Cerchio'),
          'discoveryCatalogId': freshSong(1)['ytid'],
        }),
        isTrue,
      );
      expect(
        discoveryTitle(freshSong(4, title: 'Live and Let Die')),
        'live and let die',
      );
    },
  );

  test('measured growth is preferred to lifetime popularity once observations exist', () {
    final selection = selectDiscoveries(
      [
        {
          ...freshSong(1),
          'discoveryViews': 200000,
          'discoveryViewsPerDay': 100,
        },
        {
          ...freshSong(2),
          'discoveryViews': 20000,
          'discoveryViewsPerDay': 10000,
        },
      ],
      DiscoveryLibrary([]),
      discoveryNow,
    );
    expect(selection.first['ytid'], freshSong(2)['ytid']);
  });
  test('rejects local/live/radio, old/future/unknown dates and unverified non-music', () {
    final invalid = [
      {...freshSong(1), 'ytid': 'local:1'},
      {...freshSong(2), 'source': 'local-device'},
      {...freshSong(3), 'isLive': true},
      {...freshSong(4), 'isRadio': true},
      freshSong(5, age: 181),
      freshSong(6, age: -1),
      {...freshSong(7), 'discoveryPublishedAt': null},
      {...freshSong(8), 'discoveryMusicVerified': false},
      {...freshSong(9), 'discoveryViews': 0},
    ];
    expect(
      selectDiscoveries(invalid, DiscoveryLibrary([]), discoveryNow),
      isEmpty,
    );
  });
  test('requires complete ownership, deduplicates titles/IDs and limits artist concentration', () {
    final songs = [
      for (var i = 0; i < 20; i++) freshSong(i, artist: 'Artist ${i % 4}'),
      freshSong(22, title: 'New song 1 (Live)'),
    ];
    expect(
      selectDiscoveries(
        songs,
        DiscoveryLibrary([], complete: false),
        discoveryNow,
      ),
      isEmpty,
    );
    final selected = selectDiscoveries(
      songs,
      DiscoveryLibrary([]),
      discoveryNow,
    );
    expect(selected, hasLength(12));
    expect(selected.map(discoveryTitle).toSet().length, selected.length);
    expect(
      selected.where((s) => s['artist'] == 'Artist 0').length,
      lessThanOrEqualTo(3),
    );
  });
  test('uses favorites and recent listening, without local/live seeds', () {
    final seeds = discoveryTaste(
      [freshSong(1, artist: 'Liked')],
      [
        freshSong(2, artist: 'Recent'),
        {...freshSong(3, artist: 'Local'), 'ytid': 'local:3'},
        {...freshSong(4, artist: 'Live'), 'isLive': true},
      ],
    );
    expect(seeds.map((s) => s['artist']), ['Recent', 'Liked']);
  });

  group('controller without transport/UI dependencies', () {
    late ValueNotifier<bool> offline;
    late ValueNotifier<List> owned;
    late NewDiscoveriesController controller;
    NewDiscoveriesController make(
      FakeDiscoveriesCatalog catalog, {
      Duration budget = const Duration(milliseconds: 60),
      Future<Map?> Function()? cache,
    }) => NewDiscoveriesController(
      offline: offline,
      changes: [owned],
      knownLibrary: () => DiscoveryLibrary(owned.value),
      resolveLibrary: (_) async => DiscoveryLibrary(owned.value),
      taste: () => [freshSong(99)],
      catalog: catalog,
      now: () => discoveryNow,
      budget: budget,
      readCache: cache,
    );
    setUp(() {
      offline = ValueNotifier(false);
      owned = ValueNotifier([]);
    });
    tearDown(() {
      controller.dispose();
      offline.dispose();
      owned.dispose();
    });
    test(
      'retains a broad candidate pool to deliver twelve varied proposals',
      () async {
        final songs = List.generate(
          80,
          (i) => freshSong(i, artist: 'Artist ${i ~/ 20}'),
        );
        // This checks variety. Keep the 60 ms deadline for the timeout tests
        // without making this assertion depend on parallel test runner load.
        controller = make(
          FakeDiscoveriesCatalog((_) async => songs),
          budget: const Duration(seconds: 2),
        );
        await controller.refresh();
        expect(controller.items, hasLength(12));
        expect(controller.items.map((s) => s['artist']).toSet(), hasLength(4));
      },
    );
    test(
      'constructor has no IO; offline starts no cache/index/catalog work',
      () async {
        var cacheReads = 0;
        final catalog = FakeDiscoveriesCatalog((_) async => [freshSong(1)]);
        controller = make(
          catalog,
          cache: () async {
            cacheReads++;
            return null;
          },
        );
        expect(catalog.calls, 0);
        expect(cacheReads, 0);
        offline.value = true;
        await controller.refresh();
        expect(catalog.calls, 0);
        expect(cacheReads, 0);
        expect(controller.loading, false);
      },
    );
    test(
      'exceptions/timeouts return silently and late results cannot publish',
      () async {
        final pending = Completer<List<Map>>();
        controller = make(FakeDiscoveriesCatalog((_) => pending.future));
        await controller.refresh();
        expect(controller.loading, false);
        expect(controller.items, isEmpty);
        pending.complete([freshSong(1)]);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(controller.items, isEmpty);
        controller.dispose();
        controller = make(
          FakeDiscoveriesCatalog((_) async => throw StateError('unavailable')),
        );
        await controller.refresh();
        expect(controller.loading, false);
        expect(controller.items, isEmpty);
      },
    );
    test(
      'short fresh cache is re-filtered and refilled at most once per cooldown',
      () async {
        final catalog = FakeDiscoveriesCatalog(
          (_) async => [freshSong(4, artist: 'Other')],
        );
        controller = make(
          catalog,
          cache: () async => {
            'at': discoveryNow.toIso8601String(),
            'songs': [freshSong(1), freshSong(2)],
          },
        );
        await controller.refresh();
        expect(controller.items, hasLength(3));
        expect(catalog.calls, 1);
        owned.value = [freshSong(3, title: 'New song 1 Live 2026')];
        expect(
          controller.items.map((s) => s['ytid']),
          unorderedEquals([freshSong(2)['ytid'], freshSong(4)['ytid']]),
        );
        await controller.refresh();
        expect(catalog.calls, 1);
      },
    );
    test(
      'partial discovery survives timeout and playback rechecks ownership',
      () async {
        final pending = Completer<List<Map>>();
        controller = make(
          FakeDiscoveriesCatalog((request) {
            request.onCandidates?.call([freshSong(4, artist: 'Other')]);
            return pending.future;
          }),
          cache: () async => {
            'at': discoveryNow.toIso8601String(),
            'songs': [freshSong(1), freshSong(2)],
          },
        );
        await controller.refresh();
        expect(controller.items, hasLength(3));
        expect(controller.status, 'timeout');
        owned.value.add(freshSong(4, title: 'Metadata altered'));
        expect(
          controller.songsForPlayback().map((s) => s['ytid']),
          unorderedEquals([freshSong(1)['ytid'], freshSong(2)['ytid']]),
        );
        pending.complete([freshSong(5)]);
      },
    );

    test('ownership change or offline while network pending suppresses stale result', () async {
      final pending = Completer<List<Map>>();
      controller = make(FakeDiscoveriesCatalog((_) => pending.future));
      final running = controller.refresh();
      await Future<void>.delayed(const Duration(milliseconds: 5));
      owned.value = [freshSong(1)];
      offline.value = true;
      pending.complete([freshSong(1), freshSong(2)]);
      await running;
      expect(controller.items, isEmpty);
      expect(controller.loading, false);
    });
    test(
      'incomplete online ownership fails closed, without calling catalog',
      () async {
        final catalog = FakeDiscoveriesCatalog((_) async => [freshSong(1)]);
        controller = NewDiscoveriesController(
          offline: offline,
          changes: [],
          knownLibrary: () => DiscoveryLibrary([], complete: false),
          resolveLibrary: (_) async => DiscoveryLibrary([], complete: false),
          taste: () => [freshSong(99)],
          catalog: catalog,
        );
        await controller.refresh();
        expect(catalog.calls, 0);
        expect(controller.items, isEmpty);
      },
    );
  });

  test('real catalog adapter checks music release, exact date, views and finite duration', () async {
    final recent = discoveryVideo(
      'new00000001',
      date: discoveryNow.subtract(const Duration(days: 10)),
    );
    final old = discoveryVideo(
      'new00000002',
      date: discoveryNow.subtract(const Duration(days: 200)),
    );
    final live = discoveryVideo('new00000003', date: discoveryNow, live: true);
    final catalog = YouTubeDiscoveriesCatalog(
      artists: (_) async => [
        const MusicArtist(id: 'UC0000000000000000000001', name: 'Artist'),
      ],
      profile: (id) async => MusicArtistProfile(
        id: id,
        name: 'Artist',
        releases: [MusicAlbum('MPREtest', 'Release', year: '2026')],
      ),
      album: (id) async => MusicReleasePage(
        id: id,
        title: 'Release',
        artist: 'Artist',
        tracks: [recent, old, live],
      ),
      search: (_) async => [recent, old, live],
      now: () => discoveryNow,
    );
    final result = await catalog.candidates([
      freshSong(9),
    ], DiscoveryRequest(const Duration(seconds: 1)));
    expect(result, hasLength(1));
    expect(result.single['ytid'], recent.id.value);
    expect(result.single['discoveryMusicVerified'], true);
  });
  test(
    'catalog keeps an album among singles and expands into diverse profiles',
    () async {
      String channel(int n) => 'UC${n.toString().padLeft(22, '0')}';
      final reads = <String>[];
      final tracks = <String, List<Video>>{
        for (var n = 0; n < 4; n++)
          'Artist $n': [
            for (var i = 0; i < 3; i++)
              discoveryVideo(
                'new000000$n$i',
                date: discoveryNow,
                title: 'Track $n $i',
                artist: 'Artist $n',
                channel: channel(n),
              ),
          ],
      };
      final catalog = YouTubeDiscoveriesCatalog(
        artists: (name) async => [
          MusicArtist(id: channel(int.parse(name.split(' ').last)), name: name),
        ],
        profile: (id) async {
          final n = int.parse(id.substring(2));
          return MusicArtistProfile(
            id: id,
            name: 'Artist $n',
            releases: [
              for (var i = 0; i < 4; i++)
                MusicAlbum(
                  'MPRE$n$i',
                  'Release $n $i',
                  year: '2026',
                  type: i == 3
                      ? MusicReleaseType.album
                      : MusicReleaseType.single,
                ),
            ],
            relatedArtists: n == 0
                ? [MusicArtist(id: channel(3), name: 'Artist 3')]
                : [],
          );
        },
        album: (id) async {
          reads.add(id);
          final n = int.parse(id[4]);
          return MusicReleasePage(
            id: id,
            title: id,
            artist: 'Artist $n',
            artistId: channel(n),
            tracks: id.endsWith('3') ? tracks['Artist $n']! : [],
          );
        },
        search: (name) async => tracks[name]!,
        now: () => discoveryNow,
      );
      final request = DiscoveryRequest(const Duration(seconds: 2));
      var publications = 0;
      request.onCandidates = (_) => publications++;
      final result = await catalog.candidates([
        for (var n = 0; n < 3; n++) freshSong(90 + n, artist: 'Artist $n'),
      ], request);
      expect(reads.where((id) => id.endsWith('3')), hasLength(4));
      expect(publications, 4);
      expect(
        selectDiscoveries(result, DiscoveryLibrary([]), discoveryNow),
        hasLength(12),
      );
    },
  );
}
