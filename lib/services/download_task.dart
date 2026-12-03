import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:rxdart/rxdart.dart';

class DownloadCancelled implements Exception {}

/// Cancellation belongs to an operation, never to its resettable UI notifier.
class DownloadToken extends ChangeNotifier {
  DownloadToken({this.parent}) {
    parent?.addListener(cancel);
  }
  final DownloadToken? parent;
  final _cancelled = StreamController<void>.broadcast(sync: true);
  bool _isCancelled = false;
  bool _disposed = false;
  bool get isCancelled => _isCancelled || parent?.isCancelled == true;

  void cancel() {
    if (_isCancelled || _disposed) return;
    _isCancelled = true;
    _cancelled.add(null);
    notifyListeners();
  }

  void check() {
    if (isCancelled) throw DownloadCancelled();
  }

  Future<T> wait<T>(Future<T> operation) async {
    check();
    final cancellation = Completer<T>();
    void stop() {
      if (!cancellation.isCompleted) {
        cancellation.completeError(DownloadCancelled());
      }
    }

    addListener(stop);
    try {
      final result = await Future.any([operation, cancellation.future]);
      check();
      return result;
    } finally {
      removeListener(stop);
    }
  }

  Future<void> write(Stream<List<int>> source, File file) async {
    check();
    final sink = file.openWrite();
    try {
      await source.takeUntil(_cancelled.stream).pipe(sink);
      check();
    } finally {
      await sink.close();
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    parent?.removeListener(cancel);
    unawaited(_cancelled.close());
    super.dispose();
  }
}

/// Serializes publication and deletion. Slow obsolete requests can only write
/// their own staging files; they cannot re-create a deleted download registry.
class DownloadTasks {
  final _tokens = <DownloadToken>{};
  final _songs = <String, Future<bool>>{};
  Future<void> _publication = Future.value();
  bool _deleting = false;

  Future<bool> run(
    String id,
    Future<bool> Function(DownloadToken) work, {
    DownloadToken? parent,
  }) async {
    if (_deleting) return false;
    final token = DownloadToken(parent: parent);
    _tokens.add(token);
    final previous = _songs[id];
    Future<bool> execute() async {
      try {
        if (previous != null) await token.wait(previous);
        token.check();
        return await work(token);
      } on DownloadCancelled {
        return false;
      } finally {
        _tokens.remove(token);
        token.dispose();
      }
    }

    final operation = execute();
    _songs[id] = operation;
    try {
      return await operation;
    } finally {
      if (identical(_songs[id], operation)) unawaited(_songs.remove(id));
    }
  }

  Future<T> _serialize<T>(Future<T> Function() work) {
    final result = _publication.then((_) => work());
    _publication = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return result;
  }

  Future<void> publish(DownloadToken token, Future<void> Function() work) =>
      _serialize(() async {
        token.check();
        await work();
      });

  Future<void> drainPublications() => _publication;

  Future<void> deleteAll(Future<void> Function() work) async {
    if (_deleting) throw StateError('Download deletion already running');
    _deleting = true;
    for (final token in _tokens.toList()) token.cancel();
    try {
      await _serialize(work);
    } finally {
      _deleting = false;
    }
  }
}

final songDownloadTasks = DownloadTasks();
