import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:musify/services/hive_restore.dart';
import 'package:musify/services/portable_backup.dart';
import 'package:musify/utilities/library_portability.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('musify_portable_test_');
    Hive.init(root.path);
    for (final name in ['user', 'settings']) await Hive.openBox(name);
    await Hive.box('user').putAll({
      'customPlaylists': [
        {
          'ytid': 'p1',
          'title': 'One',
          'source': 'user-created',
          'generatedCoverSongIds': ['abcdefghijk'],
          'list': [
            {'ytid': 'abcdefghijk', 'title': 'Song', 'duration': 180},
          ],
        },
      ],
      'likedSongs': [
        {'ytid': 'abcdefghijk', 'title': 'Song'},
      ],
      'pinnedPlaylistIds': ['p1'],
    });
    await Hive.box('settings').put('accentColor', 0xff123456);
  });
  tearDown(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });

  test(
    'JSON roundtrip preserves collections, cover IDs, ordering and settings',
    () async {
      final backup = PortableBackup.capture();
      final decoded = PortableBackup.decode(backup.encode());
      expect(decoded.sections, backup.sections);
      await decoded.apply();
      expect(PortableBackup.capture().sections, backup.sections);
    },
  );
  test('compatible files use native Hive values and omit new fields', () async {
    final backup = PortableBackup.capture();
    backup.sections['user']!['portableLocalReferences'] = [
      {'title': 'Local'},
    ];
    final files = await backup.compatibleHive();
    final user = await readHiveBackup(files['user']!);
    expect(user.containsKey('portableLocalReferences'), false);
    expect(
      user['customPlaylists'],
      backup.sections['user']!['customPlaylists'],
    );
    await restoreHiveBackups(files);
    expect(Hive.box('user').get('pinnedPlaylistIds'), ['p1']);
  });
  test(
    'merge is idempotent and keeps current settings and aggregate statistics',
    () {
      final current = PortableBackup.capture();
      final incoming = PortableBackup.decode(current.encode());
      incoming.sections['user']!['likedSongs'] = [
        {'ytid': 'abcdefghijk'},
        {'ytid': 'lmnopqrstuv'},
      ];
      incoming.sections['settings']!['accentColor'] = 0;
      final merged = incoming.mergeInto(current, incoming.fields);
      expect(merged.sections['user']!['likedSongs'], hasLength(2));
      expect(merged.sections['settings']!['accentColor'], 0xff123456);
      expect(
        incoming.mergeInto(merged, incoming.fields).sections,
        merged.sections,
      );
    },
  );
  test('replacement applies only selected fields', () {
    final current = PortableBackup.capture();
    final incoming = PortableBackup({
      'user': {'likedSongs': []},
      'settings': {},
    });
    final merged = incoming.mergeInto(current, {
      'user/likedSongs',
    }, replace: true);
    expect(merged.sections['user']!['likedSongs'], isEmpty);
    expect(merged.sections['user']!['customPlaylists'], hasLength(1));
  });
  test('folders, pins, recent history and aggregates survive merge without double counting', () {
    final current = PortableBackup({
      'user': {
        'playlistFolders': [
          {
            'id': 'f',
            'name': 'Original',
            'playlists': [
              {
                'ytid': 'p',
                'list': [
                  {'ytid': 'a'},
                ],
              },
            ],
          },
        ],
        'pinnedPlaylistIds': ['p'],
        'recentlyPlayedSongs': [
          {'ytid': 'a'},
        ],
        'wrappedListeningStats': {'totalMs': 100},
      },
      'settings': {},
    });
    final incoming = PortableBackup({
      'user': {
        'playlistFolders': [
          {
            'id': 'f',
            'name': 'Other',
            'playlists': [
              {
                'ytid': 'p',
                'list': [
                  {'ytid': 'b'},
                ],
              },
              {'ytid': 'q', 'list': []},
            ],
          },
        ],
        'pinnedPlaylistIds': ['p', 'q'],
        'recentlyPlayedSongs': [
          {'ytid': 'a'},
          {'ytid': 'b'},
        ],
        'wrappedListeningStats': {'totalMs': 200},
      },
      'settings': {},
    });
    final merged = incoming.mergeInto(current, incoming.fields);
    final folder = merged.sections['user']!['playlistFolders'][0];
    expect(folder['name'], 'Original');
    expect((folder['playlists'] as List).map((p) => p['ytid']), ['p', 'q']);
    expect(folder['playlists'][0]['list'], [
      {'ytid': 'a'},
      {'ytid': 'b'},
    ]);
    expect(merged.sections['user']!['pinnedPlaylistIds'], ['p', 'q']);
    expect(merged.sections['user']!['recentlyPlayedSongs'], [
      {'ytid': 'a'},
      {'ytid': 'b'},
    ]);
    expect(merged.sections['user']!['wrappedListeningStats'], {'totalMs': 100});
  });
  test('capture is isolated from later in-place edits including custom cover paths', () async {
    final before = PortableBackup.capture();
    final fingerprint = before.fingerprint;
    Hive.box('user').get('customPlaylists')[0]['image'] =
        '/different-cover.jpg';
    expect(before.fingerprint, fingerprint);
    expect(PortableBackup.capture().fingerprint, isNot(fingerprint));
  });
  test('bad input and unsupported future schema rejected', () {
    expect(() => PortableBackup.decode('broken'), throwsFormatException);
    expect(
      () => PortableBackup.decode(
        jsonEncode({
          'type': 'musify-backup',
          'schemaVersion': 999,
          'sections': {},
        }),
      ),
      throwsFormatException,
    );
  });
  test(
    'malformed field types, nested tracks and preference ranges rejected',
    () {
      for (final fields in [
        {'likedSongs': 'not a list'},
        {
          'playlistFolders': [
            {
              'id': 'f',
              'name': 'Folder',
              'playlists': ['invalid nested playlist'],
            },
          ],
        },
        {
          'customPlaylists': [
            {
              'ytid': 'p',
              'list': ['invalid'],
            },
          ],
        },
      ]) {
        final backup = PortableBackup({'user': fields, 'settings': {}});
        expect(
          () => PortableBackup.decode(backup.encode()),
          throwsFormatException,
        );
      }
      final backup = PortableBackup({
        'user': {},
        'settings': {'repeatMode': 99},
      });
      expect(
        () => PortableBackup.decode(backup.encode()),
        throwsFormatException,
      );
    },
  );
  test('same playlist and folder merge new children without overwriting metadata or order', () {
    final current = PortableBackup.capture();
    final incoming = PortableBackup({
      'user': {
        'customPlaylists': [
          {
            'ytid': 'p1',
            'title': 'Changed',
            'list': [
              {'ytid': 'abcdefghijk'},
              {'ytid': 'new'},
            ],
          },
        ],
      },
      'settings': {},
    });
    final result = incoming.mergeInto(current, incoming.fields);
    final playlist =
        (result.sections['user']!['customPlaylists'] as List).single;
    expect(playlist['title'], 'One');
    expect((playlist['list'] as List).map((s) => s['ytid']), [
      'abcdefghijk',
      'new',
    ]);
    expect(playlist['generatedCoverSongIds'], ['abcdefghijk']);
    expect(
      current.sections['user']!['customPlaylists'][0]['list'],
      hasLength(1),
    );
    expect(
      incoming.mergeInto(result, incoming.fields).sections,
      result.sections,
    );
  });
  test(
    'late concurrent change aborts without closing or overwriting live boxes',
    () async {
      final backup = PortableBackup.capture();
      await expectLater(
        backup.apply(stillCurrent: () => false),
        throwsStateError,
      );
      expect(Hive.isBoxOpen('user'), true);
      expect(Hive.box('user').get('likedSongs'), hasLength(1));
      expect(await File('${root.path}/musify-restore.json').exists(), false);
    },
  );
  test('JSON excludes credentials and expiring audio URLs but preserves local metadata', () async {
    await Hive.openBox('localLibrary');
    await Hive.box('localLibrary').put('songs', [
      {
        'ytid': 'local:external:7',
        'title': 'Local',
        'localUri': 'content://media/7',
        'audioPath': '/storage/song.mp3',
        'size': 1234,
      },
    ]);
    final backup = PortableBackup.capture();
    backup.sections['user']!['likedSongs'][0]['cookie'] = 'secret';
    backup.sections['user']!['likedSongs'][0]['streamUrl'] =
        'https://x.googlevideo.com/videoplayback?expire=1';
    final text = backup.encode();
    expect(text, isNot(contains('secret')));
    expect(text, isNot(contains('content://')));
    expect(text, isNot(contains('/storage/song')));
    final decoded = PortableBackup.decode(text);
    expect(decoded.pendingRecovery('portableLocalReferences'), 1);
    await decoded.apply();
    expect(Hive.box('localLibrary').get('songs'), hasLength(1));
    expect(Hive.box('user').get('portableLocalReferences')[0]['size'], 1234);
  });
  test(
    'embedded custom image survives deletion of the original file',
    () async {
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder)
          .drawColor(const ui.Color(0xff123456), ui.BlendMode.src);
      final picture = recorder.endRecording();
      final image = await picture.toImage(2, 2);
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!
          .buffer
          .asUint8List();
      image.dispose();
      picture.dispose();
      final original = File('${root.path}/cover.png');
      await original.writeAsBytes(bytes);
      final data = PortableBackup.capture();
      data.sections['user']!['customPlaylists'][0]['image'] = original.path;
      final backup = await data.withArtwork();
      expect(backup.artwork, hasLength(1));
      await original.delete();
      final decoded = PortableBackup.decode(backup.encode());
      await decoded.apply();
      final restoredImage =
          Hive.box('user').get('customPlaylists')[0]['image'] as String;
      expect(restoredImage.startsWith('data:image/png;base64,'), true);
      expect(UriData.parse(restoredImage).contentAsBytes(), bytes);
      // The stable edit dialog persists data URIs, not filesystem paths.
      // Repeat a full export/import using precisely that native representation.
      final second = await PortableBackup.capture().withArtwork();
      expect(second.artwork, hasLength(1));
      await PortableBackup.decode(second.encode()).apply();
      expect(
        UriData.parse(Hive.box('user').get('customPlaylists')[0]['image'])
            .contentAsBytes(),
        bytes,
      );
    },
  );
  test('corrupt embedded image never replaces the live library', () async {
    final data = PortableBackup.capture();
    data.sections['user']!['customPlaylists'][0]['image'] =
        '${root.path}/invalid.png';
    await File('${root.path}/invalid.png').writeAsString('not an image');
    await expectLater(data.withArtwork(), throwsA(anything));
    expect(Hive.box('user').get('likedSongs'), hasLength(1));
  });
  test(
    'native data URI cover over 1 MiB survives restore and portable export',
    () async {
      final random = Random(31);
      final pixels = Uint8List(768 * 768 * 4);
      for (var i = 0; i < pixels.length; i++) {
        pixels[i] = random.nextInt(256);
      }
      final ready = Completer<ui.Image>();
      ui.decodeImageFromPixels(
        pixels,
        768,
        768,
        ui.PixelFormat.rgba8888,
        ready.complete,
      );
      final image = await ready.future;
      final encoded = (await image.toByteData(format: ui.ImageByteFormat.png))!
          .buffer
          .asUint8List();
      image.dispose();
      final uri = 'data:image/png;base64,${base64Encode(encoded)}';
      expect(uri.length, greaterThan(1024 * 1024));
      final native = PortableBackup.capture();
      native.sections['user']!['customPlaylists'][0]['image'] = uri;
      await native.apply();
      expect(Hive.box('user').get('customPlaylists')[0]['image'], uri);
      final portable = await PortableBackup.capture().withArtwork();
      expect(portable.artwork, hasLength(1));
      await PortableBackup.decode(portable.encode()).apply();
      expect(
        Hive.box('user').get('customPlaylists')[0]['image'],
        startsWith('data:image/png;base64,'),
      );
    },
  );
  test(
    'colliding MediaStore identity cannot restore a different local file',
    () async {
      await Hive.openBox('localLibrary');
      await Hive.box('localLibrary').put('songs', [
        {
          'ytid': 'local:external:7',
          'title': 'Other file',
          'artist': 'Other artist',
          'source': 'local-device',
          'localUri': 'content://media/external/audio/media/7',
        },
      ]);
      final incoming = PortableBackup({
        'user': {
          'likedSongs': [
            {
              'ytid': 'local:external:7',
              'title': 'Original file',
              'artist': 'Original artist',
            },
          ],
        },
        'settings': {},
      });
      await incoming
          .mergeInto(PortableBackup.capture(), incoming.fields)
          .apply();
      final restoredLocal = (Hive.box('user').get('likedSongs') as List)
          .where((song) => song['source'] == 'local-device')
          .single;
      expect(restoredLocal['ytid'], startsWith('local:pending:'));
      expect(restoredLocal['missing'], true);
      expect(Hive.box('user').get(pendingTracksKey), hasLength(1));
      expect(Hive.box('localLibrary').get('songs')[0]['title'], 'Other file');
    },
  );
  test('process termination after one installed box rolls back at startup', () async {
    await Hive.box('user').put('sentinel', 'old-user');
    await Hive.box('settings').put('sentinel', 'old-settings');
    final beforeUser = Hive.box('user').toMap();
    final beforeSettings = Hive.box('settings').toMap();
    await Hive.close();
    final dart =
        '${Directory.current.path}/.fvm/flutter_sdk/bin/cache/dart-sdk/bin/dart.exe';
    final process = await Process.start(dart, [
      'test/helpers/interrupted_restore.dart',
      root.path,
    ]);
    final errors = process.stderr.transform(utf8.decoder).join();
    try {
      final installed = await process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 20));
      expect(installed, 'FIRST_BOX_INSTALLED');
    } finally {
      process.kill();
      await process.exitCode;
    }
    expect(await errors, isEmpty);
    expect(await File('${root.path}/musify-restore.json').exists(), true);
    await recoverInterruptedHiveRestore(root.path);
    await Hive.openBox('user');
    await Hive.openBox('settings');
    expect(Hive.box('user').get('sentinel'), 'old-user');
    expect(Hive.box('settings').get('sentinel'), 'old-settings');
    expect(Hive.box('user').toMap(), beforeUser);
    expect(Hive.box('settings').toMap(), beforeSettings);
  });
  test('unfinished transaction recovers both boxes before opening', () async {
    final original = await PortableBackup.capture().compatibleHive();
    await Hive.close();
    await File('${root.path}/musify-restore.json').writeAsString(
      jsonEncode({
        for (final entry in original.entries)
          entry.key: base64Encode(entry.value),
      }),
      flush: true,
    );
    await File('${root.path}/user.hive').writeAsBytes([]);
    await recoverInterruptedHiveRestore(root.path);
    await Hive.openBox('user');
    await Hive.openBox('settings');
    expect(Hive.box('user').get('likedSongs'), hasLength(1));
    expect(Hive.box('settings').get('accentColor'), 0xff123456);
  });
}
