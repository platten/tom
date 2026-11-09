// Search flow against the debug dylib (build `cargo build -p tom-bridge`
// first).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/api/mirrors.dart';
import 'package:tom/src/rust/frb_generated.dart';
import 'package:tom/ui/home_screen.dart';

void main() {
  setUpAll(() async {
    final dylib = File(
      '${Directory.current.path}/../target/debug/libtom_bridge.dylib',
    ).absolute;
    await RustLib.init(externalLibrary: ExternalLibrary.open(dylib.path));
  });

  testWidgets('search hits, drill-through, and no-match', (tester) async {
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
        occurredAt: DateTime.utc(2026, 11, 1, 9, 0),
        summary: 'Coffee chat',
        notesMd: 'Talked about the revenue deck',
        newActionItems: const ['Review revenue deck'],
      ),
    );

    await tester.pumpWidget(MaterialApp(home: TomHome(tom: tom)));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('search')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('query')), 'revenue');
    await tester.pumpAndSettle();

    expect(find.text('Meetings'), findsOneWidget);
    expect(find.text('Coffee chat'), findsOneWidget);
    expect(find.textContaining('Review revenue deck'), findsOneWidget);
    // Both the meeting-note snippet and the item title contain the match.
    expect(find.textContaining('revenue deck'), findsAtLeastNWidgets(2));

    // Drill into a meeting hit -> that person's screen.
    await tester.tap(find.text('Coffee chat'));
    await tester.pumpAndSettle();
    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('Review revenue deck'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();

    // Same search screen, still mounted: negative query shows no matches.
    await tester.enterText(find.byKey(const Key('query')), 'zzz-miss');
    await tester.pumpAndSettle();
    expect(find.text('No matches for "zzz-miss".'), findsOneWidget);
  });
}
