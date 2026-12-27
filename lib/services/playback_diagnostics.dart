import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import 'package:musify/services/logger_service.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

final _videoId = RegExp(r'^[A-Za-z0-9_-]{11}$');
final _httpStatus = RegExp(
  r'\b(?:HTTP(?:/\d(?:\.\d)?)?|status(?: code)?|response code|returned)[:= ]+([45]\d{2})\b',
  caseSensitive: false,
);

String _category(Object error) => switch (error) {
  RequestLimitExceededException() => 'rate_limit',
  VideoUnavailableException() => 'unavailable',
  VideoUnplayableException() => 'unplayable',
  TimeoutException() => 'timeout',
  SocketException() || http.ClientException() || HttpException() => 'network',
  HttpClientClosedException() => 'client_closed',
  TransientFailureException() => 'transient',
  PlayerException() => 'player',
  FormatException() => 'invalid_response',
  TypeError() => 'type_mismatch',
  YoutubeExplodeException() => 'catalog',
  _ => 'other',
};

/// Keep stable labels in obfuscated builds. Only pass constant event names.
/// Never interpolate server messages, headers, stream URLs or local paths.
extension PlaybackDiagnostics on Logger {
  void audioEvent(
    String event, {
    Object? id,
    Object? error,
    int? attempt,
    int? consecutive,
    String? client,
    String? reason,
    String? playability,
  }) {
    final code = error is PlayerException ? error.code : null;
    final status = error is FatalFailureException
        ? error.statusCode.toString()
        : code != null && code >= 400 && code < 600
        ? code.toString()
        : error == null
        ? null
        : _httpStatus.firstMatch(error.toString())?.group(1);
    final rawStatus =
        playability ??
        (error is VideoUnplayableException ? error.playabilityStatus : null);
    final playerStatus = rawStatus?.trim().toUpperCase();
    const knownStatuses = {
      'OK',
      'ERROR',
      'UNPLAYABLE',
      'LOGIN_REQUIRED',
      'AGE_CHECK_REQUIRED',
      'AGE_VERIFICATION_REQUIRED',
      'CONTENT_CHECK_REQUIRED',
      'LIVE_STREAM_OFFLINE',
      'LIVE_STREAM_UNPLAYABLE',
      'YPC_REQUIRED',
    };
    log(
      [
        '[audio]',
        event,
        if (id is String && _videoId.hasMatch(id)) 'video=$id',
        if (attempt != null) 'attempt=$attempt',
        if (error != null) 'cause=${_category(error)}',
        if (client != null) 'client=$client',
        if (reason != null) 'reason=$reason',
        if (playerStatus != null)
          'playability=${knownStatuses.contains(playerStatus) ? playerStatus : 'UNKNOWN'}',
        if (code != null) 'playerCode=$code',
        if (status != null) 'http=$status',
        if (consecutive != null) 'temporaryFailures=$consecutive',
      ].join(' '),
    );
  }
}
