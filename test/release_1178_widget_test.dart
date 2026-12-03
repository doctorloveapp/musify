import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:musify/localization/app_localizations.dart';
import 'package:musify/main.dart' as app;
import 'package:musify/services/common_services.dart';
import 'package:musify/services/io_service.dart';
import 'package:musify/services/local_audio_service.dart';
import 'package:musify/services/settings_manager.dart';
import 'package:musify/services/playlist_download_service.dart';
import 'package:musify/widgets/app_startup.dart';

import 'helpers/radio_player.dart';

Widget shell(Widget child) => MaterialApp(
  locale: const Locale('it'),
  localizationsDelegates: const [
    AppLocalizations.delegate,
    ...GlobalMaterialLocalizations.delegates,
  ],
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: child),
);

void main() {
  for (final accepted in [false, true]) {
    testWidgets(
      'partial playlist import requires explicit choice ($accepted)',
      (tester) async {
        late BuildContext context;
        await tester.pumpWidget(
          shell(
            Builder(
              builder: (c) {
                context = c;
                return const SizedBox();
              },
            ),
          ),
        );
        final result = app.confirmPlaylistImport(context, 2, 3);
        await tester.pumpAndSettle();
        expect(
          find.text('Trovati 2 brani su 3. Importare i brani disponibili?'),
          findsOneWidget,
        );
        await tester.tap(find.text(accepted ? 'Conferma' : 'Annulla').last);
        await tester.pumpAndSettle();
        expect(await result, accepted);
        expect(await app.confirmPlaylistImport(context, 0, 3), false);
        expect(await app.confirmPlaylistImport(context, 3, 3), true);
      },
    );
  }
  for (final stage in ['storage', 'audio']) {
    testWidgets(
      'failed $stage startup retries without mounting the player early',
      (tester) async {
        var attempts = 0, playerBuilds = 0;
        final retry = Completer<void>();
        await tester.pumpWidget(
          AppStartup(
            initialize: () async {
              if (++attempts == 1) throw StateError('$stage unavailable');
              await retry.future;
            },
            child: Builder(
              builder: (_) {
                playerBuilds++;
                return const SizedBox();
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(playerBuilds, 0);
        expect(find.text('Try again'), findsOneWidget);
        await tester.tap(find.text('Try again'));
        await tester.pump();
        expect(playerBuilds, 0);
        retry.complete();
        await tester.pumpAndSettle();
        expect(playerBuilds, 1);
        expect(attempts, 2);
        expect(tester.takeException(), isNull);
      },
    );
  }

  group('playlist download completion and cancellation', () {
    late Directory root;
    late RadioTestPlayer player;
    setUpAll(() async {
      root = await Directory.systemTemp.createTemp('musify_download_widgets_');
      Hive.init(root.path);
      applicationDirPath = root.path;
      for (final name in [
        'user',
        'settings',
        'userNoBackup',
        'cache',
        'localLibrary',
      ]) {
        await Hive.openBox(name);
      }
      offlineMode.value = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('com.ryanheise.audio_session'),
            (_) async => null,
          );
      await initializeLocalAudioService();
      player = RadioTestPlayer();
      app.audioHandler = RadioTestHandler(player);
    });
    tearDownAll(() async {
      await app.audioHandler.stop();
      await player.dispose();
      await Hive.close();
      await root.delete(recursive: true);
    });

    testWidgets(
      '2 of 3 remain partial; retry downloads only the missing track',
      (tester) async {
        late BuildContext context;
        await tester.pumpWidget(
          shell(
            Builder(
              builder: (c) {
                context = c;
                return const SizedBox();
              },
            ),
          ),
        );
        await tester.runAsync(() async {
          userOfflineSongs.value = [];
          final songs = List.generate(
            3,
            (i) => {'ytid': 'v000000000$i', 'title': 'Song $i'},
          );
          var fail = true;
          final calls = <String>[];
          final service = OfflinePlaylistService.forTesting(
            downloadSong: (song, token) async {
              calls.add(song['ytid']);
              if (song['ytid'] == songs.last['ytid'] && fail) return false;
              userOfflineSongs.value = [
                ...userOfflineSongs.value,
                {...song, 'audioPath': '/download.m4a'},
              ];
              return true;
            },
          );
          final playlist = {
            'ytid': 'test-list',
            'title': 'demo',
            'list': songs,
          };
          await service.downloadPlaylist(context, playlist);
          expect(service.isPlaylistDownloaded('test-list'), false);
          expect(userOfflineSongs.value, hasLength(2));
          fail = false;
          await service.downloadPlaylist(context, playlist);
          expect(calls.where((id) => id == songs[0]['ytid']), hasLength(1));
          expect(calls.where((id) => id == songs.last['ytid']), hasLength(2));
          expect(service.isPlaylistDownloaded('test-list'), true);
          expect(service.offlinePlaylists.value.single['list'], hasLength(3));
        });
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 1));
      },
    );

    testWidgets(
      'cancel and retry cannot revive old workers or remove the new job',
      (tester) async {
        late BuildContext context;
        await tester.pumpWidget(
          shell(
            Builder(
              builder: (c) {
                context = c;
                return const SizedBox();
              },
            ),
          ),
        );
        await tester.runAsync(() async {
          userOfflineSongs.value = [];
          final blocked = Completer<void>();
          final oldStarted = Completer<void>();
          final songs = List.generate(
            6,
            (i) => {'ytid': 'w000000000$i', 'title': 'Song $i'},
          );
          var calls = 0;
          final service = OfflinePlaylistService.forTesting(
            downloadSong: (song, token) async {
              final n = ++calls;
              if (n <= 3) {
                if (n == 3) oldStarted.complete();
                await blocked.future;
                return false;
              }
              token.check();
              userOfflineSongs.value = [...userOfflineSongs.value, song];
              return true;
            },
          );
          final playlist = {
            'ytid': 'same-list',
            'title': 'demo',
            'list': songs,
          };
          final old = service.downloadPlaylist(context, playlist);
          await oldStarted.future;
          await service.cancelDownload(context, 'same-list');
          await service.downloadPlaylist(context, playlist);
          blocked.complete();
          await old;
          expect(calls, 9);
          expect(service.isPlaylistDownloaded('same-list'), true);
          expect(service.offlinePlaylists.value, hasLength(1));
          expect(service.activeDownloads, isEmpty);
        });
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 1));
      },
    );
  });
}
