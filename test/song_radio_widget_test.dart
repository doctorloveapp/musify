import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/localization/app_localizations.dart';
import 'package:musify/main.dart' as app;
import 'package:musify/screens/song_radio_page.dart';
import 'package:musify/services/io_service.dart';
import 'package:musify/services/data_manager.dart';
import 'package:musify/services/player_artwork_resolver.dart';
import 'package:musify/services/radio_artwork_service.dart';
import 'package:musify/services/local_audio_service.dart';
import 'package:musify/services/settings_manager.dart';
import 'package:musify/services/song_radio_service.dart';
import 'package:musify/services/catalog_radio_service.dart';
import 'package:musify/utilities/mediaitem.dart';
import 'package:musify/widgets/now_playing/player_glass.dart';
import 'package:musify/widgets/overflow_menu_button.dart';
import 'package:musify/widgets/song_bar.dart';

import 'helpers/radio_player.dart';
import 'song_radio_service_test.dart' show Catalog, track;

class _Handler extends RadioTestHandler {
  _Handler(super.player);
  int commits = 0;
  @override
  Future<List<Map>?> launchRadio(
    List<Map> songs, {
    GenreRadioSession? genre,
    RadioRequest? selection,
    bool Function()? isCurrent,
    void Function()? onGenreEnd,
  }) async {
    commits++;
    mediaItem.add(mapToMediaItem(songs.first));
    return songs;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late RadioTestPlayer player;
  late _Handler handler;
  late GoRouter router;
  final seed = track(0);
  setUpAll(() async {
    RadioArtworkService.instance = RadioArtworkService(load: (_) async => null);
    root = await Directory.systemTemp.createTemp('musify_radio_ui_');
    applicationDirPath = root.path;
    Hive.init(root.path);
    for (final name in [
      'user',
      'settings',
      'userNoBackup',
      'cache',
      'localLibrary',
    ])
      await Hive.openBox(name);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.ryanheise.audio_session'),
          (_) async => null,
        );
    await initializeLocalAudioService();
    player = RadioTestPlayer();
    handler = _Handler(player);
    app.audioHandler = handler;
    wrappedEnabled.value = false;
    // Prime the read-only artwork cache outside fake-async: missing cache
    // records otherwise schedule real Hive deletions inside widget frames.
    for (var i = 0; i < 20; i++) {
      final metadata = mapToMediaItem(track(i));
      await addOrUpdateData<Map>(
        'cache',
        PlayerArtworkResolver.keyFor(metadata),
        {
          'at': DateTime.now().millisecondsSinceEpoch,
          'url': 'https://is1-ssl.mzstatic.com/radio-fixture-$i.jpg',
        },
      );
      await PlayerArtworkResolver.instance.cachedArtwork(metadata);
    }
  });
  setUp(() {
    handler.commits = 0;
    offlineMode.value = false;
  });
  tearDown(() => router.dispose());
  tearDownAll(() async {
    await handler.stop();
    await player.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 350));
    await Hive.close();
    await root.delete(recursive: true);
  });

  Future<void> mount(
    WidgetTester tester, {
    bool fromPlayer = false,
    Map? song,
    Catalog? catalog,
    Widget? child,
    Brightness brightness = Brightness.dark,
  }) async {
    final service = SongRadioService(
      catalog ?? Catalog(onRelated: (_, __) async => [track(1), track(2)]),
    );
    final rootKey = GlobalKey<NavigatorState>();
    Widget menu() => SongMenuButton(
      song: song ?? seed,
      player: fromPlayer,
      radioService: service,
    );
    router = GoRouter(
      navigatorKey: rootKey,
      initialLocation: '/home',
      routes: [
        ShellRoute(
          builder: (context, state, child) => Scaffold(
            body: child,
            bottomNavigationBar: const SizedBox(
              height: 50,
              child: Text('Mini-player host'),
            ),
          ),
          routes: [
            GoRoute(
              path: '/home',
              builder: (context, state) => Scaffold(
                body:
                    child ??
                    Center(
                      child: fromPlayer
                          ? TextButton(
                              onPressed: () =>
                                  Navigator.of(
                                    context,
                                    rootNavigator: true,
                                  ).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) => Scaffold(
                                        key: const ValueKey('full-player'),
                                        body: Center(child: menu()),
                                      ),
                                    ),
                                  ),
                              child: const Text('Open player'),
                            )
                          : menu(),
                    ),
              ),
              routes: [
                GoRoute(
                  path: 'songRadio/:id',
                  builder: (context, state) =>
                      SongRadioPage(session: state.extra as SongRadioSession),
                ),
              ],
            ),
          ],
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp.router(
        routerConfig: router,
        locale: const Locale('it'),
        theme: ThemeData(brightness: brightness),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
      ),
    );
    await tester.pumpAndSettle();
    if (fromPlayer && child == null) {
      await tester.tap(find.text('Open player'));
      await tester.pumpAndSettle();
    }
  }

  Future<void> open(WidgetTester tester, {bool player = false}) async {
    await tester.tap(
      player
          ? find.byType(PlayerGlassButton)
          : find.byType(OverflowMenuButton<String>),
    );
    await tester.pumpAndSettle();
  }

  for (final fromPlayer in [false, true]) {
    testWidgets(
      'radio follows album/artist in shared menu player=$fromPlayer',
      (tester) async {
        await mount(tester, fromPlayer: fromPlayer);
        await open(tester, player: fromPlayer);
        final values = tester
            .widgetList<PopupMenuItem<String>>(
              find.byType(PopupMenuItem<String>),
            )
            .map((w) => w.value)
            .toList();
        expect(values.take(3), [
          'go_to_album',
          'go_to_artist',
          'start_song_radio',
        ]);
        await tester.tap(find.text('Avvia radio dal brano'));
        await tester.pumpAndSettle();
        expect(handler.commits, 1);
        if (fromPlayer) {
          expect(find.byKey(const ValueKey('full-player')), findsOneWidget);
          expect(
            find.byType(SongRadioPage),
            findsNothing,
          ); // covered, not minimized
          rootPop() => Navigator.of(
            tester.element(find.byKey(const ValueKey('full-player'))),
          ).pop();
          rootPop();
          await tester.pumpAndSettle();
        }
        expect(find.byType(SongRadioPage), findsOneWidget);
        expect(find.text('Radio di Song 0'), findsOneWidget);
        expect(find.text('Mini-player host'), findsOneWidget);
        expect(find.byKey(const ValueKey('song-radio-loading')), findsNothing);
      },
    );
  }
  testWidgets('without artist action radio immediately follows album', (
    tester,
  ) async {
    await mount(tester, song: {...seed, 'artist': ''});
    await open(tester);
    final values = tester
        .widgetList<PopupMenuItem<String>>(find.byType(PopupMenuItem<String>))
        .map((w) => w.value)
        .toList();
    expect(values.take(2), ['go_to_album', 'start_song_radio']);
  });
  for (final song in [
    <String, dynamic>{'ytid': 'local:42'},
    {...seed, 'isLive': true},
  ]) {
    testWidgets('radio hidden for ${song['ytid']} live=${song['isLive']}', (
      tester,
    ) async {
      await mount(tester, song: song);
      await open(tester);
      expect(find.text('Avvia radio dal brano'), findsNothing);
    });
  }
  testWidgets(
    'offline shows notice, makes no request and never commits queue',
    (tester) async {
      final catalog = Catalog();
      await mount(tester, catalog: catalog);
      offlineMode.value = true;
      await open(tester);
      await tester.tap(find.text('Avvia radio dal brano'));
      await tester.pumpAndSettle();
      expect(catalog.calls, isEmpty);
      expect(handler.commits, 0);
      expect(
        find.text('Connettiti a Internet per avviare la radio dal brano.'),
        findsOneWidget,
      );
    },
  );
  testWidgets('spinner Cancel never commits; late completion cannot navigate', (
    tester,
  ) async {
    final pending = Completer<List<Map>>();
    await mount(tester, catalog: Catalog(onRelated: (_, __) => pending.future));
    await open(tester);
    await tester.tap(find.text('Avvia radio dal brano'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('song-radio-loading')), findsOneWidget);
    expect(handler.commits, 0);
    await tester.tap(find.text('Annulla'));
    await tester.pumpAndSettle();
    pending.complete([track(1)]);
    await tester.pumpAndSettle();
    expect(handler.commits, 0);
    expect(find.byType(SongRadioPage), findsNothing);
    expect(
      find.text('Radio annullata. La riproduzione non è stata modificata.'),
      findsOneWidget,
    );
  });
  testWidgets(
    'empty/error provider closes spinner with non-destructive notice',
    (tester) async {
      await mount(
        tester,
        catalog: Catalog(
          onRelated: (_, __) async => throw StateError('unavailable'),
        ),
      );
      await open(tester);
      await tester.tap(find.text('Avvia radio dal brano'));
      await tester.pumpAndSettle();
      expect(handler.commits, 0);
      expect(find.byKey(const ValueKey('song-radio-loading')), findsNothing);
      expect(
        find.text('Radio non disponibile al momento per questo brano.'),
        findsOneWidget,
      );
    },
  );
  for (final brightness in Brightness.values) {
    testWidgets(
      'rectangular mosaic, readable gradient, stable covers and active song $brightness',
      (tester) async {
        tester.view.physicalSize = const Size(432, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final session = SongRadioSession([
          for (var i = 0; i < 15; i++) track(i),
        ]);
        handler.mediaItem.add(mapToMediaItem(track(1)));
        await mount(
          tester,
          brightness: brightness,
          child: SongRadioPage(session: session),
        );
        final mosaic = find.byType(RadioArtworkMosaic);
        expect(
          tester
              .widgetList<SongBar>(find.byType(SongBar))
              .every((row) => row.useResolvedArtwork),
          true,
        );
        final size = tester.getSize(mosaic);
        expect(size.width, greaterThan(size.height));
        final initial = tester.widget<RadioArtworkMosaic>(mosaic).songs;
        expect(initial.map(radioArtworkIdentity).toSet(), hasLength(4));
        final gradient =
            tester
                    .widget<DecoratedBox>(
                      find.byKey(const ValueKey('radio-title-gradient')),
                    )
                    .decoration
                as BoxDecoration;
        final linear = gradient.gradient as LinearGradient;
        // White over even a white image with E6 black has contrast > 4.5:1.
        final alpha = linear.colors[1].a;
        final backdrop = Color.alphaBlend(
          Colors.black.withValues(alpha: alpha),
          Colors.white,
        );
        expect(
          (1.05) / (backdrop.computeLuminance() + 0.05),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          tester
              .widgetList<SongBar>(find.byType(SongBar))
              .where((w) => w.isActive)
              .single
              .song['ytid'],
          track(1)['ytid'],
        );
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -180));
        await tester.pumpAndSettle();
        expect(session.artwork, same(initial));
        expect(tester.takeException(), isNull);
      },
    );
  }
}
