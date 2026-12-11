import 'dart:io';
import 'dart:ui' as ui;

import 'package:file/file.dart' as fs;
import 'package:file/local.dart';
import 'package:flutter/services.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:musify/services/data_manager.dart';
import 'package:musify/services/mobile_artwork_cache.dart';
import 'package:musify/services/player_artwork_resolver.dart';
import 'package:audio_service/audio_service.dart';

class _Folder implements FileSystem {
  _Folder(this.path);
  final String path;
  @override
  Future<fs.File> createFile(String name) async {
    final folder = const LocalFileSystem().directory(path);
    await folder.create(recursive: true);
    return folder.childFile(name);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late CacheManager legacy;
  late int calls;
  late MockClient client;
  const url = 'https://is1-ssl.mzstatic.com/saved.jpg';
  Config config(String name) => Config(
    name,
    repo: JsonCacheInfoRepository.withFile(File('${root.path}/$name.json')),
    fileSystem: _Folder('${root.path}/$name'),
    fileService: HttpFileService(httpClient: client),
    maxNrOfCacheObjects: 4000,
  );
  Future<fs.File> load(MobileArtworkCache manager, String url) async =>
      (await manager.getFileStream(url).firstWhere((event) => event is FileInfo)
              as FileInfo)
          .file;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('musify_mobile_cache_');
    calls = 0;
    client = MockClient((_) async {
      calls++;
      return http.Response.bytes(
        [1, 2, 3],
        200,
        headers: {'content-type': 'image/jpeg', 'cache-control': 'max-age=1'},
      );
    });
    legacy = CacheManager(config('legacy'));
    Hive.init('${root.path}/hive');
    await Hive.openBox('cache');
  });
  tearDown(() async {
    await legacy.dispose();
    await Hive.close();
    client.close();
    await root.delete(recursive: true);
  });

  test('physical cache survives manager restart and works with network unavailable', () async {
    final first = MobileArtworkCache(config: config('mobile'), legacy: legacy);
    final file = await load(first, url);
    expect(await file.readAsBytes(), [1, 2, 3]);
    expect(calls, 1);
    await first.dispose();
    final second = MobileArtworkCache(config: config('mobile'), legacy: legacy);
    expect(await (await load(second, url)).readAsBytes(), [1, 2, 3]);
    expect(calls, 1, reason: 'No network request on a cold manager cache hit');
    await second.dispose();
  });

  test('real resized thumbnail reuses disk after reopen without caching full-size decodes', () async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(const ui.Color(0xff4488aa), ui.BlendMode.src);
    final picture = recorder.endRecording();
    final image = await picture.toImage(512, 512);
    final png = (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer
        .asUint8List();
    image.dispose();
    picture.dispose();
    var network = 0;
    final transport = MockClient((_) async {
      network++;
      if (network > 1)
        throw const SocketException('network disabled after first download');
      return http.Response.bytes(
        png,
        200,
        headers: {
          'content-type': 'image/png',
          'cache-control': 'max-age=86400',
        },
      );
    });
    // Keep decode fixtures out of temporary Hive dirs: Windows can retain
    // memory-mapped image buffers until the process exits.
    final files = Directory(
      'artifacts/cache-thumbnail-fixtures/${root.uri.pathSegments[root.uri.pathSegments.length - 2]}',
    ).absolute;
    Config makeConfig() => Config(
      'real-thumbnails',
      repo: JsonCacheInfoRepository.withFile(
        File('${root.path}/thumbnails.json'),
      ),
      fileSystem: _Folder(files.path),
      fileService: MobileArtworkFileService(httpClient: transport),
    );
    final before = PaintingBinding.instance.imageCache.currentSize;
    final first = MobileArtworkCache(config: makeConfig(), legacy: legacy);
    final results = await first
        .getImageFile(url, maxWidth: 256, maxHeight: 256)
        .where((event) => event is FileInfo)
        .cast<FileInfo>()
        .toList();
    final thumbnail = results.single.file;
    final codec = await ui.instantiateImageCodec(await thumbnail.readAsBytes());
    final frame = await codec.getNextFrame();
    expect([frame.image.width, frame.image.height], [256, 256]);
    frame.image.dispose();
    codec.dispose();
    PaintingBinding.instance.imageCache.clear();
    final scrolledBack = await first
        .getImageFile(url, maxWidth: 256, maxHeight: 256)
        .where((event) => event is FileInfo)
        .cast<FileInfo>()
        .toList();
    expect(scrolledBack.single.file.path, thumbnail.path);
    expect(network, 1);
    await first.dispose();
    final second = MobileArtworkCache(config: makeConfig(), legacy: legacy);
    final again = await second
        .getImageFile(url, maxWidth: 256, maxHeight: 256)
        .where((event) => event is FileInfo)
        .cast<FileInfo>()
        .toList();
    expect(again.single.file.path, thumbnail.path);
    expect(
      network,
      1,
      reason: 'Scrolling/reopening must not download the same thumbnail again',
    );
    await second.dispose();
    transport.close();
    expect(
      PaintingBinding.instance.imageCache.currentSize,
      lessThanOrEqualTo(before),
      reason: 'Thumbnail creation must not retain large FileImage decodes in Flutter image RAM',
    );
  });

  test(
    'legacy cover is copied without download or deleting Original images',
    () async {
      await legacy.putFile(
        url,
        Uint8List.fromList([4, 5, 6]),
        fileExtension: 'jpg',
      );
      final mobile = MobileArtworkCache(
        config: config('mobile'),
        legacy: legacy,
      );
      expect(await (await load(mobile, url)).readAsBytes(), [4, 5, 6]);
      expect(calls, 0);
      expect(await legacy.getFileFromCache(url), isNotNull);
      await mobile.dispose();
    },
  );

  test('thumbnail storage never overwrites the full player cover', () async {
    final mobile = MobileArtworkCache(
      config: config('variants'),
      legacy: legacy,
    );
    final full = await mobile.putFile(
      url,
      Uint8List.fromList([1, 2, 3]),
      fileExtension: 'jpg',
    );
    final small = await mobile.putFile(
      url,
      Uint8List.fromList([8, 9]),
      key: 'resized_w256_h256_$url',
      fileExtension: 'png',
    );
    await Future<void>.delayed(Duration.zero);
    expect(full.path, isNot(small.path));
    expect(await full.readAsBytes(), [1, 2, 3]);
    expect(await small.readAsBytes(), [8, 9]);
    await mobile.dispose();
    final reopened = MobileArtworkCache(
      config: config('variants'),
      legacy: legacy,
    );
    expect(await (await reopened.getFileFromCache(url))!.file.readAsBytes(), [
      1,
      2,
      3,
    ]);
    expect(
      await (await reopened.getFileFromCache('resized_w256_h256_$url'))!.file
          .readAsBytes(),
      [8, 9],
    );
    expect(calls, 0);
    await reopened.dispose();
  });

  test(
    'byte budget evicts only dedicated images and keeps other cache/files',
    () async {
      final mobile = MobileArtworkCache(
        config: config('mobile'),
        legacy: legacy,
        maxBytes: 3,
      );
      final original = await legacy.putFile(
        url,
        Uint8List.fromList([9, 9]),
        fileExtension: 'jpg',
      );
      final outside = File('${root.path}/user.hive');
      await outside.writeAsString('keep');
      await mobile.putFile(
        '$url?old',
        Uint8List.fromList([1, 2, 3]),
        fileExtension: 'jpg',
      );
      await mobile.putFile(
        '$url?new',
        Uint8List.fromList([4, 5, 6]),
        fileExtension: 'jpg',
      );
      // CacheManager commits putFile metadata asynchronously.
      await Future<void>.delayed(Duration.zero);
      await mobile.trimToBudget();
      expect(await mobile.getFileFromCache('$url?old'), isNull);
      expect(await mobile.getFileFromCache('$url?new'), isNotNull);
      expect(await original.exists(), isTrue);
      expect(await outside.readAsString(), 'keep');
      await mobile.dispose();
    },
  );

  test(
    'large originals are evicted before already-loaded playlist thumbnails',
    () async {
      final mobile = MobileArtworkCache(
        config: config('priority'),
        legacy: legacy,
        maxBytes: 6,
      );
      final thumbnailKey = 'resized_w256_h256_$url';
      await mobile.putFile(
        url,
        Uint8List.fromList([1, 2, 3]),
        key: thumbnailKey,
        fileExtension: 'png',
      );
      await mobile.putFile(
        url,
        Uint8List.fromList([4, 5, 6, 7]),
        fileExtension: 'jpg',
      );
      await Future<void>.delayed(Duration.zero);
      await mobile.trimToBudget();
      expect(await mobile.getFileFromCache(thumbnailKey), isNotNull);
      expect(await mobile.getFileFromCache(url), isNull);
      expect(calls, 0);
      await mobile.dispose();
    },
  );

  test(
    'persistent filesystem uses app support rather than temporary directory',
    () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async {
              expect(call.method, 'getApplicationSupportDirectory');
              return root.path;
            },
          );
      final file = await MobileArtworkFileSystem().createFile('cover.jpg');
      expect(
        file.path.replaceAll('\\', '/'),
        '${root.path.replaceAll('\\', '/')}/mobile_artwork_v1/cover.jpg',
      );
      await expectLater(
        MobileArtworkFileSystem().createFile('../user.hive'),
        throwsArgumentError,
      );
    },
  );

  test('fresh Hive selection is readable synchronously after cold resolver creation', () async {
    const item = MediaItem(
      id: 'cache-cold-id',
      title: 'Niente',
      artist: 'Ultimo',
    );
    final first = PlayerArtworkResolver(
      apple: (_) async => [
        PlayerArtworkCandidate(
          title: 'Niente',
          artist: 'Ultimo',
          url: Uri.parse(url),
        ),
      ],
      deezer: (_) async => [],
      spotify: (_) async => [],
      youtube: (_) async => [],
    );
    expect(await first.resolve(item), Uri.parse(url));
    await Hive.box('cache').close();
    await Hive.openBox('cache');
    final cold = PlayerArtworkResolver(
      apple: (_) => throw StateError('unexpected network'),
    );
    expect(cold.peekArtwork(item), Uri.parse(url));
    expect(await cold.resolve(item), Uri.parse(url));
    await addOrUpdateData('cache', 'unrelated', 'keep');
    expect(await getData('cache', 'unrelated'), 'keep');
  });
}
