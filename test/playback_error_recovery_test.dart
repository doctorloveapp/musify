import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:musify/services/playback_error_recovery.dart';

void main() {
  test(
    'duplicates, permanent errors and real progress do not accumulate',
    () async {
      final recovery = PlaybackErrorRecovery();
      var stops = 0;
      Future<void> failEntry(
        int attempt, [
        PlaybackFailure failure = PlaybackFailure.temporary,
      ]) => recovery.handle(
        attempt: attempt,
        entryId: 'entry$attempt',
        nextEntryId: 'next',
        failure: failure,
        isCurrent: () => true,
        isEnabled: () => true,
        pause: () async {},
        skipToNext: () async {},
        onSkip: () {},
        onHold: () => stops++,
      );
      await failEntry(1);
      await failEntry(1);
      await failEntry(2);
      await failEntry(3, PlaybackFailure.track);
      await failEntry(4);
      await failEntry(5);
      recovery.markPlaybackProgress();
      await failEntry(6);
      await failEntry(7);
      expect(stops, 0);
      await failEntry(8);
      await failEntry(8);
      expect(stops, 1);
    },
  );

  test(
    'a newer user action cancels recovery while pausing is pending',
    () async {
      final recovery = PlaybackErrorRecovery();
      final pausing = Completer<void>();
      var skipped = false;
      final pending = recovery.handle(
        attempt: 1,
        entryId: 'failed',
        nextEntryId: 'next',
        isEnabled: () => true,
        isCurrent: () => true,
        pause: () => pausing.future,
        skipToNext: () async => skipped = true,
        onSkip: () {},
      );
      recovery.reset();
      pausing.complete();
      await pending;
      expect(skipped, isFalse);
    },
  );

  test(
    'turning the preference off while handling an error prevents a skip',
    () async {
      final recovery = PlaybackErrorRecovery();
      final pausing = Completer<void>();
      var enabled = true;
      var skipped = false;
      final pending = recovery.handle(
        attempt: 1,
        entryId: 'failed',
        nextEntryId: 'next',
        isEnabled: () => enabled,
        isCurrent: () => true,
        pause: () => pausing.future,
        skipToNext: () async => skipped = true,
        onSkip: () {},
      );
      enabled = false;
      pausing.complete();
      await pending;
      expect(skipped, isFalse);
    },
  );
}
