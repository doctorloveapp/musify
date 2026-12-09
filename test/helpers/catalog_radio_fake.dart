import 'dart:async';

import 'package:musify/services/catalog_radio_service.dart';
import 'package:musify/services/song_radio_service.dart';

const artistA = 'UCaaaaaaaaaaaaaaaaaaaaaa';
const artistB = 'UCbbbbbbbbbbbbbbbbbbbbbb';
Map<String, dynamic> catalogSong(
  int i, {
  String artist = 'Artist A',
  String artistId = artistA,
  String? title,
}) => {
  'ytid': 'r${i.toString().padLeft(10, '0')}',
  'title': title ?? 'Song $i',
  'artist': artist,
  'artistId': artistId,
  'duration': 200,
  'isLive': false,
  'radioMusicVerified': true,
};
Map<String, dynamic> catalogArtist() => {
  'ytid': artistA,
  'title': 'Artist A',
  'isVerifiedArtist': true,
  'topSongs': [
    for (var i = 0; i < 10; i++) {'song': catalogSong(i)},
  ],
  'relatedArtists': [
    {'ytid': artistB, 'title': 'Artist B', 'isVerifiedArtist': true},
  ],
};

class FakeCatalogRadio implements CatalogRadioProvider {
  Map? artist = catalogArtist();
  int artistLookups = 0, genreLookups = 0;
  bool fail = false;
  final pending = <RadioGenre, Completer<List<GenreTrack>>>{};
  final pools = <RadioGenre, List<GenreTrack>>{
    for (final genre in RadioGenre.values)
      genre: [
        for (var i = 0; i < 90; i++)
          GenreTrack(
            catalogSong(
              100 + genre.index * 100 + i,
              artist: 'Band ${i % 4}',
              artistId: 'UC${(i % 4).toString().padLeft(22, 'c')}',
              title: '${genre.name} song $i',
            ),
            editorialRadioSources.firstWhere((s) => s.genre == genre),
          ),
      ],
  };
  @override
  Future<Map?> artistForSong(Map song, RadioRequest request) async {
    artistLookups++;
    return artist;
  }

  @override
  Future<Map?> artistProfile(String id, RadioRequest request) async =>
      id == artistB
      ? {
          'ytid': artistB,
          'title': 'Artist B',
          'isVerifiedArtist': true,
          'topSongs': [
            for (var i = 20; i < 28; i++)
              {'song': catalogSong(i, artist: 'Artist B', artistId: artistB)},
          ],
        }
      : artist;
  @override
  Future<List<Map>> related(Map song, RadioRequest request) async => [
    for (var i = 30; i < 60; i++)
      catalogSong(i, artist: 'Band ${i % 5}', artistId: artistB),
  ];
  @override
  Future<List<GenreSource>> genreSources(RadioRequest request) async =>
      editorialRadioSources;
  @override
  Future<List<GenreTrack>> genreTracks(
    RadioGenre genre,
    RadioRequest request,
  ) async {
    genreLookups++;
    if (fail) throw StateError('catalog unavailable');
    if (pending[genre] case final wait?)
      return await request.run(() => wait.future) ?? [];
    return pools[genre] ?? [];
  }
}
