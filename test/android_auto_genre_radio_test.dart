import 'dart:async';
import 'dart:io';
import 'dart:ui' show Locale;

import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:just_audio/just_audio.dart';
import 'package:musify/services/audio_service.dart';
import 'package:musify/services/catalog_radio_service.dart';
import 'package:musify/services/io_service.dart';
import 'package:musify/services/local_audio_service.dart';
import 'package:musify/services/settings_manager.dart';

import 'helpers/catalog_radio_fake.dart';
import 'helpers/radio_player.dart';

class _CarPlayer extends RadioTestPlayer {
  String? rejectTrack;
  final pendingLoads = <String, Completer<void>>{};
  final loading = StreamController<String>.broadcast();
  final started = <String>[];

  @override
  Future<Duration?> setAudioSource(
    AudioSource source, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
  }) async {
    final loaded = await super.setAudioSource(
      source,
      preload: preload,
      initialIndex: initialIndex,
      initialPosition: initialPosition,
    );
    final id =
        (sequenceState.currentSource?.tag as MediaItem?)?.extras?['ytid'];
    final pending = pendingLoads[id];
    if (id is String && pending != null) {
      loading.add(id);
      await pending.future;
    }
    if (id == rejectTrack) {
      throw PlayerException(0, 'Fixture source failure', 0);
    }
    return loaded;
  }

  @override
  Future<void> play() async {
    final tag = sequenceState.currentSource?.tag as MediaItem?;
    if (tag != null) started.add(tag.title);
    await super.play();
  }

  @override
  Future<void> dispose() async {
    await loading.close();
    await super.dispose();
  }
}

class _CarHandler extends MusifyAudioHandler {
  _CarHandler(_CarPlayer player, FakeCatalogRadio catalog)
    : super(player: player, carRadioProvider: catalog);

  final requested = <String>[];
  final unavailable = <String>{};
  bool rejectResolution = false;

  @override
  Future<String?> resolveOnlineUrl(Map song) async {
    final id = song['ytid'] as String;
    requested.add(id);
    return rejectResolution || unavailable.contains(id)
        ? null
        : 'https://audio.test/$id';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late _CarPlayer player;
  late _CarHandler handler;
  late FakeCatalogRadio catalog;

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('musify_auto_radio');
    Hive.init(directory.path);
    applicationDirPath = directory.path;
    for (final name in [
      'settings',
      'user',
      'userNoBackup',
      'cache',
      'localLibrary',
    ]) {
      await Hive.openBox(name);
    }
    await initializeLocalAudioService();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.ryanheise.audio_session'),
          (_) async => null,
        );
  });
  setUp(() {
    languageSetting = const Locale('it');
    offlineMode.value = false;
    sponsorBlockSupport.value = false;
    wrappedEnabled.value = false;
    playNextSongAutomatically.value = false;
    catalog = FakeCatalogRadio();
    player = _CarPlayer();
    handler = _CarHandler(player, catalog);
  });
  tearDown(() async {
    await handler.stop();
    await player.dispose();
  });
  tearDownAll(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  test(
    'browser exposes all genres by group and starts Jazz without UI',
    () async {
      final root = await handler.getChildren(AudioService.browsableRootId);
      expect(root.map((item) => item.id), [
        'playlists',
        'liked_songs',
        'genre_radio',
      ]);
      expect(root.last.title, 'Radio');
      final rows = await handler.getChildren(root.last.id);
      expect(
        rows.map((item) => item.title),
        RadioGenre.values.map((genre) => genre.label),
      );
      const group = 'android.media.browse.CONTENT_STYLE_GROUP_TITLE_HINT';
      expect(rows.map((item) => item.extras![group]), [
        ...List.filled(7, 'Mainstream'),
        ...List.filled(7, 'Ritmo'),
        ...List.filled(5, 'Atmosfera'),
      ]);
      expect(rows.every((item) => item.playable == true), isTrue);
      final jazz = rows.singleWhere((item) => item.title == 'Jazz');
      expect((await handler.getMediaItem(jazz.id))?.id, jazz.id);
      await handler.prepareFromMediaId(jazz.id);
      expect(catalog.genreLookups, 0);
      expect(handler.requested, isEmpty);
      expect(handler.queue.value, isEmpty);
      await handler.playFromMediaId(jazz.id);
      expect(player.playing, isTrue);
      expect(handler.currentSong?['title'], startsWith('jazz song'));
      expect(handler.queue.value, hasLength(50));
      expect(
        handler.queue.value.map((item) => item.extras?['ytid']).toSet(),
        hasLength(50),
      );
    },
  );

  test('a late Rock catalog result cannot start over Jazz', () async {
    final pending = catalog.pending[RadioGenre.rock] =
        Completer<List<GenreTrack>>();
    final rock = handler.playFromMediaId('genre_radio:rock');
    await handler.playFromMediaId('genre_radio:jazz');
    pending.complete(catalog.pools[RadioGenre.rock]);
    await rock;
    expect(player.started.single, startsWith('jazz song'));
    expect(handler.currentSong?['title'], startsWith('jazz song'));
  });

  test('radio launch selects the first resolvable track and drops the failed prefix', () async {
    final tracks = catalog.pools[RadioGenre.jazz]!
        .take(4)
        .map((track) => track.song)
        .toList();
    handler.unavailable.addAll(
      tracks.take(2).map((song) => song['ytid'] as String),
    );
    final session = GenreRadioSession(
      genre: RadioGenre.jazz,
      provider: catalog,
      initial: tracks,
    );
    final selection = await handler.launchRadio(tracks, genre: session);
    expect(selection, tracks.skip(2).toList());
    expect(player.loads, 1);
    expect(player.started.single, tracks[2]['title']);
    expect(handler.queue.value.first.extras?['ytid'], tracks[2]['ytid']);
    expect(session.songs.first, tracks[2]);
    expect(session.ids, contains(tracks[0]['ytid']));
  });

  test(
    'three failed opening candidates keep the previous source and queue',
    () async {
      await handler.playFromMediaId('genre_radio:pop');
      final source = player.audioSource;
      const position = Duration(seconds: 45);
      await player.seek(position);
      final queue = handler.queue.value;
      final tracks = catalog.pools[RadioGenre.jazz]!
          .take(5)
          .map((track) => track.song)
          .toList();
      handler.unavailable.addAll(
        tracks.take(3).map((song) => song['ytid'] as String),
      );
      handler.requested.clear();
      expect(await handler.launchRadio(tracks), isNull);
      expect(
        handler.requested.where(
          (id) => tracks.any((song) => song['ytid'] == id),
        ),
        tracks.take(3).map((song) => song['ytid']),
      );
      expect(handler.queue.value, queue);
      expect(player.audioSource, same(source));
      expect(player.position, position);
      expect(player.playing, isTrue);
    },
  );

  test('Jazz cancels a trial load of Rock before Rock can start', () async {
    await handler.playFromMediaId('genre_radio:pop');
    final track = catalog.pools[RadioGenre.rock]!.first;
    final id = track.song['ytid'] as String;
    catalog.pools[RadioGenre.rock] = [track];
    final pendingLoad = player.pendingLoads[id] = Completer<void>();
    final trial = player.loading.stream.first;
    final rock = handler.playFromMediaId('genre_radio:rock');
    expect(await trial.timeout(const Duration(seconds: 2)), id);
    await handler
        .playFromMediaId('genre_radio:jazz')
        .timeout(const Duration(seconds: 3));
    pendingLoad.complete();
    await rock;
    expect(player.started.last, startsWith('jazz song'));
    expect(
      player.started.where((title) => title.startsWith('rock song')),
      isEmpty,
    );
  });

  test('offline, unavailable catalog and failed native load preserve current station', () async {
    final rockSongs = catalog.pools[RadioGenre.rock]!
        .take(10)
        .map((track) => track.song)
        .toList();
    final rock = GenreRadioSession(
      genre: RadioGenre.rock,
      provider: catalog,
      initial: rockSongs,
    );
    expect(await handler.startCatalogRadio(rockSongs, genre: rock), isTrue);
    const position = Duration(seconds: 37);
    await player.seek(position);
    final previous = player.audioSource;
    final queue = handler.queue.value;
    final loads = player.loads;
    offlineMode.value = true;
    await handler.playFromMediaId('genre_radio:jazz');
    expect(player.loads, loads);
    offlineMode.value = false;
    catalog.fail = true;
    await handler.playFromMediaId('genre_radio:jazz');
    expect(player.loads, loads);
    catalog.fail = false;
    handler.rejectResolution = true;
    await handler.playFromMediaId('genre_radio:jazz');
    expect(player.loads, loads);
    handler.rejectResolution = false;
    final jazz = catalog.pools[RadioGenre.jazz]!.first;
    catalog.pools[RadioGenre.jazz] = [jazz];
    player.rejectTrack = jazz.song['ytid'] as String;
    await handler.playFromMediaId('genre_radio:jazz');
    expect(handler.queue.value, queue);
    expect(handler.isGenreRadioSession(rock), isTrue);
    expect(player.audioSource, same(previous));
    expect(player.position, position);
    expect(player.playing, isTrue);
    expect(player.loads, loads + 2);
    expect(
      player.started.every((title) => title.startsWith('rock song')),
      isTrue,
    );
  });
}
