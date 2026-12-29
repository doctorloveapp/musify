import 'package:hive/hive.dart';
import 'package:musify/constants/artist_constants.dart';
import 'package:musify/main.dart' show logger;
import 'package:musify/services/artist_service.dart' show ytMusicClient;
import 'package:musify/services/common_services.dart';
import 'package:musify/services/data_manager.dart';
import 'package:musify/services/new_discoveries_catalog.dart';
import 'package:musify/services/new_discoveries_service.dart';
import 'package:musify/services/playlist_download_service.dart';
import 'package:musify/services/playlists_manager.dart';
import 'package:musify/services/proxy_manager.dart';
import 'package:musify/services/settings_manager.dart';
import 'package:musify/utilities/formatter.dart';
import 'package:musify/utilities/song_source.dart';

/// The application adapter is read-only with respect to the user's collections.
/// Unknown online membership fails closed; Home itself never awaits this index.
class DiscoveryLibraryAdapter {
  DiscoveryLibraryAdapter({this.loadMembership});

  final Future<List<Map>> Function(String, DiscoveryRequest)? loadMembership;
  static const _prefix = 'discoveryMembership_v2_';
  final _resolved = <String, Map>{};

  bool relevantCacheChange(BoxEvent event) {
    final key = event.key;
    if (key is! String ||
        key.endsWith('_date') ||
        (!key.startsWith('playlistSongs') &&
            !key.startsWith('artist_album_'))) {
      return false;
    }
    final watched = _collections().remote;
    return watched.any(
      (id) =>
          key == 'playlistSongs$id' ||
          (id.startsWith('MPRE') &&
              key.startsWith('artist_album_') &&
              key.endsWith('_$id')),
    );
  }

  ({List<dynamic> songs, Set<String> remote}) _collections() {
    final songs = <dynamic>[...userLikedSongsList.value];
    final remote = <String>{...userPlaylists.value};
    void visit(dynamic entry, {bool offlineCopy = false}) {
      if (entry is! Map) {
        songs.add(entry);
        return;
      }
      if (entry['playlists'] case final List children) {
        for (final child in children) {
          visit(child, offlineCopy: offlineCopy);
        }
        return;
      }
      if (isArtistPlaylist(entry)) return;
      final id = entry['ytid']?.toString().trim();
      final list = entry['list'];
      if (list is List) songs.addAll(list);
      if (id == null || id.isEmpty) {
        if (list is! List) songs.add(null);
        return;
      }
      if (entry['source'] == 'user-created' || id.startsWith('customId-')) {
        if (list is! List) songs.add(null);
      } else if (!offlineCopy ||
          entry['source'] == 'user-youtube' ||
          id.startsWith('MPRE')) {
        remote.add(id);
      }
    }

    for (final entry in [
      ...userCustomPlaylists.value,
      ...userPlaylistFolders.value,
      ...userLikedPlaylists.value,
    ]) {
      visit(entry);
    }
    for (final entry in offlinePlaylistService.offlinePlaylists.value) {
      visit(entry, offlineCopy: true);
    }
    for (final entry in [...onlinePlaylists.value, ...playlists]) {
      if (!remote.contains(entry['ytid']?.toString())) continue;
      if (entry['list'] case final List list) songs.addAll(list);
    }
    return (songs: songs, remote: remote);
  }

  DateTime? _date(dynamic value) =>
      value is DateTime ? value : DateTime.tryParse('$value');

  String? _sourceRevision(String id) {
    final box = Hive.box('cache');
    final key = id.startsWith('MPRE')
        ? 'artist_album_v${artistAlbumCacheVersion}_$id'
        : 'playlistSongs$id';
    return _date(box.get('${key}_date'))?.toIso8601String();
  }

  Map? _verified(String id) {
    final cached = _resolved[id] ?? Hive.box('cache').get('$_prefix$id');
    if (cached is! Map || cached['songs'] is! List) return null;
    final checked = _date(cached['checked']);
    final now = DateTime.now();
    if (checked == null ||
        checked.isAfter(now) ||
        now.difference(checked) >= playlistCacheDuration ||
        cached['revision'] != _sourceRevision(id))
      return null;
    return cached;
  }

  DiscoveryLibrary known() {
    final snapshot = _collections();
    var complete = true;
    final box = Hive.box('cache');
    for (final id in snapshot.remote) {
      final verified = _verified(id);
      if (verified != null) {
        snapshot.songs.addAll(verified['songs'] as List);
      } else {
        complete = false;
      }
      if (box.get('playlistSongs$id') case final List cached) {
        snapshot.songs.addAll(cached);
      }
    }
    return DiscoveryLibrary(snapshot.songs, complete: complete);
  }

  Future<DiscoveryLibrary> resolve(DiscoveryRequest request) async {
    final remote = _collections().remote;
    _resolved.removeWhere((id, _) => !remote.contains(id));
    final missing = remote.where((id) => _verified(id) == null).iterator;

    Future<void> worker() async {
      while (request.active && !offlineMode.value && missing.moveNext()) {
        final id = missing.current;
        final revision = _sourceRevision(id);
        final list = await request.run<List<Map>>(() async {
          final load = loadMembership;
          if (load != null) return load(id, request);
          if (id.startsWith('MPRE')) {
            final album = await ytMusicClient.music.getAlbum(id);
            if (album.tracks.isEmpty) throw StateError('Unverified album');
            return album.tracks
                .map(
                  (video) => {
                    ...returnSongLayout(0, video),
                    'discoveryRawTitle': video.title,
                  },
                )
                .toList();
          }
          return ProxyManager()
              .getClientSync()
              .playlists
              .getVideos(
                id,
                requireComplete: true,
                isCurrent: () => request.active && !offlineMode.value,
              )
              .map(
                (video) => {
                  ...returnSongLayout(0, video),
                  'discoveryRawTitle': video.title,
                },
              )
              .toList();
        });
        if (list == null || !request.active || revision != _sourceRevision(id))
          continue;
        final verified = {
          'checked': DateTime.now().toIso8601String(),
          'revision': revision,
          'songs': [
            for (final song in list)
              {
                'ytid': song['ytid'],
                'artist': song['artist'],
                'title': song['title'],
                'discoveryRawTitle': song['discoveryRawTitle'],
              },
          ],
        };
        _resolved[id] = verified;
        await addOrUpdateData('cache', '$_prefix$id', verified);
      }
    }

    await Future.wait([worker(), worker()]);
    return known();
  }
}

NewDiscoveriesController createNewDiscoveriesController() {
  final library = DiscoveryLibraryAdapter();
  return NewDiscoveriesController(
    offline: offlineMode,
    changes: [
      userLikedSongsList,
      userCustomPlaylists,
      userPlaylistFolders,
      userLikedPlaylists,
      userPlaylists,
      onlinePlaylists,
      offlinePlaylistService.offlinePlaylists,
    ],
    tasteChanges: [userRecentlyPlayed],
    knownLibrary: library.known,
    resolveLibrary: library.resolve,
    membershipChanges: Hive.box('cache')
        .watch()
        .where(library.relevantCacheChange)
        .map<void>((_) {}),
    diagnostics: logger.log,
    recentIds: () => userRecentlyPlayed.value
        .whereType<Map>()
        .take(20)
        .map(songIdentity)
        .nonNulls
        .toSet(),
    taste: () => discoveryTaste(
      userLikedSongsList.value,
      userRecentlyPlayed.value,
      playlists: getUserCustomPlaylists().expand(
        (list) => (list['list'] as List? ?? const []).take(20),
      ),
    ),
    catalog: YouTubeDiscoveriesCatalog(),
    readCache: () async {
      final cached = await getData('cache', 'newDiscoveries_v2');
      return cached is Map ? cached : null;
    },
    writeCache: (value) => addOrUpdateData('cache', 'newDiscoveries_v2', value),
  );
}
