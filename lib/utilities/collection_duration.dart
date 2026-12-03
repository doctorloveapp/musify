import 'package:musify/localization/app_localizations.dart';
import 'package:musify/utilities/media_duration.dart';

/// Sum known metadata only; never fetch or resolve audio to populate a badge.
Duration collectionDuration(Iterable<dynamic> songs) =>
    songs.whereType<Map>().fold(
      Duration.zero,
      (total, song) =>
          total + (readMediaDuration(song['duration']) ?? Duration.zero),
    );

String collectionDurationLabel(Duration total, AppLocalizations l10n) {
  if (total.inMinutes == 0) return l10n.collectionUnderMinute;
  if (total.inHours == 0) return l10n.collectionMinutes(total.inMinutes);
  return l10n.collectionHoursMinutes(
    total.inHours,
    total.inMinutes.remainder(60),
  );
}
