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
  final expectedDuration = readMediaDuration(duration);
  final candidates = library.where((song) {
    if (!isDeviceLocalSong(song) ||
        _words('${song['title'] ?? ''}') != _words(title) ||
        _words('${song['artist'] ?? ''}') != _words(artist))
      return false;
    final actual = readMediaDuration(song['duration']);
    return expectedDuration == null ||
        (actual != null &&
            (actual - expectedDuration).inMilliseconds.abs() <= 2000);
  }).toList();
  // An ID match alone cannot disambiguate files on a different device.
  if (candidates.length != 1) return null;
  return Map<String, dynamic>.from(candidates.single);
}
