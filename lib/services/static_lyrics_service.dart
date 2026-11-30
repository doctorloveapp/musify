import 'dart:async';

/// Static-mode only. Never calls LRCLIB or changes synchronized lyrics caching.
class StaticLyricsService {
  StaticLyricsService({required this.lookup, DateTime Function()? now})
    : _now = now ?? DateTime.now;
  final Future<String?> Function(String artist, String title) lookup;
  final DateTime Function() _now;
  final _cache = <String, ({String? text, DateTime at})>{};
  final _pending = <String, Future<String?>>{};
  static const capacity = 50;

  Future<String?> fetch(String artist, String title) {
    final key = '$artist\u0000$title';
    final cached = _cache.remove(key);
    if (cached != null &&
        _now().difference(cached.at) <
            (cached.text == null
                ? const Duration(minutes: 5)
                : const Duration(hours: 6))) {
      _cache[key] = cached;
      return Future.value(cached.text);
    }
    return _pending[key] ??= Future.microtask(() => _fetch(key, artist, title));
  }

  Future<String?> _fetch(String key, String artist, String title) async {
    try {
      final text = await lookup(
        artist,
        title,
      ).timeout(const Duration(seconds: 30));
      final value = text == null || text.trim().isEmpty ? null : text;
      _cache[key] = (text: value, at: _now());
      while (_cache.length > capacity) {
        _cache.remove(_cache.keys.first);
      }
      return value;
    } catch (_) {
      // Provider exceptions are not confirmed misses: allow another attempt.
      return null;
    } finally {
      unawaited(_pending.remove(key));
    }
  }
}
