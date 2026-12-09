import 'dart:convert';

import 'package:musify/utilities/library_portability.dart';
import 'package:musify/utilities/playlist_cover.dart';
import 'package:musify/utilities/playlist_csv.dart';
import 'package:musify/utilities/song_source.dart';

class FileImportTrack {
  FileImportTrack({
    required this.title,
    this.artist = '',
    this.album,
    this.duration,
    this.trackNumber,
    this.discNumber,
    this.reference = '',
    this.source = '',
    this.displayName,
    this.pathOnly = false,
    this.supported = true,
  });
  final String title, artist, reference, source;
  final String? album, displayName;
  final dynamic duration;
  final int? trackNumber, discNumber;
  final bool pathOnly, supported;
  bool get local =>
      reference.startsWith('local:') ||
      {'local', 'local-device', 'file'}.contains(source) ||
      reference.startsWith('/') ||
      reference.startsWith('file:') ||
      reference.startsWith('content:') ||
      RegExp(r'^[A-Za-z]:[\\/]').hasMatch(reference) ||
      reference.startsWith('\\\\');
  Map<String, dynamic> get metadata => {
    'ytid': local
        ? (reference.startsWith('local:')
              ? reference
              : 'local:import:${portabilityDigest(reference).substring(0, 24)}')
        : reference,
    'title': title,
    'artist': artist,
    if (album != null && album!.isNotEmpty) 'album': album,
    if (duration != null) 'duration': duration,
    if (displayName != null) 'displayName': displayName,
    if (pathOnly) 'pathOnly': true,
    if (trackNumber != null) 'trackNumber': trackNumber,
    if (discNumber != null) 'discNumber': discNumber,
    if (local) 'source': deviceLocalSource,
  };
  String get key =>
      portabilityDigest([reference, title, artist, album, duration]);
}

class FileImportPlaylist {
  FileImportPlaylist(this.title, this.tracks, {this.sourceId, this.cover});
  final String title;
  final List<FileImportTrack> tracks;
  final String? sourceId, cover;
  String get key => portabilityDigest(
    sourceId == null
        ? [title.trim().toLowerCase(), tracks.map((t) => t.key).toList()]
        : ['lastwave', sourceId, title.trim().toLowerCase()],
  );
  String get playlistId => 'customId-import-${key.substring(0, 24)}';
}

String? youtubeImportId(String reference) {
  if (RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(reference)) return reference;
  final uri = Uri.tryParse(reference);
  if (uri == null || !{'https', 'http'}.contains(uri.scheme)) return null;
  final host = uri.host.toLowerCase();
  String? id;
  if (host == 'youtu.be') {
    id = uri.pathSegments.firstOrNull;
  } else if (host == 'youtube.com' || host.endsWith('.youtube.com')) {
    id = uri.queryParameters['v'];
    if (id == null &&
        uri.pathSegments.length >= 2 &&
        {'shorts', 'embed', 'live'}.contains(uri.pathSegments.first))
      id = uri.pathSegments[1];
  }
  return id != null && RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(id) ? id : null;
}

List<FileImportPlaylist> parsePlaylistFile(String filename, String text) {
  if (utf8.encode(text).length > 16 * 1024 * 1024)
    throw const FormatException('File exceeds 16 MiB');
  final ext = filename.split('.').last.toLowerCase();
  final title = filename
      .replaceAll('\\', '/')
      .split('/')
      .last
      .replaceFirst(RegExp(r'\.[^.]+$'), '')
      .replaceFirst(RegExp('^Musify_', caseSensitive: false), '')
      .trim();
  final content = text.replaceFirst('\ufeff', '');
  List<FileImportPlaylist> playlists;
  if (ext == 'csv') {
    final first = content.split('\n').first;
    final rows = parsePlaylistCsv(
      content,
      delimiter: first.contains(';') && !first.contains(',') ? ';' : ',',
    );
    if (rows.isEmpty) throw const FormatException('Empty CSV');
    final headers = rows.first.map((h) => h.trim().toLowerCase()).toList();
    int column(List<String> aliases) => headers.indexWhere(aliases.contains);
    final ti = column(['track name', 'song name', 'title', 'titolo', 'name']);
    final ar = column([
      'artist name',
      'artist name(s)',
      'artist',
      'artists',
      'artista',
    ]);
    if (ti < 0 || ar < 0)
      throw const FormatException('CSV title/artist columns required');
    String cell(List<String> row, int i) =>
        i >= 0 && i < row.length ? row[i].trim() : '';
    final id = column([
      'track id',
      'song id',
      'track uri',
      'track url',
      'ytid',
      'id',
      'url',
    ]);
    final so = column(['source', 'track source']);
    final al = column(['album', 'album name']);
    final du = column(['duration', 'duration (ms)', 'duration_ms']);
    playlists = [
      FileImportPlaylist(title, [
        for (final row in rows.skip(1))
          if (cell(row, ti).isNotEmpty)
            FileImportTrack(
              title: cell(row, ti),
              artist: cell(row, ar),
              reference: cell(row, id),
              source: cell(row, so),
              album: cell(row, al),
              duration: du < 0
                  ? null
                  : headers[du].contains('ms')
                  ? (num.tryParse(cell(row, du)) ?? 0) / 1000
                  : cell(row, du),
            ),
      ]),
    ];
  } else if (ext == 'm3u' || ext == 'm3u8') {
    if (RegExp(r'^\s*#EXT-X-', multiLine: true).hasMatch(content))
      throw const FormatException('HLS manifests are not library playlists');
    final tracks = <FileImportTrack>[];
    String? label;
    dynamic duration;
    var name = title;
    for (final raw in const LineSplitter().convert(content)) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#PLAYLIST:')) {
        name = line.substring(10).trim();
        continue;
      }
      if (line.startsWith('#EXTINF:')) {
        final comma = line.indexOf(',');
        if (comma >= 0) {
          duration = num.tryParse(line.substring(8, comma));
          label = line.substring(comma + 1).trim();
        }
        continue;
      }
      if (line.startsWith('#')) continue;
      final uri = Uri.tryParse(line);
      final remoteId = youtubeImportId(line);
      final remote = uri != null && {'http', 'https'}.contains(uri.scheme);
      final file = Uri.decodeComponent(
        line.replaceAll('\\', '/').split('/').last,
      );
      final split = label?.indexOf(' - ') ?? -1;
      tracks.add(
        FileImportTrack(
          title: label == null
              ? file.replaceFirst(RegExp(r'\.[^.]+$'), '')
              : split < 0
              ? label
              : label.substring(split + 3),
          artist: split < 0 ? '' : label!.substring(0, split),
          duration: duration,
          reference:
              remoteId ??
              (remote
                  ? line
                  : line.startsWith('/') ||
                        line.startsWith('file:') ||
                        line.startsWith('content:') ||
                        RegExp('^[A-Za-z]:').hasMatch(line)
                  ? line
                  : 'file:$line'),
          source: remote ? '' : deviceLocalSource,
          displayName: file,
          pathOnly: label == null,
          supported: !remote || remoteId != null,
        ),
      );
      label = null;
      duration = null;
    }
    playlists = [FileImportPlaylist(name, tracks)];
  } else if (ext == 'json') {
    final root = jsonDecode(content);
    final list = root is List
        ? root
        : root is Map
        ? root['playlists']
        : null;
    if (root is Map &&
        root['type'] != null &&
        !{'lastwave-backup', 'lastwave-playlists'}.contains(root['type']))
      throw const FormatException('Not a LastWave playlist file');
    if (root is Map &&
        root['type'] == 'lastwave-backup' &&
        (root['schemaVersion'] is! int ||
            root['schemaVersion'] < 1 ||
            root['schemaVersion'] > 9))
      throw const FormatException('Unsupported LastWave backup schema');
    if (list is! List || list.any((p) => p is! Map))
      throw const FormatException('LastWave playlists required');
    playlists = [];
    for (final p in list.cast<Map>()) {
      final rawTracks =
          p['tracks'] ??
          (p['tracksJson'] is String ? jsonDecode(p['tracksJson']) : null);
      if (p['title'] is! String ||
          rawTracks is! List ||
          rawTracks.any((t) => t is! Map))
        throw const FormatException('Invalid LastWave playlist');
      final tracks = <FileImportTrack>[];
      for (final t in rawTracks.cast<Map>()) {
        if (t['name'] is! String ||
            (t['artist'] != null && t['artist'] is! String))
          throw const FormatException('Invalid LastWave track');
        if ((t['name'] as String).trim().isEmpty) continue;
        // Explicit projection of StoredTrack fields only. URLs are references,
        // never fetched as files; prefs, tokens, cookies and mirrors are ignored.
        tracks.add(
          FileImportTrack(
            title: t['name'],
            artist: t['artist'] ?? '',
            reference: t['url'] is String ? t['url'] : '',
            album: t['album'] is String ? t['album'] : null,
            duration: t['durationMs'] is num ? t['durationMs'] / 1000 : null,
            trackNumber: t['trackNumber'] is int ? t['trackNumber'] : null,
            discNumber: t['discNumber'] is int ? t['discNumber'] : null,
          ),
        );
      }
      final image = p['customCoverUri'];
      playlists.add(
        FileImportPlaylist(
          p['title'],
          tracks,
          sourceId: p['id']?.toString(),
          cover: image is String && image.startsWith('data:image/')
              ? image
              : null,
        ),
      );
    }
  } else {
    throw const FormatException('Use CSV, M3U, M3U8 or LastWave JSON');
  }
  if (playlists.isEmpty ||
      playlists.length > 200 ||
      playlists.fold<int>(0, (n, p) => n + p.tracks.length) > 10000)
    throw const FormatException('Invalid collection size');
  return playlists;
}

class FileImportEntry {
  FileImportEntry(this.track, this.candidates, {this.selected});
  final FileImportTrack track;
  final List<Map<String, dynamic>> candidates;
  Map<String, dynamic>? selected;
  bool get ambiguous => selected == null && candidates.length > 1;
}

typedef MetadataImportLookup = Future<Map<String, dynamic>?> Function(
  FileImportTrack track,
);

Future<List<List<FileImportEntry>>> previewPlaylistFiles(
  List<FileImportPlaylist> playlists, {
  required Iterable<Map> library,
  required Map user,
  required bool offline,
  required MetadataImportLookup lookup,
  Duration budget = const Duration(seconds: 30),
  bool Function()? cancelled,
}) async {
  final deadline = DateTime.now().add(budget);
  final result = <List<FileImportEntry>>[];
  for (final playlist in playlists) {
    final entries = <FileImportEntry>[];
    for (var start = 0; start < playlist.tracks.length; start += 4) {
      final batch = playlist.tracks.skip(start).take(4);
      entries.addAll(
        await Future.wait(
          batch.map((track) async {
            if (cancelled?.call() == true) return FileImportEntry(track, []);
            if (track.local) {
              final candidates = track.pathOnly
                  ? library
                        .where(
                          (s) =>
                              isLocallyPlayableSong(s) &&
                              s['displayName'] == track.displayName,
                        )
                        .map(Map<String, dynamic>.from)
                        .toList()
                  : localCandidates(track.metadata, library);
              final bound = confirmedImportBinding(
                track.metadata,
                user,
                library,
              );
              return FileImportEntry(
                track,
                candidates,
                selected:
                    bound ??
                    (candidates.length == 1 ? candidates.single : null),
              );
            }
            final id = youtubeImportId(track.reference);
            if (id != null) {
              final song = <String, dynamic>{
                'ytid': id,
                'title': track.title,
                'artist': track.artist,
                'duration': track.duration,
                'album': track.album,
                'isLive': false,
                if (track.trackNumber != null) 'trackNumber': track.trackNumber,
                if (track.discNumber != null) 'discNumber': track.discNumber,
                'highResImage': 'https://img.youtube.com/vi/$id/hqdefault.jpg',
                'lowResImage': 'https://img.youtube.com/vi/$id/default.jpg',
              };
              return FileImportEntry(track, [song], selected: song);
            }
            final remaining = deadline.difference(DateTime.now());
            if (offline ||
                !track.supported ||
                remaining <= Duration.zero ||
                track.title.isEmpty)
              return FileImportEntry(track, []);
            try {
              final song = await lookup(track).timeout(
                remaining < const Duration(seconds: 6)
                    ? remaining
                    : const Duration(seconds: 6),
              );
              if (song == null ||
                  song['isLive'] == true ||
                  youtubeImportId('${song['ytid']}') == null)
                return FileImportEntry(track, []);
              return FileImportEntry(track, [song], selected: song);
            } catch (_) {
              return FileImportEntry(track, []);
            }
          }),
        ),
      );
    }
    result.add(entries);
  }
  return result;
}

Map<String, dynamic> importPlaylistState(
  Map user,
  List<FileImportPlaylist> playlists,
  List<List<FileImportEntry>> preview, {
  Set<int>? selected,
  bool useCovers = false,
}) {
  var result = Map<String, dynamic>.from(copyPortableValue(user));
  // A retry can resolve a placeholder imported previously. Apply that explicit
  // preview choice globally before merging, rather than adding a second row.
  for (var index = 0; index < preview.length; index++) {
    if (selected != null && !selected.contains(index)) continue;
    final entries = preview[index];
    for (final entry in entries) {
      final pendingId = pendingLocalTrack(entry.track.metadata)['ytid'];
      if (entry.track.local &&
          entry.selected != null &&
          (result[pendingTracksKey] as List? ?? []).whereType<Map>().any(
            (s) => s['ytid'] == pendingId,
          )) {
        result = confirmLocalRelink(result, pendingId, entry.selected!);
      }
    }
  }
  final roots = List<Map>.from(result['customPlaylists'] ?? []);
  final folders = List<Map>.from(result['playlistFolders'] ?? []);
  final pending = {
    for (final p in (result[pendingTracksKey] as List? ?? []).whereType<Map>())
      '${p['ytid']}': p,
  };
  final ledger = List<Map>.from(result[fileImportsKey] ?? []);
  for (var i = 0; i < playlists.length; i++) {
    if (selected != null && !selected.contains(i)) continue;
    final input = playlists[i];
    Map? existing;
    for (final p in [
      ...roots,
      for (final f in folders)
        ...(f['playlists'] as List? ?? []).whereType<Map>(),
    ]) {
      if (p['ytid'] == input.playlistId) {
        existing = p;
        break;
      }
    }
    final songs = <Map>[];
    final seen = <String>{};
    for (final entry in preview[i]) {
      final song =
          entry.selected ??
          (entry.track.local ? pendingLocalTrack(entry.track.metadata) : null);
      if (song == null || !seen.add(songIdentity(song)!)) continue;
      if (song['missing'] == true) pending[songIdentity(song)!] = song;
      songs.add(song);
    }
    final playlist =
        existing ??
        <String, dynamic>{
          'ytid': input.playlistId,
          'title': input.title,
          'source': 'user-created',
          'list': <Map>[],
          'createdAt': DateTime.now().millisecondsSinceEpoch,
        };
    final combined = List<Map>.from(playlist['list'] ?? []);
    final ids = combined.map(songIdentity).toSet();
    for (var j = 0; j < songs.length; j++) {
      if (!ids.add(songIdentity(songs[j]))) continue;
      final next = songs
          .skip(j + 1)
          .map(songIdentity)
          .firstWhere(ids.contains, orElse: () => null);
      final index = next == null
          ? -1
          : combined.indexWhere((s) => songIdentity(s) == next);
      combined.insert(index < 0 ? combined.length : index, songs[j]);
    }
    playlist['list'] = combined;
    if (existing == null) {
      if (useCovers && input.cover != null) playlist['image'] = input.cover;
      roots.add(playlist);
    }
    ensureGeneratedPlaylistCover(playlist);
    if (!ledger.any((p) => p['ytid'] == input.playlistId))
      ledger.add({'ytid': input.playlistId, 'fingerprint': input.key});
  }
  result['customPlaylists'] = roots;
  result['playlistFolders'] = folders;
  result[pendingTracksKey] = pending.values.toList();
  result[fileImportsKey] = ledger;
  return result;
}
