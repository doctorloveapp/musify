import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/extensions/l10n.dart';
import 'package:musify/services/player_artwork_resolver.dart';
import 'package:musify/services/settings_manager.dart';
import 'package:musify/utilities/flutter_toast.dart';
import 'package:musify/widgets/custom_bar.dart';
import 'package:musify/widgets/fallback_track_artwork.dart';

class ImmersivePlayerSetting extends StatelessWidget {
  const ImmersivePlayerSetting({super.key});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: immersivePlayerEnabled,
    builder: (_, enabled, __) => CustomBar(
      context.l10n!.immersivePlayer,
      FluentIcons.image_24_regular,
      description: context.l10n!.immersivePlayerDescription,
      trailing: Switch(
        value: enabled,
        onChanged: (value) async {
          try {
            await setImmersivePlayerEnabled(value);
          } catch (_) {
            if (context.mounted) showToast(context, context.l10n!.error);
          }
        },
      ),
    ),
  );
}

/// A bounded, static image layer, isolated from playhead/lyrics/wave repaints.
/// Filters the image itself, never the animated Aurora or the foreground UI.
class ImmersivePlayerBackdrop extends StatefulWidget {
  const ImmersivePlayerBackdrop({
    required this.metadata,
    this.lyrics = false,
    this.surfaceFade = true,
    this.resolver,
    super.key,
  });

  final MediaItem metadata;
  final bool lyrics;
  final bool surfaceFade;
  final PlayerArtworkResolver? resolver;

  @override
  State<ImmersivePlayerBackdrop> createState() =>
      _ImmersivePlayerBackdropState();
}

class _ImmersivePlayerBackdropState extends State<ImmersivePlayerBackdrop> {
  Uri? _resolved;
  bool _resolving = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    offlineMode.addListener(_offlineChanged);
    _load();
  }

  @override
  void didUpdateWidget(ImmersivePlayerBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (PlayerArtworkResolver.keyFor(oldWidget.metadata) !=
            PlayerArtworkResolver.keyFor(widget.metadata) ||
        oldWidget.metadata.artUri != widget.metadata.artUri ||
        oldWidget.resolver != widget.resolver)
      _load();
  }

  void _offlineChanged() => setState(_load);

  void _load() {
    final generation = ++_generation;
    final resolver = widget.resolver ?? PlayerArtworkResolver.instance;
    _resolved = resolver.peekArtwork(widget.metadata);
    _resolving =
        _resolved == null &&
        !offlineMode.value &&
        !PlayerArtworkResolver.protectedArtwork(widget.metadata);
    if (!_resolving) return;
    unawaited(
      resolver.resolve(widget.metadata, online: !offlineMode.value).then((url) {
        if (mounted && generation == _generation)
          setState(() {
            _resolved = url;
            _resolving = false;
          });
      }),
    );
  }

  @override
  void dispose() {
    _generation++;
    offlineMode.removeListener(_offlineChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final middleTop = widget.lyrics
        ? Colors.transparent
        : scheme.surface.withValues(alpha: 0.04);
    final middleBottom = widget.lyrics
        ? Colors.transparent
        : scheme.surface.withValues(alpha: 0.08);
    return IgnorePointer(
      child: ExcludeSemantics(
        child: RepaintBoundary(
          child: Stack(
            fit: StackFit.expand,
            children: [
              ClipRect(
                child: _resolving
                    ? ColoredBox(
                        key: const ValueKey('immersive-artwork-loading'),
                        color: scheme.primaryContainer.withValues(alpha: 0.12),
                      )
                    : _CoverImage(
                        metadata: widget.metadata,
                        resolved: _resolved,
                      ),
              ),
              // Lyric contrast belongs to the letters, not a full-screen veil.
              ColoredBox(
                key: const ValueKey('immersive-veil'),
                color: widget.lyrics
                    ? Colors.transparent
                    : scheme.primary.withValues(alpha: 0.06),
              ),
              if (widget.surfaceFade)
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        scheme.surface.withValues(alpha: 0.94),
                        middleTop,
                        middleBottom,
                        scheme.surface.withValues(alpha: 0.97),
                        scheme.surface,
                      ],
                      stops: const [0, 0.15, 0.48, 0.70, 1],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CoverImage extends StatelessWidget {
  const _CoverImage({required this.metadata, this.resolved});
  final MediaItem metadata;
  final Uri? resolved;

  @override
  Widget build(BuildContext context) => FallbackTrackArtwork(
    metadata: metadata,
    selected: resolved,
    useMobileCache: true,
    alignment: Alignment.topCenter,
    fallback: ColoredBox(color: Theme.of(context).colorScheme.surface),
  );
}
