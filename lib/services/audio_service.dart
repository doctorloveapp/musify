/*
 *     Copyright (C) 2026 Valeri Gokadze
 *
 *     Musify is free software: you can redistribute it and/or modify
 *     it under the terms of the GNU General Public License as published by
 *     the Free Software Foundation, either version 3 of the License, or
 *     (at your option) any later version.
 *
 *     Musify is distributed in the hope that it will be useful,
 *     but WITHOUT ANY WARRANTY; without even the implied warranty of
 *     MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 *     GNU General Public License for more details.
 *
 *     You should have received a copy of the GNU General Public License
 *     along with this program.  If not, see <https://www.gnu.org/licenses/>.
 *
 *
 *     For more information about Musify, including how to contribute,
 *     please visit: https://github.com/gokadzev/Musify
 */

import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import 'package:musify/localization/app_localizations.dart';
import 'package:musify/main.dart';
import 'package:musify/models/position_data.dart';
import 'package:musify/services/android_auto_artwork_service.dart';
import 'package:musify/services/catalog_radio_service.dart';
import 'package:musify/services/common_services.dart';
import 'package:musify/services/data_manager.dart';
import 'package:musify/services/genre_radio_launch.dart';
import 'package:musify/services/listening_stats_service.dart';
import 'package:musify/services/local_audio_permission.dart';
import 'package:musify/services/local_audio_service.dart';
import 'package:musify/services/playback_diagnostics.dart';
import 'package:musify/services/playback_error_recovery.dart';
import 'package:musify/services/playlists_manager.dart';
import 'package:musify/services/settings_manager.dart';
import 'package:musify/services/song_radio_service.dart';
import 'package:musify/services/stream_requests.dart';
import 'package:musify/services/youtube_filter_advice.dart';
import 'package:musify/services/youtube_stream_policy.dart';
import 'package:musify/utilities/map_utils.dart';
import 'package:musify/utilities/media_duration.dart';
import 'package:musify/utilities/mediaitem.dart';
import 'package:musify/utilities/playlist_cover.dart';
import 'package:musify/utilities/queue_entry_utils.dart';
import 'package:musify/utilities/song_source.dart';
import 'package:rxdart/rxdart.dart';

part 'audio_service_car_radio.dart';
part 'audio_service_radio_launch.dart';

class MusifyAudioHandler extends BaseAudioHandler {
  MusifyAudioHandler({
    AudioPlayer? player,
    this.autoplayLoader,
    CatalogRadioProvider? carRadioProvider,
    MethodChannel? carRadioChannel,
  }) : _carRadioOverride = carRadioProvider,
       _carChannel =
           carRadioChannel ??
           (Platform.isAndroid
               ? const MethodChannel('com.danilo.musify/car_radio')
               : null) {
    _androidEqualizer = AndroidEqualizer();
    audioPlayer =
        player ??
        AudioPlayer(
          // Android applies request headers natively; no localhost HTTP proxy.
          useProxyForRequestHeaders: false,
          audioPipeline: AudioPipeline(
            androidAudioEffects: [_androidEqualizer],
          ),
          audioLoadConfiguration: const AudioLoadConfiguration(
            androidLoadControl: AndroidLoadControl(
              maxBufferDuration: Duration(seconds: 60),
              // Use the native 2.5s initial buffer; retain the existing rebuffer policy.
              bufferForPlaybackAfterRebufferDuration: Duration(seconds: 3),
            ),
          ),
        );

    _bindCarRadio();
    _setupEventSubscriptions();
    _setupMediaBrowserSubscriptions();
    _updatePlaybackState();

    audioPlayer.setAndroidAudioAttributes(
      const AndroidAudioAttributes(
        contentType: AndroidAudioContentType.music,
        usage: AndroidAudioUsage.media,
      ),
    );

    _initialize();
  }

  late final AndroidEqualizer _androidEqualizer;
  late final AudioPlayer audioPlayer;
  final Future<void> Function(String)? autoplayLoader;
  bool _equalizerInitialized = false;
  Future<bool>? _equalizerInitFuture;
  DateTime _equalizerRetryNotBefore = DateTime.fromMillisecondsSinceEpoch(0);

  Timer? _sleepTimer;
  Timer? _debounceTimer;
  Timer? _artworkPrecacheTimer;
  bool sleepTimerExpired = false;
  bool sleepTimerEndOfSong = false;

  final List<Map> _queueList = [];
  final List<Map> _originalQueueList = [];
  final List<Map> _historyList = [];
  final BehaviorSubject<List<Map>> _queueMapStream =
      BehaviorSubject<List<Map>>.seeded([]);
  final QueueEntryIdManager _queueEntryIds = QueueEntryIdManager();
  int _currentQueueIndex = 0;
  bool _songRadioActive = false;
  int _queueGeneration = 0;
  GenreRadioSession? _genreRadio;
  int _genreGeneration = -1;
  bool _genreEndNotified = false;
  int _catalogLaunchGeneration = -1;
  Future<void>? _genreRefill;
  void Function()? _onGenreEnd;
  final CatalogRadioProvider? _carRadioOverride;
  final MethodChannel? _carChannel;
  RadioRequest? _carSearch;
  RadioGenre? _carSearchingGenre;
  ({RadioGenre genre, int ticket})? _carRetry;
  int _carAttempt = DateTime.now().microsecondsSinceEpoch & 0x3fffffff;
  Future<void> _radioHandoff = Future.value();
  RadioRequest? _pendingRadioLaunch;
  RadioRequest? _stagedRadio;
  bool _resumeAfterRadioRollback = false;

  Future<List<Map>?> launchRadio(
    List<Map> songs, {
    GenreRadioSession? genre,
    RadioRequest? selection,
    bool Function()? isCurrent,
    void Function()? onGenreEnd,
  }) => _launchRadio(
    songs,
    genre: genre,
    selection: selection,
    isCurrent: isCurrent,
    onGenreEnd: onGenreEnd,
  );

  GenreRadioSession? get _activeGenreRadio {
    if (_genreRadio != null && _genreGeneration != _queueGeneration) {
      _genreRadio!.cancel();
      _genreRadio = null;
    }
    return _genreRadio;
  }

  /// New catalog sessions use the exact same queue/source path as song radio.
  /// The existing song-radio algorithm and active-source continuity stay intact.
  Future<bool> startCatalogRadio(
    List<Map> songs, {
    GenreRadioSession? genre,
    void Function()? onGenreEnd,
    int startIndex = 0,
  }) async {
    if (songs.isEmpty ||
        songs.length > 50 ||
        songs.any((s) => !canStartSongRadio(s)))
      return false;
    final generation = _queueGeneration + 1;
    _attachGenreRadio(genre, onGenreEnd);
    _catalogLaunchGeneration = generation;
    try {
      final success = await startSongRadio(songs, startIndex: startIndex);
      if (success) unawaited(_refillGenreIfNeeded());
      return success;
    } finally {
      if (_catalogLaunchGeneration == generation) _catalogLaunchGeneration = -1;
    }
  }

  void _attachGenreRadio(
    GenreRadioSession? genre,
    void Function()? onGenreEnd,
  ) {
    _genreRadio?.cancel();
    _genreRadio = genre;
    _genreGeneration = _queueGeneration + 1;
    _genreRefill = null;
    _genreEndNotified = false;
    _onGenreEnd = onGenreEnd;
  }

  bool isGenreRadioSession(GenreRadioSession session) =>
      identical(_activeGenreRadio, session) && !session.cancelled;

  Future<void> _refillGenreIfNeeded({bool force = false}) {
    final session = _activeGenreRadio;
    if (session == null ||
        offlineMode.value ||
        (!force && _queueList.length - _currentQueueIndex - 1 > 8))
      return Future.value();
    final pending = _genreRefill;
    if (pending != null) return pending;
    final generation = _queueGeneration;
    final work = () async {
      final batch = await session.refill();
      if (session.cancelled ||
          !identical(session, _activeGenreRadio) ||
          generation != _queueGeneration ||
          batch.isEmpty)
        return;
      session.remember(batch);
      _queueList.addAll(batch.map(_queueEntryIds.createSong));
      _originalQueueList
        ..clear()
        ..addAll(cloneMaps(_queueList));
      _updateQueueMediaItems();
    }();
    _genreRefill = work;
    return work.whenComplete(() {
      if (identical(_genreRefill, work)) _genreRefill = null;
    });
  }

  int _currentLoadingIndex = -1;
  int _currentLoadingTransitionId = -1;
  bool _isUpdatingState = false;
  bool _pendingPlaybackStateUpdate = false;
  bool _pendingForcedPlaybackStateUpdate = false;
  int _songTransitionCounter = 0;

  bool _completionEventPending = false;
  bool _completionHandlerLoadStarted = false;

  String? _lastError;
  bool _recoverRuntimeErrors = false;
  final _playbackErrorRecovery = PlaybackErrorRecovery();
  final _skippedPlaybackErrors = StreamController<void>.broadcast();

  Stream<void> get skippedPlaybackErrors => _skippedPlaybackErrors.stream;
  final _playbackHolds = StreamController<int>.broadcast();
  Stream<int> get playbackHolds => _playbackHolds.stream;
  ({int attempt, String entryId})? _heldPlayback;

  bool isPlaybackHeld(int attempt) =>
      _heldPlayback?.attempt == attempt &&
      attempt == _songTransitionCounter &&
      _currentQueueIndex >= 0 &&
      _currentQueueIndex < _queueList.length &&
      _heldPlayback?.entryId ==
          _queueEntryIds.ensureId(_queueList[_currentQueueIndex]);

  Future<void> retryHeldPlayback(int attempt) async {
    if (!isPlaybackHeld(attempt)) return;
    _heldPlayback = null;
    await _playFromQueue(_currentQueueIndex);
  }

  static const int _maxHistorySize = 50;
  static const int _queueLookahead = 3;
  static const int _maxConcurrentPreloads = 2;
  static const Duration _songTransitionTimeout = Duration(seconds: 30);
  static const Duration _debounceInterval = Duration(milliseconds: 150);
  static const Duration _positionDataThreshold = Duration(milliseconds: 250);
  static const Duration _playbackStateHeartbeat = Duration(seconds: 1);

  static const String _recentMediaIdPrefix = 'recent:';

  int _preloadGeneration = 0;
  final _preloads = <String, Future<void>>{};
  int? _retriedRuntimeAttempt;
  final Set<String> _preloadedYtIds = <String>{};

  late final Stream<PositionData> _positionDataStream =
      Rx.combineLatest3<Duration, Duration, Duration?, PositionData>(
        audioPlayer.positionStream,
        audioPlayer.bufferedPositionStream,
        audioPlayer.durationStream,
        (position, bufferedPosition, duration) =>
            PositionData(position, bufferedPosition, duration ?? Duration.zero),
      ).distinct((prev, curr) {
        return (prev.position - curr.position).abs() < _positionDataThreshold &&
            prev.duration == curr.duration &&
            (prev.bufferedPosition - curr.bufferedPosition).abs() <
                _positionDataThreshold;
      }).asBroadcastStream();

  Stream<PositionData> get positionDataStream => _positionDataStream;

  /// Read-only snapshot for lyrics opened while playback is already paused.
  PositionData get currentPositionData => PositionData(
    audioPlayer.position,
    audioPlayer.bufferedPosition,
    audioPlayer.duration ?? Duration.zero,
  );

  late final Stream<PlaybackState> _playbackStateStream = playbackState
      .distinct((prev, curr) {
        final prevPositionBucket =
            prev.updatePosition.inMilliseconds ~/
            _positionDataThreshold.inMilliseconds;
        final currPositionBucket =
            curr.updatePosition.inMilliseconds ~/
            _positionDataThreshold.inMilliseconds;
        return prev.playing == curr.playing &&
            prev.processingState == curr.processingState &&
            prev.queueIndex == curr.queueIndex &&
            prev.speed == curr.speed &&
            prevPositionBucket == currPositionBucket;
      })
      .asBroadcastStream();

  Stream<PlaybackState> get playbackStateStream => _playbackStateStream;

  List<MediaControl> _controls(bool playing) {
    final hasMultipleTracks = _queueList.length > 1;

    return [
      if (hasMultipleTracks)
        MediaControl.skipToPrevious
      else
        MediaControl.rewind,
      if (playing) MediaControl.pause else MediaControl.play,
      MediaControl.stop,
      if (hasMultipleTracks)
        MediaControl.skipToNext
      else
        MediaControl.fastForward,
    ];
  }

  final _processingStateMap = {
    ProcessingState.idle: AudioProcessingState.idle,
    ProcessingState.loading: AudioProcessingState.loading,
    ProcessingState.buffering: AudioProcessingState.buffering,
    ProcessingState.ready: AudioProcessingState.ready,
    ProcessingState.completed: AudioProcessingState.completed,
  };

  void _logStreamError(String message, Object error, StackTrace stackTrace) {
    logger.log(message, error: error, stackTrace: stackTrace);
  }

  void _setupEventSubscriptions() {
    audioPlayer.playbackEventStream
        .throttleTime(const Duration(milliseconds: 100))
        .listen(
          (event) {
            if (_lastError == null &&
                audioPlayer.playing &&
                audioPlayer.position >= const Duration(seconds: 1)) {
              _playbackErrorRecovery.markPlaybackProgress();
            }
            _updatePlaybackState();
          },
          onError: (Object error, StackTrace _) =>
              logger.audioEvent('player.event_error', error: error),
        );

    audioPlayer.errorStream.listen(
      (error) => _reportPlayerError(error, StackTrace.current),
      onError: _reportPlayerError,
    );

    audioPlayer.processingStateStream.distinct().listen(
      _handleProcessingStateChange,
      onError: (error, stackTrace) {
        _logStreamError('Processing state stream error', error, stackTrace);
      },
    );

    audioPlayer.durationStream.listen(
      (duration) {
        if (_currentQueueIndex < _queueList.length &&
            duration != null &&
            _playerSourceMatchesCurrentSong()) {
          _updateCurrentMediaItemWithDuration(
            duration,
            preserveLongerKnown: _currentPlayerSourceIsClipped(),
          );
        }
      },
      onError: (error, stackTrace) {
        _logStreamError('Duration stream error', error, stackTrace);
      },
    );

    audioPlayer.playerStateStream
        .distinct()
        .throttleTime(const Duration(milliseconds: 100))
        .listen(
          (state) {
            listeningStatsService.handlePlayerStateForListeningStats(
              state,
              currentSong: _playingSongForStats,
            );
            _debouncedStateUpdate();
          },
          onError: (error, stackTrace) {
            _logStreamError('Player state stream error', error, stackTrace);
          },
        );

    Rx.combineLatest2(
          audioPlayer.currentIndexStream.distinct(),
          audioPlayer.sequenceStateStream.distinct(),
          (index, sequence) => {'index': index, 'sequence': sequence},
        )
        .throttleTime(const Duration(milliseconds: 100))
        .listen(
          (_) => _debouncedStateUpdate(),
          onError: (error, stackTrace) {
            _logStreamError('Current index stream error', error, stackTrace);
          },
        );
  }

  void _debouncedStateUpdate() {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(_debounceInterval, () {
      if (!_isUpdatingState) {
        _updatePlaybackState();
      }
    });
  }

  void _hydrateQueueEntryIds() {
    _queueEntryIds
      ..ensureIds(_queueList)
      ..ensureIds(_originalQueueList);
  }

  MediaItem _getMediaItemForQueue(Map song) {
    return mapToMediaItem(song).copyWith(id: _queueEntryIds.ensureId(song));
  }

  List<MediaItem> _buildQueueMediaItems() =>
      _queueList.map(_getMediaItemForQueue).toList(growable: false);

  bool _playerSourceMatchesCurrentSong() {
    if (_currentQueueIndex < 0 || _currentQueueIndex >= _queueList.length) {
      return false;
    }

    final sourceTag = audioPlayer.sequenceState.currentSource?.tag;
    if (sourceTag is! MediaItem) return false;

    final sourceYtid = sourceTag.extras?['ytid']?.toString();
    final currentYtid = _queueList[_currentQueueIndex]['ytid']?.toString();
    if (sourceYtid != null &&
        sourceYtid.isNotEmpty &&
        currentYtid != null &&
        currentYtid.isNotEmpty) {
      return sourceYtid == currentYtid;
    }

    final currentId = _queueList[_currentQueueIndex]['id']?.toString();
    return currentId != null &&
        currentId.isNotEmpty &&
        sourceTag.id == currentId;
  }

  bool _currentPlayerSourceIsClipped() {
    // A clipped SponsorBlock child can report only its own duration. Keeping
    // the longer track metadata deliberately favors a stable full-track total
    // over briefly publishing a segment length in the system notification.
    return audioPlayer.sequenceState.currentSource is ClippingAudioSource;
  }

  bool _shouldUpdateDuration(Duration? currentDuration, Duration nextDuration) {
    return currentDuration == null ||
        !durationEquals(currentDuration, nextDuration);
  }

  bool _isCurrentMediaItemMatchingSong(
    MediaItem? currentItem,
    MediaItem currentQueueMediaItem,
    String? currentSongYtid,
  ) {
    if (currentItem == null) return false;

    if (currentItem.id == currentQueueMediaItem.id) {
      return true;
    }

    return currentSongYtid != null &&
        currentSongYtid.isNotEmpty &&
        currentItem.extras?['ytid']?.toString() == currentSongYtid;
  }

  void _updateCurrentMediaItemWithDuration(
    Duration duration, {
    bool preserveLongerKnown = false,
  }) {
    try {
      final queueIndex = _currentQueueIndex;
      if (queueIndex < 0 || queueIndex >= _queueList.length) return;

      final currentSong = _queueList[queueIndex];
      final currentMediaItem = _getMediaItemForQueue(currentSong);
      final currentSongYtid = currentSong['ytid']?.toString();
      final currentItem = mediaItem.valueOrNull;
      final isMatchingCurrentItem = _isCurrentMediaItemMatchingSong(
        currentItem,
        currentMediaItem,
        currentSongYtid,
      );

      final existingQueue = queue.valueOrNull;
      final queueItem =
          existingQueue != null && queueIndex < existingQueue.length
          ? existingQueue[queueIndex]
          : null;
      final storedDuration = readMediaDuration(currentSong['duration']);
      var stableDuration = storedDuration;
      if (isMatchingCurrentItem) {
        stableDuration = preferStableMediaDuration(
          stableDuration,
          currentItem?.duration,
          preserveLongerKnown: true,
        );
      }
      stableDuration = preferStableMediaDuration(
        stableDuration,
        queueItem?.duration,
        preserveLongerKnown: true,
      );
      stableDuration = preferStableMediaDuration(
        stableDuration,
        duration,
        preserveLongerKnown: preserveLongerKnown,
      );
      if (stableDuration == null) return;

      final durationSeconds = stableDuration.inSeconds;
      var queueMapChanged = false;
      if (_shouldUpdateDuration(storedDuration, stableDuration)) {
        currentSong['duration'] = durationSeconds;
        queueMapChanged = true;
      }
      final queueEntryId = _queueEntryIds.ensureId(currentSong);
      for (final originalSong in _originalQueueList) {
        if (_queueEntryIds.ensureId(originalSong) == queueEntryId) {
          if (_shouldUpdateDuration(
            readMediaDuration(originalSong['duration']),
            stableDuration,
          )) {
            originalSong['duration'] = durationSeconds;
          }
          break;
        }
      }

      var mediaItemChanged = false;
      if (currentItem != null &&
          isMatchingCurrentItem &&
          _shouldUpdateDuration(currentItem.duration, stableDuration)) {
        mediaItem.add(currentItem.copyWith(duration: stableDuration));
        mediaItemChanged = true;
      } else if (!isMatchingCurrentItem) {
        mediaItem.add(currentMediaItem.copyWith(duration: stableDuration));
        mediaItemChanged = true;
      }

      listeningStatsService.updateListeningSessionDuration(
        currentSongYtid,
        stableDuration,
      );

      if (existingQueue != null && queueIndex < existingQueue.length) {
        var publishedQueueChanged = false;
        if (_shouldUpdateDuration(queueItem?.duration, stableDuration)) {
          final updatedQueue = List<MediaItem>.from(existingQueue);
          updatedQueue[queueIndex] = queueItem!.copyWith(
            duration: stableDuration,
          );
          queue.add(updatedQueue);
          publishedQueueChanged = true;
        }
        if (queueMapChanged) {
          _queueMapStream.add(List.unmodifiable(_queueList));
        }
        if (mediaItemChanged || publishedQueueChanged) {
          _updatePlaybackState(force: true);
        }
        return;
      }

      final rebuiltQueue = _buildQueueMediaItems();
      if (queueIndex < rebuiltQueue.length) {
        rebuiltQueue[queueIndex] = rebuiltQueue[queueIndex].copyWith(
          duration: stableDuration,
        );
      }
      queue.add(rebuiltQueue);
      if (queueMapChanged) {
        _queueMapStream.add(List.unmodifiable(_queueList));
      }
      _updatePlaybackState(force: true);
    } catch (e, stackTrace) {
      logger.log(
        'Error updating media item with duration',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  void resetListeningStatsSession({
    bool countCurrentTick = false,
    bool flushStats = true,
  }) {
    listeningStatsService.finishListeningSession(
      countCurrentTick: countCurrentTick,
      flushStats: flushStats,
    );
  }

  // Shared links and direct loads may play outside the current queue.
  Map? get _playingSongForStats {
    final tag = audioPlayer.sequenceState.currentSource?.tag;
    if (tag is! MediaItem || tag.extras?['isRadio'] == true) return null;
    return _playerSourceMatchesCurrentSong()
        ? currentSong
        : mediaItemToMap(tag);
  }

  void startListeningStatsSessionIfNeeded() {
    listeningStatsService.startListeningSessionIfNeeded(
      currentSong: _playingSongForStats,
      isPlaying: audioPlayer.playing,
    );
  }

  Future<void> _initialize() async {
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());

      // Always set loop mode to off - we handle all repeating through _handleSongCompletion
      // This ensures ProcessingState.completed is always fired for song transitions
      await audioPlayer.setLoopMode(LoopMode.off);

      // Apply stored shuffle mode to audio player
      await audioPlayer.setShuffleModeEnabled(shuffleNotifier.value);

      // Initialize equalizer once at startup
      unawaited(_ensureEqualizerConfigured());
    } catch (e, stackTrace) {
      logger.log(
        'Error initializing audio session',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  Future<bool> _ensureEqualizerConfigured({bool force = false}) async {
    if (_equalizerInitialized) return true;

    final now = DateTime.now();
    if (!force && now.isBefore(_equalizerRetryNotBefore)) {
      return false;
    }

    if (!force && audioPlayer.audioSource == null) {
      return false;
    }

    final inFlight = _equalizerInitFuture;
    if (inFlight != null) {
      return inFlight;
    }

    _equalizerInitFuture = _configureEqualizer();
    try {
      return await _equalizerInitFuture!;
    } finally {
      _equalizerInitFuture = null;
    }
  }

  Future<bool> _configureEqualizer() async {
    try {
      final params = await _androidEqualizer.parameters.timeout(
        const Duration(seconds: 3),
      );

      final savedGains = equalizerBandGains.value;
      if (savedGains.isNotEmpty) {
        for (var i = 0; i < params.bands.length && i < savedGains.length; i++) {
          final clamped = savedGains[i].clamp(
            params.minDecibels,
            params.maxDecibels,
          );
          await params.bands[i].setGain(clamped);
        }
      }

      await _androidEqualizer.setEnabled(equalizerEnabled.value);
      _equalizerInitialized = true;
      _equalizerRetryNotBefore = DateTime.fromMillisecondsSinceEpoch(0);
      return true;
    } catch (e, stackTrace) {
      _equalizerRetryNotBefore = DateTime.now().add(
        const Duration(seconds: 10),
      );
      logger.log(
        'Equalizer initialization deferred',
        error: e,
        stackTrace: stackTrace,
      );
      return false;
    }
  }

  Future<AndroidEqualizerParameters?> getEqualizerParameters() async {
    final initialized = await _ensureEqualizerConfigured();
    if (!initialized) return null;
    try {
      return await _androidEqualizer.parameters.timeout(
        const Duration(seconds: 2),
      );
    } catch (e, stackTrace) {
      logger.log(
        'Failed to get equalizer parameters',
        error: e,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  Future<void> setEqualizerEnabled(bool enabled) async {
    final initialized = await _ensureEqualizerConfigured(force: true);
    if (!initialized) return;
    try {
      await _androidEqualizer.setEnabled(enabled);
      equalizerEnabled.value = enabled;
      unawaited(addOrUpdateData<bool>('settings', 'equalizerEnabled', enabled));
    } catch (e, stackTrace) {
      logger.log(
        'Failed to set equalizer enabled state',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> setEqualizerBandGain(int index, double gain) async {
    final initialized = await _ensureEqualizerConfigured(force: true);
    if (!initialized) return;

    try {
      final params = await _androidEqualizer.parameters;
      if (index < 0 || index >= params.bands.length) {
        return;
      }

      final clamped = gain.clamp(params.minDecibels, params.maxDecibels);
      await params.bands[index].setGain(clamped);

      final gains = params.bands.map((band) => band.gain).toList();
      equalizerBandGains.value = gains;
      unawaited(
        addOrUpdateData<List<double>>('settings', 'equalizerBandGains', gains),
      );
    } catch (e, stackTrace) {
      logger.log(
        'Failed to set equalizer band gain',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> resetEqualizerBands() async {
    final initialized = await _ensureEqualizerConfigured(force: true);
    if (!initialized) return;

    try {
      final params = await _androidEqualizer.parameters;
      for (final band in params.bands) {
        await band.setGain(0);
      }
      final gains = List<double>.filled(params.bands.length, 0);
      equalizerBandGains.value = gains;
      unawaited(
        addOrUpdateData<List<double>>('settings', 'equalizerBandGains', gains),
      );
    } catch (e, stackTrace) {
      logger.log(
        'Failed to reset equalizer bands',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  bool _hasSignificantPositionChange(
    Duration currentPosition,
    Duration lastUpdatePosition,
    DateTime lastUpdateTime,
    DateTime now,
    double speed,
  ) {
    final expectedPosition =
        lastUpdatePosition + (now.difference(lastUpdateTime)) * speed;
    return (currentPosition - expectedPosition).abs() >
        const Duration(milliseconds: 500);
  }

  void _updatePlaybackState({bool force = false}) {
    if (_stagedRadio != null) return;
    if (_isUpdatingState) {
      _pendingPlaybackStateUpdate = true;
      _pendingForcedPlaybackStateUpdate |= force;
      return;
    }

    _isUpdatingState = true;

    try {
      final now = DateTime.now();
      final currentPosition = audioPlayer.position;
      final isPlaying = audioPlayer.playing;
      final currentState = playbackState.valueOrNull;
      final newProcessingState =
          _processingStateMap[audioPlayer.processingState] ??
          AudioProcessingState.idle;
      final bufferedPosition = audioPlayer.bufferedPosition;

      final shouldEmitProgressTick =
          currentState != null &&
          isPlaying &&
          now.difference(currentState.updateTime) >= _playbackStateHeartbeat;
      final hasBufferedPositionChange =
          currentState == null ||
          (bufferedPosition - currentState.bufferedPosition).abs() >=
              const Duration(seconds: 1);

      final shouldUpdate =
          currentState == null ||
          currentState.playing != isPlaying ||
          currentState.processingState != newProcessingState ||
          currentState.queueIndex != _currentQueueIndex ||
          currentState.speed != audioPlayer.speed ||
          shouldEmitProgressTick ||
          hasBufferedPositionChange ||
          (_hasSignificantPositionChange(
            currentPosition,
            currentState.updatePosition,
            currentState.updateTime,
            now,
            currentState.speed,
          ));

      if (force || shouldUpdate) {
        playbackState.add(
          PlaybackState(
            controls: _controls(isPlaying),
            systemActions: const {
              MediaAction.seek,
              MediaAction.seekForward,
              MediaAction.seekBackward,
            },
            androidCompactActionIndices: const [0, 1, 3],
            processingState: newProcessingState,
            playing: isPlaying,
            updatePosition: currentPosition,
            bufferedPosition: bufferedPosition,
            speed: audioPlayer.speed,
            queueIndex:
                _currentQueueIndex >= 0 &&
                    _currentQueueIndex < _queueList.length
                ? _currentQueueIndex
                : null,
            updateTime: now,
          ),
        );
      }
    } catch (e, stackTrace) {
      logger.log(
        'Error updating playback state',
        error: e,
        stackTrace: stackTrace,
      );
    } finally {
      _isUpdatingState = false;
      if (_pendingPlaybackStateUpdate) {
        final forcePendingUpdate = _pendingForcedPlaybackStateUpdate;
        _pendingPlaybackStateUpdate = false;
        _pendingForcedPlaybackStateUpdate = false;
        _updatePlaybackState(force: forcePendingUpdate);
      }
    }
  }

  void _handleProcessingStateChange(ProcessingState state) {
    if (_stagedRadio != null) return;
    try {
      if (state == ProcessingState.completed) {
        if (sleepTimerEndOfSong) {
          sleepTimerExpired = true;
          sleepTimerEndOfSong = false;
          stop();
          sleepTimerNotifier.value = null;
          return;
        }

        listeningStatsService.finishListeningSession(
          countCurrentTick: true,
          wasPlaying: true,
        );

        if (!sleepTimerExpired && !_completionEventPending) {
          _completionEventPending = true;

          Future.microtask(() async {
            try {
              if (!sleepTimerExpired && _completionEventPending) {
                await _handleSongCompletion();
              }
            } finally {
              // Only reset if still marked as pending (another event didn't override)
              if (_completionEventPending) {
                _completionEventPending = false;
                _completionHandlerLoadStarted = false;
              }
              // else {
              //   logger.log(
              //     '[COMPLETION] Flag already false in finally block (was overridden)',
              //     null,
              //     null,
              //   );
              // }
            }
          });
        }
      } else if (state == ProcessingState.ready) {
        _completionEventPending = false;
        _completionHandlerLoadStarted = false;

        // Clear the expired flag so future song completions are not
        // blocked after a sleep timer fired in a previous session.
        // Do NOT touch sleepTimerEndOfSong here — 'ready' fires not
        // only for new songs but also on buffering recovery within the
        // same song, which would cancel an active "end of song" timer.
        sleepTimerExpired = false;
      }
    } catch (e, stackTrace) {
      logger.log(
        'Error handling processing state change',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  void _reportPlayerError(Object error, StackTrace stackTrace) {
    // A user changing tracks can interrupt an in-flight load; that is not an
    // unavailable track and must never skip the newly selected song.
    if (_stagedRadio != null || error is PlayerInterruptedException) return;
    logger.audioEvent(
      'player.failed',
      attempt: _songTransitionCounter,
      error: error,
    );
    if (_currentLoadingIndex == -1 && !_recoverRuntimeErrors) return;
    _lastError = error.toString();
    // Loading errors are handled after URL refresh/offline fallback finishes.
    if (_currentLoadingIndex == -1 && _playerSourceMatchesCurrentSong()) {
      unawaited(_recoverStreamOrSkip(error, _songTransitionCounter));
    }
  }

  Future<void> _recoverStreamOrSkip(Object error, int attempt) async {
    final song = _queueList[_currentQueueIndex];
    final id = song['ytid']?.toString();
    final source = audioPlayer.sequenceState.currentSource;
    if (id != null &&
        !isDeviceLocalSong(song) &&
        source is UriAudioSource &&
        source.uri.scheme == 'https' &&
        classifyStreamFailure(error) == PlaybackFailure.refused) {
      await discardRejectedStreamUrl(id, source.uri.toString());
    }
    if (_retriedRuntimeAttempt == attempt ||
        !isTemporaryStreamError(error) ||
        offlineMode.value ||
        isDeviceLocalSong(song) ||
        song['isLive'] == true ||
        id == null ||
        id.isEmpty ||
        source is! UriAudioSource ||
        source.uri.scheme != 'https') {
      return _handlePlaybackError(attempt: attempt, error: error);
    }
    // Reserve this transition before awaiting: native errors can arrive twice.
    _retriedRuntimeAttempt = attempt;
    logger.audioEvent('runtime.retry', id: id, attempt: attempt, error: error);
    _preloadGeneration++;
    _recoverRuntimeErrors = false;
    _currentLoadingIndex = _currentQueueIndex;
    _currentLoadingTransitionId = attempt;
    final position = audioPlayer.position;
    bool active() => !_isStaleTransition(attempt) && !offlineMode.value;
    try {
      // just_audio retains the playing intent after some source failures.
      // Clear it before replacing the source so a late load cannot auto-play.
      await audioPlayer.pause();
      if (!active()) return;
      await invalidateSongStreamCache(id);
      if (!active()) return;
      final url = await resolveOnlineUrl(
        song,
        demand: StreamDemand(active, allowRetry: false),
      );
      if (!active()) return;
      if (url != null) {
        final next = await buildAudioSource(song, url, false);
        if (!active()) return;
        if (next is UriAudioSource) {
          await audioPlayer
              .setAudioSource(next, initialPosition: position)
              .timeout(_songTransitionTimeout);
          if (!active()) return;
          _lastError = null;
          _currentLoadingIndex = -1;
          _currentLoadingTransitionId = -1;
          await _resumePlayback();
          if (attempt == _songTransitionCounter && audioPlayer.playing) {
            logger.audioEvent('runtime.resumed', id: id, attempt: attempt);
            _preloadUpcomingSongs();
          }
          return;
        }
      }
    } catch (e) {
      if (e is PlayerInterruptedException) return;
      error = e;
    } finally {
      if (!_isStaleTransition(attempt)) {
        _currentLoadingIndex = -1;
        _currentLoadingTransitionId = -1;
      }
    }
    if (attempt == _songTransitionCounter && !offlineMode.value) {
      logger.audioEvent(
        'runtime.failed',
        id: id,
        attempt: attempt,
        error: error,
      );
      await _handlePlaybackError(attempt: attempt, error: error);
    }
  }

  String? _nextErrorRecoveryEntryId() {
    if (hasNext)
      return _queueEntryIds.ensureId(_queueList[_currentQueueIndex + 1]);
    if (repeatNotifier.value == AudioServiceRepeatMode.all &&
        _queueList.isNotEmpty) {
      return _queueEntryIds.ensureId(_queueList.first);
    }
    return null;
  }

  Future<void> _handlePlaybackError({
    required int attempt,
    Object? error,
  }) async {
    if (attempt != _songTransitionCounter ||
        _currentQueueIndex < 0 ||
        _currentQueueIndex >= _queueList.length)
      return;

    // Only a terminal error of the active track, never background prefetch.
    final failedSong = _queueList[_currentQueueIndex];
    final failure = offlineMode.value || isDeviceLocalSong(failedSong)
        ? PlaybackFailure.track
        : classifyStreamFailure(error);
    youtubeFilterAdvice.report(
      'Stream non riproducibile',
      filtersEnabled: advancedYouTubeStreamFilters.value,
      online:
          failure == PlaybackFailure.track &&
          !isDeviceLocalSong(failedSong) &&
          !isSongAlreadyOffline(failedSong['ytid']) &&
          !offlineMode.value &&
          failedSong['isLive'] != true,
    );
    final entryId = _queueEntryIds.ensureId(_queueList[_currentQueueIndex]);
    final nextEntryId = _nextErrorRecoveryEntryId();
    void decision(String event) => logger.audioEvent(
      event,
      id: failedSong['ytid'],
      attempt: attempt,
      error: error,
      consecutive: _playbackErrorRecovery.temporaryFailures,
    );
    _recoverRuntimeErrors = false;
    try {
      await _playbackErrorRecovery.handle(
        attempt: attempt,
        failure: failure,
        onHold: () {
          decision(switch (failure) {
            PlaybackFailure.rateLimited => 'queue.rate_limit',
            PlaybackFailure.refused => 'queue.refused',
            _ => 'queue.hold',
          });
          _preloadGeneration++;
          _heldPlayback = (attempt: attempt, entryId: entryId);
          _playbackHolds.add(attempt);
        },
        entryId: entryId,
        nextEntryId: nextEntryId,
        isEnabled: () => skipUnplayableSongs.value,
        isCurrent: () =>
            attempt == _songTransitionCounter &&
            _currentQueueIndex >= 0 &&
            _currentQueueIndex < _queueList.length &&
            _queueEntryIds.ensureId(_queueList[_currentQueueIndex]) == entryId,
        pause: () async {
          await audioPlayer.pause();
          _updatePlaybackState(force: true);
        },
        onSkip: () {
          decision('queue.skip');
          _skippedPlaybackErrors.add(null);
        },
        skipToNext: () async {
          if (_nextErrorRecoveryEntryId() == nextEntryId) {
            await skipToNext(fromPlaybackError: true);
          }
        },
      );
    } catch (error, stackTrace) {
      logger.log(
        'Playback error recovery failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _handleSongCompletion() async {
    try {
      if (_playerSourceMatchesCurrentSong()) {
        _addToHistory(_queueList[_currentQueueIndex]);
      }

      // Determine what to play next based on queue position and repeat mode
      if (repeatNotifier.value == AudioServiceRepeatMode.one) {
        // Repeat single song - play current song again
        await playAgain();
      } else {
        // For all other cases (next song, repeat all, auto-play), skipToNext handles it
        await skipToNext();
      }
    } catch (e, stackTrace) {
      logger.log(
        'Error handling song completion',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _backgroundAddSongsToQueue() async {
    if (_catalogLaunchGeneration == _queueGeneration) return;
    if (_activeGenreRadio != null) {
      unawaited(_refillGenreIfNeeded());
      return;
    }
    // Fire and forget - this runs as a background task without blocking playback
    if (offlineMode.value || (_songRadioActive && hasNext)) return;
    final generation = _queueGeneration;

    // Use microtask to avoid blocking the current operation
    unawaited(
      Future.microtask(() async {
        try {
          // Only add songs if we're still playing
          if (!audioPlayer.playing || generation != _queueGeneration) {
            return;
          }

          final baseSong = _getCurrentSongForRecommendations();
          if (baseSong == null || isDeviceLocalSong(baseSong)) {
            return;
          }

          // Fetch similar songs silently in the background
          await (autoplayLoader ?? getSimilarSong)(baseSong['ytid']).timeout(
            const Duration(seconds: 10),
            onTimeout: () {
              logger.log('Background song fetch timed out');
            },
          );

          // If we got a recommendation, add it to the queue
          // But only if still playing (user might have paused during fetch)
          if (!audioPlayer.playing ||
              generation != _queueGeneration ||
              (_songRadioActive && hasNext)) {
            return;
          }

          if (nextRecommendedSong != null) {
            final songToAdd = nextRecommendedSong;
            nextRecommendedSong = null;
            await _insertRecommendedSong(songToAdd);
          }
        } catch (e, stackTrace) {
          logger.log(
            'Error in background song addition',
            error: e,
            stackTrace: stackTrace,
          );
        }
      }),
    );
  }

  Map? _getCurrentSongForRecommendations() {
    final currentMediaItem = mediaItem.valueOrNull;

    if (currentMediaItem == null || currentMediaItem.id.isEmpty) {
      logger.log('No current media item available');
      return null;
    }

    return mediaItemToMap(currentMediaItem);
  }

  void _addToHistory(Map song) {
    try {
      _historyList.insert(0, cloneMap(song));

      if (_historyList.length > _maxHistorySize) {
        _historyList.removeRange(_maxHistorySize, _historyList.length);
      }
    } catch (e, stackTrace) {
      logger.log('Error adding to history', error: e, stackTrace: stackTrace);
    }
  }

  Future<void> addToQueue(Map song, {bool playNext = false}) async {
    // An explicit user edit leaves the dedicated genre session.
    _genreRadio?.cancel();
    _genreRadio = null;
    try {
      if (song['ytid'] == null || song['ytid'].toString().isEmpty) {
        logger.log('Invalid song data for queue');
        return;
      }

      int insertIndex;

      if (playNext) {
        insertIndex = _currentQueueIndex + 1;
        if (insertIndex < 0) insertIndex = 0;
        if (insertIndex > _queueList.length) {
          insertIndex = _queueList.length;
        }
      } else {
        insertIndex = _queueList.length;
      }

      final queueSong = _queueEntryIds.createSong(song);
      queueSong['isManuallyAdded'] = true;
      _queueList.insert(insertIndex, queueSong);

      if (_currentQueueIndex < 0) {
        _currentQueueIndex = 0;
      }

      _updateQueueMediaItems();
      _cleanupOldPreloadedSongs();

      if (!audioPlayer.playing && _queueList.length == 1) {
        await _playFromQueue(0);
      }
    } catch (e, stackTrace) {
      logger.log('Error adding to queue', error: e, stackTrace: stackTrace);
    }
  }

  Future<void> _insertRecommendedSong(Map song) async {
    try {
      if (song['ytid'] == null || song['ytid'].toString().isEmpty) {
        logger.log('Invalid recommended song data for queue');
        return;
      }

      final insertIndex = _queueList.length;
      final shouldPlayInsertedSong =
          playNextSongAutomatically.value &&
          !sleepTimerExpired &&
          _currentLoadingIndex == -1 &&
          audioPlayer.processingState == ProcessingState.completed &&
          _queueList.isNotEmpty &&
          _currentQueueIndex == _queueList.length - 1;
      final queueSong = _queueEntryIds.createSong(song);
      queueSong['isAutoPicked'] = true;
      _queueList.insert(insertIndex, queueSong);

      if (_currentQueueIndex < 0) {
        _currentQueueIndex = 0;
      }

      _updateQueueMediaItems();
      _cleanupOldPreloadedSongs();

      if (shouldPlayInsertedSong) {
        await _playFromQueue(insertIndex);
      } else if (!audioPlayer.playing && _queueList.length == 1) {
        await _playFromQueue(0);
      }
    } catch (e, stackTrace) {
      logger.log(
        'Error inserting recommended song',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  void _cleanupOldPreloadedSongs() {
    Future.microtask(() async {
      try {
        final queueYtIds = _queueList
            .map((song) => song['ytid']?.toString())
            .where((ytid) => ytid != null)
            .toSet();

        final oldPreloadedSongs = _preloadedYtIds
            .where((ytid) => !queueYtIds.contains(ytid))
            .toList();

        for (final ytid in oldPreloadedSongs) {
          _preloadedYtIds.remove(ytid);
        }
      } catch (e, stackTrace) {
        logger.log(
          'Error cleaning up preloaded songs',
          error: e,
          stackTrace: stackTrace,
        );
      }
    });
  }

  Future<void> addPlaylistToQueue(
    List<Map> songs, {
    bool replace = false,
    int? startIndex,
  }) async {
    try {
      final manuallyAddedSongs = replace ? _getUnplayedManualSongs() : <Map>[];
      if (replace) {
        _songRadioActive = false;
        _queueGeneration++;
        _playbackErrorRecovery.reset();
        _queueList.clear();
        _originalQueueList.clear();
        _currentQueueIndex = 0;
        _currentLoadingIndex = -1;
        _currentLoadingTransitionId = -1;
        _resetPreloadingState();
        shuffleNotifier.value = false;
        unawaited(Hive.box('settings').put('shuffleEnabled', false));
        await audioPlayer.setShuffleModeEnabled(false);
      }

      int? targetQueueIndex;

      for (var i = 0; i < songs.length; i++) {
        final song = songs[i];
        if (song['ytid'] != null && song['ytid'].toString().isNotEmpty) {
          _queueList.add(_queueEntryIds.createSong(song));

          if (replace && startIndex == i) {
            targetQueueIndex = _queueList.length - 1;
          }
        }
      }

      if (replace && manuallyAddedSongs.isNotEmpty) {
        // Always insert after the starting song index
        final insertIndex = (targetQueueIndex ?? 0) + 1;
        final safeInsertIndex = insertIndex > _queueList.length
            ? _queueList.length
            : insertIndex;
        _queueList.insertAll(safeInsertIndex, manuallyAddedSongs);
      }

      _hydrateQueueEntryIds();
      _updateQueueMediaItems();

      if (targetQueueIndex != null) {
        await _playFromQueue(targetQueueIndex);
      } else if (startIndex != null &&
          startIndex < _queueList.length &&
          !replace) {
        await _playFromQueue(startIndex);
      } else if (replace && _queueList.isNotEmpty) {
        await _playFromQueue(0);
      }
    } catch (e, stackTrace) {
      logger.log(
        'Error adding playlist to queue',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> removeFromQueue(int index) async {
    try {
      if (index < 0 || index >= _queueList.length) return;

      final removedSong = _queueList[index];
      final removedQueueEntryId = _queueEntryIds.ensureId(removedSong);
      _queueList.removeAt(index);

      if (shuffleNotifier.value && _originalQueueList.isNotEmpty) {
        _originalQueueList.removeWhere(
          (s) => _queueEntryIds.ensureId(s) == removedQueueEntryId,
        );
      }

      if (index == _currentLoadingIndex) {
        _currentLoadingIndex = -1;
        _currentLoadingTransitionId = -1;
      } else if (index < _currentLoadingIndex) {
        _currentLoadingIndex--;
      }

      if (index < _currentQueueIndex) {
        _currentQueueIndex--;
      } else if (index == _currentQueueIndex) {
        if (_queueList.isEmpty) {
          await stop();
        } else {
          if (_currentQueueIndex >= _queueList.length) {
            _currentQueueIndex = _queueList.length - 1;
          }
          await _playFromQueue(_currentQueueIndex);
        }
      }

      _hydrateQueueEntryIds();
      _updateQueueMediaItems();
    } catch (e, stackTrace) {
      logger.log('Error removing from queue', error: e, stackTrace: stackTrace);
    }
  }

  Future<void> reorderQueue(int oldIndex, int newIndex) async {
    try {
      _queueEntryIds.ensureIds(_queueList);

      if (oldIndex < 0 ||
          oldIndex >= _queueList.length ||
          newIndex < 0 ||
          newIndex > _queueList.length - 1) {
        return;
      }

      final song = _queueList.removeAt(oldIndex);
      _queueList.insert(newIndex, song);

      if (oldIndex == _currentQueueIndex) {
        _currentQueueIndex = newIndex;
      } else if (oldIndex < _currentQueueIndex &&
          newIndex >= _currentQueueIndex) {
        _currentQueueIndex--;
      } else if (oldIndex > _currentQueueIndex &&
          newIndex <= _currentQueueIndex) {
        _currentQueueIndex++;
      }

      // Also update _currentLoadingIndex if the currently-loading song is being reordered
      if (oldIndex == _currentLoadingIndex) {
        _currentLoadingIndex = newIndex;
      } else if (oldIndex < _currentLoadingIndex &&
          newIndex >= _currentLoadingIndex) {
        _currentLoadingIndex--;
      } else if (oldIndex > _currentLoadingIndex &&
          newIndex <= _currentLoadingIndex) {
        _currentLoadingIndex++;
      }

      _updateQueueMediaItems();
    } catch (e, stackTrace) {
      logger.log('Error reordering queue', error: e, stackTrace: stackTrace);
    }
  }

  Future<void> reorderQueueById(String queueEntryId, int targetIndex) async {
    try {
      _queueEntryIds.ensureIds(_queueList);

      final oldIndex = _queueList.indexWhere(
        (s) => _queueEntryIds.ensureId(s) == queueEntryId,
      );
      if (oldIndex == -1) return;

      // Clamp target index to valid range (allow insert at end)
      if (targetIndex < 0) targetIndex = 0;
      if (targetIndex > _queueList.length) targetIndex = _queueList.length;

      final song = _queueList.removeAt(oldIndex);
      var newIndex = targetIndex;
      if (newIndex > _queueList.length) newIndex = _queueList.length;
      _queueList.insert(newIndex, song);

      if (oldIndex == _currentQueueIndex) {
        _currentQueueIndex = newIndex;
      } else if (oldIndex < _currentQueueIndex &&
          newIndex >= _currentQueueIndex) {
        _currentQueueIndex--;
      } else if (oldIndex > _currentQueueIndex &&
          newIndex <= _currentQueueIndex) {
        _currentQueueIndex++;
      }

      if (oldIndex == _currentLoadingIndex) {
        _currentLoadingIndex = newIndex;
      } else if (oldIndex < _currentLoadingIndex &&
          newIndex >= _currentLoadingIndex) {
        _currentLoadingIndex--;
      } else if (oldIndex > _currentLoadingIndex &&
          newIndex <= _currentLoadingIndex) {
        _currentLoadingIndex++;
      }

      _updateQueueMediaItems();
    } catch (e, stackTrace) {
      logger.log(
        'Error reordering queue by id',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  void clearQueue() {
    try {
      _songRadioActive = false;
      _queueGeneration++;
      final currentSong =
          _currentQueueIndex >= 0 && _currentQueueIndex < _queueList.length
          ? cloneMap(_queueList[_currentQueueIndex])
          : null;

      _queueList.clear();
      _originalQueueList.clear();

      if (currentSong != null) {
        _queueList.add(currentSong);
        _originalQueueList.add(cloneMap(currentSong));
      }

      _currentQueueIndex = 0;
      _currentLoadingIndex = -1;
      _currentLoadingTransitionId = -1;
      _resetPreloadingState();
      _updateQueueMediaItems();
      _updatePlaybackState();
    } catch (e, stackTrace) {
      logger.log('Error clearing queue', error: e, stackTrace: stackTrace);
    }
  }

  void _updateQueueMediaItems() {
    try {
      _queueEntryIds.ensureIds(_queueList);

      final mediaItems = _buildQueueMediaItems();
      queue.add(mediaItems);

      _queueMapStream.add(List.unmodifiable(_queueList));

      if (_currentQueueIndex < mediaItems.length) {
        final currentMediaItem = mediaItems[_currentQueueIndex];
        mediaItem.add(currentMediaItem);
      }
    } catch (e, stackTrace) {
      logger.log(
        'Error updating queue media items',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  void _emitOptimisticLoadingState({
    Map? song,
    int? queueIndex,
    bool includeMediaItem = false,
    String? mediaId,
  }) {
    try {
      if (includeMediaItem && song != null) {
        var immediateMediaItem = mapToMediaItem(song);
        if (mediaId != null) {
          immediateMediaItem = immediateMediaItem.copyWith(id: mediaId);
        }
        Future.microtask(() {
          mediaItem.add(immediateMediaItem);
        });
      }

      playbackState.add(
        PlaybackState(
          controls: [
            MediaControl.skipToPrevious,
            MediaControl.pause,
            MediaControl.stop,
            MediaControl.skipToNext,
          ],
          systemActions: const {
            MediaAction.seek,
            MediaAction.seekForward,
            MediaAction.seekBackward,
          },
          androidCompactActionIndices: const [0, 1, 3],
          processingState: AudioProcessingState.loading,
          queueIndex:
              queueIndex ??
              (_currentQueueIndex < _queueList.length
                  ? _currentQueueIndex
                  : null),
          updateTime: DateTime.now(),
        ),
      );
    } catch (e, stackTrace) {
      logger.log(
        'Error emitting optimistic loading state',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _playFromQueue(int index) async {
    if (index < 0 || index >= _queueList.length) {
      logger.log('Invalid queue index: $index');
      return;
    }

    // If already loading any song, skip the request
    // UNLESS we're in the middle of handling a completion event (allow one load attempt)
    if (_currentLoadingIndex == index && !_completionEventPending) {
      return;
    }

    if (_currentLoadingIndex >= 0 &&
        _completionEventPending &&
        !_completionHandlerLoadStarted) {
      _completionHandlerLoadStarted = true;
    } else if (_currentLoadingIndex >= 0 &&
        _completionEventPending &&
        _completionHandlerLoadStarted) {
      return;
    }

    // Retire pending lookahead work; existing lookups stay available to play.
    _heldPlayback = null;
    _preloadGeneration++;
    // Start new transition
    _songTransitionCounter++;
    final currentTransitionId = _songTransitionCounter;
    _currentLoadingIndex = index;
    _currentLoadingTransitionId = currentTransitionId;
    var failed = false;
    Object? terminalError;

    try {
      _currentQueueIndex = index;

      final currentSong = _queueList[_currentQueueIndex];
      final currentMediaItem = _getMediaItemForQueue(currentSong);
      final uniqueId = currentMediaItem.id;

      await Future.microtask(() {
        if (!_isStaleTransition(currentTransitionId))
          mediaItem.add(currentMediaItem);
      });
      if (_isStaleTransition(currentTransitionId)) return;

      _emitOptimisticLoadingState(
        queueIndex: _currentQueueIndex,
        mediaId: uniqueId,
      );

      final success = await playSong(
        currentSong,
        mediaId: uniqueId,
        transitionId: currentTransitionId,
      );

      // Only process result if this is still the current transition
      if (currentTransitionId == _currentLoadingTransitionId) {
        if (success && _lastError == null) {
          _preloadUpcomingSongs();
          unawaited(_refillGenreIfNeeded());
          // Trigger background song addition if auto-play is enabled
          if (playNextSongAutomatically.value) {
            unawaited(_backgroundAddSongsToQueue());
          }
        } else {
          failed = true;
        }
      }
    } catch (e) {
      logger.audioEvent('queue.failed', attempt: currentTransitionId, error: e);
      if (e is! PlayerInterruptedException) {
        terminalError = e;
        _lastError = e.toString();
        failed = true;
      }
    } finally {
      // Only reset if this is still the transition that started it
      if (currentTransitionId == _currentLoadingTransitionId) {
        _currentLoadingIndex = -1;
        _currentLoadingTransitionId = -1;
      }
    }
    if (failed)
      await _handlePlaybackError(
        attempt: currentTransitionId,
        error: terminalError,
      );
  }

  void _preloadUpcomingSongs() {
    final generation = ++_preloadGeneration;
    unawaited(_fillPreloadWindow(generation));
  }

  Future<void> _fillPreloadWindow(int generation) async {
    try {
      for (var offset = 1; offset <= _queueLookahead; offset++) {
        while (_preloads.length >= _maxConcurrentPreloads) {
          await Future.any(_preloads.values.toList());
          if (generation != _preloadGeneration) return;
        }
        if (generation != _preloadGeneration || offlineMode.value) return;
        final index = _currentQueueIndex + offset;
        if (index >= _queueList.length) return;
        final song = _queueList[index];
        final id = song['ytid']?.toString();
        if (id == null ||
            id.isEmpty ||
            isDeviceLocalSong(song) ||
            song['isLive'] == true ||
            isSongAlreadyOffline(id) ||
            _preloadedYtIds.contains(id) ||
            _preloads.containsKey(id))
          continue;
        _preloads[id] = _preloadSingleSongControlled(song, id, generation);
      }
    } catch (e) {
      logger.audioEvent('preload.window_failed', error: e);
    }
  }

  Future<void> _preloadSingleSongControlled(
    Map song,
    String id,
    int generation,
  ) async {
    try {
      // Hold the slot for the actual lookup. Playback joins it without waiting
      // for a free preload slot, even after the former 8-second cutoff.
      final url = await resolveOnlineUrl(
        song,
        demand: StreamDemand(
          () => generation == _preloadGeneration && !offlineMode.value,
        ),
      );
      if (generation == _preloadGeneration && url != null && url.isNotEmpty) {
        _preloadedYtIds.add(id);
      }
      if (url == null || url.isEmpty)
        logger.audioEvent('preload.empty', id: id);
    } catch (e) {
      logger.audioEvent('preload.failed', id: id, error: e);
    } finally {
      unawaited(_preloads.remove(id));
    }
  }

  Stream<List<Map>> get queueAsMapStream => _queueMapStream.stream;

  /// Radio replaces future entries, never the active source of the same song.
  /// In particular there is no position threshold, seek, pause or play in that
  /// branch: starting a radio at 0:01 is as seamless as starting it at 2:00.
  Future<bool> startSongRadio(List<Map> songs, {int startIndex = 0}) async {
    if (songs.isEmpty ||
        songs.length > 50 ||
        startIndex < 0 ||
        startIndex >= songs.length ||
        songs.any((song) => !canStartSongRadio(song)))
      return false;
    final target = songs[startIndex];
    final activeSource = audioPlayer.sequenceState.currentSource?.tag;
    final preserveSource =
        audioPlayer.playing &&
        audioPlayer.processingState != ProcessingState.completed &&
        activeSource is MediaItem &&
        mediaItemMatchesSong(activeSource, target);
    final sameQueueEntry = songIdentity(currentSong) == songIdentity(target);
    final playingEntry = !preserveSource
        ? null
        : sameQueueEntry
        ? currentSong
        : {
            ...target,
            ...mediaItemToMap(activeSource),
            'queueEntryId': activeSource.id,
          };
    final nextQueue = [
      for (final (index, song) in songs.indexed)
        if (index == startIndex && playingEntry != null)
          playingEntry
        else
          _queueEntryIds.createSong(song),
    ];
    _replaceSongRadioQueue(
      nextQueue,
      startIndex,
      preserveSource: preserveSource,
      sameQueueEntry: sameQueueEntry,
    );
    if (preserveSource) {
      _updatePlaybackState();
      _preloadUpcomingSongs();
      return true;
    }
    await _playFromQueue(startIndex);
    return _lastError == null;
  }

  void _replaceSongRadioQueue(
    List<Map> nextQueue,
    int startIndex, {
    required bool preserveSource,
    required bool sameQueueEntry,
  }) {
    _queueGeneration++;
    _songRadioActive = true;
    _playbackErrorRecovery.reset();
    // Discard any old in-flight loader's right to update the new queue.
    if (!preserveSource || !sameQueueEntry) {
      _songTransitionCounter++;
      _currentLoadingIndex = -1;
      _currentLoadingTransitionId = -1;
    } else if (_currentLoadingIndex >= 0) {
      // Playback can start before its async handoff finishes. Keep that
      // transition valid, only remapping its entry to the new queue.
      _currentLoadingIndex = startIndex;
    }
    _queueList
      ..clear()
      ..addAll(nextQueue);
    _originalQueueList
      ..clear()
      ..addAll(cloneMaps(_queueList));
    _currentQueueIndex = startIndex;
    shuffleNotifier.value = false;
    unawaited(Hive.box('settings').put('shuffleEnabled', false));
    _resetPreloadingState();
    _updateQueueMediaItems();
  }

  int get currentQueueIndex => _currentQueueIndex;
  Map? get currentSong =>
      _currentQueueIndex >= 0 && _currentQueueIndex < _queueList.length
      ? _queueList[_currentQueueIndex]
      : null;

  bool get hasNext => _currentQueueIndex < _queueList.length - 1;

  bool get hasPrevious =>
      _currentQueueIndex > 0 || _wrapsToLastSong || _historyList.isNotEmpty;

  bool get _wrapsToLastSong =>
      _currentQueueIndex == 0 &&
      repeatNotifier.value == AudioServiceRepeatMode.all &&
      _queueList.length > 1;

  String _recentMediaId(String ytid) => '$_recentMediaIdPrefix$ytid';

  String? _ytidFromMediaId(String mediaId) {
    if (mediaId.startsWith(_recentMediaIdPrefix)) {
      return mediaId.substring(_recentMediaIdPrefix.length);
    }
    // Browse-tree ids carry their container; only the trailing token is a ytid,
    // and for the queue it is a queue entry id that no lookup will match.
    final song = _parseSongMediaId(mediaId);
    if (song != null) {
      return song.container == _rootQueue ? null : song.token;
    }
    return mediaId.isEmpty ? null : mediaId;
  }

  String? _songYtid(Map song) {
    final ytid = song['ytid']?.toString();
    return ytid == null || ytid.isEmpty ? null : ytid;
  }

  Map? _firstPlayableSong(Iterable songs) {
    for (final song in songs.whereType<Map>()) {
      if (_songYtid(song) != null) {
        return song;
      }
    }
    return null;
  }

  Map? _findSongInList(Iterable songs, String ytid) {
    for (final song in songs.whereType<Map>()) {
      if (_songYtid(song) == ytid) {
        return song;
      }
    }
    return null;
  }

  Map? _findSongByYtid(String? ytid) {
    if (ytid == null || ytid.isEmpty) return null;

    final activeSong = currentSong;
    if (activeSong?['ytid']?.toString() == ytid) {
      return activeSong;
    }

    for (final source in [
      _queueList,
      userRecentlyPlayed.value,
      userOfflineSongs.value,
      userLikedSongsList.value,
      localAudioService.localSongs.value,
    ]) {
      final song = _findSongInList(source, ytid);
      if (song != null) return song;
    }

    return null;
  }

  Map? _latestResumableSong() {
    final activeSong = currentSong;
    if (activeSong != null && _songYtid(activeSong) != null) {
      return activeSong;
    }

    final activeMediaItem = mediaItem.valueOrNull;
    final activeYtid = activeMediaItem?.extras?['ytid']?.toString();
    final activeMediaSong = _findSongByYtid(activeYtid);
    if (activeMediaSong != null) return activeMediaSong;
    if (activeYtid != null &&
        activeYtid.isNotEmpty &&
        activeMediaItem != null) {
      return mediaItemToMap(activeMediaItem);
    }

    return _firstPlayableSong(userRecentlyPlayed.value) ??
        _firstPlayableSong(localAudioService.localSongs.value) ??
        _firstPlayableSong(userOfflineSongs.value) ??
        _firstPlayableSong(userLikedSongsList.value);
  }

  Map<String, dynamic>? _normaliseResumableSong(Map song) {
    final ytid = _songYtid(song);
    if (ytid == null) return null;

    final normalised = cloneMap(song);
    normalised['id'] = ytid;
    normalised['ytid'] = ytid;
    normalised['highResImage'] ??=
        normalised['image'] ?? normalised['lowResImage'] ?? '';
    normalised['lowResImage'] ??= normalised['highResImage'];
    normalised['isLive'] ??= false;
    return normalised;
  }

  MediaItem? _mediaItemForResumption(Map song) {
    final normalisedSong = _normaliseResumableSong(song);
    if (normalisedSong == null) return null;

    final ytid = normalisedSong['ytid'].toString();
    final artist = normalisedSong['artist']?.toString().trim() ?? '';
    return mapToMediaItem(normalisedSong).copyWith(
      id: _recentMediaId(ytid),
      displayTitle: normalisedSong['title']?.toString(),
      displaySubtitle: artist.isEmpty ? 'Musify' : artist,
    );
  }

  Future<void> _playResumableSong(Map song) async {
    final normalisedSong = _normaliseResumableSong(song);
    if (normalisedSong == null) return;

    await playPlaylistSong(
      playlist: {
        'title': 'Musify',
        'source': 'system-recent',
        'list': [normalisedSong],
      },
      songIndex: 0,
    );
  }

  // Android Auto / MediaBrowserService

  static const _rootLiked = 'liked_songs';
  static const _rootOffline = 'offline_songs';
  static const _rootLocal = 'local_songs';
  static const _rootRecent = 'recently_played';
  static const _rootQueue = 'current_queue';
  static const _rootPlaylists = 'playlists';
  static const _rootSearch = 'search_results';

  static const String _songMediaIdPrefix = 'song:';
  static const String _playlistMediaIdPrefix = 'playlist:';
  static const int _maxSearchResults = 30;
  static const Duration _browserFetchTimeout = Duration(seconds: 8);
  static final Uri _carDefaultArtwork = Uri.parse(
    'android.resource://${androidAutoArtworkAuthority.replaceFirst('.androidauto.artwork', '')}'
    '/drawable/ic_car_attribution',
  );

  List<Map> _lastSearchResults = const [];

  final Map<String, BehaviorSubject<Map<String, dynamic>>> _childrenSubjects =
      {};

  String _songMediaId(String containerId, String token) =>
      '$_songMediaIdPrefix$containerId:${Uri.encodeComponent(token)}';

  ({String container, String token})? _parseSongMediaId(String mediaId) {
    if (!mediaId.startsWith(_songMediaIdPrefix)) return null;
    final body = mediaId.substring(_songMediaIdPrefix.length);
    final separator = body.lastIndexOf(':');
    if (separator <= 0 || separator >= body.length - 1) return null;
    return (
      container: body.substring(0, separator),
      token: Uri.decodeComponent(body.substring(separator + 1)),
    );
  }

  String _playlistMediaId(String source, String id) =>
      '$_playlistMediaIdPrefix$source:$id';

  ({String source, String id})? _parsePlaylistMediaId(String mediaId) {
    if (!mediaId.startsWith(_playlistMediaIdPrefix)) return null;
    final body = mediaId.substring(_playlistMediaIdPrefix.length);
    final separator = body.indexOf(':');
    if (separator <= 0 || separator >= body.length - 1) return null;
    return (
      source: body.substring(0, separator),
      id: body.substring(separator + 1),
    );
  }

  String? _songToken(Map song, String containerId) => containerId == _rootQueue
      ? _queueEntryIds.ensureId(song)
      : _songYtid(song);

  int _indexOfSongToken(List<Map> songs, String containerId, String token) =>
      songs.indexWhere((song) => _songToken(song, containerId) == token);

  // Browse tree

  MediaItem _browsableCategory(
    String id,
    String title, {
    int playableHint = AndroidContentStyle.listItemHintValue,
  }) => MediaItem(
    id: id,
    title: title,
    playable: false,
    artUri: _carDefaultArtwork,
    extras: {
      'isBrowsable': true,
      AndroidContentStyle.browsableHintKey: playableHint,
      AndroidContentStyle.playableHintKey: playableHint,
    },
  );

  Future<Uri> _carArtwork(Uri? candidate, {bool precache = false}) async =>
      await androidAutoArtworkService.prepareSingle(
        candidate?.toString(),
        precache: precache,
      ) ??
      _carDefaultArtwork;

  Future<MediaItem?> _browsableSong(
    Map song,
    String containerId, {
    bool precacheArtwork = false,
  }) async {
    final token = _songToken(song, containerId);
    if (token == null || token.isEmpty) return null;

    final normalised = _normaliseResumableSong(song);
    if (normalised == null) return null;

    final artist = normalised['artist']?.toString().trim() ?? '';
    final item = mapToMediaItem(normalised);
    return compactMediaItemForBrowse(
      item,
      id: _songMediaId(containerId, token),
      artUri: await _carArtwork(item.artUri, precache: precacheArtwork),
      displaySubtitle: artist.isEmpty ? 'Musify' : artist,
    );
  }

  Future<List<MediaItem>> _browsableSongs(
    Iterable songs,
    String containerId,
  ) async {
    final typedSongs = songs.whereType<Map>().toList(growable: false);
    final resolved = await Future.wait(
      List.generate(
        typedSongs.length,
        (index) => _browsableSong(
          typedSongs[index],
          containerId,
          precacheArtwork: index < 24,
        ),
      ),
    );
    return resolved.whereType<MediaItem>().toList(growable: false);
  }

  List<MediaItem> _emptyCategory(String parentMediaId, String message) => [
    MediaItem(
      id: '$parentMediaId:__empty__',
      title: message,
      playable: false,
      artUri: _carDefaultArtwork,
      extras: const {'isBrowsable': false},
    ),
  ];

  String? _emptyCategoryMessage(String parentMediaId) {
    switch (parentMediaId) {
      case _rootQueue:
        return 'Nothing in the queue yet';
      case _rootLiked:
        return 'No liked songs yet';
      case _rootOffline:
        return 'Nothing downloaded yet';
      case _rootLocal:
        return localAudioService.permissionState.value ==
                LocalAudioPermissionState.granted
            ? _carText(
                'Nessun brano locale importato',
                'No local music imported yet',
              )
            : _carText(
                'Consenti l’accesso alla musica dal telefono',
                'Grant music access on your phone',
              );
      case _rootRecent:
        return 'Nothing played yet';
      case _rootPlaylists:
        return _carText('Nessuna playlist', 'No playlists yet');
    }
    return _parsePlaylistMediaId(parentMediaId) == null
        ? null
        : _carText('Questa playlist è vuota', 'This playlist is empty');
  }

  String _carText(String italian, String english) =>
      Platform.localeName.toLowerCase().startsWith('it') ? italian : english;

  List<Map> _browsablePlaylists() => getUserCustomPlaylists();

  String _playlistSource(Map playlist) =>
      playlist['source']?.toString() ?? 'user-created';

  String? _playlistIdOf(Map playlist) {
    final id = (playlist['ytid'] ?? playlist['id'])?.toString();
    return id == null || id.isEmpty ? null : id;
  }

  String? _songArtworkSource(Map song) {
    for (final key in ['artworkPath', 'highResImage', 'image', 'lowResImage']) {
      final value = song[key]?.toString().trim();
      if (value != null && value.isNotEmpty) return value;
    }
    return null;
  }

  List<String?> _playlistArtworkSources(Map playlist) {
    final customImage = playlist['image']?.toString().trim();
    if (customImage != null && customImage.isNotEmpty) return [customImage];
    return generatedPlaylistCoverSongs(playlist)
        .map(_songArtworkSource)
        .toList(growable: false);
  }

  Future<MediaItem> _playlistMediaItem(
    Map playlist,
    String id, {
    bool precacheArtwork = false,
  }) async {
    final artwork = await androidAutoArtworkService.prepareMosaic(
      _playlistArtworkSources(playlist),
      precache: precacheArtwork,
    );
    return MediaItem(
      id: _playlistMediaId(_playlistSource(playlist), id),
      title: playlist['title']?.toString() ?? 'Playlist',
      playable: false,
      artUri: artwork ?? _carDefaultArtwork,
      extras: const {
        'isBrowsable': true,
        AndroidContentStyle.browsableHintKey:
            AndroidContentStyle.gridItemHintValue,
        AndroidContentStyle.playableHintKey:
            AndroidContentStyle.listItemHintValue,
      },
    );
  }

  Future<List<MediaItem>> _playlistChildren() async {
    final playlists = _browsablePlaylists();
    final pending = <Future<MediaItem>>[];
    for (var index = 0; index < playlists.length; index++) {
      final playlist = playlists[index];
      final id = _playlistIdOf(playlist);
      if (id != null) {
        pending.add(
          _playlistMediaItem(playlist, id, precacheArtwork: index < 12),
        );
      }
    }
    return Future.wait(pending);
  }

  Future<List<Map>> _songsForPlaylist(String source, String id) async {
    final playlist = _browsablePlaylists().firstWhere(
      (p) => _playlistIdOf(p) == id && _playlistSource(p) == source,
      orElse: () => const {},
    );
    if (playlist.isEmpty) return const [];

    final inline = playlist['list'];
    if (inline is List && inline.isNotEmpty) {
      return inline.whereType<Map>().toList();
    }

    if (source == 'user-created' || offlineMode.value) return const [];

    try {
      final songs = await getSongsFromPlaylist(
        id,
        playlistImage: playlist['image']?.toString(),
      ).timeout(_browserFetchTimeout);
      return songs.whereType<Map>().toList();
    } catch (e, stackTrace) {
      logger.log(
        'Error loading playlist $id for the media browser',
        error: e,
        stackTrace: stackTrace,
      );
      return const [];
    }
  }

  Future<List<Map>> _songsForContainer(String containerId) async {
    switch (containerId) {
      case _rootQueue:
        return List<Map>.from(_queueList);
      case _rootLiked:
        return userLikedSongsList.value.whereType<Map>().toList();
      case _rootOffline:
        return userOfflineSongs.value.whereType<Map>().toList();
      case _rootLocal:
        if (localAudioService.permissionState.value !=
            LocalAudioPermissionState.granted) {
          return const [];
        }
        return localAudioService.localSongs.value.whereType<Map>().toList();
      case _rootRecent:
        return userRecentlyPlayed.value.whereType<Map>().toList();
      case _rootSearch:
        return List<Map>.from(_lastSearchResults);
    }

    final playlist = _parsePlaylistMediaId(containerId);
    return playlist == null
        ? const []
        : _songsForPlaylist(playlist.source, playlist.id);
  }

  @override
  Future<List<MediaItem>> getChildren(
    String parentMediaId, [
    Map<String, dynamic>? options,
  ]) async {
    try {
      return await _buildChildren(parentMediaId);
    } catch (e, stackTrace) {
      logger.log(
        'Error building browse children for $parentMediaId',
        error: e,
        stackTrace: stackTrace,
      );
      return const [];
    }
  }

  Future<List<MediaItem>> _buildChildren(String parentMediaId) async {
    if (parentMediaId == AudioService.recentRootId) {
      final recentSong = _latestResumableSong();
      final recentItem = recentSong == null
          ? null
          : _mediaItemForResumption(recentSong);
      return recentItem == null
          ? []
          : [
              recentItem.copyWith(
                artUri: await _carArtwork(recentItem.artUri, precache: true),
              ),
            ];
    }

    if (parentMediaId == AudioService.browsableRootId) {
      return [
        _browsableCategory(
          _rootPlaylists,
          _carText('Playlist', 'Playlists'),
          playableHint: AndroidContentStyle.gridItemHintValue,
        ),
        _browsableCategory(_rootLiked, _carText('Preferiti', 'Liked Songs')),
        _browsableCategory(_rootRadio, 'Radio'),
      ];
    }

    if (parentMediaId == _rootRadio) {
      return RadioGenre.values.map(_carGenreItem).toList(growable: false);
    }

    if (parentMediaId == _rootPlaylists) {
      final playlists = await _playlistChildren();
      return playlists.isEmpty
          ? _emptyCategory(parentMediaId, _emptyCategoryMessage(parentMediaId)!)
          : playlists;
    }

    final songs = await _songsForContainer(parentMediaId);
    if (songs.isNotEmpty) {
      return _browsableSongs(songs, parentMediaId);
    }

    final message = _emptyCategoryMessage(parentMediaId);
    return message == null ? const [] : _emptyCategory(parentMediaId, message);
  }

  @override
  ValueStream<Map<String, dynamic>> subscribeToChildren(String parentMediaId) {
    return _childrenSubjects.putIfAbsent(
      parentMediaId,
      () => BehaviorSubject<Map<String, dynamic>>.seeded(<String, dynamic>{}),
    );
  }

  void _notifyChildrenChanged(List<String> parentMediaIds) {
    for (final parentMediaId in parentMediaIds) {
      final subject = _childrenSubjects[parentMediaId];
      if (subject != null && !subject.isClosed) {
        subject.add(<String, dynamic>{});
      }
    }
  }

  void _setupMediaBrowserSubscriptions() {
    void watch(Listenable source, List<String> parents) {
      source.addListener(() {
        _notifyChildrenChanged(parents);
        _scheduleBrowseArtworkPrecache();
      });
    }

    watch(userLikedSongsList, const [_rootLiked]);
    watch(userOfflineSongs, const [_rootOffline]);
    watch(localAudioService.localSongs, const [_rootLocal]);
    watch(userRecentlyPlayed, const [_rootRecent, AudioService.recentRootId]);
    watch(userCustomPlaylists, const [_rootPlaylists]);
    watch(userLikedPlaylists, const [_rootPlaylists]);
    watch(userPlaylistFolders, const [_rootPlaylists]);
    _scheduleBrowseArtworkPrecache();

    queue
        .throttleTime(const Duration(seconds: 2), trailing: true)
        .listen(
          (_) => _notifyChildrenChanged(const [_rootQueue]),
          onError: (Object error, StackTrace stackTrace) {
            _logStreamError('Queue browse stream error', error, stackTrace);
          },
        );
  }

  void _scheduleBrowseArtworkPrecache() {
    _artworkPrecacheTimer?.cancel();
    _artworkPrecacheTimer = Timer(
      const Duration(milliseconds: 500),
      () => unawaited(_precacheBrowseArtwork()),
    );
  }

  Future<void> _precacheBrowseArtwork() async {
    try {
      for (final playlist in _browsablePlaylists().take(12)) {
        await androidAutoArtworkService.prepareMosaic(
          _playlistArtworkSources(playlist),
          precache: true,
        );
      }

      final sources = <String>{};
      for (final songs in [
        userLikedSongsList.value,
        localAudioService.localSongs.value,
        userRecentlyPlayed.value,
        userOfflineSongs.value,
      ]) {
        for (final song in songs.whereType<Map>().take(24)) {
          final source = _songArtworkSource(song);
          if (source != null) sources.add(source);
        }
      }
      for (final source in sources) {
        await androidAutoArtworkService.prepareSingle(source, precache: true);
      }
    } catch (error, stackTrace) {
      logger.log(
        'Android Auto artwork pre-cache failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  // Search

  bool _songMatches(Map song, String needle) {
    final title = song['title']?.toString().toLowerCase() ?? '';
    if (title.contains(needle)) return true;
    final artist = song['artist']?.toString().toLowerCase() ?? '';
    return artist.contains(needle);
  }

  Future<List<Map>> _searchSongs(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];

    final needle = trimmed.toLowerCase();
    final results = <Map>[];
    final seen = <String>{};

    void collect(Iterable songs) {
      for (final song in songs.whereType<Map>()) {
        if (results.length >= _maxSearchResults) return;
        final ytid = _songYtid(song);
        if (ytid == null || seen.contains(ytid)) continue;
        if (!_songMatches(song, needle)) continue;
        seen.add(ytid);
        results.add(song);
      }
    }

    collect(userLikedSongsList.value);
    collect(localAudioService.localSongs.value);
    collect(userOfflineSongs.value);
    collect(userRecentlyPlayed.value);
    collect(_queueList);

    if (results.length >= _maxSearchResults || offlineMode.value) {
      return results;
    }

    try {
      final online = await fetchSongsList(trimmed)
          .timeout(_browserFetchTimeout);
      for (final song in online.whereType<Map>()) {
        if (results.length >= _maxSearchResults) break;
        final ytid = _songYtid(song);
        if (ytid == null || !seen.add(ytid)) continue;
        results.add(song);
      }
    } catch (e, stackTrace) {
      logger.log(
        'Media browser search failed for "$trimmed"',
        error: e,
        stackTrace: stackTrace,
      );
    }

    return results;
  }

  @override
  Future<List<MediaItem>> search(
    String query, [
    Map<String, dynamic>? extras,
  ]) async {
    try {
      final results = await _searchSongs(query);
      _lastSearchResults = results;
      return await _browsableSongs(results, _rootSearch);
    } catch (e, stackTrace) {
      logger.log('Error in search', error: e, stackTrace: stackTrace);
      return const [];
    }
  }

  @override
  Future<void> playFromSearch(
    String query, [
    Map<String, dynamic>? extras,
  ]) async {
    try {
      _cancelCarRadio();
      if (query.trim().isEmpty) {
        if (_queueList.isNotEmpty) {
          await play();
          return;
        }
        final recentSong = _latestResumableSong();
        if (recentSong != null) await _playResumableSong(recentSong);
        return;
      }

      final results = await _searchSongs(query);
      if (results.isEmpty) {
        logger.log('playFromSearch: no match for "$query"');
        return;
      }

      _lastSearchResults = results;
      await addPlaylistToQueue(results, replace: true, startIndex: 0);
    } catch (e, stackTrace) {
      logger.log('Error in playFromSearch', error: e, stackTrace: stackTrace);
    }
  }

  // Playback from the browse tree

  @override
  Future<MediaItem?> getMediaItem(String mediaId) async {
    try {
      if (_carGenreFromId(mediaId) case final genre?)
        return _carGenreItem(genre);
      final parsed = _parseSongMediaId(mediaId);
      if (parsed != null) {
        final songs = await _songsForContainer(parsed.container);
        final index = _indexOfSongToken(songs, parsed.container, parsed.token);
        if (index >= 0) {
          return await _browsableSong(songs[index], parsed.container);
        }
      }

      final song = _findSongByYtid(_ytidFromMediaId(mediaId));
      return song == null ? null : _mediaItemForResumption(song);
    } catch (e, stackTrace) {
      logger.log('Error in getMediaItem', error: e, stackTrace: stackTrace);
      return null;
    }
  }

  @override
  Future<void> prepareFromMediaId(
    String mediaId, [
    Map<String, dynamic>? extras,
  ]) async {
    if (mediaId.startsWith(_carGenrePrefix)) return;
    final item = await getMediaItem(mediaId);
    if (item == null) return;

    mediaItem.add(item);
    queue.add([item]);
    playbackState.add(
      PlaybackState(
        controls: _controls(false),
        systemActions: const {
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
        },
        androidCompactActionIndices: const [0, 1, 3],
        processingState: AudioProcessingState.ready,
        queueIndex: 0,
        updateTime: DateTime.now(),
      ),
    );
  }

  Future<bool> _playFromContainer(String containerId, String token) async {
    final songs = await _songsForContainer(containerId);
    if (songs.isEmpty) return false;

    final index = _indexOfSongToken(songs, containerId, token);
    if (index < 0) return false;

    if (containerId == _rootQueue) {
      await skipToQueueItem(index);
      return true;
    }

    await addPlaylistToQueue(songs, replace: true, startIndex: index);
    final playlistContext = _parsePlaylistMediaId(containerId);
    if (playlistContext != null) {
      rememberLastPlayedCustomPlaylist(
        getCustomPlaylistById(playlistContext.id),
      );
    }
    return true;
  }

  @override
  Future<void> playFromMediaId(
    String mediaId, [
    Map<String, dynamic>? extras,
  ]) async {
    try {
      if (mediaId.startsWith(_carGenrePrefix)) {
        if (_carGenreFromId(mediaId) case final genre?) {
          await _startCarGenreRadio(genre);
        }
        return;
      }
      _cancelCarRadio();
      final parsed = _parseSongMediaId(mediaId);
      if (parsed != null &&
          await _playFromContainer(parsed.container, parsed.token)) {
        return;
      }

      final song = _findSongByYtid(_ytidFromMediaId(mediaId));
      if (song != null) {
        await _playResumableSong(song);
        return;
      }

      logger.log('No playable song found for media id: $mediaId');
    } catch (e, stackTrace) {
      logger.log('Error in playFromMediaId', error: e, stackTrace: stackTrace);
    }
  }

  @override
  Future<void> onTaskRemoved() async {
    try {
      await stop();
      final session = await AudioSession.instance;
      await session.setActive(false);
    } catch (e, stackTrace) {
      logger.log('Error in onTaskRemoved', error: e, stackTrace: stackTrace);
    }
    await super.onTaskRemoved();
  }

  @override
  Future<void> play() async {
    if (_stagedRadio case final request?) {
      _resumeAfterRadioRollback = true;
      request.cancel();
      return;
    }
    if (isPlaybackHeld(_songTransitionCounter)) {
      return retryHeldPlayback(_songTransitionCounter);
    }
    _playbackErrorRecovery.reset();
    await _resumePlayback();
  }

  Future<void> _resumePlayback() async {
    _recoverRuntimeErrors = true;
    try {
      if (audioPlayer.audioSource == null) {
        final recentSong = _latestResumableSong();
        if (recentSong != null) {
          await _playResumableSong(recentSong);
          return;
        }
      }
      // Do NOT await play(): its future only completes when playback pauses/
      // stops/finishes (just_audio semantics), which would defer the resume
      // below until the song ended - losing the whole session.
      final playbackAttempt = _songTransitionCounter;
      unawaited(
        audioPlayer.play().catchError((Object e, StackTrace stackTrace) {
          if (playbackAttempt == _songTransitionCounter) {
            _reportPlayerError(e, stackTrace);
          }
        }),
      );
      listeningStatsService.resumeListeningSession(
        currentSong: _playingSongForStats,
      );
    } catch (e, stackTrace) {
      _reportPlayerError(e, stackTrace);
    }
  }

  @override
  Future<void> pause() async {
    _preloadGeneration++;
    _cancelCarRadio();
    _pendingRadioLaunch?.cancel();
    if (_stagedRadio case final request?) {
      _resumeAfterRadioRollback = false;
      request.cancel();
    }
    _playbackErrorRecovery.reset();
    _recoverRuntimeErrors = false;
    if (_currentLoadingTransitionId >= 0) {
      _songTransitionCounter++;
      _currentLoadingIndex = -1;
      _currentLoadingTransitionId = -1;
    }
    try {
      listeningStatsService.recordListeningSessionProgress(
        wasPlaying: audioPlayer.playing,
      );
      unawaited(listeningStatsService.flush());
      await audioPlayer.pause();
    } catch (e, stackTrace) {
      logger.log('Error in pause()', error: e, stackTrace: stackTrace);
    }
  }

  @override
  Future<void> stop() async {
    _cancelCarRadio();
    _pendingRadioLaunch?.cancel();
    _genreRadio?.cancel();
    _genreRadio = null;
    _genreRefill = null;
    _onGenreEnd = null;
    _songTransitionCounter++;
    _recoverRuntimeErrors = false;
    _debounceTimer?.cancel();
    _completionEventPending = false;
    _currentLoadingIndex = -1;
    _currentLoadingTransitionId = -1;
    _lastError = null;
    _playbackErrorRecovery.reset();
    try {
      listeningStatsService.finishListeningSession(
        countCurrentTick: true,
        wasPlaying: audioPlayer.playing,
      );
      await audioPlayer.stop();
      _resetPreloadingState();
    } catch (e, stackTrace) {
      logger.log('Error in stop()', error: e, stackTrace: stackTrace);
    }
    await super.stop();
  }

  /// Returns unplayed manually added songs after the current queue index.
  List<Map> _getUnplayedManualSongs() {
    return _queueList
        .skip(_currentQueueIndex >= 0 ? _currentQueueIndex + 1 : 0)
        .where(
          (song) =>
              song['isManuallyAdded'] == true && song['isAutoPicked'] != true,
        )
        .toList();
  }

  void _resetPreloadingState() {
    _preloadGeneration++;
    _preloadedYtIds.clear();
  }

  @override
  Future<void> seek(Duration position) async {
    try {
      listeningStatsService.recordListeningSessionProgress(
        wasPlaying: audioPlayer.playing,
      );
      await audioPlayer.seek(position);
      unawaited(listeningStatsService.flush());
    } catch (e, stackTrace) {
      logger.log('Error in seek()', error: e, stackTrace: stackTrace);
    }
  }

  @override
  Future<void> fastForward() {
    final target = audioPlayer.position + const Duration(seconds: 15);
    final trackDuration = audioPlayer.duration;
    final clamped = (trackDuration != null && target > trackDuration)
        ? trackDuration
        : target;
    return seek(clamped);
  }

  @override
  Future<void> rewind() {
    final target = audioPlayer.position - const Duration(seconds: 15);
    final clamped = target < Duration.zero ? Duration.zero : target;
    return seek(clamped);
  }

  Future<bool> _resolveOfflineAndSetPaths(Map songData) async {
    try {
      final ytid = songData['ytid']?.toString();
      if (ytid != null && ytid.isNotEmpty) {
        final offlineSong = getOfflineSongByYtid(ytid);
        if (offlineSong.isNotEmpty) {
          final audioPath = offlineSong['audioPath']?.toString();
          if (audioPath != null && audioPath.isNotEmpty) {
            final f = File(audioPath);
            if (await f.exists()) {
              songData['audioPath'] = audioPath;
              if (offlineSong['artworkPath'] != null) {
                songData['artworkPath'] = offlineSong['artworkPath'];
              }
              return true;
            }
          }
        }
      }
    } catch (e, st) {
      logger.log(
        'Error while checking offline songs',
        error: e,
        stackTrace: st,
      );
    }

    // Fallback: prefer an existing local `audioPath` on the passed song
    // object if the file exists.
    try {
      final path = songData['audioPath']?.toString();
      if (path != null && path.isNotEmpty) {
        final f = File(path);
        if (await f.exists()) return true;
      }
    } catch (_) {}

    return false;
  }

  /// Check if the given transitionId is stale (outdated by a newer request).
  bool _isStaleTransition(int? transitionId) {
    return transitionId != null && transitionId != _currentLoadingTransitionId;
  }

  int _beginDirectLoad() {
    _preloadGeneration++;
    _heldPlayback = null;
    _recoverRuntimeErrors = false;
    _currentLoadingIndex = -1;
    return _currentLoadingTransitionId = ++_songTransitionCounter;
  }

  Future<bool> playSong(Map song, {String? mediaId, int? transitionId}) async {
    final direct = transitionId == null;
    try {
      final songData = cloneMap(song);

      if (songData['ytid'] == null || songData['ytid'].toString().isEmpty) {
        logger.log('Invalid song data: missing ytid');
        return false;
      }

      transitionId ??= _beginDirectLoad();
      if (_isStaleTransition(transitionId)) return false;
      _lastError = null;
      if (audioPlayer.playing) {
        listeningStatsService.recordListeningSessionProgress(
          wasPlaying: audioPlayer.playing,
        );
        await audioPlayer.pause();
        if (_isStaleTransition(transitionId)) return false;
      }

      final demand = StreamDemand(
        () => !_isStaleTransition(transitionId),
        playback: true,
      );
      final playback = await _resolvePlaybackSource(songData, demand: demand);

      // Abort if a newer song was requested while we were fetching the stream URL.
      // This is the primary guard against the race condition where a slow streaming
      // load overrides a song the user already switched to.
      if (_isStaleTransition(transitionId)) {
        logger.log(
          'Song load superseded by newer request, aborting: ${songData['ytid']}',
        );
        return false;
      }

      if (playback == null) {
        _lastError = 'Failed to get song URL';
        return false;
      }

      _emitOptimisticLoadingState(
        song: songData,
        includeMediaItem: true,
        mediaId: mediaId,
      );

      final audioSource = await buildAudioSource(
        songData,
        playback.songUrl,
        playback.isOffline,
      );

      // Check again after building the audio source (SponsorBlock fetch can also be slow).
      if (_isStaleTransition(transitionId)) {
        logger.log(
          'Song load superseded after building audio source, aborting: ${songData['ytid']}',
        );
        return false;
      }

      if (audioSource == null) {
        logger.log('Failed to build audio source for ${songData['ytid']}');
        _lastError = 'Failed to build audio source';
        return false;
      }

      return await _setAudioSourceAndPlay(
        songData,
        audioSource,
        playback.songUrl,
        playback.isOffline,
        demand: demand,
        mediaId: mediaId,
        transitionId: transitionId,
      );
    } catch (e) {
      if (_isStaleTransition(transitionId)) return false;
      logger.audioEvent(
        'load.failed',
        id: song['ytid'],
        attempt: transitionId,
        error: e,
      );
      if (!direct && classifyStreamFailure(e) != PlaybackFailure.track) rethrow;
      _lastError = e.toString();
      return false;
    } finally {
      if (direct && transitionId == _currentLoadingTransitionId) {
        _currentLoadingTransitionId = -1;
      }
    }
  }

  Future<_PlaybackSource?> _resolvePlaybackSource(
    Map songData, {
    required StreamDemand demand,
  }) async {
    if (isDeviceLocalSong(songData)) {
      final identity = songIdentity(songData);
      final canonical = localAudioService.localSongs.value.where(
        (song) => songIdentity(song) == identity,
      );
      if (canonical.isNotEmpty) songData.addAll(canonical.first);
      if (songData['missing'] == true) return null;
      final localUri = songData['localUri']?.toString().trim();
      if (localUri != null && localUri.isNotEmpty) {
        return _PlaybackSource(songUrl: localUri, isOffline: true);
      }
      final localPath = songData['audioPath']?.toString().trim();
      if (localPath != null &&
          localPath.isNotEmpty &&
          await File(localPath).exists()) {
        return _PlaybackSource(songUrl: localPath, isOffline: true);
      }
      return null;
    }
    final isOffline = await _resolveOfflineAndSetPaths(songData);
    if (!isOffline && offlineMode.value) {
      logger.log(
        'Offline mode enabled and no local file found for ${songData['ytid']}',
      );
      return null;
    }

    if (!demand()) return null;
    final songUrl = isOffline
        ? await _getOfflineSongUrl(songData)
        : await resolveOnlineUrl(songData, demand: demand);

    if (songUrl == null || songUrl.isEmpty) {
      if (!isOffline) {
        logger.log('Failed to get song URL for ${songData['ytid']}');
        return null;
      }

      // If offline mode is enabled, do NOT fall back to online streams.
      // This prevents network requests while the user explicitly requested
      // offline-only operation.
      try {
        if (offlineMode.value) {
          logger.log(
            'Offline mode enabled and offline file missing for ${songData['ytid']}. Not falling back to online.',
          );
          return null;
        }
      } catch (_) {
        // If offlineMode isn't available for some reason, continue with fallback.
      }

      logger.log(
        'Offline file missing for ${songData['ytid']}, switching to online',
      );

      if (!demand()) return null;
      final onlineUrl = await resolveOnlineUrl(songData, demand: demand);

      if (onlineUrl == null || onlineUrl.isEmpty) {
        logger.log('Failed to get song URL for ${songData['ytid']}');
        return null;
      }

      return _PlaybackSource(songUrl: onlineUrl, isOffline: false);
    }

    return _PlaybackSource(songUrl: songUrl, isOffline: isOffline);
  }

  @protected
  Future<String?> resolveOnlineUrl(Map song, {required StreamDemand demand}) =>
      fetchSongStreamUrl(song['ytid'], song['isLive'] ?? false, demand: demand);

  Future<String?> _getOfflineSongUrl(Map song) async {
    final audioPath = song['audioPath']?.toString();
    if (audioPath == null || audioPath.isEmpty) {
      logger.log('Missing audioPath for offline song: ${song['ytid']}');
      return null;
    }

    final file = File(audioPath);
    if (await file.exists()) {
      return audioPath;
    }

    logger.audioEvent('offline.missing', id: song['ytid']);

    final offlineSong = userOfflineSongs.value.firstWhere(
      (s) => s['ytid'] == song['ytid'],
      orElse: () => <String, dynamic>{},
    );

    if (offlineSong.isNotEmpty && offlineSong['audioPath'] != null) {
      final fallbackPath = offlineSong['audioPath']?.toString();
      if (fallbackPath == null || fallbackPath.isEmpty) return null;
      final fallbackFile = File(fallbackPath);
      if (await fallbackFile.exists()) {
        song['audioPath'] = fallbackPath;
        return fallbackPath;
      }
    }

    return null;
  }

  Future<bool> _setAudioSourceAndPlay(
    Map song,
    AudioSource audioSource,
    String songUrl,
    bool isOffline, {
    String? mediaId,
    required StreamDemand demand,
    int? transitionId,
  }) async {
    final watch = Stopwatch()..start();
    try {
      // Final staleness check before we touch the audio player.
      // If another song was requested between the URL fetch and here, abort.
      if (_isStaleTransition(transitionId)) {
        return false;
      }

      // Snapshot the pre-swap playing state now: by the time we're committed
      // to this transition (below), audioPlayer.playing reflects the new
      // source, not whatever session we're about to finish.
      final wasPlayingBeforeSwap = audioPlayer.playing;

      final loadedDuration = await audioPlayer
          .setAudioSource(audioSource)
          .timeout(_songTransitionTimeout);

      // Only the current request owns the shared transport, including stop().
      if (_isStaleTransition(transitionId)) return false;

      final resolvedDuration = loadedDuration ?? audioPlayer.duration;
      if (resolvedDuration != null && _playerSourceMatchesCurrentSong()) {
        _updateCurrentMediaItemWithDuration(
          resolvedDuration,
          preserveLongerKnown: _currentPlayerSourceIsClipped(),
        );
      }

      _playLoadedSong(song, wasPlaying: wasPlayingBeforeSwap);
      if (!isOffline)
        logger.audioEvent(
          'source.ready',
          id: song['ytid'],
          attempt: transitionId,
          stage: 'player_load',
          elapsed: watch.elapsed,
        );
      return true;
    } catch (e) {
      logger.audioEvent(
        'source.failed',
        id: song['ytid'],
        attempt: transitionId,
        error: e,
        stage: 'player_load',
        elapsed: watch.elapsed,
      );
      if (e is PlayerInterruptedException || _isStaleTransition(transitionId)) {
        return false;
      }
      _lastError = e.toString();

      if (isOffline) {
        if (isDeviceLocalSong(song)) return false;
        // If offline mode is explicitly enabled, do not attempt any online
        // fallback — respect the user's offline-only preference.
        try {
          if (offlineMode.value) {
            return false;
          }
        } catch (_) {
          // If offlineMode isn't accessible, fallthrough to attempt fallback.
        }

        return _attemptOfflineFallback(
          song,
          demand: demand,
          mediaId: mediaId,
          transitionId: transitionId,
        );
      }

      if (classifyStreamFailure(e) == PlaybackFailure.refused) {
        await discardRejectedStreamUrl(song['ytid'].toString(), songUrl);
        rethrow;
      }
      if (isTemporaryStreamError(e) &&
          song['isLive'] != true &&
          demand.reserveRetry()) {
        if (offlineMode.value) {
          _lastError = e.toString();
          return false;
        }
        final songId = song['ytid']?.toString();
        if (songId != null && songId.isNotEmpty) {
          logger.audioEvent('source.retry', id: songId, attempt: transitionId);
          await Future<void>.delayed(streamRetryDelay);
          if (!demand() || offlineMode.value) return false;
          await invalidateSongStreamCache(songId);
          if (_isStaleTransition(transitionId) || offlineMode.value)
            return false;

          final refreshedUrl = await resolveOnlineUrl(song, demand: demand);
          if (!demand() || offlineMode.value) return false;

          if (refreshedUrl != null && refreshedUrl.isNotEmpty) {
            final refreshedSource = await buildAudioSource(
              song,
              refreshedUrl,
              false,
            );

            if (refreshedSource != null) {
              final recovered = await _setAudioSourceAndPlay(
                song,
                refreshedSource,
                refreshedUrl,
                false,
                mediaId: mediaId,
                demand: demand,
                transitionId: transitionId,
              );
              logger.audioEvent(
                recovered ? 'source.recovered' : 'source.retry_failed',
                id: songId,
                attempt: transitionId,
                elapsed: watch.elapsed,
              );
              return recovered;
            }
          }
        }
      }

      if (classifyStreamFailure(e) != PlaybackFailure.track) rethrow;
      _lastError = e.toString();
      return false;
    }
  }

  void _playLoadedSong(Map song, {required bool wasPlaying}) {
    // Both paths start the new listening session after accepting the source.
    listeningStatsService
      ..finishListeningSession(countCurrentTick: true, wasPlaying: wasPlaying)
      ..startListeningSession(song, duration: audioPlayer.duration);
    _lastError = null;
    final playbackAttempt = _songTransitionCounter;
    _recoverRuntimeErrors = true;
    // just_audio completes play() when playback pauses or ends.
    unawaited(
      audioPlayer.play().catchError((Object error, StackTrace stackTrace) {
        if (playbackAttempt == _songTransitionCounter) {
          _reportPlayerError(error, stackTrace);
        }
      }),
    );
    unawaited(updateRecentlyPlayed(song['ytid'], songFallback: song));
    _updatePlaybackState();
  }

  Future<bool> _attemptOfflineFallback(
    Map song, {
    required StreamDemand demand,
    String? mediaId,
    int? transitionId,
  }) async {
    if (isDeviceLocalSong(song)) return false;
    // Do not attempt any network calls when offline mode is enabled.
    if (offlineMode.value) return false;

    final onlineUrl = await resolveOnlineUrl(song, demand: demand);
    if (!demand() || offlineMode.value) return false;
    if (onlineUrl != null && onlineUrl.isNotEmpty) {
      final onlineSource = await buildAudioSource(song, onlineUrl, false);
      if (onlineSource != null) {
        return _setAudioSourceAndPlay(
          song,
          onlineSource,
          onlineUrl,
          false,
          demand: demand,
          mediaId: mediaId,
          transitionId: transitionId,
        );
      }
    }
    return false;
  }

  Future<void> playNext(Map song) async {
    await addToQueue(song, playNext: true);
  }

  Future<void> playPlaylistSong({
    Map<dynamic, dynamic>? playlist,
    required int songIndex,
  }) async {
    try {
      if (playlist != null && playlist['list'] != null) {
        await addPlaylistToQueue(
          List<Map>.from(playlist['list']),
          replace: true,
          startIndex: songIndex,
        );
        rememberLastPlayedCustomPlaylist(playlist);
      }
    } catch (e, stackTrace) {
      logger.log('Error playing playlist', error: e, stackTrace: stackTrace);
    }
  }

  /// Play a radio stream directly without queue management
  Future<bool> playRadioStream({
    required String id,
    required String name,
    required String streamUrl,
    required String image,
    String? genre,
  }) async {
    final transitionId = _beginDirectLoad();
    try {
      // Create a song-like map for the radio stream
      final radioSong = {
        'id': id,
        'ytid': id, // Use radio ID as ytid for compatibility
        'title': name,
        'artist': genre ?? 'Radio Station',
        'album': 'Live Stream',
        'highResImage': image,
        'lowResImage': image,
        'duration': null, // Radio streams are live
        'isLive': true,
        'isRadio': true,
      };

      _lastError = null;
      final wasPlayingBeforeSwap = audioPlayer.playing;
      if (audioPlayer.playing) {
        listeningStatsService.recordListeningSessionProgress(
          wasPlaying: audioPlayer.playing,
        );
        await audioPlayer.pause();
      }

      if (_isStaleTransition(transitionId)) return false;
      // Update media item and queue for mini player visibility
      final mediaItem = mapToMediaItem(radioSong);
      this.mediaItem.add(mediaItem);
      queue.add([mediaItem]);

      // Build audio source from stream URL
      final audioSource = await buildAudioSource(
        radioSong,
        streamUrl,
        false, // Radio streams are always online
      );

      if (_isStaleTransition(transitionId)) return false;
      if (audioSource == null) {
        logger.log('Failed to build audio source for radio stream: $id');
        _lastError = 'Failed to load radio stream';
        return false;
      }

      // Play the radio stream
      await audioPlayer
          .setAudioSource(audioSource)
          .timeout(_songTransitionTimeout);

      if (_isStaleTransition(transitionId)) return false;
      listeningStatsService.finishListeningSession(
        countCurrentTick: true,
        wasPlaying: wasPlayingBeforeSwap,
      );

      await audioPlayer.play().catchError((Object e, StackTrace stackTrace) {
        if (_isStaleTransition(transitionId)) return;
        logger.log(
          'Error starting radio playback',
          error: e,
          stackTrace: stackTrace,
        );
        _lastError = e.toString();
      });

      if (_isStaleTransition(transitionId)) return false;
      _updatePlaybackState();
      return true;
    } catch (e, stackTrace) {
      if (_isStaleTransition(transitionId)) return false;
      logger.log(
        'Error playing radio stream',
        error: e,
        stackTrace: stackTrace,
      );
      _lastError = e.toString();
      return false;
    } finally {
      if (_currentLoadingTransitionId == transitionId) {
        _currentLoadingTransitionId = -1;
      }
    }
  }

  Future<AudioSource?> buildAudioSource(
    Map song,
    String songUrl,
    bool isOffline,
  ) async {
    try {
      final tag = mapToMediaItem(song);

      if (isOffline) {
        if (isDeviceLocalSong(song)) {
          final uri = Uri.parse(songUrl);
          return uri.scheme == 'content'
              ? AudioSource.uri(uri, tag: tag)
              : AudioSource.file(songUrl, tag: tag);
        }
        final fileSource = AudioSource.file(songUrl, tag: tag);

        if (sponsorBlockSupport.value) {
          return _applyOfflineSponsorBlock(fileSource, song['ytid']) ??
              fileSource;
        }

        return fileSource;
      }

      final uri = Uri.parse(songUrl);
      final headers = youtubeStreamPolicy.headersFor(uri);
      final audioSource = AudioSource.uri(
        uri,
        tag: tag,
        headers: headers.isEmpty ? null : headers,
      );

      if (!sponsorBlockSupport.value) {
        return audioSource;
      }

      final spbAudioSource = await checkIfSponsorBlockIsAvailable(
        audioSource,
        song['ytid'],
      );
      return spbAudioSource ?? audioSource;
    } catch (e, stackTrace) {
      logger.log(
        'Error building audio source',
        error: e,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  AudioSource? _applyOfflineSponsorBlock(
    UriAudioSource audioSource,
    String songId,
  ) {
    final segments = getCachedSponsorBlockSegments(songId);
    if (segments != null) {
      return segments.isEmpty
          ? null
          : _buildSkippedAudioSource(audioSource, segments);
    }
    // Nothing stored yet, e.g. a song downloaded before this existed: look it
    // up now so the next playback of it skips offline too.
    if (!offlineMode.value) unawaited(cacheSponsorBlockSegments(songId));
    return null;
  }

  Future<AudioSource?> checkIfSponsorBlockIsAvailable(
    UriAudioSource audioSource,
    String songId,
  ) async {
    try {
      final segments = await getSkipSegments(songId);
      if (segments.isEmpty) return null;
      return _buildSkippedAudioSource(audioSource, segments);
    } catch (e, stackTrace) {
      logger.log(
        'Error checking sponsor block',
        error: e,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  static AudioSource? _buildSkippedAudioSource(
    UriAudioSource source,
    List<Map<String, int>> segments,
  ) {
    segments.sort((a, b) => (a['start'] ?? 0).compareTo(b['start'] ?? 0));
    final children = <AudioSource>[];
    var lastEnd = 0;
    for (final segment in segments) {
      final start = segment['start'] ?? 0;
      final end = segment['end'] ?? 0;
      if (start > lastEnd) {
        children.add(
          ClippingAudioSource(
            child: source,
            start: Duration(seconds: lastEnd),
            end: Duration(seconds: start),
            tag: source.tag,
          ),
        );
      }
      if (end > lastEnd) lastEnd = end;
    }
    children.add(
      ClippingAudioSource(
        child: source,
        start: Duration(seconds: lastEnd),
        tag: source.tag,
      ),
    );
    if (children.length == 1) return children.first;
    // ignore: deprecated_member_use
    return ConcatenatingAudioSource(children: children);
  }

  Future<void> skipToSong(int newIndex) async {
    _playbackErrorRecovery.reset();
    try {
      if (newIndex < 0 || newIndex >= _queueList.length) {
        logger.log('Invalid song index: $newIndex');
        return;
      }
      await _playFromQueue(newIndex);
    } catch (e, stackTrace) {
      logger.log('Error skipping to song', error: e, stackTrace: stackTrace);
    }
  }

  @override
  Future<void> skipToQueueItem(int index) => skipToSong(index);

  @override
  Future<void> skipToNext({bool fromPlaybackError = false}) async {
    if (!fromPlaybackError) _playbackErrorRecovery.reset();
    try {
      if (_activeGenreRadio != null && !hasNext) {
        final generation = _queueGeneration;
        await _refillGenreIfNeeded(force: true);
        if (generation != _queueGeneration) return;
        if (_activeGenreRadio != null && !hasNext) {
          if (!_genreEndNotified) {
            _genreEndNotified = true;
            _onGenreEnd?.call();
          }
          return;
        }
      }
      if (_currentQueueIndex < _queueList.length - 1) {
        await _playFromQueue(_currentQueueIndex + 1);
      } else if (repeatNotifier.value == AudioServiceRepeatMode.all &&
          _queueList.isNotEmpty) {
        await _playFromQueue(0);
      } else if (playNextSongAutomatically.value &&
          _currentLoadingIndex == -1) {
        // At end of queue with auto-play enabled - trigger background fetch
        unawaited(_backgroundAddSongsToQueue());
      }

      _cleanupOldPreloadedSongs();
    } catch (e, stackTrace) {
      logger.log(
        'Error skipping to next song',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  @override
  Future<void> skipToPrevious() async {
    _playbackErrorRecovery.reset();
    try {
      if (_currentQueueIndex > 0) {
        await _playFromQueue(_currentQueueIndex - 1);
      } else if (_wrapsToLastSong) {
        await _playFromQueue(_queueList.length - 1);
      } else if (_historyList.isNotEmpty) {
        final lastSong = cloneMap(_historyList.removeAt(0));
        _queueList.insert(0, lastSong);
        _currentQueueIndex = 0;
        _updateQueueMediaItems();
        await _playFromQueue(0);
      }

      _cleanupOldPreloadedSongs();
    } catch (e, stackTrace) {
      logger.log(
        'Error skipping to previous song',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> playAgain() async {
    try {
      listeningStatsService.finishListeningSession(
        countCurrentTick: true,
        wasPlaying: audioPlayer.playing,
      );
      await audioPlayer.seek(Duration.zero);
      final song = _playingSongForStats;
      if (song != null) {
        listeningStatsService.startListeningSession(
          song,
          duration: audioPlayer.duration,
        );
        unawaited(updateRecentlyPlayed(song['ytid'], songFallback: song));
      }
    } catch (e, stackTrace) {
      logger.log('Error playing again', error: e, stackTrace: stackTrace);
    }
  }

  Map<Map, String> _buildIdMap(List<Map> songs) {
    return {for (final song in songs) song: _queueEntryIds.ensureId(song)};
  }

  void _enableShuffle(
    List<Map> unplayedManualSongs,
    Set<String> manualSongIds,
  ) {
    _originalQueueList
      ..clear()
      ..addAll(cloneMaps(_queueList));

    final currentSong = _queueList[_currentQueueIndex];
    final currentQueueEntryId = _queueEntryIds.ensureId(currentSong);

    final queueIdMap = _buildIdMap(_queueList);
    _queueList
      ..removeWhere((song) => manualSongIds.contains(queueIdMap[song]))
      ..shuffle();

    final newCurrentIndex = _queueList.indexWhere(
      (song) => _queueEntryIds.ensureId(song) == currentQueueEntryId,
    );

    if (newCurrentIndex != -1 && newCurrentIndex != 0) {
      _queueList
        ..removeAt(newCurrentIndex)
        ..insert(0, currentSong);
    }

    _queueList.insertAll(_queueList.isNotEmpty ? 1 : 0, unplayedManualSongs);

    _currentQueueIndex = 0;
    _updateQueueMediaItems();
  }

  void _disableShuffle(
    List<Map> unplayedManualSongs,
    Set<String> manualSongIds,
  ) {
    final currentSong = _queueList[_currentQueueIndex];
    final currentQueueEntryId = _queueEntryIds.ensureId(currentSong);

    // Restore by queue occurrence, keeping new entries and current metadata.
    final remaining = {
      for (final (index, song) in _queueList.indexed)
        _queueEntryIds.ensureId(song): (index: index, song: song),
    }..removeWhere((id, _) => manualSongIds.contains(id));
    final restoredQueue = <Map>[
      for (final song in _originalQueueList)
        if (remaining.remove(_queueEntryIds.ensureId(song)) case final entry?)
          entry.song,
    ];
    // Keep already played additions behind the playback cursor.
    final anchor = restoredQueue.indexWhere(
      (song) => _queueEntryIds.ensureId(song) == currentQueueEntryId,
    );
    final before = <Map>[];
    final after = <Map>[];
    for (final entry in remaining.values) {
      if (entry.index < _currentQueueIndex) before.add(entry.song);
      if (entry.index > _currentQueueIndex) after.add(entry.song);
    }
    final insertAt = anchor < 0 ? restoredQueue.length : anchor;
    restoredQueue.insertAll(insertAt, [...before, if (anchor < 0) currentSong]);
    _currentQueueIndex = insertAt + before.length;
    restoredQueue.insertAll(_currentQueueIndex + 1, unplayedManualSongs);
    _queueList
      ..clear()
      ..addAll(restoredQueue)
      ..addAll(after);

    _originalQueueList.clear();
    _updateQueueMediaItems();
  }

  @override
  Future<void> setShuffleMode(AudioServiceShuffleMode shuffleMode) async {
    try {
      final shuffleEnabled = shuffleMode != AudioServiceShuffleMode.none;
      final wasShuffled = shuffleNotifier.value;

      shuffleNotifier.value = shuffleEnabled;
      unawaited(Hive.box('settings').put('shuffleEnabled', shuffleEnabled));
      await audioPlayer.setShuffleModeEnabled(shuffleEnabled);

      if (_queueList.isEmpty) return;

      final loadingId =
          _currentLoadingIndex >= 0 && _currentLoadingIndex < _queueList.length
          ? _queueEntryIds.ensureId(_queueList[_currentLoadingIndex])
          : null;
      if (shuffleEnabled && !wasShuffled) {
        _hydrateQueueEntryIds();
        final unplayedManualSongs = _getUnplayedManualSongs();
        final manualSongIds = unplayedManualSongs
            .map(_queueEntryIds.ensureId)
            .toSet();
        _enableShuffle(unplayedManualSongs, manualSongIds);
      } else if (!shuffleEnabled && wasShuffled) {
        _hydrateQueueEntryIds();
        final unplayedManualSongs = _getUnplayedManualSongs();
        final manualSongIds = unplayedManualSongs
            .map(_queueEntryIds.ensureId)
            .toSet();
        _disableShuffle(unplayedManualSongs, manualSongIds);
      }
      if (loadingId != null) {
        _currentLoadingIndex = _queueList.indexWhere(
          (song) => _queueEntryIds.ensureId(song) == loadingId,
        );
      }
    } catch (e, stackTrace) {
      logger.log(
        'Error setting shuffle mode',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  @override
  Future<void> setRepeatMode(AudioServiceRepeatMode repeatMode) async {
    try {
      repeatNotifier.value = repeatMode;
      unawaited(Hive.box('settings').put('repeatMode', repeatMode.index));

      // Always set loop mode to off - we handle all repeating through _handleSongCompletion
      // This ensures ProcessingState.completed is always fired for proper song transitions
      await audioPlayer.setLoopMode(LoopMode.off);
    } catch (e, stackTrace) {
      logger.log('Error setting repeat mode', error: e, stackTrace: stackTrace);
    }
  }

  Future<void> setSleepTimer(Duration duration) async {
    try {
      _sleepTimer?.cancel();
      sleepTimerExpired = false;
      sleepTimerEndOfSong = false;
      sleepTimerNotifier.value = duration;

      _sleepTimer = Timer(duration, () async {
        sleepTimerExpired = true;
        await stop();
        sleepTimerNotifier.value = null;
      });
    } catch (e, stackTrace) {
      logger.log('Error setting sleep timer', error: e, stackTrace: stackTrace);
    }
  }

  void cancelSleepTimer() {
    try {
      _sleepTimer?.cancel();
      _sleepTimer = null;
      sleepTimerExpired = false;
      sleepTimerEndOfSong = false;
      sleepTimerNotifier.value = Duration.zero;
    } catch (e, stackTrace) {
      logger.log(
        'Error canceling sleep timer',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> setSleepTimerEndOfSong() async {
    try {
      _sleepTimer?.cancel();
      sleepTimerExpired = false;
      sleepTimerEndOfSong = true;
      sleepTimerNotifier.value = const Duration(milliseconds: -1);
    } catch (e, stackTrace) {
      logger.log(
        'Error setting sleep timer end of song',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  @override
  Future<void> customAction(String name, [Map<String, dynamic>? extras]) async {
    try {
      switch (name) {
        case 'clearQueue':
          clearQueue();
          break;
        case 'addToQueue':
          if (extras?['song'] != null) {
            await addToQueue(
              extras!['song'] as Map,
              playNext: extras['playNext'] ?? false,
            );
          }
          break;
        case 'removeFromQueue':
          if (extras?['index'] != null) {
            await removeFromQueue(extras!['index'] as int);
          }
          break;
        case 'reorderQueue':
          if (extras?['oldIndex'] != null && extras?['newIndex'] != null) {
            await reorderQueue(
              extras!['oldIndex'] as int,
              extras['newIndex'] as int,
            );
          }
          break;
        default:
          await super.customAction(name, extras);
      }
    } catch (e, stackTrace) {
      logger.log(
        'Error in customAction: $name',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }
}

class _PlaybackSource {
  const _PlaybackSource({required this.songUrl, required this.isOffline});

  final String songUrl;
  final bool isOffline;
}
