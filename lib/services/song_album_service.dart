import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:musify/utilities/song_source.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

typedef AlbumLookup = Future<Map<String, dynamic>> Function(String videoId);

/// On-demand catalog lookup, not a playback client or a title-based guess.
class SongAlbumService {
  SongAlbumService({AlbumLookup? lookup, DateTime Function()? now})
    : _lookup = lookup ?? _fetch,
      _now = now ?? DateTime.now;
  static final instance = SongAlbumService();
  final AlbumLookup _lookup;
  final DateTime Function() _now;
  final _pending = <String, Future<String?>>{};
  final _albumPending = <String, Future<Map<String, dynamic>?>>{};
  final _cache = <String, ({String? id, DateTime at})>{};

  static String? validAlbumId(dynamic raw) {
    if (raw is! String) return null;
    final id = raw.trim();
    return RegExp(r'^MPRE[a-zA-Z0-9_-]+$').hasMatch(id) ? id : null;
  }

  static bool isLocalTrack(Map song) =>
      isDeviceLocalSong(song) ||
      (songIdentity(song)?.startsWith('local:') ?? false);

  Future<Map<String, dynamic>?> loadAlbum(
    String id,
    Future<Map<String, dynamic>?> Function(String) loader,
  ) {
    return _albumPending[id] ??= Future.microtask(() async {
      try {
        return await loader(id).timeout(const Duration(seconds: 15));
      } finally {
        unawaited(_albumPending.remove(id));
      }
    });
  }

  static String? metadataAlbumId(Map song) {
    for (final value in [
      song['albumId'],
      song['albumBrowseId'],
      if (song['album'] is Map) ...[
        song['album']['id'],
        song['album']['browseId'],
        song['album']['ytid'],
      ],
    ]) {
      final id = validAlbumId(value);
      if (id != null) return id;
    }
    return null;
  }

  Future<String?> resolve(Map song) {
    if (isLocalTrack(song) || song['isLive'] == true) return Future.value();
    final direct = metadataAlbumId(song);
    if (direct != null) return Future.value(direct);
    final id = songIdentity(song);
    if (id == null || !VideoId.validateVideoId(id)) return Future.value();
    final cached = _cache.remove(id);
    if (cached != null &&
        _now().difference(cached.at) <
            (cached.id == null
                ? const Duration(minutes: 5)
                : const Duration(minutes: 30))) {
      _cache[id] = cached;
      return Future.value(cached.id);
    }
    return _pending[id] ??= Future.microtask(() => _resolve(id));
  }

  Future<String?> _resolve(String id) async {
    try {
      final data = await _lookup(id).timeout(const Duration(seconds: 12));
      final album = parseAlbum(data, id);
      _cache[id] = (id: album, at: _now());
      while (_cache.length > 64) {
        _cache.remove(_cache.keys.first);
      }
      return album;
    } catch (_) {
      return null;
    } finally {
      unawaited(_pending.remove(id));
    }
  }

  /// Never take an album from a recommended video or unrelated tab.
  static String? parseAlbum(Map data, String videoId) {
    String? browseId(dynamic node) {
      if (node is Map) {
        final endpoint = node['browseEndpoint'];
        if (endpoint is Map) {
          final id = validAlbumId(endpoint['browseId']);
          if (id != null) return id;
        }
        for (final value in node.values) {
          final found = browseId(value);
          if (found != null) return found;
        }
      } else if (node is List) {
        for (final value in node) {
          final found = browseId(value);
          if (found != null) return found;
        }
      }
      return null;
    }

    String? visit(dynamic node) {
      if (node is Map) {
        final row = node['playlistPanelVideoRenderer'];
        if (row is Map && row['videoId'] == videoId) return browseId(row);
        for (final value in node.values) {
          final found = visit(value);
          if (found != null) return found;
        }
      } else if (node is List) {
        for (final value in node) {
          final found = visit(value);
          if (found != null) return found;
        }
      }
      return null;
    }

    return visit(data);
  }

  static Future<Map<String, dynamic>> _fetch(String videoId) async {
    final client = http.Client();
    try {
      // Same WEB_REMIX catalog context used by the existing MusicClient.
      final response = await client
          .post(
            Uri.https('music.youtube.com', '/youtubei/v1/next'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'videoId': videoId,
              'context': {
                'client': {
                  'clientName': 'WEB_REMIX',
                  'clientVersion': '1.20240101.01.00',
                  'hl': 'en',
                },
              },
            }),
          )
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) throw StateError('Album lookup failed');
      final data = jsonDecode(response.body);
      if (data is! Map<String, dynamic>)
        throw const FormatException('Invalid catalog response');
      return data;
    } finally {
      client.close();
    }
  }
}
