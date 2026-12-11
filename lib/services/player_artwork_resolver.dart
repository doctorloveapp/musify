import 'dart:async';
import 'dart:convert';

import 'package:audio_service/audio_service.dart';
import 'package:crypto/crypto.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:musify/services/data_manager.dart';
import 'package:musify/services/lyrics/lyrics_query.dart' show foldDiacritics;

class PlayerArtworkCandidate {
  const PlayerArtworkCandidate({
    required this.title,
    required this.artist,
    required this.url,
    this.album,
    this.seconds,
  });
  final String title, artist;
  final Uri url;
  final String? album;
  final double? seconds;
}

typedef PlayerArtworkLookup = Future<List<PlayerArtworkCandidate>> Function(
  MediaItem track,
);
typedef PlayerArtworkRead = Future<Map?> Function(String key);
typedef PlayerArtworkWrite = Future<void> Function(String key, Map value);

class PlayerArtworkSelection {
  const PlayerArtworkSelection(this.identity, this.url);
  final String identity;
  final Uri url;
}

/// A visible thumbnail owns a lease; leaving the viewport cancels queued work.
class PlayerArtworkRequest {
  PlayerArtworkRequest(this.result, this.cancel);
  final Future<Uri?> result;
  final void Function() cancel;
}

class _ArtworkWork {
  _ArtworkWork(this.track);
  final MediaItem track;
  final completion = Completer<Uri?>();
  int readers = 0;
  bool priority = false;
  bool started = false;
}

/// Mobile presentation only. Never changes MediaItem, audio sources, the
/// library's artwork or Android Auto. All provider lookups are public and require no login.
class PlayerArtworkResolver {
  PlayerArtworkResolver({
    PlayerArtworkLookup? apple,
    PlayerArtworkLookup? deezer,
    PlayerArtworkLookup? spotify,
    PlayerArtworkLookup? youtube,
    PlayerArtworkRead? read,
    PlayerArtworkWrite? write,
    DateTime Function()? now,
    this.timeout = const Duration(seconds: 6),
  }) : _apple = apple ?? fetchApple,
       _deezer = deezer ?? fetchDeezer,
       _spotify = spotify ?? fetchSpotify,
       _youtube = youtube ?? fetchYouTube,
       _read = read ?? _readCache,
       _peekHive = read == null,
       _write = write ?? _writeCache,
       _now = now ?? DateTime.now;

  static final instance = PlayerArtworkResolver();
  final PlayerArtworkLookup _apple, _deezer, _spotify, _youtube;
  final PlayerArtworkRead _read;
  final bool _peekHive;
  final PlayerArtworkWrite _write;
  final DateTime Function() _now;
  final Duration timeout;
  final _memory = <String, Map>{};
  final _pending = <String, _ArtworkWork>{};
  final _waiting = <_ArtworkWork>[];
  int _active = 0;
  final _selected = <String, Map>{};
  final _updates = StreamController<PlayerArtworkSelection>.broadcast(
    sync: true,
  );
  Stream<PlayerArtworkSelection> get updates => _updates.stream;

  static String identity(MediaItem track) =>
      (track.extras?['ytid'] ?? track.id).toString();
  static String _selectionKey(MediaItem track) =>
      'player_artwork_selection_${sha256.convert(utf8.encode(identity(track)))}';

  void _publish(MediaItem track, Uri url, Map record) {
    final id = identity(track);
    final changed = _selected.remove(id)?['url'] != url.toString();
    _selected[id] = record;
    while (_selected.length > 512) {
      _selected.remove(_selected.keys.first);
    }
    if (changed) _updates.add(PlayerArtworkSelection(id, url));
    unawaited(_safe(() => _write(_selectionKey(track), record)));
  }

  /// Read-only artwork reuse for visible list rows. Never calls any provider.
  Future<Uri?> cachedArtwork(MediaItem track) async {
    if (protectedArtwork(track)) return null;
    final existing = peekArtwork(track);
    if (existing != null) return existing;
    for (final key in [
      _selectionKey(track),
      keyFor(track),
      keyFor(track).replaceFirst('_v2_', '_v1_'),
    ]) {
      final record = await _safe<Map?>(() => _read(key));
      // A player lookup may finish while this disk read is pending.
      final newest = peekArtwork(track);
      if (newest != null) return newest;
      if (record == null || record['at'] is! int || record['url'] is! String)
        continue;
      final uri = Uri.tryParse(record['url']);
      if (_fresh(record) && validCover(uri)) {
        _publish(track, uri!, record);
        return uri;
      }
    }
    return null;
  }

  static bool protectedArtwork(MediaItem track) =>
      (track.artUri != null &&
          !{'http', 'https'}.contains(track.artUri!.scheme)) ||
      track.id.startsWith('local:') ||
      (track.extras?['ytid'] ?? track.id).toString().startsWith('local:') ||
      track.extras?['source'] == 'local-device' ||
      track.extras?['isRadio'] == true ||
      track.extras?['isLive'] == true ||
      track.extras?['customArtwork'] == true;

  static String keyFor(MediaItem t) =>
      'player_album_art_v2_${sha256.convert(utf8.encode(jsonEncode([t.extras?['ytid'] ?? t.id, t.title, t.artist, t.album, t.extras?['albumId'], t.duration?.inSeconds])))}';

  bool _fresh(Map? record) {
    if (record == null || record['at'] is! int) return false;
    final age = _now().millisecondsSinceEpoch - (record['at'] as int);
    final ttl = record['url'] == null
        ? const Duration(minutes: 5)
        : const Duration(days: 30);
    return age >= 0 && age < ttl.inMilliseconds;
  }

  /// Synchronous first-frame reuse; no disk or network and no stale URL flash.
  Uri? peekArtwork(MediaItem track) {
    if (protectedArtwork(track)) return null;
    var record = _selected[identity(track)];
    // Hive has already loaded this box into RAM before the UI starts. Reading
    // this single record synchronously avoids a blank first frame after restart.
    if (!_fresh(record) && _peekHive && Hive.isBoxOpen('cache')) {
      final saved = Hive.box('cache').get(_selectionKey(track));
      if (saved is Map && _fresh(saved)) record = saved;
    }
    if (!_fresh(record)) return null;
    final uri = Uri.tryParse(record!['url']?.toString() ?? '');
    return validCover(uri) ? uri : null;
  }

  static bool _eligible(MediaItem track, bool online) =>
      online &&
      !protectedArtwork(track) &&
      cleanArtist(track.artist ?? '').isNotEmpty &&
      track.title.trim().isNotEmpty;

  Future<Uri?> resolve(MediaItem track, {bool online = true}) {
    if (!_eligible(track, online)) return Future.value();
    final cached = peekArtwork(track);
    if (cached != null) return Future.value(cached);
    return _enqueue(track, priority: true).completion.future;
  }

  PlayerArtworkRequest requestThumbnail(MediaItem track, {bool online = true}) {
    if (!_eligible(track, online))
      return PlayerArtworkRequest(Future.value(), () {});
    final cached = peekArtwork(track);
    if (cached != null)
      return PlayerArtworkRequest(Future.value(cached), () {});
    final work = _enqueue(track);
    work.readers++;
    var cancelled = false;
    return PlayerArtworkRequest(work.completion.future, () {
      if (cancelled) return;
      cancelled = true;
      work.readers--;
      if (!work.started && !work.priority && work.readers == 0) {
        _waiting.remove(work);
        _pending.remove(identity(work.track));
        work.completion.complete(null);
      }
    });
  }

  _ArtworkWork _enqueue(MediaItem track, {bool priority = false}) {
    final id = identity(track);
    final work = _pending.putIfAbsent(id, () {
      final created = _ArtworkWork(track);
      _waiting.add(created);
      return created;
    });
    if (priority) {
      work.priority = true;
      if (!work.started) {
        _waiting
          ..remove(work)
          ..insert(0, work);
      }
    }
    scheduleMicrotask(_drain);
    return work;
  }

  void _drain() {
    // Never discard a visible row just because both lookup slots are occupied.
    while (_active < 2 && _waiting.isNotEmpty) {
      final work = _waiting.removeAt(0)..started = true;
      _active++;
      unawaited(() async {
        Uri? result;
        try {
          result = await _resolve(keyFor(work.track), work.track);
        } catch (_) {
          // Artwork cannot fail playback or navigation.
        } finally {
          _active--;
          _pending.remove(identity(work.track));
          work.completion.complete(result);
          _drain();
        }
      }());
    }
  }

  Future<Uri?> _resolve(String key, MediaItem track) async {
    final selectionKey = _selectionKey(track);
    var record = _memory.remove(selectionKey);
    record ??= await _safe<Map?>(() => _read(selectionKey));
    if (!_fresh(record)) {
      record = _memory.remove(key);
      record ??= await _safe<Map?>(() => _read(key));
    }
    // Keep successful artwork already saved by v1. Only its negative results
    // must be reconsidered now that additional catalogs are available.
    if (record == null) {
      final previous = await _safe<Map?>(
        () => _read(key.replaceFirst('_v2_', '_v1_')),
      );
      if (previous?['url'] != null) record = previous;
    }
    if (_fresh(record)) {
      _remember(key, record!);
      final url = Uri.tryParse(record['url']?.toString() ?? '');
      if (validCover(url)) {
        _publish(track, url!, record);
        return url;
      }
      return null;
    }
    Uri? result;
    {
      // Resolve in parallel, consuming results in the fixed source order.
      final apple = _safe(() => _apple(track));
      final deezer = _safe(() => _deezer(track));
      final spotify = _safe(() => _spotify(track));
      final youtube = _safe(() => _youtube(track));
      for (final operation in [apple, deezer, spotify, youtube]) {
        final candidates = await operation;
        for (final candidate
            in candidates ?? const <PlayerArtworkCandidate>[]) {
          if (matches(track, candidate) && validCover(candidate.url)) {
            result = candidate.url;
            break;
          }
        }
        if (result != null) break;
      }
    }
    final saved = {
      'url': result?.toString(),
      'at': _now().millisecondsSinceEpoch,
    };
    _remember(key, saved);
    _remember(selectionKey, saved);
    if (result != null) {
      _publish(track, result, saved);
    } else {
      await _safe(() => _write(selectionKey, saved));
    }
    await _safe(() => _write(key, saved));
    return result;
  }

  void _remember(String key, Map value) {
    _memory[key] = value;
    while (_memory.length > 200) {
      _memory.remove(_memory.keys.first);
    }
  }

  Future<T?> _safe<T>(Future<T> Function() action) async {
    try {
      return await action().timeout(timeout);
    } catch (_) {
      return null;
    }
  }

  static String cleanArtist(String value) => value
      .replaceAll(
        RegExp(r'\s*-\s*topic\s*$|\s*vevo\s*$', caseSensitive: false),
        '',
      )
      .trim();

  static String _title(MediaItem t) {
    var title = t.title.split(RegExp(r'\s+[|]\s*')).first;
    title = title.replaceAll(
      RegExp(
        r'\s*[\(\[]\s*(?:feat\.?|ft\.?|featuring|with)\s+[^\)\]]*[\)\]]',
        caseSensitive: false,
      ),
      '',
    );
    final artist = cleanArtist(t.artist ?? '');
    if (artist.isNotEmpty &&
        title.toLowerCase().startsWith('${artist.toLowerCase()} - ')) {
      title = title.substring(artist.length + 3);
    }
    return title
        .replaceAll(
          RegExp(
            r'\b(?:official|music video|video|audio|lyrics?|visualizer|hd|4k|1080p)\b',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(RegExp(r'[\[\]()]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static String _normalized(String value) =>
      foldDiacritics(value.toLowerCase())
          .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
          .trim();

  static Set<String> _edition(String raw) {
    final segments = [
      for (final m in RegExp(r'[\(\[]([^\)\]]*)[\)\]]').allMatches(raw))
        m.group(1)!,
      ...raw.split(RegExp(r'\s+[-:]\s+')).skip(1),
      if (RegExp(
        r'\b(live|acoustic|remix|remaster(?:ed)?|instrumental)(?:\s+\d{4})?\s*$',
        caseSensitive: false,
      ).hasMatch(raw))
        raw,
    ];
    const keywords = {
      'live': 'live',
      'concert': 'live',
      'session': 'live',
      'acoustic': 'acoustic',
      'unplugged': 'acoustic',
      'piano': 'piano',
      'remix': 'remix',
      'remaster': 'remaster',
      'remastered': 'remaster',
      'instrumental': 'instrumental',
      'karaoke': 'karaoke',
      'cover': 'cover',
      'demo': 'demo',
      'slowed': 'slowed',
      'sped': 'sped',
      'nightcore': 'sped',
    };
    return {
      for (final segment in segments)
        for (final entry in keywords.entries)
          if (RegExp(
            '\\b${entry.key}\\b',
            caseSensitive: false,
          ).hasMatch(segment))
            entry.value,
    };
  }

  static String _coreTitle(MediaItem track) => _normalized(
    _title(track)
        .replaceAll(
          RegExp(r'\s+(?:feat\.?|ft\.?|featuring)\s+.*$', caseSensitive: false),
          '',
        )
        .replaceAll(
          RegExp(
            r'\b(?:live|acoustic|remix|remaster(?:ed)?|instrumental|version|edit|deluxe|bonus|mono|stereo)\b',
            caseSensitive: false,
          ),
          '',
        ),
  );

  static bool _artistsMatch(String a, String b) {
    if (_normalized(cleanArtist(a)) == _normalized(cleanArtist(b))) return true;
    final split = RegExp(
      r'\s*(?:,|&|;|/|\s+and\s+|\s+with\s+|\s+feat(?:uring)?\.?\s+|\s+ft\.?\s+|\s+x\s+)\s*',
      caseSensitive: false,
    );
    final credits = cleanArtist(a)
        .split(split)
        .map(_normalized)
        .where((v) => v.isNotEmpty)
        .toSet();
    return cleanArtist(b).split(split).map(_normalized).any(credits.contains);
  }

  static bool matches(MediaItem track, PlayerArtworkCandidate c) {
    final requested = _coreTitle(track);
    final candidate = _coreTitle(
      MediaItem(id: '', title: c.title, artist: c.artist),
    );
    final version = _edition(track.title), other = _edition(c.title);
    if (version.length != other.length || !version.containsAll(other))
      return false;
    if (requested.isEmpty ||
        requested != candidate ||
        !_artistsMatch(track.artist ?? '', c.artist))
      return false;
    // Album labels and music-video intro/outro lengths do not invalidate the
    // same credited recording's cover. They are not passed by LastWave's art
    // provider either; track/version identity remains mandatory.
    return true;
  }

  static bool validCover(Uri? url) =>
      url != null &&
      url.scheme == 'https' &&
      url.userInfo.isEmpty &&
      url.toString().length < 2048 &&
      [
        'mzstatic.com',
        'googleusercontent.com',
        'ggpht.com',
        'dzcdn.net',
        'scdn.co',
      ].any((host) => url.host == host || url.host.endsWith('.$host'));

  static List<String> _queries(MediaItem track) {
    final artist = cleanArtist(track.artist ?? '');
    final variants = [
      '${_title(track)} $artist',
      '${_coreTitle(track)} ${artist.split(RegExp(r'\s+(?:feat\.?|ft\.?)\s+', caseSensitive: false)).first}',
    ];
    final seen = <String>{};
    return variants.where((q) => seen.add(q.toLowerCase().trim())).toList();
  }

  static Future<Map?> _json(Uri uri, {http.Client? client, Map? body}) async {
    final transport = client ?? http.Client();
    try {
      final response =
          await (body == null
                  ? transport.get(uri)
                  : transport.post(
                      uri,
                      headers: {'Content-Type': 'application/json'},
                      body: jsonEncode(body),
                    ))
              .timeout(const Duration(seconds: 3));
      if (response.statusCode != 200 ||
          response.bodyBytes.length > 2 * 1024 * 1024)
        return null;
      final data = jsonDecode(utf8.decode(response.bodyBytes));
      return data is Map ? data : null;
    } catch (_) {
      return null;
    } finally {
      if (client == null) transport.close();
    }
  }

  static Future<List<PlayerArtworkCandidate>> fetchApple(
    MediaItem track, {
    http.Client? client,
  }) async {
    final candidates = <PlayerArtworkCandidate>[];
    for (final query in _queries(track)) {
      final data = await _json(
        Uri.https('itunes.apple.com', '/search', {
          'term': query,
          'media': 'music',
          'entity': 'song',
          'limit': '5',
        }),
        client: client,
      );
      final items = data?['results'];
      if (items is List) {
        for (final item in items.whereType<Map>()) {
          final raw = item['artworkUrl100'] ?? item['artworkUrl60'];
          if (item['trackName'] is! String ||
              item['artistName'] is! String ||
              raw is! String)
            continue;
          final uri = Uri.tryParse(
            raw.replaceFirst(
              RegExp(
                r'/\d+x\d+bb\.(?:jpg|png|webp)(?=\?|$)',
                caseSensitive: false,
              ),
              '/1200x1200bb.jpg',
            ),
          );
          if (uri == null) continue;
          candidates.add(
            PlayerArtworkCandidate(
              title: item['trackName'],
              artist: item['artistName'],
              url: uri,
              album: item['collectionName'] is String
                  ? item['collectionName']
                  : null,
              seconds: item['trackTimeMillis'] is num
                  ? (item['trackTimeMillis'] as num) / 1000
                  : null,
            ),
          );
        }
      }
      if (candidates.any((c) => matches(track, c))) break;
    }
    candidates.sort((a, b) {
      final exactTitleA = a.title.toLowerCase() == track.title.toLowerCase();
      final exactTitleB = b.title.toLowerCase() == track.title.toLowerCase();
      if (exactTitleA != exactTitleB) return exactTitleA ? -1 : 1;
      final exactArtistA =
          _normalized(a.artist) == _normalized(cleanArtist(track.artist ?? ''));
      final exactArtistB =
          _normalized(b.artist) == _normalized(cleanArtist(track.artist ?? ''));
      return exactArtistA == exactArtistB
          ? 0
          : exactArtistA
          ? -1
          : 1;
    });
    return candidates;
  }

  static Future<List<PlayerArtworkCandidate>> fetchDeezer(
    MediaItem track, {
    http.Client? client,
  }) async {
    final candidates = <PlayerArtworkCandidate>[];
    for (final query in _queries(track)) {
      final data = await _json(
        Uri.https('api.deezer.com', '/search', {'q': query, 'limit': '5'}),
        client: client,
      );
      final items = data?['data'];
      if (items is List) {
        for (final item in items.whereType<Map>()) {
          final artist = item['artist'], album = item['album'];
          final raw = album is Map
              ? (album['cover_xl'] ?? album['cover_big'])
              : null;
          if (item['title'] is! String ||
              artist is! Map ||
              artist['name'] is! String ||
              raw is! String)
            continue;
          final uri = Uri.tryParse(raw);
          if (uri == null) continue;
          candidates.add(
            PlayerArtworkCandidate(
              title: item['title'],
              artist: artist['name'],
              url: uri,
              album: album['title'] is String ? album['title'] : null,
              seconds: item['duration'] is num
                  ? (item['duration'] as num).toDouble()
                  : null,
            ),
          );
        }
      }
      if (candidates.any((c) => matches(track, c))) break;
    }
    return candidates;
  }

  static Future<List<PlayerArtworkCandidate>> fetchSpotify(
    MediaItem track, {
    http.Client? client,
  }) async {
    final pattern = RegExp(
      r'(?:spotify:track:|open\.spotify\.com/(?:intl-[a-z]+/)?track/)([a-zA-Z0-9]{22})',
    );
    String? id;
    final knownId = track.extras?['spotifyId']?.toString();
    if (knownId != null && RegExp(r'^[a-zA-Z0-9]{22}$').hasMatch(knownId))
      id = knownId;
    for (final value in [
      track.title,
      track.artist,
      track.extras?['sourceUrl'],
      track.extras?['originalUrl'],
    ]) {
      id ??= pattern.firstMatch(value?.toString() ?? '')?.group(1);
    }
    if (id == null) return [];
    final data = await _json(
      Uri.https('open.spotify.com', '/oembed', {
        'url': 'https://open.spotify.com/track/$id',
      }),
      client: client,
    );
    final raw = data?['thumbnail_url'];
    if (raw is! String) return [];
    final uri = Uri.tryParse(
      raw.replaceFirst('ab67616d00001e02', 'ab67616d0000b273'),
    );
    return uri == null
        ? []
        : [
            PlayerArtworkCandidate(
              title: track.title,
              artist: track.artist ?? '',
              url: uri,
            ),
          ];
  }

  static Future<List<PlayerArtworkCandidate>> fetchYouTube(
    MediaItem track, {
    http.Client? client,
  }) async {
    // Catalog search is independent of whether the source video belongs to an
    // album. Keep the existing WEB_REMIX/Songs context and no stream requests.
    for (final query in _queries(track)) {
      final data = await _json(
        Uri.https('music.youtube.com', '/youtubei/v1/search'),
        client: client,
        body: {
          'context': {
            'client': {
              'clientName': 'WEB_REMIX',
              'clientVersion': '1.20240101.01.00',
              'hl': 'en',
            },
          },
          'query': query,
          'params': 'EgWKAQIIAWoMEA4QChADEAQQCRAF',
        },
      );
      final found = parseYouTube(data ?? {});
      if (found.any((c) => matches(track, c))) return found;
    }
    return [];
  }

  static List<PlayerArtworkCandidate> parseYouTube(Map root) {
    String text(dynamic value) {
      if (value is! Map) return '';
      final runs = value['runs'];
      return runs is List
          ? runs.whereType<Map>().map((r) => r['text'] ?? '').join()
          : value['simpleText']?.toString() ?? '';
    }

    final result = <PlayerArtworkCandidate>[];
    void visit(dynamic node) {
      if (node is Map) {
        final row = node['musicResponsiveListItemRenderer'];
        if (row is Map) {
          final columns = row['flexColumns'];
          if (columns is! List || columns.length < 2) return;
          String column(int i) {
            final renderer = columns[i];
            return renderer is Map
                ? text(
                    (renderer['musicResponsiveListItemFlexColumnRenderer']
                        as Map?)?['text'],
                  )
                : '';
          }

          final title = column(0),
              subtitle = column(1)
                  .split('\u2022')
                  .map((p) => p.trim())
                  .toList();
          dynamic thumbnail = row['thumbnail'];
          if (thumbnail is Map) thumbnail = thumbnail['musicThumbnailRenderer'];
          if (thumbnail is Map) thumbnail = thumbnail['thumbnail'];
          if (thumbnail is Map) thumbnail = thumbnail['thumbnails'];
          if (title.isEmpty || subtitle.first.isEmpty || thumbnail is! List)
            return;
          for (final image in thumbnail.reversed.whereType<Map>()) {
            final uri = Uri.tryParse(image['url']?.toString() ?? '');
            if (!validCover(uri) ||
                !(uri!.host.endsWith('googleusercontent.com') ||
                    uri.host.endsWith('ggpht.com')))
              continue;
            result.add(
              PlayerArtworkCandidate(
                title: title,
                artist: subtitle.first,
                album: subtitle.length > 1 ? subtitle[1] : null,
                url: Uri.parse(
                  uri.toString().replaceFirst(
                    RegExp(r'=w\d+-h\d+[^?]*|=s\d+[^?]*'),
                    '=w1200-h1200-l90-rj',
                  ),
                ),
              ),
            );
            break;
          }
          return;
        }
        for (final value in node.values) {
          visit(value);
        }
      } else if (node is List) {
        for (final item in node) {
          visit(item);
        }
      }
    }

    visit(root['contents']);
    return result.take(5).toList();
  }

  static Future<Map?> _readCache(String key) async {
    if (!Hive.isBoxOpen('cache')) return null;
    final value = await getData(
      'cache',
      key,
      cachingDuration: const Duration(days: 30),
    );
    return value is Map ? value : null;
  }

  static Future<void> _writeCache(String key, Map value) async {
    if (Hive.isBoxOpen('cache'))
      await addOrUpdateData<Map>('cache', key, value);
  }
}
