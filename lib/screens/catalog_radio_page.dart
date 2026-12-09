import 'package:audio_service/audio_service.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/extensions/l10n.dart';
import 'package:musify/main.dart';
import 'package:musify/screens/song_radio_page.dart';
import 'package:musify/services/catalog_radio_service.dart';
import 'package:musify/services/song_radio_service.dart';
import 'package:musify/utilities/mediaitem.dart';
import 'package:musify/utilities/song_source.dart';
import 'package:musify/widgets/mini_player_bottom_space.dart';
import 'package:musify/widgets/song_bar.dart';

/// Presentation only: one stable mosaic and the existing shared media session.
class CatalogRadioView {
  CatalogRadioView({required this.title, required List<Map> songs, this.genre})
    : presentation = SongRadioSession(songs);
  final String title;
  final SongRadioSession presentation;
  final GenreRadioSession? genre;
}

class CatalogRadioPage extends StatefulWidget {
  const CatalogRadioPage({required this.view, super.key});
  final CatalogRadioView view;
  @override
  State<CatalogRadioPage> createState() => _CatalogRadioPageState();
}

class _CatalogRadioPageState extends State<CatalogRadioPage> {
  late GenreRadioSession? _genre = widget.view.genre;

  Future<void> _play(List<Map> songs, int index) async {
    final g = _genre;
    final queue = audioHandler.queue.valueOrNull ?? const <MediaItem>[];
    final queuedIndex = queue.lastIndexWhere(
      (m) => (m.extras?['ytid'] ?? m.id) == songIdentity(songs[index]),
    );
    if (g != null && audioHandler.isGenreRadioSession(g) && queuedIndex >= 0) {
      // Queue shuffle/reorder does not change the page's catalog order: select
      // by identity rather than assuming that both rows have the same index.
      await audioHandler.skipToQueueItem(queuedIndex);
      return;
    }
    // Reopening an old page creates a new catalog lifetime, never revives a
    // cancelled request. Keep the chosen row inside the initial 50-entry queue.
    final start = index < 50 ? 0 : index;
    final initial = songs.skip(start).take(50).toList();
    final next = g == null
        ? null
        : GenreRadioSession(
            genre: g.genre,
            provider: g.provider,
            initial: initial,
            tasteIds: g.tasteIds,
          );
    final messenger = ScaffoldMessenger.of(context);
    final endText = context.l10n!.genreRadioExhausted;
    if (await audioHandler.startCatalogRadio(
          initial,
          genre: next,
          startIndex: index - start,
          onGenreEnd: () {
            if (messenger.mounted)
              messenger.showSnackBar(SnackBar(content: Text(endText)));
          },
        ) &&
        mounted)
      setState(() => _genre = next);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: StreamBuilder<List<Map>>(
      key: ObjectKey(_genre ?? widget.view),
      stream: _genre?.updates,
      initialData: _genre?.songs ?? widget.view.presentation.songs,
      builder: (context, tracks) {
        final songs = tracks.data ?? widget.view.presentation.songs;
        return StreamBuilder<MediaItem?>(
          stream: audioHandler.mediaItem,
          initialData: audioHandler.mediaItem.valueOrNull,
          builder: (context, current) => CustomScrollView(
            key: const PageStorageKey('catalog-radio-scroll'),
            slivers: [
              SliverToBoxAdapter(
                child: SongRadioHeader(
                  session: widget.view.presentation,
                  title: widget.view.title,
                ),
              ),
              SliverList.builder(
                itemCount: songs.length,
                itemBuilder: (_, i) => SongBar(
                  songs[i],
                  false,
                  useResolvedArtwork: true,
                  isActive: mediaItemMatchesSong(current.data, songs[i]),
                  onPlay: () => _play(songs, i),
                ),
              ),
              const SliverToBoxAdapter(child: MiniPlayerBottomSpace()),
            ],
          ),
        );
      },
    ),
  );
}
