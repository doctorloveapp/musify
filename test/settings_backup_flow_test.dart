import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:audio_service/audio_service.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/localization/app_localizations.dart';
import 'package:musify/main.dart' as app;
import 'package:musify/screens/settings_page.dart';
import 'package:musify/services/audio_service.dart';
import 'package:musify/services/portable_backup.dart';
import 'package:rxdart/rxdart.dart';

// Only the toast's media-item observation is needed. No player is started.
final class UiHandler implements MusifyAudioHandler {
  @override
  final mediaItem = BehaviorSubject<MediaItem?>.seeded(null);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class MemoryFile extends PlatformFile {
  MemoryFile(this.name, this.bytes);
  @override
  final String name;
  final Uint8List bytes;
  @override
  Future<Uint8List> readAsBytes() async => bytes;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class BackupPicker extends FilePickerPlatform {
  List<PlatformFile> files = [];
  final saved = <String>[];
  int multiCalls = 0, singleCalls = 0;
  @override
  Future<List<PlatformFile>> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    multiCalls++;
    expectSync(type, FileType.any);
    expectSync(allowedExtensions, null);
    return files;
  }

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    singleCalls++;
    expectSync(type, FileType.custom);
    expectSync(allowedExtensions, ['json']);
    return files.singleOrNull;
  }

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    Function(FilePickerStatus)? onFileSaving,
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    expectSync(bytes, isNotEmpty);
    saved.add(fileName);
    return Uri.file('C:/fake/$fileName');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late BackupPicker picker;
  late FilePickerPlatform previous;
  late UiHandler handler;
  late Map<String, Uint8List> hivePair;
  late Uint8List json;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('musify_backup_menu_');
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
    await Hive.box('user').put('likedSongs', [
      {'ytid': 'abcdefghijk', 'title': 'Synthetic song'},
    ]);
    await Hive.box('settings').put('themeIndex', 0);
    final backup = PortableBackup.capture();
    hivePair = await backup.compatibleHive();
    json = Uint8List.fromList(utf8.encode(backup.encode()));
    handler = UiHandler();
    app.audioHandler = handler;
  });
  setUp(() {
    previous = FilePickerPlatform.instance;
    picker = BackupPicker();
    FilePickerPlatform.instance = picker;
  });
  tearDown(() => FilePickerPlatform.instance = previous);
  tearDownAll(() async {
    await handler.mediaItem.close();
    await Hive.close();
    await root.delete(recursive: true);
  });

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 4));
  }

  Future<void> openMenu(WidgetTester tester, {required bool restore}) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          snackBarTheme: const SnackBarThemeData(
            behavior: SnackBarBehavior.floating,
          ),
        ),
        locale: const Locale('it'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: const SettingsPage(),
      ),
    );
    await tester.pumpAndSettle();
    final row = find.text(restore ? 'Ripristina dati utente' : 'Crea backup');
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    expectSync(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Continua'))
          .onPressed,
      isNull,
    );
    expectSync(
      tester.widget<RadioGroup<bool>>(find.byType(RadioGroup<bool>)).groupValue,
      isNull,
    );
    expectSync(picker.saved, isEmpty);
    expectSync(picker.multiCalls + picker.singleCalls, 0);
  }

  Future<void> choose(WidgetTester tester, bool complete) async {
    await tester.tap(
      find.text(complete ? 'Completo' : 'Compatibile con la 11.7.8'),
    );
    await tester.pumpAndSettle();
    expectSync(picker.saved, isEmpty);
    expectSync(picker.multiCalls + picker.singleCalls, 0);
    expectSync(
      tester
          .widget<RadioListTile<bool>>(
            find.byWidgetPredicate(
              (w) => w is RadioListTile<bool> && w.value == complete,
            ),
          )
          .selected,
      true,
    );
    await tester.tap(find.text('Continua'));
    await tester.pumpAndSettle();
  }

  Future<void> drain(WidgetTester tester, bool Function() ready) async {
    for (var i = 0; i < 100 && !ready(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expectSync(ready(), true);
    await tester.pumpAndSettle();
    expectSync(tester.takeException(), isNull);
  }

  for (final complete in [false, true]) {
    testWidgets(
      'Settings backup selects format explicitly, then exports ($complete)',
      (tester) async {
        await openMenu(tester, restore: false);
        await choose(tester, complete);
        await drain(tester, () => picker.saved.length == (complete ? 1 : 2));
        expectSync(
          picker.saved,
          complete ? ['musify-backup.json'] : ['user.hive', 'settings.hive'],
        );
        await finish(tester);
      },
    );

    testWidgets(
      'Settings restore opens correct picker and preserves preview/cancel ($complete)',
      (tester) async {
        picker.files = complete
            ? [MemoryFile('backup.json', json)]
            : [
                for (final entry in hivePair.entries)
                  MemoryFile('${entry.key}.hive', entry.value),
              ];
        await openMenu(tester, restore: true);
        final before = PortableBackup.capture().fingerprint;
        await choose(tester, complete);
        await drain(
          tester,
          () => find.byType(SwitchListTile).evaluate().isNotEmpty,
        );
        expectSync(picker.multiCalls, complete ? 0 : 1);
        expectSync(picker.singleCalls, complete ? 1 : 0);
        expectSync(
          tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
          false,
        );
        await tester.tap(find.text('Annulla'));
        await tester.pumpAndSettle();
        expectSync(PortableBackup.capture().fingerprint, before);
        await finish(tester);
      },
    );
  }

  for (final present in ['user', 'settings']) {
    testWidgets(
      'Settings restore missing Hive companion refuses before any writes ($present)',
      (tester) async {
        picker.files = [MemoryFile('$present.hive', Uint8List(0))];
        await openMenu(tester, restore: true);
        final before = PortableBackup.capture().fingerprint;
        await choose(tester, false);
        final missing = present == 'user' ? 'settings.hive' : 'user.hive';
        expectSync(
          find.textContaining('File mancanti o ripetuti: $missing.'),
          findsOneWidget,
        );
        expectSync(find.byType(SwitchListTile), findsNothing);
        expectSync(PortableBackup.capture().fingerprint, before);
        await finish(tester);
      },
    );
  }

  for (final restore in [false, true]) {
    testWidgets(
      'Settings format dialog cancellation never opens a picker ($restore)',
      (tester) async {
        await openMenu(tester, restore: restore);
        await tester.tap(find.text('Annulla'));
        await tester.pumpAndSettle();
        expectSync(picker.saved, isEmpty);
        expectSync(picker.multiCalls + picker.singleCalls, 0);
        expectSync(tester.takeException(), isNull);
        await finish(tester);
      },
    );
  }
}
