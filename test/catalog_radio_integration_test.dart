import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/localization/app_localizations.dart';
import 'package:musify/main.dart' as app;
import 'package:musify/screens/home_page.dart';
import 'package:musify/screens/catalog_radio_page.dart';
import 'package:musify/screens/song_radio_page.dart';
import 'package:musify/services/radio_artwork_service.dart';
import 'package:musify/services/catalog_radio_action.dart';
import 'package:musify/services/catalog_radio_service.dart';
import 'package:musify/services/common_services.dart';
import 'package:musify/services/io_service.dart';
import 'package:musify/services/local_audio_service.dart';
import 'package:musify/services/settings_manager.dart';
import 'package:musify/services/song_radio_service.dart';
import 'package:musify/services/youtube_catalog_radio.dart';
import 'package:musify/widgets/catalog_radio_widgets.dart';
import 'package:musify/widgets/overflow_menu_button.dart';
import 'package:musify/widgets/song_bar.dart';
import 'package:musify/widgets/mini_player_bottom_space.dart';

import 'helpers/catalog_radio_fake.dart';
import 'helpers/radio_player.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late RadioTestPlayer player;
  late RadioTestHandler handler;
  var autoplay = 0;
  setUpAll(() async {
    RadioArtworkService.instance = RadioArtworkService(load: (_) async => null);
    root = await Directory.systemTemp.createTemp('musify_catalog_radio_');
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
  });
  setUp(() {
    autoplay = 0;
    offlineMode.value = true;
    wrappedEnabled.value = false;
    playNextSongAutomatically.value = false;
    repeatNotifier.value = AudioServiceRepeatMode.none;
    // Transport is simulated; mark fixture IDs offline so the real preloader
    // has nothing to resolve even when exercising online radio admission.
    userOfflineSongs.value = [
      for (var i = 0; i < 2200; i++)
        {...catalogSong(i), 'audioPath': 'fixture'},
    ];
    player = RadioTestPlayer();
    handler = RadioTestHandler(
      player,
      autoplayLoader: (_) async {
        autoplay++;
      },
    );
    app.audioHandler = handler;
  });
  tearDown(() async {
    offlineMode.value = true;
    await handler.stop();
    await player.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 350));
  });
  tearDownAll(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });

  test('genre refills before exhaustion, stays in genre and never invokes generic autoplay', () async {
    final p = FakeCatalogRadio();
    p.pools[RadioGenre.rock] = p.pools[RadioGenre.rock]!.take(12).toList();
    final initial = p.pools[RadioGenre.rock]!
        .take(10)
        .map((t) => t.song)
        .toList();
    final session = GenreRadioSession(
      genre: RadioGenre.rock,
      provider: p,
      initial: initial,
    );
    var ended = 0;
    offlineMode.value = false;
    playNextSongAutomatically.value = true;
    expect(
      await handler.startCatalogRadio(
        initial,
        genre: session,
        onGenreEnd: () => ended++,
      ),
      true,
    );
    await handler.skipToQueueItem(1);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(handler.queue.value.length, 12);
    expect(autoplay, 0);
    await handler.skipToQueueItem(11);
    await handler.skipToNext();
    await handler.skipToNext();
    expect(ended, 1);
    expect(autoplay, 0);
    expect(handler.queue.value.length, 12);
  });
  test('late Rock refill cannot alter a Jazz queue', () async {
    final p = FakeCatalogRadio();
    final old = Completer<List<GenreTrack>>();
    p.pending[RadioGenre.rock] = old;
    List<Map> first(RadioGenre g) =>
        p.pools[g]!.take(10).map((t) => t.song).toList();
    offlineMode.value = false;
    final rock = GenreRadioSession(
      genre: RadioGenre.rock,
      provider: p,
      initial: first(RadioGenre.rock),
    );
    await handler.startCatalogRadio(first(RadioGenre.rock), genre: rock);
    await handler.skipToQueueItem(9);
    final oldSkip = handler.skipToNext();
    final jazz = GenreRadioSession(
      genre: RadioGenre.jazz,
      provider: p,
      initial: first(RadioGenre.jazz),
    );
    await handler.startCatalogRadio(first(RadioGenre.jazz), genre: jazz);
    old.complete(p.pools[RadioGenre.rock]);
    await oldSkip;
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(rock.cancelled, true);
    expect(handler.currentQueueIndex, 0);
    expect(handler.queue.value.every((m) => m.title.startsWith('jazz')), true);
  });
  test(
    'unknown namesake without a catalog/video ID is rejected without guessing',
    () async {
      var profiles = 0;
      final provider = YouTubeCatalogRadio(
        profile: (id) async {
          profiles++;
          return catalogArtist();
        },
        artists: (_) async => [],
        artistPage: (_) async => null,
      );
      expect(
        await provider.artistForSong({
          'ytid': 'abcdefghijk',
          'artist': 'Artist A',
          'title': 'Shared title',
        }, RadioRequest()),
        isNull,
      );
      expect(profiles, 0);
      final wrong = YouTubeCatalogRadio(
        profile: (id) async => {...catalogArtist(), 'title': 'Other artist'},
        artists: (_) async => [],
        artistPage: (_) async => null,
      );
      expect(await wrong.artistForSong(catalogSong(1), RadioRequest()), isNull);
    },
  );

  Future<void> mount(
    WidgetTester tester,
    Widget Function(BuildContext) body, {
    bool settle = true,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('it'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: Builder(builder: body)),
      ),
    );
    if (settle)
      await tester.pumpAndSettle();
    else
      await tester.pump();
  }

  testWidgets(
    'menu and visible artist button call the same artist generator; menu position follows song radio',
    (tester) async {
      offlineMode.value = false;
      final p = FakeCatalogRadio();
      final commits = <List<Map>>[];
      Future<bool> commit(
        List<Map> songs,
        GenreRadioSession? session,
        VoidCallback end,
      ) async {
        commits.add(songs);
        return true;
      }

      await mount(
        tester,
        (context) => Column(
          children: [
            ArtistRadioButton(
              profile: catalogArtist(),
              onStart: (c, profile) => startArtistRadio(
                c,
                profile: profile,
                provider: p,
                commit: commit,
              ),
            ),
            SongMenuButton(
              song: catalogSong(999),
              onArtistRadio: (c, song) =>
                  startArtistRadio(c, song: song, provider: p, commit: commit),
            ),
          ],
        ),
      );
      await tester.tap(find.byKey(const ValueKey('artist-radio-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(OverflowMenuButton<String>));
      await tester.pumpAndSettle();
      final values = tester
          .widgetList<PopupMenuItem<String>>(find.byType(PopupMenuItem<String>))
          .map((e) => e.value)
          .toList();
      expect(
        values.indexOf('start_artist_radio'),
        values.indexOf('start_song_radio') + 1,
      );
      await tester.tap(find.text('Avvia radio da artista').last);
      await tester.pumpAndSettle();
      expect(commits.length, 2);
      expect(p.artistLookups, 1);
      expect(
        commits[0].map((s) => s['ytid']),
        commits[1].map((s) => s['ytid']),
      );
      expect(commits.first.first['ytid'], catalogSong(0)['ytid']);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 4));
    },
  );
  testWidgets(
    'rapid Rock to Jazz, offline and provider errors preserve existing listening until a valid commit',
    (tester) async {
      offlineMode.value = false;
      final p = FakeCatalogRadio();
      final old = Completer<List<GenreTrack>>();
      p.pending[RadioGenre.rock] = old;
      final committed = <GenreRadioSession?>[];
      Future<bool> commit(
        List<Map> songs,
        GenreRadioSession? session,
        VoidCallback end,
      ) async {
        committed.add(session);
        return true;
      }

      await mount(
        tester,
        (context) => SingleChildScrollView(
          child: Column(
            children: [
              for (final g in [
                RadioGenre.rock,
                RadioGenre.hardRock,
                RadioGenre.jazz,
              ])
                TextButton(
                  onPressed: () =>
                      startGenreRadio(context, g, provider: p, commit: commit),
                  child: Text(g.label),
                ),
            ],
          ),
        ),
      );
      await tester.tap(find.text('Rock'));
      await tester.pump();
      expect(committed, isEmpty);
      await tester.tap(find.text('Jazz'));
      await tester.pumpAndSettle();
      old.complete(p.pools[RadioGenre.rock]);
      await tester.pumpAndSettle();
      expect(committed.length, 1);
      expect(committed.single!.genre, RadioGenre.jazz);
      offlineMode.value = true;
      final calls = p.genreLookups;
      await tester.tap(find.text('Hard Rock'));
      await tester.pumpAndSettle();
      expect(p.genreLookups, calls);
      expect(committed.length, 1);
      offlineMode.value = false;
      p.fail = true;
      await tester.tap(find.text('Hard Rock'));
      await tester.pumpAndSettle();
      expect(committed.length, 1);
      expect(player.loads, 0);
      expect(player.seeks, 0);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 4));
    },
  );
  testWidgets(
    'genre section only exposes verified sources as direct Glass play commands',
    (tester) async {
      offlineMode.value = false;
      final started = <RadioGenre>[];
      await mount(
        tester,
        (context) => SingleChildScrollView(
          child: GenreRadioSection(
            provider: FakeCatalogRadio(),
            onStart: (c, g) async {
              started.add(g);
            },
          ),
        ),
      );
      for (final genre in RadioGenre.values)
        expect(
          find.byKey(ValueKey('genre-radio-${genre.name}')),
          findsOneWidget,
        );
      expect(find.text('Mainstream'), findsOneWidget);
      expect(find.text('Ritmo'), findsOneWidget);
      expect(find.text('Atmosfera'), findsOneWidget);
      expect(RadioGenre.values.map(genreRadioColor).toSet(), hasLength(19));
      await tester.tap(find.byKey(const ValueKey('genre-radio-hardRock')));
      await tester.pumpAndSettle();
      expect(started, [RadioGenre.hardRock]);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 4));
    },
  );

  for (final fromPlayer in [false, true]) {
    for (final genre in [false, true]) {
      testWidgets(
        'catalog radio page opens with stable mosaic, title and rows; genre=$genre player=$fromPlayer',
        (tester) async {
          offlineMode.value = false;
          final p = FakeCatalogRadio();
          final rootKey = GlobalKey<NavigatorState>();
          Future<bool> commit(
            List<Map> songs,
            GenreRadioSession? session,
            VoidCallback end,
          ) async => true;
          Widget start(BuildContext context) => TextButton(
            onPressed: () => genre
                ? startGenreRadio(
                    context,
                    RadioGenre.jazz,
                    provider: p,
                    commit: commit,
                  )
                : startArtistRadio(
                    context,
                    song: catalogSong(999),
                    provider: p,
                    commit: commit,
                  ),
            child: const Text('Start catalog radio'),
          );
          final router = GoRouter(
            navigatorKey: rootKey,
            initialLocation: '/home',
            routes: [
              ShellRoute(
                builder: (_, __, child) => Scaffold(body: child),
                routes: [
                  GoRoute(
                    path: '/home',
                    builder: (context, state) => Scaffold(
                      body: fromPlayer
                          ? TextButton(
                              onPressed: () =>
                                  Navigator.of(
                                    context,
                                    rootNavigator: true,
                                  ).push(
                                    MaterialPageRoute<void>(
                                      builder: (context) => Scaffold(
                                        key: const ValueKey(
                                          'catalog-full-player',
                                        ),
                                        body: start(context),
                                      ),
                                    ),
                                  ),
                              child: const Text('Open catalog player'),
                            )
                          : start(context),
                    ),
                    routes: [
                      GoRoute(
                        path: 'songRadio/:id',
                        builder: (_, state) => CatalogRadioPage(
                          view: state.extra as CatalogRadioView,
                        ),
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
              localizationsDelegates: const [
                AppLocalizations.delegate,
                ...GlobalMaterialLocalizations.delegates,
              ],
              supportedLocales: AppLocalizations.supportedLocales,
            ),
          );
          await tester.pumpAndSettle();
          if (fromPlayer) {
            await tester.tap(find.text('Open catalog player'));
            await tester.pumpAndSettle();
          }
          await tester.tap(find.text('Start catalog radio'));
          await tester.pumpAndSettle();
          if (fromPlayer) {
            expect(
              find.byKey(const ValueKey('catalog-full-player')),
              findsOneWidget,
            );
            rootKey.currentState!.pop();
            await tester.pumpAndSettle();
          }
          expect(find.byType(CatalogRadioPage), findsOneWidget);
          expect(find.byType(RadioArtworkMosaic), findsOneWidget);
          expect(
            find.text(genre ? 'Radio Jazz' : 'Radio di Artist A'),
            findsOneWidget,
          );
          expect(find.byType(SongBar), findsWidgets);
          expect(
            tester
                .widgetList<SongBar>(find.byType(SongBar))
                .every((row) => row.useResolvedArtwork),
            true,
          );
          final header = tester.widget<SongRadioHeader>(
            find.byType(SongRadioHeader),
          );
          final samePresentation = header.session;
          if (genre) {
            final view = tester
                .widget<CatalogRadioPage>(find.byType(CatalogRadioPage))
                .view;
            view.genre!.remember([
              catalogSong(2001, title: 'Added refill row'),
            ]);
            await tester.pumpAndSettle();
            expect(
              tester
                  .widgetList<SongBar>(find.byType(SongBar))
                  .every((row) => row.useResolvedArtwork),
              true,
            );
            expect(
              tester
                  .widget<SongRadioHeader>(find.byType(SongRadioHeader))
                  .session,
              same(samePresentation),
            );
          }
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 4));
          router.dispose();
        },
      );
    }
  }

  testWidgets(
    'genre page preserves active audio and selects by identity after queue reorder',
    (tester) async {
      final p = FakeCatalogRadio();
      final songs = p.pools[RadioGenre.rock]!
          .take(20)
          .map((t) => t.song)
          .toList();
      final session = GenreRadioSession(
        genre: RadioGenre.rock,
        provider: p,
        initial: songs,
      );
      await tester.runAsync(() async {
        offlineMode.value = false;
        await handler.startSongRadio([
          catalogSong(900),
          songs.first,
          catalogSong(901),
        ], startIndex: 1);
        final loads = player.loads;
        await handler.startCatalogRadio(songs, genre: session);
        expect(player.loads, loads);
        await handler.reorderQueue(1, 2);
      });
      expect(handler.currentQueueIndex, 0);
      final view = CatalogRadioView(
        title: 'Radio Rock',
        songs: songs,
        genre: session,
      );
      await mount(tester, (_) => CatalogRadioPage(view: view));
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
      await tester.pumpAndSettle();
      final row = tester
          .widgetList<SongBar>(find.byType(SongBar))
          .firstWhere((w) => w.song['ytid'] == songs[1]['ytid']);
      await tester.runAsync(() async {
        row.onPlay!();
        await Future<void>.delayed(const Duration(milliseconds: 30));
      });
      await tester.pumpAndSettle();
      expect(handler.currentQueueIndex, 2);
      expect(handler.mediaItem.value!.extras!['ytid'], songs[1]['ytid']);
      expect(handler.isGenreRadioSession(session), true);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 4));
    },
  );

  testWidgets('Home only appends genre radio after every existing section', (
    tester,
  ) async {
    offlineMode.value = true;
    await mount(
      tester,
      (_) => HomePage(
        suggestedPlaylistsLoader: () async => [],
        recommendedSongsLoader: () async => [],
      ),
      settle: false,
    );
    final columns = tester.widgetList<Column>(find.byType(Column));
    final children = columns
        .firstWhere((c) => c.children.any((w) => w is GenreRadioSection))
        .children;
    final keys = children.map((w) => w.key).toList();
    expect(
      keys.indexOf(const ValueKey('home_time_machine')),
      lessThan(keys.indexOf(const ValueKey('home_new_discoveries'))),
    );
    expect(
      keys.indexOf(const ValueKey('home_new_discoveries')),
      lessThan(keys.indexOf(const ValueKey('home_recommended'))),
    );
    final genreIndex = children.indexWhere((w) => w is GenreRadioSection);
    expect(genreIndex, children.length - 2);
    expect(children.last, isA<MiniPlayerBottomSpace>());
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets(
    'actual Home warms a bounded recommendation list without nested scrolling or playback',
    (tester) async {
      final fixture = [
        for (var i = 0; i < 16; i++)
          {
            'ytid': 'local:home-$i',
            'title': 'Recommendation $i',
            'artist': 'Artist',
            'lowResImage': '${root.path}/missing.png',
          },
      ];
      await mount(
        tester,
        (_) => HomePage(
          suggestedPlaylistsLoader: () async => [],
          recommendedSongsLoader: () async => fixture,
        ),
        settle: false,
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 110));
      final section = find.byKey(const ValueKey('home_recommended'));
      final rows = tester
          .widgetList<SongBar>(
            find.descendant(of: section, matching: find.byType(SongBar)),
          )
          .toList();
      expect(rows.length, 16);
      expect(rows.take(15).every((row) => row.preloadArtwork), isTrue);
      expect(rows.last.preloadArtwork, isFalse);
      final list = tester.widget<ListView>(
        find.descendant(of: section, matching: find.byType(ListView)),
      );
      expect(list.primary, isFalse);
      expect(list.physics, isA<NeverScrollableScrollPhysics>());
      expect(player.loads, 0);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 4));
    },
  );
}
