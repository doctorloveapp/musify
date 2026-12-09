import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/widgets/now_playing/whole_lyric_lines.dart';

void main() {
  testWidgets(
    'a wrapped verse keeps whole visual rows, not partial neighboring glyphs',
    (tester) async {
      final controller = ScrollController(initialScrollOffset: 15);
      final capture = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: RepaintBoundary(
              key: capture,
              child: ColoredBox(
                color: Colors.white,
                child: SizedBox(
                  width: 220,
                  height: 50,
                  child: SingleChildScrollView(
                    controller: controller,
                    child: const Padding(
                      padding: EdgeInsets.symmetric(vertical: 10),
                      child: WholeLyricLines(
                        child: Text(
                          'AAA\nBBB\nCCC\nDDD\nEEE',
                          style: TextStyle(
                            fontSize: 20,
                            height: 1,
                            color: Colors.red,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(() async {
        final boundary =
            capture.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await boundary.toImage();
        final bytes = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        var middle = 0;
        for (var y = 0; y < image.height; y++) {
          for (var x = 0; x < image.width; x++) {
            final index = (y * image.width + x) * 4;
            final red =
                bytes.getUint8(index) > 200 && bytes.getUint8(index + 1) < 80;
            if (y < 15 || y >= 35)
              expect(red, isFalse, reason: 'clipped glyph at y=$y');
            else if (red)
              middle++;
          }
        }
        expect(middle, greaterThan(0));
        image.dispose();
      });
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    },
  );

  testWidgets(
    'scroll hides partially clipped rows at both edges, including during movement',
    (tester) async {
      final controller = ScrollController(initialScrollOffset: 15);
      final capture = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: RepaintBoundary(
              key: capture,
              child: ColoredBox(
                color: Colors.white,
                child: SizedBox(
                  width: 220,
                  height: 90,
                  child: ListView.builder(
                    controller: controller,
                    itemCount: 20,
                    itemExtent: 40,
                    addRepaintBoundaries: false,
                    padding: EdgeInsets.zero,
                    itemBuilder: (_, i) => WholeLyricLines(
                      child: Center(
                        child: Text(
                          'Row$i',
                          style: const TextStyle(
                            fontSize: 20,
                            height: 1,
                            color: Colors.red,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      Future<int> redPixels(int startY, int endY) async {
        final boundary =
            capture.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await boundary.toImage();
        final bytes = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        var pixels = 0;
        for (var y = startY; y < endY; y++) {
          for (var x = 0; x < image.width; x++) {
            final index = (y * image.width + x) * 4;
            if (bytes.getUint8(index) > 200 && bytes.getUint8(index + 1) < 80)
              pixels++;
          }
        }
        image.dispose();
        return pixels;
      }

      // At offset 15 row 0 and row 2 straddle the top and bottom; row 1 is whole.
      await tester.runAsync(() async {
        expect(await redPixels(0, 20), 0);
        expect(await redPixels(25, 65), greaterThan(0));
        expect(await redPixels(70, 90), 0);
      });
      controller.jumpTo(25);
      await tester.pump();
      await tester.runAsync(() async {
        expect(await redPixels(0, 12), 0);
        expect(await redPixels(22, 50), greaterThan(0));
        expect(await redPixels(62, 86), greaterThan(0));
      });
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    },
  );
}
