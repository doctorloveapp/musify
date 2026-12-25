import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:musify/services/logger_service.dart';
import 'package:musify/services/playback_diagnostics.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

void main() {
  test('diagnostics keep HTTP status without copying credentials or paths', () {
    final logger = Logger();
    logger.audioEvent(
      'preload.failed',
      id: 'local:/secret/file.mp3',
      error: PlayerException(
        0,
        'HTTP 503 https://example.test/?token=secret Cookie: secret',
        0,
      ),
    );
    expect(logger.logs, contains('cause=player playerCode=0 http=503'));
    expect(logger.logs, isNot(contains('secret')));
    expect(logger.logs, isNot(contains('https')));
    expect(logger.logs, isNot(contains('Cookie')));
  });

  test('missing HTTP status remains unknown and video ID is preserved', () {
    final logger = Logger();
    logger.audioEvent(
      'stream.failed',
      id: 'abcdefghijk',
      error: VideoUnavailableException('unknown'),
    );
    expect(logger.logs, contains('video=abcdefghijk cause=unavailable'));
    expect(logger.logs, isNot(contains('http=')));
  });
}
