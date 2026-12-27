import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:musify/services/youtube_stream_policy.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

const _video = 'abcdefghijk';

class _Fixture {
  _Fixture({
    this.primaryHasAudio = false,
    this.androidStatus = 'OK',
    this.androidProbe = 200,
    this.exactVideo = true,
  });

  final bool primaryHasAudio, exactVideo;
  final String androidStatus;
  final int androidProbe;
  final clients = <String>[];
  final agents = <String, String?>{};

  http.Client transport() => MockClient((req) async {
    if (req.method == 'HEAD') {
      agents[req.url.path] = req.headers['user-agent'];
      return http.Response(
        '',
        req.url.path == '/android' ? androidProbe : 200,
        request: req,
      );
    }
    if (req.method == 'GET') {
      return http.Response(
        '<meta property="og:url" content="https://www.youtube.com/watch?v=$_video">'
        '<div id="player"></div><script>ytcfg.set({"INNERTUBE_CONTEXT":'
        '{"client":{"visitorData":"fixture"}}});</script>',
        200,
        request: req,
      );
    }
    final name =
        (jsonDecode(req.body)['context']['client']['clientName'] as String);
    clients.add(name);
    final path = '/${name.toLowerCase()}';
    final audio = name == 'IOS_PRODUCER' || primaryHasAudio;
    return http.Response(
      jsonEncode({
        'playabilityStatus': {
          'status': name == 'ANDROID' ? androidStatus : 'OK',
        },
        'videoDetails': {'videoId': exactVideo ? _video : 'zzzzzzzzzzz'},
        'streamingData': {
          'adaptiveFormats': [
            {
              'url': 'https://r1.googlevideo.com$path',
              'itag': audio ? 140 : 136,
              'mimeType': audio
                  ? 'audio/mp4; codecs="mp4a.40.2"'
                  : 'video/mp4; codecs="avc1.64001f"',
              'bitrate': 128000,
              'contentLength': '1024',
              'qualityLabel': '720p',
              'width': 1280,
              'height': 720,
              'fps': 30,
            },
          ],
        },
      }),
      200,
      request: req,
    );
  });
}

void main() {
  Future<StreamManifest> resolve(
    _Fixture fixture,
    YouTubeStreamPolicy policy, {
    bool advanced = true,
  }) async {
    final youtube = YoutubeExplode(
      httpClient: YoutubeHttpClient(fixture.transport()),
    );
    try {
      return await policy.resolveManifest(
        youtube,
        _video,
        advancedEnabled: advanced,
        timeout: const Duration(seconds: 2),
      );
    } finally {
      youtube.close();
    }
  }

  test(
    'third client follows two verified video-only results and restores headers',
    () async {
      final fixture = _Fixture();
      final policy = YouTubeStreamPolicy();
      final manifest = await resolve(fixture, policy);
      expect(fixture.clients, ['VISIONOS', 'ANDROID', 'IOS_PRODUCER']);
      final uri = manifest.audioOnly.single.url;
      final restartedPolicy = YouTubeStreamPolicy();
      expect(
        restartedPolicy.restoreRecord(policy.cacheRecord(uri)),
        uri.toString(),
      );
      expect(
        restartedPolicy.headersFor(uri)['user-agent'],
        fixture.agents['/ios_producer'],
      );
      expect(fixture.agents['/ios_producer'], contains('youtubeproducer'));
    },
  );

  test(
    'primary success and standard operation never try the additional client',
    () async {
      for (final advanced in [true, false]) {
        final fixture = _Fixture(primaryHasAudio: true);
        expect(
          (await resolve(
            fixture,
            YouTubeStreamPolicy(),
            advanced: advanced,
          )).audioOnly,
          hasLength(1),
        );
        expect(fixture.clients, ['VISIONOS']);
        expect(fixture.agents, hasLength(1));
      }
      final standard = _Fixture();
      expect(
        (await resolve(
          standard,
          YouTubeStreamPolicy(),
          advanced: false,
        )).audioOnly,
        isEmpty,
      );
      expect(standard.clients, ['VISIONOS']);
    },
  );

  test(
    'login, mismatched IDs and non-successful probes never try iOS Producer',
    () async {
      for (final fixture in [
        _Fixture(androidStatus: 'LOGIN_REQUIRED'),
        _Fixture(exactVideo: false),
        for (final code in [403, 429, 503]) _Fixture(androidProbe: code),
      ]) {
        await expectLater(
          resolve(fixture, YouTubeStreamPolicy()),
          throwsException,
        );
        expect(fixture.clients, ['VISIONOS', 'ANDROID']);
      }
    },
  );
}
