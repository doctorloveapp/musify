import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/services/player_artwork_resolver.dart';

/// Shares a player's selected cover without resolving covers while scrolling.
class CachedSongArtwork extends StatefulWidget {
  const CachedSongArtwork({
    required this.metadata,
    required this.builder,
    this.resolver,
    super.key,
  });
  final MediaItem metadata;
  final Widget Function(BuildContext, Uri?) builder;
  final PlayerArtworkResolver? resolver;
  @override
  State<CachedSongArtwork> createState() => _CachedSongArtworkState();
}

class _CachedSongArtworkState extends State<CachedSongArtwork> {
  StreamSubscription<PlayerArtworkSelection>? _subscription;
  Uri? _url;
  int _generation = 0;
  int _revision = 0;
  PlayerArtworkResolver get _resolver =>
      widget.resolver ?? PlayerArtworkResolver.instance;
  @override
  void initState() {
    super.initState();
    _bind();
  }

  @override
  void didUpdateWidget(CachedSongArtwork oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (PlayerArtworkResolver.keyFor(oldWidget.metadata) !=
            PlayerArtworkResolver.keyFor(widget.metadata) ||
        oldWidget.metadata.artUri != widget.metadata.artUri ||
        oldWidget.resolver != widget.resolver)
      _bind();
  }

  void _bind() {
    unawaited(_subscription?.cancel());
    final generation = ++_generation;
    final revision = _revision;
    _url = null;
    _subscription = _resolver.updates.listen((event) {
      if (mounted &&
          generation == _generation &&
          event.identity == PlayerArtworkResolver.identity(widget.metadata) &&
          !PlayerArtworkResolver.protectedArtwork(widget.metadata))
        setState(() {
          _revision++;
          _url = event.url;
        });
    });
    unawaited(
      _resolver.cachedArtwork(widget.metadata).then((url) {
        if (mounted &&
            generation == _generation &&
            revision == _revision &&
            url != null &&
            url != _url)
          setState(() => _url = url);
      }),
    );
  }

  @override
  void dispose() {
    _generation++;
    unawaited(_subscription?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _url);
}
