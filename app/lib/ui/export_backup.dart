import 'dart:io';

import 'package:flutter/services.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/ui/common.dart';

/// Implemented by the macOS runner (`MainFlutterWindow.swift`); nowhere else.
/// A reply of `{'status': 'saved', 'path': …}` or `{'status': 'cancelled'}`;
/// anything else (a null reply, MissingPluginException) means there is no
/// runner here to show a panel.
const savePanelChannel = MethodChannel('tom/save_panel');

/// A saved export's [path]; `null` means the user cancelled the save panel.
class ExportOutcome {
  const ExportOutcome.saved(this.path);
  const ExportOutcome.cancelled() : path = null;

  final String? path;
}

/// Exports the whole database as JSON and gets it somewhere the user can
/// actually reach. On macOS a native save panel picks the path; where no
/// runner implements the channel — `flutter test`, or a host without an App
/// Kit — the file lands in the temp directory, which still answers "can I
/// read my own data" without pretending a panel exists.
Future<ExportOutcome> exportDatabaseJson(Tom tom) async {
  final text = tom.exportJson();
  final suggestedName = 'tom-export-${ymd(todayUtc())}.json';
  if (Platform.isMacOS) {
    try {
      final reply = await savePanelChannel.invokeMethod<Object?>(
        'save',
        {'suggestedName': suggestedName, 'text': text},
      );
      final status = reply is Map ? reply['status'] : null;
      if (status == 'cancelled') return const ExportOutcome.cancelled();
      final path = reply is Map ? reply['path'] : null;
      if (status == 'saved' && path is String) {
        return ExportOutcome.saved(path);
      }
      // No reply shape we understand: fall through as if no panel existed.
    } on MissingPluginException {
      // No panel on this host — fall through to the temp directory.
    }
  }
  final file = File('${Directory.systemTemp.path}/$suggestedName');
  file.writeAsStringSync(text);
  return ExportOutcome.saved(file.path);
}
