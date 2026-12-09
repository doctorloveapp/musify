import 'package:musify/utilities/media_duration.dart';
import 'package:musify/utilities/song_source.dart';

String _words(String value) => value
    .toLowerCase()
    .trim()
    .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
    .trim();

/// MediaStore IDs are scoped to a device. Metadata must confirm an ID from CSV.
/// Ambiguous recordings remain unresolved rather than selecting a random file.
Map<String, dynamic>? matchLocalCsvSong(
  Iterable<Map> library, {
  required String title,
  required String artist,
  String? id,
  dynamic duration,
}) {
  final candidates = findLocalCsvCandidates(
    library,
    title: title,
    artist: artist,
    duration: duration,
  );
  return candidates.length == 1
      ? Map<String, dynamic>.from(candidates.single)
      : null;
}

List<Map<String, dynamic>> findLocalCsvCandidates(
  Iterable<Map> library, {
  required String title,
  required String artist,
  String? album,
  dynamic duration,
  dynamic size,
}) {
  final expectedDuration = readMediaDuration(duration);
  final candidates = library.where((song) {
    final metadata = song['originalMetadata'] is Map
        ? song['originalMetadata'] as Map
        : song;
    if (!isDeviceLocalSong(song) ||
        song['missing'] == true ||
        _words('${metadata['title'] ?? ''}') != _words(title) ||
        _words('${metadata['artist'] ?? ''}') != _words(artist))
      return false;
    if (album != null &&
        album.trim().isNotEmpty &&
        _words('${metadata['album'] ?? ''}') != _words(album))
      return false;
    if (size is num &&
        size > 0 &&
        metadata['size'] is num &&
        size != metadata['size'])
      return false;
    final actual = readMediaDuration(metadata['duration']);
    return expectedDuration == null ||
        (actual != null &&
            (actual - expectedDuration).inMilliseconds.abs() <= 2000);
  }).toList();
  return candidates.map(Map<String, dynamic>.from).toList();
}
