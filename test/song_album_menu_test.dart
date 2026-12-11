import 'dart:async';
import 'dart:io';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive/hive.dart';
import 'package:just_audio/just_audio.dart';
import 'package:musify/main.dart' as app;
import 'package:material_ui/material_ui.dart';
import 'package:musify/localization/app_localizations.dart';
import 'package:musify/services/audio_service.dart';
import 'package:musify/services/io_service.dart';
import 'package:musify/services/local_audio_service.dart';
import 'package:musify/services/settings_manager.dart';
import 'package:musify/services/song_album_service.dart';
import 'package:musify/widgets/now_playing/player_glass.dart';
import 'package:musify/widgets/overflow_menu_button.dart';
import 'package:musify/widgets/song_bar.dart';

class _Player extends AudioPlayer {
  @override
  Future<void> setAndroidAudioAttributes(
    AndroidAudioAttributes attributes,
  ) async {}
  @override
  Future<void> setLoopMode(LoopMode mode) async {}
  @override
  Future<void> setShuffleModeEnabled(bool enabled) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late MusifyAudioHandler handler;
  const song = {'ytid': 'abcdefghijk', 'title': 'Track', 'artist': 'Artist'};
  final album = {
    'ytid': 'MPREb_album',
    'title': 'Album title',
    'isAlbum': true,
    'list': [],
  };
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('musify_menu_');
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
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.ryanheise.audio_session'),
          (_) async => null,
        );
    await initializeLocalAudioService();
    handler = MusifyAudioHandler(player: _Player());
    app.audioHandler = handler;
    offlineMode.value = false;
    wrappedEnabled.value = false;
  });
  tearDownAll(() async {
    await handler.audioPlayer.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    await Hive.close();
    await root.delete(recursive: true);
  });

  Future<void> mount(WidgetTester tester, Widget child) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          snackBarTheme: const SnackBarThemeData(
            behavior: SnackBarBehavior.floating,
          ),
        ),
        locale: const Locale('it'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: Center(child: child)),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester, {bool player = false}) async {
    await tester.tap(
      player
          ? find.byType(PlayerGlassButton)
          : find.byType(OverflowMenuButton<String>),
    );
    await tester.pumpAndSettle();
  }

  for (final immersive in [false, true]) {
    testWidgets(
      'share is last in player menu and sends direct YouTube URL; immersive=$immersive',
      (tester) async {
        immersivePlayerEnabled.value = immersive;
        MethodCall? sent;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('dev.fluttercommunity.plus/share'),
              (call) async {
                sent = call;
                return 'dev.fluttercommunity.plus/share/unavailable';
              },
            );
        await mount(tester, const SongMenuButton(song: song, player: true));
        await open(tester, player: true);
        final entries = tester
            .widgetList<PopupMenuItem<String>>(
              find.byType(PopupMenuItem<String>),
            )
            .toList();
        expect(entries.last.value, 'share_song');
        await tester.ensureVisible(find.text('Condividi brano'));
        await tester.tap(find.text('Condividi brano'));
        await tester.pumpAndSettle();
        expect(sent?.method, 'share');
        expect(
          (sent?.arguments as Map)['text'],
          'https://www.youtube.com/watch?v=abcdefghijk',
        );
        expect(find.byType(SongMenuButton), findsOneWidget);
      },
    );
  }

  testWidgets('share omitted from list menus and local player', (tester) async {
    for (final widget in [
      const SongMenuButton(song: song),
      const SongMenuButton(
        song: {'ytid': 'local:42', 'title': 'Local'},
        player: true,
      ),
    ]) {
      await mount(tester, widget);
      await open(tester, player: widget.player);
      expect(find.text('Condividi brano'), findsNothing);
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();
    }
  });

  testWidgets(
    'SongBar first entry is album and explicit list removal remains available',
    (tester) async {
      await mount(tester, SongBar(song, false, onRemove: () {}));
      await open(tester);
      final entries = tester
          .widgetList<PopupMenuItem<String>>(find.byType(PopupMenuItem<String>))
          .toList();
      expect(entries.first.value, 'go_to_album');
      expect(entries.any((e) => e.value == 'play_next'), isFalse);
      expect(entries.any((e) => e.value == 'remove'), isTrue);
    },
  );
  testWidgets('bare local identity hides online-only list entries', (
    tester,
  ) async {
    await mount(
      tester,
      const SongMenuButton(song: {'ytid': 'local:42', 'artist': 'Local'}),
    );
    await open(tester);
    expect(find.text("Vai all'album"), findsNothing);
    expect(find.text("Vai all'artista"), findsNothing);
    final entries = tester.widgetList<PopupMenuItem<String>>(
      find.byType(PopupMenuItem<String>),
    );
    expect(
      entries.any(
        (e) => ['go_to_album', 'go_to_artist', 'offline'].contains(e.value),
      ),
      isFalse,
    );
  });
  testWidgets('generic video yields a nonblocking no-album SnackBar', (
    tester,
  ) async {
    await mount(
      tester,
      SongMenuButton(
        song: song,
        albumService: SongAlbumService(lookup: (_) async => {}),
      ),
    );
    await open(tester);
    await tester.tap(find.text("Vai all'album"));
    await tester.pumpAndSettle();
    expect(find.text('Album non disponibile per questo brano'), findsOneWidget);
    expect(find.byType(SnackBar), findsOneWidget);
  });
  testWidgets(
    'late album lookup cannot navigate or show errors after track changed',
    (tester) async {
      final pending = Completer<Map<String, dynamic>>();
      final current = ValueNotifier(true);
      await mount(
        tester,
        SongMenuButton(
          song: song,
          isCurrent: () => current.value,
          albumService: SongAlbumService(lookup: (_) => pending.future),
          albumLoader: (_) async => album,
        ),
      );
      await open(tester);
      await tester.tap(find.text("Vai all'album"));
      await tester.pump();
      current.value = false;
      pending.complete({
        'items': [
          {
            'playlistPanelVideoRenderer': {
              'videoId': song['ytid'],
              'navigationEndpoint': {
                'browseEndpoint': {'browseId': 'MPREb_album'},
              },
            },
          },
        ],
      });
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
      expect(tester.takeException(), isNull);
      current.dispose();
    },
  );

  for (final direct in [true, false]) {
    testWidgets(
      'player closes and shows album route (${direct ? 'metadata' : 'ytid lookup'})',
      (tester) async {
        var lookups = 0;
        final service = SongAlbumService(
          lookup: (id) async {
            lookups++;
            return {
              'items': [
                {
                  'playlistPanelVideoRenderer': {
                    'videoId': id,
                    'navigationEndpoint': {
                      'browseEndpoint': {'browseId': 'MPREb_album'},
                    },
                  },
                },
              ],
            };
          },
        );
        late GoRouter router;
        router = GoRouter(
          initialLocation: '/home',
          routes: [
            GoRoute(
              path: '/home',
              builder: (context, _) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => Scaffold(
                        body: Center(
                          child: SongMenuButton(
                            song: {
                              ...song,
                              if (direct) 'albumId': 'MPREb_album',
                            },
                            player: true,
                            albumService: service,
                            albumLoader: (_) async => album,
                          ),
                        ),
                      ),
                    ),
                  ),
                  child: const Text('Open player'),
                ),
              ),
            ),
            GoRoute(
              path: '/home/album/:albumId',
              builder: (_, state) => Scaffold(
                body: Text('Album shown: ${state.pathParameters['albumId']}'),
              ),
            ),
          ],
        );
        addTearDown(router.dispose);
        await tester.pumpWidget(
          MaterialApp.router(
            routerConfig: router,
            locale: const Locale('it'),
            localizationsDelegates: const [
              AppLocalizations.delegate,
              ...GlobalMaterialLocalizations.delegates,
            ],
            supportedLocales: AppLocalizations.supportedLocales,
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Open player'));
        await tester.pumpAndSettle();
        await open(tester, player: true);
        await tester.tap(find.text("Vai all'album"));
        await tester.pumpAndSettle();
        expect(find.text('Album shown: MPREb_album'), findsOneWidget);
        expect(find.byType(SongMenuButton), findsNothing);
        expect(lookups, direct ? 0 : 1);
      },
    );
  }
}
