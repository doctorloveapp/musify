import 'package:hive/hive.dart';

/// Hive 2.2.3 also completes its shared opening Future with an error. Observe
/// that Future via a second coalesced open so a handled failure does not escape
/// as an additional unhandled asynchronous error.
Future<Box> openHiveBoxSafely(
  String name, {
  String? path,
  bool crashRecovery = true,
}) async {
  final boxes = await Future.wait([
    Hive.openBox(name, path: path, crashRecovery: crashRecovery),
    Hive.openBox(name, path: path, crashRecovery: crashRecovery),
  ]);
  return boxes.first;
}
