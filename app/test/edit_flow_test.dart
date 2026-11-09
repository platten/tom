// Drives the editing surfaces (meeting edit, item rename, reopen) against
// the debug dylib (build `cargo build -p tom-bridge` first).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/api/mirrors.dart';
import 'package:tom/src/rust/frb_generated.dart';
import 'package:tom/ui/person_screen.dart';

void main() {
  setUpAll(() async {
    final dylib = File(
      '${Directory.current.path}/../target/debug/libtom_bridge.dylib',
    ).absolute;
    await RustLib.init(externalLibrary: ExternalLibrary.open(dylib.path));
  });

  testWidgets('edit a meeting, rename an item, reopen a done one', (tester) async {
    final tom = Tom.openInMemory();
    final alice = tom.createPerson(
      draft: PersonDraft(
        name: 'Alice',
        cadence: Cadence.weekly,
        cadenceAnchor: DateTime.utc(2026, 10, 1),
        notes: '',
      ),
    );
    tom.createMeeting(
      draft: MeetingDraft(
        personId: alice.id,
        occurredAt: DateTime.utc(2026, 11, 2, 9, 30),
        durationMin: 30,
        channel: 'meet',
        summary: 'Sync',
        notesMd: 'Talked through Q4',
        newActionItems: ['Review deck', 'Book offsite'],
      ),
    );
    // Complete one item so the "recently done" list has something to reopen;
    // the other stays open for the rename.
    final items = tom.listOpenItemsForPerson(personId: alice.id);
    final doneId = items.first.id;
    final openId = items.last.id;
    tom.completeItem(id: doneId);

    await tester.pumpWidget(
      MaterialApp(home: PersonScreen(tom: tom, personId: alice.id)),
    );
    await tester.pumpAndSettle();
    expect(find.text('Review deck'), findsOneWidget); // struck through in done
    expect(find.text('Book offsite'), findsOneWidget);
    expect(find.text('Nothing completed yet.'), findsNothing);

    // Rename the still-open item through the edit dialog.
    await tester.tap(find.byKey(Key('edit-item-$openId')));
    await tester.pumpAndSettle();
    expect(find.text('Edit item'), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('item-edit')),
      'Book offsite room',
    );
    await tester.tap(find.byKey(const Key('item-edit-save')));
    await tester.pumpAndSettle();
    expect(find.text('Book offsite room'), findsOneWidget);
    expect(find.text('Book offsite'), findsNothing);

    // Reopen the done item: it leaves the done list and returns to open.
    await tester.dragUntilVisible(
      find.byKey(Key('reopen-$doneId')),
      find.byType(ListView),
      const Offset(0, -200),
    );
    await tester.tap(find.byKey(Key('reopen-$doneId')));
    await tester.pumpAndSettle();
    expect(find.text('Review deck'), findsOneWidget);
    expect(find.text('Nothing completed yet.'), findsOneWidget);

    // Open the meeting, fix the summary, save.
    await tester.dragUntilVisible(
      find.text('Sync'),
      find.byType(ListView),
      const Offset(0, -200),
    );
    await tester.tap(find.text('Sync'));
    await tester.pumpAndSettle();
    // The form is pre-filled; edit the summary while it is still on screen,
    // then scroll the save button into view.
    await tester.enterText(
      find.byKey(const Key('summary')),
      'Sync #2',
    );
    await tester.dragUntilVisible(
      find.byKey(const Key('save')),
      find.byType(ListView),
      const Offset(0, -200),
    );
    await tester.tap(find.byKey(const Key('save')));
    await tester.pumpAndSettle();
    expect(find.text('Sync #2'), findsOneWidget);
    expect(find.text('Sync'), findsNothing);

    // The items survived the edits — renaming the meeting never touches them.
    expect(find.text('Review deck'), findsOneWidget);
    expect(find.text('Book offsite room'), findsOneWidget);

    // And deleting the meeting (after confirming) leaves the items behind.
    await tester.tap(find.text('Sync #2'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('delete')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-delete')));
    await tester.pumpAndSettle();
    expect(find.text('Sync #2'), findsNothing);
    expect(find.textContaining('No meetings yet'), findsOneWidget);
    expect(find.text('Review deck'), findsOneWidget);
    expect(find.text('Book offsite room'), findsOneWidget);
  });
}
