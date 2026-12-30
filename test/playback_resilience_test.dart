import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:just_audio/just_audio.dart';
import 'package:musify/main.dart' as app;
import 'package:musify/services/audio_service.dart';
import 'package:musify/services/common_services.dart' show userRecentlyPlayed;
import 'package:musify/services/io_service.dart';
import 'package:musify/services/local_audio_service.dart';
import 'package:musify/services/settings_manager.dart';
import 'package:musify/services/stream_requests.dart';
import 'package:rxdart/rxdart.dart';

/// Keeps just_audio's real source/sequence metadata while replacing only the
/// native transport. play() stays pending until pause(), just like the device.
class _SimulatedAudioPlayer extends AudioPlayer {
  _SimulatedAudioPlayer() : super(handleAudioSessionActivation: false);

  Duration? resumedAt;
  @override
  Duration get position => const Duration(seconds: 37);

  final errors = StreamController<PlayerException>.broadcast();
  final states = BehaviorSubject<PlayerState>.seeded(
    PlayerState(false, ProcessingState.idle),
  );
  final attemptedUris = <String>[];
  Completer<void>? nextSourceCompletion;
  Completer<void>? _playback;

  @override
  Stream<PlayerException> get errorStream => errors.stream;
  @override
  Stream<PlayerState> get playerStateStream => states.stream;
  @override
  Stream<ProcessingState> get processingStateStream =>
      states.stream.map((state) => state.processingState).distinct();
  @override
  ProcessingState get processingState => states.value.processingState;
  @override
  bool get playing => states.value.playing;
  @override
  Duration? get duration => const Duration(minutes: 3);

  @override
  Future<Duration?> setAudioSource(
    AudioSource source, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
  }) async {
    await super.setAudioSource(source, preload: false);
    resumedAt = initialPosition;
    final uri = (source as UriAudioSource).uri.toString();
    attemptedUris.add(uri);
    if (uri.endsWith('/403') || uri.endsWith('/401') || uri.endsWith('/503')) {
      final error = PlayerException(
        int.parse(uri.split('/').last),
        'Restricted',
        0,
      );
      errors.add(error);
      throw error;
    }
    states.add(PlayerState(false, ProcessingState.ready));
    final completion = nextSourceCompletion;
    nextSourceCompletion = null;
    if (completion != null) await completion.future;
    return duration;
  }

  @override
  Future<void> play() {
    states.add(PlayerState(true, ProcessingState.ready));
    _playback = Completer<void>();
    return _playback!.future;
  }

  @override
  Future<void> pause() async {
    states.add(PlayerState(false, processingState));
    if (_playback?.isCompleted == false) _playback!.complete();
  }

  @override
  Future<void> stop() => pause();
  @override
  Future<void> seek(Duration? position, {int? index}) async {
    resumedAt = position;
  }

  @override
  Future<void> setAndroidAudioAttributes(
    AndroidAudioAttributes attributes,
  ) async {}
  @override
  Future<void> setLoopMode(LoopMode mode) async {}
  @override
  Future<void> setShuffleModeEnabled(bool enabled) async {}

  @override
  Future<void> dispose() async {
    await pause();
    await super.dispose();
    await errors.close();
    await states.close();
  }
}

class _TestHandler extends MusifyAudioHandler {
  _TestHandler(AudioPlayer player) : super(player: player);

  final requests = <String>[];
  final failures = <String, Object>{};
  final pending = <String, Completer<String?>>{};

  @override
  Future<String?> resolveOnlineUrl(
    Map song, {
    required StreamDemand demand,
  }) async {
    final id = song['ytid'] as String;
    requests.add(id);
    if (failures.containsKey(id)) throw failures[id]!;
    if (pending.containsKey(id)) return pending[id]!.future;
    return 'https://example.test/$id/${requests.length}';
  }
}

Map<String, dynamic> _online(String id) => {
  'ytid': id,
  'title': id,
  'artist': 'Test',
};

Map<String, dynamic> _song(String id) => {
  'ytid': 'local:$id',
  'source': 'local-device',
  'title': id,
  'artist': 'Test',
  'localUri': 'content://musify.test/audio/$id',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temporaryRoot;
  late _SimulatedAudioPlayer player;
  late MusifyAudioHandler handler;
  final skips = <void>[];
  StreamSubscription<void>? notices;
  final originalDebugPrint = debugPrint;

  setUpAll(() async {
    debugPrint = (String? message, {int? wrapWidth}) {};
    temporaryRoot = await Directory.systemTemp.createTemp('musify_resilience_');
    applicationDirPath = temporaryRoot.path;
    Hive.init(temporaryRoot.path);
    for (final name in [
      'settings',
      'user',
      'userNoBackup',
      'cache',
      'localLibrary',
    ]) {
      await Hive.openBox<dynamic>(name);
    }
    await initializeLocalAudioService();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.ryanheise.audio_session'),
          (_) async => null,
        );
  });

  setUp(() async {
    skipUnplayableSongs.value = true;
    offlineMode.value = true;
    wrappedEnabled.value = false;
    playNextSongAutomatically.value = false;
    repeatNotifier.value = AudioServiceRepeatMode.none;
    player = _SimulatedAudioPlayer();
    handler = _TestHandler(player);
    app.audioHandler = handler;
    skips.clear();
    notices = handler.skippedPlaybackErrors.listen(skips.add);
  });

  tearDown(() async {
    await notices?.cancel();
    await handler.stop();
    await player.dispose();
  });

  tearDownAll(() async {
    debugPrint = originalDebugPrint;
    await Hive.close();
    await temporaryRoot.delete(recursive: true);
  });

  test('real handler sends 2.5s initial buffer to Android without changing other limits', () async {
    Map? arguments;
    const channel = MethodChannel('com.ryanheise.just_audio.methods');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'init') {
            arguments = call.arguments as Map;
            final id = arguments!['id'];
            for (final kind in ['events', 'data']) {
              TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
                  .setMockMethodCallHandler(
                    MethodChannel('com.ryanheise.just_audio.$kind.$id'),
                    (_) async => null,
                  );
            }
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
                .setMockMethodCallHandler(
                  MethodChannel('com.ryanheise.just_audio.methods.$id'),
                  (call) async {
                    if (call.method == 'load')
                      throw PlatformException(
                        code: '403',
                        message: 'synthetic load stopped after init',
                      );
                    return <String, dynamic>{};
                  },
                );
            return <String, dynamic>{};
          }
          return <String, dynamic>{};
        });
    final actual = MusifyAudioHandler();
    try {
      await expectLater(
        actual.audioPlayer.setUrl('https://example.com/audio'),
        throwsA(anything),
      );
      final config =
          arguments!['audioLoadConfiguration']['androidLoadControl'] as Map;
      expect(config['bufferForPlaybackDuration'], 2500000);
      expect(config['bufferForPlaybackAfterRebufferDuration'], 3000000);
      expect(config['maxBufferDuration'], 60000000);
    } finally {
      await actual.audioPlayer.dispose();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    }
  });

  test(
    'previous wraps in repeat all, then uses newest history in normal mode',
    () async {
      await handler.addPlaylistToQueue([
        _song('first'),
        _song('second'),
        _song('third'),
      ], replace: true);
      expect(handler.hasPrevious, isFalse);
      repeatNotifier.value = AudioServiceRepeatMode.all;
      expect(handler.hasPrevious, isTrue);
      await handler.skipToPrevious();
      expect(handler.currentSong?['ytid'], 'local:third');
      expect(handler.queue.value, hasLength(3));

      repeatNotifier.value = AudioServiceRepeatMode.none;
      await handler.skipToSong(0);
      for (final id in ['second', 'third']) {
        final next = handler.mediaItem.firstWhere(
          (item) => item?.extras?['ytid'] == 'local:$id',
        );
        player.states.add(PlayerState(true, ProcessingState.completed));
        await next.timeout(const Duration(seconds: 2));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }

      await handler.addPlaylistToQueue([_song('replacement')], replace: true);
      await handler.skipToPrevious();
      expect(handler.currentSong?['ytid'], 'local:second');
    },
  );

  test(
    'online source error resumes once at position without skipping',
    () async {
      offlineMode.value = false;
      sponsorBlockSupport.value = false;
      await handler.addPlaylistToQueue([
        _online('track'),
        _song('next'),
      ], replace: true);
      player.errors
        ..add(PlayerException(0, 'Source error', 0))
        ..add(PlayerException(0, 'Source error', 0));
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(player.attemptedUris, hasLength(2));
      expect(player.resumedAt, const Duration(seconds: 37));
      expect(app.logger.logs, contains('[audio] runtime.resumed'));
      expect(player.playing, isTrue);
      expect(handler.currentQueueIndex, 0);
      expect(skips, isEmpty);
      player.errors.add(PlayerException(2002, 'timeout', 0));
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(handler.currentQueueIndex, 1);
      expect(skips, hasLength(1));
    },
  );

  test('a timed sleep replaces end-of-song mode', () async {
    addTearDown(handler.cancelSleepTimer);
    await handler.setSleepTimerEndOfSong();
    expect(handler.sleepTimerEndOfSong, isTrue);
    await handler.setSleepTimer(const Duration(minutes: 15));
    expect(handler.sleepTimerEndOfSong, isFalse);
  });

  test(
    'replay credits the direct track instead of the previous queue',
    () async {
      await handler.addPlaylistToQueue([_song('queued')], replace: true);
      expect(await handler.playSong(_song('shared')), isTrue);
      final count = userRecentlyPlayed.value.first['listeningCount'] as int;
      await handler.playAgain();
      expect(player.resumedAt, Duration.zero);
      expect(userRecentlyPlayed.value.first['ytid'], 'local:shared');
      expect(userRecentlyPlayed.value.first['listeningCount'], count + 1);
      expect(handler.currentSong!['ytid'], 'local:queued');
    },
  );

  test(
    'unshuffle keeps added entries, duplicates and the current source',
    () async {
      await handler.addPlaylistToQueue([_song('a'), _song('b')], replace: true);
      await handler.setShuffleMode(AudioServiceShuffleMode.all);
      await handler.addPlaylistToQueue([_song('a'), _song('c')]);
      await handler.addToQueue(_song('manual'), playNext: true);
      final before = handler.queue.value.map((item) => item.id).toSet();
      await handler.setShuffleMode(AudioServiceShuffleMode.none);
      expect(handler.queue.value.map((item) => item.id).toSet(), before);
      expect(handler.queue.value.map((item) => item.extras!['ytid']), [
        'local:a',
        'local:manual',
        'local:b',
        'local:a',
        'local:c',
      ]);
      expect(player.attemptedUris, hasLength(1));
    },
  );

  test(
    'unshuffle keeps a playing manual addition and never restores a deletion',
    () async {
      await handler.addPlaylistToQueue([_song('a'), _song('b')], replace: true);
      await handler.setShuffleMode(AudioServiceShuffleMode.all);
      await handler.addToQueue(_song('manual'), playNext: true);
      await handler.skipToNext();
      await handler.removeFromQueue(2);
      await handler.setShuffleMode(AudioServiceShuffleMode.none);
      expect(handler.currentSong!['ytid'], 'local:manual');
      expect(handler.queue.value, hasLength(2));
      expect(player.attemptedUris, hasLength(2));
    },
  );

  test('unshuffle does not replay a manual entry already passed', () async {
    await handler.addPlaylistToQueue([_song('a'), _song('b')], replace: true);
    await handler.setShuffleMode(AudioServiceShuffleMode.all);
    await handler.addToQueue(_song('manual'), playNext: true);
    await handler.skipToNext();
    await handler.skipToNext();
    await handler.setShuffleMode(AudioServiceShuffleMode.none);
    expect(handler.queue.value.map((item) => item.extras!['ytid']), [
      'local:a',
      'local:manual',
      'local:b',
    ]);
    expect(handler.currentSong!['ytid'], 'local:b');
    expect(handler.hasNext, isFalse);
  });

  for (final replacement in ['pause', 'stop', 'direct', 'queue', 'radio']) {
    test('late direct load yields to $replacement', () async {
      offlineMode.value = false;
      sponsorBlockSupport.value = false;
      final h = handler as _TestHandler;
      final url = h.pending['slow'] = Completer<String?>();
      final late = h.playSong(_online('slow'));
      await Future<void>.delayed(Duration.zero);
      expect(h.requests, ['slow']);
      switch (replacement) {
        case 'pause':
          await h.pause();
        case 'stop':
          await h.stop();
        case 'direct':
          expect(await h.playSong(_song('new')), isTrue);
        case 'queue':
          await h.addPlaylistToQueue([_song('new')], replace: true);
        case 'radio':
          final started = await h.launchRadio([_online('r0000001234')]);
          expect(started?.single['ytid'], 'r0000001234');
      }
      url.complete('https://example.test/slow');
      expect(await late, isFalse);
      expect(player.attemptedUris, [
        if (replacement == 'direct' || replacement == 'queue')
          'content://musify.test/audio/new',
        if (replacement == 'radio') 'https://example.test/r0000001234/2',
      ]);
      expect(skips, isEmpty);
    });
  }

  test('an obsolete source completion cannot stop the newer source', () async {
    final gate = player.nextSourceCompletion = Completer<void>();
    final first = handler.playSong(_song('old'));
    await Future<void>.delayed(Duration.zero);
    expect(player.attemptedUris, ['content://musify.test/audio/old']);
    expect(await handler.playSong(_song('new')), isTrue);
    gate.complete();
    expect(await first, isFalse);
    expect(player.playing, isTrue);
    expect(player.attemptedUris.last, 'content://musify.test/audio/new');
    expect(handler.mediaItem.value?.extras?['ytid'], 'local:new');
  });

  test('pause during recovery prevents late resume', () async {
    offlineMode.value = false;
    sponsorBlockSupport.value = false;
    final h = handler as _TestHandler;
    await h.addPlaylistToQueue([_online('track')], replace: true);
    final lateUrl = h.pending['track'] = Completer<String?>();
    player.errors.add(PlayerException(2001, 'Network connection failed', 0));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(h.requests, ['track', 'track']);
    await h.pause();
    lateUrl.complete('https://example.test/late');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(player.attemptedUris, hasLength(1));
    expect(player.playing, isFalse);
    expect(skips, isEmpty);
  });

  test(
    'two preload slots, obsolete waiting work cancelled on replacement',
    () async {
      offlineMode.value = false;
      sponsorBlockSupport.value = false;
      final h = handler as _TestHandler;
      h.pending['b'] = Completer<String?>();
      h.pending['c'] = Completer<String?>();
      await h.addPlaylistToQueue(
        ['a', 'b', 'c', 'd'].map(_online).toList(),
        replace: true,
      );
      expect(h.requests, ['a', 'b', 'c']);
      await h.addPlaylistToQueue([_online('new')], replace: true);
      for (final pending in h.pending.values) {
        pending.complete(null);
      }
      await Future<void>.delayed(Duration.zero);
      expect(h.requests, ['a', 'b', 'c', 'new']);
    },
  );

  for (final cancel in ['pause', 'stop', 'replace', 'none']) {
    test('initial 503 respects $cancel during recovery', () async {
      offlineMode.value = false;
      final h = handler as _TestHandler;
      final initial = h.pending['first'] = Completer<String?>();
      final loading = h.addPlaylistToQueue([_online('first')], replace: true);
      initial.complete('https://example.test/503');
      for (var i = 0; i < 50 && player.attemptedUris.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(player.attemptedUris.single, endsWith('/503'));
      h.pending.clear();
      switch (cancel) {
        case 'pause':
          await h.pause();
        case 'stop':
          await h.stop();
        case 'replace':
          await h.addPlaylistToQueue([_song('new')], replace: true);
      }
      await loading;
      expect(h.requests, cancel == 'none' ? ['first', 'first'] : ['first']);
      expect(skips, isEmpty);
      expect(player.playing, cancel == 'none' || cancel == 'replace');
      if (cancel == 'replace') expect(h.currentSong?['ytid'], 'local:new');
    });
  }

  test('online refusal holds first entry until user retries it', () async {
    offlineMode.value = false;
    final h = handler as _TestHandler;
    const id = '0pelFNW5OYc';
    h.failures[id] = Exception('Video returned 403');
    final hold = h.playbackHolds.first;
    await h.addPlaylistToQueue([_online(id), _online('b')], replace: true);
    final attempt = await hold.timeout(const Duration(seconds: 1));
    expect(h.requests, [id]);
    expect(h.currentQueueIndex, 0);
    expect(skips, isEmpty);
    expect(app.logger.logs, contains('queue.refused video=0pelFNW5OYc'));
    h.failures.clear();
    await h.retryHeldPlayback(attempt);
    expect(player.playing, isTrue);
    expect(h.currentQueueIndex, 0);
    expect(player.attemptedUris.single, contains('/0pelFNW5OYc/'));
  });

  test('unknown errors cannot skip an entire playlist', () async {
    offlineMode.value = false;
    final h = handler as _TestHandler;
    for (final id in ['a', 'b', 'c', 'd']) {
      h.failures[id] = StateError('unknown');
    }
    final hold = h.playbackHolds.first;
    await h.addPlaylistToQueue(
      ['a', 'b', 'c', 'd'].map(_online).toList(),
      replace: true,
    );
    await hold.timeout(const Duration(seconds: 1));
    expect(h.requests, ['a', 'b', 'c']);
    expect(h.currentQueueIndex, 2);
    expect(skips, hasLength(2));
    expect(player.playing, isFalse);
  });

  test(
    'three network failures hold queue, retry stays on same entry',
    () async {
      offlineMode.value = false;
      final h = handler as _TestHandler;
      final holds = <int>[];
      final subscription = h.playbackHolds.listen(holds.add);
      addTearDown(subscription.cancel);
      for (final id in ['a', 'b', 'c', 'd']) {
        h.failures[id] = TimeoutException('network');
      }
      await h.addPlaylistToQueue(
        ['a', 'b', 'c', 'd'].map(_online).toList(),
        replace: true,
      );
      await Future<void>.delayed(Duration.zero);
      expect(h.requests, ['a', 'b', 'c']);
      expect(skips, hasLength(2));
      expect(h.currentQueueIndex, 2);
      expect(h.queue.value, hasLength(4));
      expect(player.playing, isFalse);
      final first = holds.single;
      expect(
        app.logger.logs,
        contains(RegExp(r'queue\.hold .*cause=timeout temporaryFailures=3')),
      );
      await h.retryHeldPlayback(first);
      await Future<void>.delayed(Duration.zero);
      expect(h.requests, ['a', 'b', 'c', 'c']);
      expect(holds, hasLength(2));
      h.failures.clear();
      await h.play();
      expect(player.playing, isTrue);
      expect(h.currentQueueIndex, 2);
      expect(player.attemptedUris.single, contains('/c/'));
      await h.skipToSong(3);
      await h.retryHeldPlayback(first);
      expect(h.currentQueueIndex, 3);
      expect(player.attemptedUris, hasLength(2));
    },
  );

  test(
    'rate limit pauses immediately, stale retry cannot replace new queue',
    () async {
      offlineMode.value = false;
      final h = handler as _TestHandler;
      h.failures['a'] = PlayerException(429, 'rate limited', 0);
      final hold = h.playbackHolds.first;
      await h.addPlaylistToQueue([_online('a'), _online('b')], replace: true);
      final attempt = await hold.timeout(const Duration(seconds: 1));
      expect(h.requests, ['a']);
      expect(skips, isEmpty);
      await h.addPlaylistToQueue([_song('replacement')], replace: true);
      await h.retryHeldPlayback(attempt);
      expect(h.currentSong?['ytid'], 'local:replacement');
      expect(h.requests, ['a']);
    },
  );

  for (final status in ['401', '403']) {
    test(
      'skips simulated $status once and starts the next queue entry',
      () async {
        await handler
            .addPlaylistToQueue([_song(status), _song('good')], replace: true)
            .timeout(const Duration(seconds: 2));
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(handler.currentQueueIndex, 1);
        expect(handler.currentSong?['ytid'], 'local:good');
        expect(player.playing, isTrue);
        expect(player.attemptedUris, hasLength(2));
        expect(skips, hasLength(1));
      },
    );
  }

  test('disabled toggle stops on the failed entry without skipping', () async {
    skipUnplayableSongs.value = false;
    await handler.addPlaylistToQueue([
      _song('403'),
      _song('good'),
    ], replace: true);
    expect(handler.currentQueueIndex, 0);
    expect(player.playing, isFalse);
    expect(player.attemptedUris, hasLength(1));
    expect(skips, isEmpty);
  });

  test('an error after a good song advances past the failed index', () async {
    await handler.addPlaylistToQueue([
      _song('first'),
      _song('403'),
      _song('last'),
    ], replace: true);
    await handler.skipToNext().timeout(const Duration(seconds: 2));
    expect(handler.currentQueueIndex, 2);
    expect(handler.currentSong?['ytid'], 'local:last');
    expect(player.attemptedUris, hasLength(3));
    expect(player.playing, isTrue);
  });

  test(
    'more than three consecutive unavailable entries can be skipped',
    () async {
      await handler
          .addPlaylistToQueue([
            _song('401'),
            _song('403'),
            _song('401'),
            _song('403'),
            _song('good'),
          ], replace: true)
          .timeout(const Duration(seconds: 2));
      expect(handler.currentQueueIndex, 4);
      expect(player.playing, isTrue);
      expect(player.attemptedUris, hasLength(5));
    },
  );

  test('runtime errors and duplicate events advance only once', () async {
    await handler
        .addPlaylistToQueue([_song('first'), _song('good')], replace: true)
        .timeout(const Duration(seconds: 2));
    player.errors
      ..add(PlayerException(403, 'Forbidden during playback', 0))
      ..add(PlayerException(403, 'Duplicate platform event', 0));
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(handler.currentQueueIndex, 1);
    expect(player.playing, isTrue);
    expect(skips, hasLength(1));
  });

  test('late errors after a manual pause cannot restart the queue', () async {
    await handler.addPlaylistToQueue([
      _song('first'),
      _song('good'),
    ], replace: true);
    await handler.pause();
    player.errors.add(PlayerException(403, 'Late platform event', 0));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(handler.currentQueueIndex, 0);
    expect(player.playing, isFalse);
    expect(skips, isEmpty);
  });

  test(
    'repeat all stops after each unavailable entry was attempted once',
    () async {
      repeatNotifier.value = AudioServiceRepeatMode.all;
      await handler
          .addPlaylistToQueue([_song('401'), _song('403')], replace: true)
          .timeout(const Duration(seconds: 2));
      expect(player.attemptedUris, hasLength(2));
      expect(player.playing, isFalse);
      expect(skips, hasLength(1));
    },
  );

  test(
    'a final unavailable entry stops without an empty skip notification',
    () async {
      await handler.addPlaylistToQueue([_song('403')], replace: true);
      expect(player.playing, isFalse);
      expect(player.attemptedUris, hasLength(1));
      expect(skips, isEmpty);
    },
  );

  test(
    'missing local media is skipped using the same queue recovery',
    () async {
      await handler
          .addPlaylistToQueue([
            {..._song('missing'), 'missing': true},
            _song('good'),
          ], replace: true)
          .timeout(const Duration(seconds: 2));
      expect(handler.currentQueueIndex, 1);
      expect(player.playing, isTrue);
    },
  );

  test(
    'skip setting survives closing and reopening the Hive settings box',
    () async {
      await setSkipUnplayableSongs(true);
      await Hive.box('settings').close();
      await Hive.openBox<dynamic>('settings');
      skipUnplayableSongs.value = false;
      reloadSettingsFromStorage();
      expect(skipUnplayableSongs.value, isTrue);
      offlineMode.value = true;
      wrappedEnabled.value = false;
      await setSkipUnplayableSongs(false);
      expect(Hive.box('settings').get('skipUnplayableSongs'), isFalse);
    },
  );
}
