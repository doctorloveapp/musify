import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:musify/extensions/l10n.dart';
import 'package:musify/services/catalog_radio_action.dart';
import 'package:musify/services/catalog_radio_service.dart';
import 'package:musify/services/settings_manager.dart';
import 'package:musify/services/song_radio_service.dart';
import 'package:musify/widgets/liquid_glass.dart';
import 'package:musify/widgets/section_header.dart';

class ArtistRadioButton extends StatelessWidget {
  const ArtistRadioButton({required this.profile, this.onStart, super.key});
  final Map profile;
  final Future<void> Function(BuildContext, Map)? onStart;
  @override
  Widget build(BuildContext context) => FilledButton.tonalIcon(
    key: const ValueKey('artist-radio-button'),
    onPressed: () =>
        (onStart ?? (context, p) => startArtistRadio(context, profile: p))(
          context,
          profile,
        ),
    icon: const Icon(Icons.radio_outlined),
    label: Text(context.l10n!.startArtistRadio),
  );
}

class GenreRadioSection extends StatefulWidget {
  const GenreRadioSection({this.provider, this.onStart, super.key});
  final CatalogRadioProvider? provider;
  final Future<void> Function(BuildContext, RadioGenre)? onStart;
  @override
  State<GenreRadioSection> createState() => _GenreRadioSectionState();
}

class _GenreRadioSectionState extends State<GenreRadioSection> {
  List<RadioGenre> _genres = const [];
  RadioRequest? _request;
  @override
  void initState() {
    super.initState();
    offlineMode.addListener(_load);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_load());
    });
  }

  Future<void> _load() async {
    _request?.cancel();
    if (offlineMode.value) return;
    final request = _request = RadioRequest();
    try {
      final sources = await (widget.provider ?? catalogRadioProvider)
          .genreSources(request);
      if (mounted && !request.cancelled)
        setState(
          () => _genres = RadioGenre.values
              .where((g) => sources.any((s) => s.genre == g))
              .toList(),
        );
    } catch (_) {
      /* Optional discovery never blocks the Home. */
    } finally {
      request.cancel();
    }
  }

  @override
  void dispose() {
    _request?.cancel();
    offlineMode.removeListener(_load);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_genres.isEmpty) return const SizedBox.shrink();
    final l10n = context.l10n!;
    return Column(
      key: const ValueKey('home_genre_radio'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(title: l10n.genreRadio, icon: Icons.radio_outlined),
        ValueListenableBuilder<RadioGenre?>(
          valueListenable: genreRadioLoading,
          builder: (_, loading, __) => Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final group in RadioGenreGroup.values)
                  if (_genres.any((g) => g.group == group)) ...[
                    Padding(
                      padding: const EdgeInsets.only(
                        top: 18,
                        bottom: 12,
                        left: 8,
                      ),
                      child: Text(
                        switch (group) {
                          RadioGenreGroup.mainstream =>
                            l10n.radioGroupMainstream,
                          RadioGenreGroup.rhythm => l10n.radioGroupRhythm,
                          RadioGenreGroup.atmosphere =>
                            l10n.radioGroupAtmosphere,
                        },
                        style: Theme.of(context).textTheme.titleSmall
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        for (final genre in _genres.where(
                          (g) => g.group == group,
                        ))
                          _genreButton(context, genre, loading),
                      ],
                    ),
                  ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _genreButton(
    BuildContext context,
    RadioGenre genre,
    RadioGenre? loading,
  ) {
    final theme = Theme.of(context);
    final colors = ColorScheme.fromSeed(
      seedColor: genreRadioColor(genre),
      brightness: theme.brightness,
    );
    return Theme(
      data: theme.copyWith(colorScheme: colors),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width - 32,
        ),
        child: LiquidGlassSurface(
          key: ValueKey('genre-glass-${genre.name}'),
          borderRadius: BorderRadius.circular(20),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              key: ValueKey('genre-radio-${genre.name}'),
              borderRadius: BorderRadius.circular(20),
              onTap: loading == genre
                  ? null
                  : () =>
                        (widget.onStart ??
                        (context, g) => startGenreRadio(
                          context,
                          g,
                          provider: widget.provider,
                        ))(context, genre),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 16,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        genre.label,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: colors.onSurface,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    if (loading == genre)
                      SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: colors.primary,
                        ),
                      )
                    else
                      Icon(
                        Icons.play_arrow_rounded,
                        size: 22,
                        color: colors.primary,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Red, blue and yellow families. Each command has a distinct shade while the
/// color scheme derives readable text/surface pairs in either brightness mode.
Color genreRadioColor(RadioGenre genre) {
  final (hue, start, count) = switch (genre.group) {
    RadioGenreGroup.mainstream => (0.0, 0, 7),
    RadioGenreGroup.rhythm => (220.0, 7, 7),
    RadioGenreGroup.atmosphere => (48.0, 14, 5),
  };
  final t = (genre.index - start) / (count - 1);
  return HSLColor.fromAHSL(
    1,
    (hue + t * 10) % 360,
    0.78,
    0.36 + t * 0.23,
  ).toColor();
}
