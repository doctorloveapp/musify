part of 'audio_service.dart';

extension _RadioOpening on MusifyAudioHandler {
  Future<List<Map>?> _launchRadio(
    List<Map> songs, {
    GenreRadioSession? genre,
    RadioRequest? selection,
    bool Function()? isCurrent,
    void Function()? onGenreEnd,
  }) async {
    if (songs.isEmpty ||
        songs.length > 50 ||
        songs.any((song) => !canStartSongRadio(song))) {
      return null;
    }
    _pendingRadioLaunch?.cancel();
    final request = _pendingRadioLaunch = RadioRequest();
    if (selection != null)
      unawaited(selection.whenCancelled.then((_) => request.cancel()));
    bool current() =>
        request.active &&
        selection?.cancelled != true &&
        !offlineMode.value &&
        (isCurrent?.call() ?? true);
    try {
      for (final (index, song) in songs.take(3).indexed) {
        if (!current()) return null;

        final target = cloneMap(song);
        final remainingSongs = songs.skip(index).toList(growable: false);
        final previous = _radioHandoff;
        final completion = Completer<void>();
        _radioHandoff = completion.future;
        try {
          await previous;
          if (!current()) return null;
          final tag = audioPlayer.sequenceState.currentSource?.tag;
          if (audioPlayer.playing &&
              audioPlayer.processingState != ProcessingState.completed &&
              tag is MediaItem &&
              mediaItemMatchesSong(tag, target)) {
            genre?.discardOpeningTracks(index);
            final kept = await startCatalogRadio(
              remainingSongs,
              genre: genre,
              onGenreEnd: onGenreEnd,
            );
            if (!kept) return null;
            return remainingSongs;
          }
          // Resolve the candidate while the current source and queue play on.
          final source = await request.run(() async {
            try {
              final stream = await _resolvePlaybackSource(
                target,
                demand: StreamDemand(current),
              );
              if (stream == null || !current()) return null;
              return await buildAudioSource(
                target,
                stream.songUrl,
                stream.isOffline,
              );
            } catch (error) {
              // Shared failures should not generate a burst of catalog requests.
              request.lastFailure = error;
              if (classifyStreamFailure(error) != PlaybackFailure.track)
                request.cancel();
              return null;
            }
          });
          if (!current()) return null;
          if (source == null) {
            logger.audioEvent(
              'radio.candidate_skipped',
              id: target['ytid'],
              reason: 'no_source',
            );
            continue;
          }
          if (_currentLoadingIndex >= 0) return null;
          if (await _tryRadioSource(
            request,
            remainingSongs,
            genre,
            onGenreEnd,
            current,
            target,
            source,
            index,
          )) {
            return remainingSongs;
          }
          if (current()) {
            logger.audioEvent(
              'radio.candidate_skipped',
              id: target['ytid'],
              reason: 'source_not_ready',
            );
          }
        } finally {
          completion.complete();
        }
      }
      return null;
    } catch (error) {
      request.lastFailure = error;
      logger.audioEvent('radio.launch_failed', error: error);
      return null;
    } finally {
      if (selection != null && selection.carSearch) {
        selection.lastFailure = request.expired
            ? TimeoutException('radio opening')
            : request.lastFailure;
      }
      if (identical(_pendingRadioLaunch, request)) _pendingRadioLaunch = null;
      request.cancel();
    }
  }

  Future<bool> _tryRadioSource(
    RadioRequest request,
    List<Map> songs,
    GenreRadioSession? genre,
    void Function()? onGenreEnd,
    bool Function() current,
    Map target,
    AudioSource source,
    int skipped,
  ) async {
    final oldSource = audioPlayer.audioSource;
    final oldPosition = audioPlayer.position;
    final oldIndex = audioPlayer.currentIndex;
    final wasPlaying = audioPlayer.playing;
    final oldTransition = _songTransitionCounter;
    final oldGeneration = _queueGeneration;
    bool samePlayback() =>
        oldTransition == _songTransitionCounter &&
        oldGeneration == _queueGeneration;

    _stagedRadio = request;
    _resumeAfterRadioRollback = wasPlaying;
    var swapped = false;
    var accepted = false;
    try {
      await audioPlayer.pause();
      if (!current() || !samePlayback()) return false;
      final ready = await request.run(() async {
        swapped = true;
        await audioPlayer.setAudioSource(source);
        return true;
      });
      if (ready != true || !current() || !samePlayback()) {
        return false;
      }

      genre?.discardOpeningTracks(skipped);
      _attachGenreRadio(genre, onGenreEnd);
      _replaceSongRadioQueue(
        [
          _queueEntryIds.createSong(target),
          for (final song in songs.skip(1)) _queueEntryIds.createSong(song),
        ],
        0,
        preserveSource: false,
        sameQueueEntry: false,
      );
      accepted = true;
      _stagedRadio = null;
      _heldPlayback = null;
      mediaItem.add(_getMediaItemForQueue(currentSong!));
      if (audioPlayer.duration case final duration?) {
        _updateCurrentMediaItemWithDuration(
          duration,
          preserveLongerKnown: _currentPlayerSourceIsClipped(),
        );
      }
      _playLoadedSong(target, wasPlaying: wasPlaying);
      _preloadUpcomingSongs();
      unawaited(_refillGenreIfNeeded());
      return true;
    } finally {
      try {
        if (!accepted && samePlayback()) {
          if (swapped) {
            if (oldSource == null) {
              await audioPlayer
                  .setAudioSources([], preload: false)
                  .timeout(MusifyAudioHandler._songTransitionTimeout);
            } else {
              await audioPlayer
                  .setAudioSource(
                    oldSource,
                    initialIndex: oldIndex,
                    initialPosition: oldPosition,
                    preload: _resumeAfterRadioRollback,
                  )
                  .timeout(MusifyAudioHandler._songTransitionTimeout);
            }
          }
          if (_resumeAfterRadioRollback && samePlayback()) {
            unawaited(
              audioPlayer.play().catchError((Object error, StackTrace _) {
                logger.audioEvent('radio.restore_failed', error: error);
              }),
            );
          }
        }
      } finally {
        _stagedRadio = null;
        _updatePlaybackState(force: true);
      }
    }
  }
}
