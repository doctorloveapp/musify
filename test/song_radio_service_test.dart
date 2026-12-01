import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:musify/services/song_radio_service.dart';
import 'package:musify/services/youtube_radio_catalog.dart';
import 'package:youtube_music_explode_dart/youtube_music_explode_dart.dart';

Map track(int n, {String? artist, String? title, int duration = 200}) => {
  'ytid': 'radio${n.toString().padLeft(6, '0')}',
  'title': title ?? 'Song $n',
  'artist': artist ?? 'Artist $n',
  'duration': duration,
  'highResImage': 'https://covers.test/$n.jpg',
};

class Catalog extends RadioCatalog {
  Catalog({this.onRelated, this.onDiscography});
  Future<List<Map>> Function(Map, RadioRequest)? onRelated;
  Future<List<RadioArtistTrack>> Function(Map, RadioRequest)? onDiscography;
  final calls = <String>[];
  @override
  Future<List<Map>> related(Map song, RadioRequest request) async {
    calls.add(song['ytid']);
    return await onRelated?.call(song, request) ?? [];
  }

  @override
  Future<List<RadioArtistTrack>> discography(
    Map song,
    RadioRequest request,
  ) async => await onDiscography?.call(song, request) ?? [];
}

void main() {
  final seed = track(0, artist: 'Seed Artist');
  test('artist word in a real title and bracketed subtitles stay distinct', () {
    expect(
      radioRecordingKey(track(1, artist: 'The', title: 'The End')),
      isNot(radioRecordingKey(track(2, artist: 'The', title: 'End'))),
    );
    expect(
      radioRecordingKey(track(1, artist: 'Band', title: 'Song (Deliverance)')),
      isNot(radioRecordingKey(track(2, artist: 'Band', title: 'Song'))),
    );
  });
  List<RadioCandidate> pool([int count = 80]) => [
    for (var i = 1; i <= count; i++) RadioCandidate(track(i), rank: i),
  ];
  List<RadioArtistTrack> anchors([int count = 3]) => [
    for (var i = 0; i < count; i++)
      RadioArtistTrack(
        track(100 + i, artist: 'Seed Artist'),
        RadioAlbumRole.values[i],
      ),
  ];

  test(
    'online entry excludes bare local IDs, source locals and continuous live',
    () {
      expect(canStartSongRadio(seed), isTrue);
      for (final song in [
        {...seed, 'ytid': 'local:42'},
        {...seed, 'source': 'local-device'},
        {...seed, 'isLive': true},
        {...seed, 'isRadio': true},
        {...seed, 'source': 'radio'},
        <String, dynamic>{},
      ])
        expect(canStartSongRadio(song), isFalse);
    },
  );
  test(
    'radio allows finite live up to 15m; Home threshold remains independent',
    () {
      expect(
        validRadioCandidate(track(1, title: 'Solo (Live)', duration: 850)),
        isTrue,
      );
      expect(validRadioCandidate({...track(1), 'duration': null}), isTrue);
      for (final d in [29, 901, 7200]) {
        expect(validRadioCandidate(track(1, duration: d)), isFalse);
      }
      expect(validRadioCandidate({...track(1), 'isLive': true}), isFalse);
    },
  );
  test(
    'recording comparison folds live/acoustic/remaster/official labels only',
    () {
      final studio = track(1, artist: 'Band', title: 'The Song');
      for (final title in [
        'The Song (Live at Wembley)',
        'The Song [Acoustic]',
        'The Song (Remastered 2020)',
        'The Song (Official Video)',
        'The Song - 2020 Remastered',
        'Band - The Song (Official Audio)',
      ]) {
        expect(
          radioRecordingKey({...studio, 'title': title}),
          radioRecordingKey(studio),
        );
      }
      expect(
        radioRecordingKey({...studio, 'title': 'Live Forever'}),
        isNot(radioRecordingKey(studio)),
      );
      expect(
        radioRecordingKey({...studio, 'title': 'The Song (Part 1) (Live)'}),
        isNot(radioRecordingKey(studio)),
      );
      expect(
        radioRecordingKey({...studio, 'artist': 'Other Band'}),
        isNot(radioRecordingKey(studio)),
      );
    },
  );
  test(
    'up to 50, seed exactly once, ytid and recording duplicates discarded',
    () {
      final songs = rankRadioSongs(seed, [
        RadioCandidate(seed),
        RadioCandidate({
          ...seed,
          'ytid': 'duplicate01',
          'title': 'Song 0 (Live)',
        }),
        ...pool(),
        ...pool(),
      ], anchors());
      expect(songs, hasLength(50));
      expect(songs.first['ytid'], seed['ytid']);
      expect(songs.map((s) => s['ytid']).toSet(), hasLength(50));
      expect(songs.map(radioRecordingKey).toSet(), hasLength(50));
      expect(() => songs.add(seed), throwsUnsupportedError);
    },
  );
  test('L1 outranks L2; taste is slight, and artists never consecutive', () {
    final songs = rankRadioSongs(
      seed,
      [
        RadioCandidate(track(1, artist: 'A')),
        RadioCandidate(track(2, artist: 'A'), rank: 1),
        RadioCandidate(track(3, artist: 'B'), rank: 2),
        RadioCandidate(track(4), level: 2),
      ],
      [],
      tasteIds: {track(4)['ytid']},
    );
    expect(songs[1]['ytid'], track(1)['ytid']);
    expect(songs[2]['ytid'], track(3)['ytid']);
    expect(songs.last['ytid'], track(4)['ytid']);
    for (var i = 1; i < songs.length; i++) {
      expect(radioArtistKey(songs[i]), isNot(radioArtistKey(songs[i - 1])));
    }
  });
  test(
    'same/past/latest artist anchors occupy 21,25,29 without duplicates',
    () {
      final songs = rankRadioSongs(seed, [
        ...pool(),
        for (final a in anchors()) RadioCandidate(a.song),
      ], anchors());
      for (var i = 0; i < 3; i++) {
        expect(songs[[20, 24, 28][i]]['ytid'], anchors()[i].song['ytid']);
      }
      expect(songs.map((s) => s['ytid']).toSet(), hasLength(50));
    },
  );
  for (final count in [0, 1, 2]) {
    test('$count available artist anchors never block or leave holes', () {
      final songs = rankRadioSongs(seed, pool(), anchors(count));
      expect(songs, hasLength(50));
      expect(
        songs.skip(19).take(11).where((s) => s['artist'] == 'Seed Artist'),
        hasLength(count),
      );
    });
  }
  test(
    'early artist cap and alternate artist prevent flooding first positions',
    () {
      final songs = rankRadioSongs(seed, [
        for (var i = 1; i <= 20; i++)
          RadioCandidate(track(i, artist: 'A'), rank: i),
        ...pool(40).map(
          (c) => RadioCandidate({
            ...c.song,
            'ytid': 'b${c.song['ytid']}',
          }, level: 2),
        ),
      ], []);
      expect(
        songs.take(10).where((s) => s['artist'] == 'A').length,
        lessThanOrEqualTo(2),
      );
    },
  );
  test(
    'mosaic uses first ten, unique image identities, then expands beyond ten',
    () {
      final songs = [
        for (var i = 0; i < 10; i++)
          {...track(i), 'highResImage': 'https://covers.test/same.jpg'},
        track(11),
        track(12),
        track(13),
      ];
      final session = SongRadioSession(songs, random: Random(4));
      expect(session.artwork, hasLength(4));
      expect(session.artwork.map(radioArtworkIdentity).toSet(), hasLength(4));
      expect(session.artwork, same(session.artwork));
      expect(
        chooseRadioArtwork([track(1), track(2)], random: Random(4)),
        hasLength(2),
      );
      expect(
        chooseRadioArtwork([
          {'ytid': 'bad', 'image': 'file:/bad'},
        ]),
        isEmpty,
      );
      expect(
        radioArtworkIdentity({
          'image': 'https://i.ytimg.com/vi/abcdefghijk/hqdefault.jpg',
        }),
        radioArtworkIdentity({
          'image': 'https://i.ytimg.com/vi/abcdefghijk/maxresdefault.jpg',
        }),
      );
    },
  );
  test('first ten have priority over later distinct covers', () {
    final picks = chooseRadioArtwork([
      for (var i = 1; i < 30; i++) track(i),
    ], random: Random(8));
    expect(picks, hasLength(4));
    expect(
      picks.every(
        (s) => int.parse(s['title'].toString().split(' ').last) <= 10,
      ),
      isTrue,
    );
  });
  test(
    'parallel discography + L1/L2 use one deadline and keep partial results',
    () async {
      final catalog = Catalog();
      final discography = Completer<List<RadioArtistTrack>>();
      var started = false;
      catalog.onDiscography = (_, __) {
        started = true;
        return discography.future;
      };
      catalog.onRelated = (song, _) async {
        expect(started, isTrue);
        return song['ytid'] == seed['ytid']
            ? [track(1), track(2), track(3)]
            : [for (var i = 4; i < 30; i++) track(i)];
      };
      final watch = Stopwatch()..start();
      final session = await SongRadioService(
        catalog,
      ).generate(seed, RadioRequest(budget: const Duration(milliseconds: 100)));
      expect(session, isNotNull);
      expect(session!.songs.length, greaterThan(4));
      expect(catalog.calls, hasLength(4));
      expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
      discography.complete(anchors()); // late completion cannot mutate session
      expect(
        session.songs.where((s) => s['ytid'] == track(100)['ytid']),
        isEmpty,
      );
    },
  );
  test('cancel returns immediately and late results cannot start L2', () async {
    final pending = Completer<List<Map>>();
    final catalog = Catalog(onRelated: (_, __) => pending.future);
    final request = RadioRequest();
    final result = SongRadioService(catalog).generate(seed, request);
    request.cancel();
    expect(await result, isNull);
    pending.complete([track(1)]);
    await Future<void>.delayed(Duration.zero);
    expect(catalog.calls, hasLength(1));
    expect(
      await request.run(() async => throw StateError('must not start')),
      isNull,
    );
  });
  test(
    'rare empty results and failures are non-destructive null results',
    () async {
      expect(
        await SongRadioService(Catalog()).generate(seed, RadioRequest()),
        isNull,
      );
      expect(
        await SongRadioService(
          Catalog(onRelated: (_, __) async => throw StateError('403')),
        ).generate(seed, RadioRequest()),
        isNull,
      );
      final catalog = Catalog();
      expect(
        await SongRadioService(catalog)
            .generate({...seed, 'ytid': 'local:1'}, RadioRequest()),
        isNull,
      );
      expect(catalog.calls, isEmpty);
    },
  );

  group('production discography selection with simulated catalog transport', () {
    Map<String, dynamic> album(String id, int year) => {
      'ytid': id,
      'title': id,
      'year': '$year',
      'artist': 'Seed Artist',
      'list': [track(100 + year, artist: 'Seed Artist')],
    };
    YouTubeRadioCatalog catalog(
      List<MusicAlbum> releases,
      List<String> loads,
    ) => YouTubeRadioCatalog(
      albumIdFor: (_) async => 'same',
      albumFor: (id) async {
        loads.add(id);
        return album(id, {'same': 2020, 'old': 2010, 'new': 2025}[id]!);
      },
      artistsFor: (_) async => [
        const MusicArtist(id: 'artist', name: 'Seed Artist'),
      ],
      profileFor: (_) async => MusicArtistProfile(
        id: 'artist',
        name: 'Seed Artist',
        releases: releases,
      ),
    );
    test(
      'same, strictly older and distinct latest albums loaded, singles ignored',
      () async {
        final loads = <String>[];
        final tracks = await catalog([
          const MusicAlbum('same', 'Seed', year: '2020'),
          const MusicAlbum('old', 'Past', year: '2010'),
          const MusicAlbum('new', 'Latest', year: '2025'),
          const MusicAlbum(
            'single',
            'Single',
            year: '2026',
            type: MusicReleaseType.single,
          ),
        ], loads).discography(seed, RadioRequest());
        expect(tracks.map((t) => t.role), RadioAlbumRole.values);
        expect(loads.toSet(), {'same', 'old', 'new'});
      },
    );
    test(
      'latest equals seed album: exactly two roles, no duplicate release',
      () async {
        final loads = <String>[];
        final tracks = await catalog([
          const MusicAlbum('same', 'Seed', year: '2020'),
          const MusicAlbum('old', 'Past', year: '2010'),
        ], loads).discography(seed, RadioRequest());
        expect(tracks.map((t) => t.role), [
          RadioAlbumRole.same,
          RadioAlbumRole.past,
        ]);
        expect(loads.toSet(), {'same', 'old'});
      },
    );
    test(
      'unknown artist and timed out catalog safely yield no anchor',
      () async {
        var albumLoads = 0;
        final catalog = YouTubeRadioCatalog(
          albumIdFor: (_) async => null,
          artistsFor: (_) async => [],
          albumFor: (_) async {
            albumLoads++;
            return null;
          },
        );
        expect(await catalog.discography(seed, RadioRequest()), isEmpty);
        expect(albumLoads, 0);
        final request = RadioRequest(budget: const Duration(milliseconds: 20));
        final slow = YouTubeRadioCatalog(
          albumIdFor: (_) => Completer<String?>().future,
          artistsFor: (_) => Completer<List<MusicArtist>>().future,
        );
        expect(await slow.discography(seed, request), isEmpty);
      },
    );
  });
}
