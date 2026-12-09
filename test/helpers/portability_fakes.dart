import 'dart:typed_data';

import 'package:musify/services/local_audio_data_source.dart';
import 'package:musify/services/local_audio_permission.dart';
import 'package:musify/utilities/song_source.dart';

Map<String, dynamic> syntheticLocal(
  String id, {
  String title = 'Song',
  String artist = 'Artist',
  String album = 'Album',
  String? filename,
}) => {
  'ytid': 'local:external:$id',
  'id': 'local:external:$id',
  'source': deviceLocalSource,
  'title': title,
  'artist': artist,
  'album': album,
  'duration': 180,
  'size': 1000,
  'displayName': filename ?? '$id.mp3',
  'folder': '/fake/$id',
  'localUri': 'content://media/external/audio/media/$id',
  'reconciliationKey': 'physical-$id',
  'missing': false,
};

class SyntheticAudioSource implements LocalAudioDataSource {
  int queries = 0;
  @override
  Future<int> androidSdkInt() async => 36;
  @override
  Future<List<LocalAudioRecord>> querySongs() async {
    queries++;
    return [];
  }

  @override
  Future<Uint8List?> queryArtwork(int mediaStoreId, {int size = 512}) async {
    queries++;
    return null;
  }
}

class SyntheticPermission implements LocalAudioPermissionGateway {
  @override
  Future<bool> isGranted(int sdk) async => true;
  @override
  Future<LocalAudioPermissionState> status(int sdk) async =>
      LocalAudioPermissionState.granted;
  @override
  Future<LocalAudioPermissionState> request(int sdk) async =>
      LocalAudioPermissionState.granted;
  @override
  Future<bool> openSettings() async => false;
}
