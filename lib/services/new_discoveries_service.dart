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

/// Conservative composition matching: alternate performers/versions of an
/// owned title are excluded too, rather than risk recommending it again.
String discoveryTitle(Map song) {
  var title = song['title']?.toString() ?? '';
  final credit = RegExp(r'^(.+?)\s[-–—]\s(.+)$').firstMatch(title);
  if (credit != null &&
      discoveryArtist(credit[1]!) ==
          discoveryArtist('${song['artist'] ?? ''}')) {
    title = credit[2]!;
  }
  const noise =
      'live|acoustic|remaster(?:ed)?|remix|version|edit|extended|official|music video|lyrics?|audio|visuali[sz]er|mono|stereo|instrumental|karaoke|sped up|slowed';
  title = title.replaceAll(
    RegExp(
      r'[\(\[][^\)\]]*\b(?:' + noise + r')\b[^\)\]]*[\)\]]',
      caseSensitive: false,
    ),
    '',
  );
  title = title.replaceAll(
    RegExp(
      r'\s*[-–—|]\s*(?:(?:\d{4}\s+)?(?:' + noise + r'))\b.*$',
      caseSensitive: false,
    ),
    '',
  );
  title = title.replaceAll(
    RegExp(
      r'\s+\b(?:official(?:\s+music)?\s+video|official\s+audio|lyrics?\s+video)\s*$',
      caseSensitive: false,
    ),
    '',
  );
  return discoveryWords(title);
}

class DiscoveryLibrary {
  DiscoveryLibrary(Iterable<dynamic> songs, {bool complete = true}) {
    var metadataComplete = true;
    for (final song in songs.whereType<Map>()) {
      final id = songIdentity(song);
      if (id != null) ids.add(id);
      final title = discoveryTitle(song);
      if (title.isNotEmpty) titles.add(title);
      if (id != null && title.isEmpty) metadataComplete = false;
    }
    this.complete = complete && metadataComplete;
  }
  late final bool complete;
  final ids = <String>{};
  final titles = <String>{};

  bool owns(Map song) =>
      ids.contains(songIdentity(song)) || titles.contains(discoveryTitle(song));
}

class DiscoveryRequest {
  DiscoveryRequest(this.budget);
  final Duration budget;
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

    final timer = Timer(remaining, () => finish(null));
    unawaited(
      Future<T>.sync(work).then(finish, onError: (Object _) => finish(null)),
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

List<Map> discoveryTaste(Iterable<dynamic> liked, Iterable<dynamic> recent) {
  final artists = <String, (Map, double)>{};
  void add(Iterable<dynamic> songs, double weight) {
    for (final (index, song) in songs.whereType<Map>().take(100).indexed) {
      if (isDeviceLocalSong(song) ||
          songIdentity(song)?.startsWith('local:') == true ||
          song['isLive'] == true)
        continue;
      final artist = discoveryArtist('${song['artist'] ?? ''}');
      if (artist.isEmpty) continue;
      final old = artists[artist];
      artists[artist] = (
        old?.$1 ?? song,
        (old?.$2 ?? 0) + weight / (1 + index / 20),
      );
    }
  }

  add(liked, 1);
  add(recent, 2);
  final ranked = artists.values.toList()..sort((a, b) => b.$2.compareTo(a.$2));
  return ranked.take(3).map((entry) => Map.from(entry.$1)).toList();
}

List<Map> selectDiscoveries(
  Iterable<Map> candidates,
  DiscoveryLibrary library,
  DateTime now, {
  int limit = 12,
}) {
  if (!library.complete) return [];
  final eligible = candidates.where((song) {
    final id = songIdentity(song);
    final date = DateTime.tryParse('${song['discoveryPublishedAt'] ?? ''}');
    final views = song['discoveryViews'];
    return id != null &&
        RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(id) &&
        !id.startsWith('local:') &&
        !isDeviceLocalSong(song) &&
        song['isLive'] != true &&
        song['isRadio'] != true &&
        song['source'] != 'radio' &&
        song['discoveryMusicVerified'] == true &&
        date != null &&
        !date.isAfter(now) &&
        now.difference(date) <= const Duration(days: 180) &&
        views is num &&
        views > 0 &&
        discoveryTitle(song).isNotEmpty &&
        !library.owns(song);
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
        (1 - days / 180);
  }

  eligible.sort((a, b) => score(b).compareTo(score(a)));
  final ids = <String>{}, titles = <String>{};
  final perArtist = <String, int>{};
  final selected = <Map>[];
  for (final song in eligible) {
    final id = songIdentity(song)!;
    final title = discoveryTitle(song);
    final artist = discoveryArtist('${song['artist'] ?? ''}');
    if (ids.contains(id) ||
        titles.contains(title) ||
        (perArtist[artist] ?? 0) >= 3)
      continue;
    ids.add(id);
    titles.add(title);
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
    DateTime Function()? now,
    this.budget = const Duration(seconds: 18),
  }) : _now = now ?? DateTime.now {
    offline.addListener(_changed);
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
    if (!_started || _disposed || loading) return;
    _changed();
  }

  void _changed() {
    if (!_started || _disposed) return;
    _generation++;
    _request?.cancel();
    items = offline.value
        ? []
        : selectDiscoveries(_pool, knownLibrary(), _now());
    loading = false;
    notifyListeners();
    _debounce?.cancel();
    if (!offline.value)
      _debounce = Timer(
        const Duration(milliseconds: 180),
        () => unawaited(refresh()),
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
    notifyListeners();
    try {
      if (!_cacheRead) {
        _cacheRead = true;
        final cached = readCache == null ? null : await request.run(readCache!);
        if (!current()) return;
        if (cached != null) {
          _pool = (cached['songs'] as List? ?? [])
              .whereType<Map>()
              .take(120)
              .toList();
          _fetchedAt = DateTime.tryParse('${cached['at']}');
        }
      }
      final library = await request.run(() => resolveLibrary(request));
      if (!current() || library == null || !library.complete) return;
      items = selectDiscoveries(_pool, library, _now());
      notifyListeners();
      if (_fetchedAt != null &&
          !_fetchedAt!.isAfter(_now()) &&
          _now().difference(_fetchedAt!) < const Duration(hours: 6))
        return;
      final seeds = taste();
      if (seeds.isEmpty || !request.active) return;
      if (_attemptAt != null &&
          _now().difference(_attemptAt!) < const Duration(minutes: 15))
        return;
      final pool = await request.run(() => catalog.candidates(seeds, request));
      if (!current()) return;
      _attemptAt = pool == null || pool.isEmpty ? _now() : null;
      // Library mutations cancel this generation before it can publish.
      if (pool != null && pool.isNotEmpty) {
        final previous = {for (final song in _pool) songIdentity(song): song};
        final days = _fetchedAt == null
            ? 0.0
            : _now().difference(_fetchedAt!).inMinutes / 1440;
        _pool = pool.take(120).map((song) {
          final oldViews = previous[songIdentity(song)]?['discoveryViews'];
          final newViews = song['discoveryViews'];
          return <dynamic, dynamic>{
            ...song,
            if (days > 0 &&
                oldViews is num &&
                newViews is num &&
                newViews >= oldViews)
              'discoveryViewsPerDay': (newViews - oldViews) / days,
          };
        }).toList();
        _fetchedAt = _now();
        items = selectDiscoveries(_pool, library, _now());
        if (writeCache != null) {
          unawaited(
            writeCache!({'at': _fetchedAt!.toIso8601String(), 'songs': _pool})
                .catchError((Object _) {}),
          );
        }
      }
    } catch (_) {
      // Discovery failures never produce a popup or affect the rest of Home.
    } finally {
      if (current()) {
        loading = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _request?.cancel();
    _debounce?.cancel();
    offline.removeListener(_changed);
    for (final input in changes) input.removeListener(_changed);
    for (final input in tasteChanges) input.removeListener(_tasteChanged);
    super.dispose();
  }
}
