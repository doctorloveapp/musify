import 'dart:async';
import 'dart:typed_data';

import 'package:file/file.dart' as fs;
import 'package:file/local.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:path_provider/path_provider.dart';

class MobileArtworkFileService extends HttpFileService {
  MobileArtworkFileService({super.httpClient}) {
    concurrentFetches = 2;
  }
}

/// Separate from temporary images, downloads and Android Auto's provider.
class MobileArtworkFileSystem implements FileSystem {
  MobileArtworkFileSystem();
  Future<fs.Directory>? _directory;
  Future<fs.Directory> _folder() => _directory ??= () async {
    final support = await getApplicationSupportDirectory();
    final folder = const LocalFileSystem().directory(
      '${support.path}/mobile_artwork_v1',
    );
    await folder.create(recursive: true);
    return folder;
  }();

  @override
  Future<fs.File> createFile(String name) async {
    if (name.isEmpty ||
        name == '.' ||
        name == '..' ||
        name.contains('/') ||
        name.contains('\\')) {
      throw ArgumentError.value(
        name,
        'name',
        'Cache filename must stay inside its directory',
      );
    }
    return (await _folder()).childFile(name);
  }
}

/// Shared full covers + 256px disk thumbnails. Only mobile immersive widgets
/// use this manager. Capacity maintenance never traverses another directory.
class MobileArtworkCache extends CacheManager with ImageCacheManager {
  factory MobileArtworkCache({
    Config? config,
    int maxBytes = 256 * 1024 * 1024,
    BaseCacheManager? legacy,
  }) => MobileArtworkCache._(
    config ??
        Config(
          'musify_mobile_artwork_v1',
          stalePeriod: const Duration(days: 30),
          maxNrOfCacheObjects: 4000,
          fileSystem: MobileArtworkFileSystem(),
          fileService: MobileArtworkFileService(),
        ),
    maxBytes,
    legacy ?? DefaultCacheManager(),
  );

  MobileArtworkCache._(super.config, this.maxBytes, this._legacy)
    : _repository = config.repo,
      _fileSystem = config.fileSystem;
  static final instance = MobileArtworkCache();
  final int maxBytes;
  final CacheInfoRepository _repository;
  final FileSystem _fileSystem;
  final BaseCacheManager _legacy;
  final _busy = <String, int>{};
  Timer? _maintenance;
  Future<void>? _trimming;
  bool _disposed = false;

  @override
  Future<fs.File> putFile(
    String url,
    Uint8List fileBytes, {
    String? key,
    String? eTag,
    Duration maxAge = const Duration(days: 30),
    String fileExtension = 'file',
  }) {
    // The pinned CacheObject.copyWith drops a non-URL key. Keep derived
    // thumbnail storage identities separate, so they cannot overwrite originals.
    // Remote requests still always use the real URL in getFileStream.
    final storageKey = key ?? url;
    return super.putFile(
      storageKey,
      fileBytes,
      key: storageKey,
      eTag: eTag,
      maxAge: maxAge,
      fileExtension: fileExtension,
    );
  }

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) async* {
    final id = key ?? url;
    _busy[id] = (_busy[id] ?? 0) + 1;
    try {
      var cached = await getFileFromCache(id);
      // Reuse already-downloaded covers from the previous shared cache too.
      // Never remove anything from it (Original mode still owns those files).
      if (cached == null && id == url) {
        try {
          final old = await _legacy.getFileFromCache(url);
          if (old != null && await old.file.exists()) {
            await putFile(
              url,
              await old.file.readAsBytes(),
              key: id,
              fileExtension: old.file.path.split('.').last,
            );
            cached = await getFileFromCache(id);
          }
        } catch (_) {
          // A missing/corrupt legacy cache must not prevent a fresh lookup.
        }
      }
      if (cached != null) {
        // Artwork choice has its own 30-day TTL. A cached immutable cover is
        // immediately usable offline, without waiting for HTTP revalidation.
        yield FileInfo(
          cached.file,
          FileSource.Cache,
          DateTime.now().add(const Duration(days: 30)),
          url,
        );
      } else {
        yield* super.getFileStream(
          url,
          key: key,
          headers: headers,
          withProgress: withProgress,
        );
      }
    } finally {
      final remaining = _busy[id]! - 1;
      if (remaining == 0) {
        _busy.remove(id);
      } else {
        _busy[id] = remaining;
      }
      if (!_disposed)
        _maintenance ??= Timer(const Duration(seconds: 3), () {
          _maintenance = null;
          unawaited(trimToBudget());
        });
    }
  }

  /// Target budget; active reads/downloads are preserved and reconsidered on
  /// the next pass. Cache eviction is never allowed to break audio playback.
  Future<void> trimToBudget() {
    final running = _trimming;
    if (running != null) return running;
    final operation = _trim();
    _trimming = operation;
    return operation.whenComplete(() => _trimming = null);
  }

  Future<void> _trim() async {
    try {
      final entries = await _repository.getAllObjects();
      final lengths = <String, int>{};
      var total = 0;
      for (final entry in entries) {
        final file = await _fileSystem.createFile(entry.relativePath);
        final bytes =
            entry.length ?? (await file.exists() ? await file.length() : 0);
        lengths[entry.key] = bytes;
        total += bytes;
      }
      if (total <= maxBytes) return;
      entries.sort((a, b) {
        // A large playlist must keep its lightweight disk thumbnails even
        // when full-size player covers consume most of the byte budget.
        final aThumbnail = a.key.startsWith('resized_');
        final bThumbnail = b.key.startsWith('resized_');
        if (aThumbnail != bThumbnail) return aThumbnail ? 1 : -1;
        return (a.touched ?? DateTime(1970)).compareTo(
          b.touched ?? DateTime(1970),
        );
      });
      for (final entry in entries) {
        if (total <= maxBytes) break;
        if (_busy.containsKey(entry.key)) continue;
        final current = await _repository.get(entry.key);
        if (current?.touched != entry.touched || _busy.containsKey(entry.key))
          continue;
        await removeFile(entry.key);
        total -= lengths[entry.key] ?? 0;
        await Future<void>.delayed(Duration.zero);
      }
    } catch (_) {
      // Reconstruction is optional: no popup, no impact on the media session.
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _maintenance?.cancel();
    final trimming = _trimming;
    if (trimming != null) await trimming;
    await super.dispose();
  }
}
