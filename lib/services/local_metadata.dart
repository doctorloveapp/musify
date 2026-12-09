import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:musify/services/portable_backup.dart';

/// App-owned cover copies only; never writes to the original audio file.
Future<Map<String, String>> cacheLocalMetadataImages(
  Iterable<Map> overrides,
  String root,
) async {
  final paths = <String, String>{};
  for (final item in overrides) {
    final image = (item['values'] as Map?)?['image'];
    if (image is! String || !image.startsWith('data:image/')) continue;
    if (image.length > 2800000)
      throw const FormatException('Metadata image too large');
    final digest = sha256.convert(utf8.encode(image)).toString();
    final file = File('$root/local_metadata_covers/$digest.png');
    if (!await file.exists()) {
      final bytes = await normalizePortableArtwork(
        UriData.parse(image).contentAsBytes(),
      );
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes, flush: true);
    }
    paths[image] = file.path;
  }
  return paths;
}
