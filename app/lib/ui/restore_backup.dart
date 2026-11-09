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

  /// The app's own copy was there when the screen looked and gone by the time it
  /// was tapped. The card comes from a `stat`, so anything can happen in between:
  /// that folder is an ordinary folder in the user's container, and nothing stops
  /// them clearing it out. Nothing is written, and the copy is said to be missing
  /// rather than a read error thrown for a file that is simply not there.
  nothingToUndo,
}

class RestoreOutcome {
  const RestoreOutcome.restored(this.counts, this.backupPath)
    : status = RestoreStatus.restored;
  const RestoreOutcome.cancelled()
    : status = RestoreStatus.cancelled,
      counts = null,
      backupPath = null;
  const RestoreOutcome.noPanel()
    : status = RestoreStatus.noPanel,
      counts = null,
      backupPath = null;
  const RestoreOutcome.nothingToUndo()
    : status = RestoreStatus.nothingToUndo,
      counts = null,
      backupPath = null;

  final RestoreStatus status;

  /// Rows written, in the same shape the preview showed — the snack bar can
  /// read out exactly what the confirmation promised.
  final TableCounts? counts;

  /// Where the copy of the replaced database went, when one could be written: a
  /// file-backed database always writes it, an in-memory one has no folder to
  /// write it into. It is the address of the way back, so it belongs in the
  /// message and on the screen.
  final String? backupPath;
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
  return _restoreFrom(context, tom, path);
}

/// Undoing the last restore from the copy the app wrote of what it replaced.
///
/// This is an ordinary restore of that file, which buys two things: no new core
/// logic at all, and an undo that re-snapshots like any other restore — so a
/// wrong undo is itself undoable, and the card stays on screen offering the way
/// back each time.
Future<RestoreOutcome> restoreLastBackup(BuildContext context, Tom tom) async {
  final path = tom.restoreBackupPath();
  // The card was drawn from a `stat`; the file can be gone by the time it is
  // tapped. Then there is nothing to restore, and saying so beats throwing at a
  // file that is simply not there.
  if (path == null || !File(path).existsSync()) {
    return const RestoreOutcome.nothingToUndo();
  }
  return _restoreFrom(context, tom, path, undo: true);
}

/// What the two entry points share: the file is read and checked before any
/// dialog, the dialog compares it against what is live, and only an explicit
/// confirm writes.
///
/// `undo` changes the words, not the mechanics — the app's own copy is still a
/// backup file being restored over everything, and the confirmation says so.
Future<RestoreOutcome> _restoreFrom(
  BuildContext context,
  Tom tom,
  String path, {
  bool undo = false,
}) async {
  final text = File(path).readAsStringSync();
  final backup = tom.checkRestoreJson(text: text);
  final live = tom.currentCounts();
  if (!context.mounted) return const RestoreOutcome.cancelled();

  final confirmed = await showDialog<bool>(
    context: context,
    // The dialog's own context: popping it is how the answer comes back.
    builder: (dialogContext) =>
        _restoreDialog(dialogContext, preview: backup, live: live, undo: undo),
  );
  if (confirmed != true) return const RestoreOutcome.cancelled();
  final report = tom.restoreJson(text: text);
  return RestoreOutcome.restored(report.counts, report.backupPath);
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
  required bool undo,
}) {
  const labelStyle = TextStyle(fontWeight: FontWeight.bold);
  return AlertDialog(
    key: const Key('restore-dialog'),
    title: Text(undo ? 'Undo the last restore?' : 'Restore this backup?'),
    // Scrollable because a short window must still show the whole warning
    // rather than clipping the sentences that say what is being replaced and
    // where the copy of it went.
    content: SizedBox(
      width: 380,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              undo
                  // The copy is an export like any other, so it carries the
                  // stamp of the moment it was taken — which is the moment the
                  // restore it is undoing happened.
                  ? 'Saved ${backupStamp(preview.exportedAt)}, just before that restore.'
                  : 'Taken ${backupStamp(preview.exportedAt)}.',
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
              'the file does not mention is deleted.',
            ),
            const SizedBox(height: 8),
            // True in both modes, because the copy is written by every restore
            // including this one — so an undo is as undoable as the restore it
            // undoes. The limit is honest too: one deep, and the next restore
            // overwrites it.
            const Text(
              'What is here now is written to a copy beside your database '
              'first, so this can be undone from home — once, until the next '
              'restore replaces that copy.',
            ),
            const SizedBox(height: 8),
            const Text(
              'Export your own copy if you want one that will not be replaced.',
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
