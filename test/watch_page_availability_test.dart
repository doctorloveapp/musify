import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:youtube_explode_dart/src/reverse_engineering/pages/watch_page.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

const _id = 'abcdefghijk';

String _page(String status, {String? id = _id}) {
  final data = jsonEncode({
    'playabilityStatus': {'status': status},
    if (id != null) 'videoDetails': {'videoId': id},
  });
  return '<div id="player"></div>'
      '<script>var ytInitialPlayerResponse = $data;</script>';
}

void main() {
  test('missing og:url and cookies with matching playable video', () async {
    final client = YoutubeHttpClient(
      MockClient((req) async => http.Response(_page('OK'), 200, request: req)),
    );
    addTearDown(client.close);
    final page = await WatchPage.get(client, _id);
    expect(page.isVideoAvailable, isTrue);
  });

  test('missing marker never overrides explicit restrictions', () {
    for (final status in ['ERROR', 'LOGIN_REQUIRED', 'UNPLAYABLE']) {
      final page = WatchPage.parse(_page(status), VideoId(_id), {});
      expect(page.isVideoAvailable, isFalse);
    }
  });

  test('incomplete or mismatched pages are inconclusive', () {
    for (final html in [
      '<div id="player"></div>',
      _page('OK', id: 'zzzzzzzzzzz'),
      _page('OK', id: null),
      _page(''),
    ]) {
      final page = WatchPage.parse(html, VideoId(_id), {});
      expect(
        () => page.isVideoAvailable,
        throwsA(isA<TransientFailureException>()),
      );
    }
  });
}
