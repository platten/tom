// Restore coverage — the destructive half of the backup pair. What is on trial
// here is the order of operations: the file is read and checked *before* any
// dialog, the dialog shows what would be erased next to what the file holds,
// and nothing is written unless the user says so. The open-panel channel is
// mocked exactly as the save panel is in `export_test.dart` (only the macOS
// runner implements it, and an unmocked channel never replies inside the
// fake-async zone), and the backup files are real exports read off disk.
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
  });

  Future<void> tapRestore(WidgetTester tester, Tom tom) async {
    await tester.pumpWidget(MaterialApp(home: TomHome(tom: tom)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('restore-backup')));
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
    expect(
      find.textContaining('Export the current database first'),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('restore-confirm')));
    await tester.pumpAndSettle();

    expect(find.text('Restored 1 person · 1 meeting · 1 item'), findsOneWidget);
    expect(names(target), ['Alice']);
    expect(target.currentCounts().actionItems, 1);
    expect(target.search(query: 'ship', limit: 10).items, hasLength(1));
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
}
