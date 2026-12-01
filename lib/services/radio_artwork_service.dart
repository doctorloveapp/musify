import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:musify/services/song_radio_service.dart';
import 'package:musify/utilities/artwork_provider.dart';

class VerifiedRadioArtwork {
  const VerifiedRadioArtwork(this.png, this.hash, this.color);
  final Uint8List png;
  final int hash;
  final List<int> color;

  bool resembles(VerifiedRadioArtwork other) {
    final delta = hash ^ other.hash;
    var distance = 0;
    for (var bit = 0; bit < 64; bit++) {
      distance += (delta >> bit) & 1;
    }
    return distance <= 6 &&
        List.generate(
          3,
          (i) => (color[i] - other.color[i]).abs(),
        ).every((difference) => difference <= 22);
  }
}

/// Decoded, validated bytes are retained for the session, so drawing the hero
/// never issues a second request that could fail or show a placeholder icon.
class RadioArtworkService {
  RadioArtworkService({Future<VerifiedRadioArtwork?> Function(String)? load})
    : _load = load ?? _decode;
  final Future<VerifiedRadioArtwork?> Function(String) _load;
  static RadioArtworkService instance = RadioArtworkService();
  static final _sessions = Expando<Future<List<VerifiedRadioArtwork>>>();
  static Future<List<VerifiedRadioArtwork>> forSession(
    SongRadioSession session,
  ) => _sessions[session] ??= instance.select(session.songs);

  Future<List<VerifiedRadioArtwork>> select(
    List<Map> songs, {
    Random? random,
  }) async {
    final selected = <VerifiedRadioArtwork>[];
    final urls = <String>{};
    final rng = random ?? Random();
    Future<VerifiedRadioArtwork?> candidate(Map song) async {
      for (final key in ['highResImage', 'image', 'lowResImage']) {
        final url = song[key]?.toString().trim() ?? '';
        final uri = Uri.tryParse(url);
        if (uri == null ||
            !['https', 'http'].contains(uri.scheme) ||
            uri.host.isEmpty ||
            !urls.add(url))
          continue;
        try {
          final image = await _load(url);
          if (image != null) return image;
        } catch (_) {
          // A failed max-res image must not discard a valid lower-res cover.
        }
      }
      return null;
    }

    for (final group in [songs.take(10), songs.skip(10)]) {
      final shuffled = group.toList()..shuffle(rng);
      for (var start = 0; start < shuffled.length; start += 4) {
        final batch = await Future.wait(
          shuffled.skip(start).take(4).map(candidate),
        );
        for (final image in batch) {
          if (image != null && !selected.any(image.resembles))
            selected.add(image);
          if (selected.length == 4) return List.unmodifiable(selected);
        }
      }
    }
    // Physically fewer than four distinct reachable covers: never duplicate
    // one and never fill a tile with a music/placeholder icon.
    return List.unmodifiable(selected);
  }

  static Future<VerifiedRadioArtwork?> _decode(String url) async {
    final stream = ResizeImage(
      ArtworkProvider.get(url),
      width: 512,
      height: 512,
      policy: ResizeImagePolicy.fit,
    ).resolve(ImageConfiguration.empty);
    final completer = Completer<ui.Image>();
    final listener = ImageStreamListener(
      (info, _) {
        if (!completer.isCompleted) completer.complete(info.image.clone());
        info.dispose();
      },
      onError: (Object error, StackTrace? stack) {
        if (!completer.isCompleted) completer.completeError(error, stack);
      },
    );
    stream.addListener(listener);
    ui.Image? image;
    ui.Image? sample;
    try {
      image = await completer.future.timeout(const Duration(seconds: 3));
      if (image.width < 64 || image.height < 64) return null;
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      final side = min(image.width, image.height).toDouble();
      canvas.drawImageRect(
        image,
        ui.Rect.fromLTWH(
          (image.width - side) / 2,
          (image.height - side) / 2,
          side,
          side,
        ),
        const ui.Rect.fromLTWH(0, 0, 9, 8),
        ui.Paint(),
      );
      final picture = recorder.endRecording();
      sample = await picture.toImage(9, 8);
      picture.dispose();
      final pixels = (await sample.toByteData())!.buffer.asUint8List();
      final light = <int>[];
      final colors = [0, 0, 0];
      for (var i = 0; i < pixels.length; i += 4) {
        for (var c = 0; c < 3; c++) colors[c] += pixels[i + c];
        light.add(
          (pixels[i] * 299 + pixels[i + 1] * 587 + pixels[i + 2] * 114) ~/ 1000,
        );
      }
      final mean = light.reduce((a, b) => a + b) / light.length;
      final variance =
          light.fold<double>(0, (v, p) => v + (p - mean) * (p - mean)) /
          light.length;
      if (variance < 12) return null;
      var hash = 0;
      for (var y = 0; y < 8; y++) {
        for (var x = 0; x < 8; x++) {
          if (light[y * 9 + x] > light[y * 9 + x + 1]) hash |= 1 << (y * 8 + x);
        }
      }
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      if (png == null) return null;
      return VerifiedRadioArtwork(
        png.buffer.asUint8List(),
        hash,
        colors.map((c) => c ~/ 72).toList(),
      );
    } finally {
      stream.removeListener(listener);
      image?.dispose();
      sample?.dispose();
    }
  }
}
