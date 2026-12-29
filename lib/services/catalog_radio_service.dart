import 'dart:async';
import 'dart:math';

import 'package:musify/services/song_radio_service.dart';
import 'package:musify/utilities/song_source.dart';

enum RadioGenre {
  pop,
  popItaliano,
  rock,
  hardRock,
  metal,
  cantautori,
  punk,
  rap,
  rnb,
  dance,
  house,
  funky,
  reggaeton,
  reggae,
  jazz,
  blues,
  classical,
  soundtrack,
  country,
}

enum RadioGenreGroup { mainstream, rhythm, atmosphere }

extension RadioGenreLabel on RadioGenre {
  RadioGenreGroup get group => index < 7
      ? RadioGenreGroup.mainstream
      : index < 14
      ? RadioGenreGroup.rhythm
      : RadioGenreGroup.atmosphere;
  String get label => switch (this) {
    RadioGenre.pop => 'Pop',
    RadioGenre.popItaliano => 'Pop Italiano',
    RadioGenre.rock => 'Rock',
    RadioGenre.hardRock => 'Hard Rock',
    RadioGenre.metal => 'Metal',
    RadioGenre.cantautori => 'Cantautori',
    RadioGenre.punk => 'Punk',
    RadioGenre.rap => 'Rap',
    RadioGenre.rnb => 'R&B',
    RadioGenre.dance => 'Dance',
    RadioGenre.house => 'House',
    RadioGenre.funky => 'Funky',
    RadioGenre.reggaeton => 'Reggaeton',
    RadioGenre.reggae => 'Reggae',
    RadioGenre.jazz => 'Jazz',
    RadioGenre.blues => 'Blues',
    RadioGenre.classical => 'Musica Classica',
    RadioGenre.soundtrack => 'Colonne Sonore / Soundtrack',
    RadioGenre.country => 'Country',
  };
}

class GenreSource {
  const GenreSource(this.genre, this.category, this.title, this.id);
  final RadioGenre genre;
  final String category, title, id;
}

/// Explicit, audited editorial collections, never a keyword search result.
const editorialRadioSources = [
  GenreSource(
    RadioGenre.rock,
    'Rock',
    'Rock Hits',
    'VLRDCLAK5uy_nLtxizvEMkzYQUrA-bFf6MnBeR4bGYWUQ',
  ),
  GenreSource(
    RadioGenre.rock,
    'Rock',
    "Classic Rock's Greatest Hits",
    'VLRDCLAK5uy_nZiG9ehz_MQoWQxY5yElsLHCcG0tv9PRg',
  ),
  GenreSource(
    RadioGenre.hardRock,
    'Rock',
    'Hard Rock',
    'VLRDCLAK5uy_lS6GrniXk1dG8pfexKxJPdN7WSYK61l5w',
  ),
  GenreSource(
    RadioGenre.hardRock,
    'Rock',
    'Essential Hard Rock',
    'VLRDCLAK5uy_k6CicQMBYujmwL9DB5xBripE9EfgeKpHM',
  ),
  GenreSource(
    RadioGenre.jazz,
    'Jazz',
    'Essential Jazz',
    'VLRDCLAK5uy_m7EF_vYZXBhXNuduyXmhT00DYapc8cobs',
  ),
  GenreSource(
    RadioGenre.pop,
    'Pop',
    'Pop Hits',
    'VLRDCLAK5uy_nSq67AJ2d75MFNJ3j_4ClEtSgC-opBM84',
  ),
  GenreSource(
    RadioGenre.pop,
    'Pop',
    "Pop's Biggest Hits",
    'VLRDCLAK5uy_nmS3YoxSwVVQk9lEQJ0UX4ZCjXsW_psU8',
  ),
  GenreSource(
    RadioGenre.popItaliano,
    'Editorial',
    'Italian Pop Hits',
    'VLRDCLAK5uy_ln-TybP1LA9wDmD21Xd2wOPuVYd3kZJYA',
  ),
  GenreSource(
    RadioGenre.popItaliano,
    'Decades',
    '10s Italian Pop',
    'VLRDCLAK5uy_nf2rf4dxmZYuavgaxHGylY1idHd49DnIs',
  ),
  GenreSource(
    RadioGenre.metal,
    'Metal',
    'Essential Heavy Metal',
    'VLRDCLAK5uy_lhO-w4BZWObj7daKVuBz_A2wORvjyBCZU',
  ),
  GenreSource(
    RadioGenre.metal,
    'Metal',
    'Metal Hits',
    'VLRDCLAK5uy_nbgFAZAHrA9Wh3i9EGZFjFpBMuJNN_9mU',
  ),
  GenreSource(
    RadioGenre.cantautori,
    'Editorial',
    'Italian Singer-Songwriters',
    'VLRDCLAK5uy_mazzQPp7KJMrcpdEow1RT4XCNinORA3h4',
  ),
  GenreSource(
    RadioGenre.punk,
    'Rock',
    "'10s Punk",
    'VLRDCLAK5uy_lhiHzH9fy-2CZoXQ-8D1_R5M_yf54ltuE',
  ),
  GenreSource(
    RadioGenre.punk,
    'Editorial',
    "'90s Pop-Punk",
    'VLRDCLAK5uy_kPjcoqujX4nTKs3YhCKNIZtS67cICOsYc',
  ),
  GenreSource(
    RadioGenre.rap,
    'Hip-hop',
    'Hip-Hop Classics',
    'VLRDCLAK5uy_kP2172rQNb3KFXz880xp6M98R_ME5CIKA',
  ),
  GenreSource(
    RadioGenre.rap,
    'Hip-hop',
    'Street Rap',
    'VLRDCLAK5uy_mVTPKuxOCw9lTge4lfOCcFyzG5S6Xllp4',
  ),
  GenreSource(
    RadioGenre.rnb,
    'R&B & soul',
    'Biggest R&B Hits',
    'VLRDCLAK5uy_kEtrQFmd2q44rtlNH5ukTHmda2jzWkwO0',
  ),
  GenreSource(
    RadioGenre.rnb,
    'R&B & soul',
    "Essential '90s R&B",
    'VLRDCLAK5uy_ne3DJMol0EVIfwcuZnx2hQak0q6EbeBlY',
  ),
  GenreSource(
    RadioGenre.dance,
    'Dance & electronic',
    'Dance Hits',
    'VLRDCLAK5uy_k6PkYWus1Mt-aKrbb0Ne8SkA2BgAk1Yy4',
  ),
  GenreSource(
    RadioGenre.dance,
    'Dance & electronic',
    'EDM Anthems',
    'VLRDCLAK5uy_k8M88-3MJRUSCbipYWLH5socYNhDI06Sc',
  ),
  GenreSource(
    RadioGenre.house,
    'Dance & electronic',
    'House Music 2026',
    'VLRDCLAK5uy_kLwgLlrxA4-_EchctXgTyHR4rwRaRv1wk',
  ),
  GenreSource(
    RadioGenre.house,
    'Dance & electronic',
    'House Music Deep Dive',
    'VLRDCLAK5uy_mJYuU4vvhUKe2eFm2oJ57gWwZA4KiXZGI',
  ),
  GenreSource(
    RadioGenre.funky,
    'Editorial',
    'Old-School Funk',
    'VLRDCLAK5uy_mrynfAqqTzblL7eNzOmiG3OCLKl1xblJY',
  ),
  GenreSource(
    RadioGenre.reggaeton,
    'Latin',
    'Reggaeton Essential Hits',
    'VLRDCLAK5uy_mFaoBNPmTUVcY51UGFuAYedXv4kXuqg5M',
  ),
  GenreSource(
    RadioGenre.reggaeton,
    'Latin',
    'Hot Reggaeton',
    'VLRDCLAK5uy_kV0Nh-OIcnh8LppyiFE4lhhWZEvaPQEOY',
  ),
  GenreSource(
    RadioGenre.reggae,
    'Reggae & caribbean',
    'Essential Reggae',
    'VLRDCLAK5uy_lheErTnEXzx41DFOdllzXH0qFOH6I6rbo',
  ),
  GenreSource(
    RadioGenre.blues,
    'Blues',
    'Classic Chicago Blues',
    'VLRDCLAK5uy_ljVba2Q-nrSeVsdpsZDeZAFwlIu-yPOsc',
  ),
  GenreSource(
    RadioGenre.blues,
    'Blues',
    'Electric Blues',
    'VLRDCLAK5uy_m3HzvijoJyqNDV4v6NfYNwpSXLvznIXzg',
  ),
  GenreSource(
    RadioGenre.classical,
    'Classical',
    'Essential Classical',
    'VLRDCLAK5uy_mv1P2oVguxLCIDXavV-jcDG1lQyukfSpo',
  ),
  GenreSource(
    RadioGenre.classical,
    'Classical',
    'Classical Solo Piano',
    'VLRDCLAK5uy_kmK1aMjb7sJ6eWV95Co02JwJJmdi0z05M',
  ),
  GenreSource(
    RadioGenre.soundtrack,
    'Soundtracks & musicals',
    'Soundtrack Hits',
    'VLRDCLAK5uy_nixo3rhrzllo_TPCR0bOGV_Sw-dZdkuHU',
  ),
  GenreSource(
    RadioGenre.country,
    'Country & Americana',
    'Country Hits',
    'VLRDCLAK5uy_lrj9qy29eJKUUvkLFw56PiEHq07rDHwkU',
  ),
  GenreSource(
    RadioGenre.country,
    'Country & Americana',
    'Country Icons',
    'VLRDCLAK5uy_nJcxweTayTvF_AN_rriahrOCdGV086QfY',
  ),
];

class GenreTrack {
  const GenreTrack(this.song, this.source);
  final Map song;
  final GenreSource source;
}

bool verifiedGenreTrack(GenreTrack track, RadioGenre genre) =>
    track.source.genre == genre &&
    editorialRadioSources.any(
      (s) =>
          s.genre == genre &&
          s.id == track.source.id &&
          s.title == track.source.title &&
          s.category == track.source.category,
    ) &&
    validRadioCandidate(track.song);

List<Map> selectGenreBatch(
  RadioGenre genre,
  Iterable<GenreTrack> tracks, {
  Set<String> seenIds = const {},
  Set<String> seenRecordings = const {},
  Set<String> tasteIds = const {},
  int limit = 50,
  String? previousArtist,
  Set<String> recentIds = const {},
  String? avoidStartingWith,
  Random? random,
}) {
  final ids = {...seenIds}, recordings = {...seenRecordings};
  final pool = <Map>[];
  for (final track in tracks) {
    final song = track.song, id = songIdentity(track.song);
    if (!verifiedGenreTrack(track, genre) ||
        id == null ||
        !ids.add(id) ||
        !recordings.add(radioRecordingKey(song)))
      continue;
    pool.add(Map.from(song));
  }
  // Shuffle only admitted music, before ranking. Recent sessions receive a
  // stronger penalty than the light preference boost, keeping discovery fresh.
  pool.shuffle(random ?? Random());
  int score(Map song) =>
      (tasteIds.contains(songIdentity(song)) ? 1 : 0) -
      (recentIds.contains(songIdentity(song)) ? 2 : 0);
  pool.sort((a, b) => score(b).compareTo(score(a)));
  final result = <Map>[];
  var last = previousArtist;
  while (pool.isNotEmpty && result.length < limit) {
    final different = pool.indexWhere(
      (s) =>
          radioArtistKey(s) != last &&
          (result.isNotEmpty || songIdentity(s) != avoidStartingWith),
    );
    final song = pool.removeAt(different < 0 ? 0 : different);
    result.add(song);
    last = radioArtistKey(song);
  }
  return result;
}

/// Bounded, session-only variety memory: no Hive data or library order changes.
class GenreRadioVariety {
  final _recent = <RadioGenre, Set<String>>{};
  final _first = <RadioGenre, String>{};
  Set<String> recentFor(RadioGenre genre) => _recent[genre] ?? const {};
  String? firstFor(RadioGenre genre) => _first[genre];
  void remember(RadioGenre genre, List<Map> songs) {
    _recent[genre] = songs
        .take(50)
        .map(songIdentity)
        .whereType<String>()
        .toSet();
    if (songs.isNotEmpty) {
      final id = songIdentity(songs.first);
      if (id != null) _first[genre] = id;
    }
  }
}

abstract class CatalogRadioProvider {
  Future<Map?> artistForSong(Map song, RadioRequest request);
  Future<Map?> artistProfile(String id, RadioRequest request);
  Future<List<Map>> related(Map song, RadioRequest request);
  Future<List<GenreSource>> genreSources(RadioRequest request);
  Future<List<GenreTrack>> genreTracks(RadioGenre genre, RadioRequest request);
}

List<Map> artistTopSongs(Map profile) => [
  for (final entry
      in (profile['topSongs'] as List? ?? const []).whereType<Map>())
    if (entry['song'] is Map && validRadioCandidate(entry['song']))
      {
        ...entry['song'] as Map,
        'artistId': profile['ytid'],
        'radioMusicVerified': true,
      },
];

/// IDs from the catalog are mandatory. Names and uploader channels cannot
/// disambiguate namesakes. The provider verifies the artist before this stage.
class ArtistRadioGenerator {
  ArtistRadioGenerator(this.provider);
  final CatalogRadioProvider provider;
  Future<List<Map>> generate(
    RadioRequest request, {
    Map? profile,
    Map? song,
  }) async {
    profile ??= song == null
        ? null
        : await provider.artistForSong(song, request);
    if (profile == null ||
        profile['isVerifiedArtist'] != true ||
        !RegExp(r'^UC[A-Za-z0-9_-]{22}$').hasMatch('${profile['ytid']}'))
      return [];
    final own = artistTopSongs(profile);
    if (own.length < 2) return [];
    final relatedIds = <String>{
      for (final a
          in (profile['relatedArtists'] as List? ?? const []).whereType<Map>())
        if (a['isVerifiedArtist'] == true && a['ytid'] is String) a['ytid'],
    };
    final branches = await Future.wait([
      for (final seed in own.take(3)) provider.related(seed, request),
      for (final id in relatedIds.take(2))
        () async {
          final p = await provider.artistProfile(id, request);
          return p == null ? <Map>[] : artistTopSongs(p);
        }(),
    ]);
    if (request.cancelled) return [];
    final ids = <String>{}, records = <String>{};
    bool take(Map s) =>
        validRadioCandidate(s) &&
        ids.add(songIdentity(s)!) &&
        records.add(radioRecordingKey(s));
    final home = own.where(take).take(16).toList();
    final away = branches
        .expand((b) => b)
        .where(
          (s) =>
              s['artistId'] != profile!['ytid'] &&
              radioArtistKey(s) != radioArtistKey({'artist': profile['title']}),
        )
        .where(take)
        .take(min(50 - home.length, home.length * 3))
        .toList();
    if (home.length < 2 || away.isEmpty) return [];
    // Distribute the chosen artist across the entire session, not only its start.
    final total = home.length + away.length;
    final slots = {
      for (var i = 0; i < home.length; i++)
        (i * (total - 1) / (home.length - 1)).round(),
    };
    final result = <Map>[];
    for (var i = 0; i < total; i++) {
      final pool = slots.contains(i) ? home : away;
      final previous = result.isEmpty ? '' : radioArtistKey(result.last);
      final next = pool.indexWhere((s) => radioArtistKey(s) != previous);
      result.add(pool.removeAt(next < 0 ? 0 : next));
    }
    return result;
  }
}

/// A separate genre lifetime, also used by every refill. The handler supplies
/// identity/generation guards before publishing any asynchronous result.
class GenreRadioSession {
  GenreRadioSession({
    required this.genre,
    required this.provider,
    required List<Map> initial,
    this.tasteIds = const {},
  }) {
    remember(initial);
  }
  final RadioGenre genre;
  final CatalogRadioProvider provider;
  final Set<String> tasteIds;
  final ids = <String>{}, recordings = <String>{};
  final _songs = <Map>[];
  final _updates = StreamController<List<Map>>.broadcast();
  List<Map> get songs => List.unmodifiable(_songs);
  Stream<List<Map>> get updates => _updates.stream;
  bool cancelled = false, exhausted = false;
  Future<List<Map>>? _pending;
  RadioRequest? _request;
  String? _lastArtist;
  void remember(List<Map> songs) {
    _songs.addAll(songs.map(Map.unmodifiable));
    for (final s in songs) {
      if (songIdentity(s) case final id?) ids.add(id);
      recordings.add(radioRecordingKey(s));
      _lastArtist = radioArtistKey(s);
    }
    if (!_updates.isClosed) _updates.add(this.songs);
  }

  /// Keep rejected candidates in the seen sets so refill cannot add them back.
  void discardOpeningTracks(int count) {
    if (count == 0) return;
    _songs.removeRange(0, count);
    if (!_updates.isClosed) _updates.add(songs);
  }

  void cancel() {
    cancelled = true;
    _request?.cancel();
    if (!_updates.isClosed) unawaited(_updates.close());
  }

  Future<List<Map>> refill() {
    if (cancelled || exhausted) return Future.value([]);
    return _pending ??= _refill().whenComplete(() {
      _pending = null;
    });
  }

  Future<List<Map>> _refill() async {
    final request = _request = RadioRequest();
    try {
      final tracks = await request.run(
        () => provider.genreTracks(genre, request),
      );
      if (cancelled || request.cancelled) return [];
      final batch = selectGenreBatch(
        genre,
        tracks ?? [],
        seenIds: ids,
        seenRecordings: recordings,
        tasteIds: tasteIds,
        limit: 20,
        previousArtist: _lastArtist,
      );
      if (batch.isEmpty) exhausted = true;
      return batch;
    } catch (_) {
      // Stop cleanly instead of substituting generic recommendations.
      exhausted = true;
      return [];
    } finally {
      request.cancel();
    }
  }
}

/// Shared launch sequencing: a later choice revokes earlier work immediately.
class RadioLaunchGate {
  RadioRequest? _current;
  RadioRequest begin({
    Duration budget = const Duration(seconds: 18),
    bool carSearch = false,
  }) {
    _current?.cancel();
    return _current = RadioRequest(budget: budget, carSearch: carSearch);
  }

  bool owns(RadioRequest request) =>
      identical(_current, request) && !request.cancelled;
}
