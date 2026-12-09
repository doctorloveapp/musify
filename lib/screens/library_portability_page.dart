import 'package:go_router/go_router.dart';
import 'package:hive/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/extensions/l10n.dart';
import 'package:musify/services/library_portability_service.dart';
import 'package:musify/services/local_audio_service.dart';
import 'package:musify/services/portable_backup.dart';
import 'package:musify/utilities/flutter_toast.dart';
import 'package:musify/utilities/library_portability.dart';
import 'package:musify/utilities/playlist_image_picker.dart';

Future<Map<String, dynamic>?> chooseLocalCandidate(
  BuildContext context,
  List<Map<String, dynamic>> candidates,
) async {
  final selected = await showDialog<Map<String, dynamic>>(
    context: context,
    builder: (c) => SimpleDialog(
      title: Text(c.l10n!.portableChooseMatch),
      children: [
        for (final song in candidates)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(c, song),
            child: Text(
              '${song['title']} - ${song['artist']}\n${song['album'] ?? ''}\n${song['displayName'] ?? ''}\n${song['folder'] ?? ''}',
            ),
          ),
      ],
    ),
  );
  return selected;
}

class LibraryPortabilityPage extends StatefulWidget {
  const LibraryPortabilityPage({super.key});
  @override
  State<LibraryPortabilityPage> createState() => _LibraryPortabilityPageState();
}

class _LibraryPortabilityPageState extends State<LibraryPortabilityPage> {
  bool _busy = false;
  Future<void> _link(
    Map reference,
    List<Map<String, dynamic>> candidates,
  ) async {
    final chosen = await chooseLocalCandidate(context, candidates);
    if (chosen == null || !mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(c.l10n!.portableConfirmLink),
        content: Text(
          '${reference['title']} - ${reference['artist']}\n\n${chosen['title']} - ${chosen['artist']}\n${chosen['album'] ?? ''}\n${chosen['displayName'] ?? ''}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text(c.l10n!.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(c.l10n!.confirm),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    if (!await localAudioService.ensurePermission(request: false)) {
      if (mounted) showToast(context, context.l10n!.portableRelinkHint);
      return;
    }
    if (!mounted) return;
    setState(() => _busy = true);
    try {
      final before = PortableBackup.capture();
      final next = confirmLocalRelink(
        before.sections['user']!,
        reference['ytid'],
        chosen,
      );
      await commitPortableLibrary(next, before.fingerprint);
      if (mounted) showToast(context, context.l10n!.restoredSuccess);
    } catch (_) {
      if (mounted) showToast(context, context.l10n!.portableOperationError);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit(Map song) async {
    final names = ['title', 'artist', 'album', 'trackNumber', 'discNumber'];
    final controllers = {
      for (final key in names)
        key: TextEditingController(text: '${song[key] ?? ''}'),
    };
    String? image;
    final overrides = (Hive.box(
      'user',
    ).get(localOverridesKey, defaultValue: []) as List).whereType<Map>();
    for (final entry in overrides) {
      if (entry['physicalKey'] == physicalTrackKey(song))
        image = (entry['values'] as Map?)?['image']?.toString();
    }
    try {
      final values = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (c) => StatefulBuilder(
          builder: (c, update) => AlertDialog(
            title: Text(c.l10n!.portableEditMetadata),
            content: SizedBox(
              width: 440,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(c.l10n!.portableMetadataHint),
                    for (final key in names)
                      TextField(
                        controller: controllers[key],
                        keyboardType: key.endsWith('Number')
                            ? TextInputType.number
                            : TextInputType.text,
                        decoration: InputDecoration(
                          labelText: switch (key) {
                            'title' => c.l10n!.portableTrackTitle,
                            'artist' => c.l10n!.artist,
                            'album' => c.l10n!.album,
                            'trackNumber' => c.l10n!.portableTrackNumber,
                            _ => c.l10n!.portableDiscNumber,
                          },
                        ),
                      ),
                    OutlinedButton.icon(
                      onPressed: () async {
                        final selected = await pickImage();
                        if (c.mounted && selected != null)
                          update(() => image = selected);
                      },
                      icon: const Icon(Icons.image_outlined),
                      label: Text(c.l10n!.portableChooseCover),
                    ),
                    if (image != null)
                      TextButton(
                        onPressed: () => update(() => image = null),
                        child: Text(c.l10n!.remove),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: Text(c.l10n!.cancel),
              ),
              FilledButton(
                onPressed: () {
                  if (controllers['title']!.text.trim().isEmpty) return;
                  final track = int.tryParse(
                    controllers['trackNumber']!.text.trim(),
                  );
                  final disc = int.tryParse(
                    controllers['discNumber']!.text.trim(),
                  );
                  if ((controllers['trackNumber']!.text.isNotEmpty &&
                          (track == null || track < 0 || track > 999)) ||
                      (controllers['discNumber']!.text.isNotEmpty &&
                          (disc == null || disc < 0 || disc > 999)))
                    return;
                  Navigator.pop(c, <String, dynamic>{
                    'title': controllers['title']!.text.trim(),
                    'artist': controllers['artist']!.text.trim(),
                    'album': controllers['album']!.text.trim(),
                    'trackNumber': track,
                    'discNumber': disc,
                    'image': image,
                  });
                },
                child: Text(c.l10n!.confirm),
              ),
            ],
          ),
        ),
      );
      if (values == null || !mounted) return;
      setState(() => _busy = true);
      await saveLocalMetadata(song, values);
      if (mounted) showToast(context, context.l10n!.settingChangedMsg);
    } catch (_) {
      if (mounted) showToast(context, context.l10n!.portableOperationError);
    } finally {
      for (final c in controllers.values) {
        c.dispose();
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.l10n!.portableLocalTools)),
    body: _busy
        ? const Center(child: CircularProgressIndicator())
        : ValueListenableBuilder<List<Map<String, dynamic>>>(
            valueListenable: localAudioService.localSongs,
            builder: (context, songs, _) {
              final pending = (Hive.box('user').get(
                pendingTracksKey,
                defaultValue: [],
              ) as List).whereType<Map>().toList();
              return ListView.builder(
                padding: const EdgeInsets.only(bottom: 120),
                itemCount: pending.length + songs.length + 3,
                itemBuilder: (context, index) {
                  if (index == 0)
                    return Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(context.l10n!.portableRelinkHint),
                          OutlinedButton(
                            onPressed: () =>
                                context.push('/settings/local-music'),
                            child: Text(context.l10n!.scanAllMusic),
                          ),
                        ],
                      ),
                    );
                  if (index == 1)
                    return ListTile(
                      title: Text(
                        '${context.l10n!.portableNeedsRelink} (${pending.length})',
                      ),
                    );
                  if (index < pending.length + 2) {
                    final reference = pending[index - 2];
                    final matches = localCandidates(
                      reference,
                      localAudioService.availableTracks,
                    );
                    return ListTile(
                      title: Text('${reference['title']}'),
                      subtitle: Text(
                        '${reference['artist'] ?? ''}\n${matches.isEmpty ? context.l10n!.portableNeedsRelink : context.l10n!.portableMatches(matches.length)}',
                      ),
                      trailing: IconButton(
                        tooltip: context.l10n!.portableChooseMatch,
                        onPressed: matches.isEmpty
                            ? null
                            : () => _link(reference, matches),
                        icon: const Icon(Icons.link),
                      ),
                    );
                  }
                  if (index == pending.length + 2)
                    return ListTile(
                      title: Text(context.l10n!.portableEditMetadata),
                    );
                  final song = songs[index - pending.length - 3];
                  return ListTile(
                    title: Text('${song['title']}'),
                    subtitle: Text(
                      '${song['artist'] ?? ''}\n${song['album'] ?? ''}',
                    ),
                    trailing: IconButton(
                      tooltip: context.l10n!.portableEditMetadata,
                      onPressed: () => _edit(song),
                      icon: const Icon(Icons.edit_outlined),
                    ),
                  );
                },
              );
            },
          ),
  );
}
