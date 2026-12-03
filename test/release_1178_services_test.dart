import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:musify/services/common_services.dart';
import 'package:musify/services/data_manager.dart';
import 'package:musify/services/download_task.dart';
import 'package:musify/services/hive_restore.dart';
import 'package:musify/services/logger_service.dart';
import 'package:musify/services/new_discoveries_service.dart';
import 'package:musify/services/playlist_sharing.dart';
import 'package:musify/utilities/local_csv_match.dart';

import 'new_discoveries_test.dart' show FakeDiscoveriesCatalog, freshSong;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  Future<Map<String, Uint8List>> snapshot() async {
    final result = <String, Uint8List>{};
    for (final name in ['user', 'settings']) {
      final box = Hive.box(name);
      await box.flush();
      result[name] = await File(box.path!).readAsBytes();
    }
    return result;
  }

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('musify_1178_');
    Hive.init(root.path);
    for (final name in [
      'user',
      'settings',
      'cache',
      'userNoBackup',
      'localLibrary',
    ]) {
      await Hive.openBox(name);
    }
  });
  tearDownAll(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });
  setUp(() async {
    for (final name in ['user', 'settings']) await Hive.box(name).clear();
    userOfflineSongs.value = [];
  });

  group('strict transactional restore', () {
    test('concurrent restore is rejected and data reads wait for both reopened boxes', () async {
      await Hive.box('user').put('value', 'saved');
      final backups = await snapshot();
      final paused = Completer<void>(), release = Completer<void>();
      var first = true;
      final restoring = restoreHiveBackups(
        backups,
        install: (path, bytes) async {
          if (first) {
            first = false;
            paused.complete();
            await release.future;
          }
          await File(path).writeAsBytes(bytes, flush: true);
        },
      );
      await paused.future;
      var readCompleted = false;
      final reading = getData('user', 'value').then((value) {
        readCompleted = true;
        return value;
      });
      await expectLater(restoreHiveBackups(backups), throwsStateError);
      expect(readCompleted, false);
      expect(Hive.isBoxOpen('user'), false);
      release.complete();
      await restoring;
      expect(await reading, 'saved');
      expect(Hive.isBoxOpen('settings'), true);
    });
    test('valid legacy data reopens both boxes before success', () async {
      await Hive.box('user').put('likedSongs', [
        {'ytid': 'abcdefghijk'},
      ]);
      await Hive.box('settings').put('volume', 0.4);
      final backups = await snapshot();
      await Hive.box('user').put('likedSongs', []);
      await Hive.box('settings').put('volume', 0.9);
      await restoreHiveBackups(backups);
      expect(Hive.box('user').get('likedSongs'), hasLength(1));
      expect(Hive.box('settings').get('volume'), 0.4);
    });

    test(
      'one missing byte is rejected while live favorites remain open',
      () async {
        await Hive.box('user').put('likedSongs', ['preserve']);
        await Hive.box('settings').put('volume', 0.4);
        final backups = await snapshot();
        backups['user'] = backups['user']!.sublist(
          0,
          backups['user']!.length - 1,
        );
        await expectLater(restoreHiveBackups(backups), throwsA(anything));
        expect(Hive.box('user').get('likedSongs'), ['preserve']);
        expect(Hive.box('settings').get('volume'), 0.4);
      },
    );

    test('empty backup cannot erase a nonempty destination', () async {
      await Hive.box('user').put('likedSongs', ['preserve']);
      final backups = await snapshot();
      backups['user'] = Uint8List(0);
      await expectLater(restoreHiveBackups(backups), throwsStateError);
      expect(Hive.box('user').get('likedSongs'), ['preserve']);
    });

    test(
      'legitimate empty backup is accepted for an empty destination',
      () async {
        await restoreHiveBackups({
          'user': Uint8List(0),
          'settings': Uint8List(0),
        });
        expect(Hive.box('user').isEmpty, true);
        expect(Hive.box('settings').isEmpty, true);
      },
    );

    for (final failure in ['install', 'reopen']) {
      test(
        'failure on second $failure rolls back both original boxes',
        () async {
          await Hive.box('user').put('value', 'old backup');
          await Hive.box('settings').put('value', 'old backup');
          final backups = await snapshot();
          await Hive.box('user').put('value', 'current user');
          await Hive.box('settings').put('value', 'current settings');
          var calls = 0;
          await expectLater(
            restoreHiveBackups(
              backups,
              install: failure == 'install'
                  ? (path, bytes) async {
                      await File(path).writeAsBytes(bytes, flush: true);
                      if (++calls == 2)
                        throw FileSystemException('simulated install failure');
                    }
                  : null,
              reopen: failure == 'reopen'
                  ? (name, path) async {
                      if (++calls == 2)
                        throw StateError('simulated reopen failure');
                      return Hive.openBox(
                        name,
                        path: File(path).parent.path,
                        crashRecovery: false,
                      );
                    }
                  : null,
            ),
            throwsA(anything),
          );
          expect(Hive.box('user').get('value'), 'current user');
          expect(Hive.box('settings').get('value'), 'current settings');
        },
      );
    }
  });

  test('offline classification requires every record and preserves mixed local IDs', () {
    userOfflineSongs.value = [
      {'ytid': 'abcdefghijk'},
    ];
    final local = {
      'ytid': 'local:external:7',
      'source': 'local-device',
      'audioPath': '/music.mp3',
    };
    expect(
      isPlaylistFullyOffline([
        {'ytid': 'abcdefghijk'},
        local,
      ]),
      true,
    );
    expect(
      isPlaylistFullyOffline([
        {'ytid': 'abcdefghijk'},
        {...local, 'missing': true},
      ]),
      false,
    );
    expect(isPlaylistFullyOffline([null, 'invalid']), false);
    expect(
      isPlaylistFullyOffline([
        {'ytid': 'abcdefghijk'},
        {'ytid': 'missing0000'},
      ]),
      false,
    );
  });

  final song = <String, dynamic>{
    'ytid': 'local:external:7',
    'source': 'local-device',
    'title': 'A song',
    'artist': 'Artist',
    'duration': 180,
  };
  test(
    'CSV ID collision requires matching metadata and can find a relocated file',
    () {
      final wrong = {...song, 'title': 'Different song'};
      final right = {...song, 'ytid': 'local:external:99'};
      final found = matchLocalCsvSong(
        [wrong, right],
        title: 'A song',
        artist: 'Artist',
        id: song['ytid'],
        duration: 180,
      );
      expect(found?['ytid'], right['ytid']);
      expect(
        matchLocalCsvSong(
          [wrong],
          title: 'A song',
          artist: 'Artist',
          id: song['ytid'],
        ),
        isNull,
      );
    },
  );
  test('CSV matching handles same device and rejects ambiguous recordings', () {
    expect(
      matchLocalCsvSong(
        [song],
        title: ' A  SONG ',
        artist: 'artist',
        id: song['ytid'],
      ),
      isNotNull,
    );
    final other = {...song, 'ytid': 'local:external:99', 'duration': 240};
    expect(
      matchLocalCsvSong([song, other], title: 'A song', artist: 'Artist'),
      isNull,
    );
    expect(
      matchLocalCsvSong(
        [song, other],
        title: 'A song',
        artist: 'Artist',
        duration: 240,
      )?['ytid'],
      other['ytid'],
    );
  });

  test(
    'cancelled transfer stops reading and never publishes to its target',
    () async {
      final token = DownloadToken();
      final input = StreamController<List<int>>();
      final target = File('${root.path}/temporary-audio');
      final writing = token.write(input.stream, target);
      final check = expectLater(writing, throwsA(isA<DownloadCancelled>()));
      input.add([1, 2, 3]);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      token.cancel();
      await check;
      expect(input.hasListener, false);
      await input.close();
      token.dispose();
    },
  );
  test(
    'deletion blocks publication from a late task and a new generation works',
    () async {
      final tasks = DownloadTasks();
      final delayed = Completer<void>();
      var started = Completer<void>();
      final published = <String>[];
      final old = tasks.run('song', (token) async {
        started.complete();
        await delayed.future;
        await tasks.publish(token, () async => published.add('obsolete'));
        return true;
      });
      await started.future;
      await tasks.deleteAll(() async => published.clear());
      delayed.complete();
      expect(await old, false);
      expect(
        await tasks.run('song', (token) async {
          await tasks.publish(token, () async => published.add('current'));
          return true;
        }),
        true,
      );
      expect(published, ['current']);
    },
  );

  test('ownership cancellation retries immediately and still excludes a newly owned song', () async {
    final offline = ValueNotifier(false), owned = ValueNotifier<List>([]);
    final first = Completer<List<Map>>();
    final started = Completer<void>();
    var calls = 0;
    final controller = NewDiscoveriesController(
      offline: offline,
      changes: [owned],
      knownLibrary: () => DiscoveryLibrary(owned.value),
      resolveLibrary: (_) async => DiscoveryLibrary(owned.value),
      taste: () => [freshSong(99)],
      catalog: FakeDiscoveriesCatalog((_) {
        if (++calls == 1) {
          started.complete();
          return first.future;
        }
        return Future.value([freshSong(1), freshSong(2)]);
      }),
    );
    try {
      final request = controller.refresh();
      await started.future;
      owned.value = [freshSong(1)];
      await request;
      await controller.refresh();
      expect(calls, 2);
      expect(controller.items.map((s) => s['ytid']), [freshSong(2)['ytid']]);
    } finally {
      first.complete([freshSong(1)]);
      controller.dispose();
      offline.dispose();
      owned.dispose();
    }
  });
  test(
    'recent listening does not cancel the first discovery request',
    () async {
      final offline = ValueNotifier(false), recent = ValueNotifier(0);
      final first = Completer<List<Map>>();
      final started = Completer<void>();
      final catalog = FakeDiscoveriesCatalog((_) {
        started.complete();
        return first.future;
      });
      final controller = NewDiscoveriesController(
        offline: offline,
        changes: [],
        tasteChanges: [recent],
        knownLibrary: () => DiscoveryLibrary([]),
        resolveLibrary: (_) async => DiscoveryLibrary([]),
        taste: () => [freshSong(99)],
        catalog: catalog,
      );
      try {
        final request = controller.refresh();
        await started.future;
        recent.value++;
        first.complete([freshSong(1)]);
        await request;
        expect(controller.items, hasLength(1));
        expect(catalog.calls, 1);
      } finally {
        controller.dispose();
        offline.dispose();
        recent.dispose();
      }
    },
  );

  group('legacy link resolution', () {
    const ids = ['abcdefghijk', 'lmnopqrstuv', '12345678901', 'ABCDEFGHIJK'];
    test('offline and invalid IDs cannot reach transport', () async {
      var calls = 0;
      Future<Map> lookup(String id) async {
        calls++;
        return {'ytid': id};
      }

      expect(
        await PlaylistSharingService.expandCompactPlaylist(
          {'title': 'demo', 'list': ids},
          offline: true,
          lookup: lookup,
        ),
        isNull,
      );
      expect(
        await PlaylistSharingService.expandCompactPlaylist(
          {
            'title': 'demo',
            'list': ['local:7', '../bad'],
          },
          offline: false,
          lookup: lookup,
        ),
        isNull,
      );
      expect(calls, 0);
    });
    test('bounded workers preserve order and expose partial counts', () async {
      var active = 0, maximum = 0;
      final result = await PlaylistSharingService.expandCompactPlaylist(
        {'title': 'demo', 'list': ids},
        offline: false,
        lookup: (id) async {
          active++;
          if (active > maximum) maximum = active;
          await Future<void>.delayed(const Duration(milliseconds: 5));
          active--;
          if (id == ids[1]) throw StateError('gone');
          return {'ytid': id};
        },
      );
      expect(maximum, lessThanOrEqualTo(3));
      expect(result!.requested, 4);
      expect(result.resolved, 3);
      expect(result.partial, true);
      expect((result.playlist['list'] as List).map((s) => s['ytid']), [
        ids[0],
        ids[2],
        ids[3],
      ]);
    });
    test('all failed or expired resolves produce no playlist', () async {
      final result = await PlaylistSharingService.expandCompactPlaylist(
        {'title': 'demo', 'list': ids},
        offline: false,
        budget: const Duration(milliseconds: 20),
        lookup: (_) => Completer<Map>().future,
      );
      expect(result, isNull);
    });
  });
  test(
    'logger bounds retained entries and characters but keeps total count',
    () {
      final saved = debugPrint;
      debugPrint = (String? _, {int? wrapWidth}) {};
      try {
        final log = Logger();
        for (var i = 0; i < 400; i++) log.log('event $i', error: 'x' * 1000);
        expect(log.getLogCount(), 400);
        expect(log.logs.length, lessThanOrEqualTo(Logger.maxCharacters));
        expect(log.logs, contains('event 399'));
        expect(log.logs, isNot(contains('event 0:')));
        log.log('latest', error: 'x' * (Logger.maxCharacters * 2));
        expect(log.logs.length, lessThanOrEqualTo(Logger.maxCharacters));
        expect(log.logs, contains('latest'));
      } finally {
        debugPrint = saved;
      }
    },
  );
}
