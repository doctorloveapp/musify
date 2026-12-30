import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:musify/constants/clients.dart';
import 'package:musify/main.dart' show logger;
import 'package:musify/services/logger_service.dart';
import 'package:musify/services/playback_diagnostics.dart';
import 'package:musify/services/playback_error_recovery.dart';
import 'package:musify/services/stream_requests.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

typedef ManifestLookup = Future<StreamManifest> Function(
  YoutubeExplode youtube,
  String songId,
  YoutubeApiClient client,
);

final youtubeStreamPolicy = YouTubeStreamPolicy(diagnostics: logger);

/// Stream URLs and their resolving client stay paired, including cache restores.
/// Client fallback is opt-in and never changes proxy settings or playback queues.
class YouTubeStreamPolicy {
  YouTubeStreamPolicy({ManifestLookup? lookup, Logger? diagnostics})
    : _manifestLookup = lookup,
      _log = diagnostics;

  final Logger? _log;
  final ManifestLookup? _manifestLookup;
  final _contexts = <String, Map<String, String>>{};
  static const _maximumContexts = 256;
  static const _allowedHeaders = {
    'user-agent',
    'x-youtube-client-name',
    'x-youtube-client-version',
    'origin',
    'referer',
  };

  Future<StreamManifest> _lookupManifest(
    YoutubeExplode youtube,
    String songId,
    YoutubeApiClient client,
    void Function(String) onStage,
  ) =>
      _manifestLookup?.call(youtube, songId, client) ??
      youtube.videos.streams.getManifest(
        songId,
        ytClients: [client],
        retryBudget: 1,
        onStage: onStage,
      );

  static bool isYouTubeStreamUri(Uri uri) =>
      uri.scheme == 'https' &&
      uri.userInfo.isEmpty &&
      (uri.host == 'googlevideo.com' ||
          uri.host.endsWith('.googlevideo.com') ||
          uri.host == 'youtube.com' ||
          uri.host.endsWith('.youtube.com'));

  Future<StreamManifest> resolveManifest(
    YoutubeExplode youtube,
    String songId, {
    required bool advancedEnabled,
    required Duration timeout,
    bool Function()? current,
    bool Function()? hasPlayback,
    bool Function()? reserveRecovery,
  }) async {
    final watch = Stopwatch()..start();
    var stage = 'manifest';
    void markStage(String value) => stage = value;
    // Only the active playback request can spend the shared recovery budget.
    // Fetch fresh metadata with the same client, never replay a rejected URL.
    StreamValidationRefused? deferred;
    Future<StreamManifest> primary(
      YoutubeApiClient client, {
      StreamValidationRefused? pending,
    }) async {
      final label = _clientLabel(client);
      var retries = 0;
      while (true) {
        if (pending case final StreamValidationRefused refusal) {
          final delay = streamRetryDelay * (retries + 1);
          String? reason;
          if (retries >= 2) {
            reason = 'exhausted';
          } else if (current?.call() == false) {
            reason = 'cancelled';
          } else if (hasPlayback?.call() != true) {
            if (retries == 0) deferred = refusal;
            reason = 'no_active_playback';
          } else if (timeout - watch.elapsed <= delay) {
            reason = 'deadline';
          } else if (retries == 0 && reserveRecovery?.call() != true) {
            reason = 'budget_used';
          }
          if (reason != null) {
            _log?.audioEvent(
              'manifest.validation_skipped',
              id: songId,
              client: label,
              reason: reason,
              attempt: retries,
              elapsed: watch.elapsed,
            );
            throw refusal;
          }
          await Future<void>.delayed(delay);
          if (hasPlayback?.call() != true ||
              current?.call() == false ||
              watch.elapsed >= timeout) {
            _log?.audioEvent(
              'manifest.validation_skipped',
              id: songId,
              client: label,
              reason: watch.elapsed >= timeout ? 'deadline' : 'cancelled',
              elapsed: watch.elapsed,
            );
            throw refusal;
          }
          retries++;
          _log?.audioEvent(
            'manifest.validation_retry',
            id: songId,
            client: label,
            error: refusal,
            stage: 'validation_head',
            attempt: retries,
            elapsed: watch.elapsed,
          );
        }
        final remaining = timeout - watch.elapsed;
        if (remaining <= Duration.zero || current?.call() == false) {
          throw TimeoutException('Playback request expired');
        }
        stage = 'manifest';
        try {
          const cap = Duration(seconds: 8);
          final limit = advancedEnabled && remaining > cap ? cap : remaining;
          final result = await _lookupManifest(
            youtube,
            songId,
            client,
            markStage,
          ).timeout(limit);
          if (retries > 0) {
            _log?.audioEvent(
              'manifest.validation_recovered',
              id: songId,
              client: label,
              attempt: retries,
              elapsed: watch.elapsed,
            );
          }
          return result;
        } on StreamValidationRefused catch (error) {
          pending = error;
        }
      }
    }

    if (!advancedEnabled) {
      // The application owns the retry budget, including the watch page.
      final client = _clientLabel(customClients.first);
      _log?.audioEvent('manifest.client_try', id: songId, client: client);
      try {
        final result = await primary(customClients.first);
        _log?.audioEvent(
          'manifest.resolved',
          id: songId,
          client: client,
          stage: stage,
          elapsed: watch.elapsed,
        );
        return result;
      } catch (error) {
        _log?.audioEvent(
          'manifest.fallback_skipped',
          id: songId,
          client: client,
          reason: 'advanced_disabled',
          error: error,
          stage: stage,
          elapsed: watch.elapsed,
        );
        rethrow;
      }
    }
    Object? lastError;
    StackTrace? lastStack;
    // Keep a refusal even if a later client reports only a generic error.
    // An explicit rejection or rate limit always takes precedence.
    void rememberFailure(Object error, StackTrace stack) {
      final prior = classifyStreamFailure(lastError);
      final next = classifyStreamFailure(error);
      if (prior == PlaybackFailure.refused ||
          (prior == PlaybackFailure.temporary &&
              next == PlaybackFailure.unknown))
        return;
      lastError = error;
      lastStack = stack;
    }

    var compatibleFallbackEligible = true;
    String? excludedReason;
    Duration attemptBudget() {
      final remaining = timeout - watch.elapsed;
      const maximum = Duration(seconds: 8);
      return remaining < maximum ? remaining : maximum;
    }

    StreamManifest rememberHeaders(
      StreamManifest manifest,
      YoutubeApiClient client,
    ) {
      final headers = _safeHeaders(clientRequestHeaders(client));
      for (final stream in manifest.audioOnly) {
        remember(stream.url, headers);
      }
      return manifest;
    }

    for (final client in [
      YoutubeApiClient.visionOs,
      YoutubeApiClient.android,
    ]) {
      final limit = attemptBudget();
      if (limit <= Duration.zero || current?.call() == false) break;
      stage = 'manifest';
      final label = _clientLabel(client);
      _log?.audioEvent('manifest.client_try', id: songId, client: label);
      try {
        final manifest = client == YoutubeApiClient.visionOs
            ? await primary(client)
            : await _lookupManifest(
                youtube,
                songId,
                client,
                markStage,
              ).timeout(limit);
        if (manifest.audioOnly.isNotEmpty) {
          _log?.audioEvent(
            'manifest.client_audio',
            id: songId,
            client: label,
            playability: 'OK',
            elapsed: watch.elapsed,
          );
          return rememberHeaders(manifest, client);
        }
        // Only a positively verified video-only response establishes a
        // compatibility failure. A missing or malformed response does not.
        final verifiedVideoOnly =
            manifest.verifiedPlayableResponse &&
            manifest.videoOnly.isNotEmpty &&
            manifest.audio.isEmpty &&
            manifest.hls.isEmpty;
        compatibleFallbackEligible &= verifiedVideoOnly;
        if (!verifiedVideoOnly) excludedReason ??= 'unverified_format_response';
        _log?.audioEvent(
          'manifest.client_no_audio',
          id: songId,
          client: label,
          playability: 'OK',
          reason: verifiedVideoOnly
              ? 'verified_video_only'
              : 'unverified_format_response',
        );
        rememberFailure(
          YoutubeExplodeException('No compatible audio streams'),
          StackTrace.current,
        );
      } catch (error, stack) {
        compatibleFallbackEligible = false;
        final reason = _failureReason(error);
        excludedReason ??= reason;
        _log?.audioEvent(
          'manifest.client_failed',
          id: songId,
          client: label,
          error: error,
          reason: reason,
          stage: stage,
          elapsed: watch.elapsed,
        );
        // Do not retry rate limits or explicit unplayable-content restrictions.
        if (classifyStreamFailure(error) == PlaybackFailure.rateLimited ||
            error is VideoUnplayableException ||
            (error is FatalFailureException &&
                (error.statusCode == 401 ||
                    (error.statusCode == 403 &&
                        stage != 'validation_head' &&
                        error is! StreamValidationRefused)))) {
          _log?.audioEvent(
            'manifest.fallback_skipped',
            id: songId,
            reason: reason,
          );
          rethrow;
        }
        // A foreground request may have joined during the secondary lookup.
        // Resume the deferred primary budget only after the secondary finishes.
        final refusal = deferred;
        if (client == YoutubeApiClient.android &&
            refusal != null &&
            identical(lastError, refusal) &&
            (error is StreamValidationRefused ||
                (stage == 'validation_head' && error is ArgumentError)) &&
            hasPlayback?.call() == true &&
            current?.call() != false) {
          _log?.audioEvent(
            'manifest.preload_handoff',
            id: songId,
            client: 'VISIONOS',
            elapsed: watch.elapsed,
          );
          final recovered = await primary(
            YoutubeApiClient.visionOs,
            pending: refusal,
          );
          if (recovered.audioOnly.isNotEmpty) {
            return rememberHeaders(recovered, YoutubeApiClient.visionOs);
          }
          throw refusal;
        }
        rememberFailure(error, stack);
        if (error is TimeoutException) break;
      }
    }
    final remaining = attemptBudget();
    if (compatibleFallbackEligible &&
        lastError != null &&
        remaining > Duration.zero &&
        current?.call() != false) {
      stage = 'manifest';
      const client = YoutubeApiClient.iosProducer;
      const label = 'IOS_PRODUCER';
      _log?.audioEvent(
        'manifest.client_try',
        id: songId,
        client: label,
        reason: 'both_video_only',
      );
      try {
        final manifest = await _lookupManifest(
          youtube,
          songId,
          client,
          markStage,
        ).timeout(remaining);
        if (manifest.verifiedPlayableResponse &&
            manifest.audioOnly.isNotEmpty) {
          _log?.audioEvent(
            'manifest.client_audio',
            id: songId,
            client: label,
            playability: 'OK',
            elapsed: watch.elapsed,
          );
          return rememberHeaders(manifest, client);
        }
        _log?.audioEvent(
          'manifest.client_rejected',
          id: songId,
          client: label,
          reason: 'unverified_audio_response',
        );
      } on Exception catch (error) {
        _log?.audioEvent(
          'manifest.client_failed',
          id: songId,
          client: label,
          error: error,
          reason: _failureReason(error),
          stage: stage,
          elapsed: watch.elapsed,
        );
        if (error is VideoUnplayableException ||
            classifyStreamFailure(error) == PlaybackFailure.rateLimited ||
            classifyStreamFailure(error) == PlaybackFailure.refused)
          rethrow;
        // The extra attempt must not trigger a retry of the entire chain.
      }
    } else {
      _log?.audioEvent(
        'manifest.fallback_skipped',
        id: songId,
        reason: excludedReason ?? 'budget',
      );
    }
    if (lastError case final error?)
      Error.throwWithStackTrace(error, lastStack!);
    throw TimeoutException('YouTube stream lookup budget exhausted');
  }

  static String _clientLabel(YoutubeApiClient client) => switch (client) {
    YoutubeApiClient.visionOs => 'VISIONOS',
    YoutubeApiClient.android => 'ANDROID',
    YoutubeApiClient.iosProducer => 'IOS_PRODUCER',
    _ => 'OTHER',
  };

  static String _failureReason(Object error) {
    if (error is TimeoutException) return 'timeout';
    if (error is VideoUnplayableException) return 'playability_rejected';
    return switch (classifyStreamFailure(error)) {
      PlaybackFailure.rateLimited => 'rate_limit',
      PlaybackFailure.refused => 'http_refused',
      PlaybackFailure.temporary => 'temporary',
      _ => 'client_error',
    };
  }

  static Map<String, String> _safeHeaders(Map<String, String> headers) => {
    for (final entry in headers.entries)
      if (_allowedHeaders.contains(entry.key.toLowerCase()) &&
          !RegExp(r'[\r\n]').hasMatch(entry.value))
        entry.key.toLowerCase(): entry.value,
  };

  void remember(Uri uri, Map<String, String> headers) {
    if (!isYouTubeStreamUri(uri)) return;
    final key = uri.toString();
    _contexts.remove(key);
    _contexts[key] = Map.unmodifiable(_safeHeaders(headers));
    while (_contexts.length > _maximumContexts) {
      _contexts.remove(_contexts.keys.first);
    }
  }

  Map<String, String> headersFor(Uri uri) {
    if (!isYouTubeStreamUri(uri)) return const {};
    final headers = _contexts.remove(uri.toString());
    if (headers == null) return const {};
    _contexts[uri.toString()] = headers;
    return headers;
  }

  Map<String, dynamic>? cacheRecord(Uri uri) {
    if (!isYouTubeStreamUri(uri) || !_contexts.containsKey(uri.toString()))
      return null;
    return {'version': 1, 'url': uri.toString(), 'headers': headersFor(uri)};
  }

  String? restoreRecord(dynamic raw) {
    if (raw is! Map ||
        raw['version'] != 1 ||
        raw['url'] is! String ||
        raw['headers'] is! Map)
      return null;
    final uri = Uri.tryParse(raw['url']);
    if (uri == null || !isYouTubeStreamUri(uri)) return null;
    final headers = <String, String>{};
    for (final entry in (raw['headers'] as Map).entries) {
      if (entry.key is! String || entry.value is! String) return null;
      headers[entry.key] = entry.value;
    }
    remember(uri, headers);
    return uri.toString();
  }

  /// Manual redirects keep client headers away from arbitrary third-party hosts.
  Future<bool> validateCachedUri(
    Uri uri, {
    http.Client? client,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final ownedClient = client == null ? http.Client() : null;
    final transport = client ?? ownedClient!;
    final watch = Stopwatch()..start();
    final headers = headersFor(uri);
    try {
      for (var redirect = 0; redirect <= 3; redirect++) {
        if (!isYouTubeStreamUri(uri)) return false;
        final remaining = timeout - watch.elapsed;
        if (remaining <= Duration.zero) return false;
        final request = http.Request('HEAD', uri)..followRedirects = false;
        request.headers.addAll(headers);
        final response = await transport.send(request).timeout(remaining);
        final bodyBudget = timeout - watch.elapsed;
        if (bodyBudget <= Duration.zero) return false;
        await response.stream.drain<void>().timeout(bodyBudget);
        if (response.statusCode == 429) {
          throw RequestLimitExceededException(
            'Cached stream validation HTTP 429',
          );
        }
        if (response.statusCode >= 200 && response.statusCode < 300)
          return true;
        if (![301, 302, 303, 307, 308].contains(response.statusCode))
          return false;
        final location = response.headers['location'];
        if (location == null) return false;
        uri = uri.resolve(location);
      }
    } on RequestLimitExceededException {
      rethrow;
    } catch (_) {
      return false;
    } finally {
      ownedClient?.close();
    }
    return false;
  }
}
