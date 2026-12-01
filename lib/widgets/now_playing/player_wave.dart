import 'dart:math' as math;

import 'package:audio_service/audio_service.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/services/settings_manager.dart';

/// A visual ornament, deliberately independent of audio samples and position.
/// The layout supplies only genuinely spare space; a zero-height slot creates
/// neither a ticker nor a playback subscription.
class PlayerWave extends StatelessWidget {
  const PlayerWave({
    required this.playback,
    required this.initialState,
    super.key,
  });

  final Stream<PlaybackState> playback;
  final PlaybackState initialState;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      if (constraints.maxHeight < 32) return const SizedBox.shrink();
      return ValueListenableBuilder<bool>(
        valueListenable: playerWaveEnabled,
        builder: (context, enabled, _) {
          if (!enabled) return const SizedBox.shrink();
          return StreamBuilder<PlaybackState>(
            initialData: initialState,
            stream: playback,
            builder: (context, snapshot) {
              final state = snapshot.data;
              return DecorativePlayerWave(
                moving:
                    state?.playing == true &&
                    state?.processingState == AudioProcessingState.ready,
              );
            },
          );
        },
      );
    },
  );
}

/// A single bounded repaint surface. Frames never rebuild the Player, perform
/// layout, read files, or blur the background. Pausing actually stops the ticker
/// (TickerMode alone would only mute its callbacks).
class DecorativePlayerWave extends StatefulWidget {
  const DecorativePlayerWave({required this.moving, super.key});

  final bool moving;

  @override
  State<DecorativePlayerWave> createState() => _DecorativePlayerWaveState();
}

class _DecorativePlayerWaveState extends State<DecorativePlayerWave>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _phase = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 9),
  );
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    _foreground =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(DecorativePlayerWave oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncAnimation();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _syncAnimation();
  }

  void _syncAnimation() {
    final visible = ModalRoute.isCurrentOf(context) ?? true;
    final animate =
        widget.moving &&
        _foreground &&
        visible &&
        TickerMode.valuesOf(context).enabled &&
        !MediaQuery.disableAnimationsOf(context);
    if (animate && !_phase.isAnimating) {
      _phase.repeat();
    } else if (!animate && _phase.isAnimating) {
      _phase.stop();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          painter: PlayerWavePainter(
            phase: _phase,
            color: playerWaveColor(Theme.of(context).colorScheme),
          ),
          child: const SizedBox.expand(),
        ),
      ),
    ),
  );
}

/// Preserve the chosen hue and saturation, including genuinely neutral grays.
/// Constrain lightness for a clear core on light/dark glass surfaces.
Color playerWaveColor(ColorScheme scheme) {
  final hsl = HSLColor.fromColor(scheme.primary);
  final dark = scheme.brightness == Brightness.dark;
  var lightness = dark
      ? hsl.lightness.clamp(0.68, 0.84)
      : hsl.lightness.clamp(0.27, 0.39);
  final background = scheme.surface.computeLuminance();
  var color = hsl.withLightness(lightness).toColor();
  for (var step = 0; step < 24; step++) {
    final luminance = color.computeLuminance();
    final contrast =
        (math.max(luminance, background) + 0.05) /
        (math.min(luminance, background) + 0.05);
    if (contrast >= 4.5) break;
    lightness = (lightness + (dark ? 0.02 : -0.02)).clamp(0.0, 1.0);
    color = hsl.withLightness(lightness).toColor();
  }
  return color;
}

class PlayerWavePainter extends CustomPainter {
  PlayerWavePainter({required this.phase, required this.color})
    : super(repaint: phase);

  final Animation<double> phase;
  final Color color;
  Size? _shaderSize;
  final _core = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;
  final _halo = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    if (_shaderSize != size) {
      _shaderSize = size;
      final rect = Offset.zero & size;
      _core.shader = LinearGradient(
        colors: [
          color.withValues(alpha: 0),
          color,
          color,
          color.withValues(alpha: 0),
        ],
        stops: const [0, 0.18, 0.82, 1],
      ).createShader(rect);
      _halo.shader = LinearGradient(
        colors: [
          color.withValues(alpha: 0),
          color.withValues(alpha: 0.08),
          color.withValues(alpha: 0),
        ],
        stops: const [0, 0.5, 1],
      ).createShader(rect);
    }
    final time = phase.value * math.pi * 2;
    for (var layer = 0; layer < 3; layer++) {
      final path = Path();
      for (var point = 0; point <= 96; point++) {
        final x = point / 96;
        final taper = math.pow(math.sin(x * math.pi), 1.4);
        final wave =
            math.sin(x * math.pi * 3.2 - time + layer * 1.15) * 0.70 +
            math.sin(x * math.pi * 5 + time + layer * 0.8) * 0.30;
        final y = size.height * (0.50 + wave * taper * (0.30 - layer * 0.045));
        if (point == 0) {
          path.moveTo(0, y);
        } else {
          path.lineTo(x * size.width, y);
        }
      }
      _halo.strokeWidth = 9 - layer * 2;
      canvas.drawPath(path, _halo);
      _core.strokeWidth = 2.1 - layer * 0.45;
      // Fade secondary curves without expensive offscreen layers/filters.
      _core.color = Colors.white.withValues(alpha: 1 - layer * 0.22);
      canvas.drawPath(path, _core);
    }
  }

  @override
  bool shouldRepaint(PlayerWavePainter oldDelegate) =>
      color != oldDelegate.color || phase != oldDelegate.phase;
}
