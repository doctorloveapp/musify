import 'dart:async';

import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/extensions/l10n.dart';
import 'package:musify/main.dart';
import 'package:musify/services/common_services.dart';
import 'package:musify/services/router_service.dart';
import 'package:musify/services/settings_manager.dart';
import 'package:musify/services/song_radio_service.dart';
import 'package:musify/services/youtube_radio_catalog.dart';
import 'package:musify/utilities/song_source.dart';
import 'package:musify/widgets/liquid_glass.dart';

Future<void> startRadioFromSong(
  BuildContext context,
  Map song, {
  bool fromPlayer = false,
  bool Function()? isCurrent,
  SongRadioService? service,
}) async {
  if (!canStartSongRadio(song)) return;
  final l10n = context.l10n!;
  final messenger = ScaffoldMessenger.of(context);
  void notice(String text) {
    if (messenger.mounted)
      messenger.showSnackBar(SnackBar(content: Text(text)));
  }

  if (offlineMode.value) {
    notice(l10n.radioOffline);
    return;
  }
  final router = GoRouter.of(context);
  final path = NavigationManager.songRadioPath(context, songIdentity(song)!);
  final origin = ModalRoute.of(context);
  final navigator = Navigator.of(context, rootNavigator: true);
  final request = RadioRequest();
  var finishedGenerating = false;
  late final DialogRoute<void> dialog;
  void cancel() {
    request.cancel();
    if (dialog.isCurrent) navigator.pop();
  }

  dialog = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) cancel();
      },
      child: Dialog(
        backgroundColor: Colors.transparent,
        child: LiquidGlassSurface(
          padding: const EdgeInsets.all(24),
          child: Column(
            key: const ValueKey('song-radio-loading'),
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 20),
              Text(l10n.radioLoading, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              TextButton(onPressed: cancel, child: Text(l10n.cancel)),
            ],
          ),
        ),
      ),
    ),
  );
  unawaited(
    navigator.push(dialog).whenComplete(() {
      if (!finishedGenerating) request.cancel();
    }),
  );
  SongRadioSession? session;
  try {
    session = await (service ?? SongRadioService(YouTubeRadioCatalog()))
        .generate(
          Map.from(song),
          request,
          tasteIds: {
            for (final item in [
              ...userLikedSongsList.value,
              ...userRecentlyPlayed.value,
            ].whereType<Map>())
              if (songIdentity(item) case final id?) id,
          },
        );
  } catch (_) {
    // Providers are isolated; a malformed result still cannot touch playback.
  } finally {
    finishedGenerating = true;
    if (dialog.isActive && navigator.mounted) navigator.removeRoute(dialog);
  }
  final cancelled = request.cancelled;
  request.cancel(); // close the lifetime of every outstanding catalog branch
  if (cancelled) {
    notice(l10n.radioCancelled);
    return;
  }
  if (offlineMode.value) {
    notice(l10n.radioOffline);
    return;
  }
  if (origin?.isActive == false ||
      (fromPlayer && isCurrent != null && !isCurrent()))
    return;
  if (session == null) {
    notice(l10n.radioUnavailable);
    return;
  }
  if (!await audioHandler.startSongRadio(session.songs)) {
    notice(l10n.radioUnavailable);
    return;
  }
  // The target belongs to the shell's branch navigator. A Now Playing route
  // on the parent navigator stays above it, including during transitions.
  if (origin?.isActive != false) unawaited(router.push(path, extra: session));
}
