import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/widgets/fallback_track_artwork.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late File thumbnail;
  setUpAll(() async {
    thumbnail = File('artifacts/live-thumbnail-fixture.png').absolute;
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawColor(Colors.blue, BlendMode.src);
    final picture = recorder.endRecording();
    final image = await picture.toImage(32, 32);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await thumbnail.writeAsBytes(bytes!.buffer.asUint8List());
    image.dispose();
    picture.dispose();
    final provider = ResizeImage(
      FileImage(File(thumbnail.uri.toFilePath())),
      width: 960,
      height: 960,
      policy: ResizeImagePolicy.fit,
    );
    final ready = Completer<void>();
    final stream = provider.resolve(ImageConfiguration.empty);
    final listener = ImageStreamListener(
      (_, __) {
        if (!ready.isCompleted) ready.complete();
      },
      onError: (Object e, StackTrace? s) {
        if (!ready.isCompleted) ready.completeError(e, s);
      },
    );
    stream.addListener(listener);
    await ready.future;
    stream.removeListener(listener);
  });
  testWidgets(
    'broken full-size live cover uses existing thumbnail and stays on it across rebuilds',
    (tester) async {
      final item = MediaItem(
        id: 'recorded-live',
        title: 'Live recording',
        artUri: File('artifacts/no-cover-found.jpg').absolute.uri,
        extras: {'lowResImage': thumbnail.uri.toString()},
      );
      Widget view() => MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 160,
            height: 160,
            child: FallbackTrackArtwork(
              metadata: item,
              fallback: const Text('missing'),
            ),
          ),
        ),
      );
      await tester.pumpWidget(view());
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 120)),
      );
      await tester.pump();
      await tester.pump();
      expect(find.byType(RawImage), findsOneWidget);
      expect(find.text('missing'), findsNothing);
      await tester.pumpWidget(view());
      await tester.pump();
      expect(find.byType(RawImage), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
