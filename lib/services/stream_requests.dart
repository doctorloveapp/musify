import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import 'package:musify/services/playback_error_recovery.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

typedef StreamKey = ({String id, String quality, bool advanced, bool proxy});
const streamRetryDelay = Duration(milliseconds: 800);

/// One recovery budget per load. A foreground listener may take over work
/// started by a preload, even after the preload generation has changed.
class StreamDemand {
  StreamDemand(this._active, {bool allowRetry = true, this.playback = false})
    : _used = !allowRetry;

  final bool Function() _active;
  final bool playback;

  bool get hasPlayback =>
      _active() &&
      (playback || _listeners.any((listener) => listener.hasPlayback));
  bool _used;
  final _listeners = <StreamDemand>[];

  bool call() =>
      _active() &&
      (_listeners.isEmpty || _listeners.any((listener) => listener()));

  void _join(StreamDemand listener) {
    _listeners.add(listener);
    if (_used) listener._markUsed();
  }

  void _markUsed() {
    _used = true;
    for (final listener in _listeners) {
      listener._markUsed();
    }
  }

  bool get _eligible =>
      !_used &&
      _active() &&
      (_listeners.isEmpty || _listeners.any((listener) => listener._eligible));

  bool reserveRetry() {
    if (!_eligible) return false;
    _markUsed();
    return true;
  }
}

/// Keep the underlying operation registered even if a caller stops waiting.
/// A retired request may finish, but cannot publish or evict its replacement.
class StreamRequests<T> {
  final _pending = <StreamKey, ({Future<T?> future, StreamDemand demand})>{};

  void invalidate(String id) => _pending.removeWhere((k, _) => k.id == id);

  Future<T?> run(
    StreamKey key,
    Future<T?> Function(StreamDemand current) load, {
    StreamDemand? demand,
  }) {
    final listener = demand ?? StreamDemand(() => true);
    final existing = _pending[key];
    if (existing != null) {
      existing.demand._join(listener);
      return existing.future;
    }
    late final Future<T?> pending;
    bool ownsKey() => identical(_pending[key]?.future, pending);
    final current = StreamDemand(ownsKey).._join(listener);
    pending = Future<T?>.microtask(() async {
      try {
        if (!current()) return null;
        final value = await load(current);
        return current() ? value : null;
      } finally {
        if (ownsKey()) _pending.remove(key);
      }
    });
    _pending[key] = (future: pending, demand: current);
    return pending;
  }
}

final _statusPattern = RegExp(
  r'\b(?:HTTP(?:/\d(?:\.\d)?)?|status(?: code)?|response code|returned)[:= ]+([45]\d{2})\b',
  caseSensitive: false,
);

int? streamHttpStatus(Object error) {
  if (error is RequestLimitExceededException) return 429;
  if (error is FatalFailureException) return error.statusCode;
  if (error is PlayerException && error.code >= 400 && error.code < 600) {
    return error.code;
  }
  final text = error is PlayerException
      ? error.message ?? ''
      : error.toString();
  final code =
      _statusPattern.firstMatch(text)?.group(1) ??
      RegExp(r'(?:^|:\s+)(401|403|404|429)\b').firstMatch(text)?.group(1);
  return code == null ? null : int.parse(code);
}

PlaybackFailure classifyStreamFailure(Object? error) {
  if (error == null || error is VideoUnplayableException)
    return PlaybackFailure.track;
  final status = streamHttpStatus(error);
  if (status == 429) return PlaybackFailure.rateLimited;
  if (status == 401 || status == 403) return PlaybackFailure.refused;
  if (status == 404) return PlaybackFailure.track;
  if (isTemporaryStreamError(error)) return PlaybackFailure.temporary;
  return PlaybackFailure.unknown;
}

bool isTemporaryStreamError(Object error) {
  if (error is VideoUnplayableException ||
      error is RequestLimitExceededException ||
      error is FatalFailureException)
    return false;
  final status = streamHttpStatus(error);
  if (status != null) return const {500, 502, 503, 504}.contains(status);
  if (error is PlayerException) {
    final message = error.message ?? '';
    // just_audio 0.10.6 Android reports ExoPlaybackException.TYPE_SOURCE
    // instead of the underlying network code. Only eligible for HTTPS audio.
    if (error.code == 0 && message.toLowerCase() == 'source error') return true;
    return const {2001, 2002, 500, 502, 503, 504}.contains(error.code) ||
        RegExp(
          r'\b(500|502|503|504|timeout|timed out|connection reset|network connection failed)\b',
          caseSensitive: false,
        ).hasMatch(message);
  }
  return error is TimeoutException ||
      error is SocketException ||
      error is HttpException ||
      error is http.ClientException ||
      error is HttpClientClosedException ||
      error is TransientFailureException;
}

/// One isolated retry. Never close the shared client used by other features.
Future<T?> recoverStreamLookup<T>({
  required Future<T?> Function() first,
  required Future<T?> Function(YoutubeExplode) retry,
  required bool Function() current,
  bool Function()? reserveRetry,
  void Function(Object error)? onRetry,
  Duration delay = streamRetryDelay,
}) async {
  try {
    return await first();
  } catch (error) {
    if (!isTemporaryStreamError(error) || !current()) rethrow;
    if (reserveRetry != null && !reserveRetry()) rethrow;
    await Future<void>.delayed(delay);
    if (!current()) return null;
    onRetry?.call(error);
    final client = YoutubeExplode();
    try {
      return await retry(client).timeout(const Duration(seconds: 8));
    } finally {
      client.close();
    }
  }
}
