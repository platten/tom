// Person editing and the archive/restore round trip, against the debug dylib
// (build `cargo build -p tom-bridge` first).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/api/mirrors.dart';
import 'package:tom/src/rust/frb_generated.dart';
import 'package:tom/ui/common.dart';
import 'package:tom/ui/home_screen.dart';
import 'package:tom/ui/person_screen.dart';

void main() {
  setUpAll(() async {
    final dylib = File(
      '${Directory.current.path}/../target/debug/libtom_bridge.dylib',
    ).absolute;
    await RustLib.init(externalLibrary: ExternalLibrary.open(dylib.path));
  });

  testWidgets('edit the person: rename, retune cadence, keep the anchor',
      (tester) async {
    final tom = Tom.openInMemory();
    final alice = tom.createPerson(
      draft: PersonDraft(
        name: 'Alice',
        email: 'alice@example.com',
        team: 'Platform',
        cadence: Cadence.weekly,
        cadenceAnchor: DateTime.utc(2026, 10, 1),
        notes: 'Prefers mornings',
      ),
    );

    await tester.pumpWidget(
      MaterialApp(home: PersonScreen(tom: tom, personId: alice.id)),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('weekly · anchored 2026-10-01 · Platform'),
        findsOneWidget);

    await tester.tap(find.byKey(const Key('edit-person')));
    await tester.pumpAndSettle();
    // The form arrives pre-filled — scoped to the fields, since the person
    // card behind the dialog shows the same email and notes.
    expect(find.text('Edit person'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('person-email')),
        matching: find.text('alice@example.com'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('person-notes')),
        matching: find.text('Prefers mornings'),
      ),
      findsOneWidget,
    );

    await tester.enterText(find.byKey(const Key('person-name')), 'Alice Two');
    await tester.ensureVisible(
      find.byType(DropdownButtonFormField<Cadence>),
    );
    await tester.tap(find.byType(DropdownButtonFormField<Cadence>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Monthly'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('person-notes')),
      'Runs async 1:1s',
    );
    await tester.tap(find.byKey(const Key('person-save')));
    await tester.pumpAndSettle();

    // Renamed in place; email and team rode through untouched.
    expect(find.text('Alice Two'), findsOneWidget);
    expect(find.text('Alice'), findsNothing);
    expect(find.textContaining('monthly · anchored 2026-10-01 · Platform'),
        findsOneWidget);
    expect(find.text('Prefers mornings'), findsNothing);
    expect(find.text('Runs async 1:1s'), findsOneWidget);

    // The anchor is the point: the draft overwrites the anchor column, so a
    // form that forgot to carry it would silently un-anchor the cadence.
    final after = tom.getPerson(id: alice.id);
    expect(after.cadenceAnchor, DateTime.utc(2026, 10, 1));
    expect(after.email, 'alice@example.com');
    expect(after.team, 'Platform');
    expect(after.isArchived, isFalse);
  });

  testWidgets('archive to the collapsed section, restore from it',
      (tester) async {
    final tom = Tom.openInMemory();
    final bob = tom.createPerson(
      draft: PersonDraft(
        name: 'Bob',
        cadence: Cadence.monthly,
        // Anchored ahead of today, so Bob is never due and tapping "Bob"
        // always means the people list, not the queue.
        cadenceAnchor: todayUtc().add(const Duration(days: 20)),
        notes: '',
      ),
    );

    await tester.pumpWidget(MaterialApp(home: TomHome(tom: tom)));
    await tester.pumpAndSettle();
    expect(find.textContaining('Archived'), findsNothing);

    await tester.tap(find.text('Bob'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('archive-person')));
    await tester.pumpAndSettle();
    expect(find.text('Archive Bob?'), findsOneWidget);
    await tester.tap(find.byKey(const Key('confirm-archive')));
    await tester.pumpAndSettle();

    // Back on home: out of the people list, counted in a collapsed section.
    expect(find.text('Bob'), findsNothing);
    expect(find.text('Archived (1)'), findsOneWidget);
    expect(find.textContaining('Out of the queue'), findsOneWidget);

    await tester.tap(find.byKey(const Key('toggle-archived')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Out of the queue'), findsNothing);
    expect(find.byKey(Key('restore-${bob.id}')), findsOneWidget);

    await tester.tap(find.byKey(Key('restore-${bob.id}')));
    await tester.pumpAndSettle();
    expect(find.text('Restored Bob'), findsOneWidget);
    expect(find.textContaining('Archived'), findsNothing);
    expect(find.textContaining('monthly · 0 open items'), findsOneWidget);
    expect(tom.listPeople(includeArchived: false).map((p) => p.name), ['Bob']);
  });
}
