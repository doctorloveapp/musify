import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:hive/hive.dart';

import 'package:musify/services/hive_restore.dart';
import 'package:musify/utilities/language_utils.dart';
import 'package:musify/utilities/library_portability.dart';

/// Persistent user data inventoried for the 11.7.8 compatibility contract.
const backupUserKeys = {
  'customPlaylists',
  'playlistFolders',
  'likedPlaylists',
  'playlists',
  'likedSongs',
  'likedRadioStations',
  'recentlyPlayedSongs',
  'searchHistory',
  'pinnedPlaylistIds',
  'lastPlayedCustomPlaylistId',
  'wrappedListeningStats',
  'portableLocalReferences',
  'portableDownloadReferences',
  ...portabilityKeys,
};
const backupSettingKeys = {
  'immersivePlayerEnabled',
  'playerWaveEnabled',
  'syncedLyricsEnabled',
  'advancedYouTubeStreamFilters',
  'shouldWeCheckUpdates',
  'playNextSongAutomatically',
  'skipUnplayableSongs',
  'useSystemColor',
  'usePureBlackColor',
  'offlineMode',
  'wrappedEnabled',
  'sponsorBlockSupport',
  'externalRecommendations',
  'audioQuality',
  'showAudioQualityBadge',
  'equalizerBandGains',
  'equalizerEnabled',
  'languageCode',
  'themeIndex',
  'playlistSortType',
  'offlineSortType',
  'accentColor',
  'shuffleEnabled',
  'repeatMode',
  'useProxy',
};

/// Include effective defaults in complete JSON exports as well as explicitly
/// saved choices. The legacy Hive projection and live capture stay unchanged.
Map<String, dynamic> get completeSettingDefaults => {
  'immersivePlayerEnabled': true,
  'playerWaveEnabled': true,
  'syncedLyricsEnabled': true,
  'advancedYouTubeStreamFilters': false,
  'shouldWeCheckUpdates': null,
  'playNextSongAutomatically': false,
  'skipUnplayableSongs': false,
  'useSystemColor': true,
  'usePureBlackColor': false,
  'offlineMode': false,
  'wrappedEnabled': true,
  'sponsorBlockSupport': false,
  'externalRecommendations': false,
  'audioQuality': 'high',
  'showAudioQualityBadge': false,
  'equalizerBandGains': <double>[],
  'equalizerEnabled': false,
  'languageCode': resolveSupportedDeviceLocale(
    ui.PlatformDispatcher.instance.locales,
  ).toLanguageTag(),
  'themeIndex': 0,
  'playlistSortType': 'default_',
  'offlineSortType': 'default_',
  'accentColor': 0xff91cef4,
  'shuffleEnabled': false,
  'repeatMode': 0,
  'useProxy': false,
};

class PortableBackup {
  PortableBackup(this.sections, {Map<String, String>? artwork})
    : artwork = artwork ?? {};
  static const schema = 2;
  final Map<String, Map<String, dynamic>> sections;
  final Map<String, String> artwork;
  String get fingerprint => jsonEncode(
    sections,
    toEncodable: (value) {
      if (value is DateTime) return {'@musifyDate': value.toIso8601String()};
      if (value is Duration) return {'@musifyDuration': value.inMicroseconds};
      throw const FormatException('Unsupported persistent value');
    },
  );

  static PortableBackup capture() {
    final user = _captureBox('user', backupUserKeys);
    if (Hive.isBoxOpen('localLibrary')) {
      user['portableLocalReferences'] = _merge(
        user['portableLocalReferences'],
        Hive.box('localLibrary').get('songs', defaultValue: []),
      );
    }
    if (Hive.isBoxOpen('userNoBackup')) {
      user['portableDownloadReferences'] = {
        for (final key in ['offlineSongs', 'offlinePlaylists'])
          key: _merge(
            (user['portableDownloadReferences'] as Map?)?[key],
            Hive.box('userNoBackup').get(key, defaultValue: []),
          ),
      };
    }
    return PortableBackup({
      'user': user,
      'settings': _captureBox('settings', backupSettingKeys),
    });
  }

  /// Media files are not copied. Custom images are bounded, decoded and embedded
  /// once by digest; generated mosaics keep their original song identities.
  Future<PortableBackup> withArtwork() async {
    final images = Map<String, String>.from(artwork);
    final loaded = <String, String>{};
    Future<dynamic> visit(dynamic value) async {
      if (value is List) return [for (final item in value) await visit(item)];
      if (value is! Map) return value;
      final result = <String, dynamic>{};
      for (final entry in value.entries) {
        var item = entry.value;
        if (entry.key == 'image' &&
            item is String &&
            item.isNotEmpty &&
            !item.startsWith('http') &&
            !item.startsWith('musify-artwork:')) {
          final file = File(item);
          if (loaded.containsKey(item)) {
            item = loaded[item];
          } else if (item.startsWith('data:')) {
            if (item.length > 23 * 1024 * 1024)
              throw const FormatException('Custom cover exceeds 16 MiB');
            final data = UriData.parse(item).contentAsBytes();
            final bytes = await _portableArtwork(data);
            final digest = sha256.convert(bytes).toString();
            images[digest] = base64Encode(bytes);
            loaded[item] = 'musify-artwork:$digest';
            item = 'musify-artwork:$digest';
          } else if (await file.exists()) {
            if (await file.length() > 16 * 1024 * 1024) {
              throw const FormatException('Custom cover exceeds 16 MiB');
            }
            final bytes = await _portableArtwork(await file.readAsBytes());
            final digest = sha256.convert(bytes).toString();
            images[digest] = base64Encode(bytes);
            loaded[item] = 'musify-artwork:$digest';
            item = 'musify-artwork:$digest';
          } else {
            // Preserve a diagnostic reference without presenting a missing file
            // as a usable cover on another phone.
            result['backupMissingCover'] = true;
            item = null;
          }
        }
        result[entry.key.toString()] = await visit(item);
      }
      return result;
    }

    final copied = await visit(sections) as Map;
    return PortableBackup({
      for (final name in ['user', 'settings'])
        name: {
          if (name == 'settings') ...completeSettingDefaults,
          ...Map<String, dynamic>.from(copied[name] as Map),
        },
    }, artwork: images);
  }

  Set<String> get fields => {
    for (final section in sections.entries)
      for (final key in section.value.keys) '${section.key}/$key',
  };

  static Map<String, dynamic> _captureBox(String name, Set<String> keys) => {
    for (final key in keys)
      if (Hive.box(name).containsKey(key)) key: _clone(Hive.box(name).get(key)),
  };

  String encode() {
    final encoded = jsonEncode({
      'type': 'musify-backup',
      'schemaVersion': schema,
      'createdAt': DateTime.now().toUtc().toIso8601String(),
      'sections': _encode(sections),
      'artwork': artwork,
      'recovery': [
        'Local audio must be relinked on another device; readable custom covers are embedded.',
        'Downloaded audio and cache are not included.',
      ],
    });
    if (utf8.encode(encoded).length > 32 * 1024 * 1024)
      throw const FormatException('Backup exceeds 32 MiB');
    return encoded;
  }

  static PortableBackup decode(String text) {
    if (text.length > 32 * 1024 * 1024 ||
        utf8.encode(text).length > 32 * 1024 * 1024)
      throw const FormatException('Backup too large');
    final root = jsonDecode(text);
    if (root is! Map ||
        root['type'] != 'musify-backup' ||
        root['schemaVersion'] is! int ||
        !{1, schema}.contains(root['schemaVersion']) ||
        root['sections'] is! Map) {
      throw const FormatException('Unsupported backup');
    }
    final sections = <String, Map<String, dynamic>>{};
    _validateTree(root['sections']);
    for (final name in ['user', 'settings']) {
      final raw = root['sections'][name];
      if (raw is! Map) throw const FormatException('Missing backup section');
      final allowed = name == 'user' ? backupUserKeys : backupSettingKeys;
      if (raw.keys.any((key) => !allowed.contains(key))) {
        throw const FormatException('Unknown backup field');
      }
      sections[name] = Map<String, dynamic>.from(_decode(raw) as Map);
    }
    final images = <String, String>{};
    final rawImages = root['artwork'] ?? <String, String>{};
    if (rawImages is! Map || rawImages.length > 200) {
      throw const FormatException('Invalid artwork inventory');
    }
    for (final entry in rawImages.entries) {
      if (entry.key is! String ||
          entry.value is! String ||
          (entry.value as String).length > 2800000) {
        throw const FormatException('Invalid artwork');
      }
      final bytes = base64Decode(entry.value);
      if (sha256.convert(bytes).toString() != entry.key) {
        throw const FormatException('Artwork checksum mismatch');
      }
      images[entry.key] = entry.value;
    }
    return PortableBackup(sections, artwork: images)..validate();
  }

  void validate() {
    for (final name in ['user', 'settings']) {
      final data = sections[name];
      if (data == null) throw const FormatException('Missing backup section');
      final allowed = name == 'user' ? backupUserKeys : backupSettingKeys;
      for (final entry in data.entries) {
        if (!allowed.contains(entry.key)) {
          throw const FormatException('Unknown backup field');
        }
        final value = entry.value;
        if (name == 'user') {
          if (entry.key == 'lastPlayedCustomPlaylistId') {
            if (value != null && value is! String)
              throw const FormatException('Invalid playlist reference');
          } else if ([
            'wrappedListeningStats',
            'portableDownloadReferences',
          ].contains(entry.key)) {
            if (value is! Map)
              throw const FormatException('Invalid backup map');
          } else if (value is! List) {
            throw const FormatException('Invalid collection');
          }
          if (value is List) {
            final strings = {
              'playlists',
              'pinnedPlaylistIds',
              'likedRadioStations',
              'searchHistory',
            }.contains(entry.key);
            if (value.any((v) => strings ? v is! String : v is! Map)) {
              throw const FormatException('Invalid collection entry');
            }
            if (entry.key == 'playlistFolders') {
              for (final folder in value.cast<Map>()) {
                final playlists = folder['playlists'];
                if (folder['id'] is! String ||
                    folder['name'] is! String ||
                    playlists is! List ||
                    playlists.any((p) => p is! Map)) {
                  throw const FormatException('Invalid playlist folder');
                }
              }
            }
          }
        } else {
          if ({
            'languageCode',
            'audioQuality',
            'playlistSortType',
            'offlineSortType',
          }.contains(entry.key)) {
            if (value is! String)
              throw const FormatException('Invalid preference');
          } else if ({
            'themeIndex',
            'repeatMode',
            'accentColor',
          }.contains(entry.key)) {
            if (value is! int ||
                value < 0 ||
                (entry.key == 'themeIndex' && value > 2) ||
                (entry.key == 'repeatMode' && value > 3)) {
              throw const FormatException('Invalid numeric preference');
            }
          } else if (entry.key == 'equalizerBandGains') {
            if (value is! List ||
                value.length > 32 ||
                value.any((v) => v is! num || !v.isFinite)) {
              throw const FormatException('Invalid equalizer');
            }
          } else if (value is! bool &&
              !(entry.key == 'shouldWeCheckUpdates' && value == null)) {
            throw const FormatException('Invalid boolean preference');
          }
        }
        _validateTree(value);
      }
    }
  }

  /// New IDs are preserved. Lists merge in existing order, with stable identity
  /// for songs/playlists and exact matching for simple scalar entries.
  PortableBackup mergeInto(
    PortableBackup current,
    Set<String> selected, {
    bool replace = false,
  }) {
    final result = <String, Map<String, dynamic>>{};
    for (final name in ['user', 'settings']) {
      result[name] = Map.from(current.sections[name]!);
      for (final entry in sections[name]!.entries) {
        if (!selected.contains('$name/${entry.key}')) continue;
        final existing = current.sections[name]![entry.key];
        if (!replace &&
            entry.key == 'portableDownloadReferences' &&
            existing is Map &&
            entry.value is Map) {
          result[name]![entry.key] = {
            for (final key in ['offlineSongs', 'offlinePlaylists'])
              key: _merge(existing[key], entry.value[key]),
          };
        } else {
          result[name]![entry.key] = replace
              ? entry.value
              : _merge(existing, entry.value);
        }
      }
    }
    return PortableBackup(result, artwork: {...current.artwork, ...artwork});
  }

  Future<Map<String, Uint8List>> compatibleHive({bool legacy = true}) async {
    final directory = await Directory.systemTemp.createTemp('musify_export_');
    final result = <String, Uint8List>{};
    try {
      for (final name in ['user', 'settings']) {
        final boxName = 'export_${name}_${directory.path.hashCode.abs()}';
        final box = await Hive.openBox(boxName, path: directory.path);
        try {
          await box.putAll({
            for (final entry in sections[name]!.entries)
              if (!legacy ||
                  (!entry.key.startsWith('portable') &&
                      entry.key != 'immersivePlayerEnabled'))
                entry.key: _hiveSafe(entry.value),
          });
          await box.flush();
          result[name] = await File(box.path!).readAsBytes();
        } finally {
          await box.close();
        }
      }
      return result;
    } finally {
      await directory.delete(recursive: true);
    }
  }

  Future<void> apply({bool Function()? stillCurrent}) async {
    validate();
    final restored = await _restoreArtwork();
    final canonical = Hive.isBoxOpen('localLibrary')
        ? (Hive.box('localLibrary').get('songs', defaultValue: []) as List)
              .whereType<Map>()
        : const <Map>[];
    final prepared = PortableBackup({
      'user': prepareLocalReferences(restored.sections['user']!, canonical),
      'settings': restored.sections['settings']!,
    });
    await restoreHiveBackups(
      await prepared.compatibleHive(legacy: false),
      stillCurrent: stillCurrent,
    );
  }

  ({int added, int duplicates, int conflicts}) compare(
    String name,
    String key,
    PortableBackup current,
  ) {
    final incoming = sections[name]?[key];
    final existing = current.sections[name]?[key];
    if (existing == null)
      return (
        added: incoming is List ? incoming.length : 1,
        duplicates: 0,
        conflicts: 0,
      );
    if (incoming is List && existing is List) {
      String id(dynamic value) => value is Map
          ? '${value['ytid'] ?? value['id'] ?? jsonEncode(_encode(value))}'
          : jsonEncode(_encode(value));
      final known = {for (final item in existing) id(item): item};
      var added = 0, duplicates = 0, conflicts = 0;
      for (final item in incoming) {
        if (!known.containsKey(id(item))) {
          added++;
        } else if (jsonEncode(_encode(known[id(item)])) ==
            jsonEncode(_encode(item))) {
          duplicates++;
        } else {
          conflicts++;
        }
      }
      return (added: added, duplicates: duplicates, conflicts: conflicts);
    }
    final same = jsonEncode(_encode(existing)) == jsonEncode(_encode(incoming));
    return (added: 0, duplicates: same ? 1 : 0, conflicts: same ? 0 : 1);
  }

  int pendingRecovery(String key) {
    if (portabilityKeys.contains(key) && key != pendingTracksKey) return 0;
    final value = sections['user']?[key];
    if (key == 'portableDownloadReferences' && value is Map) {
      return (value['offlineSongs'] as List? ?? []).length +
          (value['offlinePlaylists'] as List? ?? []).length;
    }
    final local = <String>{};
    var covers = 0;
    void visit(dynamic item) {
      if (item is List) {
        for (final child in item) {
          visit(child);
        }
      }
      if (item is! Map) return;
      if (item['backupMissingCover'] == true) covers++;
      final id = item['ytid'];
      if (id is String &&
          id.startsWith('local:') &&
          (item['localUri'] == null || item['missing'] == true))
        local.add(id);
      for (final child in item.values) {
        visit(child);
      }
    }

    visit(value);
    return covers + local.length;
  }

  Future<PortableBackup> _restoreArtwork() async {
    final paths = <String, String>{};
    for (final entry in artwork.entries) {
      final bytes = base64Decode(entry.value);
      final normalized = await _portableArtwork(bytes);
      // Reuse Musify's embedded-image representation. Covers roll back with
      // their Hive box and are understood by mobile and Auto without changes.
      paths['musify-artwork:${entry.key}'] =
          'data:image/png;base64,${base64Encode(normalized)}';
    }
    dynamic visit(dynamic value) {
      if (value is List) return value.map(visit).toList();
      if (value is Map)
        return {for (final e in value.entries) e.key: visit(e.value)};
      if (value is String && value.startsWith('musify-artwork:')) {
        final path = paths[value];
        if (path == null)
          throw const FormatException('Missing embedded artwork');
        return path;
      }
      return value;
    }

    return PortableBackup({
      for (final name in ['user', 'settings'])
        name: Map<String, dynamic>.from(visit(sections[name]) as Map),
    });
  }
}

/// Shared bounded decoder for newly selected F2 images; existing F1 decoding
/// and image representation are unchanged.
Future<Uint8List> normalizePortableArtwork(Uint8List bytes) =>
    _portableArtwork(bytes);

class BackupLocalConflict extends FormatException {
  const BackupLocalConflict()
    : super('Local identity requires explicit relinking');
}

dynamic _merge(dynamic existing, dynamic incoming) {
  if (existing == null) return incoming;
  if (existing is List && incoming is List) {
    String identity(dynamic value) => value is Map
        ? '${value['ytid'] ?? value['id'] ?? jsonEncode(_encode(value))}'
        : jsonEncode(_encode(value));
    final result = List<dynamic>.from(existing);
    final index = {
      for (var i = 0; i < result.length; i++) identity(result[i]): i,
    };
    for (final item in incoming) {
      final key = identity(item);
      final position = index[key];
      if (position == null) {
        index[key] = result.length;
        result.add(item);
      } else if (result[position] is Map && item is Map) {
        final merged = Map<dynamic, dynamic>.from(result[position] as Map);
        // Same playlist/folder identity: preserve its name, cover and position,
        // union its children. Never silently discard new tracks in a conflict.
        for (final childKey in ['list', 'playlists']) {
          if (item[childKey] is List)
            merged[childKey] = _merge(merged[childKey], item[childKey]);
        }
        result[position] = merged;
      }
    }
    return result;
  }
  // Keep existing settings and statistical aggregates unless replacement is explicit.
  return existing;
}

dynamic _clone(dynamic value) {
  if (value is Map)
    return {for (final e in value.entries) e.key: _clone(e.value)};
  if (value is List) return value.map(_clone).toList();
  return value;
}

dynamic _encode(dynamic value) {
  if (value is DateTime) return {'@musifyDate': value.toIso8601String()};
  if (value is Duration) return {'@musifyDuration': value.inMicroseconds};
  if (value is List) return value.map(_encode).toList();
  if (value is Map)
    return {
      for (final entry in value.entries)
        if (!RegExp(
          'cookie|token|password|streamUrl|audioPath|artworkPath|localUri',
          caseSensitive: false,
        ).hasMatch(entry.key.toString()))
          entry.key.toString():
              entry.key == 'image' &&
                  entry.value is String &&
                  !entry.value.startsWith('http') &&
                  !entry.value.startsWith('musify-artwork:')
              ? null
              : entry.value is String && _temporaryUrl(entry.value)
              ? null
              : _encode(entry.value),
    };
  if (value == null || value is String || value is bool || value is num)
    return value;
  throw const FormatException('Unsupported backup value');
}

bool _temporaryUrl(String value) {
  if (!value.startsWith('http')) return false;
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.host.endsWith('.googlevideo.com') ||
          uri.queryParameters.keys.any(
            (key) =>
                {'expire', 'signature', 'sig', 'lsig', 'token'}.contains(key),
          ));
}

dynamic _hiveSafe(dynamic value) {
  if (value is List) return value.map(_hiveSafe).toList();
  if (value is Map)
    return {
      for (final entry in value.entries)
        if (!RegExp(
          'cookie|token|password|streamUrl',
          caseSensitive: false,
        ).hasMatch(entry.key.toString()))
          entry.key: _hiveSafe(entry.value),
    };
  if (value is String && _temporaryUrl(value)) return null;
  return value;
}

dynamic _decode(dynamic value) {
  if (value is List) return value.map(_decode).toList();
  if (value is Map) {
    if (value.length == 1 && value['@musifyDate'] is String)
      return DateTime.parse(value['@musifyDate']);
    if (value.length == 1 && value['@musifyDuration'] is int)
      return Duration(microseconds: value['@musifyDuration']);
    return {for (final entry in value.entries) entry.key: _decode(entry.value)};
  }
  return value;
}

void _validateTree(dynamic value, [int depth = 0]) {
  if (depth > 32) throw const FormatException('Backup nesting too deep');
  if (value is List) {
    if (value.length > 100000)
      throw const FormatException('Collection too large');
    for (final item in value) _validateTree(item, depth + 1);
  } else if (value is Map) {
    for (final entry in value.entries) {
      if (entry.key is! String) throw const FormatException('Invalid map key');
      if (entry.key == 'list' || entry.key == 'playlists') {
        if (entry.value is! List ||
            (entry.value as List).any(
              (v) => v is! Map && !(entry.key == 'playlists' && v is String),
            )) {
          throw const FormatException('Invalid nested collection');
        }
      }
      if ({
            'ytid',
            'id',
            'title',
            'artist',
            'source',
            'image',
          }.contains(entry.key) &&
          entry.value != null &&
          entry.value is! String &&
          !(entry.key == 'id' && entry.value is num)) {
        throw const FormatException('Invalid metadata');
      }
      _validateTree(entry.value, depth + 1);
    }
  } else if (value is String &&
      value.length > 1024 * 1024 &&
      !(value.startsWith('data:image/') && value.length <= 23 * 1024 * 1024)) {
    throw const FormatException('Text too large');
  }
}

Future<Uint8List> _portableArtwork(Uint8List bytes) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  ui.ImageDescriptor? descriptor;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    if (descriptor.width > 8192 ||
        descriptor.height > 8192 ||
        descriptor.width * descriptor.height > 24000000) {
      throw const FormatException('Cover dimensions too large');
    }
    final codec = await descriptor.instantiateCodec(
      targetWidth: descriptor.width < 512 ? descriptor.width : 512,
    );
    try {
      final frame = await codec.getNextFrame();
      try {
        final encoded = await frame.image.toByteData(
          format: ui.ImageByteFormat.png,
        );
        if (encoded == null) throw const FormatException('Cannot encode cover');
        return encoded.buffer.asUint8List();
      } finally {
        frame.image.dispose();
      }
    } finally {
      codec.dispose();
    }
  } finally {
    descriptor?.dispose();
    buffer.dispose();
  }
}
