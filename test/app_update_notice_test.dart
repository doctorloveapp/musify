import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/services/io_service.dart';
import 'package:musify/services/settings_manager.dart';
import 'package:musify/services/update_manager.dart';
import 'package:musify/widgets/app_update_notice.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  http.Response release({
    String url = 'https://github.com/doctorloveapp/musify/releases/tag/12.0.0',
    String version = 'v12.0.0',
  }) => http.Response(jsonEncode({'tag_name': version, 'html_url': url}), 200);
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('musify_update_');
    applicationDirPath = root.path;
    Hive.init(root.path);
    await Hive.openBox<dynamic>('settings');
  });
  setUp(() async {
    await clearAppUpdateAvailability();
    shouldWeCheckUpdates.value = true;
    offlineMode.value = false;
  });
  tearDownAll(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });

  test(
    'automatic checks OFF/null and offline perform zero network requests',
    () async {
      var calls = 0;
      final client = MockClient((_) async {
        calls++;
        return release();
      });
      for (final enabled in [false, null]) {
        shouldWeCheckUpdates.value = enabled;
        await checkAppUpdates(client: client);
      }
      shouldWeCheckUpdates.value = true;
      offlineMode.value = true;
      await checkAppUpdates(client: client);
      expect(calls, 0);
      client.close();
    },
  );

  test(
    'one pending request, own repository, restored result survives restart',
    () async {
      final response = Completer<http.Response>();
      var calls = 0;
      final client = MockClient((request) {
        calls++;
        expect(request.url.toString(), releasesUrl);
        return response.future;
      });
      final first = checkAppUpdates(client: client);
      final second = checkAppUpdates(client: client);
      response.complete(release());
      expect((await first)?.version, '12.0.0');
      expect((await second)?.version, '12.0.0');
      expect(calls, 1);
      availableAppUpdate.value = null;
      await restoreCachedAppUpdateState();
      expect(availableAppUpdate.value?.version, '12.0.0');
      client.close();
    },
  );

  test(
    'disabling during HTTP prevents publication and persisted availability',
    () async {
      final response = Completer<http.Response>();
      final client = MockClient((_) => response.future);
      final pending = checkAppUpdates(client: client);
      shouldWeCheckUpdates.value = false;
      response.complete(release());
      expect(await pending, isNull);
      expect(availableAppUpdate.value, isNull);
      expect(Hive.box('settings').get('availableUpdateVersion'), isNull);
      client.close();
    },
  );

  test('external release links cannot redirect away from fork, including cached links', () async {
    final client = MockClient(
      (_) async =>
          release(url: 'https://github.com/gokadzev/Musify/releases/latest'),
    );
    expect((await checkAppUpdates(client: client))?.pageUrl, releasePageUrl);
    await Hive.box('settings')
        .put('availableUpdateUrl', 'https://example.com/');
    await restoreCachedAppUpdateState();
    expect(availableAppUpdate.value?.pageUrl, releasePageUrl);
    client.close();
  });

  test('current or older release clears stale availability', () async {
    final client = MockClient((_) async => release(version: 'v11.7.3'));
    availableAppUpdate.value = const AppUpdateInfo(
      version: '12.0.0',
      pageUrl: releasePageUrl,
    );
    expect(await checkAppUpdates(client: client), isNull);
    expect(availableAppUpdate.value, isNull);
    client.close();
  });

  Widget shell(UpdateNoticeSession session, {void Function()? onShown}) =>
      MaterialApp(
        home: AppUpdateNotice(
          updates: availableAppUpdate,
          enabled: shouldWeCheckUpdates,
          session: session,
          onAvailable: (context, update) {
            onShown?.call();
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(SnackBar(content: Text('Update ${update.version}')));
          },
          child: const Scaffold(body: Text('Home ready')),
        ),
      );

  testWidgets(
    'late HTTP response schedules a frame and shows on first opening',
    (tester) async {
      final session = UpdateNoticeSession();
      await tester.pumpWidget(shell(session));
      await tester.pumpAndSettle();
      expect(tester.binding.hasScheduledFrame, isFalse);
      await tester.runAsync(() async {
        final response = Completer<http.Response>();
        final client = MockClient((_) => response.future);
        final pending = checkAppUpdates(client: client);
        await Future<void>.delayed(const Duration(milliseconds: 40));
        response.complete(release());
        await pending;
        client.close();
      });
      // Reproduces an otherwise idle UI: notification must request its own frame.
      expect(tester.binding.hasScheduledFrame, isTrue);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Update 12.0.0'), findsOneWidget);
      expect(session.shown, isTrue);
      expect(find.byType(Dialog), findsNothing);
    },
  );

  testWidgets(
    'cached startup result shows once; shell remount cannot duplicate',
    (tester) async {
      final session = UpdateNoticeSession();
      var shown = 0;
      availableAppUpdate.value = const AppUpdateInfo(
        version: '12.0.0',
        pageUrl: releasePageUrl,
      );
      await tester.pumpWidget(shell(session, onShown: () => shown++));
      await tester.pump();
      availableAppUpdate.value = const AppUpdateInfo(
        version: '12.0.0',
        pageUrl: releasePageUrl,
      );
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(shell(session, onShown: () => shown++));
      await tester.pump();
      expect(shown, 1);
    },
  );

  testWidgets(
    'disabled or background notice remains pending until enabled/resumed',
    (tester) async {
      final session = UpdateNoticeSession();
      shouldWeCheckUpdates.value = false;
      availableAppUpdate.value = const AppUpdateInfo(
        version: '12.0.0',
        pageUrl: releasePageUrl,
      );
      await tester.pumpWidget(shell(session));
      expect(session.shown, isFalse);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      shouldWeCheckUpdates.value = true;
      await tester.pump();
      expect(session.shown, isFalse);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Update 12.0.0'), findsOneWidget);
    },
  );

  testWidgets(
    'disabled between scheduling and rendering does not consume session',
    (tester) async {
      final session = UpdateNoticeSession();
      await tester.pumpWidget(shell(session));
      availableAppUpdate.value = const AppUpdateInfo(
        version: '12.0.0',
        pageUrl: releasePageUrl,
      );
      shouldWeCheckUpdates.value = false;
      await tester.pump();
      expect(session.shown, isFalse);
      expect(find.text('Update 12.0.0'), findsNothing);
      shouldWeCheckUpdates.value = true;
      await tester.pump();
      expect(session.shown, isTrue);
    },
  );
}
