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

import 'dart:math';

import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/constants/app_constants.dart';
import 'package:musify/extensions/l10n.dart';
import 'package:musify/main.dart';
import 'package:musify/services/common_services.dart';
import 'package:musify/services/listening_stats_service.dart';
import 'package:musify/services/new_discoveries_service.dart';
import 'package:musify/services/playlists_manager.dart';
import 'package:musify/services/settings_manager.dart';
import 'package:musify/utilities/app_utils.dart';
import 'package:musify/utilities/async_loader.dart';
import 'package:musify/utilities/listening_stats_utils.dart';
import 'package:musify/utilities/song_source.dart';
import 'package:musify/widgets/announcement_box.dart';
import 'package:musify/widgets/catalog_radio_widgets.dart';
import 'package:musify/widgets/four_artwork_mosaic.dart';
import 'package:musify/widgets/liquid_glass.dart';
import 'package:musify/widgets/listening_recap_card.dart';
import 'package:musify/widgets/mini_player_bottom_space.dart';
import 'package:musify/widgets/new_discoveries_section.dart';
import 'package:musify/widgets/playlist_cube.dart';
import 'package:musify/widgets/section_header.dart';
import 'package:musify/widgets/song_bar.dart';

class HomePage extends StatefulWidget {
  const HomePage({
    this.suggestedPlaylistsLoader,
    this.recommendedSongsLoader,
    this.discoveriesController,
    super.key,
  });
  final Future<List> Function()? suggestedPlaylistsLoader;
  final Future<List> Function()? recommendedSongsLoader;
  final NewDiscoveriesController? discoveriesController;

  @override
  _HomePageState createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  late final Future<List> _suggestedPlaylistsFuture;
  late Future<List> _recommendedSongsFuture;
  Map? _lastPlayedPlaylist;
  List<Map> _likedMosaicSongs = const [];

  @override
  void initState() {
    super.initState();
    _suggestedPlaylistsFuture =
        widget.suggestedPlaylistsLoader?.call() ??
        getPlaylists(playlistsNum: recommendedCubesNumber);
    _recommendedSongsFuture =
        (widget.recommendedSongsLoader ?? getRecommendedSongs)();
    externalRecommendations.addListener(_refreshRecommendedSongs);
    lastPlayedCustomPlaylistId.addListener(_refreshCollectionMosaics);
    userCustomPlaylists.addListener(_refreshCollectionMosaics);
    userPlaylistFolders.addListener(_refreshCollectionMosaics);
    userLikedSongsList.addListener(_refreshCollectionMosaics);
    _updateCollectionMosaics();
  }

  @override
  void dispose() {
    externalRecommendations.removeListener(_refreshRecommendedSongs);
    lastPlayedCustomPlaylistId.removeListener(_refreshCollectionMosaics);
    userCustomPlaylists.removeListener(_refreshCollectionMosaics);
    userPlaylistFolders.removeListener(_refreshCollectionMosaics);
    userLikedSongsList.removeListener(_refreshCollectionMosaics);
    super.dispose();
  }

  void _refreshRecommendedSongs() {
    if (!mounted) return;
    setState(() {
      _recommendedSongsFuture =
          (widget.recommendedSongsLoader ?? getRecommendedSongs)();
    });
  }

  void _refreshCollectionMosaics() {
    if (!mounted) return;
    setState(_updateCollectionMosaics);
  }

  void _updateCollectionMosaics() {
    final playlistId = lastPlayedCustomPlaylistId.value;
    _lastPlayedPlaylist = playlistId == null
        ? null
        : getCustomPlaylistById(playlistId);
    _likedMosaicSongs = _randomSample(
      userLikedSongsList.value.whereType<Map>(),
    );
  }

  List<Map> _randomSample(Iterable<Map> source) {
    final unique = <String, Map>{};
    for (final song in source) {
      final identity = songIdentity(song);
      if (identity != null) unique.putIfAbsent(identity, () => song);
    }
    final result = unique.values.toList()..shuffle(Random());
    return result.take(4).toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final playlistHeight = MediaQuery.sizeOf(context).height * 0.25 / 1.1;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Musify'),
        flexibleSpace: const LiquidGlassAppBarBackground(),
      ),
      body: SingleChildScrollView(
        padding: commonSingleChildScrollViewPadding,
        child: Column(
          children: [
            ValueListenableBuilder<String?>(
              valueListenable: announcementURL,
              builder: (_, _url, __) {
                if (_url == null) return const SizedBox.shrink();
                return AnnouncementBox(
                  message: context.l10n!.newAnnouncement,
                  url: _url,
                  icon: FluentIcons.megaphone_24_filled,
                  onDismiss: () async {
                    announcementURL.value = null;
                  },
                );
              },
            ),
            _buildCollectionCards(),
            _buildSuggestedPlaylists(playlistHeight),
            KeyedSubtree(
              key: const ValueKey('home_time_machine'),
              child: _buildCurrentMonthRecapSection(),
            ),
            NewDiscoveriesSection(
              key: const ValueKey('home_new_discoveries'),
              controller: widget.discoveriesController,
            ),
            KeyedSubtree(
              key: const ValueKey('home_recommended'),
              child: _buildRecommendedSongsSection(),
            ),
            const GenreRadioSection(),
            const MiniPlayerBottomSpace(),
          ],
        ),
      ),
    );
  }

  Widget _buildCollectionCards() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 16, 8, 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: _CollectionCard(
              title: context.l10n!.lastPlaylist,
              subtitle:
                  _lastPlayedPlaylist?['title']?.toString() ??
                  context.l10n!.noPlaylistPlayedYet,
              playlist: _lastPlayedPlaylist,
              songs: const [],
              onTap: _lastPlayedPlaylist == null
                  ? null
                  : () => context.push(
                      '/home/playlist/${_lastPlayedPlaylist!['ytid']}',
                    ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: _CollectionCard(
              title: context.l10n!.likedSongs,
              songs: _likedMosaicSongs,
              onTap: () => context.push('/library/userSongs/liked'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSuggestedPlaylists(
    double playlistHeight, {
    bool showOnlyLiked = false,
  }) {
    if (showOnlyLiked) {
      return ValueListenableBuilder<List<Map>>(
        valueListenable: userLikedPlaylists,
        builder: (_, likedPlaylists, __) => _buildSuggestedPlaylistsSection(
          playlistHeight,
          likedPlaylists
              .where((playlist) => !isArtistPlaylist(playlist))
              .take(recommendedCubesNumber)
              .toList(),
          showOnlyLiked: true,
        ),
      );
    }

    return AsyncLoader<List<dynamic>>(
      future: _suggestedPlaylistsFuture,
      builder: (context, playlists) =>
          _buildSuggestedPlaylistsSection(playlistHeight, playlists),
    );
  }

  Widget _buildSuggestedPlaylistsSection(
    double playlistHeight,
    List<dynamic> playlists, {
    bool showOnlyLiked = false,
  }) {
    if (playlists.isEmpty) return const SizedBox.shrink();

    final sectionTitle = showOnlyLiked
        ? context.l10n!.backToFavorites
        : context.l10n!.suggestedPlaylists;
    final itemsNumber = playlists.length.clamp(0, recommendedCubesNumber);
    final isLargeScreen = MediaQuery.of(context).size.width > 480;

    return Column(
      children: [
        SectionHeader(
          title: sectionTitle,
          icon: showOnlyLiked
              ? FluentIcons.heart_24_filled
              : FluentIcons.list_24_filled,
        ),
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: playlistHeight),
          child: isLargeScreen
              ? _buildHorizontalList(playlists, itemsNumber, playlistHeight)
              : _buildCarouselView(playlists, itemsNumber, playlistHeight),
        ),
      ],
    );
  }

  Widget _buildHorizontalList(
    List<dynamic> playlists,
    int itemCount,
    double height,
  ) {
    return ListView.builder(
      scrollDirection: Axis.horizontal,
      itemCount: itemCount,
      itemBuilder: (context, index) {
        final playlist = playlists[index];
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: GestureDetector(
            onTap: () => context.push('/home/playlist/${playlist['ytid']}'),
            child: PlaylistCube(playlist, size: height),
          ),
        );
      },
    );
  }

  Widget _buildCarouselView(
    List<dynamic> playlists,
    int itemCount,
    double height,
  ) {
    return CarouselView.weighted(
      flexWeights: const <int>[3, 2, 1],
      itemSnapping: true,
      onTap: (index) =>
          context.push('/home/playlist/${playlists[index]['ytid']}'),
      children: List.generate(itemCount, (index) {
        return PlaylistCube(playlists[index], size: height * 2);
      }),
    );
  }

  Widget _buildRecommendedSongsSection() {
    return AsyncLoader<List<dynamic>>(
      future: _recommendedSongsFuture,
      builder: (context, data) {
        if (data.isEmpty) return const SizedBox.shrink();
        return _buildRecommendedForYouSection(context, data);
      },
    );
  }

  Widget _buildCurrentMonthRecapSection() {
    return ValueListenableBuilder<bool>(
      valueListenable: wrappedEnabled,
      builder: (_, isEnabled, __) {
        if (!isEnabled) return const SizedBox.shrink();

        final currentMonthKey = listeningStatsMonthKey(DateTime.now());
        final monthStats = listeningStatsService.monthStats(currentMonthKey);
        final songs = listeningStatsService.monthTopSongs(currentMonthKey);
        final displayMinutes = monthDisplayMinutes(monthStats);
        if (displayMinutes <= 0 && songs.isEmpty) {
          return const SizedBox.shrink();
        }

        final previewSongs = songs.take(wrappedShareSongsLimit).toList();
        final periodLabel = formatMonthPeriodLabel(
          Localizations.localeOf(context),
          currentMonthKey,
        );

        return Column(
          children: [
            SectionHeader(
              title: context.l10n!.timeMachine,
              icon: FluentIcons.data_trending_24_filled,
            ),
            ListeningRecapCard(
              periodLabel: periodLabel,
              minutes: displayMinutes,
              songs: previewSongs,
              onSongTap: (index) => _playRecapSongs(previewSongs, index),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 10, 8, 0),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.tonalIcon(
                  onPressed: () => context.push('/home/timeMachine'),
                  icon: const Icon(FluentIcons.arrow_right_24_regular),
                  label: Text(context.l10n!.listeningStats),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Future<void> _playRecapSongs(
    List<Map<String, dynamic>> songs,
    int index,
  ) async {
    if (songs.isEmpty) return;
    await audioHandler.playPlaylistSong(
      playlist: {'title': context.l10n!.timeMachine, 'list': songs},
      songIndex: index,
    );
  }

  Widget _buildRecommendedForYouSection(
    BuildContext context,
    List<dynamic> data,
  ) {
    final recommendedTitle = context.l10n!.recommendedForYou;

    return Column(
      children: [
        SectionHeader(
          title: recommendedTitle,
          icon: FluentIcons.sparkle_24_filled,
          actionButton: IconButton(
            onPressed: () async {
              await audioHandler.playPlaylistSong(
                playlist: {'title': recommendedTitle, 'list': data},
                songIndex: 0,
              );
            },
            icon: Icon(
              FluentIcons.play_circle_24_filled,
              color: Theme.of(context).colorScheme.primary,
              size: 30,
            ),
          ),
        ),
        ListView.builder(
          shrinkWrap: true,
          primary: false,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: data.length,
          padding: commonListViewBottomPadding,
          itemBuilder: (context, index) {
            final borderRadius = getItemBorderRadius(index, data.length);
            return RepaintBoundary(
              key: listItemKey('home_recommended', index, data[index]),
              child: SongBar(
                data[index],
                true,
                borderRadius: borderRadius,
                preloadArtwork: index < 15,
              ),
            );
          },
        ),
      ],
    );
  }
}

class _CollectionCard extends StatelessWidget {
  const _CollectionCard({
    required this.title,
    required this.songs,
    required this.onTap,
    this.subtitle,
    this.playlist,
  });

  final String title;
  final List<Map> songs;
  final VoidCallback? onTap;
  final String? subtitle;
  final Map? playlist;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(22);
    return LiquidGlassSurface(
      blur: true,
      blurSigma: 19,
      variant: LiquidGlassVariant.hero,
      borderRadius: radius,
      padding: const EdgeInsets.all(9),
      child: Material(
        color: Colors.transparent,
        borderRadius: radius,
        child: InkWell(
          onTap: onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AspectRatio(
                aspectRatio: 1,
                child: playlist == null
                    ? FourArtworkMosaic(songs: songs)
                    : LayoutBuilder(
                        builder: (_, constraints) => PlaylistCube(
                          playlist!,
                          size: constraints.maxWidth,
                          showTypeLabel: false,
                        ),
                      ),
              ),
              const SizedBox(height: 9),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 2),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ],
              const SizedBox(height: 2),
            ],
          ),
        ),
      ),
    );
  }
}
