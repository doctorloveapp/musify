import 'package:musify/services/artist_service.dart';
import 'package:musify/services/proxy_manager.dart';
import 'package:musify/services/song_album_service.dart';
import 'package:musify/services/song_radio_service.dart';
import 'package:musify/utilities/formatter.dart';
import 'package:musify/utilities/song_source.dart';
import 'package:youtube_music_explode_dart/youtube_music_explode_dart.dart';

/// Uses the fork's existing clients and source resolvers. No playback manifests,
/// new client headers, credentials, proxy fallback or persistent radio data.
class YouTubeRadioCatalog implements RadioCatalog {
  YouTubeRadioCatalog({
    Future<String?> Function(Map)? albumIdFor,
    Future<Map<String, dynamic>?> Function(String)? albumFor,
    Future<List<MusicArtist>> Function(String)? artistsFor,
    Future<MusicArtistProfile> Function(String)? profileFor,
  }) : _albumIdFor = albumIdFor ?? SongAlbumService.instance.resolve,
       _albumFor = albumFor ?? getArtistAlbum,
       _artistsFor = artistsFor ?? ytMusicClient.music.searchArtists,
       _profileFor = profileFor ?? ytMusicClient.music.getArtistProfile;
  final Future<String?> Function(Map) _albumIdFor;
  final Future<Map<String, dynamic>?> Function(String) _albumFor;
  final Future<List<MusicArtist>> Function(String) _artistsFor;
  final Future<MusicArtistProfile> Function(String) _profileFor;
  @override
  Future<List<Map>> related(Map song, RadioRequest request) async {
    if (!canStartSongRadio(song)) return [];
    final video = await request.run(
      () => ytClient.videos.get(songIdentity(song)),
    );
    if (video == null) return [];
    final related = await request.run(
      () => ytClient.videos.getRelatedVideos(video),
    );
    return [
      for (final (index, item) in (related ?? const []).take(65).indexed)
        returnSongLayout(index, item),
    ];
  }

  @override
  Future<List<RadioArtistTrack>> discography(
    Map seed,
    RadioRequest request,
  ) async {
    final name = seed['artist']?.toString().trim() ?? '';
    if (name.isEmpty || !canStartSongRadio(seed)) return [];
    // Resolve the release while independently finding the canonical musician;
    // uploader/label channel IDs must not select somebody else's discography.
    final sameAlbum = request.run(() async {
      final id = await request.run(() => _albumIdFor(seed));
      if (id == null) return null;
      return await request.run(() => _albumFor(id));
    });
    final artists = await request.run(() => _artistsFor(name));
    final matches = (artists ?? const <MusicArtist>[]).where(
      (artist) =>
          radioArtistKey({'artist': artist.name}) == radioArtistKey(seed),
    );
    final profile = matches.isEmpty
        ? null
        : await request.run(() => _profileFor(matches.first.id));
    final same = await sameAlbum;
    final result = <RadioArtistTrack>[];
    void addAlbum(Map? album, RadioAlbumRole role) {
      if (album == null) return;
      // Only a release credited to the seed artist is eligible for anchor slots.
      if (radioArtistKey({'artist': album['artist']}) != radioArtistKey(seed))
        return;
      for (final track
          in (album['list'] as List? ?? const []).whereType<Map>()) {
        result.add(
          RadioArtistTrack({
            ...track,
            'artist': name,
            'albumId': album['ytid'],
            'album': album['title'],
          }, role),
        );
      }
    }

    addAlbum(same, RadioAlbumRole.same);
    if (profile == null || !request.active) return result;
    int? year(Object? value) => int.tryParse('$value');
    final sameYear = year(same?['year']);
    final releases =
        profile.releases
            .where(
              (r) =>
                  r.type != MusicReleaseType.single &&
                  r.type != MusicReleaseType.ep &&
                  year(r.year) != null,
            )
            .toList()
          ..sort((a, b) => year(b.year)!.compareTo(year(a.year)!));
    MusicAlbum? past;
    if (sameYear != null) {
      for (final release in releases) {
        if (release.id != same?['ytid'] && year(release.year)! < sameYear) {
          past = release;
          break;
        }
      }
    }
    final latest = releases.isEmpty ? null : releases.first;
    final roles = <(String, RadioAlbumRole)>[
      if (past != null) (past.id, RadioAlbumRole.past),
      if (latest != null && latest.id != same?['ytid'] && latest.id != past?.id)
        (latest.id, RadioAlbumRole.latest),
    ];
    final albums = await Future.wait([
      for (final (id, _) in roles) request.run(() => _albumFor(id)),
    ]);
    for (var i = 0; i < roles.length; i++) {
      addAlbum(albums[i], roles[i].$2);
    }
    return result;
  }
}
