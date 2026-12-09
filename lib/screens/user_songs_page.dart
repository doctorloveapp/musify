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

import 'package:audio_service/audio_service.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/constants/app_constants.dart';
import 'package:musify/extensions/l10n.dart';
import 'package:musify/main.dart' show logger, audioHandler;
import 'package:musify/screens/playlist_reorder_page.dart';
import 'package:musify/services/common_services.dart';
import 'package:musify/services/data_manager.dart';
import 'package:musify/services/local_audio_service.dart';
import 'package:musify/services/playlist_sharing.dart';
import 'package:musify/services/settings_manager.dart';
import 'package:musify/utilities/app_utils.dart';
import 'package:musify/utilities/collection_duration.dart';
import 'package:musify/utilities/flutter_toast.dart';
import 'package:musify/utilities/mediaitem.dart';
import 'package:musify/utilities/playlist_utils.dart';
import 'package:musify/utilities/song_filtering.dart';
import 'package:musify/utilities/song_source.dart';
import 'package:musify/widgets/collection_playback_actions.dart';
import 'package:musify/widgets/confirmation_dialog.dart';
import 'package:musify/widgets/mini_player_bottom_space.dart';
import 'package:musify/widgets/playlist_hero_artwork.dart';
import 'package:musify/widgets/playlist_page/empty_playlist_state.dart';
import 'package:musify/widgets/playlist_page/playlist_header.dart';
import 'package:musify/widgets/playlist_page/playlist_sliver_app_bar.dart';
import 'package:musify/widgets/playlist_page/search_bar_section.dart';
import 'package:musify/widgets/song_bar.dart';
import 'package:musify/widgets/sort_chips.dart';

enum OfflineSortType { default_, title, artist, dateAdded }

class UserSongsPage extends StatefulWidget {
  const UserSongsPage({super.key, required this.page});

  final String page;

  @override
  State<UserSongsPage> createState() => _UserSongsPageState();
}

class _UserSongsPageState extends State<UserSongsPage> {
  final ValueNotifier<String> _searchQueryNotifier = ValueNotifier('');
  late final TextEditingController _searchController;
  late final FocusNode _searchFocusNode;

  ValueListenable<List> get _songsListenable => switch (widget.page) {
    'liked' => userLikedSongsList,
    'offline' => userOfflineSongs,
    'local' => localAudioService.localSongs,
    _ => userRecentlyPlayed,
  };

  List get _songs => _songsListenable.value;

  List _getDisplayList(List songsList) {
    var list = filterSongsByQuery(songsList, _searchQueryNotifier.value);
    if (widget.page == 'offline') {
      list = _sortOfflineSongsLocal(list, _getCurrentOfflineSortType());
    }
    return list;
  }

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController();
    _searchFocusNode = FocusNode();
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocusNode.dispose();
    _searchQueryNotifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final title = getTitle(widget.page, context);
    final icon = getIcon(widget.page);
    final isOfflineSongs = title == context.l10n!.offlineSongs;

    return Scaffold(
      body: Padding(
        padding: commonSingleChildScrollViewPadding,
        child: ValueListenableBuilder(
          valueListenable: _songsListenable,
          builder: (_, songsList, __) => _buildCustomScrollView(
            title,
            icon,
            songsList.length,
            isOfflineSongs,
          ),
        ),
      ),
    );
  }

  OfflineSortType _getCurrentOfflineSortType() {
    return OfflineSortType.values.firstWhere(
      (e) => e.name == offlineSortSetting,
      orElse: () => OfflineSortType.default_,
    );
  }

  Widget _buildCustomScrollView(
    String title,
    IconData icon,
    int songsLength,
    bool isOfflineSongs,
  ) {
    return CustomScrollView(
      slivers: [
        PlaylistSliverAppBar(
          title: title,
          artwork: PlaylistHeroArtwork({'title': title}, cubeIcon: icon),
        ),
        SliverToBoxAdapter(
          child: _buildHeaderSection(title, icon, songsLength, isOfflineSongs),
        ),
        buildSongList(title),
        if (songsLength == 0)
          SliverToBoxAdapter(
            child: SizedBox(
              height:
                  MediaQuery.sizeOf(context).width >
                      MediaQuery.sizeOf(context).height
                  ? 320
                  : 280,
            ),
          ),
        const SliverMiniPlayerBottomSpace(),
      ],
    );
  }

  String getTitle(String page, BuildContext context) {
    return switch (page) {
      'liked' => context.l10n!.likedSongs,
      'offline' => context.l10n!.offlineSongs,
      'recents' => context.l10n!.recentlyPlayed,
      'local' => context.l10n!.importedSongs,
      _ => context.l10n!.playlist,
    };
  }

  IconData getIcon(String page) {
    return switch (page) {
      'liked' => FluentIcons.heart_24_regular,
      'offline' => FluentIcons.cloud_off_24_regular,
      'recents' => FluentIcons.history_24_regular,
      'local' => FluentIcons.music_note_2_24_regular,
      _ => FluentIcons.heart_24_regular,
    };
  }

  Widget _buildHeaderSection(
    String title,
    IconData icon,
    int songsLength,
    bool isOfflineSongs,
  ) {
    final colorScheme = Theme.of(context).colorScheme;
    final isRecentlyPlayed = title == context.l10n!.recentlyPlayed;
    final isLikedSongs = widget.page == 'liked';

    return Column(
      children: [
        PlaylistHeader(
          title: title,
          songsLength: songsLength,
          showTitle: false,
          totalDuration: isLikedSongs
              ? collectionDuration(_songs)
              : Duration.zero,
        ),
        if (songsLength > 0) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: CollectionPlaybackActions(
              playLabel: context.l10n!.play,
              shuffleLabel: context.l10n!.shuffle,
              shareTooltip: context.l10n!.share,
              onShare: isLikedSongs ? () => _shareLikedSongs(title) : null,
              editTooltip: context.l10n!.orderSongs,
              onEdit: isLikedSongs
                  ? () => Navigator.of(context).push<void>(
                      MaterialPageRoute(
                        builder: (_) => const PlaylistReorderPage.favorites(),
                      ),
                    )
                  : null,
              onPlay: () {
                final songsList = _songs;
                var sortedList = songsList;
                if (isOfflineSongs) {
                  sortedList = _sortOfflineSongsLocal(
                    songsList,
                    _getCurrentOfflineSortType(),
                  );
                }
                final playlist = {
                  'ytid': '',
                  'title': title,
                  'source': 'user-created',
                  'list': sortedList,
                };
                audioHandler.playPlaylistSong(playlist: playlist, songIndex: 0);
              },
              onShuffle: () async {
                final songs = _songs;
                if (songs.isEmpty) return;
                final shuffled = List<Map>.from(songs.whereType<Map>())
                  ..shuffle();
                await audioHandler.addPlaylistToQueue(
                  shuffled,
                  replace: true,
                  startIndex: 0,
                );
              },
            ),
          ),
          if (isRecentlyPlayed) ...[
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [_buildClearRecentsButton(colorScheme.primary)],
            ),
          ],
        ],
        if (isOfflineSongs && songsLength > 1) ...[
          const SizedBox(height: 20),
          SortChips<OfflineSortType>(
            currentSortType: _getCurrentOfflineSortType(),
            sortTypes: OfflineSortType.values,
            sortTypeToString: _getSortTypeDisplayText,
            onSelected: (type) {
              setState(() {
                addOrUpdateData<String>(
                  'settings',
                  'offlineSortType',
                  type.name,
                );
                offlineSortSetting = type.name;
              });
            },
          ),
        ],
        if (songsLength > 0) ...[
          const SizedBox(height: 16),
          SearchBarSection(
            controller: _searchController,
            focusNode: _searchFocusNode,
            onSearchChanged: (value) => _searchQueryNotifier.value = value,
            labelText: context.l10n!.search,
          ),
        ],
        const SizedBox(height: 16),
      ],
    );
  }

  Future<void> _shareLikedSongs(String title) async {
    try {
      final shared = await PlaylistSharingService.shareSongCollectionCsv(
        title: title,
        songs: _songs.whereType<Map>(),
        shareText: 'Musify · $title',
      );
      if (!shared && mounted) showToast(context, context.l10n!.error);
    } catch (error, stackTrace) {
      logger.log(
        'Error sharing liked songs',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) showToast(context, context.l10n!.error);
    }
  }

  Widget _buildClearRecentsButton(Color primaryColor) {
    return IconButton.filledTonal(
      icon: Icon(FluentIcons.delete_24_regular, color: primaryColor),
      iconSize: 24,
      onPressed: () {
        showDialog(
          context: context,
          builder: (BuildContext context) {
            return ConfirmationDialog(
              confirmationMessage: context.l10n!.clearRecentlyPlayedQuestion,
              submitMessage: context.l10n!.clear,
              isDangerous: true,
              onCancel: () => Navigator.pop(context),
              onSubmit: () {
                Navigator.pop(context);
                userRecentlyPlayed.value = [];
                addOrUpdateData<List>('user', 'recentlyPlayedSongs', []);
                showToast(context, context.l10n!.recentlyPlayedMsg);
              },
            );
          },
        );
      },
    );
  }

  Widget buildSongList(String title) {
    final isLikedSongs = title == context.l10n!.likedSongs;
    final isRecentlyPlayed = title == context.l10n!.recentlyPlayed;
    final isOfflineSongs = title == context.l10n!.offlineSongs;

    return ValueListenableBuilder<String>(
      valueListenable: _searchQueryNotifier,
      builder: (_, searchQuery, __) {
        final songsList = _songs;
        final listKeyScope = 'user_song_${widget.page}';
        final isSearching = searchQuery.isNotEmpty;
        final displayList = _getDisplayList(songsList);
        var sortedList = songsList;
        if (isOfflineSongs) {
          sortedList = _sortOfflineSongsLocal(
            songsList,
            _getCurrentOfflineSortType(),
          );
        }
        final playlist = {
          'ytid': '',
          'title': title,
          'source': 'user-created',
          'list': sortedList,
        };

        if (displayList.isEmpty) {
          final emptyIcon = isLikedSongs
              ? FluentIcons.heart_24_regular
              : FluentIcons.text_bullet_list_24_filled;
          return EmptyPlaylistState(
            icon: emptyIcon,
            message: context.l10n!.playlistEmpty,
          );
        }

        return StreamBuilder<MediaItem?>(
          initialData: audioHandler.mediaItem.value,
          stream: audioHandler.mediaItem.distinct(
            (previous, next) =>
                previous?.extras?['ytid'] == next?.extras?['ytid'] &&
                previous?.id == next?.id,
          ),
          builder: (context, snapshot) => SliverList(
            key: isOfflineSongs && !isSearching
                ? ValueKey(_getCurrentOfflineSortType())
                : null,
            delegate: SliverChildBuilderDelegate((context, index) {
              final song = displayList[index] as Map;
              final borderRadius = getItemBorderRadius(
                index,
                displayList.length,
              );
              return RepaintBoundary(
                key: listItemKey(listKeyScope, index, song),
                child: _buildSongBar(
                  song,
                  index,
                  borderRadius,
                  playlist,
                  isRecentSong: isRecentlyPlayed,
                  isActive: mediaItemMatchesSong(snapshot.data, song),
                ),
              );
            }, childCount: displayList.length),
          ),
        );
      },
    );
  }

  Widget _buildSongBar(
    Map song,
    int index,
    BorderRadius borderRadius,
    Map playlist, {
    bool isRecentSong = false,
    bool isActive = false,
  }) {
    final isLikedSongs = playlist['title'] == context.l10n!.likedSongs;
    final isLocalLibrary = widget.page == 'local';

    return SongBar(
      key: listItemKey('user_song', index, song),
      song,
      true,
      onPlay: () {
        final fullIndex = PlaylistUtils.findSongIndexByYtid(
          playlist,
          song['ytid'],
        );
        if (fullIndex == -1) {
          logger.log(
            'Warning: Song ${song['ytid']} not found in full song list',
          );
        }
        audioHandler.playPlaylistSong(
          playlist: playlist,
          songIndex: fullIndex != -1 ? fullIndex : index,
        );
      },
      borderRadius: borderRadius,
      isRecentSong: isRecentSong,
      isFromLikedSongs: isLikedSongs,
      useResolvedArtwork: isLikedSongs,
      onRemove: isLocalLibrary
          ? () async {
              final identity = songIdentity(song);
              if (identity == null) return;
              await localAudioService.remove(identity);
              if (mounted) {
                showToast(context, context.l10n!.songRemovedFromLibrary);
              }
            }
          : null,
      removeMenuLabel: isLocalLibrary
          ? context.l10n!.removeSongFromLibrary
          : null,
      isActive: isActive,
    );
  }

  String _getSortTypeDisplayText(OfflineSortType type) {
    return switch (type) {
      OfflineSortType.default_ => context.l10n!.default_,
      OfflineSortType.title => context.l10n!.name,
      OfflineSortType.artist => context.l10n!.artist,
      OfflineSortType.dateAdded => context.l10n!.dateAdded,
    };
  }

  List _sortOfflineSongsLocal(List list, OfflineSortType type) {
    final sortedList = List<dynamic>.from(list);
    switch (type) {
      case OfflineSortType.default_:
        return sortedList;
      case OfflineSortType.title:
        sortedList.sort((a, b) {
          final titleA = (a['title'] ?? '').toString().toLowerCase();
          final titleB = (b['title'] ?? '').toString().toLowerCase();
          return titleA.compareTo(titleB);
        });
        break;
      case OfflineSortType.artist:
        sortedList.sort((a, b) {
          final artistA = (a['artist'] ?? '').toString().toLowerCase();
          final artistB = (b['artist'] ?? '').toString().toLowerCase();
          return artistA.compareTo(artistB);
        });
        break;
      case OfflineSortType.dateAdded:
        sortedList.sort((a, b) {
          final dateA = a['dateAdded'] as int? ?? 0;
          final dateB = b['dateAdded'] as int? ?? 0;
          return dateB.compareTo(dateA);
        });
        break;
    }
    return sortedList;
  }
}
