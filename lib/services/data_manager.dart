/*
 *     Copyright (C) 2026 Valeri Gokadze
 *
 *     Musify is free software: you can redistribute it and/or modify
 *     it under the terms of the GNU General Public License as published by
 *     the Free Software Foundation, either version 3 of the License, or
 *     (at your option) any later version.
 *
 *     Musify is distributed in the hope that it will be useful,
 *     but WITHOUT ANY WARRANTY; without even the implied warranty of
 *     MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 *     GNU General Public License for more details.
 *
 *     You should have received a copy of the GNU General Public License
 *     along with this program.  If not, see <https://www.gnu.org/licenses/>.
 *
 *
 *     For more information about Musify, including how to contribute,
 *     please visit: https://github.com/gokadzev/Musify
 */

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:hive/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/extensions/l10n.dart';
import 'package:musify/main.dart' show logger;
import 'package:musify/services/hive_restore.dart';
import 'package:musify/services/portable_backup.dart';
import 'package:musify/widgets/backup_choice.dart';

// Cache durations for different types of data
const Duration songCacheDuration = Duration(hours: 1, minutes: 30);
const Duration playlistCacheDuration = Duration(hours: 5);
const Duration searchCacheDuration = Duration(days: 4);
const Duration defaultCacheDuration = Duration(days: 7);

// In-memory cache for frequently accessed items
final _memoryCache = <String, _CacheEntry>{};

// Serialize only cache reads/mutations that can invalidate another operation.
Future<void> _cacheMutationTail = Future<void>.value();
Future<T> _withCacheMutation<T>(FutureOr<T> Function() action) {
  final result = _cacheMutationTail.then((_) => action());
  _cacheMutationTail = result.then<void>(
    (_) {},
    onError: (Object _, StackTrace __) {},
  );
  return result;
}

Future<void>? _cacheCleanup;
bool _startupCacheCleanupScheduled = false;

/// First UI frame only; never await cache maintenance on the startup path.
void scheduleStartupCacheCleanup({
  void Function(void Function())? afterFirstFrame,
}) {
  if (_startupCacheCleanupScheduled) return;
  _startupCacheCleanupScheduled = true;
  final schedule =
      afterFirstFrame ??
      (void Function() action) {
        WidgetsBinding.instance.addPostFrameCallback((_) => action());
      };
  schedule(() {
    unawaited(cleanupOldCacheEntries());
  });
}

class _CacheEntry {
  _CacheEntry(this.data, this.timestamp);
  final dynamic data;
  final DateTime timestamp;

  bool isValid(Duration cacheDuration) {
    return DateTime.now().difference(timestamp) < cacheDuration;
  }
}

DateTime? _parseCacheDate(dynamic value) {
  if (value is DateTime) return value;
  if (value is String) return DateTime.tryParse(value);
  return null;
}

// Maximum number of entries allowed in the memory cache
const int _maxMemoryCacheSize = 500;
const int _memoryCacheTrimSize = 100;

void _setMemoryCacheEntry(String key, _CacheEntry entry) {
  _memoryCache
    ..remove(key)
    ..[key] = entry;
  _trimMemoryCacheIfNeeded();
}

void _touchMemoryCacheEntry(String key) {
  final entry = _memoryCache.remove(key);
  if (entry != null) {
    _memoryCache[key] = entry;
  }
}

void _trimMemoryCacheIfNeeded() {
  if (_memoryCache.length > _maxMemoryCacheSize) {
    final keysToRemove = _memoryCache.keys.take(_memoryCacheTrimSize).toList();
    for (final key in keysToRemove) {
      _memoryCache.remove(key);
    }
  }
}

Future<void> addOrUpdateData<T>(String category, String key, T value) async {
  final box = await _openBox(category);
  if (category != 'cache') {
    await box.put(key, value);
    return;
  }
  await _withCacheMutation(() async {
    final timestamp = DateTime.now();
    await box.putAll({key: value, '${key}_date': timestamp});
    _setMemoryCacheEntry('cache_$key', _CacheEntry(value, timestamp));
  });
}

Future<dynamic> getData(
  String category,
  String key, {
  dynamic defaultValue,
  Duration? cachingDuration,
}) async {
  final box = await _openBox(category);
  if (category != 'cache') return box.get(key, defaultValue: defaultValue);
  final duration = cachingDuration ?? _getCacheDurationForKey(key);
  return _withCacheMutation(() async {
    final cacheKey = 'cache_$key';
    final cached = _memoryCache[cacheKey];
    if (cached != null && cached.isValid(duration)) {
      _touchMemoryCacheEntry(cacheKey);
      return cached.data;
    }
    if (!isCacheValid(box, key, duration)) {
      await box.deleteAll([key, '${key}_date']);
      _memoryCache.remove(cacheKey);
      return defaultValue;
    }
    final data = box.get(key, defaultValue: defaultValue);
    if (data != null) {
      final timestamp = _parseCacheDate(box.get('${key}_date'))!;
      _setMemoryCacheEntry(cacheKey, _CacheEntry(data, timestamp));
    }
    return data;
  });
}

Future<void> deleteData(String category, String key) async {
  final box = await _openBox(category);
  if (category != 'cache') {
    await box.delete(key);
    return;
  }
  await _withCacheMutation(() async {
    final keys = [key, if (!key.endsWith('_date')) '${key}_date'];
    await box.deleteAll(keys);
    for (final item in keys) {
      _memoryCache.remove('cache_$item');
    }
  });
}

Future<bool> clearCache() async {
  try {
    final box = await _openBox('cache');
    await _withCacheMutation(() async {
      await box.clear();
      _memoryCache.clear();
    });
    return true;
  } catch (e, stackTrace) {
    logger.log('Failed to clear cache', error: e, stackTrace: stackTrace);
    return false;
  }
}

/// A stream validator can await network I/O without holding the cache lock.
/// Its eventual eviction must still refer to this exact value/date pair.
class CacheEntrySnapshot {
  CacheEntrySnapshot(this.key, this.value, this.rawDate)
    : fingerprint = jsonEncode(value);
  final String key, fingerprint;
  final dynamic value;
  final Object? rawDate;
  DateTime? get timestamp => _parseCacheDate(rawDate);
}

Future<CacheEntrySnapshot?> readCacheEntrySnapshot(
  String key, {
  required Duration maxAge,
}) async {
  // Keep the existing TTL and RAM-cache behavior, then capture the latest
  // pair atomically (another writer may have run while getData completed).
  await getData('cache', key, cachingDuration: maxAge);
  final box = await _openBox('cache');
  return _withCacheMutation(() {
    if (!isCacheValid(box, key, maxAge)) return null;
    final value = box.get(key);
    if (value == null) return null;
    return CacheEntrySnapshot(key, value, box.get('${key}_date'));
  });
}

Future<bool> discardCacheEntryIfUnchanged(CacheEntrySnapshot entry) async {
  final box = await _openBox('cache');
  return _withCacheMutation(() async {
    if (box.get('${entry.key}_date') != entry.rawDate ||
        jsonEncode(box.get(entry.key)) != entry.fingerprint)
      return false;
    await box.deleteAll([entry.key, '${entry.key}_date']);
    _memoryCache
      ..remove('cache_${entry.key}')
      ..remove('cache_${entry.key}_date');
    return true;
  });
}

/// Coalesced cleanup of reconstructible Hive cache only, never files or other boxes.
Future<void> cleanupOldCacheEntries({DateTime? now}) {
  final active = _cacheCleanup;
  if (active != null) return active;
  final operation = _cleanupOldCacheEntries(now ?? DateTime.now());
  _cacheCleanup = operation;
  return operation.whenComplete(() {
    if (identical(_cacheCleanup, operation)) _cacheCleanup = null;
  });
}

Future<void> _cleanupOldCacheEntries(DateTime now) async {
  try {
    final box = await _openBox('cache');
    final keys = box.keys
        .where((key) => !key.toString().endsWith('_date'))
        .toList();
    var removed = 0;
    var processed = 0;
    for (final key in keys) {
      await _withCacheMutation(() async {
        // Re-read while holding the mutation queue: a newly refreshed entry wins.
        if (!box.containsKey(key)) return;
        final date = _parseCacheDate(box.get('${key}_date'));
        if (date != null && now.difference(date) <= const Duration(days: 30))
          return;
        await box.deleteAll([key, '${key}_date']);
        _memoryCache.remove('cache_$key');
        removed++;
      });
      // Let rendering, cache writers and other event-loop work run between batches.
      if (++processed % 25 == 0) await Future<void>.delayed(Duration.zero);
    }
    logger.log(
      'Cache maintenance completed: $removed obsolete entries removed',
    );
  } catch (e, stackTrace) {
    logger.log(
      'Cache maintenance failed (startup continues)',
      error: e,
      stackTrace: stackTrace,
    );
  }
}

// Check if the cache is still valid based on the caching duration
bool isCacheValid(Box box, String key, Duration cachingDuration) {
  final date = _parseCacheDate(box.get('${key}_date'));
  if (date == null) {
    return false;
  }
  final age = DateTime.now().difference(date);
  return age < cachingDuration;
}

Duration _getCacheDurationForKey(String key) {
  if (key.startsWith('song_') || key.contains('manifest_')) {
    return songCacheDuration;
  } else if (key.startsWith('playlist_') || key.contains('playlistSongs')) {
    return playlistCacheDuration;
  } else if (key.startsWith('search_')) {
    return searchCacheDuration;
  }
  return defaultCacheDuration;
}

Future<Box> _openBox(String category) async {
  await waitForHiveRestore(category);
  if (Hive.isBoxOpen(category)) {
    return Hive.box(category);
  } else {
    return Hive.openBox(category);
  }
}

Future<({String message, bool success})> backupData(
  BuildContext context,
) async {
  try {
    final complete = await chooseCompleteBackup(context);
    if (complete == null)
      return (message: context.l10n!.cancel, success: false);
    final backup = PortableBackup.capture();
    if (complete) {
      final saved = await FilePicker.saveFile(
        fileName: 'musify-backup.json',
        type: FileType.custom,
        allowedExtensions: ['json'],
        bytes: Uint8List.fromList(
          utf8.encode((await backup.withArtwork()).encode()),
        ),
      );
      return (
        message: saved == null
            ? context.l10n!.cancel
            : context.l10n!.backedupSuccess,
        success: saved != null,
      );
    }
    final files = await backup.compatibleHive();
    for (final entry in files.entries) {
      final saved = await FilePicker.saveFile(
        fileName: '${entry.key}.hive',
        type: FileType.custom,
        allowedExtensions: ['hive'],
        bytes: entry.value,
      );
      if (saved == null) return (message: context.l10n!.cancel, success: false);
    }
    return (message: context.l10n!.backedupSuccess, success: true);
  } catch (error, stackTrace) {
    logger.log('Backup error', error: error, stackTrace: stackTrace);
    return (message: context.l10n!.backupError, success: false);
  }
}

Future<({String message, bool success})> restoreData(
  BuildContext context,
) async {
  final boxNames = ['user', 'settings'];
  try {
    final complete = await chooseCompleteBackup(context, restoring: true);
    if (!context.mounted) return (message: '', success: false);
    if (complete == null)
      return (message: context.l10n!.cancel, success: false);
    final List<PlatformFile> result;
    if (complete) {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['json'],
      );
      result = [if (file != null) file];
    } else {
      // Multiple documents in one pass, without MIME filtering: Android does
      // not register Hive's type and must still allow selecting both files.
      result = await FilePicker.pickFiles();
    }
    if (!context.mounted) return (message: '', success: false);
    if (result.isEmpty) return (message: context.l10n!.cancel, success: false);
    PortableBackup backup;
    if (complete) {
      backup = PortableBackup.decode(
        utf8.decode(await result.single.readAsBytes()),
      );
    } else {
      final files = {
        for (final name in boxNames)
          name: result
              .where(
                (f) =>
                    f.name == '$name.hive' ||
                    (f.name.startsWith('${name}_') &&
                        f.name.toLowerCase().endsWith('.hive')),
              )
              .toList(),
      };
      final missing = [
        for (final name in boxNames)
          if (files[name]!.length != 1) '$name.hive',
      ];
      if (missing.isNotEmpty || result.length != 2) {
        return (
          message: context.l10n!.backupMissingHiveFiles(
            (missing.isEmpty ? ['user.hive', 'settings.hive'] : missing).join(
              ', ',
            ),
          ),
          success: false,
        );
      }
      final sections = <String, Map<String, dynamic>>{};
      for (final name in boxNames) {
        final file = files[name]!.single;
        sections[name] = await readHiveBackup(await file.readAsBytes());
      }
      backup = PortableBackup({
        'user': {
          for (final e in sections['user']!.entries)
            if (backupUserKeys.contains(e.key)) e.key: e.value,
        },
        'settings': {
          for (final e in sections['settings']!.entries)
            if (backupSettingKeys.contains(e.key)) e.key: e.value,
        },
      })..validate();
    }
    if (!context.mounted) return (message: '', success: false);
    final before = PortableBackup.capture();
    final beforeFingerprint = before.fingerprint;
    final selected = await previewBackup(context, backup, before);
    if (selected == null)
      return (message: context.l10n!.cancel, success: false);
    final current = PortableBackup.capture();
    if (beforeFingerprint != current.fingerprint) {
      throw StateError('Library changed during preview');
    }
    final merged = backup.mergeInto(
      current,
      selected.fields,
      replace: selected.replace,
    );
    final expectedFingerprint = current.fingerprint;
    await merged.apply(
      stillCurrent: () =>
          expectedFingerprint == PortableBackup.capture().fingerprint,
    );
    return (message: context.l10n!.restoredSuccess, success: true);
  } catch (error, stackTrace) {
    logger.log('Restore error', error: error, stackTrace: stackTrace);
    return (
      message: error is BackupLocalConflict
          ? context.l10n!.backupLocalConflict
          : context.l10n!.restoreError,
      success: false,
    );
  }
}
