import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/localization/app_localizations.dart';
import 'package:musify/screens/file_playlist_import_page.dart';
import 'package:musify/screens/library_portability_page.dart';
import 'package:musify/services/local_audio_service.dart';
import 'package:musify/utilities/library_portability.dart';

import 'helpers/portability_fakes.dart';

Widget shell(Widget child, {double scale = 1}) => MaterialApp(
  locale: const Locale('it'),
  localizationsDelegates: const [
    AppLocalizations.delegate,
    ...GlobalMaterialLocalizations.delegates,
  ],
  supportedLocales: AppLocalizations.supportedLocales,
  builder: (c, w) => MediaQuery(
    data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
    child: w!,
  ),
  home: child,
);
void main() {
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('musify_f2_ui_');
    Hive.init(root.path);
    await Hive.openBox('user');
    await Hive.openBox('settings');
    await Hive.openBox('localLibrary');
    localAudioService = LocalAudioService(
      SyntheticAudioSource(),
      SyntheticPermission(),
      isAndroid: false,
    );
    await localAudioService.initialize();
  });
  tearDown(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });
  testWidgets(
    'ambiguous matches require a visible choice; cancellation changes no record',
    (tester) async {
      late BuildContext context;
      await tester.pumpWidget(
        shell(
          Scaffold(
            body: Builder(
              builder: (c) {
                context = c;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      final old = syntheticLocal('1');
      final candidates = [syntheticLocal('2'), syntheticLocal('3')];
      final choosing = chooseLocalCandidate(context, candidates);
      await tester.pumpAndSettle();
      expect(find.textContaining('2.mp3'), findsOneWidget);
      expect(find.textContaining('3.mp3'), findsOneWidget);
      await tester.tap(find.textContaining('3.mp3'));
      await tester.pumpAndSettle();
      expect((await choosing)!['ytid'], 'local:external:3');
      expect(old['ytid'], 'local:external:1');
      final cancelled = chooseLocalCandidate(context, candidates);
      await tester.pumpAndSettle();
      Navigator.of(context).pop();
      await tester.pumpAndSettle();
      expect(await cancelled, null);
    },
  );
  testWidgets(
    'missing local file remains visible and has no playable/link target',
    (tester) async {
      await tester.runAsync(
        () => Hive.box('user')
            .put(pendingTracksKey, [pendingLocalTrack(syntheticLocal('9'))]),
      );
      await tester.pumpWidget(shell(const LibraryPortabilityPage()));
      await tester.pumpAndSettle();
      expect(find.textContaining('Da ricollegare'), findsWidgets);
      final button = tester.widget<IconButton>(
        find.widgetWithIcon(IconButton, Icons.link),
      );
      expect(button.onPressed, null);
      expect(tester.takeException(), null);
    },
  );
  testWidgets('file import stays usable on compact viewport and large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(shell(const FilePlaylistImportPage(), scale: 2));
    await tester.pumpAndSettle();
    expect(find.text('Importa playlist da file'), findsOneWidget);
    expect(find.text('Scegli un file di playlist'), findsOneWidget);
    expect(tester.takeException(), null);
  });
  testWidgets(
    'metadata editor can be cancelled without changing the file record',
    (tester) async {
      await tester.runAsync(
        () => localAudioService.importTracks([syntheticLocal('2')]),
      );
      await tester.pumpWidget(shell(const LibraryPortabilityPage()));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithIcon(IconButton, Icons.edit_outlined));
      await tester.pumpAndSettle();
      expect(find.text('Titolo del brano'), findsOneWidget);
      await tester.tap(find.text('Annulla'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), null);
      expect(Hive.box('localLibrary').get('songs')[0]['title'], 'Song');
    },
  );
}
