import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/services/player_artwork_resolver.dart';
import 'package:musify/services/settings_manager.dart';
import 'package:musify/widgets/cached_song_artwork.dart';
import 'package:musify/widgets/fallback_track_artwork.dart';
import 'package:musify/widgets/now_playing/immersive_player.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const song = MediaItem(id: 'abcdefghijk', title: 'Niente', artist: 'Ultimo');
  final cover = Uri.parse('https://is1-ssl.mzstatic.com/final.jpg');
  late Directory root;
  PlayerArtworkResolver service({PlayerArtworkLookup? lookup}) =>
      PlayerArtworkResolver(
        apple: lookup ?? (_) async => [],
        deezer: (_) async => [],
        spotify: (_) async => [],
        youtube: (_) async => [],
        read: (_) async => null,
        write: (_, __) async {},
      );
  Widget app(Widget child) => MaterialApp(home: Scaffold(body: child));
  Widget row(
    PlayerArtworkResolver resolver, {
    MediaItem item = song,
    bool online = true,
    bool preload = false,
  }) => CachedSongArtwork(
    metadata: item,
    resolver: resolver,
    resolveIfMissing: true,
    online: online,
    preloadOutsideViewport: preload,
    loadingBuilder: (_) => const Text('loading'),
    builder: (_, uri) => Text(uri?.toString() ?? 'original'),
  );
  Future<void> tick(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 110));
    await tester.pump();
  }

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('musify_artwork_loading_');
    Hive.init(root.path);
    for (final box in ['settings', 'user', 'userNoBackup', 'cache']) {
      await Hive.openBox(box);
    }
  });
  tearDownAll(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });

  testWidgets(
    'row shows only placeholder then final cover; player uses same selection',
    (tester) async {
      final gate = Completer<List<PlayerArtworkCandidate>>();
      var calls = 0;
      final resolver = service(
        lookup: (_) {
          calls++;
          return gate.future;
        },
      );
      await tester.pumpWidget(app(row(resolver)));
      expect(find.text('loading'), findsOneWidget);
      expect(find.text('original'), findsNothing);
      await tick(tester);
      final player = resolver.resolve(
        song.copyWith(album: 'Enriched metadata'),
      );
      await tester.pump();
      expect(calls, 1);
      gate.complete([
        PlayerArtworkCandidate(title: 'Niente', artist: 'Ultimo', url: cover),
      ]);
      await tick(tester);
      expect(await player, cover);
      expect(find.text(cover.toString()), findsOneWidget);
      expect(find.text('original'), findsNothing);
      // Recreated rows display the cached final image on their very first frame.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(app(row(resolver)));
      expect(find.text(cover.toString()), findsOneWidget);
      expect(find.text('loading'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'pending row disposal cancels queued lookup, offline/protected never query',
    (tester) async {
      final gates = <Completer<List<PlayerArtworkCandidate>>>[];
      final ids = <String>[];
      final resolver = service(
        lookup: (item) {
          ids.add(item.id);
          final gate = Completer<List<PlayerArtworkCandidate>>();
          gates.add(gate);
          return gate.future;
        },
      );
      final first = resolver.requestThumbnail(song.copyWith(id: 'first'));
      final second = resolver.requestThumbnail(song.copyWith(id: 'second'));
      await tester.pumpWidget(app(row(resolver)));
      await tick(tester);
      await tester.pumpWidget(app(const Text('Original player')));
      for (final gate in gates) {
        gate.complete([]);
      }
      await tester.pump();
      await first.result;
      await second.result;
      await tick(tester);
      expect(ids, ['first', 'second']);
      for (final item in [
        song,
        song.copyWith(id: 'local:42'),
        song.copyWith(extras: {'isLive': true}),
      ]) {
        await tester.pumpWidget(app(row(resolver, item: item, online: false)));
        await tick(tester);
        expect(find.text('original'), findsOneWidget);
      }
      expect(ids.length, 2);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('hidden route defers lookup until visible', (tester) async {
    var calls = 0;
    final resolver = service(
      lookup: (_) async {
        calls++;
        return [];
      },
    );
    await tester.pumpWidget(
      app(TickerMode(enabled: false, child: row(resolver))),
    );
    await tick(tester);
    expect(calls, 0);
    await tester.pumpWidget(
      app(TickerMode(enabled: true, child: row(resolver))),
    );
    await tick(tester);
    expect(calls, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'off-screen rows in a shrink-wrapped list wait for the viewport',
    (tester) async {
      final lookedUp = <String>[];
      final resolver = service(
        lookup: (item) async {
          lookedUp.add(item.id);
          return [];
        },
      );
      await tester.pumpWidget(
        app(
          SingleChildScrollView(
            child: Column(
              children: [
                const SizedBox(height: 1100),
                for (var i = 0; i < 40; i++)
                  SizedBox(
                    height: 80,
                    child: row(
                      resolver,
                      item: song.copyWith(id: 'viewport-$i'),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
      await tick(tester);
      expect(lookedUp, isEmpty);
      await tester.drag(
        find.byType(SingleChildScrollView),
        const Offset(0, -1300),
      );
      await tester.pumpAndSettle();
      await tick(tester);
      expect(lookedUp, isNotEmpty);
      expect(lookedUp.length, lessThan(15));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'a deferred row wakes after scroll offset changes without playback',
    (tester) async {
      final controller = ScrollController();
      var calls = 0;
      final resolver = service(
        lookup: (_) async {
          calls++;
          return [];
        },
      );
      await tester.pumpWidget(
        app(
          SingleChildScrollView(
            controller: controller,
            child: Column(
              children: [
                const SizedBox(height: 1100),
                SizedBox(height: 80, child: row(resolver)),
              ],
            ),
          ),
        ),
      );
      await tick(tester);
      expect(calls, 0);
      controller.jumpTo(controller.position.maxScrollExtent);
      await tick(tester);
      expect(calls, 1);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    },
  );

  testWidgets(
    'Home-sized recommendation warmup starts below the fold without play',
    (tester) async {
      var calls = 0;
      final resolver = service(
        lookup: (_) async {
          calls++;
          return [];
        },
      );
      await tester.pumpWidget(
        app(
          SingleChildScrollView(
            child: Column(
              children: [
                const SizedBox(height: 1100),
                SizedBox(height: 80, child: row(resolver, preload: true)),
              ],
            ),
          ),
        ),
      );
      await tick(tester);
      await tester.pumpAndSettle();
      expect(calls, 1);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'immersive backdrop does not paint old cover while resolving; fallback only after miss',
    (tester) async {
      offlineMode.value = false;
      final gate = Completer<List<PlayerArtworkCandidate>>();
      final resolver = service(lookup: (_) => gate.future);
      final metadata = song.copyWith(
        artUri: Uri.parse('https://i.ytimg.com/vi/abcdefghijk/default.jpg'),
      );
      await tester.pumpWidget(
        app(ImmersivePlayerBackdrop(metadata: metadata, resolver: resolver)),
      );
      expect(
        find.byKey(const ValueKey('immersive-artwork-loading')),
        findsOneWidget,
      );
      expect(find.byType(FallbackTrackArtwork), findsNothing);
      gate.complete([]);
      await tick(tester);
      expect(
        find.byKey(const ValueKey('immersive-artwork-loading')),
        findsNothing,
      );
      expect(
        tester
            .widget<FallbackTrackArtwork>(find.byType(FallbackTrackArtwork))
            .selected,
        isNull,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );
}
