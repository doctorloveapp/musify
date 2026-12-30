import 'dart:async';
import 'dart:io';
import 'dart:ui' show Locale;

import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:just_audio/just_audio.dart';
import 'package:musify/main.dart' show logger;
import 'package:musify/services/audio_service.dart';
import 'package:musify/services/catalog_radio_service.dart';
import 'package:musify/services/io_service.dart';
import 'package:musify/services/local_audio_service.dart';
import 'package:musify/services/settings_manager.dart';
import 'package:musify/services/stream_requests.dart';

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
  _CarHandler(
    _CarPlayer player,
    FakeCatalogRadio catalog, {
    MethodChannel? channel,
  }) : super(
         player: player,
         carRadioProvider: catalog,
         carRadioChannel: channel,
       );

  final requested = <String>[];
  final unavailable = <String>{};
  bool rejectResolution = false;
  Object? failure;

  @override
  Future<String?> resolveOnlineUrl(
    Map song, {
    required StreamDemand demand,
  }) async {
    final id = song['ytid'] as String;
    requested.add(id);
    if (failure case final error?) throw error;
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

  const channel = MethodChannel('com.danilo.musify/car_radio');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  Future<void> tapRetry(int ticket) async {
    final done = Completer<void>();
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall('retry', ticket)),
      (_) => done.complete(),
    );
    await done.future;
  }

  test('absent network, manual retry once and stale ticket ignored', () async {
    var network = 'absent';
    messenger.setMockMethodCallHandler(channel, (_) async => network);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await handler.stop();
    await player.dispose();
    player = _CarPlayer();
    handler = _CarHandler(player, catalog, channel: channel);
    await handler.playFromMediaId('genre_radio:jazz');
    expect(catalog.genreLookups, 0);
    expect(
      handler.playbackState.value.errorMessage,
      contains('Internet assente'),
    );
    expect(logger.logs, contains('result=no_network'));
    final ticket = handler.playbackState.value.errorCode!;
    network = 'unvalidated';
    await Future.wait([tapRetry(ticket), tapRetry(ticket)]);
    expect(catalog.genreLookups, 1);
    expect(player.started.single, startsWith('jazz song'));
    expect(handler.playbackState.value.errorMessage, isNull);
    await tapRetry(ticket);
    expect(catalog.genreLookups, 1);
    expect(logger.logs, contains('found=90 selected=50 result=ready'));
    expect(logger.logs, contains('queued=50 result=started'));
  });

  test('deadline preserves playback, one retry starts same genre, late data ignored', () async {
    await handler.stop();
    await player.dispose();
    player = _CarPlayer();
    handler = _CarHandler(player, catalog, channel: channel);
    messenger.setMockMethodCallHandler(channel, (_) async => 'validated');
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await handler.playFromMediaId('genre_radio:pop');
    await player.seek(const Duration(seconds: 23));
    final queue = handler.queue.value;
    final pending = catalog.pending[RadioGenre.rock] =
        Completer<List<GenreTrack>>();
    final timer = Stopwatch()..start();
    final first = handler.playFromMediaId('genre_radio:rock');
    await handler.playFromMediaId('genre_radio:rock');
    await first;
    expect(timer.elapsedMilliseconds, greaterThanOrEqualTo(17990));
    expect(catalog.genreLookups, 2);
    expect(player.position, const Duration(seconds: 23));
    expect(player.playing, isTrue);
    expect(handler.queue.value, same(queue));
    expect(handler.playbackState.value.playing, isTrue);
    expect(
      handler.playbackState.value.errorMessage,
      contains('Ricerca scaduta'),
    );
    expect(logger.logs, contains('result=search_timeout'));
    catalog.pending.clear();
    await tapRetry(handler.playbackState.value.errorCode!);
    pending.complete(catalog.pools[RadioGenre.rock]);
    await Future<void>.delayed(Duration.zero);
    expect(catalog.genreLookups, 3);
    expect(player.started, hasLength(2));
    expect(player.started.last, startsWith('rock song'));
  });

  for (final stop in [false, true]) {
    test('cancel pending catalog on ${stop ? 'stop' : 'pause'}', () async {
      await handler.playFromMediaId('genre_radio:pop');
      final pending = catalog.pending[RadioGenre.jazz] =
          Completer<List<GenreTrack>>();
      final search = handler.playFromMediaId('genre_radio:jazz');
      await Future<void>.delayed(Duration.zero);
      expect(catalog.genreLookups, 2);
      await (stop ? handler.stop() : handler.pause());
      await search.timeout(const Duration(seconds: 1));
      pending.complete(catalog.pools[RadioGenre.jazz]);
      await Future<void>.delayed(Duration.zero);
      expect(player.playing, isFalse);
      expect(player.started.single, startsWith('pop song'));
      expect(handler.playbackState.value.errorMessage, isNull);
      expect(logger.logs, contains('result=cancelled'));
    });
  }

  test(
    'empty, network, catalog and playback failures remain distinct',
    () async {
      catalog.pools[RadioGenre.rock] = [];
      await handler.playFromMediaId('genre_radio:rock');
      expect(
        handler.playbackState.value.errorMessage,
        contains('Nessun brano'),
      );
      final pending = catalog.pending[RadioGenre.jazz] =
          Completer<List<GenreTrack>>();
      final search = handler.playFromMediaId('genre_radio:jazz');
      await Future<void>.delayed(Duration.zero);
      pending.completeError(const SocketException('sensitive-url'));
      await search;
      expect(
        handler.playbackState.value.errorMessage,
        contains('Errore di rete'),
      );
      expect(logger.logs, isNot(contains('sensitive-url')));
      catalog.fail = true;
      await handler.playFromMediaId('genre_radio:pop');
      expect(handler.playbackState.value.errorMessage, contains('Catalogo'));
      catalog.fail = false;
      handler.rejectResolution = true;
      await handler.playFromMediaId('genre_radio:pop');
      expect(
        handler.playbackState.value.errorMessage,
        contains('Riproduzione'),
      );
      handler.failure = const SocketException('offline');
      await handler.playFromMediaId('genre_radio:pop');
      expect(
        handler.playbackState.value.errorMessage,
        contains('Errore di rete'),
      );
      expect(player.loads, 0);
    },
  );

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
