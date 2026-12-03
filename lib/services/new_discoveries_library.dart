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

/// The application adapter is read-only with respect to the user's collections.
/// Unknown online membership fails closed; Home itself never awaits this index.
class DiscoveryLibraryAdapter {
  final _resolved = <String, List>{};

  ({List songs, Set<String> missing}) _snapshot() {
    final songs = <dynamic>[...userLikedSongsList.value];
    final missing = <String>{};
    final known = <String>{};
    void visit(dynamic entry) {
      if (entry is! Map) return;
      if (entry['playlists'] is List) {
        for (final child in entry['playlists']) visit(child);
        return;
      }
      if (isArtistPlaylist(entry)) return;
      final id = entry['ytid']?.toString();
      final list = entry['list'];
      if (list is List &&
          (list.isNotEmpty || entry['source'] == 'user-created')) {
        songs.addAll(list);
        if (id != null) known.add(id);
      } else if (id != null && id.isNotEmpty) {
        if (_resolved.containsKey(id)) {
          songs.addAll(_resolved[id]!);
          known.add(id);
        } else {
          missing.add(id);
        }
      }
    }

    for (final entry in [
      ...userCustomPlaylists.value,
      ...userPlaylistFolders.value,
      ...userLikedPlaylists.value,
      ...offlinePlaylistService.offlinePlaylists.value,
    ])
      visit(entry);
    final ownedIds = userPlaylists.value.toSet();
    for (final entry in [...onlinePlaylists.value, ...playlists]) {
      if (ownedIds.contains(entry['ytid']?.toString())) visit(entry);
    }
    for (final id in ownedIds) {
      if (!known.contains(id)) visit({'ytid': id});
    }
    missing.removeAll(known);
    return (songs: songs, missing: missing);
  }

  DiscoveryLibrary known() {
    final snapshot = _snapshot();
    return DiscoveryLibrary(snapshot.songs, complete: snapshot.missing.isEmpty);
  }

  Future<DiscoveryLibrary> resolve(DiscoveryRequest request) async {
    final snapshot = _snapshot();
    for (final id in snapshot.missing) {
      if (!request.active || offlineMode.value) break;
      final list = await request.run<List>(() async {
        final cached = await getData('cache', 'playlistSongs$id');
        if (cached is List && cached.isNotEmpty) return cached;
        if (id.startsWith('MPRE')) {
          final album = await ytMusicClient.music.getAlbum(id);
          return album.tracks
              .map((video) => returnSongLayout(0, video))
              .toList();
        }
        return (await ProxyManager()
                .getClientSync()
                .playlists
                .getVideos(id)
                .toList())
            .map((video) => returnSongLayout(0, video))
            .toList();
      });
      if (list != null && !request.cancelled) _resolved[id] = list;
    }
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
    taste: () =>
        discoveryTaste(userLikedSongsList.value, userRecentlyPlayed.value),
    catalog: YouTubeDiscoveriesCatalog(),
    readCache: () async {
      final cached = await getData('cache', 'newDiscoveries_v1');
      return cached is Map ? cached : null;
    },
    writeCache: (value) => addOrUpdateData('cache', 'newDiscoveries_v1', value),
  );
}
