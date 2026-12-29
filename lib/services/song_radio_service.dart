import 'dart:async';
import 'dart:math';

import 'package:musify/utilities/song_source.dart';

/// A session-scoped deadline. Timed-out work cannot publish results or start
/// another catalog request; shared YouTube clients are never closed here.
class RadioRequest {
  RadioRequest({
    this.budget = const Duration(seconds: 12),
    this.carSearch = false,
  });
  final Duration budget;
  final _clock = Stopwatch()..start();
  final _cancelled = Completer<void>();
  bool get cancelled => _cancelled.isCompleted;
  Future<void> get whenCancelled => _cancelled.future;
  bool get expired => _clock.elapsed >= budget;
  bool get active => !cancelled && !expired;
  Object? lastFailure;
  // Set only for a car search. Its transport can be closed on cancellation
  // without interrupting the shared music catalog or audio streams.
  final bool carSearch;
  void cancel() {
    if (!cancelled) _cancelled.complete();
  }

  Future<T?> run<T>(Future<T> Function() work) async {
    if (!active) return null;
    final remaining = budget - _clock.elapsed;
    try {
      final result = await Future.any<T?>([
        Future<T>.sync(work).timeout(remaining),
        _cancelled.future.then<T?>((_) => null),
      ]);
      return active ? result : null;
    } catch (error) {
      if (!cancelled) lastFailure = error;
      return null;
    }
  }
}

enum RadioAlbumRole { same, past, latest }

class RadioArtistTrack {
  const RadioArtistTrack(this.song, this.role);
  final Map song;
  final RadioAlbumRole role;
}

abstract class RadioCatalog {
  Future<List<Map>> related(Map song, RadioRequest request);
  Future<List<RadioArtistTrack>> discography(Map seed, RadioRequest request);
}

class RadioCandidate {
  const RadioCandidate(this.song, {this.level = 1, this.rank = 0});
  final Map song;
  final int level, rank;
}

bool canStartSongRadio(Map song) {
  final id = songIdentity(song);
  return id != null &&
      !id.startsWith('local:') &&
      !isDeviceLocalSong(song) &&
      song['isLive'] != true &&
      song['isRadio'] != true &&
      song['source'] != 'radio';
}

String radioArtistKey(Map song) => _words(
  (song['artist']?.toString() ?? '')
      .replaceAll(RegExp(r'\s*-\s*topic$', caseSensitive: false), '')
      .replaceAll(RegExp(r'vevo$', caseSensitive: false), ''),
);

String _words(String text) => text
    .toLowerCase()
    .replaceAll('&amp;', '&')
    .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
    .trim();

/// Comparison only: the displayed title and persisted metadata are untouched.
String radioRecordingKey(Map song) {
  var title = song['title']?.toString() ?? '';
  final artist = radioArtistKey(song);
  final credit = RegExp(r'^(.+?)\s[-–—]\s(.+)$').firstMatch(title);
  if (credit != null && _words(credit.group(1)!) == artist) {
    title = credit.group(2)!;
  }
  title = title.replaceAll(
    RegExp(
      r'[\(\[][^\(\)\[\]]*\b(?:live|acoustic|remaster(?:ed)?|official|lyrics?|audio|visuali[sz]er)\b[^\(\)\[\]]*[\)\]]',
      caseSensitive: false,
    ),
    '',
  );
  title = title.replaceAll(
    RegExp(
      r'\s*[-–—|]\s*(?:(?:\d{4}\s+)?remaster(?:ed)?|live|acoustic|official(?:\s+(?:music|video|audio))*|lyrics?)(?:\s.*)?$',
      caseSensitive: false,
    ),
    '',
  );
  final normalized = _words(title);
  return artist.isEmpty || normalized.isEmpty
      ? 'id:${songIdentity(song)}'
      : '$artist|$normalized';
}

bool validRadioCandidate(Map song) {
  if (!canStartSongRadio(song) || song['radioMusicVerified'] == false)
    return false;
  final raw = song['duration'];
  final seconds = raw is num ? raw.toDouble() : double.tryParse('$raw');
  return seconds == null || (seconds >= 30 && seconds <= 15 * 60);
}

List<Map> rankRadioSongs(
  Map seed,
  Iterable<RadioCandidate> candidates,
  Iterable<RadioArtistTrack> artistTracks, {
  Set<String> tasteIds = const {},
}) {
  final ids = <String>{songIdentity(seed)!};
  final recordings = <String>{radioRecordingKey(seed)};
  bool take(Map song) =>
      validRadioCandidate(song) &&
      !ids.contains(songIdentity(song)) &&
      !recordings.contains(radioRecordingKey(song));
  void remember(Map song) {
    ids.add(songIdentity(song)!);
    recordings.add(radioRecordingKey(song));
  }

  final seedArtist = radioArtistKey(seed);
  final reserved = <Map>[];
  for (final role in RadioAlbumRole.values) {
    for (final track in artistTracks.where((t) => t.role == role)) {
      if (seedArtist.isNotEmpty &&
          radioArtistKey(track.song) == seedArtist &&
          take(track.song)) {
        reserved.add(Map.from(track.song));
        remember(track.song);
        break;
      }
    }
  }
  double score(RadioCandidate c) =>
      (c.level == 1 ? 1000 : 100) -
      c.rank +
      (tasteIds.contains(songIdentity(c.song)) ? 1.5 : 0);
  final sorted = candidates.toList()
    ..sort((a, b) => score(b).compareTo(score(a)));
  final pool = <Map>[];
  for (final candidate in sorted) {
    if (take(candidate.song)) {
      pool.add(Map.from(candidate.song));
      remember(candidate.song);
    }
  }
  final result = <Map>[Map.from(seed)];
  final earlyArtists = <String, int>{seedArtist: 1};
  const slots = [21, 25, 29];
  while (result.length < 50 && (pool.isNotEmpty || reserved.isNotEmpty)) {
    final position = result.length + 1;
    final previous = radioArtistKey(result.last);
    if (slots.contains(position) &&
        reserved.isNotEmpty &&
        previous != seedArtist) {
      result.add(reserved.removeAt(0));
      continue;
    }
    final beforeReserved = reserved.isNotEmpty && slots.contains(position + 1);
    int choose({bool cap = true}) => pool.indexWhere((song) {
      final artist = radioArtistKey(song);
      return (artist.isEmpty || artist != previous) &&
          (!beforeReserved || artist != seedArtist) &&
          (!cap || position > 10 || (earlyArtists[artist] ?? 0) < 2);
    });
    var index = choose();
    if (index < 0) index = choose(cap: false);
    if (index < 0) {
      // Short/rare catalogs cannot promise slots 20–30. Still never fabricate
      // unrelated filler or place two known equal artists next to each other.
      if (reserved.isNotEmpty && previous != seedArtist) {
        result.add(reserved.removeAt(0));
        continue;
      }
      break;
    }
    final song = pool.removeAt(index);
    result.add(song);
    final artist = radioArtistKey(song);
    earlyArtists[artist] = (earlyArtists[artist] ?? 0) + 1;
  }
  return List.unmodifiable(result.map(Map.unmodifiable));
}

String? radioArtworkIdentity(Map song) {
  for (final key in ['highResImage', 'image', 'lowResImage']) {
    final uri = Uri.tryParse(song[key]?.toString().trim() ?? '');
    if (uri == null ||
        !['https', 'http'].contains(uri.scheme) ||
        uri.host.isEmpty)
      continue;
    if (uri.host.endsWith('ytimg.com')) {
      final parts = uri.pathSegments;
      if (parts.length >= 2 && ['vi', 'vi_webp'].contains(parts.first)) {
        return 'youtube-cover:${parts[1]}';
      }
    }
    return '${uri.host.toLowerCase()}${uri.path.split('=w').first}';
  }
  return null;
}

List<Map> chooseRadioArtwork(List<Map> songs, {Random? random}) {
  final used = <String>{};
  final selected = <Map>[];
  final rng = random ?? Random();
  for (final group in [songs.take(10), songs.skip(10)]) {
    final shuffled = group.toList()..shuffle(rng);
    for (final song in shuffled) {
      final artwork = radioArtworkIdentity(song);
      if (artwork != null && used.add(artwork)) selected.add(song);
      if (selected.length == 4) return List.unmodifiable(selected);
    }
  }
  return List.unmodifiable(selected);
}

class SongRadioSession {
  SongRadioSession(List<Map> tracks, {Random? random, Map? seed})
    : songs = List.unmodifiable(tracks.map(Map.unmodifiable)),
      _seed = seed == null ? null : Map.unmodifiable(seed),
      artwork = chooseRadioArtwork(tracks, random: random);
  final List<Map> songs, artwork;
  final Map? _seed;
  Map get seed => _seed ?? songs.first;
}

class SongRadioService {
  SongRadioService(this.catalog);
  final RadioCatalog catalog;

  Future<SongRadioSession?> generate(
    Map seed,
    RadioRequest request, {
    Set<String> tasteIds = const {},
  }) async {
    if (!canStartSongRadio(seed) || !request.active) return null;
    final candidates = <RadioCandidate>[];
    final discography = request.run(() => catalog.discography(seed, request));
    final direct = await request.run(() => catalog.related(seed, request));
    if (request.cancelled) return null;
    final first = direct ?? const <Map>[];
    for (final (rank, song) in first.indexed) {
      candidates.add(RadioCandidate(song, rank: rank));
    }
    // Expand only as needed: groups of three L1 seeds, at most nine, all
    // sharing the same absolute deadline. Never drift into a third level.
    final expansionSeeds = rankRadioSongs(
      seed,
      candidates,
      const [],
    ).skip(1).take(9).toList();
    for (var start = 0; start < expansionSeeds.length; start += 3) {
      if (!request.active ||
          rankRadioSongs(seed, candidates, const []).length >= 50)
        break;
      final expanded = await Future.wait([
        for (final song in expansionSeeds.skip(start).take(3))
          request.run(() => catalog.related(song, request)),
      ]);
      for (final page in expanded) {
        for (final (rank, song) in (page ?? const <Map>[]).indexed) {
          candidates.add(RadioCandidate(song, level: 2, rank: rank));
        }
      }
    }
    final special = await discography;
    if (request.cancelled) return null;
    final tracks = rankRadioSongs(
      seed,
      candidates,
      special ?? const [],
      tasteIds: tasteIds,
    );
    // A seed alone is not a generated radio. Caller keeps its current queue.
    return tracks.length > 1 ? SongRadioSession(tracks) : null;
  }
}
