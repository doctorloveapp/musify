import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'helpers/portability_fakes.dart';
import 'helpers/radio_player.dart';

import 'package:audio_service/audio_service.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio/just_audio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/localization/app_localizations.dart';
import 'package:musify/main.dart' as app;
import 'package:musify/screens/now_playing_page.dart';
import 'package:musify/screens/song_radio_page.dart';
import 'package:musify/screens/catalog_radio_page.dart';
import 'package:musify/screens/settings_page.dart';
import 'package:musify/services/data_manager.dart';
import 'package:musify/services/hive_restore.dart';
import 'package:musify/services/local_audio_service.dart';
import 'package:musify/services/lyrics_manager.dart';
import 'package:musify/services/player_artwork_resolver.dart';
import 'package:musify/services/portable_backup.dart';
import 'package:musify/services/radio_artwork_service.dart';
import 'package:musify/services/song_radio_service.dart';
import 'package:musify/services/settings_manager.dart';
import 'package:musify/theme/app_themes.dart';
import 'package:musify/theme/app_colors.dart';
import 'package:musify/widgets/cached_song_artwork.dart';
import 'package:musify/widgets/custom_bar.dart';
import 'package:musify/widgets/liquid_glass.dart';
import 'package:musify/widgets/listening_recap_card.dart';
import 'package:musify/widgets/mini_player.dart';
import 'package:musify/widgets/now_playing/immersive_player.dart';
import 'package:musify/widgets/now_playing/lyrics_panel.dart';
import 'package:musify/widgets/now_playing/now_playing_artwork.dart';
import 'package:musify/widgets/now_playing/player_glass.dart';
import 'package:musify/widgets/now_playing/synced_lyrics_view.dart';
import 'package:musify/widgets/song_bar.dart';
import 'package:musify/widgets/song_artwork.dart';

class ControlledArtworkResolver extends PlayerArtworkResolver {
  final pending = <String, Completer<Uri?>>{};
  @override
  Future<Uri?> resolve(MediaItem track, {bool online = true}) =>
      (pending[track.id] ??= Completer<Uri?>()).future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late RadioTestPlayer player;
  late RadioTestHandler handler;
  late MediaItem metadata;
  late File brightCover, darkCover;
  final capture = GlobalKey();

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('musify_immersive_');
    Hive.init(root.path);
    for (final name in [
      'user',
      'settings',
      'userNoBackup',
      'cache',
      'localLibrary',
    ]) {
      await Hive.openBox(name);
    }
    localAudioService = LocalAudioService(
      SyntheticAudioSource(),
      SyntheticPermission(),
      isAndroid: false,
    );
    await localAudioService.initialize();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.ryanheise.audio_session'),
          (_) async => null,
        );
    player = RadioTestPlayer();
    handler = RadioTestHandler(player);
    app.audioHandler = handler;
    for (final bright in [false, true]) {
      final recorder = ui.PictureRecorder();
      Canvas(recorder)
          .drawColor(bright ? Colors.white : Colors.black, BlendMode.src);
      final picture = recorder.endRecording();
      final image = await picture.toImage(64, 64);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      // Flutter may memory-map FileImage buffers until GC on Windows. Keep
      // these private visual fixtures outside the disposable Hive directory.
      final file = File(
        'artifacts/immersive-fixtures/${bright ? 'bright' : 'dark'}.png',
      ).absolute;
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
      picture.dispose();
      if (bright) {
        brightCover = file;
      } else {
        darkCover = file;
      }
    }
    for (final cover in [brightCover, darkCover]) {
      for (final provider in <ImageProvider>[
        FileImage(cover),
        ResizeImage(
          FileImage(File(cover.uri.toFilePath())),
          width: 960,
          height: 960,
          policy: ResizeImagePolicy.fit,
        ),
      ]) {
        final ready = Completer<void>();
        final stream = provider.resolve(ImageConfiguration.empty);
        final listener = ImageStreamListener(
          (_, __) {
            if (!ready.isCompleted) ready.complete();
          },
          onError: (Object error, StackTrace? stack) {
            if (!ready.isCompleted) ready.completeError(error, stack);
          },
        );
        stream.addListener(listener);
        await ready.future;
        stream.removeListener(listener);
      }
    }
    metadata = MediaItem(
      id: 'abcdefghijk',
      title: 'Synthetic Song',
      artist: 'Synthetic Artist',
      duration: const Duration(minutes: 4),
      artUri: Uri.file(brightCover.path),
      extras: {'ytid': 'abcdefghijk', 'artWorkPath': brightCover.path},
    );
    // Prime the real shared LRC cache through a simulated provider.
    await LyricsManager(
      client: MockClient(
        (_) async => http.Response(
          jsonEncode([
            {
              'trackName': metadata.title,
              'artistName': metadata.artist,
              'duration': 240,
              'syncedLyrics': '[00:01.00]First line\n[00:06.00]Active line\n[00:30.00]Later line',
            },
          ]),
          200,
        ),
      ),
    ).fetchLyricsResult(
      TrackInfo(
        title: metadata.title,
        artist: metadata.artist!,
        duration: metadata.duration,
      ),
    );
  });
  setUp(() async {
    await Hive.box('settings').clear();
    await setImmersivePlayerEnabled(false);
    reloadSettingsFromStorage();
    wrappedEnabled.value = false;
    offlineMode.value = false;
    showAudioQualityBadge.value = false;
    syncedLyricsEnabled.value = true;
    sleepTimerNotifier.value = const Duration(minutes: 15);
    handler.queue.add([metadata, metadata.copyWith(id: 'next-song')]);
    handler.mediaItem.add(metadata);
    player.positions.add(const Duration(seconds: 7));
    player.states.add(PlayerState(true, ProcessingState.ready));
    handler.playbackState.add(
      PlaybackState(
        playing: true,
        processingState: AudioProcessingState.ready,
        updatePosition: const Duration(seconds: 7),
      ),
    );
  });
  tearDownAll(() async {
    await handler.stop();
    await player.dispose();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    await Hive.close();
    await for (final entry in root.list()) {
      await entry.delete(recursive: true);
    }
    await root.delete();
  });

  Future<void> mount(
    WidgetTester tester,
    Widget page, {
    Brightness brightness = Brightness.dark,
    double scale = 1,
    bool reduceMotion = true,
    Size size = const Size(393, 852),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final theme = getAppTheme(
      ColorScheme.fromSeed(
        seedColor: Colors.deepPurple,
        brightness: brightness,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        locale: const Locale('it'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(scale),
            disableAnimations: reduceMotion,
          ),
          child: RepaintBoundary(
            key: capture,
            child: LiquidGlassBackground(child: child!),
          ),
        ),
        home: page,
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 40)),
    );
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 4));
  }

  testWidgets(
    'playlist SongBar shares selected cover only in immersive mode; default rows unchanged',
    (tester) async {
      const item = MediaItem(
        id: 'coherence-row',
        title: 'Row Song',
        artist: 'Row Artist',
      );
      const selected = 'https://is1-ssl.mzstatic.com/coherence.jpg';
      await tester.runAsync(() async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('plugins.flutter.io/path_provider'),
              (_) async => root.path,
            );
        await addOrUpdateData<Map>(
          'cache',
          PlayerArtworkResolver.keyFor(item),
          {'at': DateTime.now().millisecondsSinceEpoch, 'url': selected},
        );
        await PlayerArtworkResolver.instance.cachedArtwork(item);
        await setImmersivePlayerEnabled(true);
      });
      Widget row({bool enhanced = true}) => Scaffold(
        body: Center(
          child: SongBar(
            {
              'ytid': item.id,
              'title': item.title,
              'artist': item.artist,
              'lowResImage': 'https://i.ytimg.com/vi/coherence/default.jpg',
            },
            false,
            useResolvedArtwork: enhanced,
          ),
        ),
      );
      await mount(tester, row());
      expect(find.byType(CachedSongArtwork), findsOneWidget);
      final thumbnail = tester
          .widgetList<CachedNetworkImage>(find.byType(CachedNetworkImage))
          .firstWhere((image) => image.imageUrl == selected);
      expect(thumbnail.fadeInDuration, Duration.zero);
      expect(thumbnail.fadeOutDuration, Duration.zero);
      expect(thumbnail.memCacheWidth, 160);
      expect(
        tester
            .widgetList<CachedNetworkImage>(find.byType(CachedNetworkImage))
            .any((i) => i.imageUrl == selected),
        isTrue,
      );
      await tester.runAsync(() => setImmersivePlayerEnabled(false));
      await tester.pump();
      expect(find.byType(CachedSongArtwork), findsNothing);
      final original = tester.widget<CachedNetworkImage>(
        find.byType(CachedNetworkImage).first,
      );
      expect(original.fadeInDuration, const Duration(milliseconds: 500));
      expect(original.memCacheWidth, 256);
      await tester.runAsync(() => setImmersivePlayerEnabled(true));
      await mount(tester, row(enhanced: false));
      expect(find.byType(CachedSongArtwork), findsNothing);
      await finish(tester);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(seconds: 11));
    },
  );

  testWidgets(
    'mini-player keeps its selected cover on play; Original and local covers preserved',
    (tester) async {
      final online = metadata.copyWith(
        id: 'mini-coherence',
        artUri: Uri.parse('https://i.ytimg.com/vi/mini/default.jpg'),
        extras: const {'ytid': 'mini-coherence'},
      );
      const selected = 'https://is1-ssl.mzstatic.com/mini-selected.jpg';
      await tester.runAsync(() async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('plugins.flutter.io/path_provider'),
              (_) async => root.path,
            );
        await setImmersivePlayerEnabled(true);
      });
      handler.mediaItem.add(online);
      await tester.runAsync(() async {
        await addOrUpdateData<Map>(
          'cache',
          PlayerArtworkResolver.keyFor(online),
          {
            'at': DateTime.now().millisecondsSinceEpoch,
            'url': 'https://is1-ssl.mzstatic.com/mini-before.jpg',
          },
        );
        await PlayerArtworkResolver.instance.cachedArtwork(online);
      });
      final loads = player.loads, seeks = player.seeks, pauses = player.pauses;
      final queue = handler.queue.value;
      await mount(tester, const Scaffold(body: Center(child: MiniPlayer())));
      // The handler position stream is broadcast (not replayed to new views).
      player.positions.add(const Duration(seconds: 8));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      expect(find.byType(CachedSongArtwork), findsOneWidget);
      expect(
        tester
            .widgetList<CachedNetworkImage>(find.byType(CachedNetworkImage))
            .any((i) => i.imageUrl == selected),
        isFalse,
      );
      // Metadata enrichment must not replace the identity's selected cover.
      await tester.runAsync(() async {
        await addOrUpdateData<Map>(
          'cache',
          PlayerArtworkResolver.keyFor(online),
          {'at': DateTime.now().millisecondsSinceEpoch, 'url': selected},
        );
        await PlayerArtworkResolver.instance.resolve(online);
      });
      await tester.pump();
      expect(
        tester
            .widgetList<CachedNetworkImage>(find.byType(CachedNetworkImage))
            .any((i) => i.imageUrl == selected),
        isFalse,
      );
      expect(
        tester
            .widgetList<CachedNetworkImage>(find.byType(CachedNetworkImage))
            .any(
              (i) =>
                  i.imageUrl == 'https://is1-ssl.mzstatic.com/mini-before.jpg',
            ),
        isTrue,
      );
      expect(handler.mediaItem.value, same(online));
      expect(handler.queue.value, same(queue));
      expect(
        [player.loads, player.seeks, player.pauses],
        [loads, seeks, pauses],
      );
      await tester.runAsync(() => setImmersivePlayerEnabled(false));
      await tester.pump();
      expect(find.byType(CachedSongArtwork), findsNothing);
      expect(
        tester
            .widget<SongArtworkWidget>(find.byType(SongArtworkWidget))
            .metadata
            .artUri,
        online.artUri,
      );
      await tester.runAsync(() => setImmersivePlayerEnabled(true));
      handler.mediaItem.add(metadata);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
      expect(
        tester
            .widget<SongArtworkWidget>(find.byType(SongArtworkWidget))
            .metadata
            .artUri,
        metadata.artUri,
      );
      expect(
        tester
            .widgetList<CachedNetworkImage>(find.byType(CachedNetworkImage))
            .any((i) => i.imageUrl == selected),
        isFalse,
      );
      await finish(tester);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(seconds: 11));
    },
  );

  for (final type in ['song', 'artist', 'genre']) {
    testWidgets(
      'radio $type rows keep the same selected artwork when playback starts without audio reload',
      (tester) async {
        final item = MediaItem(
          id: 'radio-coherence-$type',
          title: 'Radio cover $type',
          artist: 'Synthetic Artist',
          artUri: Uri.parse('https://i.ytimg.com/vi/$type/default.jpg'),
          extras: {'ytid': 'radio-coherence-$type'},
        );
        final song = <String, dynamic>{
          'ytid': item.id,
          'title': item.title,
          'artist': item.artist,
          'highResImage': item.artUri.toString(),
          'lowResImage': item.artUri.toString(),
        };
        RadioArtworkService.instance = RadioArtworkService(
          load: (_) async => null,
        );
        await tester.runAsync(() async {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(
                const MethodChannel('plugins.flutter.io/path_provider'),
                (_) async => root.path,
              );
          await setImmersivePlayerEnabled(true);
          await addOrUpdateData<Map>(
            'cache',
            PlayerArtworkResolver.keyFor(item),
            {
              'at': DateTime.now().millisecondsSinceEpoch,
              'url': 'https://is1-ssl.mzstatic.com/radio-before-$type.jpg',
            },
          );
          await PlayerArtworkResolver.instance.cachedArtwork(item);
        });
        final page = type == 'song'
            ? SongRadioPage(session: SongRadioSession([song]))
            : CatalogRadioPage(
                view: CatalogRadioView(title: 'Radio $type', songs: [song]),
              );
        final selected =
            'https://is1-ssl.mzstatic.com/radio-selected-$type.jpg';
        final loads = player.loads, seeks = player.seeks;
        await mount(tester, page, size: const Size(393, 900));
        expect(find.byType(CachedSongArtwork), findsOneWidget);
        await tester.runAsync(() async {
          await addOrUpdateData<Map>(
            'cache',
            PlayerArtworkResolver.keyFor(item),
            {'at': DateTime.now().millisecondsSinceEpoch, 'url': selected},
          );
          expect(
            await PlayerArtworkResolver.instance.resolve(item),
            Uri.parse('https://is1-ssl.mzstatic.com/radio-before-$type.jpg'),
          );
        });
        await tester.pump();
        expect(
          tester
              .widgetList<CachedNetworkImage>(find.byType(CachedNetworkImage))
              .any(
                (image) =>
                    image.imageUrl ==
                    'https://is1-ssl.mzstatic.com/radio-before-$type.jpg',
              ),
          true,
        );
        expect(player.loads, loads);
        expect(player.seeks, seeks);
        await finish(tester);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump(const Duration(seconds: 11));
      },
    );
  }

  testWidgets('Time Machine recap opts into the shared cached covers', (
    tester,
  ) async {
    await mount(
      tester,
      Scaffold(
        body: ListeningRecapCard(
          periodLabel: 'December 2026',
          minutes: 20,
          songs: [
            {
              'ytid': 'local:recap',
              'title': 'Local recap',
              'artist': 'Artist',
              'artworkPath': brightCover.path,
              'lowResImage': brightCover.uri.toString(),
            },
          ],
          onSongTap: (_) {},
        ),
      ),
    );
    expect(
      tester.widget<SongBar>(find.byType(SongBar)).useResolvedArtwork,
      isTrue,
    );
    await finish(tester);
  });

  testWidgets(
    'immersive lyrics repeatedly open and close without hidden image loads or stale scrolling',
    (tester) async {
      await tester.runAsync(() => setImmersivePlayerEnabled(true));
      await mount(tester, const NowPlayingPage());
      expect(find.byType(SongArtworkWidget), findsNothing);
      final images = tester.widgetList<Image>(
        find.descendant(
          of: find.byType(ImmersivePlayerBackdrop),
          matching: find.byType(Image),
        ),
      );
      for (final image in images) {
        final provider = image.image as ResizeImage;
        expect(provider.width, 960);
        expect(provider.height, 960);
        expect(provider.policy, ResizeImagePolicy.fit);
      }
      for (var i = 0; i < 10; i++) {
        await tester.tap(
          find.byWidgetPredicate(
            (w) => w is PlayerGlassButton && w.tooltip == 'Testi',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pump(const Duration(milliseconds: 400));
        expect(
          find.byType(SyncedLyricsView),
          i.isEven ? findsOneWidget : findsNothing,
        );
        expect(find.byType(PlayerArtworkFrame), findsNothing);
        expect(tester.takeException(), isNull);
      }
      await finish(tester);
    },
  );

  test('new installation defaults to immersive; explicit choices persist and reload', () async {
    await Hive.box('settings').delete('immersivePlayerEnabled');
    reloadSettingsFromStorage();
    expect(immersivePlayerEnabled.value, true);
    await setImmersivePlayerEnabled(false);
    reloadSettingsFromStorage();
    expect(immersivePlayerEnabled.value, false);
    await setImmersivePlayerEnabled(true);
    await Hive.box('settings').close();
    await Hive.openBox('settings');
    immersivePlayerEnabled.value = false;
    reloadSettingsFromStorage();
    expect(immersivePlayerEnabled.value, true);
  });

  test('complete JSON contains every default and saved Settings choice; Hive stays legacy', () async {
    await Hive.box('settings').delete('immersivePlayerEnabled');
    expect(completeSettingDefaults.keys.toSet(), backupSettingKeys);
    final empty = PortableBackup.capture();
    final defaults = PortableBackup.decode(
      (await empty.withArtwork()).encode(),
    );
    expect(defaults.sections['settings']!.keys.toSet(), backupSettingKeys);
    expect(defaults.sections['settings']!['immersivePlayerEnabled'], true);
    final values = <String, dynamic>{
      for (final entry in completeSettingDefaults.entries)
        entry.key: entry.value is bool ? !(entry.value as bool) : entry.value,
      'languageCode': 'it',
      'immersivePlayerEnabled': true,
      'themeIndex': 2,
      'accentColor': 0xffc90022,
      'audioQuality': 'low',
      'shouldWeCheckUpdates': true,
      'equalizerBandGains': [1.0, -2.0],
      'playlistSortType': 'artist',
      'offlineSortType': 'title',
    };
    await Hive.box('settings').putAll(values);
    final captured = PortableBackup.capture();
    final json = PortableBackup.decode((await captured.withArtwork()).encode());
    expect(json.sections['settings'], values);
    final hive = await captured.compatibleHive();
    final legacy = await readHiveBackup(hive['settings']!);
    expect(legacy.containsKey('immersivePlayerEnabled'), false);
    expect(legacy, Map.of(values)..remove('immersivePlayerEnabled'));
    await Hive.box('settings').clear();
    await json.apply();
    reloadSettingsFromStorage();
    expect(Hive.box('settings').toMap(), values);
    expect(immersivePlayerEnabled.value, true);
  });

  test('black palette preset persists dark AMOLED choice and complete JSON contains it', () async {
    expect(availableColors, contains(Colors.black));
    await setAccentColor(Colors.black);
    final settings = Hive.box('settings');
    expect(settings.get('accentColor'), 0xff000000);
    expect(settings.get('themeIndex'), ThemeMode.dark.index);
    expect(settings.get('usePureBlackColor'), true);
    expect(settings.get('useSystemColor'), false);
    reloadSettingsFromStorage();
    brightness = Brightness.dark;
    final theme = getAppTheme(getAppColorScheme(null, null));
    expect(theme.colorScheme.surface, Colors.black);
    expect(isMonochromeBlackScheme(theme.colorScheme), true);
    final palette = LiquidGlassPalette.from(theme.colorScheme);
    expect(HSLColor.fromColor(palette.vividAccent).saturation, 0);
    expect(HSLColor.fromColor(palette.deepAccent).saturation, 0);
    final backup = PortableBackup.decode(PortableBackup.capture().encode());
    expect(backup.sections['settings']!['accentColor'], 0xff000000);
    expect(backup.sections['settings']!['usePureBlackColor'], true);
    await setAccentColor(Colors.red);
    expect(usePureBlackColor.value, false);
    expect(
      isMonochromeBlackScheme(
        getAppTheme(getAppColorScheme(null, null)).colorScheme,
      ),
      false,
    );
  });

  testWidgets(
    'black preset renders a real black background without colored Aurora',
    (tester) async {
      await tester.runAsync(() => setAccentColor(Colors.black));
      brightness = Brightness.dark;
      await tester.pumpWidget(
        MaterialApp(
          theme: getAppTheme(getAppColorScheme(null, null)),
          home: const LiquidGlassBackground(child: SizedBox.expand()),
        ),
      );
      final background = tester.widget<ColoredBox>(
        find.byKey(const ValueKey('pure-black-background')),
      );
      expect(background.color, Colors.black);
      expect(
        find.descendant(
          of: find.byType(LiquidGlassBackground),
          matching: find.byType(RepaintBoundary),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test('old JSON without new preference remains readable and retains existing style', () {
    for (final schema in [1, 2]) {
      final old = PortableBackup.decode(
        jsonEncode({
          'type': 'musify-backup',
          'schemaVersion': schema,
          'sections': {
            'user': <String, dynamic>{},
            'settings': {'themeIndex': 1},
          },
        }),
      );
      final current = PortableBackup({
        'user': {},
        'settings': {'immersivePlayerEnabled': true},
      });
      expect(
        old
            .mergeInto(current, old.fields)
            .sections['settings']!['immersivePlayerEnabled'],
        true,
      );
    }
  });

  testWidgets(
    'black color automatically enables the visible pure-black Settings switch',
    (tester) async {
      final oldMode = themeMode;
      addTearDown(() => themeMode = oldMode);
      themeMode = ThemeMode.dark;
      await tester.runAsync(() async {
        await Hive.box('settings').put('usePureBlackColor', false);
        usePureBlackColor.value = false;
      });
      await mount(tester, const SettingsPage());
      final bar = find.byWidgetPredicate(
        (w) => w is CustomBar && w.tileName == 'Tema nero puro',
      );
      final toggle = find.descendant(of: bar, matching: find.byType(Switch));
      expect(tester.widget<Switch>(toggle).value, false);
      await tester.runAsync(() => setAccentColor(Colors.black));
      await tester.pump();
      expect(tester.widget<Switch>(toggle).value, true);
      expect(Hive.box('settings').get('usePureBlackColor'), true);
      await finish(tester);
    },
  );

  testWidgets('Preferences exposes the existing styled persistent switch', (
    tester,
  ) async {
    await mount(tester, const SettingsPage());
    final setting = find.byType(ImmersivePlayerSetting);
    await tester.ensureVisible(setting);
    await tester.pump();
    final toggle = find.descendant(of: setting, matching: find.byType(Switch));
    expect(tester.widget<Switch>(toggle).value, false);
    await tester.runAsync(() async {
      await tester.tap(toggle);
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await tester.pump();
    expect(tester.widget<Switch>(toggle).value, true);
    expect(Hive.box('settings').get('immersivePlayerEnabled'), true);
    await finish(tester);
  });

  testWidgets(
    'live switch keeps the original session, active lyrics, offset, controls and timer',
    (tester) async {
      await mount(tester, const NowPlayingPage());
      expect(find.byType(ImmersivePlayerBackdrop), findsNothing);
      final pageState = tester.state(find.byType(NowPlayingPage));
      // Flip through the existing artwork gesture, then keep the real LRC view mounted.
      await tester.tap(find.byType(NowPlayingArtwork));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(find.byType(SyncedLyricsView), findsOneWidget);
      final panel = tester.state(find.byType(LyricsPanel));
      final synced = tester.state(find.byType(SyncedLyricsView));
      final loads = player.loads, seeks = player.seeks, plays = player.plays;
      final queue = handler.queue.value;
      final timer = sleepTimerNotifier.value;
      final sliderRect = tester.getRect(find.byType(Slider));
      for (final enabled in [true, false, true]) {
        await tester.runAsync(() => setImmersivePlayerEnabled(enabled));
        await tester.pump();
        expect(tester.state(find.byType(LyricsPanel)), same(panel));
        expect(tester.state(find.byType(SyncedLyricsView)), same(synced));
        expect(handler.queue.value, same(queue));
        expect(handler.mediaItem.value, same(metadata));
        expect(player.position, const Duration(seconds: 7));
        expect(
          [player.loads, player.seeks, player.plays],
          [loads, seeks, plays],
        );
        expect(sleepTimerNotifier.value, timer);
        expect(tester.getRect(find.byType(Slider)), sliderRect);
        expect(find.byType(SongMenuButton), findsOneWidget);
        expect(find.text('Active line'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
      expect(tester.state(find.byType(NowPlayingPage)), same(pageState));
      await finish(tester);
    },
  );

  testWidgets(
    'lyrics button keeps full-screen cover without the old frame or artwork crop',
    (tester) async {
      await tester.runAsync(() => setImmersivePlayerEnabled(true));
      await mount(tester, const NowPlayingPage());
      final coverImages = tester.widgetList<Image>(
        find.descendant(
          of: find.byType(ImmersivePlayerBackdrop),
          matching: find.byType(Image),
        ),
      );
      expect(coverImages.map((image) => image.fit), everyElement(BoxFit.cover));
      final button = find.byWidgetPredicate(
        (w) => w is PlayerGlassButton && w.tooltip == 'Testi',
      );
      await tester.tap(button);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(find.byType(SyncedLyricsView), findsOneWidget);
      final backdrop = find.byType(ImmersivePlayerBackdrop);
      expect(backdrop, findsOneWidget);
      expect(tester.widget<ImmersivePlayerBackdrop>(backdrop).lyrics, true);
      expect(tester.getSize(backdrop), const Size(393, 852));
      expect(
        find.ancestor(
          of: find.byType(LyricsPanel),
          matching: find.byType(PlayerArtworkFrame),
        ),
        findsNothing,
      );
      expect(find.byType(PlayerArtworkFrame), findsNothing);
      for (final image in tester.widgetList<Image>(
        find.descendant(of: backdrop, matching: find.byType(Image)),
      )) {
        expect(image.fit, BoxFit.cover);
      }
      await tester.tap(button);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(tester.widget<ImmersivePlayerBackdrop>(backdrop).lyrics, false);
      expect(tester.takeException(), isNull);
      await finish(tester);
    },
  );

  testWidgets(
    'late artwork is ignored after track changes or player disposal',
    (tester) async {
      final service = ControlledArtworkResolver();
      final remote = metadata.copyWith(
        artUri: Uri.parse('https://i.ytimg.com/vi/abcdefghijk/default.jpg'),
      );
      final current = ValueNotifier(remote);
      await mount(
        tester,
        Scaffold(
          body: ValueListenableBuilder<MediaItem>(
            valueListenable: current,
            builder: (_, item, __) =>
                ImmersivePlayerBackdrop(metadata: item, resolver: service),
          ),
        ),
      );
      List<String> filePaths() =>
          tester.widgetList<Image>(find.byType(Image)).map((image) {
            final provider = image.image;
            final source = provider is ResizeImage
                ? provider.imageProvider
                : provider;
            return source is FileImage ? source.file.uri.toString() : '';
          }).toList();
      current.value = remote.copyWith(id: 'second', title: 'Second song');
      await tester.pump();
      service.pending[metadata.id]!.complete(Uri.file(darkCover.path));
      await tester.pump();
      await tester.pump();
      expect(filePaths(), isEmpty);
      expect(
        find.byKey(const ValueKey('immersive-artwork-loading')),
        findsOneWidget,
      );
      expect(filePaths(), isNot(contains(darkCover.uri.toString())));
      service.pending['second']!.complete(Uri.file(darkCover.path));
      await tester.pump();
      await tester.pump();
      expect(filePaths(), contains(darkCover.uri.toString()));
      current.value = remote.copyWith(id: 'third', title: 'Third song');
      await tester.pump();
      await finish(tester);
      service.pending['third']!.complete(Uri.file(darkCover.path));
      await tester.pump();
      expect(tester.takeException(), isNull);
      current.dispose();
    },
  );

  for (final brightness in Brightness.values) {
    for (final bright in [false, true]) {
      testWidgets(
        'immersive lyrics contrast, large text and full-screen cover: $brightness/$bright',
        (tester) async {
          await tester.runAsync(() => setImmersivePlayerEnabled(true));
          final cover = bright ? brightCover : darkCover;
          handler.mediaItem.add(
            metadata.copyWith(
              artUri: Uri.file(cover.path),
              extras: {'ytid': metadata.id, 'artWorkPath': cover.path},
            ),
          );
          await mount(
            tester,
            const NowPlayingPage(),
            brightness: brightness,
            scale: 1.7,
            reduceMotion: false,
            size: const Size(360, 780),
          );
          expect(
            tester.getSize(find.byType(ImmersivePlayerBackdrop).first),
            const Size(360, 780),
          );
          await tester.tap(find.byType(NowPlayingArtwork));
          await tester.pump();
          await tester.pump(const Duration(seconds: 1));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          await tester.pump();
          final textColor = Theme.of(tester.element(find.byType(LyricsPanel)))
              .colorScheme
              .onSecondaryContainer;
          expect(textColor, Colors.white);
          expect(
            find.descendant(
              of: find.byType(ImmersivePlayerBackdrop),
              matching: find.byType(RawImage),
            ),
            findsOneWidget,
          );
          for (final label in [metadata.title, metadata.artist!]) {
            final style = tester.widget<Text>(find.text(label).first).style!;
            expect(style.shadows, isNotEmpty);
            expect(
              style.shadows!.first.color,
              brightness == Brightness.dark ? Colors.black : Colors.white,
            );
          }
          final veil = tester.widget<ColoredBox>(
            find.byKey(const ValueKey('immersive-veil')),
          );
          expect(veil.color, Colors.transparent);
          final activeStyle = tester
              .widget<AnimatedDefaultTextStyle>(
                find
                    .ancestor(
                      of: find.text('Active line'),
                      matching: find.byType(AnimatedDefaultTextStyle),
                    )
                    .first,
              )
              .style;
          expect(activeStyle.shadows, isNotEmpty);
          expect(tester.takeException(), isNull);
          await tester.ensureVisible(find.byType(Slider));
          await tester.pump();
          expect(tester.takeException(), isNull);
          if (bright) {
            final boundary =
                capture.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            await tester.runAsync(() async {
              final image = await boundary.toImage();
              final bytes = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              await File('artifacts/immersive-lyrics-${brightness.name}.png')
                  .writeAsBytes(bytes!.buffer.asUint8List());
              image.dispose();
            });
          }
          await finish(tester);
        },
      );
    }
  }
}
