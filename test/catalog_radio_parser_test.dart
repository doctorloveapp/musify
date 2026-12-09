import 'package:flutter_test/flutter_test.dart';
import 'package:musify/services/catalog_radio_service.dart';
import 'package:musify/services/song_radio_service.dart';
import 'package:musify/services/youtube_catalog_radio.dart';

Map trackRow(String id, String playlist) => {
  'musicResponsiveListItemRenderer': {
    'playlistItemData': {'videoId': id},
    'flexColumns': [
      {
        'musicResponsiveListItemFlexColumnRenderer': {
          'text': {
            'runs': [
              {
                'text': 'Track $id',
                'navigationEndpoint': {
                  'watchEndpoint': {
                    'videoId': id,
                    'playlistId': playlist,
                    'watchEndpointMusicSupportedConfigs': {
                      'watchEndpointMusicConfig': {
                        'musicVideoType': 'MUSIC_VIDEO_TYPE_ATV',
                      },
                    },
                  },
                },
              },
            ],
          },
        },
      },
      {
        'musicResponsiveListItemFlexColumnRenderer': {
          'text': {
            'runs': [
              {
                'text': 'Shared artist',
                'navigationEndpoint': {
                  'browseEndpoint': {
                    'browseId': 'UCaaaaaaaaaaaaaaaaaaaaaa',
                    'browseEndpointContextSupportedConfigs': {
                      'browseEndpointContextMusicConfig': {
                        'pageType': 'MUSIC_PAGE_TYPE_ARTIST',
                      },
                    },
                  },
                },
              },
            ],
          },
        },
      },
    ],
    'fixedColumns': [
      {
        'musicResponsiveListItemFixedColumnRenderer': {
          'text': {
            'runs': [
              {'text': '3:20'},
            ],
          },
        },
      },
    ],
  },
};
void main() {
  test('editorial parser rejects rows from another playlist and unknown content type', () {
    final rows = [
      trackRow('abcdefghijk', 'RIGHT'),
      trackRow('lmnopqrstuv', 'OTHER'),
    ];
    expect(
      parseEditorialTracks({
        'contents': rows,
      }, playlistId: 'RIGHT').map((s) => s['ytid']),
      ['abcdefghijk'],
    );
    final source = editorialRadioSources.first;
    expect(
      validEditorialPlaylist({
        'header': {
          'musicResponsiveHeaderRenderer': {
            'title': {
              'runs': [
                {'text': 'Mixed rock & pop'},
              ],
            },
          },
        },
      }, source),
      false,
    );
    expect(
      validEditorialPlaylist({
        'header': {
          'musicResponsiveHeaderRenderer': {
            'title': {
              'runs': [
                {'text': source.title},
              ],
            },
          },
        },
      }, source),
      true,
    );
  });
  test(
    'discovery and initial/refill use exact editorial IDs, not matching words',
    () async {
      final provider = YouTubeCatalogRadio(
        browse: (id, {params, continuation}) async {
          if (id == 'FEmusic_moods_and_genres')
            return {
              'contents': {
                'gridRenderer': {
                  'header': {
                    'gridHeaderRenderer': {
                      'title': {
                        'runs': [
                          {'text': 'Genres'},
                        ],
                      },
                    },
                  },
                  'items': [
                    for (final name in ['Rock', 'Jazz'])
                      {
                        'musicNavigationButtonRenderer': {
                          'buttonText': {
                            'runs': [
                              {'text': name},
                            ],
                          },
                          'clickCommand': {
                            'browseEndpoint': {
                              'browseId': 'FEmusic_moods_and_genres_category',
                              'params': name,
                            },
                          },
                        },
                      },
                  ],
                },
              },
            };
          if (id == 'FEmusic_moods_and_genres_category')
            return {
              'contents': [
                for (final s in editorialRadioSources.where(
                  (s) => s.category == params,
                ))
                  {
                    'musicTwoRowItemRenderer': {
                      'title': {
                        'runs': [
                          {'text': s.title},
                        ],
                      },
                      'navigationEndpoint': {
                        'browseEndpoint': {'browseId': s.id},
                      },
                    },
                  },
                {
                  'musicTwoRowItemRenderer': {
                    'title': {
                      'runs': [
                        {'text': 'Rock Hits'},
                      ],
                    },
                    'navigationEndpoint': {
                      'browseEndpoint': {'browseId': 'VLPLuserMixed'},
                    },
                  },
                },
              ],
            };
          final source = editorialRadioSources.firstWhere((s) => s.id == id);
          return {
            'header': {
              'musicResponsiveHeaderRenderer': {
                'title': {
                  'runs': [
                    {'text': source.title},
                  ],
                },
              },
            },
            'contents': [
              for (var i = 0; i < 60; i++)
                trackRow(
                  'g${source.genre.index}${i.toString().padLeft(9, '0')}',
                  id.substring(2),
                ),
            ],
          };
        },
      );
      final request = RadioRequest();
      expect(await provider.genreSources(request), editorialRadioSources);
      final all = await provider.genreTracks(RadioGenre.hardRock, request);
      final initial = selectGenreBatch(RadioGenre.hardRock, all);
      expect(initial, hasLength(50));
      final session = GenreRadioSession(
        genre: RadioGenre.hardRock,
        provider: provider,
        initial: initial,
      );
      final refill = await session.refill();
      expect(refill, hasLength(10));
      expect(
        [...initial, ...refill].every(
          (s) => '${s['ytid']}'.startsWith('g${RadioGenre.hardRock.index}'),
        ),
        true,
      );
      session.cancel();
      request.cancel();
    },
  );
}
