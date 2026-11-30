import 'dart:convert';

List<Map<String, int>> decodeSponsorSegments(int statusCode, String body) {
  if (statusCode == 404) return [];
  if (statusCode != 200) throw StateError('SponsorBlock HTTP $statusCode');
  return normalizeSponsorSegments(jsonDecode(body));
}

/// Normalize API intervals without mutating its input. Malformed responses throw
/// so offline caching never mistakes a transport/schema error for a confirmed miss.
List<Map<String, int>> normalizeSponsorSegments(dynamic data) {
  if (data is! List) throw const FormatException('Invalid segment response');
  final segments = <Map<String, int>>[];
  for (final item in data) {
    final pair = item is Map ? item['segment'] : null;
    if (pair is! List ||
        pair.length != 2 ||
        pair[0] is! num ||
        pair[1] is! num) {
      throw const FormatException('Invalid segment interval');
    }
    final start = pair[0] as num;
    final end = pair[1] as num;
    if (!start.isFinite || !end.isFinite)
      throw const FormatException('Non-finite interval');
    if (end <= start || end <= 0) continue;
    segments.add({
      'start': start.floor().clamp(0, 0x7fffffff),
      'end': end.ceil().clamp(0, 0x7fffffff),
    });
  }
  segments.sort((a, b) => a['start']!.compareTo(b['start']!));
  final merged = <Map<String, int>>[];
  for (final segment in segments) {
    if (segment['end']! <= segment['start']!) continue;
    if (merged.isNotEmpty && segment['start']! <= merged.last['end']!) {
      merged.last['end'] = segment['end']! > merged.last['end']!
          ? segment['end']!
          : merged.last['end']!;
    } else {
      merged.add({...segment});
    }
  }
  return merged;
}
