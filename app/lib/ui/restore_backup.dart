import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/api/mirrors.dart';
import 'package:tom/ui/common.dart';

/// Implemented by the macOS runner (`MainFlutterWindow.swift`); nowhere else.
/// A reply of `{'status': 'opened', 'path': …}` or `{'status': 'cancelled'}`;
/// anything else (a null reply, MissingPluginException) means there is no
/// runner here to show a panel — unlike the save panel, there is no sensible
/// fallback, since a restore has to start from a file the user chose.
const openPanelChannel = MethodChannel('tom/open_panel');

enum RestoreStatus {
  /// The database is what the file said.
  restored,

  /// Nothing was written: the panel was dismissed, or the confirmation refused.
  cancelled,

  /// No file panel on this host, so there was nothing to pick.
  noPanel,
}

class RestoreOutcome {
  const RestoreOutcome.restored(this.counts) : status = RestoreStatus.restored;
  const RestoreOutcome.cancelled()
    : status = RestoreStatus.cancelled,
      counts = null;
  const RestoreOutcome.noPanel()
    : status = RestoreStatus.noPanel,
      counts = null;

  final RestoreStatus status;

  /// Rows written, in the same shape the preview showed — the snack bar can
  /// read out exactly what the confirmation promised.
  final TableCounts? counts;
}

/// "2 people · 1 meeting · 3 items · 1 feed · 1 event", skipping empty tables.
String countsSummary(TableCounts counts) {
  final parts = [
    (counts.people, 'person', 'people'),
    (counts.meetings, 'meeting', 'meetings'),
    (counts.actionItems, 'item', 'items'),
    (counts.calendarFeeds, 'feed', 'feeds'),
    (counts.calendarEvents, 'event', 'events'),
  ].where((p) => p.$1 > 0).map((p) => '${p.$1} ${p.$1 == 1 ? p.$2 : p.$3}');
  return parts.isEmpty ? 'nothing' : parts.join(' · ');
}

/// The file's own stamp, in local time; `null` says the file carried none
/// rather than inventing a date. Anything unparseable is shown as written,
/// since it is the file's claim, not ours.
String backupStamp(String? exportedAt) {
  if (exportedAt == null) return 'no timestamp in the file';
  final parsed = DateTime.tryParse(exportedAt);
  return parsed == null ? exportedAt : ymdHm(parsed);
}

/// Asks for a backup file and restores it, replacing everything.
///
/// Two service calls with the user in between: [Tom.checkRestoreJson] reports
/// what the file holds without writing a byte, the dialog puts those numbers
/// beside [Tom.currentCounts] — what a restore would erase — and only an
/// explicit confirm runs [Tom.restoreJson]. So the file that gets written is
/// the file that was checked, and a bad one (not JSON, another version,
/// referring to rows it does not contain) throws here, before a dialog is ever
/// shown.
///
Future<RestoreOutcome> restoreDatabaseJson(
  BuildContext context,
  Tom tom,
) async {
  final (path, hasPanel) = await _pickWithPanel();
  if (!hasPanel) return const RestoreOutcome.noPanel();
  if (path == null) return const RestoreOutcome.cancelled();

  final text = File(path).readAsStringSync();
  final backup = tom.checkRestoreJson(text: text);
  final live = tom.currentCounts();
  if (!context.mounted) return const RestoreOutcome.cancelled();

  final confirmed = await showDialog<bool>(
    context: context,
    // The dialog's own context: popping it is how the answer comes back.
    builder: (dialogContext) =>
        _restoreDialog(dialogContext, preview: backup, live: live),
  );
  if (confirmed != true) return const RestoreOutcome.cancelled();
  return RestoreOutcome.restored(tom.restoreJson(text: text));
}

/// (the path chosen, whether a panel answered at all). Those two are separate
/// questions — a dismissed panel means "I changed my mind", no panel means the
/// button cannot work here — and the user is told different things.
Future<(String?, bool)> _pickWithPanel() async {
  if (!Platform.isMacOS) return (null, false);
  try {
    final reply = await openPanelChannel.invokeMethod<Object?>(
      'open',
      <String, Object>{},
    );
    final status = reply is Map ? reply['status'] : null;
    if (status == 'cancelled') return (null, true);
    final path = reply is Map ? reply['path'] : null;
    return status == 'opened' && path is String ? (path, true) : (null, false);
  } on MissingPluginException {
    return (null, false);
  }
}

AlertDialog _restoreDialog(
  BuildContext context, {
  required RestorePreview preview,
  required TableCounts live,
}) {
  const labelStyle = TextStyle(fontWeight: FontWeight.bold);
  return AlertDialog(
    key: const Key('restore-dialog'),
    title: const Text('Restore this backup?'),
    // Scrollable because a short window must still show the whole warning
    // rather than clipping the sentence that says this is unrecoverable.
    content: SizedBox(
      width: 380,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Taken ${backupStamp(preview.exportedAt)}.',
              style: const TextStyle(color: Colors.blueGrey),
            ),
            const SizedBox(height: 12),
            Table(
              defaultVerticalAlignment: TableCellVerticalAlignment.middle,
              children: [
                const TableRow(
                  children: [
                    Text('', style: labelStyle),
                    Text('Backup', style: labelStyle, textAlign: TextAlign.end),
                    Text(
                      'This database',
                      style: labelStyle,
                      textAlign: TextAlign.end,
                    ),
                  ],
                ),
                for (final row in _countRows(preview.counts, live))
                  TableRow(
                    children: [
                      Text(row.$1),
                      Text('${row.$2}', textAlign: TextAlign.end),
                      Text('${row.$3}', textAlign: TextAlign.end),
                    ],
                  ),
              ],
            ),
            const SizedBox(height: 12),
            const Text(
              'Restoring replaces every row. A person, meeting, item or feed '
              'the file does not mention is deleted — this cannot be undone '
              'from inside the app.',
            ),
            const SizedBox(height: 8),
            const Text(
              'Export the current database first if you are not sure.',
              style: TextStyle(color: Colors.blueGrey),
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(false),
        child: const Text('Cancel'),
      ),
      FilledButton(
        key: const Key('restore-confirm'),
        onPressed: () => Navigator.of(context).pop(true),
        child: const Text('Replace everything'),
      ),
    ],
  );
}

/// (label, rows in the file, rows live now) — the two columns the user is
/// comparing, in table order.
List<(String, int, int)> _countRows(TableCounts backup, TableCounts live) => [
  ('people', backup.people, live.people),
  ('meetings', backup.meetings, live.meetings),
  ('action items', backup.actionItems, live.actionItems),
  ('calendar feeds', backup.calendarFeeds, live.calendarFeeds),
  ('calendar events', backup.calendarEvents, live.calendarEvents),
];
