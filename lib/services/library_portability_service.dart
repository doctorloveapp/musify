import 'dart:convert';

import 'package:hive/hive.dart';
import 'package:musify/services/common_services.dart';
import 'package:musify/services/local_audio_service.dart';
import 'package:musify/services/playlists_manager.dart';
import 'package:musify/services/portable_backup.dart';
import 'package:musify/utilities/library_portability.dart';
import 'package:musify/utilities/song_source.dart';

Future<void> commitPortableLibrary(
  Map<String, dynamic> user,
  String expected,
) async {
  final current = PortableBackup.capture();
  if (current.fingerprint != expected)
    throw StateError('Library changed; reopen the preview');
  final images = <String, String>{};
  dynamic collect(dynamic value, Set<String> result) {
    if (value is List) {
      for (final item in value) {
        collect(item, result);
      }
    }
    if (value is Map) {
      if (value['image'] is String) result.add(value['image']);
      for (final item in value.values) {
        collect(item, result);
      }
    }
  }

  final previous = <String>{};
  collect(current.sections['user'], previous);
  final incoming = <String>{};
  collect(user, incoming);
  for (final image in incoming.difference(previous)) {
    if (!image.startsWith('data:image/')) continue;
    if (image.length > 23 * 1024 * 1024)
      throw const FormatException('Cover too large');
    images[image] =
        'data:image/png;base64,${base64Encode(await normalizePortableArtwork(UriData.parse(image).contentAsBytes()))}';
  }
  dynamic normalize(dynamic value) {
    if (value is List) return value.map(normalize).toList();
    if (value is Map)
      return {for (final e in value.entries) e.key: normalize(e.value)};
    return value is String ? images[value] ?? value : value;
  }

  await PortableBackup(
    {
      'user': Map<String, dynamic>.from(normalize(user)),
      'settings': current.sections['settings']!,
    },
  ).apply(stillCurrent: () => PortableBackup.capture().fingerprint == expected);
  await localAudioService.refreshMetadata();
  reloadSongLibraryStateFromStorage();
  reloadPlaylistLibraryStateFromStorage();
}

/// Runs only if an existing unresolved reference needs quarantine. Nothing is
/// queried from Android here and no player/queue is initialized or changed.
Future<void> initializeLibraryPortability() async {
  final box = Hive.box('user');
  final library = localAudioService.localSongs.value;
  final pending = (box.get(pendingTracksKey, defaultValue: []) as List)
      .whereType<Map>()
      .map(songIdentity)
      .toSet();
  bool unsafe(dynamic value) {
    if (value is List) return value.any(unsafe);
    if (value is! Map) return false;
    final id = songIdentity(value);
    if (id?.startsWith('local:') == true) {
      if (id!.startsWith('local:pending:') && pending.contains(id))
        return false;
      return localCandidates(
            value,
            library,
          ).where((s) => songIdentity(s) == id).length !=
          1;
    }
    return value.values.any(unsafe);
  }

  if (!librarySongKeys.any((key) => unsafe(box.get(key)))) return;
  final current = PortableBackup.capture();
  await current.apply(
    stillCurrent: () =>
        PortableBackup.capture().fingerprint == current.fingerprint,
  );
  reloadSongLibraryStateFromStorage();
  reloadPlaylistLibraryStateFromStorage();
}

Future<void> saveLocalMetadata(Map track, Map<String, dynamic> values) async {
  final current = PortableBackup.capture();
  final expected = current.fingerprint;
  final user = current.sections['user']!;
  final raw = physicalMetadata(track);
  user[localOverridesKey] = [
    for (final item
        in (user[localOverridesKey] as List? ?? []).whereType<Map>())
      if (item['physicalKey'] != physicalTrackKey(track)) item,
    {
      'ytid': songIdentity(track),
      'physicalKey': physicalTrackKey(track),
      'original': raw,
      'values': {
        for (final key in localTagKeys)
          if (values.containsKey(key)) key: values[key],
      },
    },
  ];
  dynamic update(dynamic value) {
    if (value is List) return value.map(update).toList();
    if (value is! Map) return value;
    if (songIdentity(value) == songIdentity(track) &&
        value['source'] == deviceLocalSource) {
      final result = {
        ...value,
        'originalMetadata': raw,
        for (final key in localTagKeys)
          if (values.containsKey(key)) key: values[key],
      };
      if (values.containsKey('image')) {
        result.remove('artworkPath');
        result['lowResImage'] = values['image'] ?? raw['artworkPath'];
        result['highResImage'] = values['image'] ?? raw['artworkPath'];
      }
      return result;
    }
    return {for (final e in value.entries) e.key: update(e.value)};
  }

  for (final key in librarySongKeys) {
    if (user.containsKey(key)) user[key] = update(user[key]);
  }
  // Capture before changing the staged snapshot; the live boxes are untouched.
  await commitPortableLibrary(user, expected);
}
