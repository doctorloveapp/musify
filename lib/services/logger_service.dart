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

import 'dart:collection';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musify/extensions/l10n.dart';

class Logger {
  static const maxEntries = 300;
  static const maxCharacters = 128 * 1024;
  final _entries = Queue<String>();
  int _characters = 0;
  String get logs => _entries.join();
  int _logCount = 0;

  void log(String errorLocation, {Object? error, StackTrace? stackTrace}) {
    final timestamp = DateTime.now().toString();

    // Check if error is not null, otherwise use an empty string
    final errorMessage = error != null ? '$error' : '';

    // Check if stackTrace is not null, otherwise use an empty string
    final stackTraceMessage = stackTrace != null ? '$stackTrace' : '';

    final logMessage =
        '[$timestamp] $errorLocation:$errorMessage\n$stackTraceMessage';

    final bounded = logMessage.length >= maxCharacters
        ? '${logMessage.substring(0, maxCharacters - 2)}\n'
        : '$logMessage\n';
    debugPrint(bounded);
    _entries.addLast(bounded);
    _characters += bounded.length;
    while (_entries.length > maxEntries || _characters > maxCharacters) {
      _characters -= _entries.removeFirst().length;
    }
    _logCount++;
  }

  Future<String> copyLogs(BuildContext context) async {
    try {
      if (_entries.isNotEmpty) {
        await Clipboard.setData(ClipboardData(text: logs));
        return '${context.l10n!.copyLogsSuccess}.';
      } else {
        return '${context.l10n!.copyLogsNoLogs}.';
      }
    } catch (e, stackTrace) {
      log('Error copying logs', error: e, stackTrace: stackTrace);
      return 'Error: $e';
    }
  }

  int getLogCount() {
    return _logCount;
  }
}
