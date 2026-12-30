import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:musify/services/stream_requests.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

void main() {
  const key = (id: 'track', quality: 'high', advanced: false, proxy: false);

  test(
    'playback joins pending preload and invalidation retires only old work',
    () async {
      final requests = StreamRequests<String>();
      final old = Completer<String>();
      final fresh = Completer<String>();
      var calls = 0;
      final preload = requests.run(key, (current) async {
        calls++;
        final result = await old.future;
        expect(current(), isFalse);
        return result;
      });
      await Future<void>.delayed(Duration.zero);
      expect(requests.run(key, (_) async => fail('duplicate')), same(preload));
      requests.invalidate(key.id);
      final replacement = requests.run(key, (_) {
        calls++;
        return fresh.future;
      });
      old.complete('obsolete');
      expect(await preload, isNull);
      expect(
        requests.run(key, (_) async => fail('lost replacement')),
        same(replacement),
      );
      fresh.complete('new');
      expect(await replacement, 'new');
      expect(calls, 2);
    },
  );

  test(
    'foreground joins retired preload with one shared retry budget',
    () async {
      final urls = StreamRequests<String>();
      final manifests = StreamRequests<String>();
      final pending = Completer<void>();
      var preloadActive = true;
      final preload = urls.run(
        key,
        (owner) => manifests.run(key, (current) async {
          await pending.future;
          expect(current(), isTrue);
          expect(current.reserveRetry(), isTrue);
          expect(current.reserveRetry(), isFalse);
          return 'valid';
        }, demand: owner),
        demand: StreamDemand(() => preloadActive),
      );
      await Future<void>.delayed(Duration.zero);
      preloadActive = false;
      final playback = StreamDemand(() => true);
      final joined = urls.run(
        key,
        (_) async => fail('duplicate lookup'),
        demand: playback,
      );
      pending.complete();
      expect(await joined, 'valid');
      expect(await preload, 'valid');
      expect(playback.reserveRetry(), isFalse);
    },
  );

  test('different stream settings never share pending results', () async {
    final requests = StreamRequests<String>();
    final result = await Future.wait([
      requests.run(key, (_) async => 'high'),
      requests.run((
        id: 'track',
        quality: 'low',
        advanced: false,
        proxy: false,
      ), (_) async => 'low'),
      requests.run((
        id: 'track',
        quality: 'high',
        advanced: true,
        proxy: false,
      ), (_) async => 'advanced'),
      requests.run((
        id: 'track',
        quality: 'high',
        advanced: false,
        proxy: true,
      ), (_) async => 'proxy'),
    ]);
    expect(result, ['high', 'low', 'advanced', 'proxy']);
  });

  test('one retry for transient failures, never for explicit limits', () async {
    for (final error in [
      TimeoutException('test'),
      const SocketException('reset'),
      HttpClientClosedException(),
      TransientFailureException('temporary'),
    ]) {
      var attempts = 0;
      final result = await recoverStreamLookup<String>(
        first: () async => throw error,
        retry: (_) async {
          attempts++;
          return 'ok';
        },
        current: () => true,
        delay: Duration.zero,
      );
      expect(result, 'ok');
      expect(attempts, 1);
    }
    for (final error in [
      VideoUnavailableException('private'),
      RequestLimitExceededException('limit'),
      PlayerException(429, 'rate limited', 0),
      PlayerException(0, 'HTTP 403', 0),
    ]) {
      await expectLater(
        recoverStreamLookup<String>(
          first: () async => throw error,
          retry: (_) async => fail('unexpected retry'),
          current: () => true,
          delay: Duration.zero,
        ),
        throwsA(same(error)),
      );
    }
  });

  test('a number embedded in a URL is not an HTTP status', () {
    expect(
      streamHttpStatus(Exception('failed https://example.test/403?q=429')),
      isNull,
    );
  });

  test('retired request cannot retry after backoff', () async {
    var active = true;
    final result = await recoverStreamLookup<String>(
      first: () async {
        Timer.run(() => active = false);
        throw TimeoutException('network');
      },
      retry: (_) async => fail('stale retry'),
      current: () => active,
      delay: Duration.zero,
    );
    expect(result, isNull);
  });
}
