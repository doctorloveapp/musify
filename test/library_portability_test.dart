import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:musify/services/file_playlist_import.dart';
import 'package:musify/services/hive_restore.dart';
import 'package:musify/services/library_portability_service.dart';
import 'package:musify/services/local_audio_service.dart';
import 'package:musify/services/portable_backup.dart';
import 'package:musify/utilities/library_portability.dart';
import 'package:musify/utilities/playlist_csv.dart';
import 'package:musify/utilities/song_source.dart';

import 'helpers/portability_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late SyntheticAudioSource source;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('musify_f2_');
    Hive.init(root.path);
    for (final name in [
      'user',
      'settings',
      'localLibrary',
      'userNoBackup',
      'cache',
    ]) {
      await Hive.openBox(name);
    }
    source = SyntheticAudioSource();
    localAudioService = LocalAudioService(
      source,
      SyntheticPermission(),
      isAndroid: false,
    );
    await localAudioService.initialize();
  });
  tearDown(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });

  test('MediaStore ID does not select a different recording; ambiguity stays explicit', () {
    final old = syntheticLocal('7');
    final collision = syntheticLocal('7', title: 'Different');
    expect(localCandidates(old, [collision]), isEmpty);
    expect(
      localCandidates(old, [syntheticLocal('8'), syntheticLocal('9')]),
      hasLength(2),
    );
    expect(
      localCandidates(old, [syntheticLocal('8', album: 'Another')]),
      isEmpty,
    );
  });
  test('missing references are quarantined without stale URIs or streams, idempotently', () {
    final old = syntheticLocal('7');
    final user = {
      'customPlaylists': [
        {
          'ytid': 'customId-p',
          'source': 'user-created',
          'list': [old],
          'generatedCoverSongIds': [old['ytid']],
        },
      ],
      'likedSongs': [old],
    };
    final next = prepareLocalReferences(user, [
      syntheticLocal('7', title: 'Other'),
    ]);
    final track = next['likedSongs'][0];
    expect(track['ytid'], startsWith('local:pending:'));
    expect(track['missing'], true);
    expect(track.containsKey('localUri'), false);
    expect(track['source'], deviceLocalSource);
    expect(next['customPlaylists'][0]['generatedCoverSongIds'], [
      track['ytid'],
    ]);
    expect(prepareLocalReferences(next, []), next);
    expect(user['likedSongs']![0]['ytid'], old['ytid']);
  });
  test(
    'only a confirmed match rewrites playlist, favorites, mosaic and binding',
    () {
      final old = syntheticLocal('1');
      final user = prepareLocalReferences({
        'customPlaylists': [
          {
            'ytid': 'customId-p',
            'list': [old],
            'generatedCoverSongIds': [old['ytid']],
          },
        ],
        'likedSongs': [old],
      }, []);
      final id = user['likedSongs'][0]['ytid'] as String;
      final before = copyPortableValue(user);
      final target = syntheticLocal('2');
      final next = confirmLocalRelink(user, id, target);
      expect(next['likedSongs'][0]['ytid'], target['ytid']);
      expect(next['customPlaylists'][0]['generatedCoverSongIds'], [
        target['ytid'],
      ]);
      expect(next[pendingTracksKey], isEmpty);
      expect(user, before);
      expect(confirmedImportBinding(old, next, [target]), target);
      expect(
        () => confirmLocalRelink(user, id, syntheticLocal('3', title: 'Wrong')),
        throwsFormatException,
      );
    },
  );
  test('overrides survive migration to a new physical identity', () {
    final old = syntheticLocal('1');
    final user = prepareLocalReferences({
      'likedSongs': [old],
      localOverridesKey: [
        {
          'ytid': old['ytid'],
          'physicalKey': physicalTrackKey(old),
          'values': {'title': 'My title', 'trackNumber': 4, 'discNumber': 2},
        },
      ],
    }, []);
    final pending = (user[pendingTracksKey] as List).single;
    final linked = confirmLocalRelink(
      user,
      pending['ytid'],
      syntheticLocal('2'),
    );
    expect(linked['likedSongs'][0]['title'], 'My title');
    expect(linked[localOverridesKey][0]['physicalKey'], 'physical-2');
  });
  test('CSV preserves IDs, source, album, duration and order', () {
    final csv = createPlaylistCsv({
      'list': [
        {
          'ytid': 'abcdefghijk',
          'title': 'One, "live"',
          'artist': 'Singer',
          'album': 'A',
          'duration': 180,
        },
        syntheticLocal('2'),
      ],
    });
    final parsed = parsePlaylistFile('Musify_Example.csv', csv).single;
    expect(parsed.title, 'Example');
    expect(parsed.tracks.first.title, 'One, "live"');
    expect(parsed.tracks.first.reference, 'abcdefghijk');
    expect(parsed.tracks.last.local, true);
    expect(parsed.tracks.last.duration, '180');
    expect(
      parsePlaylistFile(
        'x.csv',
        'Track Name;Artist Name\nSong;Artist',
      ).single.tracks.single.title,
      'Song',
    );
  });
  test(
    'M3U local references never open files or network; HLS is rejected',
    () async {
      final parsed = parsePlaylistFile(
        'x.m3u8',
        '#EXTM3U\n#EXTINF:180,Artist - Song\n/storage/moved/2.mp3\nhttps://youtu.be/abcdefghijk\nhttps://example.test/stream.mp3',
      );
      var network = 0;
      final preview = await previewPlaylistFiles(
        parsed,
        library: [],
        user: {},
        offline: false,
        lookup: (t) async {
          network++;
          return null;
        },
      );
      expect(preview.single.first.track.local, true);
      expect(preview.single.first.selected, null);
      expect(preview.single[1].selected!['ytid'], 'abcdefghijk');
      expect(network, 0);
      expect(
        () => parsePlaylistFile(
          'hls.m3u8',
          '#EXTM3U\n#EXT-X-TARGETDURATION:6\nsegment.ts',
        ),
        throwsFormatException,
      );
      expect(
        parsePlaylistFile(
          'paths.m3u',
          '#EXTM3U\nC:\\Music\\1.mp3\n../1.mp3',
        ).single.tracks.every((t) => t.local),
        true,
      );
    },
  );
  test(
    'bare M3U paths match only imported filenames and expose duplicates',
    () async {
      final parsed = parsePlaylistFile('x.m3u', '../1.mp3');
      final preview = await previewPlaylistFiles(
        parsed,
        library: [
          syntheticLocal('1', filename: '1.mp3'),
          syntheticLocal('2', filename: '1.mp3'),
        ],
        user: {},
        offline: true,
        lookup: (_) async => throw StateError('No network'),
      );
      expect(preview.single.single.ambiguous, true);
    },
  );
  test('LastWave backup projects playlists only, ignoring account and mirror fields', () {
    final input = {
      'type': 'lastwave-backup',
      'schemaVersion': 9,
      'prefs': {'cookie': 'SECRET', 'password': 'SECRET'},
      'extraStores': {'token': 'SECRET'},
      'playlists': [
        {
          'id': 42,
          'title': 'Collection',
          'mode': 'normal',
          'customCoverUri': 'content://foreign/private-cover',
          'tracksJson': jsonEncode([
            {
              'name': 'Song',
              'artist': 'Artist',
              'url': 'https://youtu.be/abcdefghijk',
              'durationMs': 180000,
              'album': 'Album',
              'token': 'SECRET',
            },
          ]),
        },
      ],
    };
    final playlist = parsePlaylistFile(
      'lastwave.json',
      jsonEncode(input),
    ).single;
    expect(playlist.cover, null);
    expect(playlist.tracks.single.duration, 180);
    final encoded = jsonEncode(playlist.tracks.map((t) => t.metadata).toList());
    expect(encoded, isNot(contains('SECRET')));
    expect(
      () => parsePlaylistFile(
        'future.json',
        jsonEncode({...input, 'schemaVersion': 99}),
      ),
      throwsFormatException,
    );
    expect(
      parsePlaylistFile(
        'only.json',
        jsonEncode({
          'playlists': [
            {
              'title': 'Bare',
              'tracks': [
                {'name': 'Song', 'artist': 'Artist', 'url': 'abcdefghijk'},
              ],
            },
          ],
        }),
      ),
      hasLength(1),
    );
  });
  test('offline and cancellation perform no metadata lookup; deadline contains late responses', () async {
    final parsed = parsePlaylistFile(
      'x.csv',
      'Track Name,Artist Name\nSong,Artist',
    );
    var calls = 0;
    await previewPlaylistFiles(
      parsed,
      library: [],
      user: {},
      offline: true,
      lookup: (_) async {
        calls++;
        return null;
      },
    );
    expect(calls, 0);
    await previewPlaylistFiles(
      parsed,
      library: [],
      user: {},
      offline: false,
      cancelled: () => true,
      lookup: (_) async {
        calls++;
        return null;
      },
    );
    expect(calls, 0);
    final late = Completer<Map<String, dynamic>?>();
    final preview = await previewPlaylistFiles(
      parsed,
      library: [],
      user: {},
      offline: false,
      budget: const Duration(milliseconds: 20),
      lookup: (_) => late.future,
    );
    expect(preview.single.single.selected, null);
    late.complete({'ytid': 'abcdefghijk'});
    await Future<void>.delayed(Duration.zero);
    expect(preview.single.single.selected, null);
  });
  test('double import keeps order, generated covers, folder placement and manual cover', () async {
    final parsed = parsePlaylistFile(
      'x.csv',
      'Track Name,Artist Name,Track ID\nOne,Artist,abcdefghijk\nTwo,Artist,lmnopqrstuv\nOne,Artist,abcdefghijk',
    );
    final preview = await previewPlaylistFiles(
      parsed,
      library: [],
      user: {},
      offline: true,
      lookup: (_) async => null,
    );
    final first = importPlaylistState({}, parsed, preview);
    final copy = copyPortableValue(first);
    final again = importPlaylistState(first, parsed, preview);
    expect(again, first);
    expect(first, copy);
    final p = (again['customPlaylists'] as List).single;
    expect((p['list'] as List).map((s) => s['ytid']), [
      'abcdefghijk',
      'lmnopqrstuv',
    ]);
    final folder = {
      'customPlaylists': <Map>[],
      'playlistFolders': [
        {
          'id': 'f',
          'name': 'Folder',
          'playlists': [
            {...p, 'image': 'https://example.test/custom.jpg'},
          ],
        },
      ],
      fileImportsKey: again[fileImportsKey],
    };
    final moved = importPlaylistState(folder, parsed, preview);
    expect(moved['customPlaylists'], isEmpty);
    expect(
      moved['playlistFolders'][0]['playlists'][0]['image'],
      'https://example.test/custom.jpg',
    );
    expect(
      moved['playlistFolders'][0]['playlists'][0]['generatedCoverSongIds'],
      null,
    );
  });
  test('retry fills an earlier missing online row without duplicating existing tracks', () async {
    final input = [
      FileImportPlaylist('X', [
        FileImportTrack(title: 'One', reference: 'abcdefghijk'),
        FileImportTrack(title: 'Two'),
        FileImportTrack(title: 'Three', reference: '12345678901'),
      ]),
    ];
    final first = await previewPlaylistFiles(
      input,
      library: [],
      user: {},
      offline: true,
      lookup: (_) async => null,
    );
    final user = importPlaylistState({}, input, first);
    final next = await previewPlaylistFiles(
      input,
      library: [],
      user: user,
      offline: false,
      lookup: (_) async => {
        'ytid': 'lmnopqrstuv',
        'title': 'Two',
        'artist': 'Artist',
      },
    );
    final retry = importPlaylistState(user, input, next);
    expect(
      (retry['customPlaylists'][0]['list'] as List).map((s) => s['ytid']),
      ['abcdefghijk', 'lmnopqrstuv', '12345678901'],
    );
  });
  test('ambiguous local import stays pending; a confirmed retry replaces its placeholder', () async {
    final parsed = parsePlaylistFile(
      'x.csv',
      createPlaylistCsv({
        'list': [syntheticLocal('1')],
      }),
    );
    final library = [syntheticLocal('2'), syntheticLocal('3')];
    final preview = await previewPlaylistFiles(
      parsed,
      library: library,
      user: {},
      offline: true,
      lookup: (_) async => throw StateError('No local fallback'),
    );
    final pending = importPlaylistState({}, parsed, preview);
    expect(pending[pendingTracksKey], hasLength(1));
    preview.single.single.selected = library.last;
    final linked = importPlaylistState(pending, parsed, preview);
    expect(linked['customPlaylists'][0]['list'], hasLength(1));
    expect(
      linked['customPlaylists'][0]['list'][0]['ytid'],
      library.last['ytid'],
    );
    expect(linked[pendingTracksKey], isEmpty);
  });
  test('F2 fields restore from schema 2; schema 1 remains readable; Hive omits F2 fields', () async {
    final legacy = PortableBackup.decode(
      jsonEncode({
        'type': 'musify-backup',
        'schemaVersion': 1,
        'sections': {
          'user': {
            'likedSongs': [
              {'ytid': 'abcdefghijk', 'title': 'Song'},
            ],
          },
          'settings': {'themeIndex': 1},
        },
      }),
    );
    await legacy.apply();
    expect(Hive.box('user').get('likedSongs')[0]['ytid'], 'abcdefghijk');
    final user = prepareLocalReferences(legacy.sections['user']!, []);
    user[localOverridesKey] = [
      {
        'ytid': 'local:external:2',
        'physicalKey': 'physical-2',
        'values': {'title': 'New', 'trackNumber': 3},
      },
    ];
    user[fileImportsKey] = [
      {'ytid': 'customId-import-test', 'fingerprint': 'test'},
    ];
    user[localBindingsKey] = [
      {
        'ytid': 'local:pending:test',
        'targetId': 'local:external:2',
        'physicalKey': 'physical-2',
      },
    ];
    user[pendingTracksKey] = [pendingLocalTrack(syntheticLocal('8'))];
    final backup = PortableBackup({
      'user': user,
      'settings': legacy.sections['settings']!,
    });
    final decoded = PortableBackup.decode(backup.encode());
    await decoded.apply();
    for (final key in portabilityKeys) {
      expect(Hive.box('user').get(key), user[key]);
    }
    final pair = await PortableBackup.capture().compatibleHive();
    final native = await readHiveBackup(pair['user']!);
    expect(native.keys.any((key) => key.startsWith('portable')), false);
    expect(native['likedSongs'][0]['ytid'], 'abcdefghijk');
  });
  test('metadata edits persist across rescan and reopening, without touching original audio', () async {
    final original = File('${root.path}/original.mp3');
    await original.writeAsString('SYNTHETIC AUDIO - DO NOT CHANGE');
    final track = {...syntheticLocal('2'), 'audioPath': original.path};
    await localAudioService.importTracks([track]);
    await Hive.box('user').put('likedSongs', [track]);
    await saveLocalMetadata(track, {
      'title': 'My name',
      'artist': 'My artist',
      'album': 'My album',
      'trackNumber': 7,
      'discNumber': 2,
    });
    expect(localAudioService.localSongs.value.single['title'], 'My name');
    expect(Hive.box('localLibrary').get('songs')[0]['title'], 'Song');
    await localAudioService.importTracks([track]);
    expect(localAudioService.localSongs.value.single['trackNumber'], 7);
    await localAudioService.initialize();
    expect(localAudioService.localSongs.value.single['artist'], 'My artist');
    expect(await original.readAsString(), 'SYNTHETIC AUDIO - DO NOT CHANGE');
    expect(source.queries, 0);
    final encoded = PortableBackup.capture().encode();
    await PortableBackup.decode(encoded).apply();
    await localAudioService.refreshMetadata();
    expect(localAudioService.localSongs.value.single['discNumber'], 2);
    expect(source.queries, 0);
  });
}
