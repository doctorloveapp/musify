import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/services/common_services.dart';
import 'package:musify/services/playlists_manager.dart';
import 'package:musify/services/settings_manager.dart';
import 'package:youtube_explode_dart/src/reverse_engineering/pages/search_page.dart';
import 'package:youtube_explode_dart/src/search/search_result.dart';

import 'release_1178_widget_test.dart' show shell;

void main() {
  test('search retains results with valid and malformed view count runs', () {
    Map<String, dynamic> video(String id, List<Object?> runs) => {
      'videoRenderer': {
        'videoId': id,
        'title': {
          'runs': [
            {'text': id},
          ],
        },
        'ownerText': {
          'runs': [
            {
              'text': 'Artist',
              'navigationEndpoint': {
                'browseEndpoint': {'browseId': 'UC0000000000000000000000'},
              },
            },
          ],
        },
        'viewCountText': {'runs': runs},
      },
    };
    final initialData = jsonEncode({
      'contents': {
        'twoColumnSearchResultsRenderer': {
          'primaryContents': {
            'sectionListRenderer': {
              'contents': [
                {
                  'itemSectionRenderer': {
                    'contents': [
                      video('abcdefghijk', [
                        false,
                        {'text': 42},
                      ]),
                      video('bcdefghijkl', [
                        {'text': '1,234'},
                        {'text': ' watching'},
                      ]),
                    ],
                  },
                },
              ],
            },
          },
        },
      },
    });
    final results = SearchPage.parse(
      '<script id="yt-initial-data">$initialData</script>',
      'test',
    ).searchContent.whereType<SearchVideo>().toList();
    expect(results.map((video) => video.viewCount), [0, 1234]);
    expect(results.map((video) => video.isLive), [false, true]);
  });

  group('local library', () {
    late Directory directory;
    setUpAll(() async {
      directory = await Directory.systemTemp.createTemp('musify_upstream_');
      Hive.init(directory.path);
      for (final box in ['settings', 'user', 'userNoBackup', 'cache']) {
        await Hive.openBox<dynamic>(box);
      }
    });
    tearDownAll(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });

    test('SponsorBlock uses no network while off or offline', () async {
      sponsorBlockSupport.value = false;
      offlineMode.value = false;
      useProxy.value = false;
      userOfflineSongs.value = [
        {'ytid': 'abcdefghijk'},
      ];
      var requests = 0;
      await http.runWithClient(
        () async {
          await cacheSponsorBlockSegments('abcdefghijk');
          sponsorBlockSupport.value = true;
          offlineMode.value = true;
          await cacheSponsorBlockSegments('abcdefghijk');
          expect(requests, 0);
          expect(userOfflineSongs.value.single['sponsorSegments'], isNull);
          offlineMode.value = false;
          await cacheSponsorBlockSegments('abcdefghijk');
          await cacheSponsorBlockSegments('abcdefghijk');
          expect(requests, 1);
          expect(userOfflineSongs.value.single['sponsorSegments'], isEmpty);
        },
        () => MockClient((_) async {
          requests++;
          return http.Response('', 404);
        }),
      );
    });

    testWidgets(
      'moving a playlist uses its stored songs, even from a stale menu',
      (tester) async {
        late BuildContext context;
        await tester.pumpWidget(
          shell(
            Builder(
              builder: (value) {
                context = value;
                return const SizedBox();
              },
            ),
          ),
        );
        final stale = <String, dynamic>{
          'ytid': 'playlist',
          'source': 'user-created',
          'list': [
            {'ytid': 'abcdefghijk'},
          ],
        };
        final updated = {
          ...stale,
          'list': [
            ...stale['list'] as List,
            {'ytid': 'local:new'},
          ],
        };
        await tester.runAsync(() async {
          userCustomPlaylists.value = [updated];
          userPlaylistFolders.value = [
            {'id': 'target', 'playlists': <Map>[]},
          ];
          movePlaylistToFolder(stale, 'target', context);
          expect(getCustomPlaylistById('playlist')?['list'], updated['list']);
          movePlaylistToFolder(stale, null, context);
          expect(userCustomPlaylists.value.single['list'], updated['list']);
          await Hive.box('user').flush();
          final saved = Hive.box('user').get('customPlaylists') as List;
          expect(saved.single['list'], updated['list']);
        });
      },
    );
  });
}
