import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/extensions/l10n.dart';
import 'package:musify/screens/library_portability_page.dart';
import 'package:musify/services/artist_service.dart';
import 'package:musify/services/file_playlist_import.dart';
import 'package:musify/services/library_portability_service.dart';
import 'package:musify/services/local_audio_service.dart';
import 'package:musify/services/portable_backup.dart';
import 'package:musify/services/settings_manager.dart';
import 'package:musify/utilities/flutter_toast.dart';
import 'package:musify/utilities/formatter.dart';
import 'package:musify/utilities/library_portability.dart';

class FilePlaylistImportPage extends StatefulWidget {
  const FilePlaylistImportPage({super.key});
  @override
  State<FilePlaylistImportPage> createState() => _FilePlaylistImportPageState();
}

class _FilePlaylistImportPageState extends State<FilePlaylistImportPage> {
  final _paste = TextEditingController();
  final _name = TextEditingController();
  List<FileImportPlaylist> _playlists = [];
  List<List<FileImportEntry>> _preview = [];
  Set<int> _selected = {};
  String? _expected;
  bool _busy = false, _saving = false, _covers = false;
  int _generation = 0;
  @override
  void dispose() {
    _generation++;
    _paste.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _load({bool pasted = false}) async {
    if (_busy) return;
    final generation = ++_generation;
    setState(() => _busy = true);
    try {
      String name, text;
      if (pasted) {
        name =
            '${_name.text.trim().isEmpty ? 'Playlist' : _name.text.trim()}.csv';
        text = _paste.text;
      } else {
        // Do not mix unknown M3U MIME types with JSON/CSV restrictions.
        final file = await FilePicker.pickFile();
        if (file == null) return;
        final bytes = await file.readAsBytes();
        if (bytes.length > 16 * 1024 * 1024)
          throw const FormatException('File too large');
        name = file.name;
        try {
          text = utf8.decode(bytes);
        } on FormatException {
          if (!name.toLowerCase().endsWith('.m3u')) rethrow;
          text = latin1.decode(bytes);
        }
      }
      final parsed = parsePlaylistFile(name, text);
      if (parsed.any((p) => p.tracks.any((t) => t.local)))
        await localAudioService.ensurePermission(request: false);
      final current = PortableBackup.capture();
      final preview = await previewPlaylistFiles(
        parsed,
        library: localAudioService.availableTracks,
        user: current.sections['user']!,
        offline: offlineMode.value,
        cancelled: () => !mounted || generation != _generation,
        lookup: (track) async {
          final video = await ytMusicClient.music.searchSong(
            '${track.title} ${track.artist}',
            expectedTitle: track.title,
            expectedArtist: track.artist,
          );
          return video == null
              ? null
              : Map<String, dynamic>.from(returnSongLayout(0, video));
        },
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _playlists = parsed;
        _preview = preview;
        _selected = Set.from(List.generate(parsed.length, (i) => i));
        _expected = current.fingerprint;
      });
    } catch (_) {
      if (mounted) showToast(context, context.l10n!.portableImportError);
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  Future<void> _commit() async {
    if (_busy || _expected == null) return;
    setState(() {
      _busy = true;
      _saving = true;
    });
    try {
      if (_selected.any(
        (i) => _preview[i].any((e) => e.track.local && e.selected != null),
      ))
        await localAudioService.ensurePermission(request: false);
      final current = PortableBackup.capture();
      for (final index in _selected) {
        final entries = _preview[index];
        for (final entry in entries) {
          if (entry.track.local &&
              entry.selected != null &&
              !localAudioService.availableTracks.any(
                (s) => physicalTrackKey(s) == physicalTrackKey(entry.selected!),
              ))
            throw StateError('Local library changed');
        }
      }
      final user = importPlaylistState(
        current.sections['user']!,
        _playlists,
        _preview,
        selected: _selected,
        useCovers: _covers,
      );
      await commitPortableLibrary(user, current.fingerprint);
      if (mounted) {
        showToast(context, context.l10n!.restoredSuccess);
        Navigator.pop(context);
      }
    } catch (_) {
      if (mounted) showToast(context, context.l10n!.portableOperationError);
    } finally {
      if (mounted)
        setState(() {
          _busy = false;
          _saving = false;
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = <({int playlist, FileImportEntry? entry})>[
      for (var i = 0; i < _playlists.length; i++) ...[
        (playlist: i, entry: null),
        for (final e in _preview[i]) (playlist: i, entry: e),
      ],
    ];
    final entries = [for (final i in _selected) ..._preview[i]];
    final found = entries.where((e) => e.selected != null).length;
    final ambiguous = entries.where((e) => e.ambiguous).length;
    final missing = entries.length - found - ambiguous;
    return Scaffold(
      appBar: AppBar(title: Text(context.l10n!.portableImportTitle)),
      body: Column(
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * .45,
            ),
            child: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(context.l10n!.portableImportHint),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _load,
                      icon: const Icon(Icons.file_open_outlined),
                      label: Text(context.l10n!.portableChooseFile),
                    ),
                    if (_playlists.isEmpty && !_busy)
                      ExpansionTile(
                        title: Text(context.l10n!.pasteCsv),
                        children: [
                          TextField(
                            controller: _name,
                            decoration: InputDecoration(
                              labelText: context.l10n!.playlistName,
                            ),
                          ),
                          TextField(
                            controller: _paste,
                            minLines: 2,
                            maxLines: 4,
                            decoration: InputDecoration(
                              labelText: context.l10n!.pasteCsv,
                            ),
                          ),
                          TextButton(
                            onPressed: () => _load(pasted: true),
                            child: Text(context.l10n!.portablePreview),
                          ),
                        ],
                      ),
                    if (_busy) ...[
                      const LinearProgressIndicator(),
                      if (!_saving)
                        TextButton(
                          onPressed: () {
                            setState(() {
                              _generation++;
                              _busy = false;
                            });
                          },
                          child: Text(context.l10n!.cancel),
                        ),
                    ],
                    if (_playlists.isNotEmpty && !_busy) ...[
                      Text(
                        context.l10n!.portableImportSummary(
                          found,
                          ambiguous,
                          missing,
                        ),
                      ),
                      if (_playlists.any((p) => p.cover != null))
                        CheckboxListTile(
                          value: _covers,
                          onChanged: (v) =>
                              setState(() => _covers = v ?? false),
                          title: Text(context.l10n!.portableUseFileCovers),
                        ),
                      FilledButton(
                        onPressed: _selected.isEmpty ? null : _commit,
                        child: Text(context.l10n!.confirm),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          Expanded(
            child: ListView.builder(
              itemCount: rows.length,
              padding: const EdgeInsets.only(bottom: 100),
              itemBuilder: (context, index) {
                final row = rows[index];
                final entry = row.entry;
                if (entry == null)
                  return CheckboxListTile(
                    value: _selected.contains(row.playlist),
                    onChanged: _busy
                        ? null
                        : (v) => setState(() {
                            if (v == true) {
                              _selected.add(row.playlist);
                            } else {
                              _selected.remove(row.playlist);
                            }
                          }),
                    title: Text(_playlists[row.playlist].title),
                  );
                return ListTile(
                  title: Text(entry.track.title),
                  subtitle: Text(
                    '${entry.track.artist}\n${entry.selected != null
                        ? context.l10n!.portableFound
                        : entry.ambiguous
                        ? context.l10n!.portableAmbiguous
                        : entry.track.local
                        ? context.l10n!.portableNeedsRelink
                        : context.l10n!.portableMissing}',
                  ),
                  trailing: entry.candidates.length > 1
                      ? IconButton(
                          onPressed: _busy
                              ? null
                              : () async {
                                  final choice = await chooseLocalCandidate(
                                    context,
                                    entry.candidates,
                                  );
                                  if (mounted && choice != null)
                                    setState(() => entry.selected = choice);
                                },
                          icon: const Icon(Icons.link),
                        )
                      : null,
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
