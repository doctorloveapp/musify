// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member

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
import 'dart:collection';
import 'dart:io';

import 'package:hive/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/extensions/l10n.dart';
import 'package:musify/main.dart';
import 'package:musify/services/common_services.dart';
import 'package:musify/services/data_manager.dart';
import 'package:musify/services/download_task.dart';
import 'package:musify/services/io_service.dart';
import 'package:musify/services/playlists_manager.dart';
import 'package:musify/utilities/flutter_toast.dart';
import 'package:musify/utilities/song_source.dart';

class OfflinePlaylistService {
  factory OfflinePlaylistService() => _instance;
  OfflinePlaylistService._internal()
    : downloadSong = ((song, token) =>
          makeSongOffline(song, cancellation: token)),
      offlinePlaylists = ValueNotifier<List<dynamic>>(
        (Hive.box('userNoBackup').get('offlinePlaylists', defaultValue: [])
                as List)
            .where(
              (p) =>
                  p is Map &&
                  p['list'] is List &&
                  isPlaylistFullyOffline(p['list']),
            )
            .toList(),
      );

  @visibleForTesting
  OfflinePlaylistService.forTesting({required this.downloadSong})
    : offlinePlaylists = ValueNotifier<List<dynamic>>([]);

  final Future<bool> Function(Map, DownloadToken) downloadSong;
  final _jobs = <String, DownloadToken>{};
  bool _deleting = false;

  bool _current(String id, DownloadToken token) =>
      identical(_jobs[id], token) && !token.isCancelled;
  void _release(String id, DownloadToken token) {
    if (!identical(_jobs[id], token)) return;
    _jobs.remove(id);
    activeDownloads.remove(id);
    cleanupProgressNotifier(id);
  }

  static final OfflinePlaylistService _instance =
      OfflinePlaylistService._internal();

  // Playlist download state notifiers
  final Map<String, ValueNotifier<DownloadProgress>> downloadProgressNotifiers =
      {};
  final List<String> activeDownloads = [];

  // List of playlists that are fully available offline
  final ValueNotifier<List<dynamic>> offlinePlaylists;

  ValueNotifier<DownloadProgress> getProgressNotifier(String playlistId) {
    if (!downloadProgressNotifiers.containsKey(playlistId)) {
      downloadProgressNotifiers[playlistId] = ValueNotifier<DownloadProgress>(
        DownloadProgress(total: 0),
      );
    }
    return downloadProgressNotifiers[playlistId]!;
  }

  bool isPlaylistDownloaded(String playlistId) {
    return offlinePlaylists.value.any(
      (playlist) =>
          playlist is Map &&
          playlist['ytid'] == playlistId &&
          playlist['list'] is List &&
          isPlaylistFullyOffline(playlist['list']),
    );
  }

  Map? getOfflinePlaylist(String playlistId) {
    for (final playlist in offlinePlaylists.value) {
      if (playlist is Map && playlist['ytid']?.toString() == playlistId) {
        return playlist;
      }
    }
    return null;
  }

  bool isPlaylistDownloading(String playlistId) {
    return activeDownloads.contains(playlistId);
  }

  /// Marks [playlist] offline when all of its songs are available locally.
  void checkAndAutoMarkOffline(Map playlist) {
    final id = playlist['ytid']?.toString();
    final pList = playlist['list'] as List?;
    if (id == null || pList == null || pList.isEmpty) return;
    if (isPlaylistDownloaded(id)) return;

    if (!isPlaylistFullyOffline(pList)) return;

    offlinePlaylists.value = [
      ...offlinePlaylists.value,
      {
        ...playlist,
        'list': pList,
        'downloadedAt': DateTime.now().millisecondsSinceEpoch,
      },
    ];
    unawaited(
      addOrUpdateData<List>(
        'userNoBackup',
        'offlinePlaylists',
        offlinePlaylists.value,
      ),
    );
  }

  Future<void> downloadPlaylist(BuildContext context, Map playlist) async {
    if (_deleting) return;
    final playlistId = playlist['ytid'] as String? ?? playlist['title'];

    if (playlistId == null || playlistId.isEmpty) {
      showToast(context, context.l10n!.error);
      return;
    }

    // Check if already downloading
    if (isPlaylistDownloading(playlistId)) {
      showToast(context, context.l10n!.alreadyDownloading);
      return;
    }

    // Initialize download state
    final songsList = (playlist['list'] as List<dynamic>? ?? [])
        .map((song) => song is Map ? Map<dynamic, dynamic>.from(song) : song)
        .toList();
    if (songsList.isEmpty) {
      showToast(context, context.l10n!.playlistEmpty);
      return;
    }

    // Set up progress tracking
    final progressNotifier = getProgressNotifier(playlistId)
      ..value = DownloadProgress(total: songsList.length);
    activeDownloads.add(playlistId);
    final token = DownloadToken();
    _jobs[playlistId] = token;

    try {
      final songQueue = Queue<dynamic>.from(songsList);
      const maxConcurrent = 3;
      final workerCount = songsList.length < maxConcurrent
          ? songsList.length
          : maxConcurrent;

      final workers = Future.wait([
        for (var i = 0; i < workerCount; i++)
          _processDownloadQueue(songQueue, progressNotifier, playlistId, token),
      ]).whenComplete(token.dispose);
      await workers.timeout(
        Duration(minutes: songsList.length * 2),
        onTimeout: () {
          logger.log('Download timeout for playlist $playlistId');
          token.cancel();
          return <void>[];
        },
      );

      if (!_current(playlistId, token)) return;
      await _handleDownloadCompletion(context, playlistId, {
        ...playlist,
        'list': songsList,
      }, progressNotifier);
    } catch (e, stackTrace) {
      logger.log(
        'Error during playlist download',
        error: e,
        stackTrace: stackTrace,
      );
      if (_current(playlistId, token) && context.mounted) {
        showToast(context, '${context.l10n!.error}: $e');
      }
    } finally {
      _release(playlistId, token);
      // The timeout can leave workers awaiting a transport. Their token stays
      // cancelled until they unwind; resetting the UI cannot revive them.
    }
  }

  Future<void> _handleDownloadCompletion(
    BuildContext context,
    String playlistId,
    Map playlist,
    ValueNotifier<DownloadProgress> progressNotifier,
  ) async {
    try {
      final songsList = playlist['list'] as List<dynamic>;

      if (!progressNotifier.value.isCancelled &&
          isPlaylistFullyOffline(songsList)) {
        // Create an offline version of the playlist
        final offlinePlaylist = {
          ...playlist,
          'ytid': playlistId,
          'title': playlist['title'],
          'image': playlist['image'],
          'source': playlist['source'],
          'list': songsList,
          'downloadedAt': DateTime.now().millisecondsSinceEpoch,
        };

        // Add to offline playlists
        final updatedPlaylists = List<dynamic>.from(offlinePlaylists.value);

        final existingIndex = updatedPlaylists.indexWhere(
          (p) => p['ytid'] == playlistId,
        );

        if (existingIndex != -1) {
          updatedPlaylists[existingIndex] = offlinePlaylist;
        } else {
          updatedPlaylists.add(offlinePlaylist);
        }

        // Also mark albums/playlists whose songs are now fully offline
        final seenIds = <String>{};
        final userPlaylistSources =
            <Map>[
              ...userCustomPlaylists.value,
              ...userLikedPlaylists.value,
              for (final folder in userPlaylistFolders.value)
                ...List<Map>.from(folder['playlists'] ?? []),
              ...playlists,
            ].where((p) {
              final id = p['ytid']?.toString();
              return id != null && seenIds.add(id);
            }).toList();
        for (final p in userPlaylistSources) {
          final pList = p['list'] as List?;
          if (pList == null ||
              pList.isEmpty ||
              p['ytid'] == playlistId ||
              isPlaylistDownloaded(p['ytid']?.toString() ?? '')) {
            continue;
          }
          if (isPlaylistFullyOffline(pList)) {
            updatedPlaylists.add({
              ...p,
              'list': pList,
              'downloadedAt': DateTime.now().millisecondsSinceEpoch,
            });
          }
        }

        offlinePlaylists.value = updatedPlaylists;
        unawaited(
          addOrUpdateData<List>(
            'userNoBackup',
            'offlinePlaylists',
            offlinePlaylists.value,
          ),
        );

        if (context.mounted) {
          showToast(
            context,
            '${context.l10n!.playlistDownloaded}: ${progressNotifier.value.completed}/${songsList.length}',
          );
        }
      } else if (!progressNotifier.value.isCancelled) {
        // Cancelled toast is shown by cancelDownload, only show failure toast here.
        if (context.mounted) {
          showToast(
            context,
            '${context.l10n!.downloadFailed}: ${progressNotifier.value.failed}/${songsList.length}',
          );
        }
      }

      // Clean up the progress notifier now that the download is fully done.
      cleanupProgressNotifier(playlistId);
    } catch (e, stackTrace) {
      logger.log(
        'Error handling download completion',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> cancelDownload(BuildContext context, String playlistId) async {
    final token = _jobs[playlistId];
    if (token == null) return;
    token.cancel();
    await songDownloadTasks.drainPublications();
    _release(playlistId, token);
    if (context.mounted) showToast(context, context.l10n!.downloadCancelled);
  }

  Future<void> removeOfflinePlaylist(String playlistId) async {
    try {
      final normalizedPlaylistId = playlistId.trim();
      if (normalizedPlaylistId.isEmpty) {
        logger.log('Invalid playlistId for removal');
        return;
      }

      // Find the playlist
      final playlistIndex = offlinePlaylists.value.indexWhere(
        (playlist) =>
            playlist is Map &&
            playlist['ytid']?.toString() == normalizedPlaylistId,
      );

      if (playlistIndex == -1) {
        logger.log('Playlist not found for removal: $normalizedPlaylistId');
        return;
      }

      final playlist = offlinePlaylists.value[playlistIndex] as Map;

      // Get songs that are only in this playlist
      final songsInPlaylist = playlist['list'] as List<dynamic>? ?? [];
      final songIdsUsedElsewhere = _getSongIdsUsedElsewhere(
        normalizedPlaylistId,
      );

      for (final song in songsInPlaylist) {
        try {
          final songId = song['ytid'] as String?;

          if (songId == null || songId.isEmpty) {
            continue;
          }

          // Only remove if not used elsewhere.
          if (!songIdsUsedElsewhere.contains(songId)) {
            await removeSongFromOffline(songId);
          }
        } catch (e, stackTrace) {
          logger.log(
            'Error removing song from offline',
            error: e,
            stackTrace: stackTrace,
          );
        }
      }

      // Remove playlist from offline playlists
      final updatedPlaylists = List<dynamic>.from(offlinePlaylists.value)
        ..removeWhere(
          (p) => p is Map && p['ytid']?.toString() == normalizedPlaylistId,
        );
      offlinePlaylists.value = updatedPlaylists;
      unawaited(
        addOrUpdateData<List>(
          'userNoBackup',
          'offlinePlaylists',
          offlinePlaylists.value,
        ),
      );
    } catch (e, stackTrace) {
      logger.log(
        'Error removing offline playlist',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  /// Removes [songId] from offline storage and updates offline playlist flags.
  Future<bool> removeSongFromOfflineAndResync(String songId) async {
    final success = await removeSongFromOffline(songId);
    if (success) {
      unawaited(_resyncOfflinePlaylistFlags());
    }
    return success;
  }

  /// Removes stale entries from [offlinePlaylists].
  Future<void> _resyncOfflinePlaylistFlags() async {
    final current = offlinePlaylists.value;
    final stillFullyOffline = <dynamic>[];
    var changed = false;

    for (final playlist in current) {
      if (playlist is! Map) {
        stillFullyOffline.add(playlist);
        continue;
      }

      final songs = playlist['list'] as List<dynamic>? ?? [];
      if (isPlaylistFullyOffline(songs)) {
        stillFullyOffline.add(playlist);
      } else {
        changed = true;
        logger.log(
          'Dropping stale offline flag for playlist '
          '${playlist['ytid']}: no longer fully offline',
        );
      }
    }

    if (!changed) return;

    offlinePlaylists.value = stillFullyOffline;
    unawaited(
      addOrUpdateData<List>(
        'userNoBackup',
        'offlinePlaylists',
        offlinePlaylists.value,
      ),
    );
  }

  // Returns a set of song IDs that are used in other playlists or liked songs,
  Set<String> _getSongIdsUsedElsewhere(String excludedPlaylistId) {
    final songIds = <String>{
      for (final playlist in offlinePlaylists.value)
        if (playlist is Map &&
            playlist['ytid']?.toString() != excludedPlaylistId)
          for (final song in playlist['list'] as List<dynamic>? ?? [])
            if (song['ytid'] is String) song['ytid'] as String,
      for (final song in userLikedSongsList.value)
        if (song['ytid'] is String) song['ytid'] as String,
      for (final playlist in getUserCustomPlaylists())
        if (playlist['ytid']?.toString() != excludedPlaylistId)
          for (final song in playlist['list'] as List<dynamic>? ?? [])
            if (song['ytid'] is String) song['ytid'] as String,
    };

    return songIds;
  }

  Future<void> deleteAllDownloads() async {
    if (_deleting) return;
    _deleting = true;
    for (final entry in _jobs.entries.toList()) {
      entry.value.cancel();
      _release(entry.key, entry.value);
    }
    try {
      await songDownloadTasks.deleteAll(() async {
        final tracksDir = Directory(
          '$applicationDirPath/${FilePaths.tracksDir}',
        );
        final artworksDir = Directory(
          '$applicationDirPath/${FilePaths.artworksDir}',
        );

        if (await tracksDir.exists()) {
          await tracksDir.delete(recursive: true);
        }
        if (await artworksDir.exists()) {
          await artworksDir.delete(recursive: true);
        }

        await FilePaths.ensureDirectoriesExist();

        userOfflineSongs.value = [];

        offlinePlaylists.value = [];

        for (final notifier in downloadProgressNotifiers.values) {
          notifier.value = DownloadProgress(total: 0);
        }
        activeDownloads.clear();

        await addOrUpdateData<List>('userNoBackup', 'offlineSongs', []);
        await addOrUpdateData<List>('userNoBackup', 'offlinePlaylists', []);
      });

      logger.log('All downloads deleted successfully');
    } catch (e, stackTrace) {
      logger.log(
        'Error deleting all downloads',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    } finally {
      _deleting = false;
    }
  }

  void cleanupProgressNotifier(String playlistId) {
    try {
      if (downloadProgressNotifiers.containsKey(playlistId)) {
        final notifier = downloadProgressNotifiers[playlistId];
        notifier?.value = DownloadProgress(total: 0);
      }
    } catch (e, stackTrace) {
      logger.log(
        'Error cleaning up progress notifier',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _processDownloadQueue(
    Queue<dynamic> songQueue,
    ValueNotifier<DownloadProgress> progressNotifier,
    String playlistId,
    DownloadToken token,
  ) async {
    while (songQueue.isNotEmpty && _current(playlistId, token)) {
      final song = songQueue.removeFirst();

      try {
        if (song is Map && isDeviceLocalSong(song)) {
          if (isLocallyPlayableSong(song)) {
            progressNotifier.value.completed++;
          } else {
            progressNotifier.value.failed++;
          }
          progressNotifier.notifyListeners();
          continue;
        }
        if (song == null ||
            song['ytid'] == null ||
            song['ytid'].toString().isEmpty) {
          logger.log('Invalid song data in playlist download');
          progressNotifier.value.failed++;
          progressNotifier.notifyListeners();
          continue;
        }

        // Skip if already offline
        if (isSongAlreadyOffline(song['ytid'])) {
          // Find the existing offline song to get the correct audioPath
          final offlineSong = getOfflineSongByYtid(song['ytid']);
          if (offlineSong.isNotEmpty) {
            // Update the song in the playlist with the correct offline properties
            song['audioPath'] = offlineSong['audioPath'];
            song['artworkPath'] = offlineSong['artworkPath'];
          }
          // Update progress
          progressNotifier.value.completed++;
          progressNotifier.notifyListeners();
        } else {
          final success = await downloadSong(Map.from(song), token);
          if (!_current(playlistId, token)) return;
          if (success) {
            progressNotifier.value.completed++;
          } else {
            progressNotifier.value.failed++;
          }
          progressNotifier.notifyListeners();
        }
      } catch (e, stackTrace) {
        if (!_current(playlistId, token)) return;
        logger.log(
          'Failed to download song: ${song?['title']}',
          error: e,
          stackTrace: stackTrace,
        );
        progressNotifier.value.failed++;
        progressNotifier.notifyListeners();
      }
    }
  }
}

class DownloadProgress {
  DownloadProgress({
    required this.total,
    this.completed = 0,
    this.failed = 0,
    this.isCancelled = false,
  });

  final int total;
  int completed;
  int failed;
  bool isCancelled;

  double get progress {
    if (total <= 0) return 0;
    final totalProcessed = completed + failed;
    return totalProcessed > total ? 1.0 : totalProcessed / total;
  }

  @override
  String toString() {
    final percentage = (progress * 100).toStringAsFixed(1);
    return '$percentage% ($completed/$total)';
  }
}

// Global instance for easy access
final offlinePlaylistService = OfflinePlaylistService();
