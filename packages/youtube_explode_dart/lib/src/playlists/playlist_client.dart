import '../channels/channel_id.dart';
import '../common/common.dart';
import '../extensions/helpers_extension.dart';
import '../reverse_engineering/pages/playlist_page.dart';
import '../reverse_engineering/youtube_http_client.dart';
import '../videos/video.dart';
import '../videos/video_id.dart';
import 'playlist.dart';
import 'playlist_id.dart';

/// Queries related to YouTube playlists.
class PlaylistClient {
  final YoutubeHttpClient _httpClient;

  /// Initializes an instance of [PlaylistClient]
  PlaylistClient(this._httpClient);

  /// Gets the metadata associated with the specified playlist.
  Future<Playlist> get(dynamic id) async {
    id = PlaylistId.fromString(id);

    final response =
        await PlaylistPage.get(_httpClient, (id as PlaylistId).value);
    return Playlist(
      id,
      response.title ?? '',
      response.author ?? '',
      response.description ?? '',
      ThumbnailSet(response.videos.firstOrNull?.id ?? id.value),
      Engagement(response.viewCount ?? 0, null, null),
      response.videoCount,
    );
  }

  /// Enumerates videos included in the specified playlist.
  /// Cache writers reject broken pages. Membership checks additionally require
  /// complete track metadata and validate the reported size when available.
  Stream<Video> getVideos(
    dynamic id, {
    bool rejectPartial = false,
    bool requireComplete = false,
    bool Function()? isCurrent,
  }) async* {
    id = PlaylistId.fromString(id);
    final checkPages = rejectPartial || requireComplete;
    final encounteredVideoIds = <String>{};
    var prevLength = 0;
    PlaylistPage? page;
    try {
      page = await PlaylistPage.getViaMusicClient(_httpClient, id.value);
    } catch (_) {}
    // Uploads, mixes and similar playlists are not served by the music client.
    if (isCurrent?.call() == false) return;
    if (page == null || (page.videos.isEmpty && !page.hasContinuationMarker)) {
      final suspectMusicPage =
          page != null && page.hasItemList && !page.isKnownEmpty;
      page = await PlaylistPage.get(_httpClient, id.value);
      if (checkPages && suspectMusicPage && page.videos.isEmpty) {
        throw StateError('Cannot confirm empty music playlist');
      }
    }

    final expected = requireComplete || (checkPages && page.isKnownEmpty)
        ? page.videoCount
        : null;
    if (checkPages && page.isKnownEmpty && (expected ?? 0) > 0) {
      throw StateError('Empty playlist contradicts the reported size');
    }
    final tokens = <String>{};
    while (page != null) {
      if (isCurrent?.call() == false) return;
      if (checkPages &&
          (page.hasInvalidItems ||
              (page.videos.isEmpty && !page.isKnownEmpty))) {
        throw StateError('Missing or malformed playlist items');
      }
      for (final video in page.videos) {
        // Track every ID we've seen, even filtered ones, so the loop terminates.
        if (!encounteredVideoIds.add(video.id)) continue;
        if (video.channelId.isEmpty) {
          if (requireComplete) throw StateError('Incomplete playlist row');
          continue;
        }

        yield Video(
          VideoId(video.id),
          video.title,
          video.author,
          ChannelId(video.channelId),
          video.uploadDateRaw.toDateTime(),
          video.uploadDateRaw,
          null,
          video.description,
          video.duration,
          ThumbnailSet(video.id),
          null,
          Engagement(video.viewCount, null, null),
          false,
        );
      }

      // If this page added no new IDs we've reached the end.
      final token = page.continuationToken;
      if (checkPages &&
          page.hasContinuationMarker &&
          (token == null ||
              token.isEmpty ||
              !tokens.add(token) ||
              encounteredVideoIds.length == prevLength)) {
        throw StateError('Incomplete playlist continuation');
      }
      if (encounteredVideoIds.length == prevLength) break;
      prevLength = encounteredVideoIds.length;
      if (isCurrent?.call() == false) return;
      page = await page.nextPage(_httpClient);
      if (checkPages && token != null && token.isNotEmpty && page == null) {
        throw StateError('Incomplete playlist continuation');
      }
    }
    if (requireComplete &&
        (encounteredVideoIds.length < (expected ?? 0) ||
            (encounteredVideoIds.isEmpty && expected != 0))) {
      throw StateError('Unverified empty or incomplete playlist');
    }
  }
}
