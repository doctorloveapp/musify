import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/services/update_manager.dart';

/// Process lifetime, not a particular navigation shell's lifetime.
class UpdateNoticeSession {
  bool shown = false;
}

final appUpdateNoticeSession = UpdateNoticeSession();

/// Listen after the shell is mounted as well as at startup. A network response
/// can arrive while the UI is idle: request a frame explicitly rather than
/// waiting indefinitely for an unrelated animation or user gesture.
class AppUpdateNotice extends StatefulWidget {
  const AppUpdateNotice({
    required this.updates,
    required this.enabled,
    required this.session,
    required this.onAvailable,
    required this.child,
    super.key,
  });

  final ValueListenable<AppUpdateInfo?> updates;
  final ValueListenable<bool?> enabled;
  final UpdateNoticeSession session;
  final void Function(BuildContext, AppUpdateInfo) onAvailable;
  final Widget child;

  @override
  State<AppUpdateNotice> createState() => _AppUpdateNoticeState();
}

class _AppUpdateNoticeState extends State<AppUpdateNotice>
    with WidgetsBindingObserver {
  bool _scheduled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _listen();
    _scheduleNotice();
  }

  void _listen() {
    widget.updates.addListener(_scheduleNotice);
    widget.enabled.addListener(_scheduleNotice);
  }

  void _unlisten(AppUpdateNotice widget) {
    widget.updates.removeListener(_scheduleNotice);
    widget.enabled.removeListener(_scheduleNotice);
  }

  @override
  void didUpdateWidget(AppUpdateNotice oldWidget) {
    super.didUpdateWidget(oldWidget);
    _unlisten(oldWidget);
    _listen();
    _scheduleNotice();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _scheduleNotice();
  }

  void _scheduleNotice() {
    if (_scheduled ||
        widget.session.shown ||
        widget.enabled.value != true ||
        widget.updates.value == null)
      return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted || widget.session.shown || widget.enabled.value != true)
        return;
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
      final update = widget.updates.value;
      if (update == null) return;
      widget.onAvailable(context, update);
      // Only consume the session after the presenter actually ran.
      widget.session.shown = true;
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    _unlisten(widget);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
