import '../videos/video_id.dart';
import 'youtube_explode_exception.dart';

/// Exception thrown when the requested video is unplayable.
class VideoUnplayableException extends YoutubeExplodeException {
  /// The structured player status, when supplied by the catalog.
  final String? playabilityStatus;

  /// Initializes an instance of [VideoUnplayableException]
  VideoUnplayableException(super.message, {this.playabilityStatus});

  /// Initializes an instance of [VideoUnplayableException] with a [VideoId]
  VideoUnplayableException.unplayable(VideoId videoId,
      {String reason = '', this.playabilityStatus})
      : super("Video '$videoId' is unplayable.\n"
            'Streams are not available for this video.\n'
            'In most cases, this error indicates that there are \n'
            'some restrictions in place that prevent watching this video.\n'
            'Reason: $reason');

  /// Initializes an instance of [VideoUnplayableException] with a [VideoId]
  VideoUnplayableException.liveStream(VideoId videoId)
      : playabilityStatus = null,
        super("Video '$videoId' is an ongoing live stream.\n"
            'Streams are not available for this video.\n'
            'Please wait until the live stream finishes and try again.');

  /// Initializes an instance of [VideoUnplayableException] with a [VideoId]
  VideoUnplayableException.notLiveStream(VideoId videoId)
      : playabilityStatus = null,
        super("Video '$videoId' is not an ongoing live stream.\n"
            'Live stream manifest is not available for this video');
}
