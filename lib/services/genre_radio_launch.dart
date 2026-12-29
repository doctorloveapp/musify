import 'package:musify/services/catalog_radio_service.dart';
import 'package:musify/services/common_services.dart';
import 'package:musify/services/song_radio_service.dart';
import 'package:musify/services/youtube_catalog_radio.dart';
import 'package:musify/utilities/song_source.dart';

final CatalogRadioProvider catalogRadioProvider = YouTubeCatalogRadio();
final catalogRadioGate = RadioLaunchGate();
final genreRadioVariety = GenreRadioVariety();

Future<GenreRadioSession?> prepareGenreRadio(
  RadioGenre genre,
  CatalogRadioProvider provider,
  RadioRequest request, {
  void Function(int count)? onCatalogResult,
}) async {
  final taste = {
    for (final song in [
      ...userLikedSongsList.value,
      ...userRecentlyPlayed.value,
    ].whereType<Map>())
      if (songIdentity(song) case final id?) id,
  };
  final tracks = await request.run(() => provider.genreTracks(genre, request));
  if (tracks == null || !request.active) return null;
  onCatalogResult?.call(tracks.length);
  final songs = selectGenreBatch(
    genre,
    tracks,
    tasteIds: taste,
    recentIds: genreRadioVariety.recentFor(genre),
    avoidStartingWith: genreRadioVariety.firstFor(genre),
  );
  return songs.isEmpty
      ? null
      : GenreRadioSession(
          genre: genre,
          provider: provider,
          initial: songs,
          tasteIds: taste,
        );
}
