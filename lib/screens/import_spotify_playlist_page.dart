import 'package:material_ui/material_ui.dart';
import 'package:musify/screens/file_playlist_import_page.dart';

/// The established CSV/Spotify entry now shares the bounded preview/import
/// pipeline with M3U and LastWave. Pasted CSV remains available in that page.
class ImportSpotifyPlaylistPage extends StatelessWidget {
  const ImportSpotifyPlaylistPage({super.key});
  @override
  Widget build(BuildContext context) => const FilePlaylistImportPage();
}
