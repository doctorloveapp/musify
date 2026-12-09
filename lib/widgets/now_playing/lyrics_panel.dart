import 'package:audio_service/audio_service.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/extensions/l10n.dart';
import 'package:musify/services/common_services.dart';
import 'package:musify/services/lyrics_manager.dart';
import 'package:musify/widgets/now_playing/player_lyrics_appearance.dart';
import 'package:musify/widgets/now_playing/synced_lyrics_view.dart';
import 'package:musify/widgets/now_playing/whole_lyric_lines.dart';

/// Mounted only on the back of the artwork. A Future belongs to one track/mode;
/// FutureBuilder ignores late completions after track changes or dismissal.
class LyricsPanel extends StatefulWidget {
  const LyricsPanel({
    super.key,
    required this.metadata,
    required this.synchronized,
    this.loader,
    this.immersive = false,
  });
  final MediaItem metadata;
  final bool synchronized;
  final bool immersive;
  final Future<Lyrics?> Function()? loader;

  @override
  State<LyricsPanel> createState() => _LyricsPanelState();
}

class _LyricsPanelState extends State<LyricsPanel> {
  late Future<Lyrics?> _future;
  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(LyricsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.metadata != widget.metadata ||
        oldWidget.synchronized != widget.synchronized ||
        oldWidget.loader != widget.loader)
      _resolve();
  }

  void _resolve() {
    _future = _load();
  }

  Future<Lyrics?> _load() async {
    if (widget.loader != null) return widget.loader!();
    final m = widget.metadata;
    if (widget.synchronized) {
      return getSongLyricsResult(
        m.artist,
        m.title,
        duration: m.duration,
        album: m.album,
      );
    }
    final text = await getSongLyrics(m.artist, m.title);
    return text == null ? null : Lyrics(source: '', plain: text);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Lyrics?>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        final result = snapshot.hasError ? null : snapshot.data;
        if (result == null || result.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: DecoratedBox(
                key: const ValueKey('lyrics-unavailable-label'),
                decoration: BoxDecoration(
                  color: widget.immersive
                      ? const Color(0xB3000000)
                      : Theme.of(context).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 16,
                  ),
                  child: Text(
                    context.l10n!.lyricsNotAvailable,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 24,
                      height: 1.3,
                      fontWeight: FontWeight.w600,
                      color: widget.immersive
                          ? Colors.white
                          : Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
                ),
              ),
            ),
          );
        }
        if (widget.synchronized && result.isSynced)
          return SyncedLyricsView(
            lyrics: result,
            immersive: widget.immersive,
            trackKey: (widget.metadata.extras?['ytid'] ?? widget.metadata.id)
                .toString(),
          );
        final credit = result.source.isEmpty ? '' : '\n\n© ${result.source}';
        if (widget.immersive) {
          final lines = '${result.text}$credit'.split('\n');
          return RepaintBoundary(
            child: ListView.builder(
              key: const ValueKey('immersive-static-lyrics'),
              addRepaintBoundaries: false,
              padding: const EdgeInsets.all(24),
              itemCount: lines.length,
              itemBuilder: (_, index) => WholeLyricLines(
                child: Text(
                  lines[index],
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 23.4,
                    height: 1.6,
                    fontWeight: FontWeight.w500,
                    shadows: immersiveLyricShadows,
                    color: Theme.of(context).colorScheme.onSecondaryContainer,
                  ),
                ),
              ),
            ),
          );
        }
        return SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          physics: const BouncingScrollPhysics(),
          child: Text(
            '${result.text}$credit',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 23.4,
              height: 1.6,
              fontWeight: FontWeight.w500,
              shadows: widget.immersive ? immersiveLyricShadows : null,
              color: Theme.of(context).colorScheme.onSecondaryContainer,
            ),
          ),
        );
      },
    );
  }
}
