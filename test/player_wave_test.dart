import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/localization/app_localizations.dart';
import 'package:musify/services/settings_manager.dart';
import 'package:musify/widgets/now_playing/player_glass.dart';
import 'package:musify/widgets/now_playing/player_wave.dart';
import 'package:musify/widgets/now_playing/player_wave_setting.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late StreamController<PlaybackState> playback;
  PlaybackState ready({bool playing = true}) => PlaybackState(
    playing: playing,
    processingState: AudioProcessingState.ready,
  );

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('musify_wave_');
    Hive.init(root.path);
    await Hive.openBox<dynamic>('settings');
  });
  setUp(() {
    playback = StreamController<PlaybackState>.broadcast(sync: true);
    playerWaveEnabled.value = true;
  });
  tearDown(() async => playback.close());
  tearDownAll(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });

  Widget app(Widget child, {bool reduced = false, bool ticker = true}) =>
      MaterialApp(
        locale: const Locale('it'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
          child: TickerMode(enabled: ticker, child: child!),
        ),
        home: Scaffold(body: Center(child: child)),
      );
  Widget wave() => SizedBox(
    width: 340,
    height: 66,
    child: PlayerWave(playback: playback.stream, initialState: ready()),
  );
  AnimationController phase(WidgetTester tester) =>
      tester
              .widgetList<CustomPaint>(find.byType(CustomPaint))
              .map((paint) => paint.painter)
              .whereType<PlayerWavePainter>()
              .single
              .phase
          as AnimationController;

  test('default is ON and OFF survives Hive close/reopen and reload', () async {
    expect(Hive.box('settings').containsKey('playerWaveEnabled'), isFalse);
    expect(playerWaveEnabled.value, isTrue);
    await setPlayerWaveEnabled(false);
    await Hive.box('settings').close();
    await Hive.openBox<dynamic>('settings');
    playerWaveEnabled.value = true;
    reloadSettingsFromStorage();
    expect(playerWaveEnabled.value, isFalse);
    expect(Hive.box('settings').get('playerWaveEnabled'), isFalse);
  });

  testWidgets('localized Settings toggle writes preference and rebuilds', (
    tester,
  ) async {
    await tester.pumpWidget(app(const PlayerWaveSetting()));
    expect(find.text('Onda animata nel player'), findsOneWidget);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
    await tester.runAsync(() async {
      await tester.tap(find.byType(Switch));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await Hive.box('settings').flush();
    });
    await tester.pump();
    expect(Hive.box('settings').get('playerWaveEnabled'), isFalse);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
  });

  testWidgets(
    'OFF removes painter, ticker and subscription; ON restores them',
    (tester) async {
      await tester.pumpWidget(app(wave()));
      expect(phase(tester).isAnimating, isTrue);
      expect(playback.hasListener, isTrue);
      playerWaveEnabled.value = false;
      await tester.pump();
      expect(find.byType(DecorativePlayerWave), findsNothing);
      expect(playback.hasListener, isFalse);
      playerWaveEnabled.value = true;
      await tester.pump();
      expect(phase(tester).isAnimating, isTrue);
    },
  );

  testWidgets(
    'ready plays; pause/buffering/loading/completed settle and stop ticker',
    (tester) async {
      await tester.pumpWidget(app(wave()));
      await tester.pump(const Duration(milliseconds: 80));
      final controller = phase(tester);
      final first = controller.value;
      await tester.pump(const Duration(milliseconds: 80));
      expect(controller.value, greaterThan(first));
      for (final state in [
        ready(playing: false),
        ...[
          AudioProcessingState.idle,
          AudioProcessingState.buffering,
          AudioProcessingState.loading,
          AudioProcessingState.completed,
        ].map(
          (processing) =>
              PlaybackState(playing: true, processingState: processing),
        ),
      ]) {
        playback.add(state);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 700));
        expect(controller.isAnimating, isFalse);
        final frozen = controller.value;
        await tester.pump(const Duration(seconds: 1));
        expect(controller.value, frozen);
      }
      playback.add(ready());
      await tester.pump();
      expect(controller.isAnimating, isTrue);
    },
  );

  testWidgets(
    'pause settles smoothly, stays idle, then gently rises on resume',
    (tester) async {
      await tester.pumpWidget(app(wave()));
      await tester.pump(const Duration(seconds: 1));
      PlayerWavePainter painter() => tester
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .map((paint) => paint.painter)
          .whereType<PlayerWavePainter>()
          .single;
      final activity = painter().activity as AnimationController;
      final controller = phase(tester);
      expect(activity.value, 1);
      playback.add(ready(playing: false));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(activity.value, inExclusiveRange(0, 1));
      expect(controller.isAnimating, isTrue);
      await tester.pump(const Duration(milliseconds: 400));
      expect(activity.value, 0);
      expect(activity.isAnimating, isFalse);
      expect(controller.isAnimating, isFalse);
      final frozen = controller.value;
      await tester.pump(const Duration(seconds: 2));
      expect(controller.value, frozen);
      playback.add(ready());
      await tester.pump();
      // Immediate play -> pause, before the first rising frame, stays at rest.
      playback.add(ready(playing: false));
      await tester.pump();
      expect(activity.value, 0);
      expect(activity.isAnimating, isFalse);
      expect(controller.isAnimating, isFalse);
      playback.add(ready());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(activity.value, inExclusiveRange(0, 1));
      await tester.pump(const Duration(milliseconds: 600));
      expect(activity.value, 1);
      expect(activity.isAnimating, isFalse);
      expect(controller.isAnimating, isTrue);
    },
  );

  test(
    'resting lanes remain distinct centrally with shared fixed endpoints',
    () {
      const size = Size(340, 66);
      PlayerWavePainter painter(double phase) => PlayerWavePainter(
        phase: AlwaysStoppedAnimation(phase),
        activity: const AlwaysStoppedAnimation(0),
        color: Colors.purple,
      );
      final resting = painter(0);
      final middle = [
        for (var layer = 0; layer < 3; layer++)
          resting.samplePoint(size, layer, 0.5).dy,
      ];
      expect(middle[1] - middle[0], greaterThanOrEqualTo(2.5));
      expect(middle[2] - middle[1], greaterThanOrEqualTo(2.5));
      expect(middle.last - middle.first, lessThanOrEqualTo(8));
      for (var layer = 0; layer < 3; layer++) {
        expect(resting.samplePoint(size, layer, 0), const Offset(0, 33));
        expect(resting.samplePoint(size, layer, 1), const Offset(340, 33));
        expect(
          resting.samplePoint(size, layer, 0.5),
          painter(0.7).samplePoint(size, layer, 0.5),
        );
      }
    },
  );

  testWidgets(
    'background/screen-off states stop, resume restarts only when playing',
    (tester) async {
      await tester.pumpWidget(app(wave()));
      final controller = phase(tester);
      for (final lifecycle in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(lifecycle);
        await tester.pump();
        expect(controller.isAnimating, isFalse);
      }
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(controller.isAnimating, isTrue);
      playback.add(ready(playing: false));
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(controller.isAnimating, isFalse);
    },
  );

  testWidgets(
    'covered Player route stops, pop resumes without changing audio',
    (tester) async {
      await tester.pumpWidget(app(wave()));
      final controller = phase(tester);
      final navigator = Navigator.of(
        tester.element(find.byType(DecorativePlayerWave)),
      );
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Cover')),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(controller.isAnimating, isFalse);
      navigator.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(controller.isAnimating, isTrue);
    },
  );

  testWidgets('TickerMode and remove animations produce a static wave', (
    tester,
  ) async {
    await tester.pumpWidget(app(wave(), reduced: true));
    expect(phase(tester).isAnimating, isFalse);
    expect(find.byType(DecorativePlayerWave), findsOneWidget);
    await tester.pumpWidget(app(wave(), ticker: false));
    expect(phase(tester).isAnimating, isFalse);
    await tester.pumpWidget(app(wave()));
    expect(phase(tester).isAnimating, isTrue);
    await tester.pumpWidget(app(wave(), reduced: true));
    expect(phase(tester).isAnimating, isFalse);
  });

  testWidgets('120 simulated paint ticks do not rebuild or lay out parent', (
    tester,
  ) async {
    var builds = 0;
    var layouts = 0;
    await tester.pumpWidget(
      app(
        Builder(
          builder: (_) {
            builds++;
            return SizedBox(
              width: 340,
              height: 66,
              child: LayoutBuilder(
                builder: (_, __) {
                  layouts++;
                  return PlayerWave(
                    playback: playback.stream,
                    initialState: ready(),
                  );
                },
              ),
            );
          },
        ),
      ),
    );
    final oldBuilds = builds;
    final oldLayouts = layouts;
    for (var frame = 0; frame < 120; frame++) {
      await tester.pump(const Duration(microseconds: 8333));
    }
    expect(phase(tester).isAnimating, isTrue);
    expect(builds, oldBuilds);
    expect(layouts, oldLayouts);
    expect(tester.takeException(), isNull);
  });

  testWidgets('zero-height gap creates no painter or playback subscription', (
    tester,
  ) async {
    await tester.pumpWidget(
      app(
        SizedBox(
          width: 300,
          height: 0,
          child: PlayerWave(playback: playback.stream, initialState: ready()),
        ),
      ),
    );
    expect(find.byType(DecorativePlayerWave), findsNothing);
    expect(playback.hasListener, isFalse);
  });

  for (final scenario in [
    (const Size(393, 760), 1.0, true),
    (const Size(320, 500), 1.0, false),
    (const Size(760, 360), 1.0, false),
    (const Size(393, 760), 1.8, false),
    (const Size(393, 500), 1.0, false),
  ]) {
    testWidgets('adaptive gap fits ${scenario.$1}, font ${scenario.$2}', (
      tester,
    ) async {
      tester.view.physicalSize = scenario.$1;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scenario.$2)),
            child: child!,
          ),
          home: Scaffold(
            body: PlayerContentLayout(
              artworkBuilder: (side) => const ColoredBox(color: Colors.blue),
              controls: const SizedBox(
                height: 200,
                child: Text('Controls', key: ValueKey('controls')),
              ),
              actions: const SizedBox(
                height: 60,
                child: Text('Actions', key: ValueKey('actions')),
              ),
              wave: PlayerWave(
                playback: playback.stream,
                initialState: ready(),
              ),
            ),
          ),
        ),
      );
      expect(
        find.byType(DecorativePlayerWave),
        scenario.$3 ? findsOneWidget : findsNothing,
      );
      expect(tester.takeException(), isNull);
      final controls = tester.getRect(find.byKey(const ValueKey('controls')));
      final actions = tester.getRect(find.byKey(const ValueKey('actions')));
      if (scenario.$3) {
        final bounds = tester.getRect(find.byType(DecorativePlayerWave));
        expect(bounds.top, greaterThanOrEqualTo(controls.bottom));
        expect(bounds.bottom, lessThanOrEqualTo(actions.top));
        final oldActions = actions;
        playerWaveEnabled.value = false;
        await tester.pump();
        expect(
          tester.getRect(find.byKey(const ValueKey('actions'))),
          oldActions,
        );
      }
    });
  }

  test(
    'wave cores preserve selected hue/neutrality and contrast light/dark',
    () {
      for (final brightness in Brightness.values) {
        final background = brightness == Brightness.dark
            ? const Color(0xFF17131D)
            : const Color(0xFFF9F7FC);
        for (final accent in [
          Colors.grey,
          Colors.red,
          Colors.deepPurple,
          Colors.blue,
          Colors.yellow,
        ]) {
          final scheme = ColorScheme.fromSeed(
            seedColor: accent,
            brightness: brightness,
          ).copyWith(primary: accent);
          final color = playerWaveColor(scheme);
          final luminances = [
            color.computeLuminance(),
            background.computeLuminance(),
          ]..sort();
          expect(
            (luminances[1] + .05) / (luminances[0] + .05),
            greaterThanOrEqualTo(3),
          );
          expect(
            HSLColor.fromColor(color).hue,
            closeTo(HSLColor.fromColor(accent).hue, 1.5),
          );
          if (accent == Colors.grey)
            expect(HSLColor.fromColor(color).saturation, 0);
        }
      }
    },
  );
}
