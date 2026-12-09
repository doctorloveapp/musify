import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/localization/app_localizations.dart';
import 'package:musify/models/position_data.dart';
import 'package:musify/services/lyrics_manager.dart';
import 'package:musify/widgets/now_playing/lyrics_panel.dart';
import 'package:musify/widgets/now_playing/synced_lyrics_view.dart';

Widget app(Widget child, {Brightness brightness = Brightness.dark}) =>
    MaterialApp(
      locale: const Locale('it'),
      localizationsDelegates: [
        AppLocalizations.delegate,
        ...GlobalMaterialLocalizations.delegates,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: Colors.red,
          brightness: brightness,
        ),
      ),
      home: Scaffold(body: SizedBox(height: 420, child: child)),
    );

void main() {
  testWidgets('missing lyrics have a large readable local contrast label', (
    tester,
  ) async {
    for (final brightness in Brightness.values) {
      await tester.pumpWidget(
        app(
          LyricsPanel(
            metadata: const MediaItem(id: 'missing', title: 'Missing'),
            synchronized: true,
            immersive: true,
            loader: () async => null,
          ),
          brightness: brightness,
        ),
      );
      await tester.pumpAndSettle();
      final label = tester.widget<Text>(find.text('Testi non disponibili'));
      expect(label.style!.fontSize, 24);
      expect(label.style!.color, Colors.white);
      final box = tester.widget<DecoratedBox>(
        find.byKey(const ValueKey('lyrics-unavailable-label')),
      );
      expect((box.decoration as BoxDecoration).color, const Color(0xB3000000));
      expect(tester.takeException(), isNull);
    }
  });
  const lyrics = Lyrics(
    source: 'test',
    synced: [
      LyricLine(Duration(seconds: 1), 'First line'),
      LyricLine(Duration(seconds: 6), 'Second line'),
    ],
  );

  testWidgets(
    'manual timing survives closing lyrics but is isolated per track and timeline',
    (tester) async {
      Duration? sought;
      Widget view(String id, {Lyrics value = lyrics}) => app(
        SyncedLyricsView(
          lyrics: value,
          trackKey: id,
          positionStream: const Stream<PositionData>.empty(),
          initialPosition: const Duration(seconds: 6),
          onSeek: (d) async {
            sought = d;
          },
        ),
      );
      await tester.pumpWidget(view('offset-A'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Anticipa il testo'));
      await tester.pumpAndSettle();
      expect(find.text('+0.5s'), findsOneWidget);
      expect(sought, isNull); // A timing adjustment must never move audio.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(view('offset-A'));
      await tester.pumpAndSettle();
      expect(find.text('+0.5s'), findsOneWidget);
      await tester.tap(find.text('Second line'));
      await tester.pumpAndSettle();
      expect(sought, const Duration(milliseconds: 5500));
      await tester.pumpWidget(view('offset-B'));
      await tester.pumpAndSettle();
      expect(find.text('0.0s'), findsOneWidget);
      await tester.pumpWidget(
        view(
          'offset-A',
          value: const Lyrics(
            source: 'different',
            synced: [LyricLine(Duration(seconds: 10), 'Different timeline')],
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('0.0s'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'immersive lyrics render only nearby rows and follow distant seek in $brightness',
      (tester) async {
        final positions = StreamController<PositionData>.broadcast();
        Duration? sought;
        final long = Lyrics(
          source: 'test',
          synced: List.generate(
            1000,
            (i) => LyricLine(Duration(seconds: i * 5), 'Verse $i'),
          ),
        );
        await tester.pumpWidget(
          app(
            SyncedLyricsView(
              lyrics: long,
              immersive: true,
              trackKey: 'long-${brightness.name}',
              positionStream: positions.stream,
              initialPosition: Duration.zero,
              onSeek: (d) async {
                sought = d;
              },
            ),
            brightness: brightness,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Verse 0'), findsOneWidget);
        expect(find.text('Verse 999'), findsNothing);
        expect(
          find.byType(AnimatedDefaultTextStyle).evaluate().length,
          lessThan(30),
        );
        positions.add(
          PositionData(
            const Duration(seconds: 4000),
            Duration.zero,
            const Duration(seconds: 5000),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Verse 800'), findsOneWidget);
        final style = tester
            .widget<AnimatedDefaultTextStyle>(
              find
                  .ancestor(
                    of: find.text('Verse 800'),
                    matching: find.byType(AnimatedDefaultTextStyle),
                  )
                  .first,
            )
            .style;
        expect(style.fontWeight, FontWeight.w800);
        expect(sought, isNull);
        await tester.tap(find.text('Verse 800'));
        expect(sought, const Duration(seconds: 4000));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await positions.close();
      },
    );

    testWidgets(
      'synced view follows position and explicit seek in $brightness',
      (tester) async {
        final positions = StreamController<PositionData>.broadcast();
        Duration? sought;
        await tester.pumpWidget(
          app(
            SyncedLyricsView(
              lyrics: lyrics,
              positionStream: positions.stream,
              initialPosition: const Duration(seconds: 2),
              onSeek: (target) async {
                sought = target;
              },
            ),
            brightness: brightness,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('First line'), findsOneWidget);
        expect(
          tester
              .widget<AnimatedDefaultTextStyle>(
                find
                    .ancestor(
                      of: find.text('First line'),
                      matching: find.byType(AnimatedDefaultTextStyle),
                    )
                    .first,
              )
              .style
              .fontSize,
          26,
        );
        expect(sought, isNull);
        positions.add(
          PositionData(
            const Duration(seconds: 7),
            Duration.zero,
            const Duration(seconds: 100),
          ),
        );
        await tester.pumpAndSettle();
        expect(sought, isNull);
        await tester.tap(find.text('Second line'));
        await tester.pumpAndSettle();
        expect(sought, const Duration(seconds: 6));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await positions.close();
      },
    );
  }

  testWidgets('missing timed lyrics remain readable as static lyrics', (
    tester,
  ) async {
    await tester.pumpWidget(
      app(
        LyricsPanel(
          metadata: const MediaItem(id: 'plain', title: 'Song'),
          synchronized: true,
          loader: () async =>
              const Lyrics(source: 'fallback', plain: 'Static text'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Static text'), findsOneWidget);
    expect(
      tester.widget<Text>(find.textContaining('Static text')).style!.fontSize,
      23.4,
    );
    expect(find.byType(SyncedLyricsView), findsNothing);
  });

  testWidgets('late result from A cannot replace B and rebuilds do not fetch', (
    tester,
  ) async {
    final first = Completer<Lyrics?>();
    final second = Completer<Lyrics?>();
    var calls = 0;
    Future<Lyrics?> loadA() {
      calls++;
      return first.future;
    }

    Future<Lyrics?> loadB() {
      calls++;
      return second.future;
    }

    Widget panel(String id, Future<Lyrics?> Function() loader) => app(
      LyricsPanel(
        metadata: MediaItem(id: id, title: id),
        synchronized: true,
        loader: loader,
      ),
    );
    await tester.pumpWidget(panel('A', loadA));
    await tester.pumpWidget(panel('A', loadA));
    expect(calls, 1);
    await tester.pumpWidget(panel('B', loadB));
    second.complete(const Lyrics(source: '', plain: 'Current B'));
    await tester.pumpAndSettle();
    first.complete(const Lyrics(source: '', plain: 'Old A'));
    await tester.pumpAndSettle();
    expect(find.text('Current B'), findsOneWidget);
    expect(find.text('Old A'), findsNothing);
    expect(calls, 2);
  });

  testWidgets('loader failure is non-blocking and leaves unavailable state', (
    tester,
  ) async {
    await tester.pumpWidget(
      app(
        LyricsPanel(
          metadata: const MediaItem(id: 'error', title: 'Song'),
          synchronized: true,
          loader: () async => throw StateError('offline'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
