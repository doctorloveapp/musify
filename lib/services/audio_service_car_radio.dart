part of 'audio_service.dart';

const _rootRadio = 'genre_radio';
const _carGenrePrefix = 'genre_radio:';
const _androidGroupTitle =
    'android.media.browse.CONTENT_STYLE_GROUP_TITLE_HINT';

RadioGenre? _carGenreFromId(String id) {
  for (final genre in RadioGenre.values) {
    if (id == '$_carGenrePrefix${genre.name}') return genre;
  }
  return null;
}

extension _AndroidAutoRadio on MusifyAudioHandler {
  MediaItem _carGenreItem(RadioGenre genre) {
    final l10n = lookupAppLocalizations(languageSetting);
    final group = switch (genre.group) {
      RadioGenreGroup.mainstream => l10n.radioGroupMainstream,
      RadioGenreGroup.rhythm => l10n.radioGroupRhythm,
      RadioGenreGroup.atmosphere => l10n.radioGroupAtmosphere,
    };
    return MediaItem(
      id: '$_carGenrePrefix${genre.name}',
      title: genre.label,
      artUri: MusifyAudioHandler._carDefaultArtwork,
      extras: {_androidGroupTitle: group},
    );
  }

  void _bindCarRadio() {
    _carChannel?.setMethodCallHandler((call) async {
      if (call.method == 'retry' && call.arguments is int) {
        await _retryCarRadio(call.arguments as int);
      }
    });
  }

  void _clearRetry() {
    if (_carRetry == null) return;
    _carRetry = null;
    _updatePlaybackState(force: true);
  }

  void _cancelCarRadio() {
    _carSearch?.cancel();
    _clearRetry();
  }

  Future<void> _retryCarRadio(int ticket) async {
    final retry = _carRetry;
    if (retry == null || retry.ticket != ticket) return;
    _clearRetry();
    await _startCarGenreRadio(retry.genre, retry: true);
  }

  Future<String> _networkStatus() async {
    final channel = _carChannel;
    if (channel == null) return 'unknown';
    try {
      return await channel
              .invokeMethod<String>('network')
              .timeout(const Duration(milliseconds: 350)) ??
          'unknown';
    } catch (_) {
      // A failed probe is not evidence that the catalog is unreachable.
      return 'unknown';
    }
  }

  Future<void> _startCarGenreRadio(
    RadioGenre genre, {
    bool retry = false,
  }) async {
    if (_carSearchingGenre == genre && _carSearch?.cancelled == false) return;
    _clearRetry();
    final selection = catalogRadioGate.begin(carSearch: true);
    _carSearch = selection;
    _carSearchingGenre = genre;
    final attempt = ++_carAttempt;
    final clock = Stopwatch()..start();
    final context = 'genre=${genre.name} request=$attempt';
    logger.log(
      '[audio] radio.search_begin $context retry=$retry budgetMs=${selection.budget.inMilliseconds}',
    );
    GenreRadioSession? session;
    List<Map>? started;
    var network = 'unknown';
    var found = 0;
    var searching = true;
    var outcome = 'cancelled';
    bool owns() => catalogRadioGate.owns(selection);

    void finishSearch(String result) {
      searching = false;
      logger.log(
        '[audio] radio.search_end $context durationMs=${clock.elapsedMilliseconds} '
        'network=$network found=$found selected=${session?.songs.length ?? 0} result=$result',
      );
    }

    try {
      if (offlineMode.value) {
        outcome = 'offline_mode';
        return;
      }
      network = await _networkStatus();
      if (!owns()) return;
      if (network == 'absent' || offlineMode.value) {
        outcome = offlineMode.value ? 'offline_mode' : 'no_network';
        return;
      }
      session = await prepareGenreRadio(
        genre,
        _carRadioOverride ?? catalogRadioProvider,
        selection,
        onCatalogResult: (count) => found = count,
      );
      if (!owns()) return;
      if (session == null || !selection.active || offlineMode.value) {
        outcome = _radioFailure(selection, searching: true);
        return;
      }
      finishSearch('ready');
      started = await launchRadio(
        session.songs,
        genre: session,
        selection: selection,
      );
      if (started != null) {
        outcome = 'started';
        genreRadioVariety.remember(genre, started);
      } else if (owns()) {
        outcome = _radioFailure(selection, searching: false);
      }
    } catch (error) {
      selection.lastFailure = error;
      outcome = _radioFailure(selection, searching: searching);
    } finally {
      if (started == null) {
        session?.cancel();
        if (!owns()) outcome = 'cancelled';
      }
      if (searching) finishSearch(outcome);
      logger.log(
        '[audio] radio.start $context durationMs=${clock.elapsedMilliseconds} '
        'queued=${started?.length ?? 0} result=$outcome',
      );
      if (identical(_carSearch, selection)) {
        _carSearch = null;
        _carSearchingGenre = null;
      }
      selection.cancel();
      if (started == null && outcome != 'cancelled') {
        // A one-shot ticket, not a genre supplied by the receiver. The
        // Android host converts it to a standard app error and PendingIntent.
        final ticket = 0x40000000 | (attempt & 0x3fffffff);
        _carRetry = (genre: genre, ticket: ticket);
        playbackState.add(
          playbackState.value.copyWith(
            errorCode: ticket,
            errorMessage: _carRadioMessage(outcome, genre),
          ),
        );
      }
    }
  }
}

String _radioFailure(RadioRequest request, {required bool searching}) {
  final error = request.lastFailure;
  if (offlineMode.value) return 'offline_mode';
  if ((searching && request.expired) || error is TimeoutException) {
    return searching ? 'search_timeout' : 'playback_timeout';
  }
  if (error is SocketException ||
      error is http.ClientException ||
      error is HttpException ||
      error is TlsException)
    return 'network_error';
  if (!searching) return 'playback_error';
  return error == null ? 'no_results' : 'catalog_error';
}

String _carRadioMessage(String cause, RadioGenre genre) {
  final it = languageSetting.languageCode == 'it';
  final message = switch (cause) {
    'offline_mode' => it ? 'Modalità offline attiva' : 'Offline mode is on',
    'no_network' =>
      it ? 'Connessione Internet assente' : 'No internet connection',
    'network_error' =>
      it
          ? 'Errore di rete. Verifica la connessione'
          : 'Network error. Check your connection',
    'search_timeout' =>
      it
          ? 'Ricerca scaduta. Verifica la connessione'
          : 'Search timed out. Check your connection',
    'playback_timeout' => it ? 'Tempo di avvio scaduto' : 'Playback timed out',
    'no_results' => it ? 'Nessun brano disponibile' : 'No tracks available',
    'catalog_error' => it ? 'Catalogo non disponibile' : 'Catalog unavailable',
    _ => it ? 'Riproduzione non riuscita' : 'Playback failed',
  };
  return 'Radio ${genre.label} · $message';
}
