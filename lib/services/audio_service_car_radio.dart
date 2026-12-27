part of 'audio_service.dart';

const _rootRadio = 'genre_radio';
const _carGenrePrefix = 'genre_radio:';
const _androidGroupTitle =
    'android.media.browse.CONTENT_STYLE_GROUP_TITLE_HINT';

RadioGenre? _carGenreFromId(String id) {
  for (final genre in RadioGenre.values) {
    if (id == '$_carGenrePrefix${genre.name}') return genre;
  }
  return null;
}

extension _AndroidAutoRadio on MusifyAudioHandler {
  MediaItem _carGenreItem(RadioGenre genre) {
    final l10n = lookupAppLocalizations(languageSetting);
    final group = switch (genre.group) {
      RadioGenreGroup.mainstream => l10n.radioGroupMainstream,
      RadioGenreGroup.rhythm => l10n.radioGroupRhythm,
      RadioGenreGroup.atmosphere => l10n.radioGroupAtmosphere,
    };
    return MediaItem(
      id: '$_carGenrePrefix${genre.name}',
      title: genre.label,
      artUri: MusifyAudioHandler._carDefaultArtwork,
      extras: {_androidGroupTitle: group},
    );
  }

  Future<void> _startCarGenreRadio(RadioGenre genre) async {
    final selection = catalogRadioGate.begin();
    GenreRadioSession? session;
    List<Map>? started;
    try {
      if (offlineMode.value) return;
      session = await prepareGenreRadio(
        genre,
        _carRadioProvider ?? catalogRadioProvider,
        selection,
      );
      if (session == null || !selection.active || offlineMode.value) return;
      started = await launchRadio(
        session.songs,
        genre: session,
        selection: selection,
      );
      if (started != null) genreRadioVariety.remember(genre, started);
    } finally {
      if (started == null) session?.cancel();
      selection.cancel();
    }
  }
}
