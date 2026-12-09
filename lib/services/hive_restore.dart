import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:hive/hive.dart';
import 'package:musify/services/hive_open.dart';

bool _restoring = false;
Completer<void>? _restoreDone;

Future<void> waitForHiveRestore(String category) async {
  if (category == 'user' || category == 'settings') {
    await _restoreDone?.future;
  }
}

/// Validate without recovery while the live boxes are still open. Keep both
/// originals until every installed box has reopened successfully.
Future<void> restoreHiveBackups(
  Map<String, Uint8List> backups, {
  Future<void> Function(String, Uint8List)? install,
  Future<Box> Function(String, String)? reopen,
  bool Function()? stillCurrent,
}) async {
  if (backups.isEmpty ||
      backups.keys.any((name) => !{'user', 'settings'}.contains(name))) {
    throw const FormatException('Invalid restore boxes');
  }
  if (_restoring) throw StateError('Restore already running');
  _restoring = true;
  _restoreDone = Completer<void>();
  final paths = <String, String>{};
  final originals = <String, Uint8List>{};
  final expectedLengths = <String, int>{};
  var closed = false;
  var verified = false;
  File? journal;
  try {
    for (final name in backups.keys) {
      final box = Hive.box(name);
      paths[name] = box.path!;
      final length = await _validate(name, backups[name]!);
      if (length == 0 && box.isNotEmpty) {
        throw StateError('Empty backup would replace existing $name data');
      }
      expectedLengths[name] = length;
    }
    journal = File(
      '${File(paths.values.first).parent.path}/musify-restore.json',
    );
    for (final name in paths.keys) {
      await Hive.box(name).flush();
      originals[name] = await File(paths[name]!).readAsBytes();
    }
    await _writeJournal(journal, originals);
    if (stillCurrent != null && !stillCurrent()) {
      await journal.delete();
      throw StateError('Library changed while preparing restore');
    }
    closed = true;
    for (final name in paths.keys) {
      await Hive.box(name).close();
      originals[name] = await File(paths[name]!).readAsBytes();
      await File('${paths[name]}.restore.bak')
          .writeAsBytes(originals[name]!, flush: true);
    }
    await _writeJournal(journal, originals);
    for (final name in paths.keys) {
      await (install ?? _install)(paths[name]!, backups[name]!);
    }
    for (final name in paths.keys) {
      final box = await (reopen ?? _reopen)(name, paths[name]!);
      if (box.length != expectedLengths[name]) {
        throw StateError('Restored box verification failed: $name');
      }
    }
    // Deleting the journal is the commit point. Until then a process death
    // always restores the whole previous snapshot, never a partial new state.
    await journal.delete();
    verified = true;
    // At this point the caller can reload notifiers from successfully opened boxes.
  } catch (_) {
    if (closed) {
      for (final name in originals.keys) {
        if (Hive.isBoxOpen(name)) await Hive.box(name).close();
        await _install(paths[name]!, originals[name]!);
        await _reopen(name, paths[name]!);
      }
      verified = true;
    }
    rethrow;
  } finally {
    // Remove recovery copies only when all boxes are usable. A failed rollback
    // leaves its backup on disk for recovery.
    for (final name in paths.keys) {
      if (Hive.isBoxOpen(name)) {
        final backup = File('${paths[name]}.restore.bak');
        try {
          if (await backup.exists()) await backup.delete();
        } catch (_) {
          // A stale recovery file must not turn a verified restore into failure.
        }
      }
    }
    try {
      if (verified && journal != null && await journal.exists())
        await journal.delete();
    } finally {
      _restoreDone?.complete();
      _restoreDone = null;
      _restoring = false;
    }
  }
}

Future<void> _writeJournal(
  File journal,
  Map<String, Uint8List> originals,
) async {
  final temporary = File('${journal.path}.tmp');
  await temporary.writeAsString(
    jsonEncode({
      for (final entry in originals.entries)
        entry.key: base64Encode(entry.value),
    }),
    flush: true,
  );
  await temporary.rename(journal.path);
}

/// Called before opening live boxes. An unfinished restore rolls back as a unit.
Future<void> recoverInterruptedHiveRestore(String root) async {
  final journal = File('$root/musify-restore.json');
  if (!await journal.exists()) return;
  final entries = jsonDecode(await journal.readAsString()) as Map;
  final originals = <String, Uint8List>{};
  for (final entry in entries.entries) {
    if (!{'user', 'settings'}.contains(entry.key))
      throw const FormatException('Invalid recovery box');
    final bytes = base64Decode(entry.value as String);
    await _validate(entry.key, bytes);
    originals[entry.key] = bytes;
  }
  for (final entry in originals.entries) {
    await _install('$root/${entry.key}.hive', entry.value);
  }
  await journal.delete();
}

Future<int> _validate(String name, Uint8List bytes) async {
  final validationName = 'validate_$name';
  final result = Completer<int>();
  // Memory validation rejects a truncated frame without recovery or file I/O.
  // Hive 2.2.3 can emit the same opening failure twice, including synchronously
  // on this backend. Contain both emissions within this disposable validator.
  unawaited(
    runZonedGuarded(
      () async {
        try {
          final box = await Hive.openBox(
            validationName,
            bytes: bytes,
            crashRecovery: false,
          );
          final length = box.length;
          await box.close();
          if (!result.isCompleted) result.complete(length);
        } catch (error, stackTrace) {
          if (!result.isCompleted) result.completeError(error, stackTrace);
        }
      },
      (error, stackTrace) {
        if (!result.isCompleted) result.completeError(error, stackTrace);
      },
    ),
  );
  return result.future;
}

Future<Map<String, dynamic>> readHiveBackup(Uint8List bytes) async {
  final name = 'preview_${DateTime.now().microsecondsSinceEpoch}';
  await _validate(name, bytes);
  final box = await Hive.openBox(name, bytes: bytes, crashRecovery: false);
  try {
    return Map<String, dynamic>.from(box.toMap());
  } finally {
    await box.close();
  }
}

Future<Box> _reopen(String name, String path) =>
    openHiveBoxSafely(name, path: File(path).parent.path, crashRecovery: false);

Future<void> _install(String path, Uint8List bytes) async {
  final target = File(path);
  final staging = File('$path.restore.tmp');
  await staging.writeAsBytes(bytes, flush: true);
  if (await target.exists()) await target.delete();
  await staging.rename(path);
}
