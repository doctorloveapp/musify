import 'dart:async';

import 'package:musify/services/artist_service.dart' show ytMusicClient;
import 'package:musify/services/new_discoveries_service.dart';
import 'package:musify/services/proxy_manager.dart';
import 'package:musify/utilities/formatter.dart';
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
    Future<Video> Function(String)? verify,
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
       _verify =
           verify ??
           (search == null
               ? ((id) => ProxyManager().getClientSync().videos.get(id))
               : null),
       _now = now ?? DateTime.now;
  final Future<List<MusicArtist>> Function(String) _artists;
  final Future<MusicArtistProfile> Function(String) _profile;
  final Future<MusicReleasePage> Function(String) _album;
  final Future<List<Video>> Function(String) _search;
  final Future<Video> Function(String)? _verify;
  final DateTime Function() _now;
  final _profiles = <String, (DateTime, MusicArtistProfile)>{};
  final _quietArtists = <String, DateTime>{};
  int _rotation = 0;

  Future<MusicArtistProfile?> _loadProfile(
    String id,
    DiscoveryRequest request,
  ) async {
    final cached = _profiles[id];
    if (cached != null &&
        _now().difference(cached.$1) < const Duration(hours: 6)) {
      request.count('profileCache');
      return cached.$2;
    }
    request.count('profileRequests');
    final profile = await request.run(
      () => _profile(id).timeout(const Duration(seconds: 4)),
    );
    if (profile == null || profile.name.isEmpty || !request.active) return null;
    if (_profiles.length >= 24) _profiles.remove(_profiles.keys.first);
    _profiles[id] = (_now(), profile);
    return profile;
  }

  @override
  Future<List<Map>> candidates(
    List<Map> taste,
    DiscoveryRequest request,
  ) async {
    final candidates = <Map>[];
    final seen = <String>{};
    final profileIds = <String>{};
    final profiles = <(MusicArtistProfile, double)>[];
    final now = _now();
    final earliestYear = now.subtract(const Duration(days: 180)).year;
    var verificationSlots = 4;
    final rotation = _rotation++;
    _quietArtists.removeWhere((_, until) => !until.isAfter(now));

    bool enough() => request.enoughCandidates?.call() ?? false;

    Future<void> collect(MusicArtistProfile profile, double affinity) async {
      if (!profileIds.add(profile.id) || !request.active || enough()) return;
      request.count('profilesResolved');
      profiles.add((profile, affinity));
      final releases =
          profile.releases
              .where(
                (release) =>
                    (int.tryParse(release.year ?? '') ?? 0) >= earliestYear,
              )
              .toList()
            ..sort((a, b) {
              final year = (b.year ?? '').compareTo(a.year ?? '');
              if (year != 0) return year;
              return (a.type == MusicReleaseType.single ? 0 : 1).compareTo(
                b.type == MusicReleaseType.single ? 0 : 1,
              );
            });
      if (releases.isEmpty) {
        _quietArtists[profile.id] = now.add(const Duration(hours: 6));
        return;
      }
      final chosen = releases.take(3).toList();
      final albumChoice = releases
          .where(
            (r) =>
                r.type == MusicReleaseType.album ||
                r.type == MusicReleaseType.ep,
          )
          .firstOrNull;
      if (albumChoice != null && !chosen.contains(albumChoice)) {
        chosen[chosen.length - 1] = albumChoice;
      }
      final tracks = <String, (Video, MusicReleasePage, int)>{};
      // The per-profile tasks are already bounded to two. Paginate their
      // releases within those slots, with the video search running alongside.
      final videosFuture = request.run(() {
        request.count('searchRequests');
        return _search(profile.name).timeout(const Duration(seconds: 4));
      });
      for (final release in chosen) {
        if (!request.active || enough()) break;
        request.count('releaseRequests');
        final album = await request.run(
          () => _album(release.id).timeout(const Duration(seconds: 3)),
        );
        if (album == null) continue;
        final nameMatches =
            discoveryArtist(album.artist ?? '') ==
            discoveryArtist(profile.name);
        if (album.artistId != profile.id && !nameMatches) continue;
        final year = int.tryParse(album.year ?? release.year ?? '');
        if (year == null || year < earliestYear || year > now.year) continue;
        final songs = album.tracks;
        if (songs.isEmpty) continue;
        // Keep familiar leading tracks and sample additional album tracks.
        final indexes = <int>{0, if (songs.length > 1) 1};
        for (
          var i = 0;
          i < 6 && indexes.length < songs.length && indexes.length < 6;
          i++
        ) {
          indexes.add((2 + rotation * 4 + i) % songs.length);
        }
        for (final i in indexes) {
          final track = songs[i];
          if (!track.isLive) tracks[track.id.value] = (track, album, year);
        }
      }
      final videos = await videosFuture;
      if (!request.active || enough()) return;

      final compared = <String>{};
      final batch = <Map>[];

      void consider(
        Video video,
        (Video, MusicReleasePage, int) match,
        String source,
      ) {
        final published = video.publishDate ?? video.uploadDate;
        final seconds = video.duration?.inSeconds;
        request.count('rawVideos');
        if (published == null ||
            seconds == null ||
            video.engagement.viewCount <= 0) {
          request.count('missingMetadata');
          return;
        }
        if (published.isAfter(now) ||
            now.difference(published) > const Duration(days: 180)) {
          request.count('rejectedDate');
          return;
        }
        if (video.isLive ||
            seconds < 30 ||
            seconds > 15 * 60 ||
            !seen.add(video.id.value))
          return;
        compared.add(match.$1.id.value);
        batch.add({
          ...returnSongLayout(0, video),
          'artist': profile.name,
          'artistId': profile.id,
          'albumId': match.$2.id,
          'album': match.$2.title,
          'duration': seconds,
          'isLive': false,
          'discoveryAffinity': affinity,
          'discoveryRawTitle': video.title,
          'discoveryCatalogTitle': match.$1.title,
          'discoveryCatalogId': match.$1.id.value,
          'discoveryPublishedAt': published.toIso8601String(),
          'discoveryFirstSeenAt': now.toIso8601String(),
          'discoveryDatePrecision':
              video.publishDate != null || source == 'video'
              ? 'day'
              : 'relative',
          'discoveryReleaseYear': match.$3,
          'discoverySource': source,
          'discoveryViews': video.engagement.viewCount,
          'discoveryMusicVerified': true,
        });
      }

      final byTitle = <String, List<(Video, MusicReleasePage, int)>>{};
      for (final track in tracks.values) {
        final key = discoveryTitle({
          'title': track.$1.title,
          'artist': profile.name,
        });
        (byTitle[key] ??= []).add(track);
      }
      for (final video in videos ?? const <Video>[]) {
        var match = tracks[video.id.value];
        if (match == null) {
          if (video.channelId.value != profile.id &&
              discoveryArtist(video.author) != discoveryArtist(profile.name))
            continue;
          final title = discoveryTitle({
            ...returnSongLayout(0, video),
            'discoveryRawTitle': video.title,
          });
          final possible = byTitle[title] ?? const [];
          if (possible.length != 1) continue;
          final candidate = possible.single;
          final trackSeconds = candidate.$1.duration?.inSeconds;
          final videoSeconds = video.duration?.inSeconds;
          if (trackSeconds != null &&
              videoSeconds != null &&
              (trackSeconds - videoSeconds).abs() > 25)
            continue;
          match = candidate;
        }
        consider(video, match, 'search');
      }
      void publish() {
        if (batch.isEmpty) return;
        candidates.addAll(batch);
        request.onCandidates?.call(List.of(batch));
        batch.clear();
      }

      publish();
      final verify = _verify;
      if (verify == null) return;
      for (final track in tracks.values) {
        if (verificationSlots == 0 || !request.active || enough()) break;
        final id = track.$1.id.value;
        if (compared.contains(id) || seen.contains(id)) continue;
        verificationSlots--;
        request.count('videoRequests');
        final video = await request.run(
          () => verify(id).timeout(const Duration(seconds: 3)),
        );
        if (video != null && video.id.value == id && request.active) {
          consider(video, track, 'video');
          publish();
        }
      }
    }

    Future<void> fromSeed(Map seed) async {
      if (enough()) return;
      final name = seed['artist']?.toString() ?? '';
      if (name.isEmpty) return;
      final key = discoveryArtist(name);
      final stored = seed['artistId']?.toString();
      final exactId =
          stored != null && RegExp(r'^UC[A-Za-z0-9_-]{22}$').hasMatch(stored)
          ? stored
          : null;
      if (exactId != null && _quietArtists.containsKey(exactId)) return;
      if (exactId != null) {
        final profile = await _loadProfile(exactId, request);
        if (profile != null && discoveryArtist(profile.name) == key) {
          await collect(profile, 1);
          return;
        }
      }
      if (!request.active) return;
      request.count('artistSearches');
      final artists = await request.run(
        () => _artists(name).timeout(const Duration(seconds: 3)),
      );
      final ids = artists
          ?.where((artist) => discoveryArtist(artist.name) == key)
          .map((artist) => artist.id)
          .toSet();
      if (ids == null ||
          ids.length != 1 ||
          _quietArtists.containsKey(ids.single))
        return;
      final profile = await _loadProfile(ids.single, request);
      if (profile != null && discoveryArtist(profile.name) == key) {
        await collect(profile, 1);
      }
    }

    final exploratory = taste.skip(2).toList();
    final rotated = [
      for (var i = 0; i < exploratory.length; i++)
        exploratory[(i + rotation) % exploratory.length],
    ];
    await _bounded(
      [...taste.take(2), ...rotated.take(1)],
      2,
      request,
      fromSeed,
    );
    if (!request.active || enough()) return candidates;
    final related = <String>{};
    // Rotate across profiles before taking another artist from the same shelf.
    for (var rank = 0; rank < 2; rank++) {
      for (final (profile, _)
          in profiles.toList()..sort((a, b) => a.$1.id.compareTo(b.$1.id))) {
        final list = profile.relatedArtists;
        if (list.length <= rank) continue;
        final relatedId = list[(rotation + rank) % list.length].id;
        if (!profileIds.contains(relatedId) &&
            !_quietArtists.containsKey(relatedId)) {
          related.add(relatedId);
        }
      }
    }
    await _bounded(related.take(4).toList(), 2, request, (id) async {
      if (enough()) return;
      final profile = await _loadProfile(id, request);
      if (profile != null) await collect(profile, 0.6);
    });
    if (request.active && !enough()) {
      await _bounded(rotated.skip(1).take(2).toList(), 2, request, fromSeed);
    }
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
