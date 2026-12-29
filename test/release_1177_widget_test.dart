import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/localization/app_localizations.dart';
import 'package:musify/main.dart' as app;
import 'package:musify/screens/home_page.dart';
import 'package:musify/screens/playlist_page.dart';
import 'package:musify/screens/user_songs_page.dart';
import 'package:musify/services/common_services.dart';
import 'package:musify/services/data_manager.dart';
import 'package:musify/services/io_service.dart';
import 'package:musify/services/local_audio_service.dart';
import 'package:musify/services/new_discoveries_library.dart';
import 'package:musify/services/new_discoveries_service.dart';
import 'package:musify/services/playlists_manager.dart';
import 'package:musify/services/settings_manager.dart';
import 'package:musify/utilities/collection_duration.dart';
import 'package:musify/widgets/new_discoveries_section.dart';
import 'package:musify/widgets/playlist_page/playlist_header.dart';
import 'package:musify/widgets/song_bar.dart';

import 'helpers/radio_player.dart';
import 'new_discoveries_test.dart'
    show FakeDiscoveriesCatalog, freshSong, discoveryNow;

class _DiscoveriesTestHandler extends RadioTestHandler {
  _DiscoveriesTestHandler(super.player);
  Future<void> lastPlay = Future<void>.value();
  Map? playedPlaylist;
  int? playedIndex;
  @override
  Future<void> playPlaylistSong({Map? playlist, required int songIndex}) {
    playedPlaylist = playlist;
    playedIndex = songIndex;
    return lastPlay = super.playPlaylistSong(
      playlist: playlist,
      songIndex: songIndex,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late RadioTestPlayer player;
  late _DiscoveriesTestHandler handler;
  final song = {
    'ytid': 'abcdefghijk',
    'title': 'Example',
    'artist': 'Artist',
    'duration': 120,
  };
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('musify_1177_');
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
    handler = _DiscoveriesTestHandler(player);
    app.audioHandler = handler;
  });
  setUp(() {
    offlineMode.value = true;
    wrappedEnabled.value = false;
    userLikedSongsList.value = [];
    userCustomPlaylists.value = [];
    userPlaylistFolders.value = [];
    userLikedPlaylists.value = [];
    userPlaylists.value = [];
    userRecentlyPlayed.value = [];
    onlinePlaylists.value = [];
  });
  tearDownAll(() async {
    await handler.stop();
    await player.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 350));
    await Hive.close();
    await root.delete(recursive: true);
  });
  Widget shell(
    Widget child, {
    double scale = 1,
    Brightness brightness = Brightness.dark,
  }) => MaterialApp(
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: Colors.purple,
        brightness: brightness,
      ),
    ),
    locale: const Locale('it'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: const [
      AppLocalizations.delegate,
      ...GlobalMaterialLocalizations.delegates,
    ],
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: TextScaler.linear(scale)),
      child: child!,
    ),
    home: child,
  );

  test('duration sums remote, downloaded and local metadata; ignores unknown/invalid', () {
    expect(
      collectionDuration([
        {'duration': 90},
        {'audioPath': 'song.m4a', 'duration': '2:30'},
        {'ytid': 'local:42', 'duration': const Duration(minutes: 3)},
        {'duration': null},
        {'duration': 'unknown'},
        {'duration': -20},
        {'duration': double.nan},
      ]),
      const Duration(minutes: 7),
    );
  });
  for (final total in [
    const Duration(seconds: 1),
    const Duration(seconds: 59),
    const Duration(minutes: 42, seconds: 59),
    const Duration(hours: 18, minutes: 25, seconds: 59),
  ]) {
    testWidgets('duration format has no seconds for $total', (tester) async {
      await tester.pumpWidget(
        shell(
          Scaffold(
            body: PlaylistHeader(
              title: 'Test',
              songsLength: 1,
              totalDuration: total,
            ),
          ),
        ),
      );
      final expected = total.inMinutes == 0
          ? '<1 min'
          : total.inHours == 0
          ? '42 min'
          : '18h 25m';
      expect(find.text(expected), findsOneWidget);
    });
  }
  testWidgets(
    'empty or zero-known total hides badge; partial positive total is shown',
    (tester) async {
      for (final (count, total, shown) in [
        (0, const Duration(minutes: 3), false),
        (2, Duration.zero, false),
        (2, const Duration(minutes: 3), true),
      ]) {
        await tester.pumpWidget(
          shell(
            Scaffold(
              body: PlaylistHeader(
                title: 'Test',
                songsLength: count,
                totalDuration: total,
              ),
            ),
          ),
        );
        expect(
          find.byKey(const ValueKey('collection_duration')),
          shown ? findsOneWidget : findsNothing,
        );
      }
    },
  );
  for (final scenario in [(600.0, 1.0), (300.0, 1.0), (300.0, 2.0)]) {
    testWidgets(
      'badge fits ${scenario.$1}, font ${scenario.$2}, with centered wrap',
      (tester) async {
        tester.view.physicalSize = Size(scenario.$1, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          shell(
            Scaffold(
              body: PlaylistHeader(
                title: 'Test',
                songsLength: 431,
                isAlbum: false,
                totalDuration: const Duration(hours: 18, minutes: 25),
              ),
            ),
            scale: scenario.$2,
          ),
        );
        final duration = tester.getRect(
          find.byKey(const ValueKey('collection_duration')),
        );
        final count = tester.getRect(find.text('431 Brani'));
        if (scenario.$1 == 600) {
          expect(duration.center.dy, count.center.dy);
          expect(duration.left, greaterThan(count.right));
        } else {
          expect(duration.top, greaterThan(count.bottom));
          expect(duration.center.dx, closeTo(scenario.$1 / 2, 1));
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'personal playlist duration updates immediately after add/remove',
    (tester) async {
      Map playlist(List tracks) => {
        'ytid': 'custom-test',
        'title': 'Test',
        'source': 'user-created',
        'list': tracks,
      };
      userCustomPlaylists.value = [
        playlist([song]),
      ];
      await tester.pumpWidget(
        shell(PlaylistPage(playlistData: userCustomPlaylists.value.first)),
      );
      await tester.pump();
      expect(find.text('2 min'), findsOneWidget);
      userCustomPlaylists.value = [
        playlist([
          song,
          {
            'ytid': 'local:42',
            'title': 'Local',
            'artist': 'Artist',
            'duration': 180,
          },
        ]),
      ];
      await tester.pump();
      expect(find.text('5 min'), findsOneWidget);
      userCustomPlaylists.value = [
        playlist([song]),
      ];
      await tester.pump();
      expect(find.text('2 min'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    },
  );
  testWidgets(
    'online playlist and favorites show duration, favorites react to changes',
    (tester) async {
      await tester.pumpWidget(
        shell(
          PlaylistPage(
            playlistData: {
              'ytid': 'PLtest',
              'title': 'Online',
              'source': 'youtube',
              'list': [
                song,
                {'duration': null},
              ],
            },
          ),
        ),
      );
      await tester.pump();
      expect(find.text('2 min'), findsOneWidget);
      userLikedSongsList.value = [song];
      await tester.pumpWidget(shell(const UserSongsPage(page: 'liked')));
      await tester.pump();
      expect(find.text('2 min'), findsOneWidget);
      userLikedSongsList.value = [
        song,
        {...song, 'ytid': 'bcdefghijkl', 'duration': 180},
      ];
      await tester.pump();
      expect(find.text('5 min'), findsOneWidget);
      userLikedSongsList.value = [];
      await tester.pump();
      expect(find.byKey(const ValueKey('collection_duration')), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    },
  );
  test('ownership adapter covers root/folder/liked/offline-like lists and unknown online IDs', () async {
    userLikedSongsList.value = [freshSong(1)];
    userCustomPlaylists.value = [
      {
        'ytid': 'custom1',
        'source': 'user-created',
        'list': [freshSong(2)],
      },
    ];
    userPlaylistFolders.value = [
      {
        'playlists': [
          {
            'ytid': 'custom2',
            'source': 'user-created',
            'list': [freshSong(3)],
          },
        ],
      },
    ];
    userLikedPlaylists.value = [
      {
        'ytid': 'PLknown',
        'list': [freshSong(4)],
      },
    ];
    final adapter = DiscoveryLibraryAdapter(
      loadMembership: (id, _) async => id == 'PLknown'
          ? [freshSong(4)]
          : throw StateError('fixture missing'),
    );
    expect(adapter.known().complete, false);
    offlineMode.value = false;
    final library = await adapter.resolve(
      DiscoveryRequest(const Duration(seconds: 1)),
    );
    offlineMode.value = true;
    expect(library.complete, true);
    for (var i = 1; i <= 4; i++) expect(library.owns(freshSong(i)), true);
    userPlaylists.value = ['PLunknown'];
    expect(adapter.known().complete, false);
    // Offline must never fetch missing membership.
    expect(
      (await adapter.resolve(DiscoveryRequest(const Duration(seconds: 1))))
          .complete,
      false,
    );
  });

  test(
    'a cache update invalidates an already resolved remote membership',
    () async {
      offlineMode.value = false;
      const id = 'PLfixtureNovita';
      userPlaylists.value = [id];
      var remote = [freshSong(1)];
      var loads = 0;
      final adapter = DiscoveryLibraryAdapter(
        loadMembership: (_, _) async {
          loads++;
          return List.of(remote);
        },
      );
      Future<DiscoveryLibrary> resolve() =>
          adapter.resolve(DiscoveryRequest(const Duration(seconds: 2)));
      final initial = await resolve();
      expect(initial.complete, isTrue);
      expect(initial.owns(freshSong(2)), isFalse);
      expect((await resolve()).complete, isTrue);
      expect(loads, 1);
      remote = [freshSong(1), freshSong(2)];
      await addOrUpdateData('cache', 'playlistSongs$id', remote);
      expect(adapter.known().complete, isFalse);
      expect(adapter.known().owns(freshSong(2)), isTrue);
      expect((await resolve()).owns(freshSong(2)), isTrue);
      expect(adapter.known().complete, isTrue);
      expect(loads, 2);
    },
  );

  testWidgets(
    'actual Home orders Time Machine, Novità, Recommended and never awaits discovery',
    (tester) async {
      final offline = ValueNotifier(false);
      final pending = Completer<List<Map>>();
      final controller = NewDiscoveriesController(
        offline: offline,
        changes: [],
        knownLibrary: () => DiscoveryLibrary([]),
        resolveLibrary: (_) async => DiscoveryLibrary([]),
        taste: () => [freshSong(99)],
        catalog: FakeDiscoveriesCatalog((_) => pending.future),
        budget: const Duration(milliseconds: 50),
        now: () => discoveryNow,
      );
      await tester.pumpWidget(
        shell(
          HomePage(
            suggestedPlaylistsLoader: () async => [],
            recommendedSongsLoader: () async => [],
            discoveriesController: controller,
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Musify'), findsOneWidget);
      expect(find.text('Novità'), findsOneWidget);
      expect(find.byKey(const ValueKey('new_discoveries_play')), findsNothing);
      final homeColumn = find
          .ancestor(
            of: find.byKey(const ValueKey('home_time_machine')),
            matching: find.byType(Column),
          )
          .first;
      final children = tester.widget<Column>(homeColumn).children;
      final ordered = children
          .map((w) => w.key)
          .whereType<ValueKey<String>>()
          .map((key) => key.value)
          .toList();
      expect(ordered, [
        'home_time_machine',
        'home_new_discoveries',
        'home_recommended',
      ]);
      expect(find.byType(Dialog), findsNothing);
      controller.dispose();
      pending.complete([]);
      await tester.pumpWidget(const SizedBox());
      offline.dispose();
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'cached discoveries reuse standard SongBar and react when liked',
    (tester) async {
      final offline = ValueNotifier(false), owned = ValueNotifier<List>([]);
      final controller = NewDiscoveriesController(
        offline: offline,
        changes: [owned],
        knownLibrary: () => DiscoveryLibrary(owned.value),
        resolveLibrary: (_) async => DiscoveryLibrary(owned.value),
        taste: () => [freshSong(99)],
        now: () => discoveryNow,
        catalog: FakeDiscoveriesCatalog((_) async => []),
        readCache: () async => {
          'at': discoveryNow.toIso8601String(),
          'songs': [freshSong(1)],
        },
      );
      await controller.refresh();
      await tester.pumpWidget(
        shell(Scaffold(body: NewDiscoveriesSection(controller: controller))),
      );
      expect(find.byType(SongBar), findsOneWidget);
      expect(find.text('New song 1'), findsOneWidget);
      owned.value = [freshSong(2, title: 'New song 1 (Live)')];
      await tester.pump();
      expect(find.byType(SongBar), findsNothing);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
      offline.dispose();
      owned.dispose();
      await tester.pump(const Duration(seconds: 1));
    },
  );
  testWidgets(
    'Novità Play uses the displayed order, starts first, queues through last',
    (tester) async {
      final offline = ValueNotifier(false), owned = ValueNotifier<List>([]);
      final controller = NewDiscoveriesController(
        offline: offline,
        changes: [owned],
        knownLibrary: () => DiscoveryLibrary(owned.value),
        resolveLibrary: (_) async => DiscoveryLibrary(owned.value),
        taste: () => [freshSong(99)],
        now: () => discoveryNow,
        catalog: FakeDiscoveriesCatalog((_) async => []),
        readCache: () async => {
          'at': discoveryNow.toIso8601String(),
          'songs': [freshSong(1), freshSong(2), freshSong(3)],
        },
      );
      await controller.refresh();
      final expected = controller.items.map((song) => song['ytid']).toList();
      final lastPlaylist = lastPlayedCustomPlaylistId.value;
      await tester.pumpWidget(
        shell(Scaffold(body: NewDiscoveriesSection(controller: controller))),
      );
      final play = find.byKey(const ValueKey('new_discoveries_play'));
      final button = tester.widget<IconButton>(play);
      expect(button.tooltip, 'Riproduci');
      expect((button.icon as Icon).icon, FluentIcons.play_circle_24_filled);
      expect((button.icon as Icon).size, 30);
      await tester.runAsync(() async {
        await tester.tap(play);
        await handler.lastPlay;
      });
      expect(handler.playedIndex, 0);
      expect(handler.playedPlaylist!['title'], 'Novità');
      expect(
        (handler.playedPlaylist!['list'] as List).map((song) => song['ytid']),
        expected,
      );
      expect(handler.currentSong!['ytid'], expected.first);
      expect(handler.queue.value.map((item) => item.extras?['ytid']), expected);
      for (final id in expected.skip(1)) {
        await tester.runAsync(() => handler.skipToNext());
        expect(handler.currentSong!['ytid'], id);
      }
      expect(lastPlayedCustomPlaylistId.value, lastPlaylist);
      // Filtering the panel after playback begins must not change its queue.
      owned.value = [freshSong(1)];
      await tester.pump();
      expect(handler.queue.value.map((item) => item.extras?['ytid']), expected);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
      offline.dispose();
      owned.dispose();
      await tester.runAsync(() => handler.stop());
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull);
    },
  );
}
