import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/localization/app_localizations.dart';
import 'package:musify/services/portable_backup.dart';
import 'package:musify/services/data_manager.dart';
import 'package:musify/widgets/backup_choice.dart';

class CompatiblePicker extends FilePickerPlatform {
  bool called = false;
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
    called = true;
    expectSync(
      type,
      FileType.any,
      reason: 'Hive has no MIME registration; JSON-only MIME would disable old backups',
    );
    expectSync(allowedExtensions, null);
    return [];
  }
}

void main() {
  Future<BuildContext> mount(WidgetTester tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('it'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    return context;
  }

  testWidgets('explicit choice between compatible pair and complete JSON', (
    tester,
  ) async {
    final context = await mount(tester);
    final choosing = chooseCompleteBackup(context);
    await tester.pumpAndSettle();
    expectSync(find.text('Compatibile con la 11.7.8'), findsOneWidget);
    await tester.tap(find.text('Completo'));
    await tester.pumpAndSettle();
    expectSync(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text('Continua'));
    await tester.pumpAndSettle();
    expectSync(await choosing, true);
  });
  testWidgets('restore picker does not disable Hive when adding JSON support', (
    tester,
  ) async {
    final previous = FilePickerPlatform.instance;
    final picker = CompatiblePicker();
    FilePickerPlatform.instance = picker;
    addTearDown(() => FilePickerPlatform.instance = previous);
    final context = await mount(tester);
    final restoring = restoreData(context);
    await tester.pumpAndSettle();
    expectSync(picker.called, false);
    await tester.tap(find.text('Compatibile con la 11.7.8'));
    await tester.pumpAndSettle();
    expectSync(picker.called, false);
    await tester.tap(find.text('Continua'));
    await tester.pumpAndSettle();
    expectSync((await restoring).success, false);
    expectSync(picker.called, true);
  });
  testWidgets(
    'preview defaults to merge, counts conflicts and can cancel safely',
    (tester) async {
      final context = await mount(tester);
      final backup = PortableBackup({
        'user': {
          'likedSongs': [
            {'ytid': 'a', 'title': 'New'},
            {'ytid': 'b'},
          ],
        },
        'settings': {'themeIndex': 1},
      });
      final current = PortableBackup({
        'user': {
          'likedSongs': [
            {'ytid': 'a', 'title': 'Old'},
          ],
        },
        'settings': {},
      });
      final choosing = previewBackup(context, backup, current);
      await tester.pumpAndSettle();
      expectSync(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        false,
      );
      expectSync(
        find.text('Nuovi: 1 - Gi\u00e0 presenti: 0 - Conflitti: 1'),
        findsOneWidget,
      );
      await tester.tap(find.text('Annulla'));
      await tester.pumpAndSettle();
      expectSync(await choosing, null);
      expectSync(current.sections['user']!['likedSongs'][0]['title'], 'Old');
    },
  );
  testWidgets(
    'preview fits compact screens and confirms explicit replacement',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final context = await mount(tester);
      final backup = PortableBackup({
        'user': {'likedSongs': []},
        'settings': {'themeIndex': 1},
      });
      final choosing = previewBackup(context, backup, backup);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byType(Switch));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expectSync(tester.takeException(), null);
      await tester.tap(find.text('Conferma'));
      await tester.pumpAndSettle();
      final result = await choosing;
      expectSync(result!.replace, true);
      expectSync(result.fields, {'user/likedSongs', 'settings/themeIndex'});
    },
  );
}
