import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:musify/utilities/local_csv_match.dart';
import 'package:musify/utilities/media_duration.dart';
import 'package:musify/utilities/song_source.dart';

const pendingTracksKey = 'portablePendingLocalTracks';
const localOverridesKey = 'portableLocalOverrides';
const localBindingsKey = 'portableLocalBindings';
const fileImportsKey = 'portableImportCatalog';
const portabilityKeys = {
  pendingTracksKey,
  localOverridesKey,
  localBindingsKey,
  fileImportsKey,
};
const librarySongKeys = {
  'customPlaylists',
  'playlistFolders',
  'likedPlaylists',
  'likedSongs',
  'recentlyPlayedSongs',
  'portableLocalReferences',
};
const localTagKeys = {
  'title',
  'artist',
  'album',
  'trackNumber',
  'discNumber',
  'image',
};

String portabilityDigest(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

String _normalizedTag(dynamic value) =>
    '${value ?? ''}'.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

Map<String, dynamic> physicalMetadata(Map song) => Map<String, dynamic>.from(
  song['originalMetadata'] is Map ? song['originalMetadata'] : song,
);

String physicalTrackKey(Map song) {
  final raw = physicalMetadata(song);
  return raw['reconciliationKey']?.toString() ??
      portabilityDigest([
        raw['ytid'],
        raw['title'],
        raw['artist'],
        raw['album'],
        raw['duration'],
        raw['size'],
        raw['displayName'],
      ]);
}

List<Map<String, dynamic>> localCandidates(
  Map reference,
  Iterable<Map> library,
) {
  final raw = physicalMetadata(reference);
  if (raw['pathOnly'] == true && raw['displayName'] is String)
    return library
        .where(
          (s) =>
              isLocallyPlayableSong(s) &&
              s['displayName'] == raw['displayName'],
        )
        .map(Map<String, dynamic>.from)
        .toList();
  return findLocalCsvCandidates(
    library.where(isLocallyPlayableSong),
    title: '${raw['title'] ?? ''}',
    artist: '${raw['artist'] ?? ''}',
    album: raw['album']?.toString(),
    duration: raw['duration'],
    size: raw['size'],
  );
}

Map<String, dynamic> pendingLocalTrack(Map reference) {
  final raw = physicalMetadata(reference);
  final original =
      reference['originalLocalId'] ?? raw['ytid'] ?? raw['id'] ?? '';
  final id = reference['ytid']?.toString().startsWith('local:pending:') == true
      ? reference['ytid'].toString()
      : 'local:pending:${portabilityDigest([original, _normalizedTag(raw['title']), _normalizedTag(raw['artist']), _normalizedTag(raw['album']), readMediaDuration(raw['duration'])?.inMilliseconds]).substring(0, 24)}';
  return {
    for (final key in [
      'title',
      'artist',
      'album',
      'duration',
      'size',
      'displayName',
      'reconciliationKey',
      'image',
      'trackNumber',
      'discNumber',
      'originalMetadata',
      'pathOnly',
    ])
      if (reference[key] != null) key: reference[key],
    'ytid': id,
    'id': id,
    'originalLocalId': original.toString(),
    'source': deviceLocalSource,
    'missing': true,
    'isLive': false,
  };
}

dynamic copyPortableValue(dynamic value) {
  if (value is List) return value.map(copyPortableValue).toList();
  if (value is Map)
    return {for (final e in value.entries) e.key: copyPortableValue(e.value)};
  return value;
}

/// A pending reference deliberately cannot collide with a real MediaStore ID.
/// Only confirmation replaces it with a playable canonical record. No stream
/// or stale filesystem URI is substituted for a missing file.
Map<String, dynamic> prepareLocalReferences(Map user, Iterable<Map> library) {
  final result = Map<String, dynamic>.from(copyPortableValue(user));
  final pending = <String, Map>{
    for (final item
        in (result[pendingTracksKey] as List? ?? []).whereType<Map>())
      '${item['ytid']}': item,
  };
  Map<String, dynamic> song(Map value) {
    final id = songIdentity(value);
    if (id == null || !id.startsWith('local:'))
      return Map<String, dynamic>.from(value);
    final same = localCandidates(
      value,
      library,
    ).where((candidate) => songIdentity(candidate) == id).toList();
    if (same.length == 1 && !id.startsWith('local:pending:')) {
      return {
        ...value,
        'source': deviceLocalSource,
        'missing': false,
        if (same.single['localUri'] != null)
          'localUri': same.single['localUri'],
        if (same.single['audioPath'] != null)
          'audioPath': same.single['audioPath'],
      };
    }
    final item = pendingLocalTrack(value);
    pending[item['ytid']] = item;
    return item;
  }

  dynamic visit(dynamic value) {
    if (value is List) return value.map(visit).toList();
    if (value is! Map) return value;
    if (songIdentity(value)?.startsWith('local:') == true) return song(value);
    final out = {for (final e in value.entries) e.key: visit(e.value)};
    if (value['list'] is List && out['list'] is List) {
      final before = (value['list'] as List).whereType<Map>().toList();
      final after = (out['list'] as List).whereType<Map>().toList();
      final ids = {
        for (var i = 0; i < before.length; i++)
          songIdentity(before[i]): songIdentity(after[i]),
      };
      if (value['generatedCoverSongIds'] is List)
        out['generatedCoverSongIds'] = (value['generatedCoverSongIds'] as List)
            .map((id) => ids[id] ?? id)
            .toList();
    }
    return out;
  }

  for (final key in librarySongKeys) {
    if (result.containsKey(key)) result[key] = visit(result[key]);
  }
  if (pending.isNotEmpty || result.containsKey(pendingTracksKey))
    result[pendingTracksKey] = pending.values.toList();
  if (result[localOverridesKey] is List)
    result[localOverridesKey] = [
      for (final entry in (result[localOverridesKey] as List).whereType<Map>())
        if (pending.values
                .where(
                  (p) =>
                      p['originalLocalId'] == entry['ytid'] &&
                      physicalTrackKey(p) == entry['physicalKey'],
                )
                .length ==
            1)
          {
            ...entry,
            'ytid': pending.values.singleWhere(
              (p) =>
                  p['originalLocalId'] == entry['ytid'] &&
                  physicalTrackKey(p) == entry['physicalKey'],
            )['ytid'],
          }
        else
          entry,
    ];
  return result;
}

Map<String, dynamic> confirmLocalRelink(
  Map user,
  String pendingId,
  Map target,
) {
  if (!isDeviceLocalSong(target) || !isLocallyPlayableSong(target))
    throw const FormatException('Unavailable local file');
  final result = Map<String, dynamic>.from(copyPortableValue(user));
  final pending = (result[pendingTracksKey] as List? ?? [])
      .whereType<Map>()
      .where((s) => songIdentity(s) == pendingId)
      .single;
  if (localCandidates(pending, [target]).length != 1)
    throw const FormatException('Local metadata does not match');
  final targetId = songIdentity(target)!;
  final related = <String>{
    pendingId,
    for (final item in (result[pendingTracksKey] as List).whereType<Map>())
      if (item['originalLocalId'] == pending['originalLocalId'] &&
          localCandidates(item, [target]).length == 1)
        songIdentity(item)!,
  };
  final saved = (result[localOverridesKey] as List? ?? [])
      .whereType<Map>()
      .where((entry) => related.contains(entry['ytid']))
      .firstOrNull;
  final values = saved?['values'] as Map? ?? {};
  final replacement = <String, dynamic>{
    ...target,
    if (values.isNotEmpty) 'originalMetadata': physicalMetadata(target),
    for (final key in localTagKeys)
      if (values.containsKey(key)) key: values[key],
  };
  if (values.containsKey('image')) {
    replacement.remove('artworkPath');
    replacement['lowResImage'] = values['image'];
    replacement['highResImage'] = values['image'];
  }
  dynamic visit(dynamic value) {
    if (value is List) {
      final items = value.map(visit).toList();
      final seen = <String>{};
      return [
        for (final item in items)
          if (item is! Map ||
              songIdentity(item) == null ||
              seen.add(songIdentity(item)!))
            item,
      ];
    }
    if (value is! Map) return value;
    if (related.contains(songIdentity(value))) return {...replacement};
    return {
      for (final e in value.entries)
        e.key: e.key == 'generatedCoverSongIds' && e.value is List
            ? (e.value as List)
                  .map((id) => related.contains(id) ? targetId : id)
                  .toSet()
                  .toList()
            : visit(e.value),
    };
  }

  for (final key in librarySongKeys) {
    if (result.containsKey(key)) result[key] = visit(result[key]);
  }
  result[pendingTracksKey] = (result[pendingTracksKey] as List)
      .where((s) => !related.contains(songIdentity(s)))
      .toList();
  result[localBindingsKey] = [
    for (final entry
        in (result[localBindingsKey] as List? ?? []).whereType<Map>())
      if (!related.contains(entry['ytid'])) entry,
    for (final relatedId in related)
      {
        'ytid': relatedId,
        'targetId': targetId,
        'physicalKey': physicalTrackKey(target),
      },
  ];
  result[localOverridesKey] = [
    for (final override
        in (result[localOverridesKey] as List? ?? []).whereType<Map>())
      if (related.contains(override['ytid']))
        {...override, 'ytid': targetId, 'physicalKey': physicalTrackKey(target)}
      else
        override,
  ];
  return result;
}

Map<String, dynamic>? confirmedImportBinding(
  Map reference,
  Map user,
  Iterable<Map> library,
) {
  final id = pendingLocalTrack(reference)['ytid'];
  for (final binding
      in (user[localBindingsKey] as List? ?? []).whereType<Map>()) {
    if (binding['ytid'] != id) continue;
    for (final candidate in localCandidates(reference, library)) {
      if (songIdentity(candidate) == binding['targetId'] &&
          physicalTrackKey(candidate) == binding['physicalKey'])
        return candidate;
    }
  }
  return null;
}

List<Map<String, dynamic>> overlayLocalMetadata(
  Iterable<Map> songs,
  Iterable<Map> overrides, {
  Map<String, String> artwork = const {},
}) {
  final byKey = {for (final item in overrides) item['physicalKey']: item};
  return songs.map((song) {
    final raw = physicalMetadata(song);
    final override = byKey[physicalTrackKey(raw)];
    if (override == null) return Map<String, dynamic>.from(song);
    final values = override['values'] as Map? ?? {};
    final image = values['image']?.toString();
    final path = artwork[image];
    return <String, dynamic>{
      ...song,
      'originalMetadata': raw,
      for (final key in localTagKeys)
        if (key != 'image' && values.containsKey(key)) key: values[key],
      if (path != null) ...{
        'image': path,
        'highResImage': path,
        'lowResImage': path,
        'artworkPath': path,
      },
    };
  }).toList();
}
