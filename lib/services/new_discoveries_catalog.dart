import 'package:musify/services/artist_service.dart' show ytMusicClient;
import 'package:musify/services/new_discoveries_service.dart';
import 'package:musify/services/proxy_manager.dart';
import 'package:musify/utilities/formatter.dart';
import 'package:musify/utilities/song_source.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import 'package:youtube_music_explode_dart/youtube_music_explode_dart.dart';

/// Uses the existing artist catalog and managed metadata client. Never resolves
/// a playback manifest, changes client headers, or falls back to another source.
class YouTubeDiscoveriesCatalog implements DiscoveriesCatalog {
  YouTubeDiscoveriesCatalog({
    Future<List<MusicArtist>> Function(String)? artists,
    Future<MusicArtistProfile> Function(String)? profile,
    Future<MusicReleasePage> Function(String)? album,
    Future<List<Video>> Function(String)? search,
    DateTime Function()? now,
  }) : _artists = artists ?? ytMusicClient.music.searchArtists,
       _profile = profile ?? ytMusicClient.music.getArtistProfile,
       _album = album ?? ytMusicClient.music.getAlbum,
       _search =
           search ??
           ((artist) async =>
               (await ProxyManager().getClientSync().search.search(
                 artist,
                 filter: UploadDateFilter.lastYear,
               )).toList()),
       _now = now ?? DateTime.now;
  final Future<List<MusicArtist>> Function(String) _artists;
  final Future<MusicArtistProfile> Function(String) _profile;
  final Future<MusicReleasePage> Function(String) _album;
  final Future<List<Video>> Function(String) _search;
  final DateTime Function() _now;

  @override
  Future<List<Map>> candidates(
    List<Map> taste,
    DiscoveryRequest request,
  ) async {
    final profiles = <(MusicArtistProfile, double)>[];
    await Future.wait(
      taste.take(3).map((seed) async {
        final name = seed['artist']?.toString() ?? '';
        final artists = await request.run(() => _artists(name));
        if (artists == null) return;
        final exact = artists.where(
          (artist) => discoveryArtist(artist.name) == discoveryArtist(name),
        );
        if (exact.isEmpty) return;
        final profile = await request.run(() => _profile(exact.first.id));
        if (profile != null && !request.cancelled) profiles.add((profile, 1));
      }),
    );
    if (profiles.isNotEmpty && request.active) {
      final ids = profiles.map((p) => p.$1.id).toSet();
      final seenRelated = <String>{};
      final related = profiles
          .expand((p) => p.$1.relatedArtists)
          .where(
            (artist) => !ids.contains(artist.id) && seenRelated.add(artist.id),
          )
          .take(2)
          .toList();
      if (related.isNotEmpty) {
        final additions = await Future.wait(
          related.map((artist) => request.run(() => _profile(artist.id))),
        );
        for (final profile in additions) {
          if (profile != null && !request.cancelled)
            profiles.add((profile, 0.6));
        }
      }
    }
    final releases = <(MusicAlbum, MusicArtistProfile, double)>[];
    final releaseIds = <String>{};
    for (final (profile, affinity) in profiles) {
      final positions = {
        for (final (i, release) in profile.releases.indexed) release.id: i,
      };
      final recent =
          profile.releases
              .where(
                (r) =>
                    (int.tryParse(r.year ?? '') ?? 0) >=
                    _now().subtract(const Duration(days: 180)).year,
              )
              .toList()
            ..sort((a, b) {
              final year = (int.tryParse(b.year ?? '') ?? 0).compareTo(
                int.tryParse(a.year ?? '') ?? 0,
              );
              if (year != 0) return year;
              final kind = (a.type == MusicReleaseType.single ? 0 : 1)
                  .compareTo(b.type == MusicReleaseType.single ? 0 : 1);
              return kind != 0
                  ? kind
                  : positions[a.id]!.compareTo(positions[b.id]!);
            });
      for (final release in recent.take(3)) {
        if (releaseIds.add(release.id))
          releases.add((release, profile, affinity));
      }
    }
    final tracks = <Map>[];
    final seen = <String>{};
    await _bounded(releases, 2, request, (entry) async {
      final album = await request.run(() => _album(entry.$1.id));
      if (album == null) return;
      // Never use a release from an unrelated artist returned by a stale page.
      if (discoveryArtist(album.artist ?? '') != discoveryArtist(entry.$2.name))
        return;
      for (final track in album.tracks.take(6)) {
        if (seen.add(track.id.value) && !track.isLive) {
          tracks.add({
            ...returnSongLayout(0, track),
            'title': track.title,
            'artist': album.artist,
            'artistId': album.artistId ?? entry.$2.id,
            'album': album.title,
            'albumId': album.id,
            'discoveryAffinity': entry.$3,
          });
        }
      }
    });
    final candidates = <Map>[];
    await _bounded(profiles, 3, request, (entry) async {
      final profile = entry.$1;
      final artist = discoveryArtist(profile.name);
      final catalogTracks = {
        for (final track in tracks.where(
          (song) => discoveryArtist('${song['artist']}') == artist,
        ))
          discoveryTitle(track): track,
      };
      if (catalogTracks.isEmpty) return;
      final videos = await request.run(() => _search(profile.name));
      for (final video in videos ?? <Video>[]) {
        if (video.isLive ||
            (video.channelId.value != profile.id &&
                discoveryArtist(video.author) != artist))
          continue;
        final song = returnSongLayout(0, video);
        final match = catalogTracks[discoveryTitle(song)];
        if (match == null) continue;
        final published = video.publishDate ?? video.uploadDate;
        final seconds = video.duration?.inSeconds;
        if (published == null ||
            published.isAfter(_now()) ||
            _now().difference(published) > const Duration(days: 180) ||
            seconds == null ||
            seconds < 30 ||
            seconds > 15 * 60 ||
            video.engagement.viewCount <= 0)
          continue;
        candidates.add({
          ...song,
          'artist': profile.name,
          'artistId': profile.id,
          'discoveryAffinity': entry.$2,
          if (songIdentity(match) == video.id.value) ...{
            'albumId': match['albumId'],
            'album': match['album'],
          },
          'duration': seconds,
          'isLive': false,
          'discoveryPublishedAt': published.toIso8601String(),
          'discoveryViews': video.engagement.viewCount,
          'discoveryMusicVerified': true,
        });
      }
    });
    return candidates;
  }

  Future<void> _bounded<T>(
    List<T> items,
    int parallelism,
    DiscoveryRequest request,
    Future<void> Function(T) work,
  ) async {
    var cursor = 0;
    await Future.wait(
      List.generate(parallelism, (_) async {
        while (request.active && cursor < items.length) {
          final item = items[cursor++];
          await work(item);
        }
      }),
    );
  }
}
