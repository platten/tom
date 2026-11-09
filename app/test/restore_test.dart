// Restore coverage — the destructive half of the backup pair. What is on trial
// here is the order of operations: the file is read and checked *before* any
// dialog, the dialog shows what would be erased next to what the file holds,
// and nothing is written unless the user says so. The open-panel channel is
// mocked exactly as the save panel is in `export_test.dart` (only the macOS
// runner implements it, and an unmocked channel never replies inside the
// fake-async zone), and the backup files are real exports read off disk.
//
// The second half is the way back: what a restore is about to destroy is written
// out first, and home offers that copy without asking for a file. Those tests run
// against a database on disk, because a copy has to be written *somewhere* — an
// in-memory database reports no slot, which is asserted too.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/api/mirrors.dart';
import 'package:tom/src/rust/frb_generated.dart';
import 'package:tom/ui/home_screen.dart';
import 'package:tom/ui/restore_backup.dart';

Tom seeded() {
  final tom = Tom.openInMemory();
  final alice = tom.createPerson(
    draft: PersonDraft(
      name: 'Alice',
      email: 'alice@example.com',
      cadence: Cadence.weekly,
      notes: '',
    ),
  );
  tom.createMeeting(
    draft: MeetingDraft(
      personId: alice.id,
      occurredAt: DateTime.utc(2026, 10, 20, 10),
      summary: 'Sync',
      notesMd: '',
      newActionItems: const ['ship it'],
    ),
  );
  return tom;
}

/// A database with different contents than `seeded()`'s backup, so the
/// confirmation has two visibly different columns to show.
Tom unwanted() {
  final tom = Tom.openInMemory();
  for (final name in ['Bob', 'Carol']) {
    tom.createPerson(
      draft: PersonDraft(name: name, cadence: Cadence.none, notes: ''),
    );
  }
  return tom;
}

/// Databases on disk, made by the tests below and removed afterwards.
final tempDirs = <Directory>[];

/// A database on disk — the only kind that can keep a copy of itself, since an
/// in-memory one has no folder beside it for the snapshot to sit in.
(Tom, Directory) onDisk(String tag) {
  final dir = Directory.systemTemp.createTempSync('tom-restore-$tag');
  tempDirs.add(dir);
  return (Tom.openFile(path: '${dir.path}/tom.db'), dir);
}

/// Where a restore writes its copy of `dir`'s database, spelled out rather than
/// taken from the report — so a test checks that the app *found* the file the
/// core put there instead of echoing back a string it was handed.
String slotOf(Directory dir) => '${dir.path}/backups/before-restore.json';

/// The people named in a backup document, so a test can read the copy off disk
/// and see whose state it holds.
List<String> namesInBackup(String text) {
  final doc = jsonDecode(text) as Map<String, dynamic>;
  return [for (final p in doc['people'] as List) p['name'] as String];
}

/// One person, so that a restore has something to erase and the copy something
/// to hold — and the two are distinguishable by name.
Tom withPerson(Tom tom, String name) {
  tom.createPerson(
    draft: PersonDraft(name: name, cadence: Cadence.none, notes: ''),
  );
  return tom;
}

/// Snack bars are queued, not replaced, so a message asserted after an earlier
/// one is only unambiguous once the earlier one is gone.
Future<void> dismissSnackBars(WidgetTester tester) async {
  ScaffoldMessenger.of(tester.element(find.byType(TomHome))).clearSnackBars();
  await tester.pumpAndSettle();
}

List<String> names(Tom tom) => [
  for (final p in tom.listPeople(includeArchived: true)) p.name,
];

File writeBackup(String fileName, String text) {
  final file = File('${Directory.systemTemp.path}/$fileName')
    ..writeAsStringSync(text);
  return file;
}

void mockPanel(Object? Function() reply) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(openPanelChannel, (call) async {
        expect(call.method, 'open');
        return reply();
      });
}

void main() {
  setUpAll(() async {
    final dylib = File(
      '${Directory.current.path}/../target/debug/libtom_bridge.dylib',
    ).absolute;
    await RustLib.init(externalLibrary: ExternalLibrary.open(dylib.path));
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(openPanelChannel, null);
    for (final dir in tempDirs) {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    }
    tempDirs.clear();
  });

  Future<void> tapRestore(WidgetTester tester, Tom tom) async {
    await tester.pumpWidget(MaterialApp(home: TomHome(tom: tom)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('restore-backup')));
    await tester.pumpAndSettle();
  }

  /// The whole destructive gesture: the panel answers with `path`, the
  /// confirmation is accepted, the write runs, the screen settles again.
  Future<void> restoreByPanel(WidgetTester tester, Tom tom, String path) async {
    mockPanel(() => {'status': 'opened', 'path': path});
    await tapRestore(tester, tom);
    await tester.tap(find.byKey(const Key('restore-confirm')));
    await tester.pumpAndSettle();
  }

  test('counts are read out in words, skipping empty tables', () {
    const some = TableCounts(
      people: 2,
      meetings: 1,
      actionItems: 0,
      calendarFeeds: 1,
      calendarEvents: 0,
    );
    expect(countsSummary(some), '2 people · 1 meeting · 1 feed');
    expect(
      countsSummary(
        const TableCounts(
          people: 1,
          meetings: 0,
          actionItems: 0,
          calendarFeeds: 0,
          calendarEvents: 0,
        ),
      ),
      '1 person',
    );
    expect(
      countsSummary(
        const TableCounts(
          people: 0,
          meetings: 0,
          actionItems: 0,
          calendarFeeds: 0,
          calendarEvents: 0,
        ),
      ),
      'nothing',
    );
  });

  test('a stamp is shown as the file wrote it, or said to be missing', () {
    expect(backupStamp(null), 'no timestamp in the file');
    expect(backupStamp('2026-11-09T10:00:00Z'), contains('2026-11-09'));
    // Something hand-written that is not a timestamp is quoted rather than
    // hidden — it is the file's claim, not ours.
    expect(backupStamp('last tuesday'), 'last tuesday');
  });

  testWidgets('confirming replaces every row and refreshes the queue', (
    tester,
  ) async {
    final file = writeBackup('restore-round-trip.json', seeded().exportJson());
    final target = unwanted();
    mockPanel(() => {'status': 'opened', 'path': file.path});

    await tapRestore(tester, target);

    // The confirmation before the write, with both sides in it.
    expect(find.byKey(const Key('restore-dialog')), findsOneWidget);
    expect(find.text('This database'), findsOneWidget);
    expect(find.text('people'), findsOneWidget);
    expect(find.text('2'), findsOneWidget); // Bob and Carol, live now
    // The warning says what is replaced and that there is a way back — once.
    expect(find.textContaining('can be undone from home'), findsOneWidget);
    expect(find.textContaining('Export your own copy'), findsOneWidget);

    await tester.tap(find.byKey(const Key('restore-confirm')));
    await tester.pumpAndSettle();

    expect(find.text('Restored 1 person · 1 meeting · 1 item'), findsOneWidget);
    expect(names(target), ['Alice']);
    expect(target.currentCounts().actionItems, 1);
    expect(target.search(query: 'ship', limit: 10).items, hasLength(1));
    // An in-memory database has no folder beside it, so there is no copy to
    // name and nothing to offer back.
    expect(find.textContaining('copy saved'), findsNothing);
    expect(find.byKey(const Key('undo-restore')), findsNothing);
  });

  testWidgets('refusing the confirmation writes nothing', (tester) async {
    final file = writeBackup('restore-refused.json', seeded().exportJson());
    final target = unwanted();
    mockPanel(() => {'status': 'opened', 'path': file.path});

    await tapRestore(tester, target);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(find.text('Restore cancelled'), findsOneWidget);
    expect(names(target), ['Bob', 'Carol']);
  });

  testWidgets('a dismissed panel never reaches the confirmation', (
    tester,
  ) async {
    final target = unwanted();
    mockPanel(() => {'status': 'cancelled'});

    await tapRestore(tester, target);

    expect(find.text('Restore cancelled'), findsOneWidget);
    expect(find.byKey(const Key('restore-dialog')), findsNothing);
    expect(names(target), ['Bob', 'Carol']);
  });

  testWidgets('a backup this build cannot read is refused before any dialog', (
    tester,
  ) async {
    final doc = jsonDecode(seeded().exportJson()) as Map<String, dynamic>;
    doc['version'] = 2;
    final file = writeBackup('restore-version-2.json', jsonEncode(doc));
    final target = unwanted();
    mockPanel(() => {'status': 'opened', 'path': file.path});

    await tapRestore(tester, target);

    expect(find.textContaining('version 2'), findsOneWidget);
    expect(find.byKey(const Key('restore-dialog')), findsNothing);
    expect(names(target), ['Bob', 'Carol']);
  });

  testWidgets('a file that is not a backup at all is refused', (tester) async {
    final file = writeBackup('restore-not-json.json', 'not json at all');
    final target = unwanted();
    mockPanel(() => {'status': 'opened', 'path': file.path});

    await tapRestore(tester, target);

    expect(find.textContaining('not a readable TOM backup'), findsOneWidget);
    expect(find.byKey(const Key('restore-dialog')), findsNothing);
    expect(names(target), ['Bob', 'Carol']);
  });

  testWidgets('with no runner to show a panel, the button says so', (
    tester,
  ) async {
    final target = unwanted();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(openPanelChannel, (call) async {
          throw MissingPluginException('no runner implements tom/open_panel');
        });

    await tapRestore(tester, target);

    expect(
      find.text('There is no file panel here to pick a backup with'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('restore-dialog')), findsNothing);
    expect(names(target), ['Bob', 'Carol']);
  });

  // ------------------------------------------------------------------ undo

  testWidgets(
    'a restore saves what it is about to replace, and offers it back',
    (tester) async {
      final (tom, dir) = onDisk('undo');
      withPerson(tom, 'Bob');
      final file = writeBackup('undo-round-trip.json', seeded().exportJson());

      await restoreByPanel(tester, tom, file.path);

      // The message names the copy, because that file is the way back.
      expect(
        find.text(
          'Restored 1 person · 1 meeting · 1 item · '
          'copy saved to ${slotOf(dir)}',
        ),
        findsOneWidget,
      );
      expect(names(tom), ['Alice']);
      // What the copy holds is the state the restore destroyed — read off disk, so
      // the claim is the file's, not the report's.
      expect(namesInBackup(File(slotOf(dir)).readAsStringSync()), ['Bob']);
      // No half-written temp file left wearing the slot's neighbour's name.
      expect(File('${slotOf(dir)}.tmp').existsSync(), isFalse);

      await dismissSnackBars(tester);
      final card = find.byKey(const Key('undo-restore'));
      expect(card, findsOneWidget);
      // The path is on screen, so the copy can be found outside the app too.
      expect(
        find.descendant(of: card, matching: find.text(slotOf(dir))),
        findsOneWidget,
      );

      await tester.tap(card);
      await tester.pumpAndSettle();

      // The same confirmation a restore gets, in undo's words — the copy is an
      // ordinary backup file being put back over everything.
      expect(find.byKey(const Key('restore-dialog')), findsOneWidget);
      expect(find.text('Undo the last restore?'), findsOneWidget);
      expect(find.textContaining('just before that restore'), findsOneWidget);
      expect(find.textContaining('can be undone from home'), findsOneWidget);

      await tester.tap(find.byKey(const Key('restore-confirm')));
      await tester.pumpAndSettle();

      expect(names(tom), ['Bob']);
      // Undoing *is* a restore, so the slot now holds what that one replaced — and
      // the card is still there, offering the way back again.
      expect(namesInBackup(File(slotOf(dir)).readAsStringSync()), ['Alice']);
      expect(find.byKey(const Key('undo-restore')), findsOneWidget);
    },
  );

  testWidgets('refusing the undo leaves the restored database alone', (
    tester,
  ) async {
    final (tom, dir) = onDisk('undo-refused');
    withPerson(tom, 'Bob');
    final file = writeBackup('undo-refused.json', seeded().exportJson());

    await restoreByPanel(tester, tom, file.path);
    await dismissSnackBars(tester);

    await tester.tap(find.byKey(const Key('undo-restore')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(find.text('Undo cancelled'), findsOneWidget);
    expect(names(tom), ['Alice']);
    // The copy is untouched, so the undo is still on offer.
    expect(namesInBackup(File(slotOf(dir)).readAsStringSync()), ['Bob']);
    expect(find.byKey(const Key('undo-restore')), findsOneWidget);
  });

  testWidgets('a copy deleted by hand is said to be gone, not restored', (
    tester,
  ) async {
    final (tom, dir) = onDisk('undo-gone');
    withPerson(tom, 'Bob');
    final file = writeBackup('undo-gone.json', seeded().exportJson());

    await restoreByPanel(tester, tom, file.path);
    // The card came from a `stat`; the file can be gone before it is tapped.
    File(slotOf(dir)).deleteSync();
    await dismissSnackBars(tester);

    await tester.tap(find.byKey(const Key('undo-restore')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('restore-dialog')), findsNothing);
    expect(find.textContaining('nothing to undo'), findsOneWidget);
    // And the refresh takes the dead affordance away rather than leaving a card
    // that can only fail.
    expect(find.byKey(const Key('undo-restore')), findsNothing);
    expect(names(tom), ['Alice']);
  });

  testWidgets('an in-memory database never offers an undo', (tester) async {
    final target = unwanted();
    await tester.pumpWidget(MaterialApp(home: TomHome(tom: target)));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('undo-restore')), findsNothing);
    expect(target.restoreBackupPath(), isNull);
  });
}
