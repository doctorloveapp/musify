import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:just_audio/just_audio.dart';
import 'package:musify/main.dart' as app;
import 'package:musify/services/common_services.dart';
import 'package:musify/services/io_service.dart';
import 'package:musify/services/local_audio_service.dart';
import 'package:musify/services/settings_manager.dart';

import 'helpers/radio_player.dart';
import 'song_radio_service_test.dart' show track;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late RadioTestPlayer player;
  late RadioTestHandler handler;
  var autoplayCalls = 0;
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('musify_radio_queue_');
    Hive.init(root.path);
    applicationDirPath = root.path;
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
  });
  setUp(() {
    autoplayCalls = 0;
    offlineMode.value =
        true; // no real preload/network in these transport tests
    playNextSongAutomatically.value = false;
    wrappedEnabled.value = false;
    repeatNotifier.value = AudioServiceRepeatMode.none;
    player = RadioTestPlayer();
    handler = RadioTestHandler(
      player,
      autoplayLoader: (_) async {
        autoplayCalls++;
        nextRecommendedSong = autoplayCalls == 1 ? track(99) : null;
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

  for (final at in [
    Duration.zero,
    const Duration(milliseconds: 200),
    const Duration(seconds: 1),
    const Duration(minutes: 2),
  ]) {
    test(
      'same seed at $at keeps source, entry ID, position and playing untouched',
      () async {
        await handler.addPlaylistToQueue(
          [track(8), track(0), track(9)],
          replace: true,
          startIndex: 1,
        );
        player.positions.add(at);
        final source = player.audioSource;
        final id = handler.currentSong!['queueEntryId'];
        final counts = [
          player.loads,
          player.plays,
          player.pauses,
          player.seeks,
        ];
        final userBefore = Hive.box('user').toMap();
        expect(
          await handler.startSongRadio([track(0), track(1), track(2)]),
          isTrue,
        );
        expect(player.audioSource, same(source));
        expect(player.position, at);
        expect([
          player.loads,
          player.plays,
          player.pauses,
          player.seeks,
        ], counts);
        expect(handler.currentSong!['queueEntryId'], id);
        expect(handler.currentQueueIndex, 0);
        expect(handler.queue.value.map((s) => s.extras!['ytid']), [
          track(0)['ytid'],
          track(1)['ytid'],
          track(2)['ytid'],
        ]);
        expect(
          Hive.box('user').toMap(),
          userBefore,
        ); // Home personal playlist untouched
      },
    );
  }
  test(
    'different seed starts immediately at zero and replaces the queue',
    () async {
      await handler.addPlaylistToQueue([track(0)], replace: true);
      player.positions.add(const Duration(seconds: 30));
      final loads = player.loads;
      expect(await handler.startSongRadio([track(1), track(2)]), isTrue);
      expect(player.loads, loads + 1);
      expect(player.position, Duration.zero);
      expect(player.playing, isTrue);
      expect(handler.currentSong!['ytid'], track(1)['ytid']);
      expect(handler.queue.value, hasLength(2));
    },
  );
  test(
    'stopped/paused seed is started, not falsely treated as active audio',
    () async {
      await handler.addPlaylistToQueue([track(0)], replace: true);
      await player.pause();
      final loads = player.loads;
      await handler.startSongRadio([track(0), track(1)]);
      expect(player.loads, loads + 1);
      expect(player.playing, isTrue);
      expect(player.position, Duration.zero);
    },
  );
  test(
    'already playing but not yet finished async handoff never reloads',
    () async {
      final gate = Completer<void>();
      handler.handoffGate = gate;
      final starting = handler.addPlaylistToQueue(
        [track(8), track(0)],
        replace: true,
        startIndex: 1,
      );
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(player.playing, isTrue);
      final loads = player.loads;
      final source = player.audioSource;
      expect(await handler.startSongRadio([track(0), track(1)]), isTrue);
      expect(player.loads, loads);
      expect(player.audioSource, same(source));
      gate.complete();
      await starting;
      expect(handler.currentQueueIndex, 0);
      expect(player.playing, isTrue);
    },
  );
  test('invalid radio input leaves source and queue intact', () async {
    await handler.addPlaylistToQueue([track(0)], replace: true);
    final source = player.audioSource;
    expect(await handler.startSongRadio([]), isFalse);
    expect(
      await handler.startSongRadio([
        {'ytid': 'local:42'},
      ]),
      isFalse,
    );
    expect(
      await handler.startSongRadio([for (var i = 0; i < 51; i++) track(i)]),
      isFalse,
    );
    expect(player.audioSource, same(source));
    expect(handler.queue.value, hasLength(1));
  });
  test(
    'direct playback outside the queue also keeps its active source',
    () async {
      await handler.playSong(track(0));
      player.positions.add(const Duration(milliseconds: 100));
      final source = player.audioSource;
      final loads = player.loads;
      expect(await handler.startSongRadio([track(0), track(1)]), isTrue);
      expect(player.audioSource, same(source));
      expect(player.loads, loads);
      expect(player.position, const Duration(milliseconds: 100));
      expect(handler.currentSong!['ytid'], track(0)['ytid']);
    },
  );
  for (final enabled in [true, false]) {
    test(
      'radio end hands off to existing autoplay only when enabled=$enabled',
      () async {
        await handler.startSongRadio([track(0), track(1), track(2)]);
        playNextSongAutomatically.value = enabled;
        offlineMode.value = false;
        await handler.skipToQueueItem(1);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(autoplayCalls, 0); // no recommendations inside the finite radio
        offlineMode.value = true;
        await handler.skipToQueueItem(2);
        offlineMode.value = false;
        player.states.add(PlayerState(true, ProcessingState.completed));
        await Future<void>.delayed(const Duration(milliseconds: 100));
        // Existing autoplay also asks for the following recommendation once
        // the first inserted song starts. The fake reports no second result.
        expect(autoplayCalls, enabled ? 2 : 0);
        expect(handler.queue.value.length, enabled ? 4 : 3);
        if (enabled) expect(handler.currentSong!['ytid'], track(99)['ytid']);
      },
    );
  }
  test('Repeat All wraps the radio instead of invoking autoplay', () async {
    await handler.startSongRadio([track(0), track(1)]);
    await handler.skipToQueueItem(1);
    repeatNotifier.value = AudioServiceRepeatMode.all;
    playNextSongAutomatically.value = true;
    await handler.skipToNext();
    expect(handler.currentSong!['ytid'], track(0)['ytid']);
    expect(autoplayCalls, 0);
  });
}
