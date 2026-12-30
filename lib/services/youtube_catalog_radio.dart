import 'package:musify/constants/artist_constants.dart';
import 'package:musify/services/artist_service.dart';
import 'package:musify/services/catalog_radio_service.dart';
import 'package:musify/services/data_manager.dart';
import 'package:musify/services/lyrics/lyrics_query.dart' show cleanArtist;
import 'package:musify/services/radio_music_catalog.dart';
import 'package:musify/services/song_radio_service.dart';
import 'package:musify/utilities/formatter.dart';
import 'package:youtube_music_explode_dart/youtube_music_explode_dart.dart';

typedef DiscoveryBrowse = Future<Map<String, dynamic>> Function(
  String id, {
  String? params,
  String? continuation,
});

Iterable<Map> radioNodes(dynamic value) sync* {
  if (value is Map) {
    yield value;
    for (final v in value.values) {
      yield* radioNodes(v);
    }
  } else if (value is List) {
    for (final v in value) {
      yield* radioNodes(v);
    }
  }
}

String radioText(dynamic value) => value is Map
    ? (value['simpleText']?.toString() ??
          (value['runs'] as List? ?? const [])
              .whereType<Map>()
              .map((r) => r['text'] ?? '')
              .join())
    : '';
dynamic radioAt(dynamic value, List<String> path) {
  for (final key in path) {
    if (value is! Map) return null;
    value = value[key];
  }
  return value;
}

class YouTubeCatalogRadio implements CatalogRadioProvider {
  YouTubeCatalogRadio({
    DiscoveryBrowse? browse,
    Future<Map<String, dynamic>?> Function(String)? profile,
    Future<Map<String, dynamic>?> Function(String)? artistPage,
    Future<List<Map<String, dynamic>>> Function(String)? artists,
    RadioMusicCatalog? relatedCatalog,
  }) : _browseOverride = browse,
       _profile = profile ?? _catalogArtistProfile,
       _artistPage =
           artistPage ??
           ((name) => getArtistProfile(name, preferredName: name)),
       _artists = artists ?? searchVerifiedArtists,
       _related = relatedCatalog ?? RadioMusicCatalog();
  final DiscoveryBrowse? _browseOverride;
  final Future<Map<String, dynamic>?> Function(String) _profile;
  final Future<Map<String, dynamic>?> Function(String) _artistPage;
  final Future<List<Map<String, dynamic>>> Function(String) _artists;
  final RadioMusicCatalog _related;
  final _pools = <RadioGenre, List<GenreTrack>>{};

  @override
  Future<Map?> artistProfile(String id, RadioRequest request) async {
    if (!RegExp(r'^UC[A-Za-z0-9_-]{22}$').hasMatch(id)) return null;
    final p = await request.run(() => _profile(id));
    return p?['ytid'] == id && p?['isVerifiedArtist'] == true ? p : null;
  }

  @override
  Future<Map?> artistForSong(Map song, RadioRequest request) async {
    if (!canStartSongRadio(song)) return null;
    final name = cleanArtist(song['artist']?.toString() ?? '');
    if (name.isEmpty) return null;
    final id = song['artistId']?.toString();
    final named = {'artist': name};
    bool matches(Map? p) =>
        p != null &&
        p['isVerifiedArtist'] == true &&
        RegExp(r'^UC[A-Za-z0-9_-]{22}$').hasMatch('${p['ytid']}') &&
        radioArtistKey({'artist': cleanArtist('${p['title']}')}) ==
            radioArtistKey(named);
    if (id != null && RegExp(r'^UC[A-Za-z0-9_-]{22}$').hasMatch(id)) {
      final known = await request.run(() => _profile(id));
      if (matches(known)) return known;
    }
    // The artist page already resolves legacy songs without artistId. Reuse its
    // data service, not a hidden route or a requirement for an exact video hit.
    final candidates = await request.run(() => _artists(name));
    final exact = (candidates ?? <Map>[])
        .where(
          (a) =>
              radioArtistKey({'artist': cleanArtist('${a['title']}')}) ==
              radioArtistKey(named),
        )
        .map((a) => '${a['ytid']}')
        .toSet();
    if (exact.length != 1) return null; // Never guess between namesakes.
    final p = await request.run(() => _artistPage(name));
    if (!matches(p)) return null;
    if (exact.contains(p!['ytid'])) return p;
    // Search may return a topic/legacy alias while the artist page points to
    // another canonical ID (e.g. Nina Simone). Confirm that header mapping.
    final canonical = await request.run(() => _profile(exact.single));
    return matches(canonical) && canonical!['ytid'] == p['ytid'] ? p : null;
  }

  static Future<Map<String, dynamic>?> _catalogArtistProfile(String id) async {
    final cached = await getData(
      'cache',
      'artist_profile_v${artistProfileCacheVersion}_$id',
    );
    if (cached is Map &&
        cached['isVerifiedArtist'] == true &&
        cached['ytid'] == id)
      return Map<String, dynamic>.from(cached);
    // A real Music header establishes the canonical ID, including VEVO aliases.
    // Do not invoke the name-based fallback of the general artist-page resolver.
    final p = await ytMusicClient.music.getArtistProfile(id);
    if (p.name.isEmpty || p.topSongs.isEmpty) return null;
    return {
      'ytid': p.id,
      'title': p.name,
      'isVerifiedArtist': true,
      'topSongs': [
        for (final (i, song) in p.topSongs.indexed)
          {
            'song': returnSongLayout(i, song.video),
            'playCount': song.playCount,
          },
      ],
      'relatedArtists': [
        for (final a in p.relatedArtists)
          {'ytid': a.id, 'title': a.name, 'isVerifiedArtist': true},
      ],
    };
  }

  @override
  Future<List<Map>> related(Map song, RadioRequest request) =>
      _related.related(song, request);

  /// Fixed editorial IDs audited against the public catalog. Home exposes the
  /// catalog without network work; every launch rechecks the collection header
  /// and every row must carry membership in that exact playlist.
  @override
  Future<List<GenreSource>> genreSources(RadioRequest request) async =>
      request.active ? editorialRadioSources : const [];

  @override
  Future<List<GenreTrack>> genreTracks(
    RadioGenre genre,
    RadioRequest request,
  ) async {
    if (_pools[genre] case final cached?) return cached;
    final sources = (await genreSources(request))
        .where((s) => s.genre == genre)
        .toList();
    if (!request.active) return [];
    final transport = request.carSearch && _browseOverride == null
        ? YoutubeMusicExplode()
        : null;
    final browse =
        _browseOverride ??
        (transport ?? ytMusicClient).music.browseRadioDiscovery;
    try {
      final groups = await Future.wait([
        for (final source in sources) _readSource(source, request, browse),
      ]);
      final result = groups.expand((g) => g).toList();
      if (request.active && result.isNotEmpty) _pools[genre] = result;
      return result;
    } finally {
      transport?.close();
    }
  }

  Future<List<GenreTrack>> _readSource(
    GenreSource source,
    RadioRequest request,
    DiscoveryBrowse browse,
  ) async {
    final result = <GenreTrack>[];
    var page = await request.run(() => browse(source.id));
    if (page == null || !validEditorialPlaylist(page, source)) return [];
    final tokens = <String>{};
    for (var i = 0; i < 5 && page != null && request.active; i++) {
      result.addAll(
        parseEditorialTracks(
          page,
          playlistId: source.id.substring(2),
        ).map((song) => GenreTrack(song, source)),
      );
      String? token;
      for (final n in radioNodes(page)) {
        final c = n['nextContinuationData'];
        if (c is Map && c['continuation'] is String) {
          token = c['continuation'];
          break;
        }
        final command = radioAt(n, [
          'continuationItemRenderer',
          'continuationEndpoint',
          'continuationCommand',
          'token',
        ]);
        if (command is String) {
          token = command;
          break;
        }
      }
      if (token == null || !tokens.add(token) || result.length >= 400) break;
      final next = token;
      page = await request.run(() => browse(source.id, continuation: next));
    }
    return result.take(400).toList();
  }
}

bool validEditorialPlaylist(Map page, GenreSource source) {
  if (!editorialRadioSources.any(
    (s) =>
        s.id == source.id && s.title == source.title && s.genre == source.genre,
  ))
    return false;
  for (final node in radioNodes(page['header'])) {
    for (final key in [
      'musicResponsiveHeaderRenderer',
      'musicDetailHeaderRenderer',
    ]) {
      final header = node[key];
      if (header is Map && radioText(header['title']) == source.title)
        return true;
    }
  }
  // Responsive headers may be embedded in the contents on tablets/new clients.
  for (final node in radioNodes(page['contents'])) {
    final header = node['musicResponsiveHeaderRenderer'];
    if (header is Map && radioText(header['title']) == source.title)
      return true;
  }
  return false;
}

List<Map> parseEditorialTracks(Map page, {String? playlistId}) {
  final result = <Map>[];
  for (final node in radioNodes(
    page['contents'] ??
        page['continuationContents'] ??
        page['onResponseReceivedActions'],
  )) {
    final row = node['musicResponsiveListItemRenderer'];
    if (row is! Map || row['isLive'] == true) continue;
    final id = radioAt(row, ['playlistItemData', 'videoId']);
    if (id is! String || !RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(id)) continue;
    final columns = row['flexColumns'] as List? ?? const [];
    if (columns.isEmpty) continue;
    final title = radioText(
      radioAt(columns.first, [
        'musicResponsiveListItemFlexColumnRenderer',
        'text',
      ]),
    );
    final artists = <(String, String)>[];
    final titleRuns = radioAt(columns.first, [
      'musicResponsiveListItemFlexColumnRenderer',
      'text',
      'runs',
    ]);
    Map? watch;
    for (final run
        in (titleRuns is List ? titleRuns : const []).whereType<Map>()) {
      final endpoint = radioAt(run, ['navigationEndpoint', 'watchEndpoint']);
      if (endpoint is Map && endpoint['videoId'] == id) {
        watch = endpoint;
        break;
      }
    }
    final kind = radioAt(watch, [
      'watchEndpointMusicSupportedConfigs',
      'watchEndpointMusicConfig',
      'musicVideoType',
    ]);
    if (watch == null ||
        (playlistId != null && watch['playlistId'] != playlistId) ||
        !{
          'MUSIC_VIDEO_TYPE_ATV',
          'MUSIC_VIDEO_TYPE_OMV',
          'MUSIC_VIDEO_TYPE_UGC',
        }.contains(kind))
      continue;
    for (final column in columns.skip(1)) {
      final runs = radioAt(column, [
        'musicResponsiveListItemFlexColumnRenderer',
        'text',
        'runs',
      ]);
      for (final run in (runs is List ? runs : const []).whereType<Map>()) {
        final endpoint = radioAt(run, ['navigationEndpoint', 'browseEndpoint']);
        if (endpoint is Map &&
            '${endpoint['browseId']}'.startsWith('UC') &&
            radioAt(endpoint, [
                  'browseEndpointContextSupportedConfigs',
                  'browseEndpointContextMusicConfig',
                  'pageType',
                ]) ==
                'MUSIC_PAGE_TYPE_ARTIST')
          artists.add(('${run['text']}', '${endpoint['browseId']}'));
      }
    }
    if (artists.isEmpty || title.isEmpty) continue;
    final fixed = row['fixedColumns'];
    final length = fixed is List && fixed.isNotEmpty
        ? radioText(
            radioAt(fixed.first, [
              'musicResponsiveListItemFixedColumnRenderer',
              'text',
            ]),
          )
        : '';
    if (length.toUpperCase() == 'LIVE' ||
        !RegExp(r'^\d+:\d\d(?::\d\d)?$').hasMatch(length))
      continue;
    final seconds = length.split(':').fold(0, (a, v) => a * 60 + int.parse(v));
    final thumbnails = radioAt(row, [
      'thumbnail',
      'musicThumbnailRenderer',
      'thumbnail',
      'thumbnails',
    ]);
    final images = thumbnails is List
        ? thumbnails.whereType<Map>().toList()
        : <Map>[];
    final song = <String, dynamic>{
      'ytid': id,
      'title': title,
      'artist': artists.first.$1,
      'artistId': artists.first.$2,
      'artistIds': artists.map((a) => a.$2).toList(),
      'duration': seconds,
      'isLive': false,
      'radioMusicVerified': true,
      if (images.isNotEmpty) ...{
        'highResImage': images.last['url'],
        'lowResImage': images.first['url'],
      },
    };
    if (validRadioCandidate(song)) result.add(song);
  }
  return result;
}
