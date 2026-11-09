// Widget smoke test: drives the real UI against the debug dylib (same ritual
// as bridge_smoke_test.dart: `cargo build -p tom-bridge` first).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/api/mirrors.dart';
import 'package:tom/src/rust/frb_generated.dart';
import 'package:tom/ui/common.dart';
import 'package:tom/ui/home_screen.dart';

void main() {
  setUpAll(() async {
    final dylib = File(
      '${Directory.current.path}/../target/debug/libtom_bridge.dylib',
    ).absolute;
    await RustLib.init(externalLibrary: ExternalLibrary.open(dylib.path));
  });

  testWidgets('due list, people list and add-person dialog', (tester) async {
    final tom = Tom.openInMemory();
    final alice = tom.createPerson(
      draft: PersonDraft(
        name: 'Alice',
        cadence: Cadence.weekly,
        cadenceAnchor: DateTime.utc(2026, 10, 1),
        notes: '',
      ),
    );
    // Relative dates: last met 8 days ago, so the weekly due date was
    // yesterday and the card reads "1d overdue" whenever this runs.
    final lastMet = todayUtc().subtract(const Duration(days: 8));
    tom.createMeeting(
      draft: MeetingDraft(
        personId: alice.id,
        occurredAt: DateTime.utc(lastMet.year, lastMet.month, lastMet.day, 10),
        summary: 'Sync',
        notesMd: '',
        newActionItems: const [],
      ),
    );

    await tester.pumpWidget(MaterialApp(home: TomHome(tom: tom)));
    await tester.pumpAndSettle();

    // Alice: due list (counted header, one-day severity) and people list.
    expect(find.text('Alice'), findsWidgets);
    expect(find.text('Due for a 1:1 (1)'), findsOneWidget);
    expect(find.textContaining('Last met ${ymd(lastMet)}'), findsOneWidget);
    expect(find.text('1d overdue'), findsOneWidget);
    expect(find.textContaining('weekly · 0 open items'), findsOneWidget);

    // Add a person through the dialog.
    await tester.tap(find.text('Add person'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Bob');
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await tester.pumpAndSettle();

    expect(find.text('Added Bob'), findsOneWidget);
    expect(find.text('Bob'), findsOneWidget);
  });
}
