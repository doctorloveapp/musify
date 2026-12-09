import 'dart:async';
import 'dart:math';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musify/services/catalog_radio_service.dart';
import 'package:musify/services/song_radio_service.dart';
import 'package:musify/services/youtube_catalog_radio.dart';
import 'package:musify/utilities/track_artwork_candidates.dart';

import 'helpers/catalog_radio_fake.dart';

void main() {
  test('genre launches vary order and membership, prefer fresh candidates and keep every admission rule', () {
    final p = FakeCatalogRadio();
    final variety = GenreRadioVariety();
    for (final g in RadioGenre.values) {
      final source = p.pools[g]!;
      final first = selectGenreBatch(g, source, random: Random(4));
      variety.remember(g, first);
      final next = selectGenreBatch(
        g,
        source,
        random: Random(4),
        recentIds: variety.recentFor(g),
        avoidStartingWith: variety.firstFor(g),
        tasteIds: first.map((s) => '${s['ytid']}').toSet(),
      );
      expect(next.first['ytid'], isNot(first.first['ytid']));
      expect(
        next.where((s) => !variety.recentFor(g).contains(s['ytid'])),
        hasLength(40),
      );
      expect(next.map((s) => s['ytid']).toSet(), hasLength(50));
      expect(
        next.every((s) => source.any((t) => t.song['ytid'] == s['ytid'])),
        true,
      );
      for (var i = 1; i < next.length; i++)
        expect(next[i]['artist'], isNot(next[i - 1]['artist']));
      final small = selectGenreBatch(g, source.take(2), random: Random(2));
      final again = selectGenreBatch(
        g,
        source.take(2),
        random: Random(2),
        avoidStartingWith: '${small.first['ytid']}',
      );
      expect(again.first['ytid'], isNot(small.first['ytid']));
    }
  });
  test('legacy playlist song resolves through the artist page, including Nina Simone catalog aliases', () async {
    const alias = 'UCqj1HtTq76Bo6rBXNwrF5Uw';
    const canonical = 'UCJ-FRbWianyv9q-Ly9whFQQ';
    var pageCalls = 0;
    final page = {
      ...catalogArtist(),
      'title': 'Nina Simone',
      'ytid': canonical,
    };
    final provider = YouTubeCatalogRadio(
      artists: (_) async => [
        {'ytid': alias, 'title': 'Nina Simone', 'isVerifiedArtist': true},
      ],
      artistPage: (name) async {
        expect(name, 'Nina Simone');
        pageCalls++;
        return page;
      },
      profile: (id) async {
        expect(id, alias);
        return page;
      },
    );
    final resolved = await provider.artistForSong({
      'ytid': 'abcdefghijk',
      'title': 'Live recording',
      'artist': 'Nina Simone',
    }, RadioRequest());
    expect(resolved, same(page));
    expect(pageCalls, 1);
    final ambiguous = YouTubeCatalogRadio(
      artists: (_) async => [
        {'ytid': artistA, 'title': 'Artist A'},
        {'ytid': artistB, 'title': 'Artist A'},
      ],
      artistPage: (_) async {
        fail('No guessing among namesakes');
      },
    );
    expect(
      await ambiguous.artistForSong({
        'ytid': 'abcdefghijk',
        'artist': 'Artist A',
      }, RadioRequest()),
      isNull,
    );
  });
  test('all nineteen genres have explicit editorial membership and refills stay within their source', () async {
    expect(RadioGenre.values, hasLength(19));
    final p = FakeCatalogRadio();
    for (final g in RadioGenre.values) {
      final all = p.pools.values.expand((x) => x).toList();
      final initial = selectGenreBatch(g, all);
      expect(initial, hasLength(50), reason: g.name);
      expect(
        initial.every(
          (s) => p.pools[g]!.any((t) => t.song['ytid'] == s['ytid']),
        ),
        true,
      );
      final session = GenreRadioSession(
        genre: g,
        provider: p,
        initial: initial,
      );
      final updates = <List<Map>>[];
      final sub = session.updates.listen(updates.add);
      final batch = await session.refill();
      session.remember(batch);
      await Future<void>.delayed(Duration.zero);
      expect(batch, hasLength(20));
      expect(session.songs, hasLength(70));
      expect(updates.last, hasLength(70));
      expect(session.songs.map((s) => s['ytid']).toSet(), hasLength(70));
      session.cancel();
      await sub.cancel();
    }
  });
  test('artist radio starts from top songs, mixes catalog affinities and keeps returning to artist', () async {
    final provider = FakeCatalogRadio();
    final request = RadioRequest();
    final songs = await ArtistRadioGenerator(provider)
        .generate(request, profile: catalogArtist());
    expect(songs.first['artistId'], artistA);
    expect(songs.length, lessThanOrEqualTo(50));
    expect(songs.any((s) => s['artistId'] != artistA), isTrue);
    expect(songs.last['artistId'], artistA);
    expect(songs.where((s) => s['artistId'] == artistA).length, 10);
    expect(songs.map((s) => s['ytid']).toSet().length, songs.length);
    expect(songs.map(radioRecordingKey).toSet().length, songs.length);
    request.cancel();
  });
  test(
    'missing/unverified artist is rejected; the song is not the sole seed',
    () async {
      final provider = FakeCatalogRadio()..artist = null;
      expect(
        await ArtistRadioGenerator(provider)
            .generate(RadioRequest(), song: catalogSong(999)),
        isEmpty,
      );
      provider.artist = {
        'ytid': 'same name',
        'title': 'Artist A',
        'topSongs': [
          {'song': catalogSong(1)},
        ],
      };
      expect(
        await ArtistRadioGenerator(provider)
            .generate(RadioRequest(), song: catalogSong(999)),
        isEmpty,
      );
    },
  );
  test('Rock and Hard Rock use per-track editorial membership, including refills and same artist', () async {
    final p = FakeCatalogRadio();
    final rock = p.pools[RadioGenre.rock]!,
        hard = p.pools[RadioGenre.hardRock]!;
    final mixed = [...rock, ...hard];
    final first = selectGenreBatch(
      RadioGenre.rock,
      mixed,
      tasteIds: hard.map((s) => '${s.song['ytid']}').toSet(),
    );
    expect(first.length, 50);
    expect(
      first.every((s) => rock.any((t) => t.song['ytid'] == s['ytid'])),
      isTrue,
    );
    final session = GenreRadioSession(
      genre: RadioGenre.rock,
      provider: p,
      initial: first,
    );
    p.pools[RadioGenre.rock] = mixed;
    final refill = await session.refill();
    expect(refill.length, 20);
    expect(
      refill.every((s) => rock.any((t) => t.song['ytid'] == s['ytid'])),
      isTrue,
    );
    expect(
      refill.any((s) => first.any((f) => f['ytid'] == s['ytid'])),
      isFalse,
    );
    final other = selectGenreBatch(RadioGenre.hardRock, mixed);
    expect(
      other.every((s) => hard.any((t) => t.song['ytid'] == s['ytid'])),
      isTrue,
    );
    session.cancel();
  });
  test('insufficient catalog and untrusted/mixed sources never get generic filler; remasters deduplicate', () {
    final source = editorialRadioSources.first;
    final same = catalogSong(1, title: 'Track');
    final result = selectGenreBatch(RadioGenre.rock, [
      GenreTrack(same, source),
      GenreTrack(catalogSong(2, title: 'Track (Remastered)'), source),
      GenreTrack(
        catalogSong(3),
        const GenreSource(RadioGenre.rock, 'Rock', 'Rock mixed', 'VLunknown'),
      ),
      GenreTrack({...catalogSong(4), 'isLive': true}, source),
      GenreTrack({...catalogSong(5), 'ytid': 'local:42'}, source),
    ]);
    expect(result.length, 1);
  });
  test(
    'cancelled refill and Rock to Jazz launch discard late results',
    () async {
      final p = FakeCatalogRadio();
      final delayed = Completer<List<GenreTrack>>();
      p.pending[RadioGenre.rock] = delayed;
      final session = GenreRadioSession(
        genre: RadioGenre.rock,
        provider: p,
        initial: [],
      );
      final future = session.refill();
      session.cancel();
      delayed.complete(p.pools[RadioGenre.rock]);
      expect(await future, isEmpty);
      expect(session.ids, isEmpty);
      final gate = RadioLaunchGate();
      final rock = gate.begin();
      final jazz = gate.begin();
      expect(gate.owns(rock), false);
      expect(gate.owns(jazz), true);
      jazz.cancel();
    },
  );
  test('live artwork falls back to existing thumbnail; local identities never become YouTube URLs', () {
    final live = MediaItem(
      id: 'abcdefghijk',
      title: 'Recorded live',
      artUri: Uri.parse('https://broken.invalid/cover.jpg'),
      extras: const {
        'lowResImage': 'https://i.ytimg.com/vi/abcdefghijk/mqdefault.jpg',
      },
    );
    final urls = trackArtworkCandidates(live);
    expect(urls[1].toString(), live.extras!['lowResImage']);
    expect(urls.toSet().length, urls.length);
    expect(
      trackArtworkCandidates(const MediaItem(id: 'local:42', title: 'local')),
      isEmpty,
    );
  });
}
