import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:musify/utilities/song_source.dart';

final _wordNoise = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
final _combiningMarks = RegExp(r'[\u0300-\u036f]');
const _foldGroups = {
  'a': 'àáâäãåāăą',
  'e': 'èéêëēėę',
  'i': 'ìíîïīį',
  'o': 'òóôöõøō',
  'u': 'ùúûüūů',
  'c': 'çćč',
  'n': 'ñń',
  's': 'śšş',
  'z': 'źżž',
  'y': 'ýÿ',
};
final _fold = <int, String>{
  for (final entry in _foldGroups.entries)
    for (final rune in entry.value.runes) rune: entry.key,
};
String discoveryWords(String value) => value
    .toLowerCase()
    .replaceAll('&amp;', '&')
    .runes
    .map((rune) => _fold[rune] ?? String.fromCharCode(rune))
    .join()
    .replaceAll(_combiningMarks, '')
    .replaceAll(_wordNoise, ' ')
    .trim();

String discoveryArtist(String value) => discoveryWords(
  value.replaceAll(RegExp(r'\s*-\s*topic$|vevo$', caseSensitive: false), ''),
);

final _artistPrefix = RegExp(r'^(.+?)\s[-–—]\s(.+)$');
const _versionWords =
    'live|acoustic|unplugged|remaster(?:ed)?|remix|version|edit|extended|'
    'official|music video|lyrics?|audio|visuali[sz]er|mono|stereo|'
    r'instrumental|karaoke|cover|sped up|slowed|feat\.?|ft\.?|featuring';
final _markedVersion = RegExp(
  r'\s*(?:\(|\[|[-–—|]\s+)(?:\d{4}\s+)?(?:' + _versionWords + r')\b.*$',
  caseSensitive: false,
);
final _bareVersion = RegExp(
  r'\s+(?:(?:\d{4}\s+)?(?:live(?:\s+(?:at|from|in)\s+.+)?|'
  'acoustic|unplugged|remaster(?:ed)?|remix|instrumental|karaoke|'
  r'official(?:\s+music)?\s+video|official\s+audio|lyrics?\s+video)'
  r'(?:\s+(?:\d{4}|version|edit))*|(?:feat\.?|ft\.?|featuring)\s+.+)$',
  caseSensitive: false,
);
final _discoveryVideoId = RegExp(r'^[A-Za-z0-9_-]{11}$');

String _titleKey(String title, String artist) {
  final credit = _artistPrefix.firstMatch(title);
  if (credit != null && discoveryArtist(credit[1]!) == artist) {
    title = credit[2]!;
  }
  var previous = '';
  while (previous != title) {
    previous = title;
    title = title
        .trim()
        .replaceFirst(_markedVersion, '')
        .replaceFirst(_bareVersion, '');
  }
  return discoveryWords(title);
}

/// Retain both catalog and display aliases. Legacy titles lack delimiters.
Iterable<String> _discoveryTitles(Map song) sync* {
  final artist = discoveryArtist('${song['artist'] ?? ''}');
  for (final field in ['discoveryRawTitle', 'discoveryCatalogTitle', 'title']) {
    final raw = song[field];
    if (raw is! String || raw.trim().isEmpty) continue;
    final key = _titleKey(raw, artist);
    if (key.isNotEmpty) yield key;
  }
}

String discoveryTitle(Map song) => _discoveryTitles(song).firstOrNull ?? '';

Iterable<String> _discoveryIds(Map song) sync* {
  final id = songIdentity(song);
  if (id != null &&
      (_discoveryVideoId.hasMatch(id) || id.startsWith('local:'))) {
    yield id;
  }
  final alias = song['discoveryCatalogId'];
  if (alias is String && alias != id && _discoveryVideoId.hasMatch(alias)) {
    yield alias;
  }
}

class DiscoveryLibrary {
  DiscoveryLibrary(Iterable<dynamic> songs, {bool complete = true}) {
    var metadataComplete = true;
    for (final song in songs) {
      if (song is! Map) {
        metadataComplete = false;
        continue;
      }
      ids.addAll(_discoveryIds(song));
      final aliases = _discoveryTitles(song).toSet();
      if (aliases.isEmpty) metadataComplete = false;
      titles.addAll(aliases);
    }
    this.complete = complete && metadataComplete;
  }
  late final bool complete;
  final ids = <String>{};
  final titles = <String>{};

  bool owns(Map song) =>
      _discoveryIds(song).any(ids.contains) ||
      _discoveryTitles(song).any(titles.contains);
}

class DiscoveryRequest {
  DiscoveryRequest(this.budget);
  final Duration budget;
  void Function(List<Map>)? onCandidates;
  bool Function()? enoughCandidates;
  final counters = <String, int>{};
  bool hadError = false, timedOut = false;
  void count(String key, [int by = 1]) =>
      counters.update(key, (n) => n + by, ifAbsent: () => by);
  int get elapsedMs => _clock.elapsedMilliseconds;
  final _clock = Stopwatch()..start();
  final _cancelled = Completer<void>();
  bool get cancelled => _cancelled.isCompleted;
  bool get active => !cancelled && _clock.elapsed < budget;
  Duration get remaining =>
      _clock.elapsed < budget ? budget - _clock.elapsed : Duration.zero;
  void cancel() {
    if (!cancelled) _cancelled.complete();
  }

  Future<T?> run<T>(Future<T> Function() work) async {
    if (!active) return null;
    final result = Completer<T?>();
    void finish(T? value) {
      if (!result.isCompleted) result.complete(value);
    }

    final timer = Timer(remaining, () {
      timedOut = true;
      finish(null);
    });
    unawaited(
      Future<T>.sync(work).then(
        finish,
        onError: (Object error) {
          if (error is TimeoutException) timedOut = true;
          hadError = true;
          finish(null);
        },
      ),
    );
    unawaited(_cancelled.future.then((_) => finish(null)));
    try {
      return await result.future;
    } finally {
      timer.cancel();
    }
  }
}

abstract class DiscoveriesCatalog {
  Future<List<Map>> candidates(List<Map> taste, DiscoveryRequest request);
}

List<Map> discoveryTaste(
  Iterable<dynamic> liked,
  Iterable<dynamic> recent, {
  Iterable<dynamic> playlists = const [],
  DateTime? now,
}) {
  final date = now ?? DateTime.now();
  final artists = <String, (Map, double)>{};
  void add(Iterable<dynamic> songs, double weight, {bool history = false}) {
    for (final song in songs.whereType<Map>().take(100)) {
      if (isDeviceLocalSong(song) ||
          songIdentity(song)?.startsWith('local:') == true ||
          song['isLive'] == true ||
          song['isRadio'] == true ||
          song['source'] == 'radio')
        continue;
      final artist = discoveryArtist('${song['artist'] ?? ''}');
      if (artist.isEmpty) continue;
      final old = artists[artist];
      final played = song['lastPlayed'];
      final count = song['listeningCount'];
      final recency = history && played is DateTime
          ? 1 / (1 + math.max(0, date.difference(played).inDays) / 30)
          : 1.0;
      final frequency = history && count is int ? count.clamp(1, 5) : 1;
      artists[artist] = (
        old?.$1 ?? song,
        (old?.$2 ?? 0) + weight * recency * (1 + 0.15 * (frequency - 1)),
      );
    }
  }

  add(liked, 1);
  add(recent, 2, history: true);
  if (artists.length < 8) add(playlists, 0.20);
  final ranked = artists.values.toList()..sort((a, b) => b.$2.compareTo(a.$2));
  return ranked.take(12).map((entry) => Map.of(entry.$1)).toList();
}

List<Map> selectDiscoveries(
  Iterable<Map> candidates,
  DiscoveryLibrary library,
  DateTime now, {
  int limit = 12,
  int perArtistLimit = 3,
  Map<String, int>? rejects,
  Map<String, int> exposure = const {},
  Set<String> recent = const {},
}) {
  if (!library.complete || limit <= 0) return [];
  void reject(String reason) {
    rejects?.update(reason, (n) => n + 1, ifAbsent: () => 1);
  }

  final eligible = candidates.where((song) {
    final id = songIdentity(song);
    final date = DateTime.tryParse('${song['discoveryPublishedAt'] ?? ''}');
    final views = song['discoveryViews'];
    if (id == null ||
        !_discoveryVideoId.hasMatch(id) ||
        isDeviceLocalSong(song) ||
        song['isLive'] == true ||
        song['isRadio'] == true ||
        song['source'] == 'radio') {
      reject('source');
    } else if (song['discoveryMusicVerified'] != true ||
        date == null ||
        views is! num ||
        !views.isFinite ||
        views <= 0 ||
        discoveryTitle(song).isEmpty) {
      reject('metadata');
    } else if (date.isAfter(now) ||
        now.difference(date) > const Duration(days: 180) ||
        (song['discoveryReleaseYear'] is int &&
            (song['discoveryReleaseYear'] as int) <
                now.subtract(const Duration(days: 180)).year)) {
      reject('date');
    } else if (_discoveryIds(song).any(library.ids.contains)) {
      reject('ownedId');
    } else if (library.owns(song)) {
      reject('ownedVersion');
    } else {
      return true;
    }
    return false;
  }).toList();
  double score(Map song) {
    final date = DateTime.parse(song['discoveryPublishedAt']);
    final days = math.max<double>(1, now.difference(date).inHours / 24);
    final measured = song['discoveryViewsPerDay'];
    final velocity = measured is num && measured.isFinite && measured >= 0
        ? measured.toDouble()
        : (song['discoveryViews'] as num) / days;
    return math.log(1 + velocity) +
        (song['discoveryAffinity'] as num? ?? 0) * 0.6 +
        (1 - days / 180) -
        (measured is num ? 0 : 0.35) -
        (exposure[songIdentity(song)] ?? 0).clamp(0, 5) * 0.22 -
        (recent.contains(songIdentity(song)) ? 0.8 : 0);
  }

  eligible.sort((a, b) => score(b).compareTo(score(a)));
  final ids = <String>{}, titles = <String>{};
  final perArtist = <String, int>{};
  final selected = <Map>[];
  for (final song in eligible) {
    final aliases = _discoveryIds(song).toSet();
    final keys = _discoveryTitles(song).toSet();
    final artist = discoveryArtist('${song['artist'] ?? ''}');
    if (aliases.any(ids.contains) || keys.any(titles.contains)) {
      reject('duplicate');
      continue;
    }
    if ((perArtist[artist] ?? 0) >= perArtistLimit) {
      reject('artistQuota');
      continue;
    }
    ids.addAll(aliases);
    titles.addAll(keys);
    perArtist[artist] = (perArtist[artist] ?? 0) + 1;
    selected.add(song);
    if (selected.length >= limit) break;
  }
  return selected;
}

/// No work in the constructor: the Home starts this only after its first frame.
class NewDiscoveriesController extends ChangeNotifier {
  NewDiscoveriesController({
    required this.offline,
    required this.changes,
    required this.knownLibrary,
    required this.resolveLibrary,
    required this.taste,
    required this.catalog,
    this.tasteChanges = const [],
    this.readCache,
    this.writeCache,
    this.diagnostics,
    this.recentIds,
    Stream<void>? membershipChanges,
    DateTime Function()? now,
    this.budget = const Duration(seconds: 18),
  }) : _now = now ?? DateTime.now {
    _membershipSubscription = membershipChanges?.listen((_) => _changed());
    offline.addListener(_offlineChanged);
    for (final input in changes) input.addListener(_changed);
    for (final input in tasteChanges) input.addListener(_tasteChanged);
  }
  final ValueListenable<bool> offline;
  final List<Listenable> changes;
  final List<Listenable> tasteChanges;
  final DiscoveryLibrary Function() knownLibrary;
  final Future<DiscoveryLibrary> Function(DiscoveryRequest) resolveLibrary;
  final List<Map> Function() taste;
  final DiscoveriesCatalog catalog;
  final Future<Map?> Function()? readCache;
  final Future<void> Function(Map)? writeCache;
  final DateTime Function() _now;
  final Duration budget;
  final void Function(String)? diagnostics;
  final Set<String> Function()? recentIds;
  StreamSubscription<void>? _membershipSubscription;
  String status = 'idle';
  final _exposure = <String, int>{};
  final _shownThisSession = <String>{};
  List<Map> items = [];
  bool loading = false;
  List<Map> _pool = [];
  DateTime? _fetchedAt;
  DateTime? _attemptAt;
  bool _cacheRead = false, _started = false, _disposed = false;
  int _generation = 0;
  DiscoveryRequest? _request;
  Timer? _debounce;

  void _tasteChanged() {
    // Recent listening changes ranking inputs, not ownership. Let an in-flight
    // discovery finish; the next scheduled refresh uses the latest taste.
    if (!_started || _disposed || loading || items.length >= 10) return;
    final attempted = _attemptAt;
    if (attempted != null &&
        _now().difference(attempted) < const Duration(minutes: 15))
      return;
    _changed();
  }

  void _offlineChanged() {
    if (!offline.value) _attemptAt = null;
    _changed();
  }

  void _changed() {
    if (!_started || _disposed) return;
    _generation++;
    _request?.cancel();
    items = offline.value ? [] : _selection(knownLibrary());
    loading = false;
    notifyListeners();
    _debounce?.cancel();
    if (!offline.value)
      _debounce = Timer(
        const Duration(milliseconds: 180),
        () => unawaited(refresh()),
      );
  }

  List<Map> _selection(DiscoveryLibrary library, {Map<String, int>? rejects}) =>
      selectDiscoveries(
        _pool,
        library,
        _now(),
        rejects: rejects,
        exposure: _exposure,
        recent: recentIds?.call() ?? const {},
      );

  List<Map> songsForPlayback() {
    if (offline.value) return [];
    final library = knownLibrary();
    if (!library.complete) return [];
    final eligible = selectDiscoveries(
      items,
      library,
      _now(),
    ).map(songIdentity).toSet();
    return items
        .where((song) => eligible.contains(songIdentity(song)))
        .toList();
  }

  void _publish(DiscoveryLibrary library, {bool keepOrder = false}) {
    final selected = _selection(library);
    if (!keepOrder) {
      items = selected;
    } else {
      final next = {for (final song in selected) songIdentity(song): song};
      // Keep relative positions for candidates selected again in this batch.
      items = [
        for (final song in items)
          if (next.remove(songIdentity(song)) case final retained?) retained,
        ...next.values,
      ];
    }
    notifyListeners();
  }

  void _merge(Iterable<Map> songs, DateTime now) {
    final old = {for (final song in _pool) songIdentity(song): song};
    final combined = Map.of(old);
    for (final song in songs) {
      final id = songIdentity(song);
      if (id == null) continue;
      final previous = old[id];
      var time = DateTime.tryParse('${previous?['discoveryObservedAt']}');
      var baseline =
          previous?['discoveryObservedViews'] ?? previous?['discoveryViews'];
      final views = song['discoveryViews'];
      var velocity = previous?['discoveryViewsPerDay'];
      if (time == null ||
          baseline is! num ||
          (views is num && views < baseline)) {
        time = now;
        baseline = views;
        velocity = null;
      } else if (views is num &&
          now.difference(time) >= const Duration(hours: 24)) {
        velocity =
            (views - baseline) / (now.difference(time).inSeconds / 86400);
        time = now;
        baseline = views;
      }
      combined[id] = {
        ...song,
        'discoveryVerifiedAt': now.toIso8601String(),
        'discoveryObservedAt': time.toIso8601String(),
        'discoveryFirstSeenAt':
            previous?['discoveryFirstSeenAt'] ??
            song['discoveryFirstSeenAt'] ??
            now.toIso8601String(),
        'discoveryObservedViews': baseline,
        'discoveryViewsPerDay': velocity,
      };
    }
    _pool = selectDiscoveries(
      combined.values.where((song) {
        final verified = DateTime.tryParse('${song['discoveryVerifiedAt']}');
        return verified == null ||
            now.difference(verified) <= const Duration(days: 7);
      }),
      DiscoveryLibrary([]),
      now,
      limit: 120,
      perArtistLimit: 12,
      exposure: _exposure,
    );
  }

  Future<void> refresh() async {
    if (_disposed) return;
    _started = true;
    _debounce?.cancel();
    final generation = ++_generation;
    _request?.cancel();
    if (offline.value) {
      items = [];
      loading = false;
      diagnostics?.call('Novità result=offline shown=0');
      notifyListeners();
      return;
    }
    final request = _request = DiscoveryRequest(budget);
    bool current() =>
        !_disposed &&
        !offline.value &&
        !request.cancelled &&
        generation == _generation;
    loading = true;
    status = 'checkingLibrary';
    notifyListeners();
    var reason = 'cancelled';
    var libraryMs = 0;
    var catalogMs = 0;
    try {
      if (!_cacheRead) {
        final cached = readCache == null ? null : await request.run(readCache!);
        if (!current()) return;
        _cacheRead = request.active;
        if (cached != null) {
          _pool = (cached['songs'] as List? ?? [])
              .whereType<Map>()
              .take(120)
              .toList();
          _fetchedAt = DateTime.tryParse('${cached['at']}');
          final exposure = cached['exposure'];
          if (exposure is Map) {
            _exposure.addEntries(
              exposure.entries
                  .where((e) => e.key is String && e.value is int)
                  .take(120)
                  .map((e) => MapEntry(e.key as String, e.value as int)),
            );
          }
        }
      }
      final library = await request.run(() => resolveLibrary(request));
      libraryMs = request.elapsedMs;
      if (!current()) return;
      if (library == null || !library.complete || !knownLibrary().complete) {
        items = [];
        status = 'incompleteLibrary';
        reason = request.timedOut ? 'library_timeout' : 'library_incomplete';
        return;
      }
      status = 'searching';
      _publish(knownLibrary());
      if (!current()) return;
      final now = _now();
      final fetched = _fetchedAt;
      if (items.length >= 10 &&
          fetched != null &&
          !fetched.isAfter(now) &&
          now.difference(fetched) < const Duration(hours: 6)) {
        reason = 'fresh_cache';
        return;
      }
      final seeds = taste();
      if (seeds.isEmpty || !request.active) {
        reason = seeds.isEmpty ? 'no_seeds' : 'timeout';
        return;
      }
      final attempted = _attemptAt;
      if (attempted != null &&
          !attempted.isAfter(now) &&
          now.difference(attempted) < const Duration(minutes: 15)) {
        reason = 'cooldown';
        return;
      }
      final needsTopUp = items.length < 12;
      final partial = <String, Map>{};
      void accept(List<Map> songs) {
        if (!current() || !request.active) return;
        for (final song in songs) {
          if (songIdentity(song) case final id?) partial[id] = song;
        }
        final latest = knownLibrary();
        if (!latest.complete) return;
        _merge(songs, now);
        _publish(latest, keepOrder: true);
      }

      request
        ..onCandidates = accept
        ..enoughCandidates = () =>
            !current() ||
            ((needsTopUp || partial.length >= 3) && items.length >= 12);
      final result = await request.run(
        () => catalog.candidates(seeds, request),
      );
      catalogMs = request.elapsedMs - libraryMs;
      if (!current()) return;
      _attemptAt = now;
      final latest = knownLibrary();
      if (!latest.complete) {
        items = [];
        status = 'incompleteLibrary';
        reason = 'library_changed';
        return;
      }
      if (result != null && result.isNotEmpty) {
        for (final song in result) {
          if (songIdentity(song) case final id?) partial[id] = song;
        }
        _merge(partial.values, now);
        _publish(
          latest,
          keepOrder: partial.length > result.length || items.isNotEmpty,
        );
      }
      if (!current()) return;
      reason = request.timedOut
          ? 'timeout'
          : request.hadError
          ? 'catalog_error'
          : partial.isEmpty
          ? 'no_results'
          : 'updated';
      if (partial.isNotEmpty) {
        _fetchedAt = now;
      }
    } catch (_) {
      reason = 'error';
    } finally {
      if (current()) {
        final rejects = <String, int>{};
        final latest = knownLibrary();
        _selection(latest, rejects: rejects);
        for (final song in items) {
          final id = songIdentity(song);
          if (id != null && _shownThisSession.add(id)) {
            _exposure.update(id, (n) => (n + 1).clamp(0, 5), ifAbsent: () => 1);
          }
        }
        _exposure.removeWhere(
          (id, _) => !_pool.any((song) => songIdentity(song) == id),
        );
        final write = writeCache;
        if (write != null && _pool.isNotEmpty && _fetchedAt != null) {
          unawaited(
            write({
              'at': _fetchedAt!.toIso8601String(),
              'songs': _pool,
              'exposure': Map.of(_exposure),
            }).catchError((Object _) {}),
          );
        }
        final fetched = _fetchedAt;
        diagnostics?.call(
          'Novità result=$reason totalMs=${request.elapsedMs} '
          'libraryMs=$libraryMs catalogMs=$catalogMs '
          'cacheAgeMin=${fetched == null ? -1 : _now().difference(fetched).inMinutes} '
          'shown=${items.length} pool=${_pool.length} '
          'catalog=${request.counters} rejected=$rejects',
        );
      }
      if (current()) {
        loading = false;
        if (status != 'incompleteLibrary') status = reason;
        notifyListeners();
      }
      request.cancel();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _request?.cancel();
    _debounce?.cancel();
    unawaited(_membershipSubscription?.cancel());
    offline.removeListener(_offlineChanged);
    for (final input in changes) input.removeListener(_changed);
    for (final input in tasteChanges) input.removeListener(_tasteChanged);
    super.dispose();
  }
}
