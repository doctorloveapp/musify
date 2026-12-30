/*
 *     Copyright (C) 2026 Valeri Gokadze
 *
 *     Musify is free software: you can redistribute it and/or modify
 *     it under the terms of the GNU General Public License as published by
 *     the Free Software Foundation, either version 3 of the License, or
 *     (at your option) any later version.
 *
 *     Musify is distributed in the hope that it will be useful,
 *     but WITHOUT ANY WARRANTY; without even the implied warranty of
 *     MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 *     GNU General Public License for more details.
 *
 *     You should have received a copy of the GNU General Public License
 *     along with this program.  If not, see <https://www.gnu.org/licenses/>.
 *
 *
 *     For more information about Musify, including how to contribute,
 *     please visit: https://github.com/gokadzev/Musify
 */

import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:hive/hive.dart';
import 'package:musify/main.dart' show logger;
import 'package:musify/services/data_manager.dart';
import 'package:musify/services/download_task.dart';
import 'package:musify/services/io_service.dart';
import 'package:musify/services/lyrics_manager.dart';
import 'package:musify/services/playback_diagnostics.dart';
import 'package:musify/services/playback_error_recovery.dart';
import 'package:musify/services/playlists_manager.dart';
import 'package:musify/services/proxy_manager.dart';
import 'package:musify/services/recommendation_service.dart';
import 'package:musify/services/settings_manager.dart';
import 'package:musify/services/static_lyrics_service.dart';
import 'package:musify/services/stream_requests.dart';
import 'package:musify/services/stream_url_cache.dart';
import 'package:musify/services/youtube_stream_policy.dart';
import 'package:musify/utilities/app_utils.dart';
import 'package:musify/utilities/automatic_song_selection.dart';
import 'package:musify/utilities/formatter.dart';
import 'package:musify/utilities/song_source.dart';
import 'package:musify/utilities/sponsor_segments.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

List globalSongs = [];

ValueNotifier<List> userLikedSongsList = ValueNotifier<List>(
  Hive.box('user').get('likedSongs', defaultValue: []),
);

ValueNotifier<List<String>> userLikedRadioStations =
    ValueNotifier<List<String>>(
      List<String>.from(
        Hive.box('user').get('likedRadioStations', defaultValue: []),
      ),
    );

ValueNotifier<List> userRecentlyPlayed = ValueNotifier<List>(
  Hive.box('user').get('recentlyPlayedSongs', defaultValue: []),
);
ValueNotifier<List> userOfflineSongs = ValueNotifier<List>(
  Hive.box('userNoBackup').get('offlineSongs', defaultValue: []),
);

Set<String> _createSongIdCache(ValueNotifier<List> source) {
  final cache = _songIds(source.value);

  source.addListener(() {
    cache
      ..clear()
      ..addAll(_songIds(source.value));
  });

  return cache;
}

Set<String> _songIds(Iterable songs) => songs
    .whereType<Map>()
    .map((song) => song['ytid']?.toString())
    .whereType<String>()
    .where((ytid) => ytid.isNotEmpty)
    .toSet();

final _cachedLikedSongIds = _createSongIdCache(userLikedSongsList);
final _cachedOfflineSongIds = _createSongIdCache(userOfflineSongs);

dynamic nextRecommendedSong;

var _songLikeUpdateToken = 0;
final _latestSongLikeUpdateTokens = <String, int>{};

@visibleForTesting
int get pendingSongLikeUpdateCount => _latestSongLikeUpdateTokens.length;

final lyrics = ValueNotifier<String?>(null);
String? lastFetchedLyrics;

void reloadSongLibraryStateFromStorage() {
  final userBox = Hive.box('user');
  userLikedSongsList.value = List.from(
    userBox.get('likedSongs', defaultValue: []),
  );
  userRecentlyPlayed.value = List.from(
    userBox.get('recentlyPlayedSongs', defaultValue: []),
  );
}

// Timeouts and durations used across manifest fetching and cache validation.
const Duration _manifestTimeout = Duration(seconds: 30);

/// Fetches a stream manifest for a song, honoring proxy settings.
Future<StreamManifest?> _fetchStreamManifest(
  String songId, {
  required bool advancedEnabled,
  required bool Function() current,
  required bool Function() reserveRetry,
  required bool Function() hasPlayback,
}) async {
  if (useProxy.value) {
    return ProxyManager()
        .getSongManifest(songId, advancedEnabled: advancedEnabled)
        .timeout(_manifestTimeout);
  }

  final watch = Stopwatch()..start();
  return recoverStreamLookup<StreamManifest>(
    first: () => youtubeStreamPolicy.resolveManifest(
      ytClient,
      songId,
      advancedEnabled: advancedEnabled,
      timeout: const Duration(seconds: 20),
      current: current,
      hasPlayback: hasPlayback,
      reserveRecovery: reserveRetry,
    ),
    reserveRetry: reserveRetry,
    onRetry: (error) => logger.audioEvent(
      'manifest.retry',
      id: songId,
      error: error,
      elapsed: watch.elapsed,
    ),
    retry: (client) async {
      final result = await youtubeStreamPolicy.resolveManifest(
        client,
        songId,
        advancedEnabled: advancedEnabled,
        timeout: const Duration(seconds: 8),
        current: current,
      );
      if (current())
        logger.audioEvent(
          'manifest.recovered',
          id: songId,
          elapsed: watch.elapsed,
        );
      return result;
    },
    current: () => current() && !offlineMode.value && !useProxy.value,
  );
}

final _streamUrlCache = StreamUrlCache(
  restoreAdvanced: youtubeStreamPolicy.restoreRecord,
  validateAdvanced: (uri) => youtubeStreamPolicy.validateCachedUri(
    uri,
    timeout: streamUrlValidationTimeout,
  ),
);

Future<List> fetchSongsList(String searchQuery) async {
  try {
    // If not in cache, perform the search
    final List<Video> searchResults = await ytClient.search.search(searchQuery);
    final songsList = searchResults
        .map((video) => returnSongLayout(0, video))
        .toList();

    return songsList;
  } catch (e, stackTrace) {
    logger.log('Error in fetchSongsList', error: e, stackTrace: stackTrace);
    return [];
  }
}

Future<List> getRecommendedSongs() async {
  try {
    if (externalRecommendations.value && userRecentlyPlayed.value.isNotEmpty) {
      return await _getRecommendationsFromRecentlyPlayed();
    } else {
      return await _getRecommendationsFromMixedSources();
    }
  } catch (e, stackTrace) {
    logger.log(
      'Error in getRecommendedSongs',
      error: e,
      stackTrace: stackTrace,
    );
    return [];
  }
}

Future<List> _getRecommendationsFromRecentlyPlayed() async {
  final seeds = recommendationSeeds(userRecentlyPlayed.value);
  if (seeds.isEmpty) return _getRecommendationsFromMixedSources();
  return collectRecommendations(
    seeds,
    relatedFor: (id) async {
      final song = await ytClient.videos.get(id);
      return await ytClient.videos.getRelatedVideos(song) ?? const <Video>[];
    },
  );
}

Future<List> _getRecommendationsFromMixedSources() async {
  final playlistSongs = [
    ...userLikedSongsList.value,
    ...userRecentlyPlayed.value,
  ];

  if (globalSongs.isEmpty) {
    const playlistId = 'PLgzTt0k8mXzEk586ze4BjvDXR7c-TUSnx';
    globalSongs = await getSongsFromPlaylist(playlistId);
  }
  playlistSongs.addAll(globalSongs.take(10));

  if (userCustomPlaylists.value.isNotEmpty) {
    for (final userPlaylist in userCustomPlaylists.value) {
      final list = userPlaylist['list'];
      if (list is! List) continue;
      final sample = list.whereType<Map>().toList()..shuffle();
      playlistSongs.addAll(sample.take(5));
    }
  }

  return _deduplicateAndShuffle(playlistSongs);
}

List _deduplicateAndShuffle(List playlistSongs) {
  final seenYtIds = <String>{};
  final uniqueSongs = <Map>[];

  playlistSongs.shuffle();

  for (final song in playlistSongs.whereType<Map>()) {
    final id = songIdentity(song);
    if (id != null && seenYtIds.add(id)) {
      uniqueSongs.add(song);
      // Early exit when we have enough songs
      if (uniqueSongs.length >= 15) break;
    }
  }

  return uniqueSongs;
}

Future<void> updateSongLikeStatus(
  dynamic songId,
  bool add, {
  Map? songData,
  Future<Map?> Function(String id, Map? data)? resolveSong,
}) async {
  final normalizedSongId = songId?.toString().trim() ?? '';
  if (normalizedSongId.isEmpty) return;
  final updateToken = ++_songLikeUpdateToken;
  _latestSongLikeUpdateTokens[normalizedSongId] = updateToken;
  try {
    final songToAdd = add
        ? await (resolveSong ?? _resolveSongForLikedStatus)(
            normalizedSongId,
            songData,
          )
        : null;

    if (_latestSongLikeUpdateTokens[normalizedSongId] != updateToken) {
      return;
    }

    final updatedLikedSongs = _deduplicateLikedSongs(userLikedSongsList.value);

    if (add) {
      if (songToAdd != null &&
          !updatedLikedSongs.any(
            (song) => song['ytid']?.toString() == normalizedSongId,
          )) {
        updatedLikedSongs.insert(0, songToAdd);
      }
    } else {
      updatedLikedSongs.removeWhere(
        (song) => song['ytid']?.toString() == normalizedSongId,
      );
    }

    if (_likedSongIdsAreEqual(userLikedSongsList.value, updatedLikedSongs))
      return;

    userLikedSongsList.value = updatedLikedSongs;
    unawaited(
      addOrUpdateData<List>('user', 'likedSongs', userLikedSongsList.value),
    );
  } catch (e, stackTrace) {
    logger.log(
      'Error updating song like status',
      error: e,
      stackTrace: stackTrace,
    );
  } finally {
    if (_latestSongLikeUpdateTokens[normalizedSongId] == updateToken) {
      _latestSongLikeUpdateTokens.remove(normalizedSongId);
    }
  }
}

/// Adds a whole collection atomically, preserving its order at the top and
/// writing Hive only once. Returns the number of newly inserted songs.
Future<int> addSongsToLikedSongs(Iterable<dynamic> songs) async {
  final updated = _deduplicateLikedSongs(userLikedSongsList.value);
  final existingIds = updated
      .whereType<Map>()
      .map(songIdentity)
      .whereType<String>()
      .toSet();
  final incomingIds = <String>{};
  final newSongs = songs
      .whereType<Map>()
      .where((song) {
        final identity = songIdentity(song);
        return identity != null &&
            !existingIds.contains(identity) &&
            incomingIds.add(identity);
      })
      .map(Map<String, dynamic>.from)
      .toList();
  if (newSongs.isEmpty) return 0;
  updated.insertAll(0, newSongs);
  userLikedSongsList.value = updated;
  await addOrUpdateData<List>('user', 'likedSongs', updated);
  return newSongs.length;
}

/// Changes only the order, using the latest stored maps so no artwork or local
/// metadata is overwritten by an older reorder-screen snapshot.
Future<bool> setLikedSongsOrder(List<Map> orderedSongs) async {
  final previous = userLikedSongsList.value;
  final current = previous.whereType<Map>().toList();
  if (current.length != orderedSongs.length) return false;
  final byId = <String, Map>{};
  for (final song in current) {
    final id = songIdentity(song);
    if (id == null || byId.containsKey(id)) return false;
    byId[id] = song;
  }
  final seen = <String>{};
  final updated = <Map>[];
  for (final song in orderedSongs) {
    final id = songIdentity(song);
    if (id == null || !seen.add(id) || !byId.containsKey(id)) return false;
    updated.add(byId[id]!);
  }
  try {
    final write = Hive.box('user').put('likedSongs', updated);
    userLikedSongsList.value = updated;
    await write;
    return true;
  } catch (error, stackTrace) {
    if (identical(userLikedSongsList.value, updated)) {
      userLikedSongsList.value = previous;
    }
    logger.log(
      'Error saving favorites order',
      error: error,
      stackTrace: stackTrace,
    );
    return false;
  }
}

Future<Map?> _resolveSongForLikedStatus(String songId, Map? songData) async {
  if (songData?['ytid']?.toString() == songId) {
    return Map<String, dynamic>.from(songData!);
  }

  final cachedSong = _findSongById(userLikedSongsList.value, songId);
  if (cachedSong != null) return Map<String, dynamic>.from(cachedSong);

  return getSongDetails(userLikedSongsList.value.length, songId);
}

Map? _findSongById(Iterable<dynamic> songs, String songId) {
  for (final song in songs) {
    if (song is Map && song['ytid']?.toString() == songId) return song;
  }

  return null;
}

List _deduplicateLikedSongs(Iterable<dynamic> likedSongs) {
  final seenSongIds = <String>{};
  final deduplicatedSongs = [];

  for (final song in likedSongs) {
    if (song is! Map) {
      deduplicatedSongs.add(song);
      continue;
    }

    final songId = song['ytid']?.toString();
    if (songId == null || songId.isEmpty) {
      deduplicatedSongs.add(song);
      continue;
    }

    if (seenSongIds.add(songId)) {
      deduplicatedSongs.add(song);
    }
  }

  return deduplicatedSongs;
}

bool _likedSongIdsAreEqual(List previous, List updated) {
  if (previous.length != updated.length) return false;

  for (var i = 0; i < previous.length; i++) {
    final previousSong = previous[i];
    final updatedSong = updated[i];
    if (previousSong is! Map || updatedSong is! Map) {
      if (previousSong != updatedSong) return false;
      continue;
    }

    if (previousSong['ytid']?.toString() != updatedSong['ytid']?.toString()) {
      return false;
    }
  }

  return true;
}

Future<void> renameSongInLikedSongs(
  dynamic songId,
  String newTitle,
  String newArtist,
) async {
  try {
    final songIndex = userLikedSongsList.value.indexWhere(
      (song) => song['ytid'] == songId,
    );

    if (songIndex != -1) {
      final updatedList = List.from(userLikedSongsList.value);
      updatedList[songIndex] = Map.from(updatedList[songIndex] as Map)
        ..['title'] = newTitle
        ..['artist'] = newArtist;
      userLikedSongsList.value = updatedList;

      unawaited(
        addOrUpdateData<List>('user', 'likedSongs', userLikedSongsList.value),
      );
    }
  } catch (e, stackTrace) {
    logger.log(
      'Error renaming song in liked songs',
      error: e,
      stackTrace: stackTrace,
    );
    rethrow;
  }
}

bool isSongAlreadyLiked(songIdToCheck) {
  final songId = songIdToCheck?.toString();
  return songId != null && _cachedLikedSongIds.contains(songId);
}

bool isPlaylistAlreadyLiked(playlistIdToCheck) {
  final playlistId = playlistIdToCheck?.toString();
  if (playlistId == null || playlistId.isEmpty) return false;
  return userLikedPlaylists.value.any(
    (playlist) => playlist['ytid']?.toString() == playlistId,
  );
}

bool isRadioStationLiked(String radioStationId) {
  return userLikedRadioStations.value.contains(radioStationId);
}

Future<void> addRadioStationToLiked(String radioStationId) async {
  if (!userLikedRadioStations.value.contains(radioStationId)) {
    final updatedList = List<String>.from(userLikedRadioStations.value)
      ..add(radioStationId);
    userLikedRadioStations.value = updatedList;
    await addOrUpdateData<List<String>>(
      'user',
      'likedRadioStations',
      updatedList,
    );
  }
}

Future<void> removeRadioStationFromLiked(String radioStationId) async {
  if (userLikedRadioStations.value.contains(radioStationId)) {
    final updatedList = List<String>.from(userLikedRadioStations.value)
      ..remove(radioStationId);
    userLikedRadioStations.value = updatedList;
    unawaited(
      addOrUpdateData<List<String>>('user', 'likedRadioStations', updatedList),
    );
  }
}

bool isSongAlreadyOffline(songIdToCheck) {
  final songId = songIdToCheck?.toString();
  return songId != null && _cachedOfflineSongIds.contains(songId);
}

bool isPlaylistFullyOffline(List songs) {
  if (songs.isEmpty) return false;
  return songs.every(
    (song) =>
        song is Map &&
        ((isDeviceLocalSong(song) && isLocallyPlayableSong(song)) ||
            _cachedOfflineSongIds.contains(songIdentity(song))),
  );
}

Map<String, dynamic> getOfflineSongByYtid(String ytid) {
  try {
    final song = userOfflineSongs.value.firstWhere(
      (s) => s['ytid'] == ytid,
      orElse: () => <String, dynamic>{},
    );
    return Map<String, dynamic>.from(song);
  } catch (_) {
    return <String, dynamic>{};
  }
}

Future<List<String>> getSearchSuggestions(String query) async {
  // Custom implementation:

  // const baseUrl = 'https://suggestqueries.google.com/complete/search';
  // final parameters = {
  //   'client': 'firefox',
  //   'ds': 'yt',
  //   'q': query,
  // };

  // final uri = Uri.parse(baseUrl).replace(queryParameters: parameters);

  // try {
  //   final response = await http.get(
  //     uri,
  //     headers: {
  //       'User-Agent':
  //           'Mozilla/5.0 (Windows NT 10.0; rv:96.0) Gecko/20100101 Firefox/96.0',
  //     },
  //   );

  //   if (response.statusCode == 200) {
  //     final suggestions = jsonDecode(response.body)[1] as List<dynamic>;
  //     final suggestionStrings = suggestions.cast<String>().toList();
  //     return suggestionStrings;
  //   }
  // } catch (e, stackTrace) {
  //   logger.log('Error in getSearchSuggestions:$e\n$stackTrace');
  // }

  // Built-in implementation:

  final suggestions = await ytClient.search.getQuerySuggestions(query);

  return suggestions;
}

// Throws on network, HTTP and parsing failure instead of swallowing it, so
// callers that need to tell "confirmed no segments" apart from "failed to
// fetch" (e.g. the offline cache, which must not persist a false negative)
// can do so.
Future<List<Map<String, int>>> _fetchSkipSegments(String id) async {
  final res = await ProxyManager().getProxiedResponse(
    Uri(
      scheme: 'https',
      host: 'sponsor.ajay.app',
      path: '/api/skipSegments',
      queryParameters: {
        'videoID': id,
        'category': [
          'sponsor',
          'selfpromo',
          'interaction',
          'intro',
          'outro',
          'music_offtopic',
        ],
        'actionType': 'skip',
      },
    ),
  );
  // 404 is how the API answers "this video has no segments", so it is a real
  // empty result and safe to remember. Any other non-200 is a failure, and
  // throwing keeps it from being stored as a confirmed "no segments".
  return decodeSponsorSegments(res.statusCode, res.body);
}

Future<List<Map<String, int>>> getSkipSegments(String id) async {
  try {
    return await _fetchSkipSegments(id);
  } catch (e, stackTrace) {
    logger.log('Error in getSkipSegments', error: e, stackTrace: stackTrace);
    return [];
  }
}

Future<void> getSimilarSong(String songYtId) async {
  try {
    final song = await ytClient.videos.get(songYtId);
    final Iterable<Video> relatedSongs =
        await ytClient.videos.getRelatedVideos(song) ?? const <Video>[];

    final candidate = selectAutomaticSong(relatedSongs);
    if (candidate != null) {
      nextRecommendedSong = returnSongLayout(0, candidate);
    } else {
      nextRecommendedSong = null;
      logger.log('No suitable related songs found for $songYtId');
    }
  } catch (e, stackTrace) {
    logger.log(
      'Error while fetching next similar song:',
      error: e,
      stackTrace: stackTrace,
    );
  }
}

/// In-memory cache of the audio stream picked for a song at the current
/// quality setting. The Hive cache only keeps the URL, so without this every
/// caller that needs the stream itself (bitrate, codec) would fetch the
/// manifest again right after playback already resolved it.
final _selectedAudioStreams = SelectedAudioStreamCache();
final _streamLookups = StreamRequests<AudioOnlyStreamInfo>();
final _urlLookups = StreamRequests<String>();

StreamKey _streamKey(String id, bool advanced) => (
  id: id,
  advanced: advanced,
  quality: audioQualitySetting.value,
  proxy: useProxy.value,
);

bool _stillActive(StreamKey key) =>
    !offlineMode.value &&
    key == _streamKey(key.id, advancedYouTubeStreamFilters.value);

String _selectedAudioStreamKey(
  String songId, {
  required bool advancedEnabled,
}) =>
    '${songId}_${audioQualitySetting.value}${advancedEnabled ? "_advanced" : ""}';

String _streamUrlCacheKey(String songId, {required bool advancedEnabled}) =>
    'song_${songId}_${audioQualitySetting.value}${advancedEnabled ? "_advanced_v1" : ""}_url';

/// Returns the stream resolved earlier for a song, unless it is old enough
/// that its URL may have expired.
AudioOnlyStreamInfo? _getSelectedAudioStream(
  String songId, {
  required bool advancedEnabled,
}) {
  final key = _selectedAudioStreamKey(songId, advancedEnabled: advancedEnabled);
  final entry = _selectedAudioStreams[key];
  if (entry == null) return null;

  if (advancedEnabled)
    youtubeStreamPolicy.remember(entry.stream.url, entry.headers);
  return entry.stream;
}

void _cacheSelectedAudioStream(
  String songId,
  AudioOnlyStreamInfo stream, {
  required bool advancedEnabled,
}) {
  _selectedAudioStreams[_selectedAudioStreamKey(
    songId,
    advancedEnabled: advancedEnabled,
  )] = (
    stream: stream,
    resolvedAt: DateTime.now(),
    headers: advancedEnabled
        ? youtubeStreamPolicy.headersFor(stream.url)
        : const <String, String>{},
  );
}

/// Forget only the rejected URL. User-initiated retry can then resolve afresh.
Future<void> discardRejectedStreamUrl(String id, String url) async {
  try {
    await Future.wait([
      for (final advanced in [false, true])
        () async {
          final key = _selectedAudioStreamKey(id, advancedEnabled: advanced);
          if (_selectedAudioStreams[key]?.stream.url.toString() == url) {
            _selectedAudioStreams.remove(key);
          }
          await _streamUrlCache.discardRejected(
            _streamUrlCacheKey(id, advancedEnabled: advanced),
            url,
          );
        }(),
    ]);
  } catch (error) {
    logger.audioEvent('cache.discard_failed', id: id, error: error);
  }
}

/// Drops both cached forms of a song's stream, so the next request resolves
/// it again. Used when a cached URL turns out to be dead.
Future<void> invalidateSongStreamCache(String songId) async {
  _streamLookups.invalidate(songId);
  _urlLookups.invalidate(songId);
  final deletes = <Future<void>>[];
  for (final advanced in [false, true]) {
    _selectedAudioStreams.remove(
      _selectedAudioStreamKey(songId, advancedEnabled: advanced),
    );
    deletes.add(
      deleteData(
        'cache',
        _streamUrlCacheKey(songId, advancedEnabled: advanced),
      ),
    );
  }
  await Future.wait(deletes);
}

/// Fetches the best available audio stream for a song.
Future<AudioOnlyStreamInfo?> fetchBestAudioStream(
  String? songId, {
  bool? advancedEnabled,
  bool propagateStreamFailures = false,
  StreamDemand? demand,
}) async {
  final advanced = advancedEnabled ?? advancedYouTubeStreamFilters.value;
  try {
    if (songId == null || songId.isEmpty) {
      logger.log('fetchBestAudioStream: songId is null or empty');
      return null;
    }

    final cachedStream = _getSelectedAudioStream(
      songId,
      advancedEnabled: advanced,
    );
    if (cachedStream != null) {
      logger.audioEvent('source.ram', id: songId);
      return cachedStream;
    }

    final key = _streamKey(songId, advanced);
    return await _streamLookups.run(key, (current) async {
      if (!_stillActive(key)) return null;
      logger.audioEvent('source.network', id: songId);
      final manifest = await _fetchStreamManifest(
        songId,
        current: () => current() && _stillActive(key),
        reserveRetry: current.reserveRetry,
        hasPlayback: () => current.hasPlayback,
        advancedEnabled: advanced,
      );
      if (!current() || !_stillActive(key)) return null;
      final audioStream = manifest?.audioOnly;
      if (audioStream == null || audioStream.isEmpty) {
        logger.audioEvent('format.empty', id: songId, stage: 'audio_selection');
        throw StateError('No audio formats returned');
      }

      final selectedStream = selectAudioOnlyStreamForQuality(audioStream);
      if (selectedStream == null) {
        logger.audioEvent(
          'format.incompatible',
          id: songId,
          stage: 'audio_selection',
        );
        throw StateError('No compatible audio format');
      }

      if (!current() || !_stillActive(key)) return null;
      logger.audioEvent(
        'format.selected',
        id: songId,
        stage: 'audio_selection',
      );
      _cacheSelectedAudioStream(
        songId,
        selectedStream,
        advancedEnabled: advanced,
      );
      return selectedStream;
    }, demand: demand);
  } catch (e) {
    if (propagateStreamFailures) rethrow;
    logger.audioEvent('manifest.failed', id: songId, error: e);
    return null;
  }
}

/// Resolves a playable stream URL for a song (cached when possible).
Future<String?> fetchSongStreamUrl(
  String songId,
  bool isLive, {
  StreamDemand? demand,
}) async {
  try {
    if (songId.isEmpty) {
      logger.log('fetchSongStreamUrl: songId is empty');
      return null;
    }
    if (isLive) {
      final streamInfo = await ytClient.videos.streamsClient
          .getHttpLiveStreamUrl(VideoId(songId));
      return streamInfo;
    }

    const _cacheDuration = Duration(hours: 3);
    final advanced = advancedYouTubeStreamFilters.value;
    final key = _streamKey(songId, advanced);
    return await _urlLookups.run(key, (current) async {
      if (!_stillActive(key)) return null;
      final cacheKey = _streamUrlCacheKey(songId, advancedEnabled: advanced);

      // Try to get from cache
      final cachedUrl = await _streamUrlCache.read(
        cacheKey,
        maxAge: _cacheDuration,
        advancedEnabled: advanced,
      );
      if (!current() || !_stillActive(key)) return null;
      if (cachedUrl != null) {
        logger.audioEvent('source.url_cache', id: songId);
        return cachedUrl;
      }

      // Get fresh URL, reusing the stream already resolved for this song.
      final selectedStream = await fetchBestAudioStream(
        songId,
        advancedEnabled: advanced,
        propagateStreamFailures: true,
        demand: current,
      );
      if (!current() || !_stillActive(key)) return null;
      if (selectedStream == null) {
        logger.log('fetchSongStreamUrl: no audio streams for $songId');
        return null;
      }

      final url = selectedStream.url.toString();

      final dynamic cacheValue = advanced
          ? youtubeStreamPolicy.cacheRecord(selectedStream.url)
          : url;
      if (cacheValue == null) return null;
      await addOrUpdateData<dynamic>('cache', cacheKey, cacheValue);

      return url;
    }, demand: demand);
  } catch (e) {
    logger.audioEvent('stream.failed', id: songId, error: e);
    if (classifyStreamFailure(e) != PlaybackFailure.track) rethrow;
    return null;
  }
}

Future<Map<String, dynamic>> getSongDetails(
  int songIndex,
  String songId,
) async {
  try {
    final song = await ytClient.videos.get(songId);
    return returnSongLayout(songIndex, song);
  } catch (e, stackTrace) {
    logger.log(
      'Error while getting song details',
      error: e,
      stackTrace: stackTrace,
    );
    rethrow;
  }
}

int _lyricsRequestId = 0;
final staticLyricsService = StaticLyricsService(
  lookup: (artist, title) => LyricsManager().fetchLyrics(artist, title),
);

Future<Lyrics?> getSongLyricsResult(
  String? artist,
  String title, {
  Duration? duration,
  String? album,
}) async {
  if (artist == null || artist.trim().isEmpty) return null;
  return LyricsManager().fetchLyricsResult(
    TrackInfo(title: title, artist: artist, duration: duration, album: album),
  );
}

Future<String?> getSongLyrics(
  String? artist,
  String title, {
  StaticLyricsService? service,
}) async {
  if (artist == null || artist.trim().isEmpty) return null;
  final requestId = ++_lyricsRequestId;
  final key = '$artist - $title';
  // Advance the guard even on cache hits (A -> B -> cached A).
  if (lastFetchedLyrics == key && lyrics.value != null) return lyrics.value;
  lyrics.value = null;
  final text = await (service ?? staticLyricsService).fetch(artist, title);
  if (requestId != _lyricsRequestId) return null;
  lyrics.value = text;
  lastFetchedLyrics = text == null ? null : key;
  return text;
}

Future<bool> makeSongOffline(
  dynamic song, {
  DownloadToken? cancellation,
}) async {
  if (song is! Map || isDeviceLocalSong(song)) return false;
  final id = song['ytid']?.toString() ?? '';
  if (!RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(id)) return false;
  try {
    return await songDownloadTasks.run(
      id,
      (token) => _downloadSong(song, token),
      parent: cancellation,
    );
  } catch (error, stackTrace) {
    logger.log(
      'Download could not start',
      error: error,
      stackTrace: stackTrace,
    );
    return false;
  }
}

Future<bool> _downloadSong(Map song, DownloadToken token) async {
  final id = song['ytid'].toString();
  final stagingDirectory = await Directory(
    '$applicationDirPath/download_staging',
  ).create(recursive: true);
  final staging = await stagingDirectory.createTemp('song_');
  final audio = File('${staging.path}/audio.m4a');
  final artwork = '${staging.path}/artwork.jpg';
  var installed = false, registered = false;
  try {
    token.check();
    if (isSongAlreadyOffline(id) &&
        await File(FilePaths.getAudioPath(id)).exists()) {
      return true;
    }
    final manifest = await token.wait(fetchBestAudioStream(id));
    if (manifest == null) return false;
    final headers = youtubeStreamPolicy.headersFor(manifest.url);
    await token.write(
      ytClient.videos.streamsClient.get(
        manifest,
        headers: headers.isEmpty ? null : headers,
      ),
      audio,
    );
    token.check();
    String? savedArtwork;
    final image = song['highResImage']?.toString();
    if (image != null && image.isNotEmpty) {
      // Keep late artwork writes in this operation's staging directory too.
      try {
        final response = await token.wait(
          ProxyManager()
              .getProxiedResponse(Uri.parse(image))
              .timeout(const Duration(seconds: 12)),
        );
        token.check();
        if (response.statusCode == 200 && response.bodyBytes.isNotEmpty) {
          await File(artwork).writeAsBytes(response.bodyBytes, flush: true);
          savedArtwork = artwork;
        }
      } on DownloadCancelled {
        rethrow;
      } catch (_) {
        // Audio remains usable without optional artwork.
      }
    }
    token.check();
    await songDownloadTasks.publish(token, () async {
      await FilePaths.ensureDirectoriesExist();
      token.check();
      await audio.rename(FilePaths.getAudioPath(id));
      installed = true;
      String? artworkPath;
      if (savedArtwork != null) {
        try {
          await File(savedArtwork).rename(FilePaths.getArtworkPath(id));
          artworkPath = FilePaths.getArtworkPath(id);
        } catch (_) {}
      }
      final entry = <String, dynamic>{
        ...Map<String, dynamic>.from(song),
        'audioPath': FilePaths.getAudioPath(id),
        'artworkPath': artworkPath,
        'audioBitrateKbps': manifest.bitrate.kiloBitsPerSecond.round(),
        'audioCodec': manifest.audioCodec,
        'dateAdded': DateTime.now().millisecondsSinceEpoch,
      };
      final updated = List.from(userOfflineSongs.value);
      final index = updated.indexWhere((s) => s['ytid'] == id);
      if (index < 0) {
        updated.add(entry);
      } else {
        updated[index] = entry;
      }
      token.check();
      await addOrUpdateData<List>('userNoBackup', 'offlineSongs', updated);
      registered = true;
      userOfflineSongs.value = updated;
    });
    unawaited(cacheSponsorBlockSegments(id));
    return true;
  } on DownloadCancelled {
    return false;
  } catch (error, stackTrace) {
    logger.log(
      'Error making song offline',
      error: error,
      stackTrace: stackTrace,
    );
    return false;
  } finally {
    try {
      if (installed && !registered) {
        for (final path in [
          FilePaths.getAudioPath(id),
          FilePaths.getArtworkPath(id),
        ]) {
          final file = File(path);
          if (await file.exists()) await file.delete();
        }
      }
      if (await staging.exists()) await staging.delete(recursive: true);
    } catch (_) {}
  }
}

Future<bool> removeSongFromOffline(dynamic songId) async {
  try {
    final audioPath = FilePaths.getAudioPath(songId);
    final audioFile = File(audioPath);
    final artworkPath = FilePaths.getArtworkPath(songId);
    final artworkFile = File(artworkPath);

    try {
      if (await audioFile.exists()) await audioFile.delete(recursive: true);
    } catch (e, stackTrace) {
      logger.log('Error deleting audio file', error: e, stackTrace: stackTrace);
    }

    try {
      if (await artworkFile.exists()) await artworkFile.delete(recursive: true);
    } catch (e, stackTrace) {
      logger.log(
        'Error deleting artwork file',
        error: e,
        stackTrace: stackTrace,
      );
    }

    try {
      userOfflineSongs.value = List.from(userOfflineSongs.value)
        ..removeWhere((song) => song['ytid'] == songId);
      unawaited(
        addOrUpdateData<List>(
          'userNoBackup',
          'offlineSongs',
          userOfflineSongs.value,
        ),
      );
    } catch (e, st) {
      logger.log(
        'Error updating offline songs registry after removal',
        error: e,
        stackTrace: st,
      );
    }

    return true;
  } catch (e, stackTrace) {
    logger.log(
      'Error removing song from offline storage',
      error: e,
      stackTrace: stackTrace,
    );
    return false;
  }
}

const _sponsorCallSpacing = Duration(seconds: 1);
Future<void> _sponsorSerialChain = Future.value();

/// Runs SponsorBlock lookups one at a time, spaced out, so that a playlist
/// download finishing several songs at once does not fire them all together.
Future<T> _sponsorSerialCall<T>(Future<T> Function() action) {
  final result = _sponsorSerialChain.then((_) => action());
  _sponsorSerialChain = result
      .then((_) {}, onError: (_) {})
      .then((_) => Future<void>.delayed(_sponsorCallSpacing));
  return result;
}

/// Stores the SponsorBlock segments of a downloaded song next to the download
/// itself, so they last exactly as long as it does: they are not backed up,
/// they never expire, and removing the song removes them.
///
/// Looked up once per song: a stored result — including a confirmed empty one —
/// is never fetched again.
Future<void> cacheSponsorBlockSegments(String ytid) async {
  try {
    if (!sponsorBlockSupport.value || offlineMode.value) return;
    if (getOfflineSongByYtid(ytid)['sponsorSegments'] != null) return;

    // Two attempts, spaced out by the queue above; a failure stores nothing so
    // it is not mistaken for a confirmed "no segments", and is looked up again
    // the next time the song plays.
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final segments = await _sponsorSerialCall(() async {
          if (!sponsorBlockSupport.value || offlineMode.value) return null;
          final offlineSong = getOfflineSongByYtid(ytid);
          if (offlineSong.isEmpty || offlineSong['sponsorSegments'] != null) {
            return null;
          }
          return _fetchSkipSegments(ytid);
        });
        if (segments == null) return;
        await _storeSponsorBlockSegments(ytid, segments);
        return;
      } catch (_) {
        continue;
      }
    }
  } catch (e, stackTrace) {
    logger.log(
      'Error caching sponsor block for $ytid',
      error: e,
      stackTrace: stackTrace,
    );
  }
}

Future<void> _storeSponsorBlockSegments(
  String ytid,
  List<Map<String, int>> segments,
) async {
  final index = userOfflineSongs.value.indexWhere((s) => s['ytid'] == ytid);
  // The song was removed while the lookup was in flight.
  if (index == -1) return;

  final updatedOfflineSongs = List.from(userOfflineSongs.value);
  updatedOfflineSongs[index] = {
    ...Map<String, dynamic>.from(updatedOfflineSongs[index] as Map),
    'sponsorSegments': segments,
  };
  userOfflineSongs.value = updatedOfflineSongs;
  await addOrUpdateData<List>(
    'userNoBackup',
    'offlineSongs',
    userOfflineSongs.value,
  );
}

/// The stored segments of a downloaded song, or null when it has none stored
/// yet. An empty list means the song was looked up and has no segments.
List<Map<String, int>>? getCachedSponsorBlockSegments(String ytid) {
  final stored = getOfflineSongByYtid(ytid)['sponsorSegments'];
  if (stored is! List) return null;
  return [for (final segment in stored) Map<String, int>.from(segment as Map)];
}

const recentlyPlayedSongsLimit = 100;

/// Updates the recently played list and listening count for [songId].
///
/// When [songFallback] is provided, its metadata is used to seed the history
/// entry if the song has never been played before. This avoids a network
/// request when registering offline songs whose metadata is already available
/// locally (e.g. from [userOfflineSongs]).
Future<void> updateRecentlyPlayed(dynamic songId, {Map? songFallback}) async {
  try {
    final now = DateTime.now();

    if (userRecentlyPlayed.value.isNotEmpty &&
        userRecentlyPlayed.value[0]['ytid'] == songId) {
      final updatedList = List.from(userRecentlyPlayed.value);
      final existing = Map.from(updatedList[0] as Map);
      existing['listeningCount'] = (existing['listeningCount'] ?? 0) + 1;
      existing['lastPlayed'] = now;
      updatedList[0] = existing;
      userRecentlyPlayed.value = updatedList;
      unawaited(
        addOrUpdateData<List>(
          'user',
          'recentlyPlayedSongs',
          userRecentlyPlayed.value,
        ),
      );
      return;
    }

    final existingIndex = userRecentlyPlayed.value.indexWhere(
      (song) => song['ytid'] == songId,
    );

    final updatedList = List.from(userRecentlyPlayed.value);

    if (existingIndex == -1 && updatedList.length >= recentlyPlayedSongsLimit) {
      updatedList.removeLast();
    }

    if (existingIndex != -1) {
      final song = Map.from(updatedList.removeAt(existingIndex) as Map);
      song['listeningCount'] = (song['listeningCount'] ?? 0) + 1;
      song['lastPlayed'] = now;
      updatedList.insert(0, song);
    } else {
      final dynamic fetchedSongDetails = songFallback != null
          ? Map<String, dynamic>.from(songFallback)
          : await getSongDetails(0, songId);

      if (fetchedSongDetails is! Map) {
        logger.log('Failed to update recently played: invalid song details');
        return;
      }

      final newSongDetails = Map<String, dynamic>.from(fetchedSongDetails);
      newSongDetails['ytid'] ??= songId;
      newSongDetails['listeningCount'] = 1;
      newSongDetails['lastPlayed'] = now;
      updatedList.insert(0, newSongDetails);
    }

    userRecentlyPlayed.value = updatedList;
    unawaited(
      addOrUpdateData<List>(
        'user',
        'recentlyPlayedSongs',
        userRecentlyPlayed.value,
      ),
    );
  } catch (e, stackTrace) {
    logger.log(
      'Error updating recently played',
      error: e,
      stackTrace: stackTrace,
    );
  }
}

Future<void> removeFromRecentlyPlayed(dynamic songId) async {
  if (userRecentlyPlayed.value.any((song) => song['ytid'] == songId)) {
    userRecentlyPlayed.value = List.from(userRecentlyPlayed.value)
      ..removeWhere((song) => song['ytid'] == songId);
    unawaited(
      addOrUpdateData<List>(
        'user',
        'recentlyPlayedSongs',
        userRecentlyPlayed.value,
      ),
    );
  }
}
