// Drives feed syncing (paste ICS → list + upcoming events → the person's
// "next up" line) and the choice of how often to check them, against the debug
// dylib (build `cargo build -p tom-bridge` first).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tom/feed_refresh.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/api/mirrors.dart';
import 'package:tom/src/rust/frb_generated.dart';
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

  testWidgets('sync a feed and follow it through to the person', (tester) async {
    final tom = Tom.openInMemory();
    final alice = tom.createPerson(
      draft: PersonDraft(
        name: 'Alice',
        email: 'alice@example.com',
        cadence: Cadence.weekly,
        cadenceAnchor: DateTime.utc(2026, 10, 1),
        notes: '',
      ),
    );
    expect(alice.email, 'alice@example.com');

    // Three days out, so it lands inside the upcoming window.
    final start = DateTime.now().toUtc().add(const Duration(days: 3));
    final ics = [
      'BEGIN:VCALENDAR',
      'BEGIN:VEVENT',
      'UID:one@demo',
      'SUMMARY:1:1 Alice',
      'DTSTART:${_icsStamp(start)}',
      'ATTENDEE:mailto:alice@example.com',
      'END:VEVENT',
      'END:VCALENDAR',
    ].join('\r\n');

    await tester.pumpWidget(MaterialApp(home: TomHome(tom: tom)));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('feeds')));
    await tester.pumpAndSettle();
    // Below the fold, like everything under the six-line ICS box.
    await tester.dragUntilVisible(
      find.text('Nothing synced yet.'),
      find.byType(ListView),
      const Offset(0, -200),
    );
    expect(find.text('Nothing synced yet.'), findsOneWidget);
    // And back up: a lazy ListView stops building what it has scrolled past, so
    // the paste form has to be on screen again before it can be typed into.
    await tester.dragUntilVisible(
      find.byKey(const Key('feed-label')),
      find.byType(ListView),
      const Offset(0, 200),
    );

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

    // The feed is listed and its event is upcoming (sections are below the
    // fold in this tall form, so scroll to each before asserting).
    await tester.dragUntilVisible(
      find.text('Work'),
      find.byType(ListView),
      const Offset(0, -200),
    );
    expect(find.textContaining('URL · https://x/work.ics'), findsOneWidget);
    await tester.dragUntilVisible(
      find.text('1:1 Alice'),
      find.byType(ListView),
      const Offset(0, -200),
    );

    // Same UID, new summary: the row is updated in place, not duplicated.
    await tester.dragUntilVisible(
      find.byKey(const Key('feed-ics')),
      find.byType(ListView),
      const Offset(0, 400),
    );
    final icsMoved =
        ics.replaceFirst('SUMMARY:1:1 Alice', 'SUMMARY:1:1 Alice — moved');
    await tester.enterText(find.byKey(const Key('feed-ics')), icsMoved);
    await tester.dragUntilVisible(
      find.byKey(const Key('sync')),
      find.byType(ListView),
      const Offset(0, -200),
    );
    await tester.drag(find.byType(ListView), const Offset(0, -120));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('sync')));
    await tester.pumpAndSettle();
    // Verified through the bridge rather than the snackbar: the messenger
    // queues the second report while the first is still on screen.
    final upcoming = tom.upcomingEvents(withinDays: 14);
    expect(upcoming.length, 1);
    expect(upcoming.single.summary, '1:1 Alice — moved');
    // Still exactly one event row, now carrying the moved summary.
    await tester.dragUntilVisible(
      find.text('1:1 Alice — moved'),
      find.byType(ListView),
      const Offset(0, -200),
    );
    expect(find.textContaining('1:1 Alice'), findsOneWidget);

    // Letting go of the ICS box first, which is what tapping anywhere else does:
    // its caret has scrolled off the top of this tall form by now, and a selection
    // handle follows it out of the viewport and is drawn in an overlay entry above
    // the routes — where it sits on the app bar, over Back, and takes the tap.
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();

    // On Alice's screen the attendee match surfaces as "next up".
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Alice').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('Next up: 1:1 Alice'), findsOneWidget);
  });

  testWidgets('the check interval is chosen on screen and kept in the database',
      (tester) async {
    final tom = Tom.openInMemory();
    // Handed to the screen but never started: what is under test is that the
    // dropdown writes the store and the live schedule follows it, and a started
    // refresher would be fetching over the real network while it happened.
    final feeds = FeedRefresher(tom: tom);

    await tester.pumpWidget(MaterialApp(home: TomHome(tom: tom, feeds: feeds)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('feeds')));
    await tester.pumpAndSettle();

    // An untouched database answers the hour, and the dropdown says that hour
    // rather than leaving the choice unmade on screen.
    expect(tom.feedRefreshMinutes(), 60);
    await tester.dragUntilVisible(
      find.byKey(const Key('feed-interval')),
      find.byType(ListView),
      const Offset(0, -200),
    );
    await tester.tap(find.byKey(const Key('feed-interval')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Every 6 hours').last);
    await tester.pumpAndSettle();
    expect(tom.feedRefreshMinutes(), 360);
    // The schedule running now, not the one the next launch would read.
    expect(feeds.policy.storedMinutes, 360);

    // "Never" is a value the store keeps, not a field left blank: it reads back as
    // null, which is what makes an untouched database still mean the hour.
    await tester.tap(find.byKey(const Key('feed-interval')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Never').last);
    await tester.pumpAndSettle();
    expect(tom.feedRefreshMinutes(), isNull);
    expect(feeds.policy.scheduled, isFalse);
    // And the control says so afterwards, since a dropdown that snapped back to
    // "Every hour" would be telling the user their choice did not happen.
    expect(find.text('Never'), findsWidgets);
  });

  testWidgets('a number outside the offered choices is shown, not dropped',
      (tester) async {
    final tom = Tom.openInMemory();
    // A choice made from outside this dropdown: an older build's number, or an
    // edited file. The store keeps any minute from 1 to a week, which is wider
    // than what is offered here, so the screen has to say what is actually
    // stored — a dropdown whose current value is missing from its items asserts.
    tom.setFeedRefreshMinutes(minutes: 90);

    await tester.pumpWidget(MaterialApp(home: TomHome(tom: tom)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('feeds')));
    await tester.pumpAndSettle();
    await tester.dragUntilVisible(
      find.byKey(const Key('feed-interval')),
      find.byType(ListView),
      const Offset(0, -200),
    );
    expect(find.text('Every 90 minutes'), findsWidgets);

    // And the list is still usable from there: showing the stored oddity must not
    // cost the person the choices they can pick instead.
    await tester.tap(find.byKey(const Key('feed-interval')));
    await tester.pumpAndSettle();
    expect(find.text('Every hour'), findsWidgets);
    expect(tom.feedRefreshMinutes(), 90);
  });
}
