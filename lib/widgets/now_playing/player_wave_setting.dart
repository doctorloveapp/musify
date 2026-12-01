import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/extensions/l10n.dart';
import 'package:musify/services/settings_manager.dart';
import 'package:musify/utilities/flutter_toast.dart';
import 'package:musify/widgets/custom_bar.dart';

class PlayerWaveSetting extends StatelessWidget {
  const PlayerWaveSetting({super.key});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: playerWaveEnabled,
    builder: (_, value, __) => CustomBar(
      context.l10n!.playerWave,
      FluentIcons.data_histogram_24_regular,
      description: context.l10n!.playerWaveDescription,
      trailing: Switch(
        value: value,
        onChanged: (enabled) async {
          try {
            await setPlayerWaveEnabled(enabled);
          } catch (_) {
            if (context.mounted) showToast(context, context.l10n!.error);
          }
        },
      ),
    ),
  );
}
