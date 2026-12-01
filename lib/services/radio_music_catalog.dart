import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:musify/services/song_radio_service.dart';
import 'package:musify/utilities/song_source.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

typedef MusicRadioLookup = Future<Map<String, dynamic>> Function(
  String videoId,
);

/// Radio candidates must come from typed music rows, not general Watch Next.
/// Uses the same WEB_REMIX catalog context as the existing album lookup. This
/// does not resolve streams or change any playback/proxy/header policy.
class RadioMusicCatalog {
  RadioMusicCatalog({MusicRadioLookup? lookup}) : _lookup = lookup ?? _fetch;
  final MusicRadioLookup _lookup;

  Future<List<Map>> related(Map song, RadioRequest request) async {
    final id = songIdentity(song);
    if (!canStartSongRadio(song) ||
        id == null ||
        !VideoId.validateVideoId(id)) {
      return [];
    }
    final response = await request.run(() => _lookup(id));
    return response == null ? [] : parse(response);
  }

  static List<Map> parse(Map response) {
    final songs = <Map>[];
    final seen = <String>{};
    void visit(dynamic node) {
      if (node is Map) {
        final panel = node['playlistPanelRenderer'];
        if (panel is Map) {
          final contents = panel['contents'];
          if (contents is List) {
            for (final item in contents.whereType<Map>()) {
              final row = item['playlistPanelVideoRenderer'];
              if (row is! Map) continue;
              final song = _track(row);
              if (song != null && seen.add(song['ytid'])) songs.add(song);
            }
          }
          return; // never traverse nested menus, ads or unrelated shelves
        }
        for (final value in node.values) visit(value);
      } else if (node is List) {
        for (final item in node) visit(item);
      }
    }

    // Error/overlay payloads must not be interpreted as a queue.
    visit(response['contents']);
    return songs.take(65).toList(growable: false);
  }

  static dynamic _at(dynamic node, List<String> path) {
    for (final key in path) {
      if (node is! Map) return null;
      node = node[key];
    }
    return node;
  }

  static String _text(dynamic node) {
    if (node is! Map) return '';
    if (node['simpleText'] is String) return node['simpleText'];
    final runs = node['runs'];
    return runs is List
        ? runs.whereType<Map>().map((r) => r['text'] ?? '').join()
        : '';
  }

  static Map? _track(Map row) {
    final id = row['videoId'];
    final title = _text(row['title']).trim();
    final watch = _at(row, ['navigationEndpoint', 'watchEndpoint']);
    final kind = _at(watch, [
      'watchEndpointMusicSupportedConfigs',
      'watchEndpointMusicConfig',
      'musicVideoType',
    ]);
    if (id is! String ||
        !VideoId.validateVideoId(id) ||
        title.isEmpty ||
        watch is! Map ||
        watch['videoId'] != id ||
        !{
          'MUSIC_VIDEO_TYPE_ATV',
          'MUSIC_VIDEO_TYPE_OMV',
          'MUSIC_VIDEO_TYPE_UGC',
        }.contains(kind))
      return null;
    final artists = <(String, String)>[];
    String? albumId, albumTitle;
    final runs = _at(row, ['longBylineText', 'runs']);
    if (runs is List) {
      for (final run in runs.whereType<Map>()) {
        final browse = _at(run, ['navigationEndpoint', 'browseEndpoint']);
        final pageType = _at(browse, [
          'browseEndpointContextSupportedConfigs',
          'browseEndpointContextMusicConfig',
          'pageType',
        ]);
        final browseId = browse is Map ? browse['browseId'] : null;
        final name = run['text']?.toString().trim() ?? '';
        if (browseId is! String || name.isEmpty) continue;
        if (pageType == 'MUSIC_PAGE_TYPE_ARTIST' && browseId.startsWith('UC')) {
          artists.add((name, browseId));
        } else if (pageType == 'MUSIC_PAGE_TYPE_ALBUM' &&
            browseId.startsWith('MPRE')) {
          albumId = browseId;
          albumTitle = name;
        }
      }
    }
    // UGC is ambiguous: accept only with both canonical artist and album.
    // Podcasts/unknown types and plain uploader names are never music proof.
    if (artists.isEmpty || (kind == 'MUSIC_VIDEO_TYPE_UGC' && albumId == null))
      return null;
    final length = _text(row['lengthText']).trim();
    if (row['isLive'] == true || length.toUpperCase() == 'LIVE') return null;
    final badges = row['badges'];
    if (badges is List &&
        badges.whereType<Map>().any(
          (b) =>
              _at(b, ['liveBadgeRenderer']) != null ||
              _at(b, ['metadataBadgeRenderer', 'icon', 'iconType']) == 'LIVE' ||
              _at(b, ['metadataBadgeRenderer', 'style']) ==
                  'BADGE_STYLE_TYPE_LIVE_NOW',
        ))
      return null;
    int? seconds;
    if (length.isNotEmpty) {
      final parts = length.split(':');
      if (parts.length < 2 ||
          parts.length > 3 ||
          parts.any((p) => int.tryParse(p) == null))
        return null;
      seconds = parts.fold<int>(0, (v, p) => v * 60 + int.parse(p));
    }
    final rawImages = _at(row, ['thumbnail', 'thumbnails']);
    final images = rawImages is List
        ? rawImages.whereType<Map>().where((i) => i['url'] is String).toList()
        : <Map>[];
    final song = {
      'ytid': id,
      'title': title,
      'artist': artists.first.$1,
      'artistId': artists.first.$2,
      'videoAuthor': artists.first.$1,
      'duration': seconds,
      'isLive': false,
      'radioMusicVerified': true,
      if (albumId != null) 'albumId': albumId,
      if (albumTitle != null) 'album': albumTitle,
      if (images.isNotEmpty) ...{
        'image': images.last['url'],
        'highResImage': images.last['url'],
        'lowResImage': images.first['url'],
      },
    };
    return validRadioCandidate(song) ? song : null;
  }

  static Future<Map<String, dynamic>> _fetch(String videoId) async {
    final client = http.Client();
    try {
      final response = await client
          .post(
            Uri.https('music.youtube.com', '/youtubei/v1/next'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'videoId': videoId,
              'playlistId': 'RDAMVM$videoId',
              'isAudioOnly': true,
              'context': {
                'client': {
                  'clientName': 'WEB_REMIX',
                  'clientVersion': '1.20240101.01.00',
                  'hl': 'en',
                },
              },
            }),
          )
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200)
        throw StateError('Music radio catalog unavailable');
      final result = jsonDecode(response.body);
      if (result is! Map<String, dynamic>)
        throw const FormatException('Invalid music radio response');
      return result;
    } finally {
      client.close();
    }
  }
}
