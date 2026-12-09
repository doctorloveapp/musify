import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:hive/hive.dart';
import 'package:musify/services/hive_restore.dart';

/// A separate process is killed after installing one box. This deliberately
/// bypasses Dart exception handling to exercise actual startup recovery.
Future<void> main(List<String> args) async {
  Hive.init(args.single);
  final backups = <String, Uint8List>{};
  for (final name in ['user', 'settings']) {
    final incoming = await Hive.openBox('incoming_$name');
    await incoming.put('sentinel', 'new');
    await incoming.flush();
    backups[name] = await File(incoming.path!).readAsBytes();
    await incoming.close();
    await Hive.openBox(name);
  }
  await restoreHiveBackups(
    backups,
    install: (path, bytes) async {
      await File(path).writeAsBytes(bytes, flush: true);
      stdout.writeln('FIRST_BOX_INSTALLED');
      await stdout.flush();
      await Completer<void>().future;
    },
  );
}
