import 'dart:math';

import 'package:audio_service/audio_service.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/extensions/l10n.dart';
import 'package:musify/main.dart';
import 'package:musify/services/radio_artwork_service.dart';
import 'package:musify/services/song_radio_service.dart';
import 'package:musify/utilities/mediaitem.dart';
import 'package:musify/widgets/playlist_artwork.dart';
import 'package:musify/widgets/song_bar.dart';

class SongRadioPage extends StatelessWidget {
  const SongRadioPage({super.key, required this.session});
  final SongRadioSession? session;

  @override
  Widget build(BuildContext context) {
    final radio = session;
    if (radio == null) {
      return Scaffold(
        appBar: AppBar(),
        body: Center(child: Text(context.l10n!.radioUnavailable)),
      );
    }
    return Scaffold(
      body: StreamBuilder<MediaItem?>(
        initialData: audioHandler.mediaItem.valueOrNull,
        stream: audioHandler.mediaItem,
        builder: (context, snapshot) => CustomScrollView(
          key: const PageStorageKey('song-radio-scroll'),
          slivers: [
            SliverToBoxAdapter(child: SongRadioHeader(session: radio)),
            SliverPadding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.paddingOf(context).bottom + 12,
              ),
              sliver: SliverList.builder(
                itemCount: radio.songs.length,
                itemBuilder: (context, index) => SongBar(
                  radio.songs[index],
                  false,
                  useResolvedArtwork: true,
                  isActive: mediaItemMatchesSong(
                    snapshot.data,
                    radio.songs[index],
                  ),
                  onPlay: () => audioHandler.startSongRadio(
                    radio.songs,
                    startIndex: index,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class SongRadioHeader extends StatelessWidget {
  const SongRadioHeader({super.key, required this.session, this.title});
  final SongRadioSession session;
  final String? title;

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      aspectRatio: 1.45,
      child: Stack(
        fit: StackFit.expand,
        children: [
          RadioArtworkMosaic(songs: session.artwork, session: session),
          Positioned(
            left: 20,
            right: 20,
            bottom: 20,
            child: Align(
              alignment: Alignment.centerLeft,
              child: DecoratedBox(
                key: const ValueKey('radio-title-gradient'),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  gradient: const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xBF000000), Color(0xD1000000)],
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: Text(
                    title ??
                        context.l10n!.songRadioTitle(
                          session.seed['title']?.toString() ?? '',
                        ),
                    key: const ValueKey('song-radio-title'),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                      shadows: const [Shadow(blurRadius: 8)],
                    ),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            left: 12,
            top: MediaQuery.paddingOf(context).top + 8,
            child: IconButton.filled(
              tooltip: MaterialLocalizations.of(context).backButtonTooltip,
              style: IconButton.styleFrom(
                backgroundColor: const Color(0xC0000000),
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.of(context).maybePop(),
              icon: const Icon(FluentIcons.arrow_left_24_regular),
            ),
          ),
        ],
      ),
    );
  }
}

/// Rows/columns deliberately use the rectangle's constraints: a square grid
/// delegate would crop the lower pair of tiles in a wide hero image.
class RadioArtworkMosaic extends StatelessWidget {
  const RadioArtworkMosaic({super.key, required this.songs, this.session});
  final List<Map> songs;
  final SongRadioSession? session;
  @override
  Widget build(BuildContext context) {
    if (session case final radio?) {
      return FutureBuilder<List<VerifiedRadioArtwork>>(
        future: RadioArtworkService.forSession(radio),
        builder: (context, snapshot) {
          final images = snapshot.data ?? const <VerifiedRadioArtwork>[];
          Widget tile(int index) => Expanded(
            child: Image.memory(
              images[index].png,
              fit: BoxFit.cover,
              width: double.infinity,
              height: double.infinity,
              gaplessPlayback: true,
            ),
          );
          if (images.isEmpty)
            return ColoredBox(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
            );
          if (images.length == 1) return Row(children: [tile(0)]);
          if (images.length < 4)
            return Row(
              children: [for (var i = 0; i < images.length; i++) tile(i)],
            );
          return Column(
            children: [
              Expanded(child: Row(children: [tile(0), tile(1)])),
              Expanded(child: Row(children: [tile(2), tile(3)])),
            ],
          );
        },
      );
    }
    return LayoutBuilder(
      builder: (context, size) {
        Widget tile(Map? song) => Expanded(
          child: ClipRect(
            child: SizedBox.expand(
              child: FittedBox(
                fit: BoxFit.cover,
                child: PlaylistArtwork(
                  playlistArtwork: song == null
                      ? null
                      : (song['highResImage'] ??
                                song['image'] ??
                                song['lowResImage'])
                            ?.toString(),
                  cubeIcon: Icons.radio_outlined,
                  size: max(size.maxWidth, size.maxHeight),
                ),
              ),
            ),
          ),
        );
        if (songs.length < 2) return Row(children: [tile(songs.firstOrNull)]);
        if (songs.length < 4)
          return Row(children: [tile(songs[0]), tile(songs[1])]);
        return Column(
          children: [
            Expanded(child: Row(children: [tile(songs[0]), tile(songs[1])])),
            Expanded(child: Row(children: [tile(songs[2]), tile(songs[3])])),
          ],
        );
      },
    );
  }
}
