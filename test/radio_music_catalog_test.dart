import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:musify/services/radio_music_catalog.dart';
import 'package:musify/services/song_radio_service.dart';
import 'package:musify/services/youtube_radio_catalog.dart';

import 'song_radio_service_test.dart' show track;

Map<String, dynamic> row(
  String id, {
  String title = "Nel Cosi' Blu (Live 2008)",
  String artist = 'Zucchero',
  String type = 'MUSIC_VIDEO_TYPE_ATV',
  bool linkedArtist = true,
  bool album = true,
  String length = '4:44',
}) => {
  'videoId': id,
  'title': {
    'runs': [
      {'text': title},
    ],
  },
  'navigationEndpoint': {
    'watchEndpoint': {
      'videoId': id,
      'watchEndpointMusicSupportedConfigs': {
        'watchEndpointMusicConfig': {'musicVideoType': type},
      },
    },
  },
  'longBylineText': {
    'runs': [
      {
        'text': artist,
        if (linkedArtist)
          'navigationEndpoint': {
            'browseEndpoint': {
              'browseId': 'UCartist',
              'browseEndpointContextSupportedConfigs': {
                'browseEndpointContextMusicConfig': {
                  'pageType': 'MUSIC_PAGE_TYPE_ARTIST',
                },
              },
            },
          },
      },
      if (album)
        {
          'text': 'Live In Italy',
          'navigationEndpoint': {
            'browseEndpoint': {
              'browseId': 'MPREb_album',
              'browseEndpointContextSupportedConfigs': {
                'browseEndpointContextMusicConfig': {
                  'pageType': 'MUSIC_PAGE_TYPE_ALBUM',
                },
              },
            },
          },
        },
    ],
  },
  'lengthText': {'simpleText': length},
  'thumbnail': {
    'thumbnails': [
      {'url': 'https://cover.test/$id.jpg', 'width': 512},
    ],
  },
};

Map<String, dynamic> response(List<Map> rows) => {
  'contents': {
    'musicQueueRenderer': {
      'content': {
        'playlistPanelRenderer': {
          'contents': [
            for (final r in rows) {'playlistPanelVideoRenderer': r},
          ],
        },
      },
    },
  },
};

void main() {
  test(
    'Zucchero finite live remains playable with canonical musical credits',
    () {
      final songs = RadioMusicCatalog.parse(response([row('RrOp30wHoOI')]));
      expect(songs, hasLength(1));
      expect(songs.single['artist'], 'Zucchero');
      expect(songs.single['title'], "Nel Cosi' Blu (Live 2008)");
      expect(songs.single['duration'], 284);
      expect(songs.single['albumId'], 'MPREb_album');
      expect(songs.single['radioMusicVerified'], isTrue);
    },
  );
  test(
    'politics/cinema interviews are excluded before admission and L2',
    () async {
      final mixed = response([
        row('RrOp30wHoOI'),
        row(
          'abcdefghijk',
          title: 'Intervista sulla politica',
          type: 'MUSIC_VIDEO_TYPE_UGC',
          linkedArtist: false,
          album: false,
        ),
        row(
          'ABCDEFGHIJK',
          title: 'Cinema: incontro con il regista',
          type: 'MUSIC_VIDEO_TYPE_UGC',
          album: false,
        ),
        row('0123456789_', type: 'MUSIC_VIDEO_TYPE_PODCAST_EPISODE'),
      ]);
      final calls = <String>[];
      final catalog = YouTubeRadioCatalog(
        musicRadio: RadioMusicCatalog(
          lookup: (id) async {
            calls.add(id);
            return id == track(0)['ytid']
                ? mixed
                : response([
                    row('iEeYsdvqJyA', title: 'Indaco', artist: 'Other artist'),
                  ]);
          },
        ),
        albumIdFor: (_) async => null,
        artistsFor: (_) async => [],
      );
      final session = await SongRadioService(catalog)
          .generate(track(0), RadioRequest());
      expect(session, isNotNull);
      expect(calls, ['radio000000', 'RrOp30wHoOI']);
      expect(
        session!.songs.map((s) => s['ytid']),
        isNot(contains('abcdefghijk')),
      );
      expect(
        session.songs.map((s) => s['ytid']),
        isNot(contains('ABCDEFGHIJK')),
      );
    },
  );
  test(
    'music titles mentioning politics, cinema or interview are not blacklisted',
    () {
      final songs = RadioMusicCatalog.parse(
        response([
          row('abcdefghijk', title: 'Politik', artist: 'Coldplay'),
          row(
            'ABCDEFGHIJK',
            title: 'Cinema Paradiso',
            artist: 'Ennio Morricone',
          ),
          row('0123456789_', title: 'The Interview', artist: 'Band'),
        ]),
      );
      expect(songs, hasLength(3));
    },
  );
  test('unknown, missing and podcast video kinds rejected even with music-like text', () {
    for (final kind in [
      '',
      'UNKNOWN',
      'MUSIC_VIDEO_TYPE_PODCAST_EPISODE',
      'MUSIC_VIDEO_TYPE_PRIVATELY_OWNED_TRACK',
    ]) {
      expect(
        RadioMusicCatalog.parse(response([row('abcdefghijk', type: kind)])),
        isEmpty,
      );
    }
  });
  test(
    'ATV/OMV require canonical artist; UGC also requires canonical album',
    () {
      expect(
        RadioMusicCatalog.parse(
          response([
            row('abcdefghijk', type: 'MUSIC_VIDEO_TYPE_OMV', album: false),
          ]),
        ),
        hasLength(1),
      );
      expect(
        RadioMusicCatalog.parse(
          response([row('abcdefghijk', type: 'MUSIC_VIDEO_TYPE_UGC')]),
        ),
        hasLength(1),
      );
      expect(
        RadioMusicCatalog.parse(
          response([
            row('abcdefghijk', type: 'MUSIC_VIDEO_TYPE_UGC', album: false),
          ]),
        ),
        isEmpty,
      );
      expect(
        RadioMusicCatalog.parse(
          response([row('abcdefghijk', linkedArtist: false)]),
        ),
        isEmpty,
      );
    },
  );
  test('advertising, nested unrelated rows, duplicates and mismatched video IDs ignored', () {
    final valid = row('abcdefghijk');
    final ad = row('ABCDEFGHIJK');
    final data = response([
      valid,
      valid,
      {...row('0123456789_'), 'videoId': 'RrOp30wHoOI'},
    ]);
    final list =
        data['contents']['musicQueueRenderer']['content']['playlistPanelRenderer']['contents']
            as List;
    list.add({
      'adSlotRenderer': {'playlistPanelVideoRenderer': ad},
    });
    data['overlay'] = {'playlistPanelVideoRenderer': ad};
    expect(RadioMusicCatalog.parse(data).map((s) => s['ytid']), [
      'abcdefghijk',
    ]);
  });
  test(
    'duration limits and continuous live excluded; recorded long live accepted',
    () {
      expect(
        RadioMusicCatalog.parse(
          response([row('abcdefghijk', length: '14:30')]),
        ),
        hasLength(1),
      );
      for (final length in ['LIVE', '0:20', '1:30:00', 'n/a']) {
        expect(
          RadioMusicCatalog.parse(
            response([row('abcdefghijk', length: length)]),
          ),
          isEmpty,
        );
      }
      expect(
        RadioMusicCatalog.parse(
          response([
            {...row('abcdefghijk'), 'isLive': true},
          ]),
        ),
        isEmpty,
      );
    },
  );
  test('catalog error/timeout/cancel never falls back to general video recommendations', () async {
    var calls = 0;
    final catalog = RadioMusicCatalog(
      lookup: (_) async {
        calls++;
        throw StateError('503');
      },
    );
    expect(await catalog.related(track(0), RadioRequest()), isEmpty);
    expect(
      await catalog.related({'ytid': 'local:42'}, RadioRequest()),
      isEmpty,
    );
    expect(calls, 1);
    final pending = Completer<Map<String, dynamic>>();
    final request = RadioRequest();
    final future = RadioMusicCatalog(lookup: (_) => pending.future)
        .related(track(0), request);
    request.cancel();
    expect(await future, isEmpty);
    pending.complete(response([row('abcdefghijk')]));
  });
  test('malformed/empty replies produce no inferred music and no title-based guesses', () {
    for (final data in [
      <String, dynamic>{},
      {'contents': null},
      {
        'contents': {
          'playlistPanelRenderer': {'contents': 'bad'},
        },
      },
    ]) {
      expect(RadioMusicCatalog.parse(data), isEmpty);
    }
    expect(
      validRadioCandidate({...track(1), 'radioMusicVerified': false}),
      isFalse,
    );
  });
}
