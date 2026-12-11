import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/services/player_artwork_resolver.dart';

/// Shared mobile artwork; optional visible-row lookup never blocks a list.
class CachedSongArtwork extends StatefulWidget {
  const CachedSongArtwork({
    required this.metadata,
    required this.builder,
    this.resolver,
    this.resolveIfMissing = false,
    this.online = true,
    this.loadingBuilder,
    this.preloadOutsideViewport = false,
    super.key,
  });
  final MediaItem metadata;
  final Widget Function(BuildContext, Uri?) builder;
  final PlayerArtworkResolver? resolver;
  final bool resolveIfMissing, online;
  final WidgetBuilder? loadingBuilder;
  final bool preloadOutsideViewport;
  @override
  State<CachedSongArtwork> createState() => _CachedSongArtworkState();
}

class _CachedSongArtworkState extends State<CachedSongArtwork>
    with WidgetsBindingObserver {
  StreamSubscription<PlayerArtworkSelection>? _subscription;
  Uri? _url;
  PlayerArtworkRequest? _request;
  Timer? _deferred;
  final _scrollPositions = <ScrollPosition>[];
  int _attempt = 0;
  bool _loading = false;
  bool _visible = false;
  bool _foreground = true;
  int _generation = 0;
  int _revision = 0;
  bool _viewportCheckScheduled = false;
  PlayerArtworkResolver get _resolver =>
      widget.resolver ?? PlayerArtworkResolver.instance;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    for (final position in _scrollPositions) {
      position.isScrollingNotifier.removeListener(_scrollChanged);
      position.removeListener(_positionChanged);
    }
    _scrollPositions.clear();
    // Include outer scrollables too (artist/Home contain shrink-wrapped lists).
    context.visitAncestorElements((element) {
      if (element is StatefulElement && element.state is ScrollableState) {
        final position = (element.state as ScrollableState).position;
        if (!_scrollPositions.contains(position)) {
          _scrollPositions.add(position);
          position.isScrollingNotifier.addListener(_scrollChanged);
          position.addListener(_positionChanged);
        }
      }
      return true;
    });
    final visible = TickerMode.valuesOf(context).enabled;
    if (_visible != visible) {
      _visible = visible;
      _bind();
    }
    _scheduleViewportCheck();
  }

  void _positionChanged() {
    if (!_scrollPositions.any((position) => position.isScrollingNotifier.value))
      _scheduleViewportCheck();
  }

  void _scheduleViewportCheck() {
    if (!mounted ||
        !_loading ||
        !_visible ||
        !_foreground ||
        _viewportCheckScheduled)
      return;
    _viewportCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _viewportCheckScheduled = false;
      if (mounted && _loading) _startWhenIdle(_generation, _revision);
    });
    // A cached read/scroll jump can finish between frames; do not wait for an
    // unrelated player event to obtain correct post-layout row coordinates.
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _scrollChanged() {
    if (_scrollPositions.any(
      (position) => position.isScrollingNotifier.value,
    )) {
      _attempt++;
      _request?.cancel();
      _request = null;
      _deferred?.cancel();
    } else if (_loading) {
      _scheduleViewportCheck();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    if (_foreground != foreground) {
      _foreground = foreground;
      setState(_bind);
    }
  }

  @override
  void didUpdateWidget(CachedSongArtwork oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (PlayerArtworkResolver.keyFor(oldWidget.metadata) !=
            PlayerArtworkResolver.keyFor(widget.metadata) ||
        oldWidget.metadata.artUri != widget.metadata.artUri ||
        oldWidget.resolver != widget.resolver ||
        oldWidget.resolveIfMissing != widget.resolveIfMissing ||
        oldWidget.online != widget.online ||
        oldWidget.preloadOutsideViewport != widget.preloadOutsideViewport)
      _bind();
    _scheduleViewportCheck();
  }

  void _bind() {
    unawaited(_subscription?.cancel());
    _request?.cancel();
    _request = null;
    _deferred?.cancel();
    final generation = ++_generation;
    final revision = _revision;
    _url = _resolver.peekArtwork(widget.metadata);
    _loading =
        _url == null &&
        widget.resolveIfMissing &&
        widget.online &&
        !PlayerArtworkResolver.protectedArtwork(widget.metadata);
    _subscription = _resolver.updates.listen((event) {
      if (mounted &&
          generation == _generation &&
          event.identity == PlayerArtworkResolver.identity(widget.metadata) &&
          !PlayerArtworkResolver.protectedArtwork(widget.metadata))
        setState(() {
          _revision++;
          _url = event.url;
          _loading = false;
        });
    });
    unawaited(() async {
      final url = await _resolver.cachedArtwork(widget.metadata);
      if (!mounted || generation != _generation || revision != _revision)
        return;
      if (url != null || !_loading) {
        setState(() {
          _url = url;
          _loading = false;
        });
        return;
      }
      _scheduleViewportCheck();
    }());
  }

  void _startWhenIdle(int generation, int revision) {
    if (!mounted ||
        generation != _generation ||
        revision != _revision ||
        !_visible ||
        !_foreground)
      return;
    if (_request != null ||
        _scrollPositions.any((position) => position.isScrollingNotifier.value))
      return;
    final render = context.findRenderObject();
    final screen = MediaQuery.maybeSizeOf(context);
    if (!widget.preloadOutsideViewport &&
        render is RenderBox &&
        render.hasSize &&
        screen != null &&
        !Rect.fromLTRB(
          0,
          -160,
          screen.width,
          screen.height + 160,
        ).overlaps(render.localToGlobal(Offset.zero) & render.size))
      return;
    // Only the viewport and ~two nearby rows are eligible for lookahead.
    // Skip work for cache-extent rows during a fast fling. No image decoding
    // or provider traffic is started on the scrolling frame.
    if (Scrollable.recommendDeferredLoadingForContext(context) ||
        SchedulerBinding.instance.schedulerPhase ==
            SchedulerPhase.persistentCallbacks) {
      _deferred = Timer(
        const Duration(milliseconds: 100),
        () => _startWhenIdle(generation, revision),
      );
      return;
    }
    _request = _resolver.requestThumbnail(
      widget.metadata,
      online: widget.online,
    );
    final attempt = ++_attempt;
    unawaited(
      _request!.result.then((url) {
        if (mounted &&
            generation == _generation &&
            revision == _revision &&
            attempt == _attempt)
          setState(() {
            _url = url;
            _loading = false;
          });
      }),
    );
  }

  @override
  void dispose() {
    _generation++;
    WidgetsBinding.instance.removeObserver(this);
    _request?.cancel();
    _deferred?.cancel();
    for (final position in _scrollPositions) {
      position.isScrollingNotifier.removeListener(_scrollChanged);
      position.removeListener(_positionChanged);
    }
    unawaited(_subscription?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _loading && widget.loadingBuilder != null
      ? widget.loadingBuilder!(context)
      : widget.builder(context, _url);
}
