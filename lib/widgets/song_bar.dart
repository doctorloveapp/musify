/*
 *     Copyright (C) 2026 Valeri Gokadze
 *
 *     Musify is free software: you can redistribute it and/or modify
 *     it under the terms of the GNU General Public License as published by
 *     the Free Software Foundation, either version 3 of the License, or
 *     (at your option) any later version.
 *
 *     Musify is distributed in the hope that it will be useful,
 *     but WITHOUT ANY WARRANTY; without even the implied warranty of
 *     MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 *     GNU General Public License for more details.
 *
 *     You should have received a copy of the GNU General Public License
 *     along with this program.  If not, see <https://www.gnu.org/licenses/>.
 *
 *
 *     For more information about Musify, including how to contribute,
 *     please visit: https://github.com/gokadzev/Musify
 */

import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/foundation.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/extensions/l10n.dart';
import 'package:musify/main.dart';
import 'package:musify/services/artist_service.dart';
import 'package:musify/services/catalog_radio_action.dart';
import 'package:musify/services/common_services.dart';
import 'package:musify/services/mobile_artwork_cache.dart';
import 'package:musify/services/playlist_download_service.dart';
import 'package:musify/services/playlists_manager.dart';
import 'package:musify/services/router_service.dart';
import 'package:musify/services/settings_manager.dart';
import 'package:musify/services/song_album_service.dart';
import 'package:musify/services/song_radio_action.dart';
import 'package:musify/services/song_radio_service.dart';
import 'package:musify/utilities/artwork_provider.dart';
import 'package:musify/utilities/flutter_toast.dart';
import 'package:musify/utilities/formatter.dart';
import 'package:musify/utilities/media_duration.dart';
import 'package:musify/utilities/playlist_dialogs.dart';
import 'package:musify/utilities/song_source.dart';
import 'package:musify/widgets/cached_song_artwork.dart';
import 'package:musify/widgets/no_artwork_cube.dart';
import 'package:musify/widgets/now_playing/player_glass.dart';
import 'package:musify/widgets/overflow_menu_button.dart';
import 'package:musify/widgets/popup_menu_item.dart';
import 'package:musify/widgets/rename_song_dialog.dart';
import 'package:share_plus/share_plus.dart';

List<PopupMenuEntry<String>> _buildSongMenuItems({
  required BuildContext context,
  required ColorScheme colorScheme,
  required ValueListenable<bool> songLikeStatus,
  required ValueListenable<bool> songOfflineStatus,
  required ValueNotifier<bool> songDownloadStatus,
  required bool showQueueActions,
  required bool isDeviceLocal,
  bool isRecentSong = false,
  bool canRename = false,
  bool canRemove = false,
  String? removeMenuLabel,
  bool showGoToArtist = false,
  bool showSongRadio = false,
  bool showArtistRadio = false,
  bool showShareSong = false,
}) {
  final l10n = context.l10n!;
  final addToQueueText = l10n.addToQueue;
  final removeFromLikedSongsText = l10n.removeFromLikedSongs;
  final addToLikedSongsText = l10n.addToLikedSongs;
  final removeFromPlaylistText = removeMenuLabel ?? l10n.removeFromPlaylist;
  final addToPlaylistText = l10n.addToPlaylist;
  final removeFromRecentlyPlayedText = l10n.removeFromRecentlyPlayed;
  final removeOfflineText = l10n.removeOffline;
  final makeOfflineText = l10n.makeOffline;
  final renameSongText = l10n.renameSong;

  return [
    if (!isDeviceLocal)
      buildPopupMenuItem<String>(
        value: 'go_to_album',
        icon: FluentIcons.cd_16_regular,
        label: l10n.goToAlbum,
        colorScheme: colorScheme,
        wrapLabel: true,
      ),
    if (showGoToArtist)
      buildPopupMenuItem<String>(
        value: 'go_to_artist',
        icon: FluentIcons.person_24_regular,
        label: l10n.goToArtist,
        colorScheme: colorScheme,
        wrapLabel: true,
      ),
    if (showSongRadio)
      buildPopupMenuItem<String>(
        value: 'start_song_radio',
        icon: Icons.radio_outlined,
        label: l10n.startSongRadio,
        colorScheme: colorScheme,
        wrapLabel: true,
      ),
    if (showArtistRadio)
      buildPopupMenuItem<String>(
        value: 'start_artist_radio',
        icon: Icons.radio_outlined,
        label: l10n.startArtistRadio,
        colorScheme: colorScheme,
        wrapLabel: true,
      ),
    if (showQueueActions)
      buildPopupMenuItem<String>(
        value: 'add_to_queue',
        icon: FluentIcons.text_bullet_list_add_24_regular,
        label: addToQueueText,
        colorScheme: colorScheme,
        wrapLabel: true,
      ),
    if (isDeviceLocal || !offlineMode.value)
      PopupMenuItem<String>(
        value: 'like',
        child: ValueListenableBuilder<bool>(
          valueListenable: songLikeStatus,
          builder: (_, value, __) {
            return Row(
              children: [
                Icon(
                  _SongBarState.likeStatusToIconMapper[value],
                  color: colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    value ? removeFromLikedSongsText : addToLikedSongsText,
                    style: TextStyle(color: colorScheme.onSurface),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    if (canRename)
      buildPopupMenuItem<String>(
        value: 'rename',
        icon: FluentIcons.edit_24_regular,
        label: renameSongText,
        colorScheme: colorScheme,
        wrapLabel: true,
      ),
    if (canRemove)
      buildPopupMenuItem<String>(
        value: 'remove',
        icon: FluentIcons.delete_24_regular,
        label: removeFromPlaylistText,
        colorScheme: colorScheme,
        wrapLabel: true,
      ),
    if (isDeviceLocal || !offlineMode.value)
      buildPopupMenuItem<String>(
        value: 'add_to_playlist',
        icon: FluentIcons.album_add_24_regular,
        label: addToPlaylistText,
        colorScheme: colorScheme,
        wrapLabel: true,
      ),
    if (isRecentSong)
      buildPopupMenuItem<String>(
        value: 'remove_from_recents',
        icon: FluentIcons.delete_24_regular,
        label: removeFromRecentlyPlayedText,
        colorScheme: colorScheme,
        wrapLabel: true,
      ),
    if (!isDeviceLocal && (!offlineMode.value || songOfflineStatus.value))
      PopupMenuItem<String>(
        value: 'offline',
        child: ValueListenableBuilder<bool>(
          valueListenable: songOfflineStatus,
          builder: (_, value, __) {
            return Row(
              children: [
                Icon(
                  value
                      ? FluentIcons.cloud_dismiss_24_regular
                      : FluentIcons.cloud_arrow_down_24_regular,
                  color: colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    value ? removeOfflineText : makeOfflineText,
                    style: TextStyle(color: colorScheme.onSurface),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    if (showShareSong)
      buildPopupMenuItem<String>(
        value: 'share_song',
        icon: Icons.ios_share_rounded,
        label: l10n.shareSong,
        colorScheme: colorScheme,
        wrapLabel: true,
      ),
  ];
}

Future<void> _handleSongMenuAction({
  required BuildContext context,
  required String value,
  required dynamic song,
  required String ytid,
  required ValueNotifier<bool> songLikeStatus,
  required ValueNotifier<bool> songOfflineStatus,
  required ValueNotifier<bool> songDownloadStatus,
  VoidCallback? onRemove,
  FutureOr<void> Function()? onRename,
}) async {
  switch (value) {
    case 'go_to_artist':
      final artistName = song is Map
          ? (song['artist']?.toString().trim() ?? '')
          : '';
      if (artistName.isEmpty) return;
      unawaited(
        context.push(
          '${NavigationManager.searchPath}/artist/${Uri.encodeComponent(artistName)}',
          extra: {'title': artistName, 'ytid': artistName},
        ),
      );
      break;
    case 'add_to_queue':
      await audioHandler.addToQueue(song);
      showToast(
        context,
        context.l10n!.songAdded,
        duration: const Duration(seconds: 1),
      );
      break;
    case 'like':
      final newValue = !songLikeStatus.value;
      songLikeStatus.value = newValue;
      showToast(
        context,
        newValue
            ? context.l10n!.addedToLikedSongs
            : context.l10n!.removedFromLikedSongs,
        duration: const Duration(seconds: 1),
      );
      try {
        await updateSongLikeStatus(ytid, newValue, songData: song);
      } catch (e) {
        logger.log('Error updating song like status', error: e);
        songLikeStatus.value = !newValue;
      }
      break;
    case 'remove':
      onRemove?.call();
      break;
    case 'rename':
      await onRename?.call();
      break;
    case 'add_to_playlist':
      showAddToPlaylistDialog(context, song: song);
      break;
    case 'remove_from_recents':
      try {
        await removeFromRecentlyPlayed(ytid);
      } catch (e) {
        logger.log('Error removing from recently played', error: e);
      }
      break;
    case 'offline':
      await _toggleSongOfflineStatus(
        context,
        song,
        ytid,
        songOfflineStatus,
        songDownloadStatus,
      );
      break;
  }
}

Future<void> _toggleSongOfflineStatus(
  BuildContext context,
  dynamic song,
  String ytid,
  ValueNotifier<bool> songOfflineStatus,
  ValueNotifier<bool> songDownloadStatus,
) async {
  final originalValue = songOfflineStatus.value;

  try {
    final bool success;
    if (originalValue) {
      success = await OfflinePlaylistService().removeSongFromOfflineAndResync(
        ytid,
      );
      if (success && context.mounted) {
        showToast(context, context.l10n!.songRemovedFromOffline);
      }
    } else {
      songDownloadStatus.value = true;
      success = await makeSongOffline(song);
      if (success && context.mounted) {
        showToast(context, context.l10n!.songAddedToOffline);
      }
      songDownloadStatus.value = false;
    }

    if (!success) {
      songOfflineStatus.value = originalValue;
    }
  } catch (e) {
    songDownloadStatus.value = false;
    songOfflineStatus.value = originalValue;
    logger.log('Error toggling offline status', error: e);
    if (context.mounted) {
      showToast(context, context.l10n!.error);
    }
  }
}

/// Shared list/player menu. Player has no implicit removal or rename context.
class SongMenuButton extends StatefulWidget {
  const SongMenuButton({
    super.key,
    required this.song,
    this.player = false,
    this.showQueueActions = true,
    this.isRecentSong = false,
    this.onRemove,
    this.onRename,
    this.removeMenuLabel,
    this.likeStatus,
    this.offlineStatus,
    this.downloadStatus,
    this.isCurrent,
    this.albumService,
    this.albumLoader,
    this.radioService,
    this.onArtistRadio,
  });
  final Map song;
  final bool player, showQueueActions, isRecentSong;
  final VoidCallback? onRemove;
  final FutureOr<void> Function()? onRename;
  final String? removeMenuLabel;
  final ValueNotifier<bool>? likeStatus, offlineStatus, downloadStatus;
  final bool Function()? isCurrent;
  final SongAlbumService? albumService;
  final Future<Map<String, dynamic>?> Function(String)? albumLoader;
  final SongRadioService? radioService;
  final Future<void> Function(BuildContext, Map)? onArtistRadio;
  @override
  State<SongMenuButton> createState() => _SongMenuButtonState();
}

class _SongMenuButtonState extends State<SongMenuButton> {
  late final _like =
      widget.likeStatus ?? ValueNotifier(isSongAlreadyLiked(_id));
  late final _offline =
      widget.offlineStatus ?? ValueNotifier(isSongAlreadyOffline(_id));
  late final _download = widget.downloadStatus ?? ValueNotifier(false);
  String get _id => songIdentity(widget.song) ?? '';
  bool _openingAlbum = false;
  bool _openingRadio = false;
  @override
  void initState() {
    super.initState();
    if (widget.likeStatus == null) userLikedSongsList.addListener(_sync);
    if (widget.offlineStatus == null) userOfflineSongs.addListener(_sync);
  }

  void _sync() {
    _like.value = isSongAlreadyLiked(_id);
    _offline.value = isSongAlreadyOffline(_id);
  }

  @override
  void dispose() {
    userLikedSongsList.removeListener(_sync);
    userOfflineSongs.removeListener(_sync);
    if (widget.likeStatus == null) _like.dispose();
    if (widget.offlineStatus == null) _offline.dispose();
    if (widget.downloadStatus == null) _download.dispose();
    super.dispose();
  }

  bool _valid(String id) =>
      mounted &&
      _id == id &&
      (widget.isCurrent?.call() ?? true) &&
      (ModalRoute.of(context)?.isCurrent ?? true);

  Future<void> _select(String value) async {
    if (!mounted) return;
    if (value == 'share_song') {
      if (!widget.player ||
          SongAlbumService.isLocalTrack(widget.song) ||
          !RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(_id))
        return;
      final box = context.findRenderObject() as RenderBox?;
      try {
        await SharePlus.instance.share(
          ShareParams(
            text: 'https://www.youtube.com/watch?v=$_id',
            sharePositionOrigin: box == null
                ? null
                : box.localToGlobal(Offset.zero) & box.size,
          ),
        );
      } catch (_) {
        if (mounted) showToast(context, context.l10n!.error);
      }
      return;
    }
    if (value == 'start_artist_radio') {
      if (_openingRadio) return;
      _openingRadio = true;
      try {
        await (widget.onArtistRadio ??
            (context, song) =>
                startArtistRadio(context, song: song))(context, widget.song);
      } finally {
        _openingRadio = false;
      }
      return;
    }
    if (value == 'start_song_radio') {
      if (_openingRadio) return;
      _openingRadio = true;
      try {
        await startRadioFromSong(
          context,
          widget.song,
          fromPlayer: widget.player,
          isCurrent: widget.isCurrent,
          service: widget.radioService,
        );
      } finally {
        _openingRadio = false;
      }
      return;
    }
    if (value == 'go_to_album') {
      if (_openingAlbum || SongAlbumService.isLocalTrack(widget.song)) return;
      final id = _id;
      _openingAlbum = true;
      try {
        final albumId = offlineMode.value
            ? null
            : await (widget.albumService ?? SongAlbumService.instance).resolve(
                widget.song,
              );
        if (!_valid(id)) return;
        final album = albumId == null
            ? null
            : await (widget.albumService ?? SongAlbumService.instance)
                  .loadAlbum(albumId, widget.albumLoader ?? getArtistAlbum);
        if (!_valid(id)) return;
        if (albumId == null || album == null) {
          showToast(context, context.l10n!.albumUnavailable);
          return;
        }
        final router = GoRouter.of(context);
        final path = NavigationManager.albumPath(context, albumId);
        if (widget.player) Navigator.of(context).pop();
        unawaited(router.push(path, extra: album));
      } catch (_) {
        if (_valid(id)) showToast(context, context.l10n!.albumUnavailable);
      } finally {
        _openingAlbum = false;
      }
      return;
    }
    if (value == 'go_to_artist' && widget.player) {
      final artist = widget.song['artist']?.toString().trim() ?? '';
      if (artist.isEmpty) return;
      final router = GoRouter.of(context);
      final path = NavigationManager.artistPath(context, artist);
      Navigator.of(context).pop();
      unawaited(router.push(path, extra: {'title': artist, 'ytid': artist}));
      return;
    }
    await _handleSongMenuAction(
      context: context,
      value: value,
      song: widget.song,
      ytid: _id,
      songLikeStatus: _like,
      songOfflineStatus: _offline,
      songDownloadStatus: _download,
      onRemove: widget.onRemove,
      onRename: widget.onRename,
    );
  }

  List<PopupMenuEntry<String>> _items(BuildContext context) =>
      _buildSongMenuItems(
        context: context,
        colorScheme: Theme.of(context).colorScheme,
        songLikeStatus: _like,
        songOfflineStatus: _offline,
        songDownloadStatus: _download,
        showQueueActions: widget.showQueueActions,
        showShareSong:
            widget.player &&
            !SongAlbumService.isLocalTrack(widget.song) &&
            RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(_id),
        showSongRadio: canStartSongRadio(widget.song),
        showArtistRadio:
            canStartSongRadio(widget.song) &&
            (widget.song['artist']?.toString().trim().isNotEmpty ?? false),
        isDeviceLocal: SongAlbumService.isLocalTrack(widget.song),
        isRecentSong: !widget.player && widget.isRecentSong,
        canRename: !widget.player && widget.onRename != null,
        canRemove: !widget.player && widget.onRemove != null,
        removeMenuLabel: widget.removeMenuLabel,
        showGoToArtist:
            !SongAlbumService.isLocalTrack(widget.song) &&
            (widget.song['artist']?.toString().trim().isNotEmpty ?? false),
      );

  @override
  Widget build(BuildContext context) {
    if (!widget.player)
      return OverflowMenuButton<String>(
        onSelected: _select,
        itemBuilder: _items,
      );
    return PlayerGlassButton(
      tooltip: MaterialLocalizations.of(context).showMenuTooltip,
      icon: FluentIcons.more_vertical_24_regular,
      onPressed: () async {
        final box = context.findRenderObject() as RenderBox;
        final overlay =
            Navigator.of(context).overlay!.context.findRenderObject()
                as RenderBox;
        final rect =
            box.localToGlobal(Offset.zero, ancestor: overlay) & box.size;
        final value = await showMenu<String>(
          context: context,
          position: RelativeRect.fromRect(rect, Offset.zero & overlay.size),
          items: _items(context),
        );
        if (value != null && mounted) await _select(value);
      },
    );
  }
}

class SongBar extends StatefulWidget {
  const SongBar(
    this.song,
    this.clearPlaylist, {
    this.backgroundColor,
    this.showMusicDuration = false,
    this.onPlay,
    this.isRecentSong,
    this.onRemove,
    this.removeMenuLabel,
    this.borderRadius = BorderRadius.zero,
    this.isFromLikedSongs = false,
    this.showQueueActions = true,
    this.showPlayTime = false,
    this.playlistId,
    this.onRenamed,
    this.rank,
    this.playCount,
    this.barPadding,
    this.isActive = false,
    this.preloadArtwork = false,
    bool? useResolvedArtwork,
    super.key,
  }) : useResolvedArtwork = useResolvedArtwork ?? true;

  final dynamic song;
  final bool clearPlaylist;
  final Color? backgroundColor;
  final VoidCallback? onRemove;
  final String? removeMenuLabel;
  final VoidCallback? onPlay;
  final bool? isRecentSong;
  final bool showMusicDuration;
  final bool showPlayTime;
  final BorderRadius borderRadius;
  final bool isFromLikedSongs;
  final bool showQueueActions;
  final String? playlistId;
  final VoidCallback? onRenamed;
  final EdgeInsetsGeometry? barPadding;
  final bool isActive;
  final bool useResolvedArtwork;
  final bool preloadArtwork;
  final int? rank;

  /// Play count to show next to the artist, e.g. `1.2B`. Presentation only,
  /// like [rank]: it belongs to where the song is listed, not to the song.
  final String? playCount;

  @override
  State<SongBar> createState() => _SongBarState();
}

class _SongBarState extends State<SongBar> {
  static const likeStatusToIconMapper = {
    true: FluentIcons.heart_off_24_regular,
    false: FluentIcons.heart_24_regular,
  };

  late final ValueNotifier<bool> _songLikeStatus;
  late final ValueNotifier<bool> _songOfflineStatus;
  late final ValueNotifier<bool> _songDownloadStatus;
  late String _songTitle;
  late String _songArtist;
  late String? _artworkPath;
  late String _lowResImageUrl;
  late final String _ytid;

  @override
  void initState() {
    super.initState();

    // Cache frequently accessed values
    _songTitle = widget.song['title'] ?? '';
    _songArtist = widget.song['artist']?.toString() ?? '';
    _artworkPath = _firstNonEmptyString([
      widget.song['artworkPath'],
      widget.song['artWorkPath'],
    ]);
    _lowResImageUrl =
        _firstNonEmptyString([
          widget.song['lowResImage'],
          widget.song['image'],
          widget.song['highResImage'],
        ]) ??
        '';
    _ytid = widget.song['ytid'] ?? '';

    // Initialize ValueNotifiers only once
    _songLikeStatus = ValueNotifier(isSongAlreadyLiked(_ytid));
    final isOffline = isSongAlreadyOffline(_ytid);
    _artworkPath = _effectiveArtworkPath();
    _songOfflineStatus = ValueNotifier(isOffline);
    _songDownloadStatus = ValueNotifier(false);
    userLikedSongsList.addListener(_syncLikeStatus);
    userOfflineSongs.addListener(_syncOfflineStatus);
  }

  void _syncLikeStatus() {
    final newStatus = isSongAlreadyLiked(_ytid);
    if (_songLikeStatus.value != newStatus) {
      _songLikeStatus.value = newStatus;
    }
  }

  String? _effectiveArtworkPath() {
    final own = _firstNonEmptyString([
      widget.song['artworkPath'],
      widget.song['artWorkPath'],
    ]);
    if (own != null && !own.startsWith('http')) return own;
    if (isSongAlreadyOffline(_ytid)) {
      return _firstNonEmptyString([
        getOfflineSongByYtid(_ytid)['artworkPath'],
        own,
      ]);
    }
    return own;
  }

  void _syncOfflineStatus() {
    final newStatus = isSongAlreadyOffline(_ytid);
    final artwork = _effectiveArtworkPath();
    if (_artworkPath != artwork && mounted)
      setState(() => _artworkPath = artwork);
    if (_songOfflineStatus.value != newStatus) {
      _songOfflineStatus.value = newStatus;
    }
  }

  @override
  void didUpdateWidget(SongBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    _artworkPath = _effectiveArtworkPath();
    _lowResImageUrl =
        _firstNonEmptyString([
          widget.song['lowResImage'],
          widget.song['image'],
          widget.song['highResImage'],
        ]) ??
        '';

    // Update cached title and artist if they changed
    final newTitle = widget.song['title'] ?? '';
    final newArtist = widget.song['artist']?.toString() ?? '';

    if (_songTitle != newTitle || _songArtist != newArtist) {
      setState(() {
        _songTitle = newTitle;
        _songArtist = newArtist;
      });
    }
  }

  @override
  void dispose() {
    userLikedSongsList.removeListener(_syncLikeStatus);
    userOfflineSongs.removeListener(_syncOfflineStatus);
    _songLikeStatus.dispose();
    _songOfflineStatus.dispose();
    _songDownloadStatus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    // Either the local listening count, or a play count supplied by the
    // caller. Never read off the song itself: the same map travels into the
    // queue, where the artist page counter has no meaning.
    final plays = widget.showPlayTime
        ? _listeningCountLabel()
        : widget.playCount;

    return Material(
      color: widget.isActive
          ? colorScheme.primaryContainer.withValues(alpha: 0.7)
          : widget.backgroundColor ?? colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: widget.borderRadius,
        side: widget.isActive
            ? BorderSide(color: colorScheme.primary, width: 1.4)
            : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _handleSongTap,
        child: Padding(
          padding:
              widget.barPadding ??
              const EdgeInsetsDirectional.symmetric(
                vertical: 10,
                horizontal: 12,
              ),
          child: Row(
            children: [
              if (widget.rank != null) ...[
                SizedBox(
                  width: 28,
                  child: Text(
                    '${widget.rank}',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: colorScheme.primary,
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
              ],

              _buildAlbumArt(colorScheme),
              const SizedBox(width: 14),

              Expanded(
                child: _SongInfo(
                  title: _songTitle,
                  artist:
                      isDeviceLocalSong(widget.song) &&
                          widget.song['missing'] == true
                      ? '$_songArtist · ${context.l10n!.portableNeedsRelink}'
                      : _songArtist,
                  plays: plays,
                  colorScheme: colorScheme,
                  isActive: widget.isActive,
                ),
              ),

              SongMenuButton(
                key: ValueKey(_ytid),
                song: widget.song,
                likeStatus: _songLikeStatus,
                offlineStatus: _songOfflineStatus,
                downloadStatus: _songDownloadStatus,
                showQueueActions: widget.showQueueActions,
                isRecentSong: widget.isRecentSong == true,
                onRemove: widget.onRemove,
                removeMenuLabel: widget.removeMenuLabel,
                onRename: widget.isFromLikedSongs || widget.playlistId != null
                    ? () => _handleRenameSong(context)
                    : null,
              ),
            ],
          ),
        ),
      ),
    );
  }

  String? _listeningCountLabel() {
    final count = widget.song['listeningCount'];
    final plays = count is int
        ? count
        : int.tryParse(count?.toString() ?? '') ?? 0;
    return plays > 0 ? '$plays' : null;
  }

  void _handleSongTap() {
    if (isDeviceLocalSong(widget.song) && widget.song['missing'] == true) {
      showToast(context, context.l10n!.portableNeedsRelink);
      return;
    }
    if (widget.onPlay != null) {
      widget.onPlay!();
      return;
    }

    if (widget.clearPlaylist) {
      audioHandler.addPlaylistToQueue([widget.song], replace: true);
    } else {
      audioHandler.playSong(widget.song);
    }
  }

  Widget _buildAlbumArt(ColorScheme colorScheme) {
    const size = 52.0;
    final isDurationAvailable =
        widget.showMusicDuration && widget.song['duration'] != null;

    Widget image(Uri? resolved, {bool immersive = false}) => _ArtworkDisplay(
      lowResImageUrl: resolved?.toString() ?? _lowResImageUrl,
      fallbackImageUrl: resolved == null ? null : _lowResImageUrl,
      useMobileCache: immersive,
      artworkPath: _artworkPath,
      size: size,
      isDurationAvailable: isDurationAvailable,
      colorScheme: colorScheme,
      offlineStatus: _songOfflineStatus,
      likeStatus: _songLikeStatus,
      duration: widget.song['duration'],
    );

    return ValueListenableBuilder<bool>(
      valueListenable: _songDownloadStatus,
      builder: (context, isDownloading, _) => Stack(
        alignment: Alignment.center,
        children: [
          if (widget.useResolvedArtwork &&
              !(songIdentity(widget.song)?.startsWith('local:') ?? false) &&
              !(_artworkPath != null && !_artworkPath!.startsWith('http')))
            ValueListenableBuilder<bool>(
              valueListenable: immersivePlayerEnabled,
              builder: (_, enabled, __) => !enabled
                  ? image(null)
                  : ValueListenableBuilder<bool>(
                      valueListenable: offlineMode,
                      builder: (_, offline, __) => CachedSongArtwork(
                        resolveIfMissing: !offline,
                        preloadOutsideViewport: widget.preloadArtwork,
                        online: !offline,
                        loadingBuilder: (_) => const NullArtworkWidget(
                          size: size,
                          iconSize: 24,
                          borderRadius: 10,
                        ),
                        metadata: MediaItem(
                          id: _ytid,
                          title: _songTitle,
                          artist: _songArtist,
                          album: widget.song['album']?.toString(),
                          duration: readMediaDuration(widget.song['duration']),
                          artUri: Uri.tryParse(
                            widget.song['highResImage']?.toString() ??
                                _lowResImageUrl,
                          ),
                          extras: {
                            'ytid': _ytid,
                            'albumId': widget.song['albumId'],
                            'source': widget.song['source'],
                            'isLive': widget.song['isLive'],
                            'customArtwork': widget.song['customArtwork'],
                            'isRadio': widget.song['isRadio'],
                          },
                        ),
                        builder: (_, selected) =>
                            image(selected, immersive: true),
                      ),
                    ),
            )
          else
            image(null),
          if (isDownloading)
            Positioned.fill(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: ColoredBox(
                  color: colorScheme.scrim.withValues(alpha: 0.42),
                  child: Center(
                    child: Material(
                      color: colorScheme.primaryContainer,
                      elevation: 2,
                      shape: const CircleBorder(),
                      child: Padding(
                        padding: const EdgeInsets.all(7),
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.5,
                            color: colorScheme.onPrimaryContainer,
                            backgroundColor: colorScheme.primaryContainer,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (widget.isActive && !isDownloading)
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colorScheme.scrim.withValues(alpha: 0.34),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  FluentIcons.play_20_filled,
                  color: colorScheme.primaryContainer,
                  size: 24,
                ),
              ),
            ),
        ],
      ),
    );
  }

  void _handleRenameSong(BuildContext context) {
    showDialog(
      context: context,
      builder: (context) => RenameSongDialog(
        currentTitle: _songTitle,
        currentArtist: _songArtist,
        onRename: (newTitle, newArtist) {
          _renameSong(newTitle, newArtist, context);
        },
      ),
    );
  }

  Future<void> _renameSong(
    String newTitle,
    String newArtist,
    BuildContext context,
  ) async {
    try {
      if (widget.isFromLikedSongs) {
        await renameSongInLikedSongs(_ytid, newTitle, newArtist);
        widget.song['title'] = newTitle;
        widget.song['artist'] = newArtist;
        if (context.mounted) {
          setState(() {
            _songTitle = newTitle;
            _songArtist = newArtist;
          });
          showToast(context, context.l10n!.settingChangedMsg);
        }
      } else if (widget.playlistId != null) {
        await renameSongInPlaylist(
          widget.playlistId,
          _ytid,
          newTitle,
          newArtist,
        );
        widget.song['title'] = newTitle;
        widget.song['artist'] = newArtist;
        if (context.mounted) {
          setState(() {
            _songTitle = newTitle;
            _songArtist = newArtist;
          });
          showToast(context, context.l10n!.settingChangedMsg);
          widget.onRenamed?.call();
        }
      }
    } catch (e, stackTrace) {
      logger.log('Error renaming song', error: e, stackTrace: stackTrace);
      if (context.mounted) {
        showToast(context, context.l10n!.error);
      }
    }
  }
}

class _SongInfo extends StatelessWidget {
  const _SongInfo({
    required this.title,
    required this.artist,
    this.plays,
    required this.colorScheme,
    required this.isActive,
  });

  final String title;
  final String artist;
  final String? plays;
  final ColorScheme colorScheme;
  final bool isActive;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          title,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontWeight: isActive ? FontWeight.w800 : FontWeight.w600,
            fontSize: 15,
            color: isActive ? colorScheme.primary : colorScheme.onSurface,
          ),
        ),
        const SizedBox(height: 2),
        Row(
          children: [
            Flexible(
              child: Text(
                artist,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: FontWeight.w400,
                  fontSize: 13,
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            if (plays != null && plays!.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  '•',
                  style: TextStyle(
                    fontSize: 13,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              Icon(
                FluentIcons.headphones_20_filled,
                size: 12,
                color: colorScheme.primary,
              ),
              const SizedBox(width: 3),
              Text(
                plays!,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: colorScheme.primary,
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

String? _firstNonEmptyString(Iterable<Object?> values) {
  for (final value in values) {
    final stringValue = value?.toString().trim();
    if (stringValue != null && stringValue.isNotEmpty) return stringValue;
  }
  return null;
}

class _OfflineArtwork extends StatelessWidget {
  const _OfflineArtwork({
    required this.artworkPath,
    required this.size,
    required this.colorScheme,
  });

  final String artworkPath;
  final double size;
  final ColorScheme colorScheme;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Stack(
          children: [
            Image.file(
              File(artworkPath),
              width: size,
              height: size,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) =>
                  NullArtworkWidget(iconSize: 30, size: size),
            ),
            Positioned(
              top: 3,
              right: 3,
              child: Container(
                width: 20,
                height: 20,
                decoration: BoxDecoration(
                  color: colorScheme.tertiaryContainer,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  FluentIcons.cloud_off_24_filled,
                  size: 11,
                  color: colorScheme.onTertiaryContainer,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _OnlineArtwork extends StatelessWidget {
  const _OnlineArtwork({
    required this.lowResImageUrl,
    required this.size,
    required this.isDurationAvailable,
    required this.colorScheme,
    required this.duration,
    required this.isOffline,
    required this.isLiked,
    this.fallbackImageUrl,
    this.useMobileCache = false,
  });

  final String lowResImageUrl;
  final String? fallbackImageUrl;
  final bool useMobileCache;
  final double size;
  final bool isDurationAvailable;
  final ColorScheme colorScheme;
  final dynamic duration;
  final bool isOffline;
  final bool isLiked;

  @override
  Widget build(BuildContext context) {
    if (lowResImageUrl.isNotEmpty && !lowResImageUrl.startsWith('http')) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Image(
          image: ArtworkProvider.get(lowResImageUrl),
          width: size,
          height: size,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => SizedBox(
            width: size,
            height: size,
            child: const Icon(Icons.music_note),
          ),
        ),
      );
    }
    final isImageSmall = lowResImageUrl.contains('default.jpg');

    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: <Widget>[
          CachedNetworkImage(
            imageUrl: lowResImageUrl,
            cacheManager: useMobileCache ? MobileArtworkCache.instance : null,
            maxWidthDiskCache: useMobileCache ? 256 : null,
            maxHeightDiskCache: useMobileCache ? 256 : null,
            fadeInDuration: useMobileCache
                ? Duration.zero
                : const Duration(milliseconds: 500),
            fadeOutDuration: useMobileCache
                ? Duration.zero
                : const Duration(milliseconds: 1000),
            width: size,
            height: size,
            fit: BoxFit.cover,
            memCacheWidth: useMobileCache ? 160 : 256,
            memCacheHeight: useMobileCache ? 160 : 256,
            imageBuilder: (context, imageProvider) => ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Stack(
                children: [
                  Image(
                    image: imageProvider,
                    fit: isImageSmall ? BoxFit.fill : BoxFit.cover,
                    width: size,
                    height: size,
                    centerSlice: isImageSmall
                        ? const Rect.fromLTRB(1, 1, 1, 1)
                        : null,
                  ),
                  if (isOffline)
                    Positioned(
                      top: 3,
                      right: 3,
                      child: Container(
                        width: 20,
                        height: 20,
                        decoration: BoxDecoration(
                          color: colorScheme.tertiaryContainer,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          FluentIcons.cloud_off_24_filled,
                          size: 11,
                          color: colorScheme.onTertiaryContainer,
                        ),
                      ),
                    )
                  else if (isLiked)
                    Positioned(
                      top: 3,
                      right: 3,
                      child: Container(
                        width: 20,
                        height: 20,
                        decoration: BoxDecoration(
                          color: colorScheme.primaryContainer,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          FluentIcons.heart_24_filled,
                          size: 11,
                          color: colorScheme.onPrimaryContainer,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            errorWidget: (context, url, error) =>
                fallbackImageUrl != null && fallbackImageUrl != lowResImageUrl
                ? CachedNetworkImage(
                    imageUrl: fallbackImageUrl!,
                    cacheManager: useMobileCache
                        ? MobileArtworkCache.instance
                        : null,
                    maxWidthDiskCache: useMobileCache ? 256 : null,
                    maxHeightDiskCache: useMobileCache ? 256 : null,
                    memCacheWidth: useMobileCache ? 160 : null,
                    memCacheHeight: useMobileCache ? 160 : null,
                    fadeInDuration: useMobileCache
                        ? Duration.zero
                        : const Duration(milliseconds: 500),
                    fadeOutDuration: useMobileCache
                        ? Duration.zero
                        : const Duration(milliseconds: 1000),
                    width: size,
                    height: size,
                    fit: BoxFit.cover,
                    errorWidget: (_, __, ___) =>
                        NullArtworkWidget(iconSize: 30, size: size),
                  )
                : NullArtworkWidget(iconSize: 30, size: size),
          ),
          if (isDurationAvailable && !isOffline)
            Positioned(
              bottom: 4,
              right: 4,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerHighest.withValues(
                    alpha: 0.85,
                  ),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  formatDuration(duration),
                  style: TextStyle(
                    color: colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                    fontSize: 11,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ArtworkDisplay extends StatelessWidget {
  const _ArtworkDisplay({
    required this.lowResImageUrl,
    required this.artworkPath,
    required this.size,
    required this.isDurationAvailable,
    required this.colorScheme,
    required this.offlineStatus,
    required this.likeStatus,
    required this.duration,
    this.fallbackImageUrl,
    this.useMobileCache = false,
  });

  final String lowResImageUrl;
  final String? fallbackImageUrl;
  final bool useMobileCache;
  final String? artworkPath;
  final double size;
  final bool isDurationAvailable;
  final ColorScheme colorScheme;
  final ValueListenable<bool> offlineStatus;
  final ValueListenable<bool> likeStatus;
  final dynamic duration;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: offlineStatus,
      builder: (_, isOffline, __) {
        if (isOffline && artworkPath != null) {
          return _OfflineArtwork(
            artworkPath: artworkPath!,
            size: size,
            colorScheme: colorScheme,
          );
        }

        return ValueListenableBuilder<bool>(
          valueListenable: likeStatus,
          builder: (_, isLiked, __) {
            return _OnlineArtwork(
              lowResImageUrl: lowResImageUrl,
              fallbackImageUrl: fallbackImageUrl,
              useMobileCache: useMobileCache,
              size: size,
              isDurationAvailable: isDurationAvailable,
              colorScheme: colorScheme,
              duration: duration,
              isOffline: isOffline,
              isLiked: isLiked,
            );
          },
        );
      },
    );
  }
}
