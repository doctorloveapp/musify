import 'dart:async';

import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/extensions/l10n.dart';
import 'package:musify/main.dart';
import 'package:musify/services/common_services.dart';
import 'package:musify/services/genre_radio_launch.dart' show catalogRadioGate;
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
  final request = catalogRadioGate.begin(budget: const Duration(seconds: 12));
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
  try {
    final session = await (service ?? SongRadioService(YouTubeRadioCatalog()))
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
    bool current() =>
        origin?.isActive != false &&
        (!fromPlayer || isCurrent?.call() != false);
    if (request.cancelled) {
      notice(l10n.radioCancelled);
      return;
    }
    if (offlineMode.value) {
      notice(l10n.radioOffline);
      return;
    }
    if (!current()) return;
    if (session == null) {
      notice(l10n.radioUnavailable);
      return;
    }
    final started = await audioHandler.launchRadio(
      session.songs,
      selection: request,
      isCurrent: current,
    );
    if (started == null) {
      if (request.cancelled) {
        notice(l10n.radioCancelled);
      } else if (current()) {
        notice(offlineMode.value ? l10n.radioOffline : l10n.radioUnavailable);
      }
      return;
    }
    if (origin?.isActive != false) {
      final view = started.length == session.songs.length
          ? session
          : SongRadioSession(started, seed: session.seed);
      unawaited(router.push(path, extra: view));
    }
  } catch (_) {
    if (!request.cancelled) notice(l10n.radioUnavailable);
  } finally {
    finishedGenerating = true;
    request.cancel();
    if (dialog.isActive && navigator.mounted) navigator.removeRoute(dialog);
  }
}
