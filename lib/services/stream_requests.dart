import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import 'package:musify/services/playback_error_recovery.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

typedef StreamKey = ({String id, String quality, bool advanced, bool proxy});

/// Keep the underlying operation registered even if a caller stops waiting.
/// A retired request may finish, but cannot publish or evict its replacement.
class StreamRequests<T> {
  final _pending = <StreamKey, Future<T?>>{};

  void invalidate(String id) => _pending.removeWhere((k, _) => k.id == id);

  Future<T?> run(
    StreamKey key,
    Future<T?> Function(bool Function() current) load,
  ) {
    final existing = _pending[key];
    if (existing != null) return existing;
    late final Future<T?> pending;
    bool current() => identical(_pending[key], pending);
    pending = Future<T?>.microtask(() async {
      try {
        if (!current()) return null;
        final value = await load(current);
        return current() ? value : null;
      } finally {
        if (current()) unawaited(_pending.remove(key));
      }
    });
    return _pending[key] = pending;
  }
}

PlaybackFailure classifyStreamFailure(Object? error) {
  if (error is RequestLimitExceededException ||
      (error is PlayerException && error.code == 429) ||
      (error is http.ClientException &&
          RegExp(r'\b429\b').hasMatch(error.message)) ||
      (error is PlayerException &&
          RegExp(r'\b429\b').hasMatch(error.message ?? ''))) {
    return PlaybackFailure.rateLimited;
  }
  return error != null && isTemporaryStreamError(error)
      ? PlaybackFailure.temporary
      : PlaybackFailure.track;
}

bool isTemporaryStreamError(Object error) {
  if (error is VideoUnplayableException ||
      error is RequestLimitExceededException ||
      error is FatalFailureException)
    return false;
  final message = error is PlayerException
      ? error.message ?? ''
      : error.toString();
  if (RegExp(r'\b(401|403|404|429)\b').hasMatch(message)) return false;
  if (error is PlayerException) {
    // just_audio 0.10.6 Android reports ExoPlaybackException.TYPE_SOURCE
    // instead of the underlying network code. Only eligible for HTTPS audio.
    if (error.code == 0 && message.toLowerCase() == 'source error') return true;
    if (const {401, 403, 404, 429}.contains(error.code)) return false;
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
  void Function(Object error)? onRetry,
  Duration delay = const Duration(milliseconds: 350),
}) async {
  try {
    return await first();
  } catch (error) {
    if (!isTemporaryStreamError(error) || !current()) rethrow;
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
