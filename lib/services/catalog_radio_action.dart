import 'dart:async';

import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/extensions/l10n.dart';
import 'package:musify/main.dart';
import 'package:musify/screens/catalog_radio_page.dart';
import 'package:musify/services/catalog_radio_service.dart';
import 'package:musify/services/genre_radio_launch.dart';
import 'package:musify/services/router_service.dart';
import 'package:musify/services/settings_manager.dart';
import 'package:musify/widgets/liquid_glass.dart';

export 'package:musify/services/genre_radio_launch.dart'
    show catalogRadioGate, catalogRadioProvider, genreRadioVariety;

final genreRadioLoading = ValueNotifier<RadioGenre?>(null);
typedef CatalogRadioCommit = Future<bool> Function(
  List<Map>,
  GenreRadioSession?,
  VoidCallback,
);

Future<void> startArtistRadio(
  BuildContext context, {
  Map? profile,
  Map? song,
  CatalogRadioProvider? provider,
  CatalogRadioCommit? commit,
}) => _launchCatalogRadio(
  context,
  provider: provider,
  profile: profile,
  song: song,
  commit: commit,
);

Future<void> startGenreRadio(
  BuildContext context,
  RadioGenre genre, {
  CatalogRadioProvider? provider,
  CatalogRadioCommit? commit,
}) => _launchCatalogRadio(
  context,
  provider: provider,
  genre: genre,
  commit: commit,
);

Future<void> _launchCatalogRadio(
  BuildContext context, {
  CatalogRadioProvider? provider,
  RadioGenre? genre,
  Map? profile,
  Map? song,
  CatalogRadioCommit? commit,
}) async {
  final request = catalogRadioGate.begin();
  final l10n = context.l10n!;
  final messenger = ScaffoldMessenger.of(context);
  void notice(String text) {
    if (messenger.mounted)
      messenger.showSnackBar(SnackBar(content: Text(text)));
  }

  if (offlineMode.value) {
    genreRadioLoading.value = null;
    request.cancel();
    notice(l10n.radioOffline);
    return;
  }
  provider ??= catalogRadioProvider;
  genreRadioLoading.value = genre;
  final navigator = Navigator.of(context, rootNavigator: true);
  final origin = ModalRoute.of(context);
  final router = GoRouter.maybeOf(context);
  final base = NavigationManager.basePathFor(context);
  DialogRoute<void>? dialog;
  if (genre == null) {
    dialog = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) request.cancel();
        },
        child: Dialog(
          backgroundColor: Colors.transparent,
          child: LiquidGlassSurface(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const CircularProgressIndicator(),
                const SizedBox(height: 20),
                Text(l10n.artistRadioLoading, textAlign: TextAlign.center),
                TextButton(onPressed: request.cancel, child: Text(l10n.cancel)),
              ],
            ),
          ),
        ),
      ),
    );
    unawaited(navigator.push(dialog));
  }
  GenreRadioSession? session;
  var accepted = false;
  try {
    final catalog = provider;
    var resolved = profile;
    session = genre == null
        ? null
        : await prepareGenreRadio(genre, catalog, request);
    final songs = genre != null
        ? session?.songs ?? const <Map>[]
        : await request.run<List<Map>>(() async {
                resolved ??= song == null
                    ? null
                    : await catalog.artistForSong(song, request);
                if (resolved == null) return <Map>[];
                return ArtistRadioGenerator(catalog)
                    .generate(request, profile: resolved);
              }) ??
              <Map>[];
    if (!catalogRadioGate.owns(request) || !context.mounted) return;
    if (offlineMode.value) {
      notice(l10n.radioOffline);
      return;
    }
    if (songs.isEmpty) {
      notice(
        genre == null
            ? l10n.artistRadioUnavailable
            : l10n.genreRadioUnavailable,
      );
      return;
    }
    void onGenreEnd() => notice(
      offlineMode.value ? l10n.radioOffline : l10n.genreRadioExhausted,
    );
    List<Map>? started;
    if (commit != null) {
      if (await commit(songs, session, onGenreEnd)) started = songs;
    } else {
      started = await audioHandler.launchRadio(
        songs,
        genre: session,
        selection: request,
        onGenreEnd: onGenreEnd,
        isCurrent: () => context.mounted,
      );
    }
    accepted = started != null;
    if (!accepted && catalogRadioGate.owns(request))
      notice(l10n.radioUnavailable);
    if (started != null &&
        catalogRadioGate.owns(request) &&
        origin?.isActive != false) {
      if (genre != null) genreRadioVariety.remember(genre, started);
      if (dialog?.isActive == true && navigator.mounted)
        navigator.removeRoute(dialog!);
      final id = genre == null
          ? 'artist:${resolved?['ytid']}'
          : 'genre:${genre.name}';
      final title = genre == null
          ? l10n.artistRadioTitle(
              '${resolved?['title'] ?? songs.first['artist']}',
            )
          : l10n.genreRadioTitle(genre.label);
      // Same shell route as song radio: a full-screen Player stays above it.
      if (router != null)
        unawaited(
          router.push(
            '$base/songRadio/${Uri.encodeComponent(id)}',
            extra: CatalogRadioView(
              title: title,
              songs: started,
              genre: session,
            ),
          ),
        );
    }
  } catch (_) {
    if (catalogRadioGate.owns(request)) notice(l10n.radioUnavailable);
  } finally {
    if (!accepted) session?.cancel();
    if (dialog?.isActive == true && navigator.mounted)
      navigator.removeRoute(dialog!);
    if (catalogRadioGate.owns(request)) genreRadioLoading.value = null;
    request.cancel();
  }
}
