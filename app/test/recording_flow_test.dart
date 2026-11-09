// Drives the full recording flow against the debug dylib (build
// `cargo build -p tom-bridge` first).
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

  testWidgets('record a 1:1, get its items, complete one', (tester) async {
    final tom = Tom.openInMemory();
    tom.createPerson(
      draft: PersonDraft(
        name: 'Alice',
        cadence: Cadence.weekly,
        cadenceAnchor: DateTime.utc(2026, 10, 1),
        notes: '',
      ),
    );

    await tester.pumpWidget(MaterialApp(home: TomHome(tom: tom)));
    await tester.pumpAndSettle();

    // Open Alice from the due list.
    await tester.tap(find.text('Alice').first);
    await tester.pumpAndSettle();
    expect(find.text('Open items'), findsOneWidget);
    expect(find.textContaining('No meetings yet'), findsOneWidget);

    // Record a meeting that spawns two action items (plus one blank field
    // that must be dropped).
    await tester.tap(find.byKey(const Key('record-meeting')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('summary')), 'Sync');
    await tester.enterText(find.byKey(const Key('item-0')), 'Review deck');
    await tester.tap(find.byKey(const Key('add-item')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('item-1')), 'Book offsite');
    await tester.enterText(find.byKey(const Key('notes')), 'Talked through Q4');
    // ListView is lazy: the save button is not built until scrolled into view.
    await tester.dragUntilVisible(
      find.byKey(const Key('save')),
      find.byType(ListView),
      const Offset(0, -200),
    );
    await tester.tap(find.byKey(const Key('save')));
    await tester.pumpAndSettle();

    // Back on the person screen: items are open, meeting is listed.
    expect(find.text('Review deck'), findsOneWidget);
    expect(find.text('Book offsite'), findsOneWidget);
    expect(find.text('Sync'), findsOneWidget);

    // Complete the first open item: only Book offsite keeps open-item
    // action buttons, and Review deck shows up under "Recently done".
    await tester.tap(find.byIcon(Icons.check_circle_outline).first);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.check_circle_outline), findsOneWidget);
    expect(find.text('Book offsite'), findsOneWidget);
    expect(find.text('Review deck'), findsOneWidget);
    expect(find.text('Nothing completed yet.'), findsNothing);

    // Home: meeting happened today, so Alice drops off the due list.
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(find.text('Nobody is due. 🎉'), findsOneWidget);
    expect(find.textContaining('weekly · 1 open items'), findsOneWidget);
  });
}
