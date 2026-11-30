import 'dart:math';

import 'package:musify/utilities/automatic_song_selection.dart';
import 'package:musify/utilities/formatter.dart';
import 'package:musify/utilities/song_source.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

/// Sample only recent online seeds; retain recency order for ranking.
List<Map> recommendationSeeds(Iterable<dynamic> songs, {Random? random}) {
  final seen = <String>{};
  final recent = songs
      .whereType<Map>()
      .where((song) {
        final id = songIdentity(song);
        return !isDeviceLocalSong(song) &&
            id != null &&
            id.isNotEmpty &&
            !id.startsWith('local:') &&
            seen.add(id);
      })
      .take(20)
      .toList();
  final picks = recent.asMap().entries.toList()..shuffle(random);
  final selected = picks.take(5).toList()
    ..sort((a, b) => a.key.compareTo(b.key));
  return selected.map((entry) => entry.value).toList();
}

Future<List<Map>> collectRecommendations(
  List<Map> seeds, {
  required Future<Iterable<Video>> Function(String id) relatedFor,
  Duration budget = const Duration(seconds: 10),
}) async {
  if (seeds.isEmpty) return [];
  final seedIds = seeds.map(songIdentity).toSet();
  final pages = await Future.wait(
    seeds.map((seed) async {
      try {
        // Build isolated results: timed-out work cannot mutate returned rankings.
        final videos = await relatedFor(songIdentity(seed)!).timeout(budget);
        final seen = <String>{};
        return videos
            .where(
              (video) =>
                  !seedIds.contains(video.id.value) &&
                  selectAutomaticSong([video]) != null &&
                  seen.add(video.id.value),
            )
            .take(8)
            .toList();
      } catch (_) {
        return <Video>[];
      }
    }),
  );
  final scores = <String, double>{};
  final maps = <String, Map>{};
  for (final (seedIndex, videos) in pages.indexed) {
    for (final (rank, video) in videos.indexed) {
      final id = video.id.value;
      scores[id] =
          (scores[id] ?? 0) + (1 - rank / 8) * (1 - seedIndex / seeds.length);
      maps[id] = returnSongLayout(0, video);
    }
  }
  final sorted = scores.keys.toList()
    ..sort((a, b) => scores[b]!.compareTo(scores[a]!));
  return sorted.take(15).map((id) => maps[id]!).toList();
}
