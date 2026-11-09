// The due list is the manager's queue: how overdue someone is, and a booked
// feed event taking precedence over the overdue nag. Drives the real UI
// against the debug dylib (build `cargo build -p tom-bridge` first).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/api/mirrors.dart';
import 'package:tom/src/rust/frb_generated.dart';
import 'package:tom/ui/common.dart';
import 'package:tom/ui/home_screen.dart';

String _two(int n) => n.toString().padLeft(2, '0');

// UTC stamp like 20270601T140000Z.
String _icsStamp(DateTime utc) =>
    '${utc.year}${_two(utc.month)}${_two(utc.day)}'
    'T${_two(utc.hour)}${_two(utc.minute)}00Z';

void main() {
  setUpAll(() async {
    final dylib = File(
      '${Directory.current.path}/../target/debug/libtom_bridge.dylib',
    ).absolute;
    await RustLib.init(externalLibrary: ExternalLibrary.open(dylib.path));
  });

  testWidgets('overdue severity, and a booked event replaces the nag',
      (tester) async {
    final tom = Tom.openInMemory();
    final today = todayUtc();
    // Alice: weekly anchored 20 days ago → due 13 days ago. Bob: monthly
    // anchored 5 days ago → due ~23 days out, so he stays out of the queue.
    final alice = tom.createPerson(
      draft: PersonDraft(
        name: 'Alice',
        email: 'alice@example.com',
        cadence: Cadence.weekly,
        cadenceAnchor: today.subtract(const Duration(days: 20)),
        notes: '',
      ),
    );
    tom.createPerson(
      draft: PersonDraft(
        name: 'Bob',
        cadence: Cadence.monthly,
        cadenceAnchor: today.subtract(const Duration(days: 5)),
        notes: '',
      ),
    );
    expect(alice.email, 'alice@example.com');

    await tester.pumpWidget(MaterialApp(home: TomHome(tom: tom)));
    await tester.pumpAndSettle();

    expect(find.text('Due for a 1:1 (1)'), findsOneWidget);
    expect(find.text('13d overdue'), findsOneWidget);
    expect(find.text('Bob'), findsOneWidget); // people list, not the queue

    // Book Alice's next 1:1 through a feed; coming home refreshes the queue.
    final start = DateTime.now().toUtc().add(const Duration(days: 3));
    final ics = [
      'BEGIN:VCALENDAR',
      'BEGIN:VEVENT',
      'UID:booked@demo',
      'SUMMARY:1:1 Alice',
      'DTSTART:${_icsStamp(start)}',
      'ATTENDEE:mailto:alice@example.com',
      'END:VEVENT',
      'END:VCALENDAR',
    ].join('\r\n');

    await tester.tap(find.byKey(const Key('feeds')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('feed-label')), 'Work');
    await tester.enterText(
      find.byKey(const Key('feed-source')),
      'https://x/work.ics',
    );
    await tester.dragUntilVisible(
      find.byKey(const Key('feed-ics')),
      find.byType(ListView),
      const Offset(0, -200),
    );
    await tester.enterText(find.byKey(const Key('feed-ics')), ics);
    await tester.dragUntilVisible(
      find.byKey(const Key('sync')),
      find.byType(ListView),
      const Offset(0, -200),
    );
    await tester.drag(find.byType(ListView), const Offset(0, -120));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('sync')));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();

    expect(find.text('Due for a 1:1 (1)'), findsOneWidget);
    expect(find.text('13d overdue'), findsNothing);
    expect(find.text('scheduled'), findsOneWidget);
    expect(find.textContaining('1:1 Alice ${ymd(start)}'), findsOneWidget);
  });
}
