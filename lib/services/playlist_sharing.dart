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

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:musify/main.dart';
import 'package:musify/services/proxy_manager.dart';
import 'package:musify/services/settings_manager.dart';
import 'package:musify/utilities/formatter.dart';
import 'package:musify/utilities/playlist_csv.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

class PlaylistImportResult {
  const PlaylistImportResult(this.playlist, this.requested);
  final Map<String, dynamic> playlist;
  final int requested;
  int get resolved => (playlist['list'] as List).length;
  bool get partial => resolved < requested;
}

class PlaylistSharingService {
  static Future<bool> shareSongCollectionCsv({
    required String title,
    required Iterable<Map> songs,
    required String shareText,
  }) => sharePlaylistCsv({
    'title': title,
    'source': 'user-created',
    'list': songs.toList(growable: false),
  }, shareText: shareText);

  static Future<bool> sharePlaylistCsv(
    Map playlist, {
    required String shareText,
  }) async {
    final csv = createPlaylistCsv(playlist);
    final fileName = playlistCsvFileName(playlist['title']?.toString());
    final directory = await getTemporaryDirectory();
    final file = File('${directory.path}${Platform.pathSeparator}$fileName');
    await file.writeAsString(csv, flush: true);

    final result = await SharePlus.instance.share(
      ShareParams(
        title: shareText,
        subject: shareText,
        text: shareText,
        files: [XFile(file.path, mimeType: 'text/csv')],
        fileNameOverrides: [fileName],
      ),
    );
    return result.status != ShareResultStatus.unavailable;
  }

  static Map<String, dynamic> createCompactPlaylist(Map fullPlaylist) {
    return {
      'title': fullPlaylist['title'],
      if (fullPlaylist['image'] != null) 'image': fullPlaylist['image'],
      'source': 'user-created',
      'list': fullPlaylist['list'].map((song) => song['ytid']).toList(),
    };
  }

  static Future<PlaylistImportResult?> expandCompactPlaylist(
    Map<String, dynamic> compactPlaylist, {
    Future<Map> Function(String)? lookup,
    bool? offline,
    Duration budget = const Duration(seconds: 30),
  }) async {
    if (offline ?? offlineMode.value) return null;
    final rawIds = compactPlaylist['list'];
    final title = compactPlaylist['title'];
    if (rawIds is! List ||
        rawIds.isEmpty ||
        rawIds.length > 2000 ||
        title is! String ||
        title.trim().isEmpty)
      return null;
    final ownsClient = lookup == null && useProxy.value;
    YoutubeExplode? client;
    try {
      if (lookup == null) {
        client = ownsClient
            ? await ProxyManager().getYoutubeExplodeClient()
            : ProxyManager().getClientSync();
        if (client == null) return null;
      }
      final resolver =
          lookup ??
          ((String id) async =>
              returnSongLayout(0, await client!.videos.get(id)));
      final clock = Stopwatch()..start();
      final results = <int, Map>{};
      var next = 0;
      Future<void> worker() async {
        while (next < rawIds.length && clock.elapsed < budget) {
          if (offline ?? offlineMode.value) return;
          final index = next++;
          final id = rawIds[index];
          if (id is! String || !RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(id))
            continue;
          try {
            final remaining = budget - clock.elapsed;
            final song = await resolver(id).timeout(
              remaining < const Duration(seconds: 12)
                  ? remaining
                  : const Duration(seconds: 12),
            );
            if (clock.elapsed < budget && !(offline ?? offlineMode.value)) {
              results[index] = song;
            }
          } catch (error, stackTrace) {
            logger.log(
              'Playlist link track unavailable',
              error: error,
              stackTrace: stackTrace,
            );
          }
        }
      }

      await Future.wait(
        List.generate(math.min(3, rawIds.length), (_) => worker()),
      );
      if (results.isEmpty || (offline ?? offlineMode.value)) return null;
      return PlaylistImportResult({
        'title': title,
        'source': 'user-created',
        if (compactPlaylist['image'] is String)
          'image': compactPlaylist['image'],
        'list': [
          for (var index = 0; index < rawIds.length; index++)
            if (results.containsKey(index)) results[index]!,
        ],
      }, rawIds.length);
    } finally {
      if (ownsClient) client?.close();
    }
  }

  static String encodePlaylist(Map playlist) {
    final compactPlaylist = createCompactPlaylist(playlist);
    return base64Url.encode(utf8.encode(json.encode(compactPlaylist)));
  }

  static Future<PlaylistImportResult?> decodeAndExpandPlaylist(
    String encodedPlaylist,
  ) async {
    try {
      if (encodedPlaylist.length > 256000 || offlineMode.value) return null;
      final jsonString = utf8.decode(base64Url.decode(encodedPlaylist));
      final compactPlaylist = json.decode(jsonString) as Map<String, dynamic>;
      return await expandCompactPlaylist(compactPlaylist);
    } catch (e, stackTrace) {
      logger.log('Failed to decode playlist', error: e, stackTrace: stackTrace);
      return null;
    }
  }
}
