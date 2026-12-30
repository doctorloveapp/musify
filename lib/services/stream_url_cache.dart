import 'package:http/http.dart' as http;
import 'package:musify/services/data_manager.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

const streamUrlValidationTimeout = Duration(seconds: 3);
const streamUrlExpiryMargin = Duration(minutes: 1);

/// Compare Unix seconds directly, avoiding DateTime overflow on bad input.
/// Missing/unparsable expire retains the normal TTL/HEAD fallback.
bool isStreamUrlExpired(String url, {DateTime? now}) {
  try {
    final raw = Uri.tryParse(url)?.queryParameters['expire'];
    final expire = int.tryParse(raw ?? '');
    if (expire == null) return false;
    final cutoff = (now ?? DateTime.now()).add(streamUrlExpiryMargin);
    return expire <= cutoff.millisecondsSinceEpoch ~/ 1000;
  } on FormatException {
    return true;
  }
}

/// Preserve standard HTTP behavior, but close the owned client on timeout too.
Future<bool> validateStandardStreamUri(
  Uri uri, {
  http.Client Function()? clientFactory,
  Duration timeout = streamUrlValidationTimeout,
}) async {
  final client = (clientFactory ?? http.Client.new)();
  try {
    final response = await client.head(uri).timeout(timeout);
    if (response.statusCode == 429) {
      throw RequestLimitExceededException('Cached stream validation HTTP 429');
    }
    return response.statusCode >= 200 && response.statusCode < 300;
  } on RequestLimitExceededException {
    rethrow;
  } catch (_) {
    return false;
  } finally {
    client.close();
  }
}

/// Persistent URL cache only. Standard strings and advanced URL/header records
/// stay in their existing, separate keys and formats.
class StreamUrlCache {
  StreamUrlCache({
    required this.restoreAdvanced,
    required this.validateAdvanced,
    Future<bool> Function(Uri)? validateStandard,
    DateTime Function()? now,
  }) : validateStandard = validateStandard ?? validateStandardStreamUri,
       now = now ?? DateTime.now;
  final String? Function(dynamic) restoreAdvanced;
  final Future<bool> Function(Uri) validateAdvanced, validateStandard;
  final DateTime Function() now;

  /// A delayed player error must not evict a newer URL for the same song.
  Future<void> discardRejected(String key, String url) async {
    final entry = await readCacheEntrySnapshot(
      key,
      maxAge: const Duration(hours: 3),
    );
    if (entry == null) return;
    final value = entry.value;
    if ((value is Map ? value['url'] : value) == url) {
      await discardCacheEntryIfUnchanged(entry);
    }
  }

  Future<String?> read(
    String key, {
    required Duration maxAge,
    bool advancedEnabled = false,
  }) async {
    final entry = await readCacheEntrySnapshot(key, maxAge: maxAge);
    if (entry == null) return null;
    final value = entry.value;
    final url = advancedEnabled
        ? restoreAdvanced(value)
        : value is String
        ? value
        : null;
    if (url == null || url.isEmpty) return null;
    if (!isStreamUrlExpired(url, now: now())) {
      final date = entry.timestamp;
      if (date != null && now().difference(date) <= const Duration(hours: 1))
        return url;
      final uri = Uri.tryParse(url);
      if (uri != null &&
          await (advancedEnabled ? validateAdvanced : validateStandard)(uri) &&
          !isStreamUrlExpired(url, now: now()))
        return url;
    }
    await discardCacheEntryIfUnchanged(entry);
    return null;
  }
}

typedef SelectedAudioStream = ({
  AudioOnlyStreamInfo stream,
  DateTime resolvedAt,
  Map<String, String> headers,
});

/// The metadata/preload RAM cache must obey expire as well as its one-hour TTL.
class SelectedAudioStreamCache {
  SelectedAudioStreamCache({DateTime Function()? now})
    : _now = now ?? DateTime.now;
  final DateTime Function() _now;
  final _entries = <String, SelectedAudioStream>{};
  SelectedAudioStream? operator [](String key) {
    final entry = _entries[key];
    if (entry == null) return null;
    final now = _now();
    if (now.difference(entry.resolvedAt) > const Duration(hours: 1) ||
        isStreamUrlExpired(entry.stream.url.toString(), now: now)) {
      _entries.remove(key);
      return null;
    }
    return entry;
  }

  void operator []=(String key, SelectedAudioStream entry) {
    if (_entries.length >= 50 && !_entries.containsKey(key))
      _entries.remove(_entries.keys.first);
    _entries[key] = entry;
  }

  void remove(String key) => _entries.remove(key);
}
