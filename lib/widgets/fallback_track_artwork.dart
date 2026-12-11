import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/services/mobile_artwork_cache.dart';
import 'package:musify/utilities/track_artwork_candidates.dart';

/// Bounded decode and a finite URL chain, including the existing thumbnail.
class FallbackTrackArtwork extends StatefulWidget {
  const FallbackTrackArtwork({
    required this.metadata,
    required this.fallback,
    this.selected,
    this.useMobileCache = false,
    this.side = 960,
    this.width,
    this.height,
    this.alignment = Alignment.center,
    super.key,
  });
  final MediaItem metadata;
  final Widget fallback;
  final Uri? selected;
  final bool useMobileCache;
  final int side;
  final double? width, height;
  final Alignment alignment;

  @override
  State<FallbackTrackArtwork> createState() => _FallbackTrackArtworkState();
}

class _FallbackTrackArtworkState extends State<FallbackTrackArtwork> {
  final _failed = <Uri>{};
  @override
  void didUpdateWidget(FallbackTrackArtwork oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.metadata.id != widget.metadata.id ||
        oldWidget.metadata.artUri != widget.metadata.artUri ||
        oldWidget.selected != widget.selected)
      _failed.clear();
  }

  @override
  Widget build(BuildContext context) {
    final candidates = trackArtworkCandidates(
      widget.metadata,
      selected: widget.selected,
    ).where((uri) => !_failed.contains(uri)).toList();
    Widget image(int index) {
      if (index >= candidates.length) return widget.fallback;
      final uri = candidates[index];
      final ImageProvider<Object> provider;
      if (uri.scheme == 'file') {
        provider = FileImage(File(uri.toFilePath()));
      } else {
        provider = CachedNetworkImageProvider(
          uri.toString(),
          cacheManager: widget.useMobileCache
              ? MobileArtworkCache.instance
              : null,
        );
      }
      return Image(
        key: ValueKey(uri),
        width: widget.width,
        height: widget.height,
        image: ResizeImage(
          provider,
          width: widget.side,
          height: widget.side,
          policy: ResizeImagePolicy.fit,
        ),
        fit: BoxFit.cover,
        alignment: widget.alignment,
        frameBuilder: (_, child, frame, synchronous) =>
            synchronous || frame != null ? child : widget.fallback,
        errorBuilder: (_, __, ___) {
          _failed.add(uri);
          return image(index + 1);
        },
      );
    }

    return image(0);
  }
}
