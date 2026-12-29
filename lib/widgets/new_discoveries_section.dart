import 'dart:async';

import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/extensions/l10n.dart';
import 'package:musify/main.dart' show audioHandler;
import 'package:musify/services/new_discoveries_library.dart';
import 'package:musify/services/new_discoveries_service.dart';
import 'package:musify/utilities/app_utils.dart';
import 'package:musify/widgets/section_header.dart';
import 'package:musify/widgets/song_bar.dart';

class NewDiscoveriesSection extends StatefulWidget {
  const NewDiscoveriesSection({this.controller, super.key});
  final NewDiscoveriesController? controller;

  @override
  State<NewDiscoveriesSection> createState() => _NewDiscoveriesSectionState();
}

class _NewDiscoveriesSectionState extends State<NewDiscoveriesSection> {
  late final _controller =
      widget.controller ?? createNewDiscoveriesController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // No synchronous library scan, disk read or network work on first render.
      unawaited(
        SchedulerBinding.instance.scheduleTask(() async {
          if (mounted) await _controller.refresh();
        }, Priority.idle),
      );
    });
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _controller,
    builder: (context, _) => Column(
      children: [
        SectionHeader(
          title: context.l10n!.newDiscoveries,
          icon: Icons.new_releases_outlined,
          actionButton: _controller.items.isEmpty
              ? null
              : IconButton(
                  key: const ValueKey('new_discoveries_play'),
                  tooltip: context.l10n!.play,
                  onPressed: () async {
                    final songs = _controller.songsForPlayback();
                    if (songs.isEmpty) return;
                    await audioHandler.playPlaylistSong(
                      playlist: {
                        'title': context.l10n!.newDiscoveries,
                        'list': songs,
                      },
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
        if (_controller.items.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Text(
              _controller.offline.value
                  ? context.l10n!.newDiscoveriesOffline
                  : _controller.status == 'checkingLibrary' ||
                        _controller.status == 'incompleteLibrary'
                  ? context.l10n!.newDiscoveriesCheckingLibrary
                  : context.l10n!.newDiscoveriesHint,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          )
        else
          for (final (index, song) in _controller.items.indexed)
            RepaintBoundary(
              key: ValueKey('new_discovery_${song['ytid']}'),
              child: SongBar(
                song,
                true,
                borderRadius: getItemBorderRadius(
                  index,
                  _controller.items.length,
                ),
              ),
            ),
      ],
    ),
  );
}
