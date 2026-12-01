import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:just_audio/just_audio.dart';
import 'package:musify/services/audio_service.dart';
import 'package:musify/utilities/mediaitem.dart';
import 'package:rxdart/rxdart.dart';

/// Real just_audio source/sequence model, simulated platform transport only.
class RadioTestPlayer extends AudioPlayer {
  RadioTestPlayer() : super(handleAudioSessionActivation: false);
  final states = BehaviorSubject<PlayerState>.seeded(
    PlayerState(false, ProcessingState.idle),
  );
  final positions = BehaviorSubject<Duration>.seeded(Duration.zero);
  int loads = 0, plays = 0, pauses = 0, seeks = 0;
  AudioSource? _source;
  @override
  AudioSource? get audioSource => _source;
  @override
  SequenceState get sequenceState => SequenceState(
    sequence: _source == null ? [] : [_source as IndexedAudioSource],
    currentIndex: _source == null ? null : 0,
    shuffleIndices: _source == null ? [] : [0],
    shuffleModeEnabled: false,
    loopMode: LoopMode.off,
  );
  @override
  bool get playing => states.value.playing;
  @override
  ProcessingState get processingState => states.value.processingState;
  @override
  Stream<PlayerState> get playerStateStream => states.stream;
  @override
  Stream<ProcessingState> get processingStateStream =>
      states.stream.map((s) => s.processingState).distinct();
  @override
  Duration get position => positions.value;
  @override
  Stream<Duration> get positionStream => positions.stream;
  @override
  Duration? get duration => const Duration(minutes: 4);
  @override
  Future<Duration?> setAudioSource(
    AudioSource source, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
  }) async {
    loads++;
    _source = source;
    positions.add(initialPosition ?? Duration.zero);
    states.add(PlayerState(false, ProcessingState.ready));
    return duration;
  }

  @override
  Future<void> play() async {
    plays++;
    states.add(PlayerState(true, ProcessingState.ready));
  }

  @override
  Future<void> pause() async {
    pauses++;
    states.add(PlayerState(false, processingState));
  }

  @override
  Future<void> stop() => pause();
  @override
  Future<void> seek(Duration? position, {int? index}) async {
    seeks++;
    positions.add(position ?? Duration.zero);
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
    await super.dispose();
    await states.close();
    await positions.close();
  }
}

/// Exercises the actual handler/queue, replacing only network/source resolving.
class RadioTestHandler extends MusifyAudioHandler {
  Completer<void>? handoffGate;
  RadioTestHandler(RadioTestPlayer player, {super.autoplayLoader})
    : super(player: player);
  @override
  Future<bool> playSong(Map song, {String? mediaId, int? transitionId}) async {
    final metadata = mapToMediaItem(song)
        .copyWith(id: mediaId ?? song['ytid'].toString());
    await audioPlayer.setAudioSource(
      AudioSource.uri(
        Uri.parse('https://audio.test/${song['ytid']}'),
        tag: metadata,
      ),
    );
    await audioPlayer.play();
    await handoffGate?.future;
    return true;
  }
}
