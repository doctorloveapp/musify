import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:musify/services/data_manager.dart';
import 'package:musify/services/stream_url_cache.dart';
import 'package:musify/services/youtube_stream_policy.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

class _TrackingClient extends MockClient {
  _TrackingClient(super.fn);
  bool closed = false;
  @override
  void close() {
    closed = true;
    super.close();
  }
}

AudioOnlyStreamInfo _stream(String url) => AudioOnlyStreamInfo(
  VideoId('abcdefghijk'),
  140,
  Uri.parse(url),
  StreamContainer.mp4,
  const FileSize(1024),
  const Bitrate(128000),
  'aac',
  'medium',
  [],
  http.MediaType('audio', 'mp4'),
  null,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Box box;
  late DateTime clock;
  String urlIn(int seconds) =>
      'https://r1.googlevideo.com/videoplayback?expire=${clock.millisecondsSinceEpoch ~/ 1000 + seconds}';
  StreamUrlCache reader({Future<bool> Function(Uri)? validate}) =>
      StreamUrlCache(
        restoreAdvanced: (_) => null,
        validateAdvanced: (_) async => false,
        validateStandard: validate ?? (_) async => true,
        now: () => clock,
      );
  Future<void> put(
    String key,
    dynamic value, {
    Duration age = Duration.zero,
  }) async {
    await box.putAll({key: value, '${key}_date': clock.subtract(age)});
  }

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('musify_stream_cache_');
    Hive.init(root.path);
    box = await Hive.openBox('cache');
    for (final name in ['user', 'settings', 'userNoBackup', 'localLibrary']) {
      await Hive.openBox(name);
    }
  });
  setUp(() async {
    await clearCache();
    clock = DateTime.now();
  });
  tearDownAll(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });

  test('discard only the rejected standard or advanced URL', () async {
    final rejected = urlIn(500);
    final fresh = urlIn(600);
    for (final value in [
      rejected,
      {'url': rejected},
    ]) {
      await put('song', value);
      await reader().discardRejected('song', rejected);
      expect(box.containsKey('song'), isFalse);
      expect(box.containsKey('song_date'), isFalse);
      await put('song', fresh);
      await reader().discardRejected('song', rejected);
      expect(box.get('song'), fresh);
    }
  });

  test('cache validation respects HTTP 429 on both paths', () async {
    final uri = Uri.parse(urlIn(500));
    final client = MockClient(
      (request) async => http.Response('', 429, request: request),
    );
    await expectLater(
      YouTubeStreamPolicy().validateCachedUri(uri, client: client),
      throwsA(isA<RequestLimitExceededException>()),
    );
    await expectLater(
      validateStandardStreamUri(uri, clientFactory: () => client),
      throwsA(isA<RequestLimitExceededException>()),
    );
  });

  test(
    'expire overrides fresh timestamps and evicts data, date and RAM',
    () async {
      final expired = urlIn(-1);
      await addOrUpdateData('cache', 'normal', expired);
      expect(await getData('cache', 'normal'), expired);
      var calls = 0;
      expect(
        await reader(
          validate: (_) async {
            calls++;
            return true;
          },
        ).read('normal', maxAge: const Duration(hours: 3)),
        isNull,
      );
      expect(calls, 0);
      expect(box.containsKey('normal'), isFalse);
      expect(box.containsKey('normal_date'), isFalse);
      expect(await getData('cache', 'normal'), isNull);
    },
  );

  test('one-minute safety margin, absent and unparsable expire', () {
    expect(isStreamUrlExpired(urlIn(60), now: clock), isTrue);
    expect(isStreamUrlExpired(urlIn(61), now: clock), isFalse);
    expect(isStreamUrlExpired('https://host/audio', now: clock), isFalse);
    expect(
      isStreamUrlExpired('https://host/audio?expire=bad', now: clock),
      isFalse,
    );
  });

  test('recent URL avoids HEAD without refreshing its timestamp', () async {
    final url = urlIn(7200);
    await put('recent', url);
    final date = box.get('recent_date');
    expect(
      await reader(validate: (_) => throw StateError('unexpected HEAD'))
          .read('recent', maxAge: const Duration(hours: 3)),
      url,
    );
    expect(box.get('recent_date'), date);
  });

  test(
    'older URL is validated; expiration is checked again after await',
    () async {
      final url = urlIn(61);
      await put('old', url, age: const Duration(hours: 2));
      var calls = 0;
      final cache = reader(
        validate: (_) async {
          calls++;
          clock = clock.add(const Duration(seconds: 2));
          return true;
        },
      );
      expect(await cache.read('old', maxAge: const Duration(hours: 3)), isNull);
      expect(calls, 1);
    },
  );

  test(
    'failed late validation cannot remove a concurrently refreshed URL',
    () async {
      await put('race', urlIn(7200), age: const Duration(hours: 2));
      final entered = Completer<void>();
      final head = Completer<bool>();
      final pending = reader(
        validate: (_) {
          entered.complete();
          return head.future;
        },
      ).read('race', maxAge: const Duration(hours: 3));
      await entered.future;
      final fresh = '${urlIn(10800)}&fresh=1';
      await addOrUpdateData('cache', 'race', fresh);
      final date = box.get('race_date');
      head.complete(false);
      expect(await pending, isNull);
      expect(box.get('race'), fresh);
      expect(box.get('race_date'), date);
      expect(await getData('cache', 'race'), fresh);
    },
  );

  test('same-date replacement is protected by value fingerprint too', () async {
    await put('race', {
      'url': 'old',
      'headers': {'client': 'old'},
    });
    final snapshot = await readCacheEntrySnapshot(
      'race',
      maxAge: const Duration(hours: 3),
    );
    await box.put('race', {
      'url': 'old',
      'headers': {'client': 'new'},
    });
    expect(await discardCacheEntryIfUnchanged(snapshot!), isFalse);
    expect(box.get('race')['headers']['client'], 'new');
  });

  test('advanced headers and standard URL keys remain separate', () async {
    final policy = YouTubeStreamPolicy();
    final advanced = urlIn(7200);
    final standard = '${urlIn(7200)}&standard=1';
    await put('advanced', {
      'version': 1,
      'url': advanced,
      'headers': {'user-agent': 'original-client'},
    }, age: const Duration(hours: 2));
    await put('standard', standard);
    var advancedCalls = 0;
    final cache = StreamUrlCache(
      restoreAdvanced: policy.restoreRecord,
      validateAdvanced: (uri) async {
        advancedCalls++;
        expect(policy.headersFor(uri)['user-agent'], 'original-client');
        return true;
      },
      validateStandard: (_) =>
          throw StateError('unexpected standard validation'),
      now: () => clock,
    );
    expect(
      await cache.read(
        'advanced',
        maxAge: const Duration(hours: 3),
        advancedEnabled: true,
      ),
      advanced,
    );
    expect(
      await cache.read('standard', maxAge: const Duration(hours: 3)),
      standard,
    );
    expect(advancedCalls, 1);
    expect(box.get('standard'), isA<String>());
    expect(box.get('advanced'), isA<Map>());
  });

  test('HEAD timeout returns false and closes owned client', () async {
    final never = Completer<http.Response>();
    final client = _TrackingClient((_) => never.future);
    expect(
      await validateStandardStreamUri(
        Uri.parse('https://host/audio'),
        clientFactory: () => client,
        timeout: const Duration(milliseconds: 20),
      ),
      isFalse,
    );
    expect(client.closed, isTrue);
    never.complete(http.Response('', 200));
  });

  test('HEAD accepts only success and closes client on errors', () async {
    for (final status in [200, 204, 401, 403, 500]) {
      final client = _TrackingClient((_) async => http.Response('', status));
      expect(
        await validateStandardStreamUri(
          Uri.parse('https://host/audio'),
          clientFactory: () => client,
        ),
        status < 300,
      );
      expect(client.closed, isTrue);
    }
    final client = _TrackingClient(
      (_) => throw const SocketException('offline'),
    );
    expect(
      await validateStandardStreamUri(
        Uri.parse('https://host/audio'),
        clientFactory: () => client,
      ),
      isFalse,
    );
    expect(client.closed, isTrue);
  });

  test(
    'successful validation keeps the original age and standard proxy URI',
    () async {
      final proxy = Uri.parse(
        'https://configured-proxy.example/audio?id=abcdefghijk',
      );
      await put('proxy', proxy.toString(), age: const Duration(hours: 2));
      final date = box.get('proxy_date');
      final cache = reader(
        validate: (uri) => validateStandardStreamUri(
          uri,
          clientFactory: () => MockClient((request) async {
            expect(request.url, proxy);
            return http.Response('', 200);
          }),
        ),
      );
      expect(
        await cache.read('proxy', maxAge: const Duration(hours: 3)),
        proxy.toString(),
      );
      expect(box.get('proxy_date'), date);
    },
  );

  test('TTL fallback and invalidation never touch permanent boxes', () async {
    await Hive.box('localLibrary').put('keep', 'local:42');
    await put('tooOld', 'https://host/audio', age: const Duration(hours: 4));
    expect(
      await reader().read('tooOld', maxAge: const Duration(hours: 3)),
      isNull,
    );
    expect(box.containsKey('tooOld_date'), isFalse);
    expect(Hive.box('localLibrary').get('keep'), 'local:42');
  });

  test('selected stream RAM respects expire, TTL and header identity', () {
    final cache = SelectedAudioStreamCache(now: () => clock);
    final stream = _stream(urlIn(61));
    cache['advanced'] = (
      stream: stream,
      resolvedAt: clock,
      headers: {'client': 'advanced'},
    );
    cache['normal'] = (
      stream: _stream('https://host/audio'),
      resolvedAt: clock,
      headers: {},
    );
    expect(cache['advanced']!.headers, {'client': 'advanced'});
    clock = clock.add(const Duration(seconds: 2));
    expect(cache['advanced'], isNull);
    expect(cache['normal'], isNotNull);
    clock = clock.add(const Duration(hours: 1));
    expect(cache['normal'], isNull);
  });

  test(
    'selected stream RAM remains bounded and explicit invalidation works',
    () {
      final cache = SelectedAudioStreamCache(now: () => clock);
      final entry = (
        stream: _stream('https://host/audio'),
        resolvedAt: clock,
        headers: <String, String>{},
      );
      for (var i = 0; i < 51; i++) {
        cache['key$i'] = entry;
      }
      expect(cache['key0'], isNull);
      expect(cache['key1'], isNotNull);
      cache.remove('key1');
      expect(cache['key1'], isNull);
    },
  );
}
