import 'package:audio_service/audio_service.dart';

/// Presentation fallbacks only: never modifies the media item or library.
List<Uri> trackArtworkCandidates(MediaItem track, {Uri? selected}) {
  final result = <Uri>[];
  void add(Object? value) {
    final text = value?.toString() ?? '';
    final uri = value is Uri
        ? value
        : text.startsWith('//')
        ? Uri.tryParse('https:$text')
        : text.startsWith('/') || RegExp(r'^[A-Za-z]:[\\/]').hasMatch(text)
        ? Uri.file(text)
        : Uri.tryParse(text);
    if (uri != null &&
        {'https', 'http', 'file'}.contains(uri.scheme) &&
        !result.contains(uri))
      result.add(uri);
  }

  add(selected);
  add(track.artUri);
  for (final key in [
    'artworkPath',
    'artWorkPath',
    'highResImage',
    'image',
    'lowResImage',
  ]) {
    add(track.extras?[key]);
  }
  final id = (track.extras?['ytid'] ?? track.id).toString();
  if (RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(id)) {
    add('https://i.ytimg.com/vi/$id/hqdefault.jpg');
    add('https://i.ytimg.com/vi/$id/default.jpg');
  }
  return result;
}
