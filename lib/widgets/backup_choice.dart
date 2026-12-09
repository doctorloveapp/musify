import 'package:material_ui/material_ui.dart';
import 'package:musify/extensions/l10n.dart';
import 'package:musify/services/portable_backup.dart';

Future<bool?> chooseCompleteBackup(
  BuildContext context, {
  bool restoring = false,
}) {
  bool? selected;
  return showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        title: Text(
          restoring
              ? context.l10n!.restoreUserData
              : context.l10n!.backupUserData,
        ),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: RadioGroup<bool>(
              groupValue: selected,
              onChanged: (value) => update(() => selected = value),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final complete in [false, true])
                    RadioListTile<bool>(
                      value: complete,
                      selected: selected == complete,
                      title: Text(
                        complete
                            ? context.l10n!.backupFormatComplete
                            : context.l10n!.backupFormatCompatible,
                      ),
                      subtitle: Text(
                        complete
                            ? (restoring
                                  ? context.l10n!.restoreCompleteHint
                                  : context.l10n!.backupCompleteHint)
                            : (restoring
                                  ? context.l10n!.restoreCompatibleHint
                                  : context.l10n!.backupCompatibleHint),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.l10n!.cancel),
          ),
          FilledButton(
            onPressed: selected == null
                ? null
                : () => Navigator.pop(context, selected),
            child: Text(context.l10n!.backupContinue),
          ),
        ],
      ),
    ),
  );
}

Future<({Set<String> fields, bool replace})?> previewBackup(
  BuildContext context,
  PortableBackup backup,
  PortableBackup current,
) async {
  final fields = backup.fields.toSet();
  var replace = false;
  final settings = fields.where((f) => f.startsWith('settings/')).toSet();
  String label(String key) => switch (key) {
    'customPlaylists' => context.l10n!.customPlaylists,
    'playlistFolders' => context.l10n!.playlistFolders,
    'likedPlaylists' => context.l10n!.likedPlaylists,
    'playlists' => context.l10n!.playlists,
    'likedSongs' => context.l10n!.likedSongs,
    'likedRadioStations' => context.l10n!.radioStations,
    'recentlyPlayedSongs' => context.l10n!.recentlyPlayed,
    'pinnedPlaylistIds' => context.l10n!.pinnedPlaylists,
    'lastPlayedCustomPlaylistId' => context.l10n!.lastPlaylist,
    'wrappedListeningStats' => context.l10n!.listeningStats,
    'portableLocalReferences' => context.l10n!.localMusic,
    'portableDownloadReferences' => context.l10n!.download,
    'portablePendingLocalTracks' => context.l10n!.portableNeedsRelink,
    'portableLocalOverrides' => context.l10n!.portableEditMetadata,
    'portableLocalBindings' => context.l10n!.portableConfirmLink,
    'portableImportCatalog' => context.l10n!.portableImportTitle,
    _ => context.l10n!.backupHistory,
  };
  return showDialog<({Set<String> fields, bool replace})>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        title: Text(context.l10n!.restoreUserData),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(context.l10n!.backupRecoveryHint),
                SwitchListTile(
                  title: Text(context.l10n!.backupReplace),
                  subtitle: Text(
                    replace
                        ? context.l10n!.backupReplaceHint
                        : context.l10n!.backupMergeHint,
                  ),
                  value: replace,
                  onChanged: (v) => update(() => replace = v),
                ),
                for (final entry in backup.sections['user']!.entries)
                  Builder(
                    builder: (context) {
                      final field = 'user/${entry.key}';
                      final counts = backup.compare('user', entry.key, current);
                      final pending = backup.pendingRecovery(entry.key);
                      return CheckboxListTile(
                        title: Text(label(entry.key)),
                        subtitle: Text(
                          '${context.l10n!.backupComparison(counts.added, counts.duplicates, counts.conflicts)}${pending == 0 ? '' : '\n${context.l10n!.backupPendingRecovery(pending)}'}',
                        ),
                        value: fields.contains(field),
                        onChanged: (v) => update(() {
                          if (v == true) {
                            fields.add(field);
                          } else {
                            fields.remove(field);
                          }
                        }),
                      );
                    },
                  ),
                if (settings.isNotEmpty)
                  CheckboxListTile(
                    title: Text(context.l10n!.settings),
                    subtitle: Text('${settings.length}'),
                    value: settings.every(fields.contains),
                    onChanged: (v) => update(() {
                      if (v == true) {
                        fields.addAll(settings);
                      } else {
                        fields.removeAll(settings);
                      }
                    }),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.l10n!.cancel),
          ),
          FilledButton(
            onPressed: fields.isEmpty
                ? null
                : () => Navigator.pop(context, (
                    fields: fields,
                    replace: replace,
                  )),
            child: Text(context.l10n!.confirm),
          ),
        ],
      ),
    ),
  );
}
