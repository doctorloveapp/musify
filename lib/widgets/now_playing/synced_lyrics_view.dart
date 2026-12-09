/*
 *     Copyright (C) 2026 Valeri Gokadze
 *
 *     Musify is free software: you can redistribute it and/or modify
 *     it under the terms of the GNU General Public License as published by
 *     the Free Software Foundation, either version 3 of the License, or
 *     (at your option) any later version.
 *
 *     Musify is distributed in the hope that it will be useful,
 *     but WITHOUT ANY WARRANTY; without even the implied warranty of
 *     MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 *     GNU General Public License for more details.
 *
 *     You should have received a copy of the GNU General Public License
 *     along with this program.  If not, see <https://www.gnu.org/licenses/>.
 *
 *
 *     For more information about Musify, including how to contribute,
 *     please visit: https://github.com/gokadzev/Musify
 */

import 'dart:async';

import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:material_ui/material_ui.dart';
import 'package:musify/extensions/l10n.dart';
import 'package:musify/main.dart';
import 'package:musify/models/position_data.dart';
import 'package:musify/services/lyrics/lyrics_models.dart';
import 'package:musify/widgets/now_playing/player_lyrics_appearance.dart';
import 'package:musify/widgets/now_playing/whole_lyric_lines.dart';

/// Shows time-synced lyrics: the current line is highlighted and kept in view,
/// tapping a line seeks to it, and the timing can be nudged with +/- buttons
/// when a lyrics file is slightly early or late.
class SyncedLyricsView extends StatefulWidget {
  const SyncedLyricsView({
    super.key,
    required this.lyrics,
    this.positionStream,
    this.initialPosition,
    this.onSeek,
    this.immersive = false,
    this.trackKey,
  });

  final Stream<PositionData>? positionStream;
  final Duration? initialPosition;
  final Future<void> Function(Duration)? onSeek;

  final Lyrics lyrics;
  final bool immersive;
  final String? trackKey;

  @override
  State<SyncedLyricsView> createState() => _SyncedLyricsViewState();
}

class _SyncedLyricsViewState extends State<SyncedLyricsView> {
  // Session-only: no new Hive fields, portable-backup format or audio state.
  static final _offsets = <String, Duration>{};
  static const Duration _offsetStep = Duration(milliseconds: 500);
  static const Duration _manualScrollPause = Duration(seconds: 4);
  static const Duration _scrollDuration = Duration(milliseconds: 350);

  StreamSubscription<PositionData>? _positionSubscription;
  final _immersiveScroll = ScrollController();
  List<double> _lineHeights = const [], _lineOffsets = const [];
  int? _geometryKey;
  double _edgePadding = 0;
  List<GlobalKey> _lineKeys = const [];
  Duration _position = Duration.zero;
  Duration _offset = Duration.zero;
  int _activeIndex = -1;
  DateTime _autoScrollResumesAt = DateTime.fromMillisecondsSinceEpoch(0);

  List<LyricLine> get _lines => widget.lyrics.synced ?? const <LyricLine>[];
  String? get _offsetKey => widget.trackKey == null
      ? null
      : '${widget.trackKey}|${widget.lyrics.source}|'
            '${Object.hashAll(_lines.map((l) => Object.hash(l.start, l.text)))}';

  @override
  void initState() {
    super.initState();
    _prepareLines();
    _offset = _offsets[_offsetKey] ?? Duration.zero;
    _position =
        widget.initialPosition ?? audioHandler.currentPositionData.position;
    _activeIndex = _computeActiveIndex();
    _positionSubscription =
        (widget.positionStream ?? audioHandler.positionDataStream).listen((
          data,
        ) {
          _position = data.position;
          _refreshActiveLine();
        });
    _scheduleScrollToActive(animate: false);
  }

  @override
  void didUpdateWidget(SyncedLyricsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final lyricsChanged = !identical(oldWidget.lyrics, widget.lyrics);
    if (lyricsChanged || oldWidget.immersive != widget.immersive) {
      _prepareLines();
      if (lyricsChanged) _offset = _offsets[_offsetKey] ?? Duration.zero;
      _activeIndex = _computeActiveIndex();
      _scheduleScrollToActive(animate: false);
    }
    if (oldWidget.trackKey != widget.trackKey) {
      _offset = _offsets[_offsetKey] ?? Duration.zero;
      _activeIndex = _computeActiveIndex();
      _scheduleScrollToActive(animate: false);
    }
  }

  @override
  void dispose() {
    unawaited(_positionSubscription?.cancel());
    _immersiveScroll.dispose();
    super.dispose();
  }

  void _prepareLines() {
    _lineKeys = widget.immersive
        ? const []
        : List<GlobalKey>.generate(_lines.length, (_) => GlobalKey());
    _geometryKey = null;
  }

  int _computeActiveIndex() => widget.lyrics.lineIndexAt(_position + _offset);

  void _refreshActiveLine() {
    final index = _computeActiveIndex();
    if (index == _activeIndex || !mounted) return;
    setState(() => _activeIndex = index);
    _scheduleScrollToActive();
  }

  void _scheduleScrollToActive({bool animate = true}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (DateTime.now().isBefore(_autoScrollResumesAt)) return;
      if (widget.immersive) {
        if (!_immersiveScroll.hasClients ||
            _activeIndex < 0 ||
            _activeIndex >= _lineOffsets.length)
          return;
        final position = _immersiveScroll.position;
        final target =
            (_edgePadding +
                    _lineOffsets[_activeIndex] -
                    (position.viewportDimension - _lineHeights[_activeIndex]) *
                        0.4)
                .clamp(position.minScrollExtent, position.maxScrollExtent);
        if (animate) {
          unawaited(
            _immersiveScroll.animateTo(
              target,
              duration: _scrollDuration,
              curve: Curves.easeOutCubic,
            ),
          );
        } else {
          _immersiveScroll.jumpTo(target);
        }
        return;
      }
      if (_activeIndex < 0 || _activeIndex >= _lineKeys.length) return;

      final lineContext = _lineKeys[_activeIndex].currentContext;
      if (lineContext == null) return;

      unawaited(
        Scrollable.ensureVisible(
          lineContext,
          alignment: 0.4,
          duration: animate ? _scrollDuration : Duration.zero,
          curve: Curves.easeOutCubic,
        ),
      );
    });
  }

  void _changeOffset(Duration delta) {
    setState(() {
      _offset = delta == Duration.zero ? Duration.zero : _offset + delta;
      _activeIndex = _computeActiveIndex();
    });
    final key = _offsetKey;
    if (key != null) {
      _offsets.remove(key);
      if (_offset != Duration.zero) _offsets[key] = _offset;
      while (_offsets.length > 128) {
        _offsets.remove(_offsets.keys.first);
      }
    }
    _autoScrollResumesAt = DateTime.fromMillisecondsSinceEpoch(0);
    _scheduleScrollToActive();
  }

  void _seekToLine(LyricLine line) {
    final target = line.start - _offset;
    unawaited(
      (widget.onSeek ?? audioHandler.seek)(
        target.isNegative ? Duration.zero : target,
      ),
    );
    _autoScrollResumesAt = DateTime.fromMillisecondsSinceEpoch(0);
  }

  String get _offsetLabel {
    if (_offset == Duration.zero) return '0.0s';
    final seconds = _offset.inMilliseconds / 1000;
    return '${seconds > 0 ? '+' : ''}${seconds.toStringAsFixed(1)}s';
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textColor = colorScheme.onSecondaryContainer;
    final lines = _lines;

    return Column(
      children: [
        Expanded(
          child: NotificationListener<ScrollStartNotification>(
            onNotification: (notification) {
              // Only a finger/mouse drag pauses auto-scroll, not our own
              // ensureVisible animation (which has no drag details).
              if (notification.dragDetails != null) {
                _autoScrollResumesAt = DateTime.now().add(_manualScrollPause);
              }
              return false;
            },
            child: LayoutBuilder(
              builder: (context, constraints) {
                if (widget.immersive)
                  return _buildImmersiveLines(context, constraints, textColor);
                // Blank space above and below lets the first and last lines
                // reach the vertical middle of the card.
                final edgePadding = constraints.maxHeight * 0.4;
                return SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(
                    20,
                    edgePadding,
                    20,
                    edgePadding,
                  ),
                  physics: const BouncingScrollPhysics(),
                  child: Column(
                    children: [
                      for (var i = 0; i < lines.length; i++)
                        _buildLine(i, lines[i], textColor),
                      Padding(
                        padding: const EdgeInsets.only(top: 24),
                        child: Text(
                          '© ${widget.lyrics.source}',
                          style: TextStyle(
                            fontSize: 12,
                            color: textColor.withValues(alpha: 0.5),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
        _buildOffsetControls(textColor),
      ],
    );
  }

  Widget _buildLine(int index, LyricLine line, Color baseColor) {
    final isActive = index == _activeIndex;
    return WholeLyricLines(
      child: GestureDetector(
        key: widget.immersive
            ? ValueKey('immersive-lyric-$index')
            : _lineKeys[index],
        behavior: HitTestBehavior.opaque,
        onTap: () => _seekToLine(line),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: AnimatedDefaultTextStyle(
            duration: const Duration(milliseconds: 200),
            style: TextStyle(
              fontSize: 26,
              height: 1.4,
              fontWeight: isActive ? FontWeight.w800 : FontWeight.w500,
              shadows: widget.immersive ? immersiveLyricShadows : null,
              color: baseColor.withValues(alpha: isActive ? 1 : 0.85),
            ),
            textAlign: TextAlign.center,
            child: Text(line.text.isEmpty ? '♪' : line.text),
          ),
        ),
      ),
    );
  }

  /// Lazy rows avoid repainting/rasterizing an entire shadowed lyrics sheet.
  /// Cached extents allow an exact seek/center even when that row is unmounted.
  Widget _buildImmersiveLines(
    BuildContext context,
    BoxConstraints constraints,
    Color textColor,
  ) {
    final inherited = DefaultTextStyle.of(context).style;
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    final geometry = Object.hash(
      constraints,
      inherited,
      scaler.scale(26),
      direction,
      widget.lyrics,
    );
    if (_geometryKey != geometry) {
      _geometryKey = geometry;
      _edgePadding = constraints.maxHeight * 0.4;
      final heights = <double>[], offsets = <double>[];
      var offset = 0.0;
      final painter = TextPainter(textDirection: direction, textScaler: scaler);
      for (final line in _lines) {
        painter
          ..text = TextSpan(
            text: line.text.isEmpty ? '\u266a' : line.text,
            style: inherited.merge(
              const TextStyle(
                fontSize: 26,
                height: 1.4,
                fontWeight: FontWeight.w800,
              ),
            ),
          )
          ..layout(
            maxWidth: (constraints.maxWidth - 40).clamp(1, double.infinity),
          );
        offsets.add(offset);
        final height = painter.height.ceilToDouble() + 12;
        heights.add(height);
        offset += height;
      }
      painter.dispose();
      _lineHeights = heights;
      _lineOffsets = offsets;
      _scheduleScrollToActive(animate: false);
    }
    return RepaintBoundary(
      child: ListView.builder(
        key: const ValueKey('immersive-lyrics-viewport'),
        controller: _immersiveScroll,
        padding: EdgeInsets.fromLTRB(20, _edgePadding, 20, _edgePadding),
        physics: const BouncingScrollPhysics(),
        // Edge visibility is evaluated in paint while rows move, not cached
        // inside stationary row layers. The bounded viewport stays isolated.
        addRepaintBoundaries: false,
        scrollCacheExtent: ScrollCacheExtent.pixels(
          constraints.maxHeight * 0.25,
        ),
        itemCount: _lines.length + 1,
        itemExtentBuilder: (index, _) => index < _lineHeights.length
            ? _lineHeights[index]
            : 48 + scaler.scale(12),
        itemBuilder: (_, index) => index < _lines.length
            ? _buildLine(index, _lines[index], textColor)
            : Padding(
                padding: const EdgeInsets.only(top: 24),
                child: Text(
                  '\u00a9 ${widget.lyrics.source}',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    color: textColor.withValues(alpha: 0.5),
                  ),
                ),
              ),
      ),
    );
  }

  Widget _buildOffsetControls(Color color) {
    final dimmed = color.withValues(alpha: 0.6);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          IconButton(
            tooltip: context.l10n!.lyricsLater,
            iconSize: 18,
            visualDensity: VisualDensity.compact,
            color: dimmed,
            icon: const Icon(FluentIcons.subtract_24_regular),
            onPressed: () => _changeOffset(-_offsetStep),
          ),
          GestureDetector(
            onTap: () => _changeOffset(Duration.zero),
            child: Text(
              _offsetLabel,
              style: TextStyle(fontSize: 12, color: dimmed),
            ),
          ),
          IconButton(
            tooltip: context.l10n!.lyricsEarlier,
            iconSize: 18,
            visualDensity: VisualDensity.compact,
            color: dimmed,
            icon: const Icon(FluentIcons.add_24_regular),
            onPressed: () => _changeOffset(_offsetStep),
          ),
        ],
      ),
    );
  }
}
